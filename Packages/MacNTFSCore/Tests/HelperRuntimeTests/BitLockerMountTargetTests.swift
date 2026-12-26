import BitLockerAccess
import DiskDomain
import Foundation
import Testing
@testable import HelperRuntime

private struct BitLockerTargetFixture {
    let epoch = UUID(), wholeID = UUID(), partitionID = UUID()
    var generation: UInt64 = 1
    var internalMedia = false, protectedMedia = false, mounted = false
    var current = true, protectionComplete = true, topologyComplete = true
    var filesystem: FilesystemKind = .bitlocker
    var sector: UInt32 = 512
    var extentLength: UInt64 = 536_870_912
    var offset: UInt64 = 1_048_576
    var kind: DiskKind = .physical
    var registryBase: UInt64 = 1
    var partition: DiskIdentity {
        .init(helperEpoch: epoch, attachmentID: partitionID, generation: generation,
              bsdName: "disk999s1", registryEntryID: registryBase + 1)
    }
    var catalog: CatalogSnapshot {
        let whole = DiskIdentity(helperEpoch: epoch, attachmentID: wholeID, generation: generation,
                                 bsdName: "disk999", registryEntryID: registryBase)
        return .init(revision: generation, disks: [
            .init(identity: whole, displayName: "Pure BitLocker fixture", kind: kind,
                  geometry: .init(sizeBytes: 1_073_741_824, logicalSectorSize: sector, physicalSectorSize: sector),
                  isInternal: internalMedia, isWritable: false, partitionScheme: .gpt,
                  protectionReasons: protectedMedia ? [.startup] : [], topologyComplete: topologyComplete),
            .init(identity: partition, displayName: "Encrypted fixture", kind: .partition, parentIDs: [wholeID],
                  geometry: .init(sizeBytes: 536_870_912, logicalSectorSize: sector, physicalSectorSize: sector),
                  isInternal: internalMedia, isWritable: false,
                  partitionExtent: .init(startBytes: offset, lengthBytes: extentLength, typeIdentifier: "Microsoft Basic Data"),
                  volume: .init(filesystem: filesystem, label: "Fixture", uuid: nil, mount: mounted ?
                    .init(mountID: UUID(), generation: 1, disk: partition, filesystemID: "fixture:1",
                          mountPath: "/fixture/not-mounted", accessMode: .readOnly) : nil,
                                health: .unknown, encryption: .encrypted), topologyComplete: topologyComplete)
        ], protectionComplete: protectionComplete, observationsCurrent: current)
    }
}

@Suite struct BitLockerMountTargetTests {
    @Test func releasedContextDoesNotMistakeReusedBSDNamesForOriginalIdentities() throws {
        let original = BitLockerTargetFixture()
        let target = try BitLockerMountTarget.admit(original.partition, in: original.catalog)
        var replacement = BitLockerTargetFixture()
        replacement.registryBase = 100
        #expect(target.originalIdentitiesAbsent(in: replacement.catalog))
        #expect(!target.originalIdentitiesAbsent(in: original.catalog))
        replacement.registryBase = original.registryBase
        #expect(!target.originalIdentitiesAbsent(in: replacement.catalog))
        replacement.registryBase = 100; replacement.current = false
        #expect(!target.originalIdentitiesAbsent(in: replacement.catalog))
    }

    @Test func encryptedReadOnlyPartitionRemainsEligibleWithoutClaimingUnlockability() throws {
        let fixture = BitLockerTargetFixture()
        let target = try BitLockerMountTarget.admit(fixture.partition, in: fixture.catalog)
        #expect(target.partition.volume?.encryption == .encrypted)
        #expect(target.partition.isWritable == false)
        #expect(target.partition.volume?.mount == nil)
    }

    @Test func changedOrUnsafeAttachmentsRefuseBeforeOSAccess() {
        let original = BitLockerTargetFixture()
        var cases: [BitLockerTargetFixture] = []
        var value = original; value.generation += 1; cases.append(value)
        value = original; value.internalMedia = true; cases.append(value)
        value = original; value.protectedMedia = true; cases.append(value)
        value = original; value.current = false; cases.append(value)
        value = original; value.protectionComplete = false; cases.append(value)
        value = original; value.topologyComplete = false; cases.append(value)
        value = original; value.mounted = true; cases.append(value)
        value = original; value.filesystem = .ntfs; cases.append(value)
        value = original; value.sector = 4096; cases.append(value)
        value = original; value.extentLength -= 512; cases.append(value)
        value = original; value.offset = UInt64.max; cases.append(value)
        for fixture in cases {
            #expect(throws: BitLockerAccessError.unsafeAttachment) {
                try BitLockerMountTarget.admit(original.partition, in: fixture.catalog)
            }
        }
    }
}
