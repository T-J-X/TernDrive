import Foundation
import BootMediaKit
import DiskDomain
import OperationContracts

/// Neither source paths nor answer-file contents are stored in the operation journal.
public struct BootFlashRecord: Codable, Sendable {
    public let principal: HelperPrincipal
    public let plan: BootFlashPlan
    public var status: BootFlashStatus
}

public protocol BootFlashJournaling: Sendable {
    func saveBootFlash(_ record: BootFlashRecord) async throws
    func loadBootFlashes() async throws -> [BootFlashRecord]
}

/// Owns whole-device image writes across GUI disconnects. No accepted request is ever replayed.
public actor BootFlashCoordinator {
    private struct Pending: Sendable {
        let plan: BootFlashPlan
        let principal: HelperPrincipal
        let source: BootFlashSource
    }
    private struct AttemptKey: Hashable { let principal: HelperPrincipal; let requestID: UUID }
    private struct Attempt { let planID: UUID; let digest: String; var result: BootFlashLookup }
    private let journal: any BootFlashJournaling
    private let executor: any BootFlashExecuting
    private let authorization: any HelperAuthorizing
    private let catalog: @Sendable () async throws -> CatalogSnapshot
    private let isCurrentUserSession: @Sendable (HelperPrincipal) async -> Bool
    private let available: Bool
    private let now: @Sendable () -> Date
    private var healthy = false
    private var admission = false
    private var persistenceFailed = false
    private var pending: [UUID: Pending] = [:]
    private var expiryTasks: [UUID: Task<Void, Never>] = [:]
    private var records: [UUID: BootFlashRecord] = [:]
    private var attempts: [AttemptKey: Attempt] = [:]
    private var running: Task<Void, Never>?
    private var cancellation = Set<UUID>()

    public init(journal: any BootFlashJournaling, executor: any BootFlashExecuting,
                authorization: any HelperAuthorizing, available: Bool,
                catalog: @escaping @Sendable () async throws -> CatalogSnapshot,
                isCurrentUserSession: @escaping @Sendable (HelperPrincipal) async -> Bool,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.journal = journal; self.executor = executor; self.authorization = authorization
        self.available = available; self.catalog = catalog; self.isCurrentUserSession = isCurrentUserSession; self.now = now
    }

    public var blocksAdmission: Bool {
        !healthy || admission || running != nil || persistenceFailed || records.values.contains { !$0.status.resourcesReleased }
    }

    public func availability() -> BootFlashAvailability {
        .init(available: healthy && available && !persistenceFailed,
              supportedKinds: healthy && available && !persistenceFailed ? [.linuxHybrid, .windowsUEFIGPT, .windowsMBR, .isoFAT32GPT, .isoFAT32MBR] : [])
    }

    public func recover() async throws {
        guard !healthy, running == nil, pending.isEmpty else { throw HelperFailure.operationBusy }
        let loaded = try await journal.loadBootFlashes()
        guard loaded.count <= 1024 else { throw HelperFailure.persistenceFailure }
        for var record in loaded {
            guard records[record.status.id] == nil, record.status.planID == record.plan.id,
                  record.status.planDigest == record.plan.digest, record.plan.digest == (try record.plan.canonicalDigest()),
                  record.status.target == record.plan.target, record.principal.userID != 0 else {
                throw HelperFailure.persistenceFailure
            }
            let key = AttemptKey(principal: record.principal, requestID: record.status.requestID)
            guard attempts[key] == nil else { throw HelperFailure.persistenceFailure }
            if !record.status.phase.isTerminal || !record.status.resourcesReleased {
                record.status.phase = .outcomeUnknown
                record.status.failure = .outcomeUnknown
                // This executor has no child or filesystem worker. Process death closes all its FDs.
                // This says nothing about write completion, filesystem health, or safe physical removal.
                record.status.resourcesReleased = true
                try await journal.saveBootFlash(record)
            }
            records[record.status.id] = record
            attempts[key] = .init(planID: record.plan.id, digest: record.plan.digest, result: .operation(record.status))
        }
        healthy = true
    }

    public func discard(planID: UUID, principal: HelperPrincipal, sessionID: UUID) throws {
        guard let value = pending[planID] else { return }
        guard value.principal == principal, value.plan.clientSessionID == sessionID else {
            throw HelperFailure.unauthorizedSession
        }
        removePlan(planID)
    }

    public func disconnected(sessionID: UUID) {
        for id in pending.filter({ $0.value.plan.clientSessionID == sessionID }).map(\.key) { removePlan(id) }
    }

    private func removePlan(_ id: UUID) {
        pending.removeValue(forKey: id)
        expiryTasks.removeValue(forKey: id)?.cancel()
    }

    public func prepare(target: DiskIdentity, image: BootImageDescriptor, source: BootFlashSource,
                        requestID: UUID, principal: HelperPrincipal, sessionID: UUID, helperEpoch: UUID,
                        validateSession: @escaping @Sendable () async throws -> Void) async throws -> BootFlashPlan {
        guard healthy, available, !persistenceFailed else { throw HelperFailure.providerUnqualified }
        guard !blocksAdmission, pending.count < 4 else { throw HelperFailure.operationBusy }
        admission = true
        defer { admission = false }
        guard await isCurrentUserSession(principal), source.owner == principal.userID else { throw HelperFailure.unauthorizedSession }
        try image.validate()
        let snapshot = try await catalog()
        let (geometry, affected) = try Self.targetFacts(target, in: snapshot, epoch: helperEpoch)
        guard geometry.logicalSectorSize == 512, image.logicalByteCount <= geometry.sizeBytes,
              !image.kind.requiresExactTargetCapacity || image.logicalByteCount == geometry.sizeBytes,
              image.logicalByteCount == source.byteCount else { throw HelperFailure.planMismatch }
        try await executor.validateSource(source, image: image, geometry: geometry)
        try source.revalidate()
        let current = try await catalog()
        let (newGeometry, newAffected) = try Self.targetFacts(target, in: current, epoch: helperEpoch)
        guard current.revision == snapshot.revision, newGeometry == geometry, Set(affected) == Set(newAffected) else {
            throw HelperFailure.targetChanged
        }
        try await validateSession()
        let now = self.now()
        let clear = image.expectedTrailingClearByteCount(targetBytes: geometry.sizeBytes)
        var plan = BootFlashPlan(requestID: requestID, clientSessionID: sessionID, helperEpoch: helperEpoch,
            target: target, affectedIdentities: affected.sorted { $0.attachmentID.uuidString < $1.attachmentID.uuidString },
            geometry: geometry, topologyRevision: snapshot.revision, image: image, trailingClearByteCount: clear,
            createdAt: now, expiresAt: now.addingTimeInterval(300))
        plan.digest = try plan.canonicalDigest()
        // Enforce wire bounds before retaining a descriptor for a review the UI cannot receive.
        _ = try StrictEnvelope.encode(plan)
        pending[plan.id] = .init(plan: plan, principal: principal, source: source)
        let expiryID = plan.id
        expiryTasks[expiryID] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            await self?.removePlan(expiryID)
        }
        return plan
    }

    public func commit(planID: UUID, digest: String, requestID: UUID, principal: HelperPrincipal,
                       sessionID: UUID, authorization form: Data,
                       validateSession: @escaping @Sendable () async throws -> Void) async throws -> BootFlashStatus {
        let key = AttemptKey(principal: principal, requestID: requestID)
        if let previous = attempts[key] {
            guard previous.planID == planID, previous.digest == digest else { throw HelperFailure.requestIDConflict }
            switch previous.result {
            case let .operation(status): return records[status.id]?.status ?? status
            case let .rejected(error): throw error
            case .pending, .unknown: throw HelperFailure.outcomeUnknown
            }
        }
        guard healthy, available, !persistenceFailed else { throw HelperFailure.providerUnqualified }
        guard !blocksAdmission, records.count < 1024, attempts.count < 2048 else { throw HelperFailure.operationBusy }
        admission = true
        attempts[key] = .init(planID: planID, digest: digest, result: .pending)
        defer { admission = false }
        let value: Pending
        do {
            guard let candidate = pending[planID] else { throw HelperFailure.planExpired }
            guard candidate.principal == principal, candidate.plan.clientSessionID == sessionID else { throw HelperFailure.unauthorizedSession }
            guard candidate.plan.digest == digest else { throw HelperFailure.planMismatch }
            guard candidate.plan.expiresAt > now() else { throw HelperFailure.planExpired }
            value = candidate
            try await authorization.authorizeFormat(externalForm: form)
            guard await isCurrentUserSession(principal) else { throw HelperFailure.unauthorizedSession }
            try await validateSession()
            try await validateCurrent(value.plan)
            // Both catalog I/O and authorization suspend. A discarded review or ended
            // connection must remain revoked until the accepted intent is recorded.
            guard await isCurrentUserSession(principal) else { throw HelperFailure.unauthorizedSession }
            try await validateSession()
            guard let stillPending = pending[planID], stillPending.plan == value.plan,
                  stillPending.principal == principal, stillPending.source === value.source,
                  value.plan.expiresAt > now() else { throw HelperFailure.planExpired }
            try value.source.revalidate()
        } catch {
            let failure = error as? HelperFailure ?? .targetChanged
            attempts[key]?.result = .rejected(failure)
            throw failure
        }
        removePlan(planID)
        var record = BootFlashRecord(principal: principal, plan: value.plan,
            status: .init(requestID: requestID, planID: planID, planDigest: digest, target: value.plan.target,
                          totalBytes: value.plan.image.ranges.reduce(0) { $0 + $1.byteCount } + value.plan.trailingClearByteCount))
        records[record.status.id] = record
        do { try await journal.saveBootFlash(record) }
        catch {
            record.status.phase = .outcomeUnknown; record.status.failure = .persistenceFailure
            record.status.resourcesReleased = true
            records[record.status.id] = record
            attempts[key]?.result = .operation(record.status)
            persistenceFailed = true
            return record.status
        }
        attempts[key]?.result = .operation(record.status)
        let id = record.status.id
        running = Task { await run(id: id, source: value.source) }
        return record.status
    }

    public func lookup(requestID: UUID, planID: UUID, digest: String, principal: HelperPrincipal) throws -> BootFlashLookup {
        guard let attempt = attempts[.init(principal: principal, requestID: requestID)] else {
            // Read-only historical lookup survives a login/audit-session change for the same UID.
            // This grants no right to commit an old plan or control another session's active work.
            let historical = records.values.filter { $0.principal.userID == principal.userID && $0.status.requestID == requestID }
            guard historical.count <= 1 else { throw HelperFailure.requestIDConflict }
            guard let record = historical.first else { return .unknown }
            guard record.plan.id == planID, record.plan.digest == digest else { throw HelperFailure.requestIDConflict }
            return .operation(record.status)
        }
        guard attempt.planID == planID, attempt.digest == digest else { throw HelperFailure.requestIDConflict }
        if case let .operation(status) = attempt.result { return .operation(records[status.id]?.status ?? status) }
        return attempt.result
    }

    public func status(operationID: UUID, principal: HelperPrincipal) throws -> BootFlashStatus {
        guard let record = records[operationID], record.principal.userID == principal.userID else { throw HelperFailure.operationNotFound }
        return record.status
    }

    public func operations(principal: HelperPrincipal) -> [BootFlashStatus] {
        records.values.filter { $0.principal.userID == principal.userID }.sorted {
            if $0.status.resourcesReleased != $1.status.resourcesReleased { return !$0.status.resourcesReleased }
            return $0.plan.createdAt > $1.plan.createdAt
        }.prefix(64).map(\.status)
    }

    public func cancel(operationID: UUID, principal: HelperPrincipal) throws -> BootFlashStatus {
        let value = try status(operationID: operationID, principal: principal)
        guard !value.phase.isTerminal else { return value }
        guard records[operationID]?.principal == principal else { throw HelperFailure.unauthorizedSession }
        guard !value.mutationMayHaveBegun else { throw HelperFailure.cannotSafelyCancel }
        cancellation.insert(operationID)
        return value
    }

    /// Waits for the admitted operation's durable terminal recording, without starting work.
    public func waitForCompletion() async { await running?.value }

    /// Settles only already-ended descriptor ownership after a late OS unmount reply.
    /// It cannot write, mount, eject, replay, or turn an unknown result into success.
    public func reconcile(operationID: UUID, principal: HelperPrincipal) async throws -> BootFlashStatus {
        let current = try status(operationID: operationID, principal: principal)
        if current.resourcesReleased { return current }
        guard current.phase.isTerminal, running == nil, !admission,
              let record = records[operationID], record.principal == principal else { throw HelperFailure.operationBusy }
        admission = true
        defer { admission = false }
        try await executor.release(record.plan)
        guard !(await executor.hasRetainedResources()) else { throw HelperFailure.operationBusy }
        var settled = record
        settled.status.resourcesReleased = true
        try await journal.saveBootFlash(settled)
        records[operationID] = settled
        return settled.status
    }

    private func run(id: UUID, source: BootFlashSource) async {
        guard let original = records[id] else { return }
        defer { running = nil; cancellation.remove(id) }
        var final: BootFlashStatus.Phase = .ejected
        var failure: HelperFailure?
        do {
            try checkCancellation(id)
            try await validateCurrent(original.plan)
            try await transition(id, to: .unmounting)
            try await executor.prepare(original.plan, source: source)
            try checkCancellation(id)
            guard original.plan.expiresAt > now() else { throw HelperFailure.planExpired }
            try source.revalidate()
            // Set in memory before awaiting durable persistence, so cancellation cannot cross this boundary.
            try await transition(id, to: .writing, mutation: true)
            try await executor.write(original.plan, source: source, progress: { await self.progress(id, bytes: $0) })
            try await transition(id, to: .verifying)
            try await executor.verify(original.plan, source: source)
            try await transition(id, to: .ejecting)
            try await executor.eject(original.plan)
        } catch {
            failure = error as? HelperFailure ?? .outcomeUnknown
            if records[id]?.status.mutationMayHaveBegun == true { final = .failedAfterWrite }
            else if cancellation.contains(id) { final = .cancelledBeforeWrite; failure = nil }
            else { final = .failedBeforeWrite }
        }
        do { try await executor.release(original.plan) }
        catch { final = .outcomeUnknown; failure = .outcomeUnknown }
        let retained = await executor.hasRetainedResources()
        if retained { final = .outcomeUnknown; failure = .outcomeUnknown }
        guard var record = records[id] else { return }
        record.status.phase = final; record.status.failure = failure; record.status.resourcesReleased = !retained
        if final == .ejected { record.status.completedBytes = record.status.totalBytes }
        records[id] = record
        do { try await journal.saveBootFlash(record) }
        catch {
            persistenceFailed = true
            records[id]?.status.phase = .outcomeUnknown
            records[id]?.status.failure = .persistenceFailure
        }
    }

    private func transition(_ id: UUID, to phase: BootFlashStatus.Phase, mutation: Bool = false) async throws {
        guard var record = records[id] else { throw HelperFailure.operationNotFound }
        record.status.phase = phase
        if mutation { record.status.mutationMayHaveBegun = true }
        records[id] = record
        do { try await journal.saveBootFlash(record) }
        catch { persistenceFailed = true; throw HelperFailure.persistenceFailure }
    }

    private func progress(_ id: UUID, bytes: UInt64) {
        guard let current = records[id]?.status, bytes >= current.completedBytes, bytes <= current.totalBytes else { return }
        records[id]?.status.completedBytes = bytes
    }

    private func checkCancellation(_ id: UUID) throws {
        if cancellation.contains(id) { throw CancellationError() }
    }

    private func validateCurrent(_ plan: BootFlashPlan) async throws {
        guard plan.expiresAt > now() else { throw HelperFailure.planExpired }
        let snapshot = try await catalog()
        let (geometry, affected) = try Self.targetFacts(plan.target, in: snapshot, epoch: plan.helperEpoch)
        guard snapshot.revision == plan.topologyRevision, geometry == plan.geometry,
              Set(affected) == Set(plan.affectedIdentities) else { throw HelperFailure.targetChanged }
    }

    private static func targetFacts(_ target: DiskIdentity, in catalog: CatalogSnapshot,
                                    epoch: UUID) throws -> (DiskGeometry, [DiskIdentity]) {
        let decision = EligibilityPolicy.evaluate(target: target, scope: .wholeDisk, in: catalog)
        guard target.helperEpoch == epoch, catalog.observationsCurrent, decision.isEligible,
              let node = catalog.disk(id: target.attachmentID), node.kind == .physical,
              let geometry = node.geometry, geometry.sizeBytes <= 2 * 1_024 * 1_024 * 1_024 * 1_024,
              geometry.logicalSectorSize == 512, decision.affectedIdentities.count <= 128 else {
            throw HelperFailure.targetChanged
        }
        return (geometry, decision.affectedIdentities)
    }
}
