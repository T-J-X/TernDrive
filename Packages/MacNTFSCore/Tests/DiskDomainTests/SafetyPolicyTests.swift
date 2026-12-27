import Foundation
import Testing
@testable import DiskDomain

private struct GraphFixture {
    let epoch = UUID()
    let physicalID = UUID()
    let partitionID = UUID()
    let siblingID = UUID()
    let geometry = DiskGeometry(sizeBytes: 64 * 1_024 * 1_024 * 1_024, logicalSectorSize: 512, physicalSectorSize: 4096)

    func identity(_ id: UUID, _ name: String) -> DiskIdentity {
        DiskIdentity(helperEpoch: epoch, attachmentID: id, generation: 1, bsdName: name, registryEntryID: UInt64(name.utf8.reduce(0) { $0 + Int($1) }))
    }

    func physical(internalMedia: Bool? = false, writable: Bool? = true, complete: Bool = true, protected: Set<ProtectionReason> = []) -> DiskSnapshot {
        DiskSnapshot(identity: identity(physicalID, "disk8"), displayName: "Fixture", kind: .physical,
                     geometry: geometry, isInternal: internalMedia, isWritable: writable, serialNumber: "CLONED",
                     partitionScheme: .gpt, protectionReasons: protected, topologyComplete: complete)
    }

    func partition(_ id: UUID? = nil, protected: Set<ProtectionReason> = [], filesystem: FilesystemKind = .exfat,
                   label: String = "Data") -> DiskSnapshot {
        let nodeID = id ?? partitionID
        let sibling = nodeID == siblingID
        return DiskSnapshot(identity: identity(nodeID, sibling ? "disk8s2" : "disk8s1"), displayName: label,
                            kind: .partition, parentIDs: [physicalID], geometry: geometry,
                            partitionExtent: PartitionExtent(startBytes: sibling ? 32_212_254_720 : 1_048_576,
                                                             lengthBytes: 10_737_418_240, typeIdentifier: "Microsoft Basic Data"),
                            partitionUUID: "CLONED", volume: VolumeSnapshot(filesystem: filesystem, label: label, uuid: "CLONED"),
                            protectionReasons: protected, topologyComplete: true)
    }

    func catalog(_ disks: [DiskSnapshot], revision: UInt64 = 4, protectionComplete: Bool = true) -> CatalogSnapshot {
        CatalogSnapshot(revision: revision, disks: disks, protectionComplete: protectionComplete)
    }
}

@Suite("Disk identity and physical protection")
struct SafetyPolicyTests {
    @Test func malformedLocatorsCannotBeEligible() {
        let fixture = GraphFixture()
        for ending in ["\n", "\r\n", "\u{2028}", "\u{2029}"] {
            let id = fixture.identity(fixture.physicalID, "disk8" + ending)
            let disk = DiskSnapshot(identity: id, displayName: "Fixture", kind: .physical,
                                    geometry: fixture.geometry, isInternal: false, isWritable: true,
                                    partitionScheme: .gpt, topologyComplete: true)
            let result = EligibilityPolicy.evaluate(target: id, scope: .wholeDisk, in: fixture.catalog([disk]))
            #expect(result.reasons.contains(.unknownIdentity))
        }
    }

    @Test func `Reused device name never follows a retired attachment`() throws {
        var registry = AttachmentRegistry()
        let original = try registry.observe(bsdName: "disk8", registryEntryID: 45)
        #expect(try registry.observe(bsdName: "disk8", registryEntryID: 45) == original)
        registry.detach(bsdName: "disk8")
        let replacement = try registry.observe(bsdName: "disk8", registryEntryID: 45)
        #expect(replacement.attachmentID != original.attachmentID)
        #expect(replacement.generation > original.generation)
        #expect(!registry.contains(original))
        let epoch = registry.helperEpoch
        registry.invalidateAll()
        #expect(registry.helperEpoch != epoch)
        #expect(!registry.contains(replacement))
    }

    @Test func `Registry replacement invalidates without relying on a detach callback`() throws {
        var registry = AttachmentRegistry()
        let original = try registry.observe(bsdName: "disk8", registryEntryID: 45)
        let replacement = try registry.observe(bsdName: "disk8", registryEntryID: 46)
        #expect(replacement != original)
        #expect(!registry.contains(original))
    }

