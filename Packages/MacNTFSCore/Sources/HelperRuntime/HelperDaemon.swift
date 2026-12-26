import Foundation
import Security
import Synchronization
import DiskDiscovery
import OperationContracts
import BitLockerAccess
import LocalTrust

final class ConnectionEndpoint: NSObject, HelperXPCProtocol, Sendable {
    let connectionID: UUID
    let principal: HelperPrincipal
    let coordinator: OperationCoordinator
    private let inFlight = Mutex(0)
    init(connectionID: UUID, principal: HelperPrincipal, coordinator: OperationCoordinator) {
        self.connectionID = connectionID; self.principal = principal; self.coordinator = coordinator
    }
    func exchange(_ requestData: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        receive(requestData, credentialFrame: nil, sourceHandle: nil, withReply: reply)
    }
    func exchangeCredential(_ requestData: Data, credential: Data,
                            withReply reply: @escaping @Sendable (Data) -> Void) {
        receive(requestData, credentialFrame: credential, sourceHandle: nil, withReply: reply)
    }
    func exchangeImage(_ requestData: Data, source: FileHandle,
                       withReply reply: @escaping @Sendable (Data) -> Void) {
        receive(requestData, credentialFrame: nil, sourceHandle: source, withReply: reply)
    }
    private func receive(_ requestData: Data, credentialFrame: Data?, sourceHandle: FileHandle?,
                         withReply reply: @escaping @Sendable (Data) -> Void) {
        let admitted = inFlight.withLock { count in
            guard count < TransportLimits.outstandingRequests else { return false }
            count += 1; return true
        }
        guard admitted else { reply(Self.failure()); return }
        // Size is checked before decoding or creating asynchronous work.
        guard requestData.count <= TransportLimits.messageBytes else {
            inFlight.withLock { $0 -= 1 }; reply(Self.failure()); return
        }
        let request: HelperRequest
        let credential: BitLockerCredential?
        let source: BootFlashSource?
        var decodedRequestID: UUID?
        do {
            request = try StrictEnvelope.decode(HelperRequest.self, from: requestData)
            decodedRequestID = request.requestID
            if case .prepareBootFlash = request.body {
                guard let sourceHandle else { throw HelperFailure.malformedRequest }
                source = try BootFlashSource(duplicating: sourceHandle.fileDescriptor, owner: principal.userID)
            } else {
                guard sourceHandle == nil else { throw HelperFailure.malformedRequest }
                source = nil
            }
            if case .unlockBitLocker = request.body {
                guard let credentialFrame, credentialFrame.count <= 1032 else { throw HelperFailure.malformedRequest }
                credential = try BitLockerCredential(transientTransportFrame: credentialFrame)
            } else {
                guard credentialFrame == nil else { throw HelperFailure.malformedRequest }
                credential = nil
            }
        }
        catch {
            inFlight.withLock { $0 -= 1 }
            // A structurally decoded attempt gets its own refusal. A random ID
            // here would turn a known descriptor/credential rejection into an
            // apparent transport failure in the authenticated client.
            reply(Self.failure(requestID: decodedRequestID ?? UUID())); return
        }
        Task {
            defer { inFlight.withLock { $0 -= 1 } }
            let response = await coordinator.handle(request, connectionID: connectionID, principal: principal, credential: credential, bootSource: source)
            do { reply(try StrictEnvelope.encode(response)) }
            catch { reply(Self.failure(requestID: request.requestID)) }
        }
    }
    private static func failure(requestID: UUID = UUID()) -> Data {
        // This closed constant-size shape has no failure-prone data input.
        (try? StrictEnvelope.encode(HelperResponse(requestID: requestID, body: .failure(.malformedRequest)))) ?? Data()
    }
}

