import DiskDomain
import Foundation

/// Compatibility entry point for clients that only inspect FAT or exFAT.
public struct FATInspectionRequest: Sendable, Hashable {
    let boot: BootInspectionRequest

    public init?(target: DiskIdentity, in snapshot: CatalogSnapshot) {
        guard let boot = BootInspectionRequest(target: target, in: snapshot),
              [.fat12, .fat16, .fat32, .exfat].contains(boot.filesystem) else { return nil }
        self.boot = boot
    }

    public func hasSameTarget(as other: Self) -> Bool { boot.hasSameTarget(as: other.boot) }
    public func accepts(_ header: FATBootSectorProbe.ProbedVolume) -> Bool { boot.accepts(.fat(header)) }
}

/// Only header-reported layout. Neither case checks a file record, determines
/// filesystem health, authenticates a provider, or supplies mutation authority.
public enum InspectedBootHeader: Sendable, Equatable {
    case fat(FATBootSectorProbe.ProbedVolume)
    case ntfs(NTFSBootSectorProbe.Geometry)

    public var filesystemKind: FilesystemKind {
        switch self {
        case .fat(let header): header.filesystemKind
        case .ntfs: .ntfs
        }
    }
}

/// A request for read-only display information about one observed partition.
/// It has no path initializer, write authority, or use outside the issuing snapshot.
public struct BootInspectionRequest: Sendable, Hashable {
    let revision: UInt64
    let partition: DiskIdentity
    let parent: DiskIdentity
    let geometry: DiskGeometry
    let parentGeometry: DiskGeometry
    let extent: PartitionExtent
    let filesystem: FilesystemKind
    private let scheme: PartitionScheme
    private let partitionUUID: String?
    private let volumeUUID: String?

    public init?(target: DiskIdentity, in snapshot: CatalogSnapshot) {
        guard snapshot.observationsCurrent, snapshot.protectionComplete,
              let node = snapshot.disk(id: target.attachmentID), node.identity == target,
              node.kind == .partition, node.isInternal == false,
              let volume = node.volume, volume.encryption != .encrypted,
              [.fat12, .fat16, .fat32, .exfat, .ntfs].contains(volume.filesystem) else { return nil }
        let decision = EligibilityPolicy.evaluateMount(target: target, access: .readOnly, in: snapshot)
        guard decision.isEligible, let parentID = decision.physicalDiskID, node.parentIDs == [parentID],
              let whole = snapshot.disk(id: parentID), whole.kind == .physical,
              let scheme = whole.partitionScheme, scheme != .unknown,
              let diskGeometry = whole.geometry, let geometry = node.geometry, let extent = node.partitionExtent,
              geometry.logicalSectorSize == diskGeometry.logicalSectorSize,
              geometry.sizeBytes == extent.lengthBytes,
              geometry.sizeBytes >= ([.exfat, .ntfs].contains(volume.filesystem) ? 1_048_576 : 4096),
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
        self.scheme = scheme
        self.partitionUUID = node.partitionUUID
        self.volumeUUID = volume.uuid
    }

    private static func isNumber(_ digits: Substring) -> Bool {
        !digits.isEmpty && digits.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// A refresh may keep the user's opt-in only for the same observed target.
    /// Reads and result delivery still require full equality including revision.
    public func hasSameTarget(as other: Self) -> Bool {
        partition == other.partition && parent == other.parent && geometry == other.geometry &&
        parentGeometry == other.parentGeometry && extent == other.extent && filesystem == other.filesystem &&
        scheme == other.scheme && partitionUUID == other.partitionUUID && volumeUUID == other.volumeUUID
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

    public func accepts(_ header: InspectedBootHeader) -> Bool {
        guard header.filesystemKind == filesystem else { return false }
        switch header {
        case .ntfs(let ntfs):
            // The NTFS sector count can exclude a trailing backup sector.
            return ntfs.bytesPerSector == geometry.logicalSectorSize && ntfs.volumeSizeBytes <= geometry.sizeBytes
        case .fat(let fat):
            guard fat.bytesPerSector == geometry.logicalSectorSize else { return false }
            switch fat {
            case .fat32(let fat32):
                let bytes = UInt64(fat32.totalSectors) * UInt64(fat32.bytesPerSector)
                return bytes > 0 && bytes == fat32.volumeSizeBytes && bytes <= geometry.sizeBytes
            case .exfat(let exfat):
                return exfat.bootRegionsVerified && exfat.volumeSizeBytes <= geometry.sizeBytes
            case .fat12, .fat16:
                return true
            }
        }
    }

    /// The descriptor and fixture readers share the same fixed ranges. Only
    /// selected exFAT volumes need both 12-sector boot regions (at most 96 KiB).
    func inspect(read: (_ offset: Int, _ count: Int) -> Data?) -> InspectedBootHeader? {
        let count = filesystem == .exfat ? 24 * Int(geometry.logicalSectorSize) : 4096
        guard !Task.isCancelled, UInt64(count) <= geometry.sizeBytes,
              let sample = read(0, count), sample.count == count else { return nil }
        let btrfsSuperblock: Data?
        if count >= 65536 + 4096 {
            // A second read could contradict a 4 KiB-sector boot region.
            btrfsSuperblock = Data(sample.dropFirst(65536).prefix(4096))
        } else if geometry.sizeBytes >= 65536 + 4096 {
            guard !Task.isCancelled, let probe = read(65536, 4096), probe.count == 4096 else { return nil }
            btrfsSuperblock = probe
        } else {
            btrfsSuperblock = nil
        }
        let prefix = Data(sample.prefix(4096))
        let recognized = BoundedFilesystemProbe.observe(
            prefix: prefix, btrfsSuperblock: btrfsSuperblock, partitionSize: geometry.sizeBytes,
            logicalSectorSize: geometry.logicalSectorSize)
        guard !Task.isCancelled, !recognized.conflicting, recognized.filesystem == filesystem else { return nil }
        let header: InspectedBootHeader
        switch filesystem {
        case .ntfs:
            // No disk offsets from the NTFS header are followed.
            guard let ntfs = NTFSBootSectorProbe.inspect(prefix, partitionSizeBytes: geometry.sizeBytes)
            else { return nil }
            header = .ntfs(ntfs)
        case .exfat:
            guard let exfat = FATBootSectorProbe.inspectExFATBootRegions(
                sample, sectorSize: geometry.logicalSectorSize, partitionSizeBytes: geometry.sizeBytes,
                partitionStartBytes: extent.startBytes) else { return nil }
            header = .fat(.exfat(exfat))
        case .fat12, .fat16, .fat32:
            guard let fat = FATBootSectorProbe.inspect(prefix, partitionSizeBytes: geometry.sizeBytes) else { return nil }
            header = .fat(fat)
        default: return nil
        }
        return !Task.isCancelled && accepts(header) ? header : nil
    }
}
