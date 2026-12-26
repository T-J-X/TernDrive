import DiskDomain
import Foundation
import Testing

private let automaticMountEpoch = UUID()
private let automaticMountFilesystems: Set<FilesystemKind> = [.exfat]

private func automountFixture(generation: UInt64 = 1, filesystem: FilesystemKind = .exfat,
                              mounted: Bool = false, protected: Bool = false,
                              encryption: VolumeEncryption = .none, health: VolumeHealth = .unknown,
                              epoch: UUID = automaticMountEpoch) -> CatalogSnapshot {
    let physical = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: generation,
                                bsdName: "disk20", registryEntryID: generation * 2)
    let volume = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: generation,
                              bsdName: "disk20s1", registryEntryID: generation * 2 + 1)
    return CatalogSnapshot(revision: generation, disks: [
        DiskSnapshot(identity: physical, displayName: "External", kind: .physical,
                     isInternal: false, isRemovable: true, isWritable: true,
                     protectionReasons: protected ? [.timeMachineDestination] : [], topologyComplete: true),
        DiskSnapshot(identity: volume, displayName: "Volume", kind: .partition, parentIDs: [physical.attachmentID],
                     isInternal: false, isRemovable: true, isWritable: true,
                     volume: VolumeSnapshot(filesystem: filesystem,
                         mount: mounted ? MountIdentity(mountID: UUID(), generation: 1, disk: volume,
                             filesystemID: "20:1", mountPath: "/Volumes/Fixture", accessMode: .readWrite) : nil,
                         health: health, encryption: encryption), topologyComplete: true)
    ], protectionComplete: true, observationsCurrent: true)
}

private func emptyAutomountCatalog() -> CatalogSnapshot {
    CatalogSnapshot(revision: 0, disks: [], protectionComplete: true, observationsCurrent: true)
}

@Test(arguments: [FilesystemKind.ext2, .ext3, .ext4, .btrfs])
func linuxRecognitionNeverInheritsNativeAutomount(_ filesystem: FilesystemKind) {
    let catalog = automountFixture(filesystem: filesystem, health: .clean)
    let target = catalog.disks[1].identity
    #expect(AutomaticMountPolicy.candidate(for: target, in: catalog,
                                         qualifiedFilesystems: Set(FilesystemKind.allCases)) == nil)
}

@Test func automaticMountNeverReplaysAtApplicationStartup() {
    var tracker = AutomaticMountTracker()
    let catalog = automountFixture()
    #expect(tracker.candidates(in: catalog, enabled: true, qualifiedFilesystems: automaticMountFilesystems).isEmpty)
    #expect(tracker.candidates(in: catalog, enabled: true, qualifiedFilesystems: automaticMountFilesystems).isEmpty)
}

@Test func automaticMountAttemptIsConsumedBeforeDispatchAndNeverRetried() throws {
    var tracker = AutomaticMountTracker()
    _ = tracker.candidates(in: emptyAutomountCatalog(), enabled: true, qualifiedFilesystems: automaticMountFilesystems)
    let catalog = automountFixture()
    let candidate = try #require(tracker.candidates(in: catalog, enabled: true,
                                                   qualifiedFilesystems: automaticMountFilesystems).first)
    let claimResult1 = tracker.claim(candidate, in: catalog, qualifiedFilesystems: automaticMountFilesystems)
    #expect(claimResult1)
    let claimResult2 = !tracker.claim(candidate, in: catalog, qualifiedFilesystems: automaticMountFilesystems)
    #expect(claimResult2)
    #expect(tracker.candidates(in: catalog, enabled: true, qualifiedFilesystems: automaticMountFilesystems).isEmpty)
    _ = tracker.candidates(in: emptyAutomountCatalog(), enabled: true, qualifiedFilesystems: automaticMountFilesystems)
    #expect(tracker.candidates(in: catalog, enabled: true, qualifiedFilesystems: automaticMountFilesystems).isEmpty)
    let replacement = automountFixture(generation: 2)
    #expect(tracker.candidates(in: replacement, enabled: true, qualifiedFilesystems: automaticMountFilesystems).count == 1)
    let claimResult3 = !tracker.claim(candidate, in: replacement, qualifiedFilesystems: automaticMountFilesystems)
    #expect(claimResult3)
}

@Test func disabledArrivalsAndManualUnmountAreNeverUndone() throws {
    var tracker = AutomaticMountTracker()
    _ = tracker.candidates(in: emptyAutomountCatalog(), enabled: false, qualifiedFilesystems: automaticMountFilesystems)
    let catalog = automountFixture()
    _ = tracker.candidates(in: catalog, enabled: false, qualifiedFilesystems: automaticMountFilesystems)
    #expect(tracker.candidates(in: catalog, enabled: true, qualifiedFilesystems: automaticMountFilesystems).isEmpty)
    let replacement = automountFixture(generation: 2)
    #expect(tracker.candidates(in: replacement, enabled: true, qualifiedFilesystems: automaticMountFilesystems).count == 1)
    let whole = try #require(replacement.disks.first?.identity)
    tracker.suppress(whole, in: replacement)
    #expect(tracker.candidates(in: replacement, enabled: true, qualifiedFilesystems: automaticMountFilesystems).isEmpty)
}

