import BootMediaKit
import Darwin
import DiskDomain
import Foundation
import OperationContracts
import Synchronization
import Testing
@testable import HelperRuntime

// These fixtures never open a disk or invoke the real executor. Only a newly
// created ordinary file exercises the descriptor boundary.
private actor FlashGate {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if open { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        open = true
        let pending = waiters; waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

private actor FlashEnvironment {
    var snapshot: CatalogSnapshot
    var sessionValid = true
    var connectionValid = true
    var pauseCatalog = false
    let catalogEntered = FlashGate(), catalogProceed = FlashGate()
    init(epoch: UUID = UUID()) {
        let whole = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                                 bsdName: "disk997", registryEntryID: 997)
        snapshot = .init(revision: 1, disks: [
            .init(identity: whole, displayName: "Pure boot fixture", kind: .physical,
                  geometry: .init(sizeBytes: 16_777_216, logicalSectorSize: 512, physicalSectorSize: 4096),
                  isInternal: false, isRemovable: true, isWritable: true, topologyComplete: true)
        ], protectionComplete: true, observationsCurrent: true)
    }
    func catalog() async -> CatalogSnapshot {
        if pauseCatalog { await catalogEntered.release(); await catalogProceed.wait() }
        return snapshot
    }
    func setPauseCatalog() { pauseCatalog = true }
    func changeTopology() {
        snapshot = .init(revision: snapshot.revision + 1, disks: snapshot.disks,
                         protectionComplete: true, observationsCurrent: true)
    }
    func replaceAttachment() {
        let identity = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1,
                                    bsdName: "disk997", registryEntryID: 998)
        snapshot = .init(revision: snapshot.revision + 1, disks: [
            .init(identity: identity, displayName: "Replacement fixture", kind: .physical,
                  geometry: .init(sizeBytes: 16_777_216, logicalSectorSize: 512, physicalSectorSize: 4096),
                  isInternal: false, isRemovable: true, isWritable: true, topologyComplete: true)
        ], protectionComplete: true, observationsCurrent: true)
    }
    func invalidateSession() { sessionValid = false }
    func disconnect() { connectionValid = false }
    func validateSession() throws { if !connectionValid { throw HelperFailure.unauthorizedSession } }
    func currentSession() -> Bool { sessionValid }
}

private actor FlashJournal: BootFlashJournaling {
    var records: [UUID: BootFlashRecord] = [:]
    var history: [BootFlashStatus] = []
    var failingPhase: BootFlashStatus.Phase?
    let writingEntered = FlashGate(), writingProceed = FlashGate()
    var pauseWriting = false
    func configure(failing: BootFlashStatus.Phase? = nil, pauseWriting: Bool = false) {
        failingPhase = failing; self.pauseWriting = pauseWriting
    }
    func saveBootFlash(_ record: BootFlashRecord) async throws {
        history.append(record.status)
        if record.status.phase == .writing && pauseWriting {
            await writingEntered.release(); await writingProceed.wait()
        }
        if record.status.phase == failingPhase { throw HelperFailure.persistenceFailure }
        records[record.status.id] = record
    }
    func loadBootFlashes() -> [BootFlashRecord] { Array(records.values) }
    func seed(_ record: BootFlashRecord) { records[record.status.id] = record }
}

private actor FlashAuthorization: HelperAuthorizing {
    let entered = FlashGate(), proceed = FlashGate()
    var pause = false
    var calls = 0
    func setPause() { pause = true }
    func authorizeFormat(externalForm: Data) async throws {
        calls += 1
        if pause { await entered.release(); await proceed.wait() }
        guard externalForm == Data([1]) else { throw HelperFailure.authorizationDenied }
    }
}

