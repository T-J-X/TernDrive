import DiskDomain
import Foundation
import OperationContracts
import Testing

private let ruleBuild = ProviderBuildIdentity(identifier: "fixture", version: "1", digest: String(repeating: "a", count: 64))
private let ruleCapabilities = [MountAccessMode.readOnly, .readWrite].map {
    ExistingMountCapability(filesystem: .ntfs, access: $0, providerBuild: ruleBuild)
}
private func ruleCatalog(epoch: UUID = UUID(), protected: Bool = false, uuid: String? = "A1B2C3D4",
                         filesystem: FilesystemKind = .ntfs, serial: String? = "fixture-serial", writable: Bool = true) -> CatalogSnapshot {
    let physical = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1, bsdName: "disk901", registryEntryID: 901)
    let target = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1, bsdName: "disk901s1", registryEntryID: 902)
    return CatalogSnapshot(revision: 1, disks: [
        .init(identity: physical, displayName: "Fixture", kind: .physical,
            geometry: .init(sizeBytes: 1_073_741_824, logicalSectorSize: 512, physicalSectorSize: 4096),
            isInternal: false, isRemovable: true, isWritable: writable, serialNumber: serial,
            protectionReasons: protected ? [.startup] : [], topologyComplete: true),
        .init(identity: target, displayName: "Data", kind: .partition, parentIDs: [physical.attachmentID],
            isInternal: false, isRemovable: true, isWritable: writable,
            partitionExtent: .init(startBytes: 1_048_576, lengthBytes: 1_048_576, typeIdentifier: "data"),
            volume: .init(filesystem: filesystem, uuid: uuid, health: .clean, encryption: .none), topologyComplete: true)
    ], protectionComplete: true, observationsCurrent: true)
}
private func savedRule(_ catalog: CatalogSnapshot, preference: DriveMountPreference = .readOnly) throws -> DriveRule {
    DriveRule(selector: try #require(DriveRulePolicy.selector(for: catalog.disks[1].identity, in: catalog)),
              displayName: "Fixture", mountPreference: preference, openFinderAfterMount: true, backupJobID: UUID())
}

@Test func driveRuleReconnectionSelectsCurrentCapabilityWithoutRememberingAuthority() throws {
    let old = ruleCatalog(), rule = try savedRule(old), current = ruleCatalog()
    let decision = DriveRulePolicy.decision(for: current.disks[1].identity, in: current,
        rules: [rule], capabilities: ruleCapabilities)
    guard case .mount(let intent, _) = decision else { Issue.record("Expected current read-only choice"); return }
    #expect(intent.target == current.disks[1].identity)
    #expect(intent.target != old.disks[1].identity)
    #expect(intent.access == .readOnly)
    #expect(DriveRulePolicy.decision(for: old.disks[1].identity, in: current, rules: [rule],
        capabilities: ruleCapabilities) == .blocked)
}

@Test func driveRuleCloneAmbiguityIncludesProtectedMatches() throws {
    let catalog = ruleCatalog(), rule = try savedRule(catalog)
    let clone = ruleCatalog(epoch: catalog.disks[0].identity.helperEpoch, protected: true, serial: "different-bridge")
    let ambiguous = CatalogSnapshot(revision: 2, disks: catalog.disks + clone.disks,
        protectionComplete: true, observationsCurrent: true)
    #expect(!DriveRulePolicy.isUnique(rule.selector, target: catalog.disks[1].identity, in: ambiguous))
    #expect(DriveRulePolicy.decision(for: catalog.disks[1].identity, in: ambiguous,
        rules: [rule], capabilities: ruleCapabilities) == .blocked)
}

@Test func driveRuleLostOrChangedSerialNeverFallsBackToGlobalWritableAccess() throws {
    let original = ruleCatalog(), rule = try savedRule(original)
    let serials: [String?] = [nil, "changed-bridge"]
    for serial in serials {
        let changed = ruleCatalog(serial: serial)
        #expect(DriveRulePolicy.decision(for: changed.disks[1].identity, in: changed,
            rules: [rule], capabilities: ruleCapabilities) == .blocked)
    }
    let unrelated = ruleCatalog(uuid: "UNRELATED")
    #expect(DriveRulePolicy.decision(for: unrelated.disks[1].identity, in: unrelated,
        rules: [rule], capabilities: ruleCapabilities) == .noRule)
}