    @Test func `Cloned serials and UUIDs remain distinct graph attachments`() {
        let fixture = GraphFixture()
        let first = fixture.physical()
        let otherID = UUID()
        let other = DiskSnapshot(identity: fixture.identity(otherID, "disk9"), displayName: "Fixture", kind: .physical,
                                 geometry: fixture.geometry, isInternal: false, isWritable: true,
                                 serialNumber: "CLONED", partitionScheme: .gpt,
                                 volume: VolumeSnapshot(filesystem: .exfat, uuid: "CLONED"), topologyComplete: true)
        let catalog = fixture.catalog([first, fixture.partition(), other])
        #expect(EligibilityPolicy.evaluate(target: first.identity, scope: .wholeDisk, in: catalog).isEligible)
        #expect(EligibilityPolicy.evaluate(target: other.identity, scope: .wholeDisk, in: catalog).isEligible)
        #expect(first.id != other.id)
    }

    @Test(arguments: [FilesystemKind.other, .unknown, .bitlocker, .ntfs])
    func `Unsupported old contents do not deny whole device erase`(filesystem: FilesystemKind) {
        let fixture = GraphFixture()
        let whole = fixture.physical()
        let catalog = fixture.catalog([whole, fixture.partition(filesystem: filesystem)])
        #expect(EligibilityPolicy.evaluate(target: whole.identity, scope: .wholeDisk, in: catalog).isEligible)
    }

    @Test(arguments: [ProtectionReason.timeMachineDestination, .activeBackup, .apfsBackupRole, .ambiguousBackupMapping])
    func `Backup protection includes ordinary sibling partitions`(reason: ProtectionReason) {
        let fixture = GraphFixture()
        let target = fixture.partition()
        let catalog = fixture.catalog([fixture.physical(), target, fixture.partition(fixture.siblingID, protected: [reason])])
        let decision = EligibilityPolicy.evaluate(target: target.identity, scope: .existingPartition, in: catalog)
        #expect(!decision.isEligible)
        #expect(decision.protectionReasons.contains(reason))
        #expect(decision.reasons.contains(.protectedStorage))
    }

