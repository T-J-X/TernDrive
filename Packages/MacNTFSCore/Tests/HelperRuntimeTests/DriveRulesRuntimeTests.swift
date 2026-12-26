import DiskDomain
import Foundation
import OperationContracts
import Testing
@testable import HelperRuntime

private let driveRulePrincipal = HelperPrincipal(userID: 501, auditSessionID: 1)
private let driveRuleBuild = ProviderBuildIdentity(identifier: "fixture", version: "1", digest: String(repeating: "a", count: 64))
private let driveRuleCaps = [MountAccessMode.readOnly, .readWrite].map {
    ExistingMountCapability(filesystem: .ntfs, access: $0, providerBuild: driveRuleBuild)
}
private func runtimeRuleCatalog(epoch: UUID = UUID(), volumeID: String = "1234ABCD", serial: String? = "bridge") -> CatalogSnapshot {
    let whole = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1, bsdName: "disk998", registryEntryID: 998)
    let leaf = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1, bsdName: "disk998s1", registryEntryID: 999)
    return .init(revision: 1, disks: [
        .init(identity: whole, displayName: "Rule fixture", kind: .physical,
              geometry: .init(sizeBytes: 1_073_741_824, logicalSectorSize: 512, physicalSectorSize: 4096),
              isInternal: false, isRemovable: true, isWritable: true, serialNumber: serial, topologyComplete: true),
        .init(identity: leaf, displayName: "Data", kind: .partition, parentIDs: [whole.attachmentID],
              isInternal: false, isRemovable: true, isWritable: true,
              partitionExtent: .init(startBytes: 1_048_576, lengthBytes: 1_048_576, typeIdentifier: "data"),
              volume: .init(filesystem: .ntfs, uuid: volumeID, health: .clean, encryption: .none), topologyComplete: true)
    ], protectionComplete: true, observationsCurrent: true)
}
private actor DriveRuleCatalogFixture {
    var value = CatalogSnapshot(revision: 0, disks: [], protectionComplete: true, observationsCurrent: true)
    func set(_ value: CatalogSnapshot) { self.value = value }
    func get() -> CatalogSnapshot { value }
    func identities() -> [DiskIdentity] { value.disks.map(\.identity) }
}
private actor DriveRuleJournalFixture: ExistingMountJournaling {
    var policies: [UInt32: SavedAutomaticMountPolicy] = [:]
    var records: [UUID: ExistingMountRecord] = [:]
    func saveExistingMount(_ record: ExistingMountRecord) { records[record.operationID] = record }
    func loadExistingMounts() -> [ExistingMountRecord] { Array(records.values) }
    func saveAutomaticMountPolicy(_ policy: SavedAutomaticMountPolicy) { policies[policy.userID] = policy }
    func loadAutomaticMountPolicies() -> [SavedAutomaticMountPolicy] { Array(policies.values) }
}
private struct DriveRuleAuthorizationFixture: HelperMountAuthorizing {
    func authorizeMount(externalForm: Data) throws { guard externalForm == Data([1]) else { throw HelperFailure.authorizationDenied } }
    func authorizeAutomaticMountPolicy(externalForm: Data) throws { try authorizeMount(externalForm: externalForm) }
}
private actor DriveRuleExecutorFixture: ExistingMountExecuting {
    var intent: ExistingVolumeMountIntent?
    var mountCalls = 0
    var prepared = false
    var pause = false
    var waiter: CheckedContinuation<Void, Never>?
    func setPause() { pause = true }
    func resume() { pause = false; waiter?.resume(); waiter = nil }
    func prepare(_ intent: ExistingVolumeMountIntent, operationID: UUID, userID: UInt32) async {
        self.intent = intent; prepared = true
        if pause { await withCheckedContinuation { waiter = $0 } }
    }
    func mount(operationID: UUID) throws -> MountIdentity {
        mountCalls += 1
        guard let intent else { throw HelperFailure.targetChanged }
        return .init(mountID: UUID(), generation: 1, disk: intent.target, filesystemID: "fixture:2",
                     mountPath: "/fixture", accessMode: intent.access, ownerUserID: 501)
    }
    func finish(operationID: UUID, ejectWhole: Bool) {}
    func reconcileExternalRemoval(operationID: UUID) {}
    func releaseFailedPreparation(operationID: UUID) {}
    func hasRetainedResources() -> Bool { false }
}
private struct DriveRuleHarness {
    let journal: DriveRuleJournalFixture
    let catalog: DriveRuleCatalogFixture
    let executor: DriveRuleExecutorFixture
    let coordinator: ExistingMountCoordinator
    static func make(journal: DriveRuleJournalFixture = .init(), requirement: String = "fixture-client",
                     catalog: DriveRuleCatalogFixture = .init()) async throws -> Self {
        let executor = DriveRuleExecutorFixture()
        let coordinator = ExistingMountCoordinator(journal: journal, executor: executor,
            authorization: DriveRuleAuthorizationFixture(), clientRequirement: requirement,
            providerBuilds: [driveRuleBuild], capabilities: driveRuleCaps,
            currentAttachments: { await catalog.identities() }, isCurrentUserSession: { _ in true },
            currentCatalog: { await catalog.get() })
        try await coordinator.recover()
        return .init(journal: journal, catalog: catalog, executor: executor, coordinator: coordinator)
    }
    func save(_ snapshot: CatalogSnapshot, preference: DriveMountPreference = .readOnly, ruleID: UUID? = nil,
              form: Data = Data([1])) async throws -> DriveRulesStatus {
        await catalog.set(snapshot)
        return try await coordinator.saveDriveRule(.init(ruleID: ruleID, target: snapshot.disks[1].identity,
            mountPreference: preference, openFinderAfterMount: true, backupJobID: UUID()),
            externalForm: form, principal: driveRulePrincipal, validateSession: {})
    }
    func enable() async throws {
        _ = try await coordinator.configureAutomaticMounts(enabled: true, externalForm: Data([1]),
            principal: driveRulePrincipal, validateSession: {})
    }
    func begin(_ snapshot: CatalogSnapshot, access: MountAccessMode, interactive: Bool = false) async throws -> ExistingVolumeMountStatus {
        try await coordinator.begin(intent: .init(target: snapshot.disks[1].identity, filesystem: .ntfs, access: access),
            authorization: interactive ? .interactive(Data([1])) : .automatic, requestID: UUID(),
            principal: driveRulePrincipal, validateSession: {})
    }
    func settle(_ operation: UUID) async throws -> ExistingVolumeMountStatus {
        for _ in 0..<2_000 {
            let status = try await coordinator.status(operationID: operation, principal: driveRulePrincipal)
            if status.phase == .mounted || status.phase.hasReleasedResources || status.phase == .outcomeUnknown { return status }
            await Task.yield()
        }
        throw HelperFailure.operationBusy
    }
}

