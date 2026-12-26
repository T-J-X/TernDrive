import DiskDomain
import Foundation
import Testing

private let providerEpoch = UUID()
private let providerFilesystems: Set<FilesystemKind> = [.ntfs, .ext2, .ext3, .ext4, .btrfs]
private func providerFixture(filesystem: FilesystemKind = .ntfs, access: MountAccessMode? = .readOnly,
                             epoch: UUID = providerEpoch, identities: [DiskIdentity]? = nil,
                             health: VolumeHealth = .unknown, protected: Bool = false, writable: Bool = true,
                             partitionWritable: Bool? = true, mount: MountIdentity? = nil,
                             kind: DiskKind = .partition) -> CatalogSnapshot {
    let whole = identities?.first ?? DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
        bsdName: "disk40", registryEntryID: 400)
    let leaf = identities?.last ?? DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
        bsdName: "disk40s1", registryEntryID: 401)
    return CatalogSnapshot(revision: 1, disks: [
        DiskSnapshot(identity: whole, displayName: "Fixture", kind: .physical,
            isInternal: false, isRemovable: true, isWritable: writable,
            protectionReasons: protected ? [.timeMachineDestination] : [], topologyComplete: true),
        DiskSnapshot(identity: leaf, displayName: "Data", kind: kind, parentIDs: [whole.attachmentID],
            isInternal: false, isRemovable: true, isWritable: partitionWritable,
            volume: VolumeSnapshot(filesystem: filesystem,
                mount: mount ?? access.map { MountIdentity(mountID: UUID(), generation: 1, disk: leaf,
                    filesystemID: "40:1", mountPath: "/Volumes/Fixture", accessMode: $0) },
                health: health, encryption: .none), topologyComplete: true)
    ], protectionComplete: true, observationsCurrent: true)
}

@Test(arguments: [true, false])
func qualifiedReadOnlyRuleCanClaimNTFSWithoutGrantingGlobalWrites(writable: Bool) throws {
    var tracker = ExistingProviderMountTracker()
    _ = tracker.candidates(in: emptyProviderCatalog(), enabled: true, qualifiedFilesystems: [])
    let catalog = providerFixture(writable: writable)
    let target = catalog.disks[1].identity
    #expect(tracker.candidates(in: catalog, enabled: true, qualifiedFilesystems: []).isEmpty)
    let candidate = try #require(tracker.candidates(in: catalog, enabled: true, qualifiedFilesystems: [],
        qualifiedReadOnlyTargets: [target]).first)
    #expect(candidate.access == .readOnly)
    // Revoking the rule's qualified capability between observation and claim refuses dispatch.
    let unqualifiedClaim = tracker.claim(candidate, in: catalog, qualifiedFilesystems: [])
    #expect(!unqualifiedClaim)
    let qualifiedClaim = tracker.claim(candidate, in: catalog, qualifiedFilesystems: [], qualifiedReadOnlyTargets: [target])
    #expect(qualifiedClaim)
    #expect(tracker.candidates(in: catalog, enabled: true, qualifiedFilesystems: [],
        qualifiedReadOnlyTargets: [target]).isEmpty)
    if !writable {
        #expect(ExistingProviderMountPolicy.candidate(for: target, in: catalog, qualifiedFilesystems: [.ntfs]) == nil)
    }
}
private func emptyProviderCatalog() -> CatalogSnapshot {
    CatalogSnapshot(revision: 0, disks: [], protectionComplete: true, observationsCurrent: true)
}

@Test func providerArrivalCanReplaceNativeReadOnlyNTFSMountExactlyOnce() throws {
    var tracker = ExistingProviderMountTracker()
    _ = tracker.candidates(in: emptyProviderCatalog(), enabled: true, qualifiedFilesystems: providerFilesystems)
    let catalog = providerFixture()
    let candidate = try #require(tracker.candidates(in: catalog, enabled: true,
        qualifiedFilesystems: providerFilesystems).first)
    #expect(candidate.access == .readWrite)
    #expect(candidate.filesystem == .ntfs)
    let claimed = tracker.claim(candidate, in: catalog, qualifiedFilesystems: providerFilesystems)
    #expect(claimed)
    #expect(tracker.candidates(in: catalog, enabled: true, qualifiedFilesystems: providerFilesystems).isEmpty)
    // A failed/uncertain request or disappearance does not create a retry allowance.
    _ = tracker.candidates(in: emptyProviderCatalog(), enabled: true, qualifiedFilesystems: providerFilesystems)
    #expect(tracker.candidates(in: catalog, enabled: true, qualifiedFilesystems: providerFilesystems).isEmpty)
}

