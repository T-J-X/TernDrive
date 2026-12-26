import Foundation
import Security
import LocalTrust
import OperationContracts
import BitLockerAccess
import DiskDomain
import BootMediaKit

/// Owns one authenticated connection, its reply continuations, and timeout/cancellation cleanup.
@MainActor public final class AuthenticatedHelperClient {
    /// Informs presentation owners when an OS interruption invalidates the current session.
    public var onConnectionEnded: (@MainActor () -> Void)?
    private var connection: NSXPCConnection?
    private var connectionGeneration = UUID()
    private struct PendingReply {
        let attemptID: UUID
        let continuation: CheckedContinuation<HelperResponse, any Error>
    }
    private var pending: [UUID: PendingReply] = [:]
    private var timeouts: [UUID: Task<Void, Never>] = [:]
    public private(set) var sessionID: UUID?
    private let scope: HelperSessionScope
    public init() { scope = .normal }
    private init(scope: HelperSessionScope) { self.scope = scope }

    public static func forMaintenance() -> AuthenticatedHelperClient {
        AuthenticatedHelperClient(scope: .maintenance)
    }

    public static func forKnownFailedFixture() -> AuthenticatedHelperClient {
        AuthenticatedHelperClient(scope: .frozenFixture(expectedSHA256: OwnedFixtureMaintenanceRecovery.expectedHelperSHA256))
    }

    public func connect() async throws -> HelperHandshake {
        disconnect()
        guard let requirement = Bundle.main.object(forInfoDictionaryKey: "MacNTFSHelperRequirement") as? String,
              PeerSigningPolicy.isSpecific(requirement, peer: .helper) else { throw HelperFailure.signingNotConfigured }
        switch scope {
        case .normal, .maintenance:
            guard PersonalInstallation.isAdmittedApplicationPath(Bundle.main.bundleURL.path) else {
                throw InstallationTrustError.protectedInstallationRequired
            }
        case .frozenFixture:
            // A separately signed diagnostic may inspect only the one historical fixture.
            break
        }
        var parsed: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess else {
            throw HelperFailure.signingNotConfigured
        }
        let connection = NSXPCConnection(machServiceName: HelperProtocolIdentity.serviceName, options: [.privileged])
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = HelperProtocolIdentity.interface()
        let generation = UUID(); connectionGeneration = generation
        connection.invalidationHandler = Self.endHandler(client: self, generation: generation)
        connection.interruptionHandler = Self.endHandler(client: self, generation: generation)
        self.connection = connection
        connection.resume()
        do {
            let response = try await send(.init(body: .handshake(versions: [HelperProtocolIdentity.version])))
            guard case let .handshake(handshake) = response.body, handshake.version == HelperProtocolIdentity.version,
                  self.connection === connection, connection.effectiveUserIdentifier == 0 else {
                throw HelperFailure.authenticationUnavailable
            }
            try await HelperStartupReceipt.shared.requireHandshake(epoch: handshake.helperEpoch, scope: scope)
            try Task.checkCancellation()
            guard self.connection === connection, connectionGeneration == generation,
                  connection.effectiveUserIdentifier == 0 else { throw HelperFailure.authenticationUnavailable }
            sessionID = handshake.sessionID
            return handshake
        } catch {
            if self.connection === connection { disconnect() }
            throw error
        }
    }

    public func request(_ body: HelperRequestBody, requestID: UUID = UUID()) async throws -> HelperResponseBody {
        guard let sessionID else { throw HelperFailure.unauthorizedSession }
        let response = try await send(.init(requestID: requestID, sessionID: sessionID, body: body))
        if case let .failure(error) = response.body { throw error }
        return response.body
    }

    /// The credential is a distinct, bounded XPC argument; it never enters an envelope or request digest.
    public func unlockBitLocker(requestID: UUID, target: DiskIdentity, authorization: Data,
                                credential: BitLockerCredential) async throws -> HelperResponseBody {
        guard let sessionID else { throw HelperFailure.unauthorizedSession }
        let request = HelperRequest(requestID: requestID, sessionID: sessionID,
            body: .unlockBitLocker(target: target, authorization: authorization))
        let response = try await send(request, credentialFrame: credential.transientTransportFrame())
        return response.body
    }

    /// The OS transports a descriptor; no caller path is opened by root.
    public func prepareBootFlash(target: DiskIdentity, image: BootImageDescriptor, source: FileHandle,
                                 requestID: UUID = UUID()) async throws -> HelperResponseBody {
        guard let sessionID else { throw HelperFailure.unauthorizedSession }
        let response = try await send(.init(requestID: requestID, sessionID: sessionID,
            body: .prepareBootFlash(target: target, image: image)), source: source)
        if case let .failure(error) = response.body { throw error }
        return response.body
    }