@Test func driveRuleSaveRequiresAdminAndDoesNotEnableAutomaticMounting() async throws {
    let h = try await DriveRuleHarness.make(), snapshot = runtimeRuleCatalog()
    await #expect(throws: HelperFailure.authorizationDenied) { try await h.save(snapshot, form: Data()) }
    let status = try await h.save(snapshot)
    #expect(status.rules.count == 1)
    #expect(!status.automaticMountingEnabled)
    #expect(await h.coordinator.driveRulesStatus(principal: .init(userID: 502, auditSessionID: 1)).rules.isEmpty)
    await #expect(throws: HelperFailure.authorizationDenied) { try await h.begin(snapshot, access: .readOnly) }
    try await h.enable()
    // Saving/enabling baselines this connection. The preference takes effect only after reattachment.
    await #expect(throws: HelperFailure.authorizationDenied) { try await h.begin(snapshot, access: .readOnly) }
}

@Test func driveRuleReadOnlyCannotBeBypassedByAutomaticWritableRequest() async throws {
    let h = try await DriveRuleHarness.make()
    _ = try await h.save(runtimeRuleCatalog()); try await h.enable()
    let arrival = runtimeRuleCatalog(); await h.catalog.set(arrival)
    await #expect(throws: HelperFailure.authorizationDenied) { try await h.begin(arrival, access: .readWrite) }
    let accepted = try await h.begin(arrival, access: .readOnly)
    let result = try await h.settle(accepted.operationID)
    #expect(result.phase == .mounted && result.mount?.accessMode == .readOnly)
    #expect(await h.executor.mountCalls == 1)
}