@Test func providerArrivalWaitsForRecognitionAndQualification() throws {
    var tracker = ExistingProviderMountTracker()
    _ = tracker.candidates(in: emptyProviderCatalog(), enabled: true, qualifiedFilesystems: [])
    let unknown = providerFixture(filesystem: .unknown, access: nil)
    #expect(tracker.candidates(in: unknown, enabled: true, qualifiedFilesystems: []).isEmpty)
    let ext = providerFixture(filesystem: .ext4, access: nil, identities: unknown.disks.map(\.identity))
    #expect(tracker.candidates(in: ext, enabled: true, qualifiedFilesystems: []).isEmpty)
    let candidate = try #require(tracker.candidates(in: ext, enabled: true,
        qualifiedFilesystems: [.ext4]).first)
    #expect(candidate.access == .readOnly)
    let stale = CatalogSnapshot(revision: 2, disks: ext.disks, protectionComplete: true, observationsCurrent: false)
    let claimedStale = tracker.claim(candidate, in: stale, qualifiedFilesystems: [.ext4])
    #expect(!claimedStale)
    let claimed = tracker.claim(candidate, in: ext, qualifiedFilesystems: [.ext4])
    #expect(claimed)
}

@Test func providerEpochRestartAndDisabledArrivalsNeverReplay() throws {
    var tracker = ExistingProviderMountTracker()
    let initial = providerFixture()
    #expect(tracker.candidates(in: initial, enabled: true, qualifiedFilesystems: providerFilesystems).isEmpty)
    let arrival = providerFixture()
    let candidate = try #require(tracker.candidates(in: arrival, enabled: true,
        qualifiedFilesystems: providerFilesystems).first)
    let claimed = tracker.claim(candidate, in: arrival, qualifiedFilesystems: providerFilesystems)
    #expect(claimed)
    _ = tracker.candidates(in: emptyProviderCatalog(), enabled: true, qualifiedFilesystems: providerFilesystems)
    let epoch = UUID()
    let restarted = providerFixture(epoch: epoch)
    #expect(tracker.candidates(in: restarted, enabled: true, qualifiedFilesystems: providerFilesystems).isEmpty)
    let disabled = providerFixture(epoch: epoch)
    _ = tracker.candidates(in: disabled, enabled: false, qualifiedFilesystems: providerFilesystems)
    #expect(tracker.candidates(in: disabled, enabled: true, qualifiedFilesystems: providerFilesystems).isEmpty)
    let fresh = providerFixture(epoch: epoch)
    #expect(tracker.candidates(in: fresh, enabled: true, qualifiedFilesystems: providerFilesystems).count == 1)
}

@Test func providerManualEjectSuppressesLaterRecognizedSibling() {
    var tracker = ExistingProviderMountTracker()
    _ = tracker.candidates(in: emptyProviderCatalog(), enabled: true, qualifiedFilesystems: providerFilesystems)
    let unknown = providerFixture(filesystem: .unknown, access: nil)
    _ = tracker.candidates(in: unknown, enabled: true, qualifiedFilesystems: providerFilesystems)
    tracker.suppress(unknown.disks[0].identity, in: unknown)
    let recognized = providerFixture(filesystem: .btrfs, access: nil, identities: unknown.disks.map(\.identity))
    #expect(tracker.candidates(in: recognized, enabled: true, qualifiedFilesystems: providerFilesystems).isEmpty)
}

@Test(arguments: [FilesystemKind.ext2, .ext3, .ext4, .btrfs])
func providerLinuxCandidatesAreReadOnly(_ filesystem: FilesystemKind) throws {
    let catalog = providerFixture(filesystem: filesystem, access: nil)
    let candidate = try #require(ExistingProviderMountPolicy.candidate(for: catalog.disks[1].identity,
        in: catalog, qualifiedFilesystems: providerFilesystems))
    #expect(candidate.access == .readOnly)
}

@Test func providerPolicyRejectsProtectionHealthAndAlreadyWritableMounts() {
    let cases = [providerFixture(access: .readWrite), providerFixture(health: .dirty),
        providerFixture(health: .hibernated), providerFixture(protected: true)]
    for catalog in cases {
        #expect(ExistingProviderMountPolicy.candidate(for: catalog.disks[1].identity,
            in: catalog, qualifiedFilesystems: providerFilesystems) == nil)
    }
    let catalog = providerFixture()
    #expect(ExistingProviderMountPolicy.candidate(for: catalog.disks[1].identity,
        in: catalog, qualifiedFilesystems: []) == nil)
}