    @Test func `Backup label is not an authoritative protection signal`() {
        let fixture = GraphFixture()
        let disk = fixture.physical()
        #expect(EligibilityPolicy.evaluate(target: disk.identity, scope: .wholeDisk,
                                           in: fixture.catalog([disk, fixture.partition(label: "Backups")])).isEligible)
    }

    @Test func `External APFS boot volume protects its physical disk and siblings`() {
        let fixture = GraphFixture()
        let store = fixture.partition()
        let containerID = UUID()
        let container = DiskSnapshot(identity: fixture.identity(containerID, "disk10"), displayName: "APFS", kind: .apfsContainer,
                                     parentIDs: [store.id], topologyComplete: true)
        let boot = DiskSnapshot(identity: fixture.identity(UUID(), "disk10s1"), displayName: "System", kind: .apfsVolume,
                                parentIDs: [containerID], protectionReasons: [.startup, .system], topologyComplete: true)
        let sibling = fixture.partition(fixture.siblingID)
        let catalog = fixture.catalog([fixture.physical(), store, container, boot, sibling])
        #expect(!EligibilityPolicy.evaluate(target: fixture.physical().identity, scope: .wholeDisk, in: catalog).isEligible)
        #expect(!EligibilityPolicy.evaluate(target: sibling.identity, scope: .existingPartition, in: catalog).isEligible)
    }

    @Test func `Internal and uncertain location fail closed`() {
        let fixture = GraphFixture()
        for location in [true, nil] as [Bool?] {
            let disk = fixture.physical(internalMedia: location)
            #expect(!EligibilityPolicy.evaluate(target: disk.identity, scope: .wholeDisk, in: fixture.catalog([disk])).isEligible)
        }
    }

    @Test func `Missing backup observations and incomplete topology deny mutation`() {
        let fixture = GraphFixture()
        let disk = fixture.physical()
        #expect(EligibilityPolicy.evaluate(target: disk.identity, scope: .wholeDisk,
                                           in: fixture.catalog([disk], protectionComplete: false)).reasons.contains(.incompleteProtection))
        let incomplete = fixture.physical(complete: false)
        #expect(EligibilityPolicy.evaluate(target: incomplete.identity, scope: .wholeDisk,
                                           in: fixture.catalog([incomplete])).reasons.contains(.incompleteTopology))
    }

    @Test func `Missing ancestry and cycles are refused without recursing indefinitely`() {
        let fixture = GraphFixture()
        let whole = fixture.physical()
        let cycle = DiskSnapshot(identity: fixture.identity(fixture.partitionID, "disk8s1"), displayName: "Cycle", kind: .partition,
                                 parentIDs: [fixture.partitionID], topologyComplete: true)
        let missing = DiskSnapshot(identity: fixture.identity(fixture.partitionID, "disk8s1"), displayName: "Missing", kind: .partition,
                                   parentIDs: [UUID()], topologyComplete: true)
        for node in [cycle, missing] {
            #expect(EligibilityPolicy.evaluate(target: whole.identity, scope: .wholeDisk,
                                               in: fixture.catalog([whole, node])).reasons.contains(.invalidGraph))
        }
    }

    @Test func `Multi store APFS topology cannot be erased as a simple physical layout`() {
        let fixture = GraphFixture()
        let first = fixture.physical()
        let second = DiskSnapshot(identity: fixture.identity(UUID(), "disk9"), displayName: "Other", kind: .physical,
                                  geometry: fixture.geometry, isInternal: false, isWritable: true, topologyComplete: true)
        let container = DiskSnapshot(identity: fixture.identity(UUID(), "disk10"), displayName: "Multi", kind: .apfsContainer,
                                     parentIDs: [first.id, second.id], topologyComplete: true)
        #expect(EligibilityPolicy.evaluate(target: first.identity, scope: .wholeDisk,
                                           in: fixture.catalog([first, second, container])).reasons.contains(.unsupportedTopology))
    }

    @Test func `Partition scope cannot select a whole disk or APFS container`() {
        let fixture = GraphFixture()
        let whole = fixture.physical()
        let partition = fixture.partition()
        let container = DiskSnapshot(identity: fixture.identity(UUID(), "disk10"), displayName: "APFS", kind: .apfsContainer,
                                     parentIDs: [partition.id], topologyComplete: true)
        let catalog = fixture.catalog([whole, partition, container])
        #expect(EligibilityPolicy.evaluate(target: whole.identity, scope: .existingPartition, in: catalog).reasons.contains(.invalidScope))
        #expect(EligibilityPolicy.evaluate(target: partition.identity, scope: .existingPartition, in: catalog).reasons.contains(.invalidScope))
        #expect(EligibilityPolicy.evaluate(target: container.identity, scope: .wholeDisk, in: catalog).reasons.contains(.invalidScope))
    }

    @Test func `External Boolean without live media object identity cannot grant admission`() {
        let fixture = GraphFixture()
        let identity = DiskIdentity(helperEpoch: fixture.epoch, attachmentID: fixture.physicalID, generation: 1, bsdName: "disk8")
        let disk = DiskSnapshot(identity: identity, displayName: "Unproven", kind: .physical,
                                geometry: fixture.geometry, isInternal: false, isWritable: true, topologyComplete: true)
        #expect(EligibilityPolicy.evaluate(target: identity, scope: .wholeDisk,
                                           in: fixture.catalog([disk])).reasons.contains(.unknownIdentity))
    }

    @Test func `Partition reformat refuses overlapping sibling extents`() {
        let fixture = GraphFixture()
        let target = fixture.partition()
        let overlapping = DiskSnapshot(identity: fixture.identity(fixture.siblingID, "disk8s2"), displayName: "Overlap", kind: .partition,
                                       parentIDs: [fixture.physicalID], partitionExtent: target.partitionExtent, topologyComplete: true)
        #expect(EligibilityPolicy.evaluate(target: target.identity, scope: .existingPartition,
                                           in: fixture.catalog([fixture.physical(), target, overlapping])).reasons.contains(.invalidGeometry))
    }

    @Test func `Safe eject allows write protected physical media but preserves protection and scope`() {
        let fixture = GraphFixture()
        let whole = fixture.physical(writable: false)
        let partition = fixture.partition()
        let catalog = fixture.catalog([whole, partition])
        #expect(EligibilityPolicy.evaluateEject(target: whole.identity, in: catalog).isEligible)
        #expect(!EligibilityPolicy.evaluate(target: whole.identity, scope: .wholeDisk, in: catalog).isEligible)
        #expect(EligibilityPolicy.evaluateEject(target: partition.identity, in: catalog).reasons.contains(.invalidScope))
        let protected = fixture.catalog([whole, fixture.partition(protected: [.timeMachineDestination])])
        #expect(!EligibilityPolicy.evaluateEject(target: whole.identity, in: protected).isEligible)
    }

    @Test func `Protected catalog and eligibility encode sets deterministically`() throws {
        let fixture = GraphFixture()
        let disk = fixture.physical(protected: [.system, .startup, .recovery, .internalMedia])
        let catalog = fixture.catalog([disk])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(catalog)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let disks = try #require(json["disks"] as? [[String: Any]])
        #expect(disks.first?["protectionReasons"] as? [String] == ["internalMedia", "recovery", "startup", "system"])
        for _ in 0..<20 {
            let decoded = try JSONDecoder().decode(CatalogSnapshot.self, from: encoded)
            #expect(try encoder.encode(decoded) == encoded)
        }
        let decision = EligibilityPolicy.evaluate(target: disk.identity, scope: .wholeDisk, in: catalog)
        let decisionBytes = try encoder.encode(decision)
        #expect(try encoder.encode(JSONDecoder().decode(EligibilityDecision.self, from: decisionBytes)) == decisionBytes)
    }

    @Test func `Mount scope stays on a volume and read only access permits write protected media`() {
        let fixture = GraphFixture()
        let whole = fixture.physical(writable: false)
        let target = fixture.partition()
        let sibling = fixture.partition(fixture.siblingID)
        let catalog = fixture.catalog([whole, target, sibling])
        let readOnly = EligibilityPolicy.evaluateMount(target: target.identity, access: .readOnly, in: catalog)
        #expect(readOnly.isEligible)
        #expect(readOnly.affectedIdentities == [target.identity])
        #expect(!EligibilityPolicy.evaluateMount(target: target.identity, access: .readWrite, in: catalog).isEligible)
        #expect(!EligibilityPolicy.evaluateMount(target: whole.identity, access: .readOnly, in: catalog).isEligible)
        #expect(!EligibilityPolicy.evaluateUnmount(target: target.identity, in: catalog).isEligible)
    }

    @Test func `Normal unmount admits an observed read only volume and still denies a protected sibling`() {
        let fixture = GraphFixture()
        let identity = fixture.partition().identity
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: identity, filesystemID: "fixture-fsid",
                                  mountPath: "/Volumes/Fixture", accessMode: .readOnly)
        let target = DiskSnapshot(identity: identity, displayName: "Fixture", kind: .partition, parentIDs: [fixture.physicalID],
                                  volume: VolumeSnapshot(filesystem: .exfat, mount: mount), topologyComplete: true)
        let catalog = fixture.catalog([fixture.physical(writable: false), target])
        #expect(EligibilityPolicy.evaluateUnmount(target: identity, in: catalog).isEligible)
        let protected = fixture.catalog(catalog.disks + [fixture.partition(fixture.siblingID, protected: [.timeMachineDestination])])
        #expect(!EligibilityPolicy.evaluateUnmount(target: identity, in: protected).isEligible)
    }
}

