import BitLockerAccess
import DiskDomain
import Foundation
import OperationContracts

public enum BitLockerObservedState: Sendable {
    case mounted(MountIdentity), unmounted, externallyRemoved, failedBeforeMount(BitLockerAccessError), uncertain
}

/// An executor retains source capabilities and the worker until positively settled.
public protocol BitLockerExecuting: Sendable {
    func availability() async -> BitLockerAccessAvailability
    func prepare(target: DiskIdentity, operationID: UUID, userID: UInt32) async throws
    func mount(operationID: UUID, credential: BitLockerCredential) async throws -> MountIdentity
    func finish(operationID: UUID, ejectWhole: Bool) async throws
    func releaseFailedPreparation(operationID: UUID) async throws
    func hasRetainedResources() async -> Bool
    func reconcileStatus(operationID: UUID) async throws -> BitLockerObservedState
}
public extension BitLockerExecuting {
    func reconcileStatus(operationID: UUID) async throws -> BitLockerObservedState { .uncertain }
}

/// Serializes read-only unlock lifetime independently of GUI/XPC, with no persisted credential.
public actor BitLockerCoordinator {
    private let journal: any BitLockerJournaling
    private let executor: any BitLockerExecuting
    private let authorization: any HelperMountAuthorizing
    private let isCurrentUserSession: @Sendable (HelperPrincipal) async -> Bool
    private let bootSessionID: UUID?
    private let reconcileRecovered: (@Sendable (BitLockerRecord) async throws -> Void)?
    private var records: [UUID: BitLockerRecord] = [:]
    private var healthy = false
    private var admitting = false
    private var running: Task<Void, Never>?
    private var executorContextID: UUID?

    public init(journal: any BitLockerJournaling, executor: any BitLockerExecuting,
                authorization: any HelperMountAuthorizing,
                isCurrentUserSession: @escaping @Sendable (HelperPrincipal) async -> Bool,
                bootSessionID: UUID? = nil,
                reconcileRecovered: (@Sendable (BitLockerRecord) async throws -> Void)? = nil) {
        self.journal = journal; self.executor = executor; self.authorization = authorization
        self.isCurrentUserSession = isCurrentUserSession; self.bootSessionID = bootSessionID
        self.reconcileRecovered = reconcileRecovered
    }

    public var blocksAdmission: Bool {
        !healthy || admitting || running != nil || records.values.contains { $0.resourcesMayExist || $0.phase == .outcomeUnknown }
    }
    public var permitsHealthInspection: Bool {
        healthy && !admitting && running == nil && !records.values.contains { $0.phase == .outcomeUnknown }
    }
    public func availability() async -> BitLockerAccessAvailability {
        guard healthy else { return .unavailable(.helperUnavailable) }
        return await executor.availability()
    }

    /// Recovery marks live historical work uncertain and never invokes a mount provider.
    public func recover() async throws {
        guard !healthy, !admitting, records.isEmpty, running == nil else { throw HelperFailure.operationBusy }
        admitting = true
        defer { admitting = false }
        let loaded = try await journal.load()
        guard loaded.count <= 1024, loaded.count(where: Self.mayRetainResources) <= 128 else {
            throw HelperFailure.persistenceFailure
        }
        for var record in loaded {
            guard records.count < 1024, records[record.operationID] == nil else { throw HelperFailure.persistenceFailure }
            if Self.mayRetainResources(record) {
                record.phase = .outcomeUnknown; record.resourcesMayExist = true; record.failure = .outcomeUnknown
                if let previous = record.bootSessionID, let bootSessionID, previous != bootSessionID,
                   let reconcileRecovered, (try? await reconcileRecovered(record)) != nil {
                    record.phase = .externallyRemoved; record.resourcesMayExist = false; record.failure = nil
                }
                try await journal.save(record)
            }
            records[record.operationID] = record
        }
        healthy = true
    }

    /// Typed errors here precede durable acceptance. Accepted worker failures return a recorded status.
    public func begin(target: DiskIdentity, credential: BitLockerCredential, authorization form: Data,
                      requestID: UUID, principal: HelperPrincipal,
                      validateSession: @Sendable () async throws -> Void) async throws -> BitLockerAccessStatus {
        if let old = records.values.first(where: { $0.requestID == requestID && $0.principal == principal }) {
            guard old.target == target else { throw BitLockerAccessError.attachmentChanged }
            return snapshot(old)
        }
        guard healthy else { throw BitLockerAccessError.unavailable }
        guard !blocksAdmission, records.count < 1024 else { throw BitLockerAccessError.busy }
        guard principal.userID > 0 else { throw BitLockerAccessError.unavailable }
        admitting = true
        defer { admitting = false }
        guard await executor.availability() == .available else { throw BitLockerAccessError.unavailable }
        try await authorization.authorizeMount(externalForm: form)
        guard await isCurrentUserSession(principal) else { throw HelperFailure.authorizationDenied }
        try await validateSession()
        let record = BitLockerRecord(operationID: UUID(), requestID: requestID, principal: principal,
                                     target: target, bootSessionID: bootSessionID)
        try await persist(record)
        let task = Task { await self.execute(record.operationID, credential: credential) }
        running = task
        await task.value
        running = nil
        return snapshot(records[record.operationID]!)
    }

    public func status(requestID: UUID, principal: HelperPrincipal) async throws -> BitLockerAccessStatus? {
        guard var record = records.values.first(where: { $0.requestID == requestID && mayRead($0, principal) }) else { return nil }
        guard healthy, !admitting, running == nil,
              [.outcomeUnknown, .mounted, .unmounted].contains(record.phase) else { return snapshot(record) }
        // Reconciliation can suspend for kernel observations and journal writes.
        // Reserve the same admission slot as finish so a stale observation cannot
        // overwrite a concurrent unmount/eject transition.
        admitting = true
        defer { admitting = false }
        if record.phase == .outcomeUnknown,
           let previous = record.bootSessionID, let bootSessionID, previous != bootSessionID,
           let reconcileRecovered, (try? await reconcileRecovered(record)) != nil {
            record.phase = .externallyRemoved; record.resourcesMayExist = false; record.failure = nil
            try await persist(record)
        }
        if executorContextID == record.operationID, [.mounted, .unmounted, .outcomeUnknown].contains(record.phase) {
            let previous = record.status
            switch (try? await executor.reconcileStatus(operationID: record.operationID)) ?? .uncertain {
            case .mounted(let mount):
                guard mount.disk == record.target, mount.accessMode == .readOnly,
                      mount.ownerUserID == principal.userID else { throw BitLockerAccessError.outcomeUnknown }
                record.phase = .mounted; record.mount = mount; record.resourcesMayExist = true; record.failure = nil
            case .unmounted:
                record.phase = .unmounted; record.resourcesMayExist = false; record.failure = nil
            case .externallyRemoved:
                record.phase = .externallyRemoved; record.resourcesMayExist = false; record.failure = nil
            case .failedBeforeMount(let failure):
                record.phase = .failedBeforeMount; record.resourcesMayExist = false; record.failure = failure
            case .uncertain:
                if record.phase == .unmounted, !record.resourcesMayExist {
                    // A read-only refresh cannot recreate capabilities already
                    // positively released. Withdraw the stale eject context instead.
                    executorContextID = nil
                } else {
                    record.phase = .outcomeUnknown; record.resourcesMayExist = true; record.failure = .outcomeUnknown
                }
            }
            if record.status != previous { try await persist(record) }
        }
        return snapshot(record)
    }
    public func listStatuses(principal: HelperPrincipal) -> [BitLockerAccessStatus] {
        let owned = records.values.filter { mayRead($0, principal) }
        let retained = owned.filter { $0.resourcesMayExist || $0.phase == .outcomeUnknown }
            .sorted { $0.operationID.uuidString < $1.operationID.uuidString }
        let history = owned.filter { !$0.resourcesMayExist && $0.phase != .outcomeUnknown }
            .sorted { $0.operationID.uuidString < $1.operationID.uuidString }.prefix(max(0, 128 - retained.count))
        return (retained + history).map(snapshot)
    }

    private func mayRead(_ record: BitLockerRecord, _ principal: HelperPrincipal) -> Bool {
        record.principal == principal || (record.principal.userID == principal.userID &&
            record.bootSessionID != nil && bootSessionID != nil && record.bootSessionID != bootSessionID)
    }

    private static func mayRetainResources(_ record: BitLockerRecord) -> Bool {
        record.resourcesMayExist || [.preparing, .unlocking, .mounted, .unmounting, .ejecting, .outcomeUnknown].contains(record.phase)
    }

    private func snapshot(_ record: BitLockerRecord) -> BitLockerAccessStatus {
        .init(operationID: record.operationID, requestID: record.requestID, target: record.target,
              phase: record.phase, mount: record.mount, failure: record.failure,
              canEject: healthy && executorContextID == record.operationID &&
                [.mounted, .unmounted, .outcomeUnknown].contains(record.phase))
    }

    public func finish(operationID: UUID, ejectWhole: Bool = false,
                       principal: HelperPrincipal) async throws -> BitLockerAccessStatus {
        guard let record = records[operationID], record.principal == principal else { throw HelperFailure.operationNotFound }
        if record.phase == .ejected || (!ejectWhole && record.phase == .unmounted) { return snapshot(record) }
        guard healthy, !admitting, running == nil,
              executorContextID == operationID,
              record.phase == .mounted || record.phase == .unmounted || record.phase == .outcomeUnknown else {
            throw BitLockerAccessError.busy
        }
        guard !records.values.contains(where: { $0.operationID != operationID && $0.resourcesMayExist }) else {
            throw BitLockerAccessError.busy
        }
        admitting = true
        defer { admitting = false }
        try await transition(operationID, phase: ejectWhole ? .ejecting : .unmounting, resources: true)
        do {
            try await executor.finish(operationID: operationID, ejectWhole: ejectWhole)
            guard !(await executor.hasRetainedResources()) else { throw BitLockerAccessError.outcomeUnknown }
            try await transition(operationID, phase: ejectWhole ? .ejected : .unmounted, resources: false)
        } catch {
            try? await transition(operationID, phase: .outcomeUnknown, resources: true, failure: .outcomeUnknown)
        }
        return snapshot(records[operationID]!)
    }

    private func execute(_ operationID: UUID, credential: BitLockerCredential) async {
        guard let record = records[operationID] else { healthy = false; return }
        // A new startup supersedes a released operation's transient eject context.
        // No historical journal record restores this authority after a restart.
        executorContextID = operationID
        do {
            try await transition(operationID, phase: .unlocking, resources: true)
            try await executor.prepare(target: record.target, operationID: operationID, userID: record.principal.userID)
            let mount = try await executor.mount(operationID: operationID, credential: credential)
            guard mount.disk == record.target, mount.accessMode == .readOnly,
                  mount.ownerUserID == record.principal.userID else { throw BitLockerAccessError.outcomeUnknown }
            var mounted = records[operationID]!
            mounted.mount = mount; mounted.phase = .mounted; mounted.resourcesMayExist = true
            try await persist(mounted)
        } catch {
            do {
                try await executor.releaseFailedPreparation(operationID: operationID)
                guard !(await executor.hasRetainedResources()) else { throw BitLockerAccessError.outcomeUnknown }
                try await transition(operationID, phase: .failedBeforeMount, resources: false,
                                     failure: (error as? BitLockerAccessError) ?? .unsupportedVolume)
            } catch {
                try? await transition(operationID, phase: .outcomeUnknown, resources: true, failure: .outcomeUnknown)
            }
        }
    }

    private func transition(_ operationID: UUID, phase: BitLockerAccessStatus.Phase,
                            resources: Bool, failure: BitLockerAccessError? = nil) async throws {
        guard var record = records[operationID] else { throw HelperFailure.operationNotFound }
        record.phase = phase; record.resourcesMayExist = resources; record.failure = failure
        try await persist(record)
    }
    private func persist(_ record: BitLockerRecord) async throws {
        do { try await journal.save(record) }
        catch {
            healthy = false
            if var previous = records[record.operationID] {
                previous.phase = .outcomeUnknown; previous.resourcesMayExist = true; previous.failure = .outcomeUnknown
                records[record.operationID] = previous
            }
            throw HelperFailure.persistenceFailure
        }
        records[record.operationID] = record
    }
}