private func nativeMount(on disk: DiskIdentity, id: UUID = UUID(), generation: UInt64 = 1,
                         fsid: String = "40:1", path: String = "/Volumes/Fixture") -> MountIdentity {
    .init(mountID: id, generation: generation, disk: disk, filesystemID: fsid, mountPath: path, accessMode: .readOnly)
}

@Test func providerSwitchRequiresAnExactNativeReadOnlyMount() throws {
    let catalog = providerFixture()
    let identities = catalog.disks.map(\.identity)
    let target = identities[1]
    func allowed(_ mount: MountIdentity) -> Bool {
        let current = providerFixture(identities: identities, mount: mount)
        return ExistingProviderMountPolicy.candidate(for: target, in: current, qualifiedFilesystems: [.ntfs]) != nil
    }
    #expect(!allowed(nativeMount(on: identities[0])))
    #expect(!allowed(nativeMount(on: target, generation: 0)))
    for path in ["", "/", "//", "relative", "/Volumes//Fixture", "/Volumes/.", "/Volumes/../Fixture",
                 "/Volumes/Fix\u{0}ture", "/Volumes/Fix\nture", "/Volumes/" + String(repeating: "x", count: 256)] {
        #expect(!allowed(nativeMount(on: target, path: path)))
    }
    for fsid in ["", "0:0", "1", "1:2:3", "1:+2", "01:2", "2147483648:1", "1:-2147483649"] {
        #expect(!allowed(nativeMount(on: target, fsid: fsid)))
    }
    // getmntinfo produces two signed Int32 words. Existing custom mount roots remain valid.
    for fsid in ["-2147483648:2147483647", "-1:0", "0:-1", "40:1"] {
        #expect(allowed(nativeMount(on: target, fsid: fsid, path: "/mnt/外部 2")))
    }
}

@Test func providerSwitchRejectsAmbiguousMountOrProtectedSibling() throws {
    let catalog = providerFixture()
    let whole = catalog.disks[0].identity
    let target = catalog.disks[1].identity
    let original = try #require(catalog.disks[1].volume?.mount)
    let sibling = DiskIdentity(helperEpoch: whole.helperEpoch, attachmentID: UUID(), generation: 1,
                               bsdName: "disk40s2", registryEntryID: 402)
    func allowed(_ mount: MountIdentity, protected: Bool = false) -> Bool {
        let other = DiskSnapshot(identity: sibling, displayName: "Sibling", kind: .partition, parentIDs: [whole.attachmentID],
            isInternal: false, isWritable: true, volume: .init(filesystem: .exfat, mount: mount, encryption: .none),
            protectionReasons: protected ? [.timeMachineDestination] : [], topologyComplete: true)
        let current = CatalogSnapshot(revision: 2, disks: catalog.disks + [other], protectionComplete: true, observationsCurrent: true)
        return ExistingProviderMountPolicy.candidate(for: target, in: current, qualifiedFilesystems: [.ntfs]) != nil
    }
    let independent = nativeMount(on: sibling, fsid: "40:2", path: "/Volumes/Other")
    #expect(allowed(independent))
    #expect(!allowed(independent, protected: true))
    #expect(!allowed(nativeMount(on: sibling, fsid: "40:2")))
    #expect(!allowed(nativeMount(on: sibling, path: "/Volumes/Other")))
    #expect(!allowed(nativeMount(on: sibling, id: original.mountID, fsid: "40:2", path: "/Volumes/Other")))
}

@Test func providerClaimSeesAChangedParentOrRemountAtTheSamePath() throws {
    let initial = providerFixture()
    let whole = initial.disks[0].identity
    let target = initial.disks[1].identity
    let mount = try #require(initial.disks[1].volume?.mount)
    let newParent = DiskIdentity(helperEpoch: whole.helperEpoch, attachmentID: whole.attachmentID,
        generation: whole.generation + 1, bsdName: whole.bsdName, registryEntryID: whole.registryEntryID)
    let changed = [
        providerFixture(identities: [newParent, target], mount: mount),
        providerFixture(identities: [whole, target]),
        providerFixture(identities: [whole, target], mount: nativeMount(on: target, id: mount.mountID, generation: 2)),
        providerFixture(access: nil, identities: [whole, target])
    ]
    for snapshot in changed {
        var tracker = ExistingProviderMountTracker()
        _ = tracker.candidates(in: emptyProviderCatalog(), enabled: true, qualifiedFilesystems: [.ntfs])
        let candidate = try #require(tracker.candidates(in: initial, enabled: true, qualifiedFilesystems: [.ntfs]).first)
        let claimed = tracker.claim(candidate, in: snapshot, qualifiedFilesystems: [.ntfs])
        #expect(!claimed)
    }
}