@Test func driveRuleLostSerialBlocksAutomaticFallbackUntilExplicitReview() async throws {
    let h = try await DriveRuleHarness.make()
    let original = try await h.save(runtimeRuleCatalog()); try await h.enable()
    let arrival = runtimeRuleCatalog(serial: nil); await h.catalog.set(arrival)
    await #expect(throws: HelperFailure.authorizationDenied) { try await h.begin(arrival, access: .readWrite) }
    await #expect(throws: HelperFailure.authorizationDenied) { try await h.begin(arrival, access: .readOnly) }
    let updated = try await h.save(arrival, ruleID: original.rules[0].id)
    #expect(updated.rules.count == 1 && updated.rules[0].selector.physicalSerial == nil)
    // The explicit review still baselines the currently attached volume.
    await #expect(throws: HelperFailure.authorizationDenied) { try await h.begin(arrival, access: .readOnly) }
    let next = runtimeRuleCatalog(serial: nil); await h.catalog.set(next)
    let accepted = try await h.begin(next, access: .readOnly)
    #expect(try await h.settle(accepted.operationID).phase == .mounted)
}

@Test func driveRuleNeverRestrictsAutomaticButLeavesInteractiveAuthoritySeparate() async throws {
    let h = try await DriveRuleHarness.make()
    _ = try await h.save(runtimeRuleCatalog(), preference: .never); try await h.enable()
    let arrival = runtimeRuleCatalog(); await h.catalog.set(arrival)
    await #expect(throws: HelperFailure.authorizationDenied) { try await h.begin(arrival, access: .readOnly) }
    let accepted = try await h.begin(arrival, access: .readOnly, interactive: true)
    #expect(try await h.settle(accepted.operationID).phase == .mounted)
}

@Test func driveRuleRevalidatesSelectedSignatureAfterPreparationBeforeWorker() async throws {
    let h = try await DriveRuleHarness.make()
    _ = try await h.save(runtimeRuleCatalog()); try await h.enable()
    let arrival = runtimeRuleCatalog(); await h.catalog.set(arrival); await h.executor.setPause()
    let accepted = try await h.begin(arrival, access: .readOnly)
    for _ in 0..<2_000 { if await h.executor.prepared { break }; await Task.yield() }
    #expect(await h.executor.prepared)
    // Disappearance/replacement cannot turn a saved read-only rule into a fallback writable mount.
    await h.catalog.set(runtimeRuleCatalog(volumeID: "DIFFERENT"))
    await h.executor.resume()
    let result = try await h.settle(accepted.operationID)
    #expect(result.phase == .failedBeforeMount)
    #expect(await h.executor.mountCalls == 0)
}

@Test func driveRuleChangedAppBindingStaysInactiveAfterGlobalReauthorization() async throws {
    let h = try await DriveRuleHarness.make(), original = runtimeRuleCatalog()
    let saved = try await h.save(original); try await h.enable()
    let replacement = try await DriveRuleHarness.make(journal: h.journal, requirement: "changed-client")
    try await replacement.enable()
    let status = await replacement.coordinator.driveRulesStatus(principal: driveRulePrincipal)
    #expect(status.inactiveRuleIDs == saved.rules.map(\.id))
    let arrival = runtimeRuleCatalog(); await replacement.catalog.set(arrival)
    await #expect(throws: HelperFailure.authorizationDenied) { try await replacement.begin(arrival, access: .readOnly) }
}

@Test func driveRuleRemovalNeedsAdminAndBaselinesCurrentConnection() async throws {
    let h = try await DriveRuleHarness.make()
    let saved = try await h.save(runtimeRuleCatalog(), preference: .never); try await h.enable()
    let arrival = runtimeRuleCatalog(); await h.catalog.set(arrival)
    let id = try #require(saved.rules.first?.id)
    await #expect(throws: HelperFailure.authorizationDenied) {
        try await h.coordinator.removeDriveRule(ruleID: id, externalForm: Data(), principal: driveRulePrincipal, validateSession: {})
    }
    _ = try await h.coordinator.removeDriveRule(ruleID: id, externalForm: Data([1]), principal: driveRulePrincipal, validateSession: {})
    await #expect(throws: HelperFailure.authorizationDenied) { try await h.begin(arrival, access: .readWrite) }
}

@Test func driveRuleRestartBaselinesAttachedMediaAndNeverCallsProvider() async throws {
    let h = try await DriveRuleHarness.make()
    _ = try await h.save(runtimeRuleCatalog()); try await h.enable()
    let arrival = runtimeRuleCatalog(); await h.catalog.set(arrival)
    let restarted = try await DriveRuleHarness.make(journal: h.journal, catalog: h.catalog)
    await #expect(throws: HelperFailure.authorizationDenied) { try await restarted.begin(arrival, access: .readOnly) }
    #expect(await restarted.executor.mountCalls == 0)
}
