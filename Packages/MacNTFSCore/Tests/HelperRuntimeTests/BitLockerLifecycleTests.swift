import BitLockerAccess
import DiskDomain
import Foundation
import OperationContracts
import Testing
@testable import HelperRuntime

private actor BitLockerTestJournal: BitLockerJournaling {
    var records: [UUID: BitLockerRecord] = [:]
    var writes: [BitLockerRecord] = []
    func save(_ record: BitLockerRecord) { records[record.operationID] = record; writes.append(record) }
    func load() -> [BitLockerRecord] { Array(records.values) }
    func record(_ id: UUID) -> BitLockerRecord? { records[id] }
}
private struct BitLockerTestAuthorization: HelperMountAuthorizing {
    func authorizeMount(externalForm: Data) throws {
        guard externalForm == Data([1]) else { throw HelperFailure.authorizationDenied }
    }
    func authorizeAutomaticMountPolicy(externalForm: Data) throws { throw HelperFailure.authorizationDenied }
}
private actor BitLockerTestExecutor: BitLockerExecuting {
    let journal: BitLockerTestJournal
    var target: DiskIdentity?
    var userID: UInt32 = 0
    var retained = false
    var mountCalls = 0
    var durableBeforePrepare = false
    var fail = false
    var retainFailure = false
    var gateAvailability = false
    var availabilityEntered = false
    var availabilityWaiter: CheckedContinuation<Void, Never>?
    var availabilityRelease: CheckedContinuation<Void, Never>?
    var observed: BitLockerObservedState = .uncertain
    init(journal: BitLockerTestJournal) { self.journal = journal }
    func configureFailure(retain: Bool) { fail = true; retainFailure = retain }
    func suspendAvailability() { gateAvailability = true }
    func waitForAvailability() async {
        if availabilityEntered { return }
        await withCheckedContinuation { availabilityWaiter = $0 }
    }
    func resumeAvailability() { availabilityRelease?.resume(); availabilityRelease = nil }
    func availability() async -> BitLockerAccessAvailability {
        if gateAvailability {
            availabilityEntered = true
            availabilityWaiter?.resume(); availabilityWaiter = nil
            await withCheckedContinuation { availabilityRelease = $0 }
            gateAvailability = false
        }
        return .available
    }
    func prepare(target: DiskIdentity, operationID: UUID, userID: UInt32) async {
        self.target = target; self.userID = userID; retained = true
        let record = await journal.record(operationID)
        durableBeforePrepare = record?.resourcesMayExist == true && record?.phase == .unlocking
    }
    func mount(operationID: UUID, credential: BitLockerCredential) throws -> MountIdentity {
        mountCalls += 1
        if fail { throw BitLockerAccessError.incorrectCredential }
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: try #require(target), filesystemID: "fixture:1",
                     mountPath: "/fixture/no-actual-mount", accessMode: .readOnly, ownerUserID: userID)
        observed = .mounted(mount)
        return mount
    }
    func finish(operationID: UUID, ejectWhole: Bool) { retained = false; observed = .unmounted }
    func externallySettle(removed: Bool) { retained = false; observed = removed ? .externallyRemoved : .unmounted }
    func loseObservation() { observed = .uncertain }
    func reconcileStatus(operationID: UUID) -> BitLockerObservedState { observed }
    func releaseFailedPreparation(operationID: UUID) throws {
        if retainFailure { throw BitLockerAccessError.outcomeUnknown }
        retained = false
    }
    func hasRetainedResources() -> Bool { retained }
}
private struct BitLockerTestHarness {
    let journal = BitLockerTestJournal()
    let principal = HelperPrincipal(userID: 501, auditSessionID: 42)
    let target = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1,
                              bsdName: "disk999s1", registryEntryID: 9234)
    func coordinator(_ executor: BitLockerTestExecutor, boot: UUID = UUID(),
                     reconcile: (@Sendable (BitLockerRecord) async throws -> Void)? = nil) -> BitLockerCoordinator {
        BitLockerCoordinator(journal: journal, executor: executor, authorization: BitLockerTestAuthorization(),
                             isCurrentUserSession: { _ in true }, bootSessionID: boot, reconcileRecovered: reconcile)
    }
    func begin(_ coordinator: BitLockerCoordinator, request: UUID = UUID()) async throws -> BitLockerAccessStatus {
        try await coordinator.begin(target: target,
            credential: BitLockerCredential(kind: .password, text: "synthetic-secret-not-journaled"),
            authorization: Data([1]), requestID: request, principal: principal, validateSession: {})
    }
}

@Suite struct BitLockerLifecycleTests {
    @Test func releasedContextUncertaintyWithdrawsEjectWithoutRecreatingResources() async throws {
        let harness = BitLockerTestHarness()
        let executor = BitLockerTestExecutor(journal: harness.journal)
        let coordinator = harness.coordinator(executor)
        try await coordinator.recover()
        let mounted = try await harness.begin(coordinator)
        _ = try await coordinator.finish(operationID: mounted.operationID, principal: harness.principal)
        await executor.loseObservation()
        let status = try #require(await coordinator.status(requestID: mounted.requestID, principal: harness.principal))
        #expect(status.phase == .unmounted)
        #expect(!status.canEject)
        #expect(!(await coordinator.blocksAdmission))
        #expect(await harness.journal.record(mounted.operationID)?.resourcesMayExist == false)
        #expect(try await harness.begin(coordinator).phase == .mounted)
    }

