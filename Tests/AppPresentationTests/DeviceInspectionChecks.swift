import DiskDiscovery
import DiskDomain
import Foundation
import Testing
@testable import TernDrive

@MainActor
struct DeviceInspectionChecks {
    private struct Attachment {
        let epoch = UUID()
        let parent = UUID()
        let partition = UUID()
    }

    private func selection(_ attachment: Attachment = Attachment(), revision: UInt64 = 1, filesystem: FilesystemKind = .fat16,
                           parentID: UInt64 = 100, start: UInt64 = 1_048_576,
                           sector: UInt32 = 512, parentSize: UInt64 = 2_147_483_648,
                           scheme: PartitionScheme = .gpt, partitionUUID: String? = nil,
                           volumeUUID: String? = nil) throws -> BootInspectionRequest {
        let whole = DiskIdentity(helperEpoch: attachment.epoch, attachmentID: attachment.parent, generation: 1,
                                 bsdName: "disk20", registryEntryID: parentID)
        let volume = DiskIdentity(helperEpoch: attachment.epoch, attachmentID: attachment.partition, generation: 1,
                                  bsdName: "disk20s1", registryEntryID: 101)
        let disk = DiskSnapshot(identity: whole, displayName: "Fixture", kind: .physical,
            geometry: .init(sizeBytes: parentSize, logicalSectorSize: sector, physicalSectorSize: 4096),
            isInternal: false, partitionScheme: scheme, topologyComplete: true)
        let partition = DiskSnapshot(identity: volume, displayName: "Data", kind: .partition, parentIDs: [whole.attachmentID],
            geometry: .init(sizeBytes: 1_073_741_824, logicalSectorSize: sector, physicalSectorSize: 4096),
            isInternal: false, partitionExtent: .init(startBytes: start, lengthBytes: 1_073_741_824, typeIdentifier: "data"),
            partitionUUID: partitionUUID,
            volume: .init(filesystem: filesystem, uuid: volumeUUID, encryption: .none), topologyComplete: true)
        let snapshot = CatalogSnapshot(revision: revision, disks: [disk, partition], protectionComplete: true, observationsCurrent: true)
        return try #require(BootInspectionRequest(target: volume, in: snapshot))
    }

    private func ntfsHeader() throws -> InspectedBootHeader {
        var bytes = Data(repeating: 0, count: 512)
        bytes.replaceSubrange(0..<3, with: [0xeb, 0x52, 0x90])
        bytes.replaceSubrange(3..<11, with: "NTFS    ".utf8)
        bytes.replaceSubrange(11..<14, with: [0, 2, 8]) // 512-byte sectors, 4 KiB clusters.
        bytes[21] = 0xf8
        bytes.replaceSubrange(40..<43, with: [0xff, 0xff, 0x1f]) // 1 GiB minus one sector.
        bytes[48] = 4
        bytes[56] = 2
        bytes[64] = 0xf6
        bytes[68] = 0xf4
        bytes.replaceSubrange(510..<512, with: [0x55, 0xaa])
        let geometry = try #require(NTFSBootSectorProbe.inspect(bytes, partitionSizeBytes: 1_073_741_824))
        return .ntfs(geometry)
    }

    @Test func selectedNTFSHeaderRequiresTheSameFilesystemAndSectorSize() async throws {
        let supported = Set(FilesystemKind.allCases.filter(\.supportsBootInspection))
        #expect(supported == [.fat12, .fat16, .fat32, .exfat, .ntfs])
        #expect(!FilesystemKind.ntfs.isFATVariant)
        let attachment = Attachment()
        let ntfs = try selection(attachment, filesystem: .ntfs)
        let otherSector = try selection(attachment, filesystem: .ntfs, sector: 4096)
        let fat = try selection(attachment)
        let model = DeviceDetailModel()
        let header = try ntfsHeader()
        await model.probe(ntfs) { _ in header }
        #expect(model.value(for: ntfs) == header)
        for other in [otherSector, fat] {
            #expect(!ntfs.hasSameTarget(as: other))
            #expect(model.value(for: other) == nil)
            await model.probe(other) { _ in header }
            #expect(model.value(for: other) == nil)
        }
        await model.probe(ntfs) { _ in .fat(.fat16(bytesPerSector: 512, clusterSizeBytes: 1024, clusterCount: 5000)) }
        #expect(model.value(for: ntfs) == nil)
    }

    @Test func inspectionOptInAllowsOnlyRevisionChanges() async throws {
        let attachment = Attachment()
        let original = try selection(attachment)
        let refreshed = try selection(attachment, revision: 2)
        #expect(original.hasSameTarget(as: refreshed))
        #expect(original != refreshed)
        for changed in try [selection(), selection(attachment, filesystem: .exfat),
                            selection(attachment, parentID: 500), selection(attachment, start: 2_097_152),
                            selection(attachment, sector: 4096), selection(attachment, parentSize: 4_294_967_296),
                            selection(attachment, scheme: .mbr), selection(attachment, partitionUUID: "new-partition"),
                            selection(attachment, volumeUUID: "replacement")] {
            #expect(!original.hasSameTarget(as: changed))
        }
        let model = DeviceDetailModel()
        #expect(!model.isAwaitingResult(for: nil))
        #expect(model.isAwaitingResult(for: original))
        await model.probe(original) { _ in .fat(.fat16(bytesPerSector: 512, clusterSizeBytes: 1024, clusterCount: 5000)) }
        #expect(!model.isAwaitingResult(for: original))
        #expect(model.isAwaitingResult(for: refreshed))
        #expect(model.value(for: refreshed) == nil)
        await model.probe(refreshed) { _ in .fat(.fat16(bytesPerSector: 4096, clusterSizeBytes: 4096, clusterCount: 5000)) }
        #expect(!model.isAwaitingResult(for: refreshed))
        #expect(model.value(for: refreshed) == nil)
    }