@Test func automaticMountWaitsForQualificationAndCurrentProtection() throws {
    var tracker = AutomaticMountTracker()
    _ = tracker.candidates(in: emptyAutomountCatalog(), enabled: true, qualifiedFilesystems: automaticMountFilesystems)
    let catalog = automountFixture()
    #expect(tracker.candidates(in: catalog, enabled: true, qualifiedFilesystems: []).isEmpty)
    let candidate = try #require(tracker.candidates(in: catalog, enabled: true,
                                                   qualifiedFilesystems: automaticMountFilesystems).first)
    let stale = CatalogSnapshot(revision: 2, disks: catalog.disks, protectionComplete: true, observationsCurrent: false)
    let claimResult4 = !tracker.claim(candidate, in: stale, qualifiedFilesystems: automaticMountFilesystems)
    #expect(claimResult4)
    let incomplete = CatalogSnapshot(revision: 3, disks: catalog.disks, protectionComplete: false, observationsCurrent: true)
    let claimResult5 = !tracker.claim(candidate, in: incomplete, qualifiedFilesystems: automaticMountFilesystems)
    #expect(claimResult5)
    let claimResult6 = tracker.claim(candidate, in: catalog, qualifiedFilesystems: automaticMountFilesystems)
    #expect(claimResult6)
}

@Test func restartedCatalogBaselinesExistingVolumesWithoutReplayingRequests() throws {
    var tracker = AutomaticMountTracker()
    _ = tracker.candidates(in: emptyAutomountCatalog(), enabled: true,
                           qualifiedFilesystems: automaticMountFilesystems)
    let original = automountFixture()
    let candidate = try #require(tracker.candidates(in: original, enabled: true,
                                                   qualifiedFilesystems: automaticMountFilesystems).first)
    let claimed = tracker.claim(candidate, in: original, qualifiedFilesystems: automaticMountFilesystems)
    #expect(claimed)
    tracker.suppress(original.disks[0].identity, in: original)
    // An empty observation during restart must not forget the prior namespace.
    _ = tracker.candidates(in: emptyAutomountCatalog(), enabled: true,
                           qualifiedFilesystems: automaticMountFilesystems)
    let restartedEpoch = UUID()
    let existingAfterRestart = automountFixture(epoch: restartedEpoch)
    #expect(tracker.candidates(in: existingAfterRestart, enabled: true,
                               qualifiedFilesystems: automaticMountFilesystems).isEmpty)
    #expect(tracker.candidates(in: existingAfterRestart, enabled: true,
                               qualifiedFilesystems: automaticMountFilesystems).isEmpty)
    let staleClaim = tracker.claim(candidate, in: existingAfterRestart,
                                  qualifiedFilesystems: automaticMountFilesystems)
    #expect(!staleClaim)
    let newAttachment = automountFixture(generation: 2, epoch: restartedEpoch)
    #expect(tracker.candidates(in: newAttachment, enabled: true,
                               qualifiedFilesystems: automaticMountFilesystems).count == 1)
}

@Test func mixedEpochCatalogCannotEstablishTheRestartBaseline() {
    var tracker = AutomaticMountTracker()
    let original = automountFixture()
    _ = tracker.candidates(in: original, enabled: true, qualifiedFilesystems: automaticMountFilesystems)
    let restarted = automountFixture(epoch: UUID())
    let mixed = CatalogSnapshot(revision: 2, disks: [original.disks[0], restarted.disks[1]],
                                protectionComplete: true, observationsCurrent: true)
    #expect(tracker.candidates(in: mixed, enabled: true,
                               qualifiedFilesystems: automaticMountFilesystems).isEmpty)
    #expect(tracker.candidates(in: restarted, enabled: true,
                               qualifiedFilesystems: automaticMountFilesystems).isEmpty)
}

@Test func automaticNativeMountNeverAdmitsNTFSEncryptionOrUnsafeDiscovery() {
    for fixture in [automountFixture(filesystem: .ntfs), automountFixture(protected: true),
                    automountFixture(encryption: .unknown), automountFixture(encryption: .encrypted),
                    automountFixture(health: .dirty), automountFixture(health: .hibernated),
                    automountFixture(health: .unsupported), automountFixture(mounted: true)] {
        let target = fixture.disks[1].identity
        #expect(AutomaticMountPolicy.candidate(for: target, in: fixture,
                                               qualifiedFilesystems: [.ntfs, .exfat]) == nil)
    }
}

@Test func nativeUnclaimedArrivalExpiresWhenAttachmentDisappears() throws {
    var tracker = AutomaticMountTracker()
    _ = tracker.candidates(in: emptyAutomountCatalog(), enabled: true, qualifiedFilesystems: automaticMountFilesystems)
    let original = automountFixture()
    let pending = try #require(tracker.candidates(in: original, enabled: true, qualifiedFilesystems: automaticMountFilesystems).first)
    _ = tracker.candidates(in: emptyAutomountCatalog(), enabled: true, qualifiedFilesystems: automaticMountFilesystems)
    #expect(tracker.candidates(in: original, enabled: true, qualifiedFilesystems: automaticMountFilesystems).isEmpty)
    let replay = tracker.claim(pending, in: original, qualifiedFilesystems: automaticMountFilesystems)
    #expect(!replay)
    let replacement = automountFixture(generation: 2)
    #expect(tracker.candidates(in: replacement, enabled: true, qualifiedFilesystems: automaticMountFilesystems).count == 1)
}