    @Test(arguments: [false, true]) func externalSettlementDoesNotClaimEject(removed: Bool) async throws {
        let harness = BitLockerTestHarness()
        let executor = BitLockerTestExecutor(journal: harness.journal)
        let coordinator = harness.coordinator(executor)
        try await coordinator.recover()
        let mounted = try await harness.begin(coordinator)
        await executor.externallySettle(removed: removed)
        let status = try #require(await coordinator.status(requestID: mounted.requestID, principal: harness.principal))
        #expect(status.phase == (removed ? .externallyRemoved : .unmounted))
        #expect(status.canEject == !removed)
        #expect(!(await coordinator.blocksAdmission))
        #expect(await executor.mountCalls == 1)
    }

    @Test func supersededUnmountedReceiptCannotPoisonAdmission() async throws {
        let harness = BitLockerTestHarness()
        let executor = BitLockerTestExecutor(journal: harness.journal)
        let coordinator = harness.coordinator(executor)
        try await coordinator.recover()
        let first = try await harness.begin(coordinator)
        #expect(first.canEject)
        _ = try await coordinator.finish(operationID: first.operationID, principal: harness.principal)
        let second = try await harness.begin(coordinator)
        _ = try await coordinator.finish(operationID: second.operationID, principal: harness.principal)
        #expect(try await coordinator.status(requestID: first.requestID, principal: harness.principal)?.canEject == false)
        await #expect(throws: BitLockerAccessError.busy) {
            try await coordinator.finish(operationID: first.operationID, ejectWhole: true, principal: harness.principal)
        }
        #expect(try await coordinator.status(requestID: first.requestID, principal: harness.principal)?.phase == .unmounted)
        #expect(!(await coordinator.blocksAdmission))
        #expect(try await coordinator.finish(operationID: second.operationID, ejectWhole: true, principal: harness.principal).phase == .ejected)
    }

    @Test func admissionIsReservedAcrossSuspension() async throws {
        let harness = BitLockerTestHarness()
        let executor = BitLockerTestExecutor(journal: harness.journal)
        let coordinator = harness.coordinator(executor)
        try await coordinator.recover()
        await executor.suspendAvailability()
        let first = Task { try await harness.begin(coordinator) }
        await executor.waitForAvailability()
        await #expect(throws: BitLockerAccessError.busy) { try await harness.begin(coordinator) }
        await executor.resumeAvailability()
        #expect(try await first.value.phase == .mounted)
        #expect(await executor.mountCalls == 1)
    }

    @Test func durableBoundaryNoSecretAndNoReplay() async throws {
        let harness = BitLockerTestHarness(), request = UUID()
        let executor = BitLockerTestExecutor(journal: harness.journal)
        let coordinator = harness.coordinator(executor)
        try await coordinator.recover()
        let status = try await harness.begin(coordinator, request: request)
        #expect(status.phase == .mounted)
        #expect(await executor.durableBeforePrepare)
        #expect(await coordinator.blocksAdmission)
        #expect(try await harness.begin(coordinator, request: request).operationID == status.operationID)
        #expect(await executor.mountCalls == 1)
        let serialized = try JSONEncoder().encode(await harness.journal.load())
        #expect(!String(decoding: serialized, as: UTF8.self).contains("synthetic-secret"))
        #expect(try await coordinator.status(requestID: request, principal: .init(userID: 502, auditSessionID: 42)) == nil)
        #expect(try await coordinator.finish(operationID: status.operationID, principal: harness.principal).phase == .unmounted)
        #expect(!(await coordinator.blocksAdmission))
        #expect(try await coordinator.finish(operationID: status.operationID, ejectWhole: true, principal: harness.principal).phase == .ejected)
    }

    @Test(arguments: [false, true]) func acceptedFailureIsAStatus(retain: Bool) async throws {
        let harness = BitLockerTestHarness()
        let executor = BitLockerTestExecutor(journal: harness.journal)
        await executor.configureFailure(retain: retain)
        let coordinator = harness.coordinator(executor)
        try await coordinator.recover()
        let status = try await harness.begin(coordinator)
        #expect(status.phase == (retain ? .outcomeUnknown : .failedBeforeMount))
        #expect(await coordinator.blocksAdmission == retain)
        #expect(status.failure == (retain ? .outcomeUnknown : .incorrectCredential))
    }

    @Test func rebootRecoveryRequiresIndependentProofAndNeverReplays() async throws {
        let harness = BitLockerTestHarness(), oldBoot = UUID()
        let oldExecutor = BitLockerTestExecutor(journal: harness.journal)
        let old = harness.coordinator(oldExecutor, boot: oldBoot)
        try await old.recover()
        let status = try await harness.begin(old)
        let freshExecutor = BitLockerTestExecutor(journal: harness.journal)
        let sameBoot = harness.coordinator(freshExecutor, boot: oldBoot, reconcile: { _ in })
        try await sameBoot.recover()
        #expect(await sameBoot.blocksAdmission)
        #expect(await freshExecutor.mountCalls == 0)
        let afterReboot = harness.coordinator(freshExecutor, reconcile: { _ in })
        try await afterReboot.recover()
        #expect(!(await afterReboot.blocksAdmission))
        #expect(try await afterReboot.status(requestID: status.requestID, principal: harness.principal)?.phase == .externallyRemoved)
        #expect(await freshExecutor.mountCalls == 0)
    }

    @Test func journalRoundTripContainsOnlyTypedRecords() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("terndrive-bitlocker-journal-\(UUID())")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: path) }
        let journal = try BitLockerJournal.fixture(directory: path)
        let harness = BitLockerTestHarness()
        let record = BitLockerRecord(operationID: UUID(), requestID: UUID(), principal: harness.principal,
                                     target: harness.target, bootSessionID: UUID())
        try await journal.save(record)
        #expect(try await journal.load().map(\.status) == [record.status])
    }
}
