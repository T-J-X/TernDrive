import DiskDomain
import Foundation

/// A bounded, structured diskutil volume observation; it carries no device-authority claim.
public struct NativeVolumeProbe: Sendable, Equatable {
    public let bsdName: String
    public let filesystem: FilesystemKind
    public let label: String?
    public let mountPath: String?
    public let accessMode: MountAccessMode?
    /// Filesystem-reported capacity, which must not be used as the partition's media extent.
    public let filesystemCapacityBytes: UInt64?

    public init(bsdName: String, filesystem: FilesystemKind, label: String?, mountPath: String?,
                accessMode: MountAccessMode?, filesystemCapacityBytes: UInt64?) {
        self.bsdName = bsdName
        self.filesystem = filesystem
        self.label = label
        self.mountPath = mountPath
        self.accessMode = accessMode
        self.filesystemCapacityBytes = filesystemCapacityBytes
    }

    /// Parses only observed schema fields from macOS 27 diskutil info -plist.
    public static func decode(_ data: Data) throws -> NativeVolumeProbe {
        guard data.count <= 1_048_576 else { throw NativeProbeError.oversized }
        let info = try PropertyListDecoder().decode(Info.self, from: data)
        guard info.device.utf8.count <= 64,
              info.device.range(of: #"^disk[0-9]+(?:s[0-9]+)*\z"#, options: .regularExpression) != nil,
              [info.filesystem, info.label, info.mount].compactMap({ $0 }).allSatisfy({ $0.utf8.count <= 4_096 }) else {
            throw NativeProbeError.malformed
        }
        let filesystem: FilesystemKind
        switch info.filesystem {
        case "MS-DOS FAT12": filesystem = .fat12
        case "MS-DOS FAT16": filesystem = .fat16
        case "MS-DOS FAT32": filesystem = .fat32
        case "ExFAT": filesystem = .exfat
        case "APFS": filesystem = .apfs
        case "Journaled HFS+": filesystem = .hfsPlusJournaled
        case "NTFS": filesystem = .ntfs
        default: filesystem = .unknown
        }
        let mount = info.mount.flatMap { $0.isEmpty ? nil : $0 }
        let access: MountAccessMode? = mount == nil ? nil : info.writable.map { $0 ? .readWrite : .readOnly }
        return NativeVolumeProbe(bsdName: info.device, filesystem: filesystem, label: info.label,
                                 mountPath: mount, accessMode: access, filesystemCapacityBytes: info.size)
    }

    private struct Info: Decodable {
        let device: String
        let filesystem: String?
        let label: String?
        let mount: String?
        let writable: Bool?
        let size: UInt64?
        enum CodingKeys: String, CodingKey {
            case device = "DeviceIdentifier", filesystem = "FilesystemName", label = "VolumeName"
            case mount = "MountPoint", writable = "WritableVolume", size = "TotalSize"
        }
    }
}

/// A malformed or oversized system-tool observation must not be accepted as successful formatting.
public enum NativeProbeError: String, Error, Sendable { case oversized, malformed }

/// Post-operation evidence from independent discovery. Partition extents come from IOMedia, not volume capacity.
public struct NativeFormatObservation: Sendable {
    public let wholeDisk: DiskIdentity
    public let provider: ProviderBuildIdentity
    public let geometry: DiskGeometry
    public let scheme: PartitionScheme
    public let partitions: [NativePartitionRecord]
    public let volume: NativeVolumeProbe
    public let volumeBackingDisk: DiskIdentity

    public init(wholeDisk: DiskIdentity, provider: ProviderBuildIdentity, geometry: DiskGeometry,
                scheme: PartitionScheme, partitions: [NativePartitionRecord], volume: NativeVolumeProbe,
                volumeBackingDisk: DiskIdentity) {
        self.wholeDisk = wholeDisk
        self.provider = provider
        self.geometry = geometry
        self.scheme = scheme
        self.partitions = partitions
        self.volume = volume
        self.volumeBackingDisk = volumeBackingDisk
    }
}

/// Every mismatch retains an uncertain result even when diskutil exited successfully.
public enum NativeVerificationIssue: String, Sendable, Hashable {
    case attachmentChanged, providerChanged, geometryChanged, schemeChanged, filesystemMismatch, labelMismatch
    case partitionLayoutChanged, siblingChanged, targetTypeMismatch, wrongVolume, unobservedMountMode
}

/// Format success and usable writable mounting are separate outcomes.
public enum NativeVerifiedOutcome: Sendable, Equatable {
    case uncertain(Set<NativeVerificationIssue>)
    case formattedButNotMountedWritable
    case formattedAndMountedWritable
}

/// Independent evidence, never a formatter exit code, establishes the best-known result.
public enum NativeFormatVerifier {
    public static func verify(plan: NativeFormatPlan, observation: NativeFormatObservation) -> NativeVerifiedOutcome {
        let request = plan.request
        var issues = Set<NativeVerificationIssue>()
        if observation.wholeDisk != request.wholeDisk || observation.volumeBackingDisk != request.wholeDisk {
            issues.insert(.attachmentChanged)
        }
        if observation.provider != plan.provider { issues.insert(.providerChanged) }
        if observation.geometry != request.geometry { issues.insert(.geometryChanged) }
        if observation.scheme != request.scheme { issues.insert(.schemeChanged) }
        if observation.volume.filesystem != request.filesystem { issues.insert(.filesystemMismatch) }
        if observation.volume.label != request.label { issues.insert(.labelMismatch) }
        if Set(observation.partitions.map(\.identity.bsdName)).count != observation.partitions.count {
            issues.insert(.partitionLayoutChanged)
        }
        switch request.scope {
        case .wholeDisk:
            if ordered(observation.partitions.map(\.extent)) != ordered(request.reviewedWholeDiskLayout) {
                issues.insert(.partitionLayoutChanged)
            }
            if request.filesystem != .apfs,
               !observation.partitions.contains(where: { $0.identity.bsdName == observation.volume.bsdName && $0.extent.typeIdentifier == plan.expectedPartitionType }) {
                issues.insert(.wrongVolume)
            }
        case .existingPartition:
            if observation.volume.bsdName != request.target.bsdName { issues.insert(.wrongVolume) }
            let before = request.currentPartitions.sorted { $0.extent.startBytes < $1.extent.startBytes }
            let after = observation.partitions.sorted { $0.extent.startBytes < $1.extent.startBytes }
            if before.count != after.count { issues.insert(.partitionLayoutChanged) }
            for (old, new) in zip(before, after) {
                if old.identity.bsdName != new.identity.bsdName || old.extent.startBytes != new.extent.startBytes || old.extent.lengthBytes != new.extent.lengthBytes {
                    issues.insert(.partitionLayoutChanged)
                }
                if old.identity == request.target {
                    if new.extent.typeIdentifier != plan.expectedPartitionType { issues.insert(.targetTypeMismatch) }
                } else if old.extent != new.extent || old.identity != new.identity {
                    issues.insert(.siblingChanged)
                }
            }
        }
        guard issues.isEmpty else { return .uncertain(issues) }
        guard observation.volume.mountPath != nil, observation.volume.accessMode == .readWrite else {
            return .formattedButNotMountedWritable
        }
        return .formattedAndMountedWritable
    }

    private static func ordered(_ extents: [PartitionExtent]) -> [PartitionExtent] {
        extents.sorted { $0.startBytes < $1.startBytes }
    }
}