private actor FlashExecutor: BootFlashExecuting {
    let validationEntered = FlashGate(), validationProceed = FlashGate()
    let preparationEntered = FlashGate(), preparationProceed = FlashGate()
    let writeEntered = FlashGate(), writeProceed = FlashGate()
    let releaseEntered = FlashGate(), releaseProceed = FlashGate()
    var pauseValidation = false, pausePreparation = false, pauseWrite = false, pauseRelease = false
    var retainAfterRelease = false
    var failWrite = false
    var validations = 0, preparations = 0, writes = 0, verifications = 0, ejections = 0, releases = 0
    func configure(validation: Bool = false, preparation: Bool = false, write: Bool = false,
                   release: Bool = false, retain: Bool = false, failWrite: Bool = false) {
        pauseValidation = validation; pausePreparation = preparation; pauseWrite = write; pauseRelease = release
        retainAfterRelease = retain; self.failWrite = failWrite
    }
    func validateSource(_ source: BootFlashSource, image: BootImageDescriptor, geometry: DiskGeometry) async {
        validations += 1
        if pauseValidation { await validationEntered.release(); await validationProceed.wait() }
    }
    func prepare(_ plan: BootFlashPlan, source: BootFlashSource) async {
        preparations += 1
        if pausePreparation { await preparationEntered.release(); await preparationProceed.wait() }
    }
    func write(_ plan: BootFlashPlan, source: BootFlashSource,
               progress: @escaping @Sendable (UInt64) async -> Void) async throws {
        writes += 1
        if pauseWrite { await writeEntered.release(); await writeProceed.wait() }
        if failWrite { throw HelperFailure.targetChanged }
        await progress(512)
        await progress(0) // A stale callback must not move progress backwards.
        await progress(UInt64.max) // Neither may an invalid callback inflate progress.
    }
    func verify(_ plan: BootFlashPlan, source: BootFlashSource) { verifications += 1 }
    func eject(_ plan: BootFlashPlan) { ejections += 1 }
    func release(_ plan: BootFlashPlan) async {
        releases += 1
        if pauseRelease { await releaseEntered.release(); await releaseProceed.wait() }
    }
    func hasRetainedResources() -> Bool { retainAfterRelease }
}

private final class FlashFile: Sendable {
    let directory: URL, url: URL, source: BootFlashSource
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("terndrive-boot-policy-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        url = directory.appendingPathComponent("owned-source.bin")
        try Data(repeating: 0x5a, count: 4096).write(to: url, options: .withoutOverwriting)
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw HelperFailure.serviceUnavailable }
        defer { Darwin.close(descriptor) }
        source = try BootFlashSource(duplicating: descriptor, owner: getuid())
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
    func changeBytes() throws {
        let descriptor = Darwin.open(url.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw HelperFailure.serviceUnavailable }
        defer { Darwin.close(descriptor) }
        var byte: UInt8 = 0xa5
        guard pwrite(descriptor, &byte, 1, 0) == 1 else { throw HelperFailure.serviceUnavailable }
    }
}

private final class FlashClock: Sendable {
    let value = Mutex(Date())
    func get() -> Date { value.withLock { $0 } }
    func set(_ date: Date) { value.withLock { $0 = date } }
}

private struct FlashParentBoundary: OperationJournaling, HelperPlanning, HelperAuthorizing, HelperExecuting {
    let environment: FlashEnvironment
    func load() -> [JournalRecord] { [] }
    func save(_ record: JournalRecord) {}
    func catalog() async -> CatalogSnapshot { await environment.catalog() }
    func prepare(_ draft: FormatDraft, requestID: UUID, sessionID: UUID, helperEpoch: UUID,
                 now: Date) throws -> PreparedOperation { throw HelperFailure.providerUnqualified }
    func revalidate(_ plan: PreparedOperation) {}
    func authorizeFormat(externalForm: Data) {}
    func prepare(_ plan: PreparedOperation) {}
    func mutate(_ plan: PreparedOperation) { Issue.record("Format executor must not run in a boot-media test") }
    func verify(_ plan: PreparedOperation) {}
    func release(_ plan: PreparedOperation) {}
}

private struct FlashHarness: Sendable {
    let file: FlashFile
    let environment: FlashEnvironment
    let journal: FlashJournal
    let executor: FlashExecutor
    let authorization: FlashAuthorization
    let coordinator: BootFlashCoordinator
    let principal = HelperPrincipal(userID: getuid(), auditSessionID: 7)
    let session = UUID()
    let clock: FlashClock
    let image = BootImageDescriptor(kind: .linuxHybrid, logicalByteCount: 4096,
        ranges: [.init(offset: 0, byteCount: 4096, sha256: String(repeating: "a", count: 64))],
        sourceISOHash: String(repeating: "b", count: 64))