@Test func providerCandidateRequiresSimplePartitionAndWritableLeafForWrites() {
    let synthetic = providerFixture(kind: .apfsVolume)
    #expect(ExistingProviderMountPolicy.candidate(for: synthetic.disks[1].identity, in: synthetic,
        qualifiedFilesystems: [.ntfs]) == nil)
    for writable: Bool? in [false, nil] {
        let catalog = providerFixture(partitionWritable: writable)
        let target = catalog.disks[1].identity
        #expect(ExistingProviderMountPolicy.candidate(for: target, in: catalog, qualifiedFilesystems: [.ntfs]) == nil)
        #expect(ExistingProviderMountPolicy.candidate(for: target, in: catalog, qualifiedFilesystems: [],
            qualifiedReadOnlyTargets: [target])?.access == .readOnly)
    }
}

@Test func providerUnclaimedArrivalExpiresWhenAttachmentDisappears() throws {
    var tracker = ExistingProviderMountTracker()
    _ = tracker.candidates(in: emptyProviderCatalog(), enabled: true, qualifiedFilesystems: providerFilesystems)
    let original = providerFixture()
    let pending = try #require(tracker.candidates(in: original, enabled: true, qualifiedFilesystems: providerFilesystems).first)
    _ = tracker.candidates(in: emptyProviderCatalog(), enabled: true, qualifiedFilesystems: providerFilesystems)
    #expect(tracker.candidates(in: original, enabled: true, qualifiedFilesystems: providerFilesystems).isEmpty)
    let replay = tracker.claim(pending, in: original, qualifiedFilesystems: providerFilesystems)
    #expect(!replay)
    let replacement = providerFixture()
    #expect(tracker.candidates(in: replacement, enabled: true, qualifiedFilesystems: providerFilesystems).count == 1)
}

@Test func providerMountRefusesAnAmbiguousRegistryOrNonLeafPartition() {
    let catalog = providerFixture()
    let whole = catalog.disks[0].identity
    let target = catalog.disks[1].identity
    for (registry, parent) in [(whole.registryEntryID, whole.attachmentID),
                               (target.registryEntryID, whole.attachmentID), (403, target.attachmentID)] {
        let identity = DiskIdentity(helperEpoch: whole.helperEpoch, attachmentID: UUID(), generation: 1,
                                    bsdName: "disk40s2", registryEntryID: registry)
        let other = DiskSnapshot(identity: identity, displayName: "Other",
            kind: parent == whole.attachmentID ? .partition : .apfsContainer, parentIDs: [parent],
            isInternal: false, isWritable: true, topologyComplete: true)
        let current = CatalogSnapshot(revision: 2, disks: catalog.disks + [other], protectionComplete: true,
                                      observationsCurrent: true)
        #expect(ExistingProviderMountPolicy.candidate(for: target, in: current, qualifiedFilesystems: [.ntfs]) == nil)
    }
}

@Test func providerMountWaitsForCurrentProtectionWithoutTrustingInvalidations() throws {
    var tracker = ExistingProviderMountTracker()
    _ = tracker.candidates(in: emptyProviderCatalog(), enabled: true, qualifiedFilesystems: [.ntfs])
    let original = providerFixture()
    let pending = try #require(tracker.candidates(in: original, enabled: true, qualifiedFilesystems: [.ntfs]).first)
    let invalid = CatalogSnapshot(revision: 2, disks: [], protectionComplete: false, observationsCurrent: false)
    _ = tracker.candidates(in: invalid, enabled: true, qualifiedFilesystems: [.ntfs])
    let uncertain = CatalogSnapshot(revision: 3, disks: original.disks, protectionComplete: false, observationsCurrent: true)
    let denied = tracker.claim(pending, in: uncertain, qualifiedFilesystems: [.ntfs])
    #expect(!denied)
    let confirmed = CatalogSnapshot(revision: 4, disks: original.disks, protectionComplete: true, observationsCurrent: true)
    let claimed = tracker.claim(pending, in: confirmed, qualifiedFilesystems: [.ntfs])
    #expect(claimed)
}