    @Test func fat32ReplyMustFitTheSelectedPartition() async throws {
        let request = try selection(filesystem: .fat32)
        let model = DeviceDetailModel()
        let limit: UInt32 = 2_097_152 // 1 GiB in 512-byte sectors.
        func reply(_ sectors: UInt32, reportedBytes: UInt64? = nil) -> InspectedBootHeader {
            let geometry = FATBootSectorProbe.FAT32Geometry(
                bytesPerSector: 512, sectorsPerCluster: 8, clusterSizeBytes: 4096,
                reservedSectors: 32, numberOfFATs: 2, rootCluster: 2, totalSectors: sectors,
                sectorsPerFAT: 2048, clusterCount: (sectors - 32 - 2 * 2048) / 8,
                volumeSizeBytes: reportedBytes ?? UInt64(sectors) * 512, volumeSerialNumber: 1,
                volumeLabel: "Fixture", filesystemType: "FAT32", mediaDescriptor: 0xf8,
                fsInfoSector: 1, backupBootSector: 6)
            return .fat(.fat32(geometry))
        }
        for valid in [reply(limit - 1), reply(limit)] {
            #expect(request.accepts(valid))
            await model.probe(request) { _ in valid }
            #expect(model.value(for: request) == valid)
        }
        // Both size fields must agree, even if each fits separately.
        for invalid in [reply(limit + 1), reply(limit + 1, reportedBytes: 1_073_741_824),
                        reply(limit - 1, reportedBytes: 1_073_741_824)] {
            #expect(!request.accepts(invalid))
            await model.probe(request) { _ in invalid }
            #expect(model.value(for: request) == nil)
        }
    }

    @Test func uncheckedExFATFlagsCannotReachTheDetailsCard() async throws {
        let request = try selection(filesystem: .exfat)
        let header = FATBootSectorProbe.ExFATGeometry(
            bytesPerSectorShift: 9, sectorsPerClusterShift: 3, bytesPerSector: 512, sectorsPerCluster: 8,
            clusterSizeBytes: 4096, fatOffsetSectors: 128, fatLengthSectors: 4096, clusterHeapOffsetSectors: 8192,
            clusterCount: 261120, firstClusterOfRootDir: 2, volumeSerialNumber: 1, filesystemRevision: 256,
            volumeFlags: 0, numberOfFATs: 1, percentInUse: 13, totalSectors: 2097152, volumeSizeBytes: 1073741824)
        let model = DeviceDetailModel()
        await model.probe(request) { _ in .fat(.exfat(header)) }
        #expect(model.value(for: request) == nil)
    }

    @Test func noSelectionCannotOpenAnything() async {
        let model = DeviceDetailModel()
        await model.probe(nil) { _ in
            Issue.record("Unexpected call without a current selection.")
            return nil
        }
        #expect(model.value(for: nil) == nil)
        #expect(!model.isProbing)
    }

    @Test func replacementCannotDisplayOlderVolume() async throws {
        let old = InspectedBootHeader.fat(.fat16(bytesPerSector: 512, clusterSizeBytes: 1024, clusterCount: 5000))
        let current = InspectedBootHeader.fat(.fat16(bytesPerSector: 512, clusterSizeBytes: 2048, clusterCount: 7000))
        try await checkReplacement(first: selection(), old: old, second: selection(), current: current)
    }

    @Test func lateNTFSHeaderCannotReplaceCurrentFATDetails() async throws {
        let attachment = Attachment()
        let first = try selection(attachment, filesystem: .ntfs)
        let second = try selection(attachment, revision: 2)
        let current = InspectedBootHeader.fat(.fat16(bytesPerSector: 512, clusterSizeBytes: 2048, clusterCount: 7000))
        try await checkReplacement(first: first, old: ntfsHeader(), second: second, current: current)
    }

    private func checkReplacement(first: BootInspectionRequest, old: InspectedBootHeader,
                                  second: BootInspectionRequest, current: InspectedBootHeader) async {
        let model = DeviceDetailModel()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (release, resume) = AsyncStream<Void>.makeStream()
        let flight = Task {
            await model.probe(first) { _ in
                signal.finish()
                for await _ in release {}
                return old
            }
        }
        for await _ in started {}
        #expect(model.isProbing)
        await model.probe(second) { _ in current }
        resume.finish()
        await flight.value
        #expect(model.value(for: second) == current)
        #expect(model.value(for: first) == nil)
        await model.probe(nil) { _ in old }
        #expect(model.value(for: second) == nil)
    }

    @Test func cancelledReadCannotPublishHeader() async throws {
        let request = try selection()
        let model = DeviceDetailModel()
        let flight = Task {
            await model.probe(request) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return .fat(.fat16(bytesPerSector: 512, clusterSizeBytes: 2048, clusterCount: 7000))
            }
        }
        await flight.value
        #expect(model.value(for: request) == nil)
        #expect(!model.isProbing)
    }
}
