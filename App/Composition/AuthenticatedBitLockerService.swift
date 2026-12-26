import BitLockerAccess
import DiskDomain
import Foundation
import HelperClient
import OperationContracts

/// Owns authenticated transport and transient authorization. Credentials are never persisted here.
@MainActor
final class AuthenticatedBitLockerService: BitLockerAccessServicing {
    private let client = AuthenticatedHelperClient()
    private let authorization = FormatAuthorization()
    private var leases: [UUID: UUID] = [:]
    private var connecting: Task<Void, any Error>?
    private var stopped = false

    private func connect() async throws {
        guard !stopped else { throw HelperFailure.serviceUnavailable }
        if client.sessionID != nil { return }
        if let connecting { return try await connecting.value }
        let task = Task { _ = try await client.connect() }
        connecting = task
        defer { connecting = nil }
        try await task.value
        guard !stopped else { client.disconnect(); throw HelperFailure.serviceUnavailable }
    }

    func availability() async -> BitLockerAccessAvailability {
        do {
            try await connect()
            guard case let .bitLockerAvailability(value) = try await client.request(.bitLockerAvailability) else {
                return .unavailable(.helperUnavailable)
            }
            return value
        } catch { return .unavailable(.helperUnavailable) }
    }

    func unlockReadOnly(requestID: UUID, target: DiskIdentity,
                        credential: BitLockerCredential) async throws -> BitLockerAccessStatus {
        // Failures before sending cannot have admitted a mount.
        do { try await connect() } catch { throw BitLockerAccessError.unavailable }
        guard leases[requestID] == nil else { throw BitLockerAccessError.outcomeUnknown }
        let lease: FormatAuthorizationLease
        do { lease = try await authorization.requestMountRight() }
        catch { throw BitLockerAccessError.unavailable }
        guard !stopped, !Task.isCancelled else {
            await authorization.release(lease.id)
            throw BitLockerAccessError.unavailable
        }
        leases[requestID] = lease.id
        let response: HelperResponseBody
        do {
            response = try await client.unlockBitLocker(requestID: requestID, target: target,
                authorization: lease.externalForm, credential: credential)
        } catch {
            // A lost reply is never interpreted as a pre-admission refusal and is never resent.
            throw BitLockerAccessError.outcomeUnknown
        }
        switch response {
        case let .bitLockerStatus(status?):
            guard status.requestID == requestID, status.target == target else {
                throw BitLockerAccessError.outcomeUnknown
            }
            await settleAuthorization(status)
            return status
        case let .bitLockerFailure(error):
            if error != .outcomeUnknown { await release(requestID) }
            throw error
        case let .failure(failure):
            let refusal: BitLockerAccessError
            switch failure {
            case .operationBusy, .maintenanceMode: refusal = .busy
            case .targetChanged: refusal = .attachmentChanged
            case .malformedRequest, .incompatibleProtocol, .unauthorizedSession, .authorizationDenied,
                 .providerUnqualified: refusal = .unavailable
            default: throw BitLockerAccessError.outcomeUnknown
            }
            await release(requestID)
            throw refusal
        default: throw BitLockerAccessError.outcomeUnknown
        }
    }

    func status(requestID: UUID) async throws -> BitLockerAccessStatus? {
        try await connect()
        let response = try await client.request(.bitLockerStatus(requestID: requestID))
        if case let .bitLockerFailure(error) = response { throw error }
        guard case let .bitLockerStatus(status) = response,
              status == nil || status?.requestID == requestID else { throw BitLockerAccessError.outcomeUnknown }
        if let status { await settleAuthorization(status) }
        return status
    }

    func listStatuses() async throws -> [BitLockerAccessStatus] {
        try await connect()
        let response = try await client.request(.bitLockerOperations)
        if case let .bitLockerFailure(error) = response { throw error }
        guard case let .bitLockerOperations(statuses) = response, statuses.count <= 256,
              Set(statuses.map(\.operationID)).count == statuses.count,
              Set(statuses.map(\.requestID)).count == statuses.count else { throw BitLockerAccessError.outcomeUnknown }
        for status in statuses { await settleAuthorization(status) }
        return statuses
    }

    func unmount(operationID: UUID) async throws -> BitLockerAccessStatus {
        try await finish(operationID: operationID, ejectWhole: false)
    }

    func eject(operationID: UUID) async throws -> BitLockerAccessStatus {
        try await finish(operationID: operationID, ejectWhole: true)
    }

    private func finish(operationID: UUID, ejectWhole: Bool) async throws -> BitLockerAccessStatus {
        try await connect()
        let response = try await client.request(.unmountBitLocker(operationID: operationID, ejectWhole: ejectWhole))
        if case let .bitLockerFailure(error) = response { throw error }
        guard case let .bitLockerStatus(status?) = response, status.operationID == operationID else {
            throw BitLockerAccessError.outcomeUnknown
        }
        await settleAuthorization(status)
        return status
    }

    private func settleAuthorization(_ status: BitLockerAccessStatus) async {
        // The helper rechecks authorization before entering unlocking; no secret or bearer is journaled.
        guard status.phase != .preparing, status.phase != .outcomeUnknown else { return }
        await release(status.requestID)
    }

    private func release(_ requestID: UUID) async {
        if let id = leases.removeValue(forKey: requestID) { await authorization.release(id) }
    }

    func stop() async {
        stopped = true
        connecting?.cancel()
        if let connecting { _ = try? await connecting.value }
        connecting = nil
        client.disconnect()
        for requestID in Array(leases.keys) { await release(requestID) }
    }
}
