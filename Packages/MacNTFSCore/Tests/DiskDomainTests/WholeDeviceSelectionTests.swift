import Foundation
import Testing
@testable import DiskDomain

@Suite("Whole-device selection")
struct WholeDeviceSelectionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let advisoryEpoch = UUID()
    private let helperEpoch = UUID()

    @Test func `A then B resolves each helper identity despite identical names`() throws {
        let advisory = catalog(authoritative: false)
        let helper = catalog(authoritative: true)
        for index in 0..<2 {
            let request = WholeDeviceSelectionRequest(target: advisory.disks[index].identity, catalog: advisory, capturedAt: now)
            let selected = try WholeDeviceSelectionPolicy.select(request, in: helper, now: now)
            #expect(selected.identity == helper.disks[index].identity)
            #expect(selected.identity != request.target)
            #expect(selected.identity.helperEpoch == helperEpoch)
            #expect(selected.identity.generation == 7)
        }
    }

    @Test func `Same name capacity and BSD locator do not follow a replacement`() {
        let helper = catalog(authoritative: true, replacement: true)
        #expect(throws: WholeDeviceSelectionFailure.changedDevice) {
            try WholeDeviceSelectionPolicy.select(request(), in: helper, now: now)
        }
    }

    @Test func `Registry identity without matching locator and geometry is insufficient`() {
        for helper in [catalog(authoritative: true, renamedLocator: true), catalog(authoritative: true, resized: true)] {
            #expect(throws: WholeDeviceSelectionFailure.changedDevice) {
                try WholeDeviceSelectionPolicy.select(request(), in: helper, now: now)
            }
        }
    }

    @Test(arguments: [-31.0, 1.0])
    func `Expired and future intents fail closed`(offset: TimeInterval) {
        #expect(throws: WholeDeviceSelectionFailure.staleRequest) {
            try WholeDeviceSelectionPolicy.select(request(capturedAt: now.addingTimeInterval(offset)),
                in: catalog(authoritative: true), now: now)
        }
    }

    @Test func `Cached incomplete or invalidated helper catalogs are refused`() {
        let catalogs = [catalog(authoritative: true, observedAt: now.addingTimeInterval(-1)),
                        catalog(authoritative: true, observedAt: now.addingTimeInterval(1)),
                        catalog(authoritative: true, current: false), catalog(authoritative: true, protectionComplete: false)]
        for helper in catalogs {
            #expect(throws: WholeDeviceSelectionFailure.staleCatalog) {
                try WholeDeviceSelectionPolicy.select(request(), in: helper, now: now)
            }
        }
    }

    @Test func `Protected sibling and internal or incomplete targets are refused`() {
        for helper in [catalog(authoritative: true, protected: true), catalog(authoritative: true, internalMedia: true),
                       catalog(authoritative: true, complete: false)] {
            #expect(throws: WholeDeviceSelectionFailure.ineligibleDevice) {
                try WholeDeviceSelectionPolicy.select(request(), in: helper, now: now)
            }
        }
    }

    @Test func `Ambiguous registry and duplicate graph identities are refused`() {
        let helper = catalog(authoritative: true)
        let original = helper.disks[1]
        let duplicate = DiskSnapshot(identity: DiskIdentity(helperEpoch: helperEpoch, attachmentID: UUID(), generation: 1,
            bsdName: "disk99", registryEntryID: original.identity.registryEntryID), displayName: original.displayName,
            kind: .physical, geometry: original.geometry, isInternal: false, isWritable: true,
            partitionScheme: .gpt, topologyComplete: true)
        let ambiguous = CatalogSnapshot(revision: 2, disks: helper.disks + [duplicate], observedAt: now,
            protectionComplete: true, observationsCurrent: true)
        #expect(throws: WholeDeviceSelectionFailure.ambiguousDevice) {
            try WholeDeviceSelectionPolicy.select(request(), in: ambiguous, now: now)
        }
        let invalid = CatalogSnapshot(revision: 2, disks: helper.disks + [original], observedAt: now,
            protectionComplete: true, observationsCurrent: true)
        #expect(throws: WholeDeviceSelectionFailure.ambiguousDevice) {
            try WholeDeviceSelectionPolicy.select(request(), in: invalid, now: now)
        }
    }

    @Test func `Affected descendants must match across independent namespaces`() throws {
        let helper = catalog(authoritative: true)
        #expect(try WholeDeviceSelectionPolicy.select(request(), in: helper, now: now).identity == helper.disks[1].identity)
        for changed in [catalog(authoritative: true, extraPartition: true), catalog(authoritative: true, changedExtent: true)] {
            #expect(throws: WholeDeviceSelectionFailure.changedDevice) {
                try WholeDeviceSelectionPolicy.select(request(), in: changed, now: now)
            }
        }
    }

    @Test func `Advisory removal generation change protection and uncertainty revoke the intent`() {
        let intent = request()
        #expect(WholeDeviceSelectionPolicy.remainsCurrent(intent, in: intent.catalog))
        let changed = [catalog(authoritative: true), catalog(authoritative: false, protected: true),
                       catalog(authoritative: false, current: false), catalog(authoritative: false, extraPartition: true)]
        for snapshot in changed { #expect(!WholeDeviceSelectionPolicy.remainsCurrent(intent, in: snapshot)) }
        let removed = CatalogSnapshot(revision: 2, disks: [], observedAt: now,
            protectionComplete: true, observationsCurrent: true)
        #expect(!WholeDeviceSelectionPolicy.remainsCurrent(intent, in: removed))
    }

    @Test func `Advisory protected or stale identity cannot acquire helper authority`() {
        let protected = catalog(authoritative: false, protected: true)
        #expect(throws: WholeDeviceSelectionFailure.ineligibleDevice) {
            try WholeDeviceSelectionPolicy.select(WholeDeviceSelectionRequest(target: protected.disks[1].identity,
                catalog: protected, capturedAt: now), in: catalog(authoritative: true), now: now)
        }
        let stale = WholeDeviceSelectionRequest(target: catalog(authoritative: true).disks[1].identity,
            catalog: catalog(authoritative: false), capturedAt: now)
        #expect(throws: WholeDeviceSelectionFailure.changedDevice) {
            try WholeDeviceSelectionPolicy.select(stale, in: catalog(authoritative: true), now: now)
        }
    }

    private func request(capturedAt: Date? = nil) -> WholeDeviceSelectionRequest {
        let advisory = catalog(authoritative: false)
        return WholeDeviceSelectionRequest(target: advisory.disks[1].identity, catalog: advisory, capturedAt: capturedAt ?? now)
    }

    private func catalog(authoritative: Bool, replacement: Bool = false, renamedLocator: Bool = false, resized: Bool = false,
                         observedAt: Date? = nil, current: Bool = true, protectionComplete: Bool = true,
                         protected: Bool = false, internalMedia: Bool = false, complete: Bool = true,
                         extraPartition: Bool = false, changedExtent: Bool = false) -> CatalogSnapshot {
        let epoch = authoritative ? helperEpoch : advisoryEpoch
        let prefix = authoritative ? "10000000" : "20000000"
        var disks: [DiskSnapshot] = []
        for index in 0..<2 {
            let identity = DiskIdentity(helperEpoch: epoch,
                attachmentID: UUID(uuidString: "\(prefix)-0000-0000-0000-00000000000\(index + 1)")!,
                generation: authoritative ? 7 : 2, bsdName: renamedLocator && index == 1 ? "disk98" : "disk\(90 + index)",
                registryEntryID: replacement && index == 1 ? 9999 : UInt64(900 + index))
            disks.append(DiskSnapshot(identity: identity, displayName: "Portable SSD", kind: .physical,
                geometry: DiskGeometry(sizeBytes: resized && index == 1 ? 128_000_000_000 : 64_000_000_000,
                    logicalSectorSize: 512, physicalSectorSize: 512),
                isInternal: internalMedia && index == 1, isWritable: true, partitionScheme: .gpt, topologyComplete: complete))
        }
        let partition = DiskSnapshot(identity: DiskIdentity(helperEpoch: epoch,
            attachmentID: UUID(uuidString: "\(prefix)-0000-0000-0000-000000000003")!, generation: 1,
            bsdName: "disk91s1", registryEntryID: 903), displayName: "Archive", kind: .partition,
            parentIDs: [disks[1].id], isInternal: false, isWritable: true,
            partitionExtent: PartitionExtent(startBytes: changedExtent ? 2_097_152 : 1_048_576,
                lengthBytes: 32_000_000_000, typeIdentifier: "Microsoft Basic Data"),
            volume: VolumeSnapshot(filesystem: .ntfs, uuid: "shared-volume-uuid"),
            protectionReasons: protected ? [.timeMachineDestination] : [], topologyComplete: true)
        disks.append(partition)
        if extraPartition {
            disks.append(DiskSnapshot(identity: DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                bsdName: "disk91s2", registryEntryID: 904), displayName: "Extra", kind: .partition,
                parentIDs: [disks[1].id], isInternal: false, isWritable: true, topologyComplete: true))
        }
        return CatalogSnapshot(revision: 1, disks: disks, observedAt: observedAt ?? now,
            protectionComplete: protectionComplete, observationsCurrent: current)
    }
}
