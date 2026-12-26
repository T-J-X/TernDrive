import DiskDomain
import Foundation
import HelperRuntime
import OperationContracts
import Testing

private struct TargetFixture {
    let epoch = UUID(), wholeID = UUID(), partitionID = UUID()
    var filesystem: FilesystemKind = .ntfs
    var access: MountAccessMode = .readWrite
    var current = true, protected = false, internalMedia = false
    var health: VolumeHealth = .unknown
    var encryption: VolumeEncryption = .unknown
    var mounted: MountAccessMode?
    var malformedExtent = false
    var generation: UInt64 = 1

    var whole: DiskIdentity {
        .init(helperEpoch: epoch, attachmentID: wholeID, generation: generation, bsdName: "disk999", registryEntryID: 1)
    }
    var partition: DiskIdentity {
        .init(helperEpoch: epoch, attachmentID: partitionID, generation: generation, bsdName: "disk999s1", registryEntryID: 2)
    }
    var intent: ExistingVolumeMountIntent { .init(target: partition, filesystem: filesystem, access: access) }
    var catalog: CatalogSnapshot {
        .init(revision: generation, disks: [
            .init(identity: whole, displayName: "Owned policy fixture", kind: .physical,
                geometry: .init(sizeBytes: 1_073_741_824, logicalSectorSize: 512, physicalSectorSize: 512),
                isInternal: internalMedia, isWritable: true, partitionScheme: .gpt,
                protectionReasons: protected ? [.startup] : [], topologyComplete: true),
            .init(identity: partition, displayName: "Volume fixture", kind: .partition, parentIDs: [wholeID],
                geometry: .init(sizeBytes: 536_870_912, logicalSectorSize: 512, physicalSectorSize: 512),
                isInternal: internalMedia, isWritable: true,
                partitionExtent: .init(startBytes: malformedExtent ? UInt64.max : 1_048_576,
                    lengthBytes: 536_870_912, typeIdentifier: "Microsoft Basic Data"),
                volume: .init(filesystem: filesystem, label: "Fixture", uuid: "fixture-volume", mount: mounted.map {
                    .init(mountID: UUID(), generation: 1, disk: partition, filesystemID: "fixture:1",
                          mountPath: "/Volumes/NeverMountedFixture", accessMode: $0)
                }, health: health, encryption: encryption), topologyComplete: true)
        ], protectionComplete: true, observationsCurrent: current)
    }
}

@Suite struct ExistingMountTargetTests {
    @Test func simplePartitionScopeDoesNotTreatUnknownNTFSHealthAsQualifiedHealth() throws {
        let fixture = TargetFixture()
        let target = try ExistingVolumeMountTarget.admit(fixture.intent, in: fixture.catalog)
        #expect(target.partition.volume?.health == .unknown)
        #expect(target.partition.identity == fixture.partition)
        // Admission pins the scope; the exact worker must still independently inspect health before any write.
    }

    @Test func protectionIdentityAndGeometryChangesRejectBeforeAnyOSCall() throws {
        let original = TargetFixture()
        var cases = [TargetFixture]()
        var value = original; value.current = false; cases.append(value)
        value = original; value.protected = true; cases.append(value)
        value = original; value.internalMedia = true; cases.append(value)
        value = original; value.malformedExtent = true; cases.append(value)
        value = original; value.encryption = .encrypted; cases.append(value)
        value = original; value.generation += 1; cases.append(value)
        for fixture in cases {
            #expect(throws: (any Error).self) { try ExistingVolumeMountTarget.admit(original.intent, in: fixture.catalog) }
        }
    }

    @Test func knownUnsafeNTFSStatesAndExistingWritersNeverSwitch() throws {
        for state: VolumeHealth in [.dirty, .hibernated, .unsupported] {
            var fixture = TargetFixture(); fixture.health = state
            #expect(throws: HelperFailure.providerUnqualified) { try ExistingVolumeMountTarget.admit(fixture.intent, in: fixture.catalog) }
        }
        var fixture = TargetFixture(); fixture.mounted = .readWrite
        #expect(throws: HelperFailure.operationBusy) { try ExistingVolumeMountTarget.admit(fixture.intent, in: fixture.catalog) }
    }

    @Test func linuxIsReadOnlyAndAlreadyMountedLinuxIsNeverTakenOver() throws {
        for filesystem: FilesystemKind in [.ext2, .ext3, .ext4, .btrfs] {
            var fixture = TargetFixture(); fixture.filesystem = filesystem; fixture.access = .readOnly
            _ = try ExistingVolumeMountTarget.admit(fixture.intent, in: fixture.catalog)
            fixture.access = .readWrite
            #expect(throws: (any Error).self) { try ExistingVolumeMountTarget.admit(fixture.intent, in: fixture.catalog) }
            fixture.access = .readOnly; fixture.mounted = .readOnly
            #expect(throws: HelperFailure.operationBusy) { try ExistingVolumeMountTarget.admit(fixture.intent, in: fixture.catalog) }
        }
    }

    @Test func nativeReadOnlyNTFSSwitchPermitsOnlyMountFactChange() throws {
        var original = TargetFixture(); original.mounted = .readOnly
        let target = try ExistingVolumeMountTarget.admit(original.intent, in: original.catalog)
        var unmounted = original; unmounted.mounted = nil
        _ = try target.revalidated(original.intent, in: unmounted.catalog)
        unmounted.health = .clean
        #expect(throws: HelperFailure.targetChanged) { try target.revalidated(original.intent, in: unmounted.catalog) }
    }
}