    static func make(recover: Bool = true) async throws -> Self {
        let file = try FlashFile(), environment = FlashEnvironment(), journal = FlashJournal()
        let executor = FlashExecutor(), authorization = FlashAuthorization(), clock = FlashClock()
        let coordinator = BootFlashCoordinator(journal: journal, executor: executor, authorization: authorization,
            available: true, catalog: { await environment.catalog() },
            isCurrentUserSession: { _ in await environment.currentSession() }, now: { clock.get() })
        if recover { try await coordinator.recover() }
        return .init(file: file, environment: environment, journal: journal, executor: executor,
                     authorization: authorization, coordinator: coordinator, clock: clock)
    }
    func prepare(epoch: UUID? = nil) async throws -> BootFlashPlan {
        let target = try #require(await environment.catalog().disks.first?.identity)
        return try await coordinator.prepare(target: target, image: image, source: file.source,
            requestID: UUID(), principal: principal, sessionID: session, helperEpoch: epoch ?? target.helperEpoch,
            validateSession: { try await environment.validateSession() })
    }
    func commit(_ plan: BootFlashPlan, requestID: UUID = UUID(), session: UUID? = nil,
                digest: String? = nil) async throws -> BootFlashStatus {
        try await coordinator.commit(planID: plan.id, digest: digest ?? plan.digest, requestID: requestID,
            principal: principal, sessionID: session ?? self.session, authorization: Data([1]),
            validateSession: { try await environment.validateSession() })
    }
    func settle(_ id: UUID) async throws -> BootFlashStatus {
        await coordinator.waitForCompletion()
        let status = try await coordinator.status(operationID: id, principal: principal)
        #expect(status.phase.isTerminal)
        return status
    }
}