@Test func driveRuleIdentityNeedsUUIDAndCurrentCoherentProtectedCatalog() throws {
    let catalog = ruleCatalog(), rule = try savedRule(catalog)
    let absent = ruleCatalog(uuid: nil), serialOnly = ruleCatalog(uuid: nil, serial: "known")
    #expect(DriveRulePolicy.selector(for: absent.disks[1].identity, in: absent) == nil)
    #expect(DriveRulePolicy.selector(for: serialOnly.disks[1].identity, in: serialOnly) == nil)
    for stale in [CatalogSnapshot(revision: 2, disks: catalog.disks, protectionComplete: true),
                  CatalogSnapshot(revision: 2, disks: catalog.disks, observationsCurrent: true)] {
        #expect(DriveRulePolicy.decision(for: catalog.disks[1].identity, in: stale,
            rules: [rule], capabilities: ruleCapabilities) == .blocked)
    }
    #expect(DriveRulePolicy.decision(for: catalog.disks[1].identity, in: catalog,
        rules: [rule, rule], capabilities: ruleCapabilities) == .blocked)
    #expect(DriveRulePolicy.decision(for: catalog.disks[1].identity, in: catalog,
        rules: [rule], inactiveRuleIDs: [rule.id], capabilities: ruleCapabilities) == .blocked)
}

@Test(arguments: DriveMountPreference.allCases)
func driveRuleAccessCannotOutrunQualification(_ preference: DriveMountPreference) throws {
    let catalog = ruleCatalog(), rule = try savedRule(catalog, preference: preference)
    let readonly = ruleCapabilities.filter { $0.access == .readOnly }
    let decision = DriveRulePolicy.decision(for: catalog.disks[1].identity, in: catalog,
        rules: [rule], capabilities: readonly)
    switch preference {
    case .automatic, .readOnly:
        guard case .mount(let intent, _) = decision else { Issue.record("Expected read-only"); return }
        #expect(intent.access == .readOnly)
    case .readWriteIfQualified, .never: #expect(decision == .blocked)
    }
    #expect(DriveRulePolicy.decision(for: catalog.disks[1].identity, in: catalog,
        rules: [rule], capabilities: []) == .blocked)
}

@Test func driveRuleLinuxCannotGainWritableShapeEvenFromIncorrectCapability() throws {
    let catalog = ruleCatalog(filesystem: .ext4), rule = try savedRule(catalog, preference: .readWriteIfQualified)
    #expect(DriveRulePolicy.decision(for: catalog.disks[1].identity, in: catalog, rules: [rule],
        capabilities: [.init(filesystem: .ext4, access: .readWrite, providerBuild: ruleBuild)]) == .blocked)
}

@Test func driveRuleAutomaticUsesQualifiedReadOnlyOnWriteProtectedMedia() throws {
    let catalog = ruleCatalog(writable: false), rule = try savedRule(catalog, preference: .automatic)
    guard case .mount(let intent, _) = DriveRulePolicy.decision(for: catalog.disks[1].identity, in: catalog,
        rules: [rule], capabilities: ruleCapabilities) else { Issue.record("Expected qualified read-only choice"); return }
    #expect(intent.access == .readOnly)
    let requiresWrite = try savedRule(catalog, preference: .readWriteIfQualified)
    #expect(DriveRulePolicy.decision(for: catalog.disks[1].identity, in: catalog,
        rules: [requiresWrite], capabilities: ruleCapabilities) == .blocked)
}

@Test func driveRulePostMountActionsConsumeOnlyLiveVerifiedRequestOnce() throws {
    let catalog = ruleCatalog(), rule = try savedRule(catalog), session = UUID(), request = UUID()
    let intent = ExistingVolumeMountIntent(target: catalog.disks[1].identity, filesystem: .ntfs, access: .readOnly)
    let mount = MountIdentity(mountID: UUID(), generation: 1, disk: intent.target, filesystemID: "9:1",
                              mountPath: "/fixture", accessMode: .readOnly)
    let early = ExistingVolumeMountStatus(operationID: UUID(), requestID: request, intent: intent,
        phase: .preparing, mutationMayHaveBegun: false, sequence: 2)
    let status = ExistingVolumeMountStatus(operationID: early.operationID, requestID: request, intent: intent,
        phase: .mounted, mutationMayHaveBegun: false, sequence: 4, mount: mount)
    var action = DriveRulePostMountIntent(requestID: request, intent: intent, sessionID: session, rule: rule)
    #expect(action.consume(status: early, sessionID: session, helperEpoch: intent.target.helperEpoch, mountVerified: false) == nil)
    #expect(action.consume(status: status, sessionID: session, helperEpoch: intent.target.helperEpoch, mountVerified: true) == rule)
    #expect(action.consume(status: status, sessionID: session, helperEpoch: intent.target.helperEpoch, mountVerified: true) == nil)
    for (currentSession, epoch, verified) in [(UUID(), intent.target.helperEpoch, true), (session, UUID(), true), (session, intent.target.helperEpoch, false)] {
        var stale = DriveRulePostMountIntent(requestID: request, intent: intent, sessionID: session, rule: rule)
        #expect(stale.consume(status: status, sessionID: currentSession, helperEpoch: epoch, mountVerified: verified) == nil)
        #expect(stale.consume(status: status, sessionID: session, helperEpoch: intent.target.helperEpoch, mountVerified: true) == nil)
    }
}
