import DiskDomain
import Foundation

/// A request for read-only display information about one observed partition.
/// It has no path initializer, write authority, or use outside the issuing snapshot.
public struct FATInspectionRequest: Sendable, Hashable {
    let revision: UInt64
    let partition: DiskIdentity
    let parent: DiskIdentity
    let geometry: DiskGeometry
    let parentGeometry: DiskGeometry
    let extent: PartitionExtent
    let filesystem: FilesystemKind

    public init?(target: DiskIdentity, in snapshot: CatalogSnapshot) {
        guard snapshot.observationsCurrent, snapshot.protectionComplete,
              let node = snapshot.disk(id: target.attachmentID), node.identity == target,
              node.kind == .partition, node.isInternal == false,
              let volume = node.volume, volume.encryption != .encrypted,
              [.fat12, .fat16, .fat32, .exfat].contains(volume.filesystem) else { return nil }
        let decision = EligibilityPolicy.evaluateMount(target: target, access: .readOnly, in: snapshot)
        guard decision.isEligible, let parentID = decision.physicalDiskID, node.parentIDs == [parentID],
              let whole = snapshot.disk(id: parentID), whole.kind == .physical,
              let scheme = whole.partitionScheme, scheme != .unknown,
              let diskGeometry = whole.geometry, let geometry = node.geometry, let extent = node.partitionExtent,
              geometry.logicalSectorSize == diskGeometry.logicalSectorSize,
              geometry.sizeBytes == extent.lengthBytes, geometry.sizeBytes >= 4096,
              // An unprivileged registry observation may lack physical block size.
              // The descriptor must independently confirm geometry before reading.
              GeometryPolicy.validate(geometry).subtracting([.unknownPhysicalSectorSize]).isEmpty,
              GeometryPolicy.validate(extent: extent, on: diskGeometry, scheme: scheme)
                  .subtracting([.unknownPhysicalSectorSize]).isEmpty else { return nil }
        let wholeName = whole.identity.bsdName
        let prefix = wholeName + "s"
        guard Self.isNumber(wholeName.dropFirst(4)), wholeName.hasPrefix("disk"),
              target.bsdName.hasPrefix(prefix), Self.isNumber(target.bsdName.dropFirst(prefix.count)),
              [target, whole.identity].allSatisfy({ identity in
                  snapshot.disks.count(where: { $0.identity.registryEntryID == identity.registryEntryID }) == 1
              }) else { return nil }
        self.revision = snapshot.revision
        self.partition = target
        self.parent = whole.identity
        self.geometry = geometry
        self.parentGeometry = diskGeometry
        self.extent = extent
        self.filesystem = volume.filesystem
    }

    private static func isNumber(_ digits: Substring) -> Bool {
        !digits.isEmpty && digits.utf8.allSatisfy { (48...57).contains($0) }
    }

    func matches(partition media: MediaObservation, whole: MediaObservation) -> Bool {
        media.registryID == partition.registryEntryID && media.isWhole == false &&
        media.wholeBSDName == parent.bsdName && media.sizeBytes == geometry.sizeBytes &&
        media.baseBytes == extent.startBytes && whole.registryID == parent.registryEntryID &&
        whole.isWhole == true && whole.wholeBSDName == parent.bsdName && whole.sizeBytes == parentGeometry.sizeBytes
    }

    func accepts(logical: UInt32, physical: UInt32) -> Bool {
        GeometryPolicy.validate(DiskGeometry(sizeBytes: geometry.sizeBytes, logicalSectorSize: logical,
                                             physicalSectorSize: physical)).isEmpty &&
        logical == geometry.logicalSectorSize &&
        (geometry.physicalSectorSize == nil || geometry.physicalSectorSize == physical) &&
        (parentGeometry.physicalSectorSize == nil || parentGeometry.physicalSectorSize == physical)
    }

    func inspect(prefix: Data?, btrfsSuperblock: Data?) -> FATBootSectorProbe.ProbedVolume? {
        guard let prefix, prefix.count == 4096,
              geometry.sizeBytes < 65536 + 4096 || btrfsSuperblock?.count == 4096 else { return nil }
        let recognized = BoundedFilesystemProbe.recognize(
            prefix: prefix, btrfsSuperblock: btrfsSuperblock, partitionSize: geometry.sizeBytes)
        guard !recognized.conflicting, recognized.filesystem == filesystem,
              let result = FATBootSectorProbe.inspect(prefix, partitionSizeBytes: geometry.sizeBytes),
              result.filesystemKind == filesystem, result.bytesPerSector == geometry.logicalSectorSize else { return nil }
        return result
    }
}