    /// An explicit helper rejection remains distinguishable from an uncertain transport failure.
    public func commitBootFlash(planID: UUID, digest: String, authorization: Data,
                                requestID: UUID) async throws -> HelperResponseBody {
        guard let sessionID else { throw HelperFailure.unauthorizedSession }
        return try await send(.init(requestID: requestID, sessionID: sessionID,
            body: .commitBootFlash(planID: planID, digest: digest, authorization: authorization))).body
    }

    public func disconnect() {
        let old = connection
        connection = nil; sessionID = nil; connectionGeneration = UUID()
        old?.invalidate()
        failAll()
    }

    private func connectionEnded(_ generation: UUID) {
        guard generation == connectionGeneration else { return }
        disconnect()
        onConnectionEnded?()
    }

    private func failAll() {
        let continuations = pending.values.map(\.continuation)
        pending.removeAll()
        for timeout in timeouts.values { timeout.cancel() }
        timeouts.removeAll()
        for continuation in continuations { continuation.resume(throwing: HelperFailure.serviceUnavailable) }
    }

    private func finish(_ id: UUID, attemptID: UUID, result: Result<HelperResponse, any Error>) {
        guard let entry = pending[id], entry.attemptID == attemptID else { return }
        pending.removeValue(forKey: id)
        let continuation = entry.continuation
        timeouts.removeValue(forKey: id)?.cancel()
        continuation.resume(with: result)
    }

    private func send(_ request: HelperRequest, credentialFrame: Data? = nil, source: FileHandle? = nil) async throws -> HelperResponse {
        try Task.checkCancellation()
        guard scope.permits(request.body, frozenJobID: OwnedFixtureMaintenanceRecovery.jobID) else {
            throw HelperFailure.unauthorizedSession
        }
        guard let connection else { throw HelperFailure.serviceUnavailable }
        guard pending.count < TransportLimits.outstandingRequests, pending[request.requestID] == nil else {
            throw HelperFailure.limitExceeded
        }
        let bytes = try StrictEnvelope.encode(request)
        let attemptID = UUID()
        let timeout: Duration
        switch request.body {
        case .prepareBootFlash: timeout = .seconds(1_800)
        case .catalog, .prepareFormat, .commit, .mountFreshlyFormatted, .unmountFreshlyFormatted, .driveHealth,
             .unlockBitLocker, .unmountBitLocker, .commitBootFlash:
            timeout = .seconds(90)
        default: timeout = .seconds(15)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[request.requestID] = PendingReply(attemptID: attemptID, continuation: continuation)
                timeouts[request.requestID] = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.finish(request.requestID, attemptID: attemptID, result: .failure(HelperFailure.serviceUnavailable))
                }
                guard let proxy = connection.remoteObjectProxyWithErrorHandler(
                    Self.errorHandler(client: self, requestID: request.requestID, attemptID: attemptID)) as? any HelperXPCProtocol else {
                    finish(request.requestID, attemptID: attemptID, result: .failure(HelperFailure.serviceUnavailable)); return
                }
                let reply = Self.replyHandler(client: self, requestID: request.requestID, attemptID: attemptID)
                if let source {
                    proxy.exchangeImage(bytes, source: source, withReply: reply)
                } else if let credentialFrame {
                    proxy.exchangeCredential(bytes, credential: credentialFrame, withReply: reply)
                } else { proxy.exchange(bytes, withReply: reply) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(request.requestID, attemptID: attemptID, result: .failure(CancellationError())) }
        }
    }

    // Foundation invokes these on its own queues. Constructing them in an explicitly
    // nonisolated context avoids Swift 6's inferred MainActor callback assertion.
    private nonisolated static func endHandler(client: AuthenticatedHelperClient, generation: UUID) -> @Sendable () -> Void {
        { [weak client] in Task { @MainActor in client?.connectionEnded(generation) } }
    }
    private nonisolated static func errorHandler(client: AuthenticatedHelperClient, requestID: UUID,
                                                 attemptID: UUID) -> @Sendable (any Error) -> Void {
        { [weak client] _ in
            Task { @MainActor in client?.finish(requestID, attemptID: attemptID, result: .failure(HelperFailure.serviceUnavailable)) }
        }
    }
    private nonisolated static func replyHandler(client: AuthenticatedHelperClient, requestID: UUID,
                                                 attemptID: UUID) -> @Sendable (Data) -> Void {
        { [weak client] data in
            let result: Result<HelperResponse, any Error>
            do {
                let response = try StrictEnvelope.decode(HelperResponse.self, from: data)
                guard response.requestID == requestID, response.version == HelperProtocolIdentity.version else {
                    throw HelperFailure.incompatibleProtocol
                }
                result = .success(response)
            } catch { result = .failure(error) }
            Task { @MainActor in client?.finish(requestID, attemptID: attemptID, result: result) }
        }
    }
}