@Suite("Current user-context copy destinations")
struct CopyDestinationPolicyTests {
    private let graph = GraphFixture()

    private func fixture(current: Bool = true, filesystem: FilesystemKind = .exfat, access: MountAccessMode = .readWrite,
                         internalMedia: Bool? = false, protection: Set<ProtectionReason> = [],
                         path: String = "/Volumes/Fixture", fsid: String = "8:1") -> (CatalogSnapshot, MountIdentity) {
        let identity = graph.partition().identity
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: identity, filesystemID: fsid,
                                  mountPath: path, accessMode: access)
        let volume = DiskSnapshot(identity: identity, displayName: "Fixture", kind: .partition, parentIDs: [graph.physicalID],
                                  volume: VolumeSnapshot(filesystem: filesystem, mount: mount), topologyComplete: true)
        return (CatalogSnapshot(revision: 1, disks: [graph.physical(internalMedia: internalMedia), volume,
                                                     graph.partition(graph.siblingID, protected: protection)],
                                protectionComplete: false, observationsCurrent: current), mount)
    }

    @Test func `Unresolved unrelated backup configuration does not block current native user copying`() {
        let (catalog, mount) = fixture()
        let decision = CopyDestinationPolicy.evaluate(mount: mount, in: catalog)
        #expect(decision.isEligible)
        #expect(decision.physicalDiskID == graph.physicalID)
        #expect(decision.affectedIdentities == [mount.disk])
        #expect(!EligibilityPolicy.evaluateMount(target: mount.disk, access: .readWrite, in: catalog).isEligible)
        #expect(!EligibilityPolicy.evaluateEject(target: graph.physical().identity, in: catalog).isEligible)
    }

    @Test func `A pending discovery event blocks copying even while the old mount is still displayed`() {
        let (catalog, mount) = fixture(current: false)
        #expect(CopyDestinationPolicy.evaluate(mount: mount, in: catalog).reasons.contains(.staleObservation))
        let defaultFreshness = CatalogSnapshot(revision: catalog.revision, disks: catalog.disks, protectionComplete: true)
        #expect(!CopyDestinationPolicy.evaluate(mount: mount, in: defaultFreshness).isEligible)
    }

    @Test func copyRequiresValidMountObservationSyntax() {
        for path in ["/", "//", "relative", "/Volumes//Data", "/Volumes/./Data", "/Volumes/../Data", "/Volumes/Data/",
                     "/Volumes/Data\u{0}", "/Volumes/Data\n", "/Volumes/" + String(repeating: "x", count: 256)] {
            let (catalog, mount) = fixture(path: path)
            #expect(CopyDestinationPolicy.evaluate(mount: mount, in: catalog).reasons.contains(.mountChanged))
        }
        for fsid in ["", "0:0", "8", "08:1", "8:+1", "8:1:2", "2147483648:1", "8:-2147483649"] {
            let (catalog, mount) = fixture(fsid: fsid)
            #expect(CopyDestinationPolicy.evaluate(mount: mount, in: catalog).reasons.contains(.mountChanged))
        }
        let (catalog, mount) = fixture(path: "/mnt/外部 2", fsid: "-2147483648:2147483647")
        #expect(CopyDestinationPolicy.evaluate(mount: mount, in: catalog).isEligible)
    }

    @Test func excludedMountsStillCompeteForNativeCopyIdentity() {
        let (catalog, mount) = fixture(path: "/Volumes/Café")
        let sibling = graph.partition(graph.siblingID).identity
        func decision(id: UUID = UUID(), path: String = "/Volumes/Other", fsid: String = "8:2") -> EligibilityDecision {
            let other = MountIdentity(mountID: id, generation: 1, disk: sibling, filesystemID: fsid,
                                      mountPath: path, accessMode: .readOnly)
            let disk = DiskSnapshot(identity: sibling, displayName: "Other", kind: .partition, parentIDs: [graph.physicalID],
                                    isWritable: false, volume: .init(filesystem: .ntfs, mount: other), topologyComplete: true)
            let current = CatalogSnapshot(revision: 2, disks: catalog.disks.filter { $0.id != sibling.attachmentID } + [disk],
                                          protectionComplete: false, observationsCurrent: true)
            return CopyDestinationPolicy.evaluate(mount: mount, in: current)
        }
        #expect(decision().isEligible)
        #expect(decision(path: mount.mountPath).reasons.contains(.mountChanged))
        #expect(decision(path: "/Volumes/Cafe\u{301}").reasons.contains(.mountChanged))
        #expect(decision(id: mount.mountID).reasons.contains(.mountChanged))
        #expect(decision(fsid: mount.filesystemID).reasons.contains(.mountChanged))
    }

    @Test func writableMountCannotOverrideContradictoryStorageAncestry() {
        let partition = graph.partition().identity
        let container = graph.identity(UUID(), "disk10")
        let apfs = graph.identity(UUID(), "disk10s1")
        func decision(apfsVolume: Bool, internalID: UUID? = nil, readOnlyID: UUID? = nil) -> EligibilityDecision {
            let target = apfsVolume ? apfs : partition
            let mount = MountIdentity(mountID: UUID(), generation: 1, disk: target, filesystemID: "8:1",
                                      mountPath: "/Volumes/Fixture", accessMode: .readWrite)
            func node(_ identity: DiskIdentity, kind: DiskKind, parent: UUID) -> DiskSnapshot {
                DiskSnapshot(identity: identity, displayName: identity.bsdName, kind: kind, parentIDs: [parent],
                             isInternal: identity.attachmentID == internalID, isWritable: identity.attachmentID != readOnlyID,
                             volume: identity == target ? .init(filesystem: apfsVolume ? .apfs : .exfat, mount: mount) : nil,
                             topologyComplete: true)
            }
            var disks = [graph.physical(), node(partition, kind: .partition, parent: graph.physicalID)]
            if apfsVolume {
                disks.append(node(container, kind: .apfsContainer, parent: partition.attachmentID))
                disks.append(node(apfs, kind: .apfsVolume, parent: container.attachmentID))
            }
            let catalog = CatalogSnapshot(revision: 1, disks: disks, protectionComplete: true, observationsCurrent: true)
            return CopyDestinationPolicy.evaluate(mount: mount, in: catalog)
        }
        for apfsVolume in [false, true] {
            #expect(decision(apfsVolume: apfsVolume).isEligible)
            for identity in apfsVolume ? [partition, container, apfs] : [partition] {
                #expect(decision(apfsVolume: apfsVolume, internalID: identity.attachmentID).reasons.contains(.internalMedia))
                #expect(decision(apfsVolume: apfsVolume, readOnlyID: identity.attachmentID).reasons.contains(.readOnlyMedia))
            }
        }
    }

    @Test func `Equivalent Unicode spelling cannot substitute for the observed copy destination`() {
        let (catalog, mount) = fixture(path: "/Volumes/Café")
        let respelled = MountIdentity(mountID: mount.mountID, generation: mount.generation, disk: mount.disk,
                                      filesystemID: mount.filesystemID, mountPath: "/Volumes/Cafe\u{301}",
                                      accessMode: mount.accessMode, ownerUserID: mount.ownerUserID)
        #expect(mount.mountPath == respelled.mountPath)
        #expect(mount != respelled)
        #expect(Set([mount, respelled, mount]).count == 2)
        #expect(CopyDestinationPolicy.evaluate(mount: mount, in: catalog).isEligible)
        #expect(CopyDestinationPolicy.evaluate(mount: respelled, in: catalog).reasons.contains(.mountChanged))
    }

    @Test func `A new mount at the same visible path does not inherit old copy authority`() {
        let (catalog, mount) = fixture()
        let previous = MountIdentity(mountID: UUID(), generation: mount.generation, disk: mount.disk,
                                     filesystemID: mount.filesystemID, mountPath: mount.mountPath, accessMode: .readWrite)
        #expect(CopyDestinationPolicy.evaluate(mount: previous, in: catalog).reasons.contains(.mountChanged))
    }

    @Test(arguments: [ProtectionReason.startup, .system, .timeMachineDestination, .activeBackup, .apfsBackupRole, .ambiguousBackupMapping])
    func `Known protection or uncertainty on a sibling still blocks ordinary copying`(reason: ProtectionReason) {
        let (catalog, mount) = fixture(protection: [reason])
        #expect(!CopyDestinationPolicy.evaluate(mount: mount, in: catalog).isEligible)
    }

    @Test func `Internal and unknown physical location cannot become copy destinations`() {
        for location in [true, nil] as [Bool?] {
            let (catalog, mount) = fixture(internalMedia: location)
            #expect(!CopyDestinationPolicy.evaluate(mount: mount, in: catalog).isEligible)
        }
    }

    @Test func `A writable looking NTFS mount and a read only native mount remain unavailable`() {
        let (ntfs, writableLooking) = fixture(filesystem: .ntfs)
        #expect(CopyDestinationPolicy.evaluate(mount: writableLooking, in: ntfs).reasons.contains(.unsupportedFilesystem))
        let (native, readOnly) = fixture(access: .readOnly)
        #expect(CopyDestinationPolicy.evaluate(mount: readOnly, in: native).reasons.contains(.readOnlyMount))
    }
}