@Suite(.timeLimit(.minutes(1))) struct BootFlashCoordinatorTests {
    @Test func bootFlashSourceAcceptsOnlyOwnedReadOnlySingleLinkRegularFiles() throws {
        let file = try FlashFile()
        try file.source.revalidate() // The original caller descriptor is already closed.
        #expect(fcntl(file.source.descriptor, F_GETFL) & O_ACCMODE == O_RDONLY)
        #expect(fcntl(file.source.descriptor, F_GETFD) & FD_CLOEXEC != 0)
        let writable = Darwin.open(file.url.path, O_RDWR | O_CLOEXEC)
        defer { Darwin.close(writable) }
        #expect(throws: HelperFailure.malformedRequest) { try BootFlashSource(duplicating: writable, owner: getuid()) }
        #expect(throws: HelperFailure.malformedRequest) { try BootFlashSource(duplicating: file.source.descriptor, owner: getuid() + 1) }
        #expect(throws: HelperFailure.malformedRequest) { try BootFlashSource(duplicating: file.source.descriptor, owner: 0) }
        let directory = Darwin.open(file.directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        defer { Darwin.close(directory) }
        #expect(throws: HelperFailure.malformedRequest) { try BootFlashSource(duplicating: directory, owner: getuid()) }
        try FileManager.default.linkItem(at: file.url, to: file.directory.appendingPathComponent("second-link"))
        #expect(throws: HelperFailure.malformedRequest) { try BootFlashSource(duplicating: file.source.descriptor, owner: getuid()) }
        #expect(throws: HelperFailure.planMismatch) { try file.source.revalidate() }
    }

    @Test func bootFlashPrepareBindsFreshEpochAndRevalidatesAfterSourceInspection() async throws {
        let h = try await FlashHarness.make()
        await #expect(throws: HelperFailure.targetChanged) { try await h.prepare(epoch: UUID()) }
        await h.executor.configure(validation: true)
        let pending = Task { try await h.prepare() }
        await h.executor.validationEntered.wait()
        await h.environment.changeTopology()
        await h.executor.validationProceed.release()
        await #expect(throws: HelperFailure.targetChanged) { try await pending.value }
        #expect(await h.executor.preparations == 0)
    }

    @Test func bootFlashPrepareRefusesSessionLostDuringInspection() async throws {
        let h = try await FlashHarness.make()
        await h.executor.configure(validation: true)
        let pending = Task { try await h.prepare() }
        await h.executor.validationEntered.wait()
        await h.environment.disconnect()
        await h.executor.validationProceed.release()
        await #expect(throws: HelperFailure.unauthorizedSession) { try await pending.value }
    }

    @Test func bootFlashCommitRefusesChangedSessionDigestTopologyAndExpiry() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare()
        await #expect(throws: HelperFailure.unauthorizedSession) { try await h.commit(plan, session: UUID()) }
        await #expect(throws: HelperFailure.planMismatch) { try await h.commit(plan, digest: String(repeating: "c", count: 64)) }
        await h.environment.changeTopology()
        await #expect(throws: HelperFailure.targetChanged) { try await h.commit(plan) }
        let next = try await h.prepare()
        h.clock.set(next.expiresAt)
        await #expect(throws: HelperFailure.planExpired) { try await h.commit(next) }
        #expect(await h.executor.writes == 0)
    }

    @Test func bootFlashCommitRefusesReusedBSDNameFromAnotherEpoch() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare()
        await h.environment.replaceAttachment()
        await #expect(throws: HelperFailure.targetChanged) { try await h.commit(plan) }
        #expect(await h.executor.preparations == 0)
        #expect(await h.executor.writes == 0)
    }

    @Test func bootFlashAuthorizationSuspensionReservesAdmissionAndRechecksSession() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare(), request = UUID()
        await h.authorization.setPause()
        let commit = Task { try await h.commit(plan, requestID: request) }
        await h.authorization.entered.wait()
        #expect(await h.coordinator.blocksAdmission)
        await #expect(throws: HelperFailure.operationBusy) { try await h.prepare() }
        if case .pending = try await h.coordinator.lookup(requestID: request, planID: plan.id, digest: plan.digest, principal: h.principal) {} else {
            Issue.record("Suspended authorization must remain pending")
        }
        await h.environment.invalidateSession()
        await h.authorization.proceed.release()
        await #expect(throws: HelperFailure.unauthorizedSession) { try await commit.value }
        #expect(await h.executor.preparations == 0)
    }

    @Test func bootFlashDiscardDuringAuthorizationRevokesUnacceptedReview() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare()
        await h.authorization.setPause()
        let commit = Task { try await h.commit(plan) }
        await h.authorization.entered.wait()
        try await h.coordinator.discard(planID: plan.id, principal: h.principal, sessionID: h.session)
        await h.authorization.proceed.release()
        await #expect(throws: HelperFailure.planExpired) { try await commit.value }
        #expect(await h.executor.preparations == 0)
        #expect(await h.executor.writes == 0)
    }

    @Test(arguments: [true, false])
    func bootFlashSessionLostDuringFinalCatalogRevalidationPreventsAdmission(_ connectionLost: Bool) async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare()
        await h.environment.setPauseCatalog()
        let commit = Task { try await h.commit(plan) }
        await h.environment.catalogEntered.wait()
        if connectionLost { await h.environment.disconnect() }
        else { await h.environment.invalidateSession() }
        await h.environment.catalogProceed.release()
        await #expect(throws: HelperFailure.unauthorizedSession) { try await commit.value }
        #expect(await h.executor.preparations == 0)
        #expect(await h.executor.writes == 0)
    }

    @Test func bootFlashCancellationBeforeWriteReleasesWithoutMutation() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare()
        await h.executor.configure(preparation: true)
        let accepted = try await h.commit(plan)
        await h.executor.preparationEntered.wait()
        _ = try await h.coordinator.cancel(operationID: accepted.id, principal: h.principal)
        await h.executor.preparationProceed.release()
        let result = try await h.settle(accepted.id)
        #expect(result.phase == .cancelledBeforeWrite && result.resourcesReleased && !result.mutationMayHaveBegun)
        #expect(await h.executor.writes == 0)
        #expect(await h.executor.releases == 1)
    }

    @Test func bootFlashCannotCancelWhileIrreversibleJournalBoundaryIsPending() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare()
        await h.journal.configure(pauseWriting: true)
        let accepted = try await h.commit(plan)
        await h.journal.writingEntered.wait()
        #expect(await h.executor.writes == 0)
        await #expect(throws: HelperFailure.cannotSafelyCancel) {
            try await h.coordinator.cancel(operationID: accepted.id, principal: h.principal)
        }
        await h.journal.writingProceed.release()
        let result = try await h.settle(accepted.id)
        #expect(result.phase == .ejected && result.resourcesReleased && result.mutationMayHaveBegun)
        #expect(await h.executor.writes == 1)
        #expect(await h.journal.history.contains { $0.phase == .writing && $0.mutationMayHaveBegun })
    }

    @Test(arguments: [BootFlashStatus.Phase.accepted, .unmounting, .writing])
    func bootFlashJournalFailureNeverCallsWrite(_ phase: BootFlashStatus.Phase) async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare()
        await h.journal.configure(failing: phase)
        let accepted = try await h.commit(plan)
        let result = try await h.settle(accepted.id)
        #expect(result.failure == .persistenceFailure)
        #expect(await h.executor.writes == 0)
        #expect(await h.coordinator.blocksAdmission)
        #expect(!(await h.coordinator.availability().available))
    }

    @Test func bootFlashSourceChangesAfterReviewOrPreparationPreventWrite() async throws {
        let first = try await FlashHarness.make(), plan = try await first.prepare()
        try first.file.changeBytes()
        await #expect(throws: HelperFailure.planMismatch) { try await first.commit(plan) }
        let h = try await FlashHarness.make(), next = try await h.prepare()
        await h.executor.configure(preparation: true)
        let accepted = try await h.commit(next)
        await h.executor.preparationEntered.wait()
        try h.file.changeBytes()
        await h.executor.preparationProceed.release()
        let result = try await h.settle(accepted.id)
        #expect(result.phase == .failedBeforeWrite && result.failure == .planMismatch)
        #expect(await h.executor.writes == 0)
    }

    @Test func bootFlashExpiryDuringPreparationPreventsWrite() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare()
        await h.executor.configure(preparation: true)
        let accepted = try await h.commit(plan)
        await h.executor.preparationEntered.wait()
        h.clock.set(plan.expiresAt)
        await h.executor.preparationProceed.release()
        let result = try await h.settle(accepted.id)
        #expect(result.phase == .failedBeforeWrite && result.failure == .planExpired)
        #expect(await h.executor.writes == 0)
    }

    @Test func bootFlashLostCommitReplyReturnsSameOperationWithoutReplay() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare(), request = UUID()
        await h.executor.configure(write: true)
        let accepted = try await h.commit(plan, requestID: request)
        await h.executor.writeEntered.wait()
        await h.coordinator.disconnected(sessionID: h.session)
        let same = try await h.commit(plan, requestID: request)
        #expect(same.id == accepted.id)
        if case let .operation(found) = try await h.coordinator.lookup(requestID: request, planID: plan.id, digest: plan.digest, principal: h.principal) {
            #expect(found.id == accepted.id)
        } else { Issue.record("Lost reply lookup must identify the admitted operation") }
        await #expect(throws: HelperFailure.requestIDConflict) { try await h.commit(plan, requestID: request, digest: "changed") }
        if case .unknown = try await h.coordinator.lookup(requestID: request, planID: plan.id, digest: plan.digest,
            principal: .init(userID: getuid() + 1, auditSessionID: 7)) {} else { Issue.record("Another principal observed the operation") }
        await h.executor.writeProceed.release()
        _ = try await h.settle(accepted.id)
        #expect(await h.executor.writes == 1)
    }

    @Test func bootFlashFailedWriteDoesNotVerifyOrEject() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare()
        await h.executor.configure(failWrite: true)
        let accepted = try await h.commit(plan), result = try await h.settle(accepted.id)
        #expect(result.phase == .failedAfterWrite && result.mutationMayHaveBegun && result.resourcesReleased)
        #expect(await h.executor.verifications == 0)
        #expect(await h.executor.ejections == 0)
    }

    @Test func bootFlashRetainedResourcesBlockNewOperationsAfterFailure() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare()
        await h.executor.configure(retain: true, failWrite: true)
        let accepted = try await h.commit(plan), result = try await h.settle(accepted.id)
        #expect(result.phase == .outcomeUnknown && !result.resourcesReleased)
        #expect(await h.coordinator.blocksAdmission)
        await #expect(throws: HelperFailure.operationBusy) { try await h.prepare() }
    }

    @Test func bootFlashRestartPreservesUncertaintyAndNeverReplaysWrites() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare(), request = UUID()
        let status = BootFlashStatus(requestID: request, planID: plan.id, planDigest: plan.digest,
            target: plan.target, phase: .writing, totalBytes: 4096, mutationMayHaveBegun: true)
        await h.journal.seed(.init(principal: h.principal, plan: plan, status: status))
        let executor = FlashExecutor()
        let restarted = BootFlashCoordinator(journal: h.journal, executor: executor, authorization: h.authorization,
            available: true, catalog: { await h.environment.catalog() }, isCurrentUserSession: { _ in true })
        try await restarted.recover()
        let recovered = try await restarted.status(operationID: status.id, principal: h.principal)
        #expect(recovered.phase == .outcomeUnknown && recovered.mutationMayHaveBegun && recovered.resourcesReleased)
        #expect(await executor.preparations == 0)
        #expect(await executor.writes == 0)
        let same = try await restarted.commit(planID: plan.id, digest: plan.digest, requestID: request,
            principal: h.principal, sessionID: UUID(), authorization: Data(), validateSession: {})
        #expect(same.id == status.id && same.phase == .outcomeUnknown)
        let newLogin = HelperPrincipal(userID: h.principal.userID, auditSessionID: h.principal.auditSessionID + 1)
        let stranger = HelperPrincipal(userID: h.principal.userID + 1, auditSessionID: newLogin.auditSessionID)
        #expect(try await restarted.status(operationID: status.id, principal: newLogin).phase == .outcomeUnknown)
        #expect(await restarted.operations(principal: newLogin).count == 1)
        if case let .operation(found) = try await restarted.lookup(requestID: request, planID: plan.id,
            digest: plan.digest, principal: newLogin) { #expect(found.id == status.id) }
        else { Issue.record("Same-user history disappeared after a new login") }
        await #expect(throws: HelperFailure.operationNotFound) { try await restarted.status(operationID: status.id, principal: stranger) }
        #expect(await restarted.operations(principal: stranger).isEmpty)
        await #expect(throws: HelperFailure.planExpired) {
            try await restarted.commit(planID: plan.id, digest: plan.digest, requestID: request,
                principal: newLogin, sessionID: UUID(), authorization: Data([1]), validateSession: {})
        }
    }

    @Test func bootFlashCorruptRecoveryRecordKeepsAdmissionClosed() async throws {
        let h = try await FlashHarness.make(recover: false)
        let target = try #require(await h.environment.catalog().disks.first)
        let plan = BootFlashPlan(requestID: UUID(), clientSessionID: h.session, helperEpoch: target.identity.helperEpoch,
            target: target.identity, affectedIdentities: [target.identity], geometry: try #require(target.geometry),
            topologyRevision: 1, image: h.image, trailingClearByteCount: 0, createdAt: Date(), expiresAt: Date(), digest: "invalid")
        let status = BootFlashStatus(requestID: UUID(), planID: plan.id, planDigest: plan.digest, target: plan.target, totalBytes: 4096)
        await h.journal.seed(.init(principal: h.principal, plan: plan, status: status))
        await #expect(throws: HelperFailure.persistenceFailure) { try await h.coordinator.recover() }
        #expect(await h.coordinator.blocksAdmission)
        #expect(await h.executor.writes == 0)
    }

    @Test func bootFlashReconciliationReleasesOnlyEndedResourcesWithoutChangingUnknownOutcome() async throws {
        let h = try await FlashHarness.make(), plan = try await h.prepare()
        await h.executor.configure(retain: true, failWrite: true)
        let accepted = try await h.commit(plan), result = try await h.settle(accepted.id)
        #expect(result.phase == .outcomeUnknown && !result.resourcesReleased)
        let newLogin = HelperPrincipal(userID: h.principal.userID, auditSessionID: h.principal.auditSessionID + 1)
        await #expect(throws: HelperFailure.operationBusy) {
            try await h.coordinator.reconcile(operationID: accepted.id, principal: newLogin)
        }
        await #expect(throws: HelperFailure.operationBusy) {
            try await h.coordinator.reconcile(operationID: accepted.id, principal: h.principal)
        }
        await h.executor.configure()
        let settled = try await h.coordinator.reconcile(operationID: accepted.id, principal: h.principal)
        #expect(settled.phase == .outcomeUnknown && settled.resourcesReleased && settled.mutationMayHaveBegun)
        #expect(await h.executor.writes == 1)
        #expect(await h.executor.ejections == 0)
        #expect(!(await h.coordinator.blocksAdmission))
    }

    @Test func bootFlashParentReservesOtherOperationsAcrossAuthorizationAndResourceRelease() async throws {
        let h = try await FlashHarness.make(recover: false)
        let target = try #require(await h.environment.catalog().disks.first?.identity)
        let boundary = FlashParentBoundary(environment: h.environment)
        let parent = OperationCoordinator(journal: boundary, planner: boundary, authorization: boundary,
            executor: boundary, helperEpoch: target.helperEpoch, bootFlash: h.coordinator)
        try await parent.recover()
        let connection = UUID()
        try await parent.opened(connectionID: connection, principal: h.principal)
        let hello = await parent.handle(.init(body: .handshake(versions: [HelperProtocolIdentity.version])),
            connectionID: connection, principal: h.principal)
        guard case let .handshake(handshake) = hello.body else { Issue.record("Handshake failed"); return }
        let review = await parent.handle(.init(sessionID: handshake.sessionID,
            body: .prepareBootFlash(target: target, image: h.image)), connectionID: connection,
            principal: h.principal, bootSource: h.file.source)
        guard case let .bootFlashPrepared(plan) = review.body else { Issue.record("Boot review failed: \(review.body)"); return }
        await h.authorization.setPause()
        await h.executor.configure(release: true)
        let commit = Task {
            await parent.handle(.init(sessionID: handshake.sessionID,
                body: .commitBootFlash(planID: plan.id, digest: plan.digest, authorization: Data([1]))),
                connectionID: connection, principal: h.principal)
        }
        await h.authorization.entered.wait()
        let competing: [HelperRequestBody] = [
            .beginMaintenance,
            .prepareFormat(.init(target: target, scope: .wholeDisk, filesystem: .exfat, label: "fixture")),
            .configureAutomaticMounts(enabled: true, authorization: Data([1])),
            .driveHealth(target: target),
            .finishExistingMount(operationID: UUID(), ejectWhole: true)
        ]
        for body in competing {
            let response = await parent.handle(.init(sessionID: handshake.sessionID, body: body),
                connectionID: connection, principal: h.principal)
            if case .failure(.operationBusy) = response.body {} else { Issue.record("Competing operation was admitted: \(response.body)") }
        }
        await h.authorization.proceed.release()
        let response = await commit.value
        guard case let .bootFlashStatus(accepted) = response.body else { Issue.record("Commit failed"); return }
        await h.executor.releaseEntered.wait()
        #expect(!(await parent.canQuiesce))
        let maintenance = await parent.handle(.init(sessionID: handshake.sessionID, body: .beginMaintenance),
            connectionID: connection, principal: h.principal)
        if case .failure(.operationBusy) = maintenance.body {} else { Issue.record("Maintenance crossed unreleased ownership") }
        await h.executor.releaseProceed.release()
        _ = try await h.settle(accepted.id)
        // A read-only request refreshes the parent's guarded cross-coordinator snapshot.
        _ = await parent.handle(.init(sessionID: handshake.sessionID, body: .bootFlashOperations),
            connectionID: connection, principal: h.principal)
        #expect(await parent.canQuiesce)
    }
}