/// Narrow lifetime holder for Foundation's thread-safe connection invalidation.
/// Configuration stays entirely in the listener callback before resume. The only cross-thread
/// operations are activation and invalidation; the raw connection is never exposed. Registry mutation uses Mutex.
/// Foundation does not import NSXPCConnection as Sendable, despite its callback-based lifetime.
private final class ConnectionLifetime: @unchecked Sendable {
    private let connection: NSXPCConnection
    init(_ connection: NSXPCConnection) { self.connection = connection }
    func invalidate() { connection.invalidate() }
    func resume() { connection.resume() }
}

/// Foundation performs the code-signing requirement check on every incoming message.
public final class HelperListenerDelegate: NSObject, NSXPCListenerDelegate, Sendable {
    private let clientRequirement: String
    private let coordinator: OperationCoordinator
    private let connections = Mutex<[UUID: ConnectionLifetime]>([:])

    public init(clientRequirement: String, coordinator: OperationCoordinator) throws {
        var parsed: SecRequirement?
        guard PeerSigningPolicy.isSpecific(clientRequirement, peer: .application),
              SecRequirementCreateWithString(clientRequirement as CFString, [], &parsed) == errSecSuccess else {
            throw HelperFailure.signingNotConfigured
        }
        self.clientRequirement = clientRequirement; self.coordinator = coordinator
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier != 0 else { return false }
        let id = UUID()
        let lifetime = ConnectionLifetime(connection)
        let admitted = connections.withLock { entries in
            guard entries.count < TransportLimits.connections else { return false }
            entries[id] = lifetime; return true
        }
        guard admitted else { return false }
        let principal = HelperPrincipal(userID: connection.effectiveUserIdentifier,
                                        auditSessionID: UInt32(bitPattern: connection.auditSessionIdentifier))
        connection.setCodeSigningRequirement(clientRequirement)
        connection.exportedInterface = HelperProtocolIdentity.interface()
        connection.exportedObject = ConnectionEndpoint(connectionID: id, principal: principal, coordinator: coordinator)
        connection.invalidationHandler = { [weak self] in self?.ended(id) }
        connection.interruptionHandler = { [weak self] in self?.ended(id) }
        Task {
            do {
                try await coordinator.opened(connectionID: id, principal: principal)
                // Invalidation may arrive while actor admission is suspended. Do not leave
                // an admitted ghost connection after its earlier disconnect callback ran.
                if connections.withLock({ $0[id] != nil }) { lifetime.resume() }
                else { await coordinator.disconnected(connectionID: id) }
            } catch { ended(id) }
        }
        return true
    }

    private func ended(_ id: UUID) {
        let lifetime = connections.withLock { $0.removeValue(forKey: id) }
        lifetime?.invalidate()
        Task { await coordinator.disconnected(connectionID: id) }
    }

}