@Suite("Geometry and labels")
struct GeometryAndLabelTests {
    @Test func `Overflowing extent is rejected without wrapping to a small valid range`() {
        let geometry = DiskGeometry(sizeBytes: UInt64.max - 511, logicalSectorSize: 512, physicalSectorSize: 4096)
        let extent = PartitionExtent(startBytes: UInt64.max - 511, lengthBytes: 1024, typeIdentifier: "Data")
        #expect(GeometryPolicy.validate(extent: extent, on: geometry, scheme: .gpt).contains(.overflow))
    }

    @Test func `MBR address limit depends on logical sectors and is not a universal two TiB rule`() {
        let size: UInt64 = 3 * 1024 * 1024 * 1024 * 1024
        let extent = PartitionExtent(startBytes: 1_048_576, lengthBytes: size - 1_048_576, typeIdentifier: "Data")
        let smallSectors = DiskGeometry(sizeBytes: size, logicalSectorSize: 512, physicalSectorSize: 4096)
        let largeSectors = DiskGeometry(sizeBytes: size, logicalSectorSize: 4096, physicalSectorSize: 4096)
        #expect(GeometryPolicy.validate(extent: extent, on: smallSectors, scheme: .mbr).contains(.mbrAddressOverflow))
        #expect(!GeometryPolicy.validate(extent: extent, on: largeSectors, scheme: .mbr).contains(.mbrAddressOverflow))
    }

    @Test func `Unknown physical geometry and zero logical size fail closed`() {
        #expect(GeometryPolicy.validate(DiskGeometry(sizeBytes: 1024, logicalSectorSize: 512, physicalSectorSize: nil)) == [.unknownPhysicalSectorSize])
        #expect(GeometryPolicy.validate(DiskGeometry(sizeBytes: 1024, logicalSectorSize: 0, physicalSectorSize: 0)).contains(.unsupportedLogicalSectorSize))
    }

    @Test func `Labels are bounded using the selected filesystem encoding`() {
        #expect(LabelPolicy.validate(String(repeating: "😀", count: 6), for: .exfat).contains(.tooLong))
        #expect(LabelPolicy.validate("Mac/Volume", for: .apfs).contains(.pathSeparator))
        for kind in [FilesystemKind.ntfs, .exfat, .apfs, .hfsPlusJournaled] {
            for label in ["A/\u{301}B", "A\\\u{301}B"] {
                #expect(LabelPolicy.validate(label, for: kind).contains(.pathSeparator))
            }
        }
        for kind in [FilesystemKind.ntfs, .exfat, .hfsPlusJournaled] {
            #expect(LabelPolicy.validate("A:\u{301}B", for: kind).contains(.forbiddenCharacter))
            #expect(LabelPolicy.validate("A\u{301}B", for: kind).isEmpty)
        }
        #expect(LabelPolicy.validate("HELLO\u{0}WORLD", for: .fat32).contains(.controlCharacter))
        #expect(LabelPolicy.validate("é", for: .fat32).contains(.unsupportedEncoding))
        #expect(LabelPolicy.validate("ARCHIVE", for: .fat32).isEmpty)
        #expect(FilesystemKind.fat32.maximumFileSize == 4_294_967_295)
    }
}