/// Entrypoint for the bundled ServiceManagement executable. Configuration failure never weakens identity.
@MainActor public enum HelperDaemon {
    public static func run() async throws {
        guard let requirement = Bundle.main.object(forInfoDictionaryKey: "MacNTFSClientRequirement") as? String,
              !requirement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw HelperFailure.signingNotConfigured }
        guard PeerSigningPolicy.isSpecific(requirement, peer: .application) else { throw HelperFailure.signingNotConfigured }
        let helperRequirement = requirement.replacingOccurrences(of: "identifier \"personal.macntfs.app\"", with: "identifier \"personal.macntfs.helper\"")
        try await ProtectedInstallation.shared.validate(role: .helper, appRequirement: requirement, helperRequirement: helperRequirement)
        let epoch = UUID()
        try await HelperStartupReceipt.shared.recordStarted(epoch: epoch)
        let authorization = ScopedAuthorization()
        try await authorization.provisionFormatRight()
        try await authorization.provisionMountRights()
        let journal = try await OperationJournal.production()
        let discovery = DiskCatalog(helperEpoch: epoch)
        let configuration = try await ReviewedLocalProvider.shared.configuration()
        let planner = FreshNTFSPlanning(discovery: discovery, configuration: configuration)
        let executor = FreshNTFSExecutor(planner: planner, configuration: configuration)
        let allMountProviders = await ReviewedExistingMountProviders.configurations()
        let mountProviders = allMountProviders.filter { $0.backend != .bitlockerReadOnly }
        let mountExecutor = ExistingVolumeMountExecutorPool(providers: mountProviders,
                                                       observe: { await discovery.refresh() })
        let mountRecovery = ExistingMountRecovery(observe: { await discovery.refresh() })
        let bootSessionID = try await mountRecovery.bootSessionID()
        let existingMounts = ExistingMountCoordinator(journal: journal, executor: mountExecutor,
            authorization: authorization, clientRequirement: requirement,
            providerBuilds: Array(Set(mountProviders.map(\.build))),
            capabilities: mountProviders.flatMap(\.capabilities),
            currentAttachments: {
                let snapshot = await discovery.refresh()
                guard snapshot.observationsCurrent, snapshot.protectionComplete else { throw HelperFailure.targetChanged }
                return snapshot.disks.map(\.identity)
            },
            isCurrentUserSession: { await authorization.isCurrentUserSession($0) },
            bootSessionID: bootSessionID,
            reconcileRecovered: { try await mountRecovery.reconcile($0) },
            currentCatalog: { await discovery.refresh() })
        let bitLockerJournal = try await BitLockerJournal.production()
        let bitLockerExecutor = BitLockerMountExecutor(
            configuration: allMountProviders.first { $0.backend == .bitlockerReadOnly },
            observe: { await discovery.refresh() })
        let bitLocker = BitLockerCoordinator(journal: bitLockerJournal, executor: bitLockerExecutor,
            authorization: authorization,
            isCurrentUserSession: { await authorization.isCurrentUserSession($0) },
            bootSessionID: bootSessionID,
            reconcileRecovered: { try await mountRecovery.reconcileBitLocker($0) })
        let qualification = FreshNTFSOwnedImageQualification(configuration: configuration,
            existingProvider: mountProviders.first { $0.backend == .ntfsReadWrite })
        let qualifyOwnedImage: (@Sendable (UInt32) async throws -> Data)? = configuration.hostIsQualified
            ? { @Sendable userID in try await qualification.run(userID: userID) } : nil
        let driveHealth = DriveHealthExecutor(configuration: ReviewedDriveHealthProvider.configuration,
                                              observe: { await discovery.refresh() })
        let bootFlashExecutor = BootFlashExecutor(observe: { await discovery.refresh() })
        let bootFlash = BootFlashCoordinator(journal: journal, executor: bootFlashExecutor,
            authorization: authorization, available: ReviewedBootFlashWriter.available,
            catalog: { await discovery.refresh() },
            isCurrentUserSession: { await authorization.isCurrentUserSession($0) })
        let coordinator = OperationCoordinator(journal: journal, planner: planner,
                                               authorization: authorization, executor: executor,
                                               helperEpoch: epoch, qualifyOwnedImage: qualifyOwnedImage,
                                               reconcileOwnedImage: { try await qualification.reconcile() },
                                               prepareMaintenance: { try await HelperStartupReceipt.shared.recordQuiesced(epoch: epoch) },
                                               mutationAvailable: configuration.hostIsQualified,
                                               existingMounts: existingMounts,
                                               inspectDriveHealth: { try await driveHealth.inspect(target: $0) },
                                               bitLocker: bitLocker, bootFlash: bootFlash)
        try await coordinator.recover()
        let delegate = try HelperListenerDelegate(clientRequirement: requirement, coordinator: coordinator)
        let listener = NSXPCListener(machServiceName: HelperProtocolIdentity.serviceName)
        listener.delegate = delegate
        listener.resume()
        while !Task.isCancelled {
            try await Task.sleep(for: .seconds(60))
            withExtendedLifetime((listener, delegate)) {}
        }
        listener.invalidate()
        await discovery.stop()
    }
}