@Suite("Prepared plan freshness")
struct PreparedPlanTests {
    private let fixture = GraphFixture()
    let session = UUID()
    let provider = ProviderBuildIdentity(identifier: "fixture", version: "1", digest: "build-one")
    let now = Date(timeIntervalSinceReferenceDate: 100)

    func plan(catalog: CatalogSnapshot, scope: FormatScope = .wholeDisk, preservation: PartitionPreservation? = nil) -> PreparedOperation {
        let target = scope == .wholeDisk ? fixture.physical().identity : fixture.partition().identity
        return PreparedOperation(id: UUID(), requestID: UUID(), clientSessionID: session, helperEpoch: fixture.epoch,
                                 draft: FormatDraft(target: target, scope: scope, filesystem: .exfat,
                                                    scheme: scope == .wholeDisk ? .gpt : nil, label: "DATA"),
                                 topologyRevision: catalog.revision,
                                 affectedIdentities: EligibilityPolicy.evaluate(target: target, scope: scope, in: catalog).affectedIdentities,
                                 providerBuild: provider, createdAt: now, expiresAt: now.addingTimeInterval(120), digest: "confirmed",
                                 partitionPreservation: preservation)
    }

    func validate(_ plan: PreparedOperation, in catalog: CatalogSnapshot, epoch: UUID? = nil, session: UUID? = nil,
                  provider: ProviderBuildIdentity? = nil, digest: String = "confirmed", at date: Date? = nil) -> Set<PlanInvalidation> {
        PreparedOperationPolicy.validate(plan, in: catalog, helperEpoch: epoch ?? fixture.epoch, clientSessionID: session ?? self.session,
                                         providerBuild: provider ?? self.provider, confirmedDigest: digest, now: date ?? now)
    }

    @Test func `Current plan is valid and every authority binding invalidates independently`() {
        let catalog = fixture.catalog([fixture.physical(), fixture.partition()])
        let prepared = plan(catalog: catalog)
        #expect(validate(prepared, in: catalog).isEmpty)
        #expect(validate(prepared, in: catalog, epoch: UUID()).contains(.helperRestarted))
        #expect(validate(prepared, in: catalog, session: UUID()).contains(.sessionChanged))
        #expect(validate(prepared, in: catalog, provider: ProviderBuildIdentity(identifier: "fixture", version: "2", digest: "new")).contains(.providerChanged))
        #expect(validate(prepared, in: catalog, digest: "other").contains(.confirmationChanged))
        #expect(validate(prepared, in: catalog, at: now.addingTimeInterval(120)).contains(.expired))
        #expect(validate(prepared, in: fixture.catalog(catalog.disks, revision: 5)).contains(.topologyChanged))
    }

    @Test func `A replacement reusing diskN cannot satisfy a historical plan`() {
        let catalog = fixture.catalog([fixture.physical(), fixture.partition()])
        let prepared = plan(catalog: catalog)
        let replacement = DiskSnapshot(identity: fixture.identity(UUID(), "disk8"), displayName: "Fixture", kind: .physical,
                                       geometry: fixture.geometry, isInternal: false, isWritable: true, topologyComplete: true)
        #expect(validate(prepared, in: fixture.catalog([replacement])).contains(.targetChanged))
    }

    @Test func `New descendant invalidates scope even if an adapter failed to increment revision`() {
        let catalog = fixture.catalog([fixture.physical(), fixture.partition()])
        let prepared = plan(catalog: catalog)
        #expect(validate(prepared, in: fixture.catalog(catalog.disks + [fixture.partition(fixture.siblingID)])).contains(.affectedScopeChanged))
    }

    @Test func `Partition plan binds exact sibling extents and cannot carry a scheme rewrite`() throws {
        let target = fixture.partition()
        let sibling = fixture.partition(fixture.siblingID)
        let catalog = fixture.catalog([fixture.physical(), target, sibling])
        let preservation = PartitionPreservation(physicalDisk: fixture.physical().identity, scheme: .gpt, targetExtent: try #require(target.partitionExtent),
                                                 siblingExtents: [sibling.id: try #require(sibling.partitionExtent)])
        #expect(validate(plan(catalog: catalog, scope: .existingPartition, preservation: preservation), in: catalog).isEmpty)
        #expect(validate(plan(catalog: catalog, scope: .existingPartition), in: catalog).contains(.preservationChanged))
        let draft = FormatDraft(target: target.identity, scope: .existingPartition, filesystem: .exfat, scheme: .mbr, label: "DATA")
        #expect(FormatDraftPolicy.validate(draft, in: catalog).contains(.schemeNotAllowed))
    }

    @Test func `Partition preservation encodes deterministically and survives wire roundtrip`() throws {
        let first = UUID()
        let second = UUID()
        let extent = PartitionExtent(startBytes: 1_048_576, lengthBytes: 1_048_576, typeIdentifier: "Data")
        let a = PartitionPreservation(physicalDisk: fixture.physical().identity, scheme: .gpt, targetExtent: extent, siblingExtents: [first: extent, second: extent])
        let b = PartitionPreservation(physicalDisk: fixture.physical().identity, scheme: .gpt, targetExtent: extent, siblingExtents: [second: extent, first: extent])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(a)
        #expect(encoded == (try encoder.encode(b)))
        #expect(try JSONDecoder().decode(PartitionPreservation.self, from: encoded) == a)
    }

    @Test func `Partition plan rejects a replaced physical parent even when child identity and revision are unchanged`() throws {
        let target = fixture.partition()
        let before = fixture.catalog([fixture.physical(), target])
        let preservation = PartitionPreservation(physicalDisk: fixture.physical().identity, scheme: .gpt,
                                                 targetExtent: try #require(target.partitionExtent), siblingExtents: [:])
        let prepared = plan(catalog: before, scope: .existingPartition, preservation: preservation)
        #expect(validate(prepared, in: before).isEmpty)
        let replacementID = UUID()
        let replacement = DiskSnapshot(identity: fixture.identity(replacementID, "disk9"), displayName: "Replacement", kind: .physical,
                                       geometry: fixture.geometry, isInternal: false, isWritable: true, partitionScheme: .gpt, topologyComplete: true)
        let reparented = DiskSnapshot(identity: target.identity, displayName: target.displayName, kind: .partition,
                                      parentIDs: [replacementID], geometry: target.geometry, partitionExtent: target.partitionExtent,
                                      volume: target.volume, topologyComplete: true)
        #expect(validate(prepared, in: fixture.catalog([replacement, reparented])).contains(.preservationChanged))
    }
}
