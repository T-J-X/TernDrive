import Foundation

/// A live observation identity. Names, serials, and UUIDs never replace its epoch and attachment token.
public struct DiskIdentity: Sendable, Codable, Hashable {
    public let helperEpoch: UUID
    public let attachmentID: UUID
    public let generation: UInt64
    public let bsdName: String
    public let registryEntryID: UInt64?

    /// Syntax alone cannot establish that this device remains attached.
    public var hasValidObservationSyntax: Bool {
        guard let registryEntryID, registryEntryID > 0, generation > 0, bsdName.utf8.count <= 64 else { return false }
        return bsdName.range(of: #"^disk[0-9]+(s[0-9]+)*\z"#, options: .regularExpression) != nil
    }

    public init(helperEpoch: UUID, attachmentID: UUID, generation: UInt64, bsdName: String, registryEntryID: UInt64? = nil) {
        self.helperEpoch = helperEpoch
        self.attachmentID = attachmentID
        self.generation = generation
        self.bsdName = bsdName
        self.registryEntryID = registryEntryID
    }
}

/// Distinct storage graph roles; a synthesized APFS object is never a physical disk.
public enum DiskKind: String, Sendable, Codable, CaseIterable {
    case physical, partition, apfsContainer, apfsVolume, virtual, unknown
}

/// Recognized on-disk filesystems, including separately gated variants and unsupported existing content.
public enum FilesystemKind: String, Sendable, Codable, CaseIterable {
    case fat12, fat16, fat32, exfat, apfs, apfsCaseSensitive, apfsEncrypted
    case hfsPlusJournaled, hfsPlusCaseSensitive, ntfs, bitlocker, ext2, ext3, ext4, btrfs, other, unknown

    /// Candidate v1 output formats; this does not establish provider qualification.
    public var isV1FormatCandidate: Bool {
        switch self {
        case .fat32, .exfat, .apfs, .hfsPlusJournaled, .ntfs: true
        default: false
        }
    }

    /// The on-disk maximum for ordinary FAT32 files, independent of formatter volume limits.
    public var maximumFileSize: UInt64? { self == .fat32 ? 4_294_967_295 : nil }
}

/// Partition maps admitted by v1; unknown never selects a default implicitly.
public enum PartitionScheme: String, Sendable, Codable, CaseIterable {
    case gpt, mbr, unknown
}

/// Observed media dimensions, retained without silently repairing invalid or missing geometry.
public struct DiskGeometry: Sendable, Codable, Hashable {
    public let sizeBytes: UInt64
    public let logicalSectorSize: UInt32
    public let physicalSectorSize: UInt32?

    public init(sizeBytes: UInt64, logicalSectorSize: UInt32, physicalSectorSize: UInt32?) {
        self.sizeBytes = sizeBytes
        self.logicalSectorSize = logicalSectorSize
        self.physicalSectorSize = physicalSectorSize
    }
}

/// A partition's exact byte range and type metadata, all of which a partition plan preserves or declares.
public struct PartitionExtent: Sendable, Codable, Hashable {
    public let startBytes: UInt64
    public let lengthBytes: UInt64
    public let typeIdentifier: String

    public init(startBytes: UInt64, lengthBytes: UInt64, typeIdentifier: String) {
        self.startBytes = startBytes
        self.lengthBytes = lengthBytes
        self.typeIdentifier = typeIdentifier
    }
}

/// Observed mount access, separate from requested provider capability.
public enum MountAccessMode: String, Sendable, Codable { case readOnly, readWrite }

/// A current mount bound to an attachment; paths and filesystem IDs alone are not authority.
public struct MountIdentity: Sendable, Codable, Hashable {
    public let mountID: UUID
    public let generation: UInt64
    public let disk: DiskIdentity
    public let filesystemID: String
    public let mountPath: String
    public let accessMode: MountAccessMode
    public let ownerUserID: UInt32?

    public init(mountID: UUID, generation: UInt64, disk: DiskIdentity, filesystemID: String, mountPath: String,
                accessMode: MountAccessMode, ownerUserID: UInt32? = nil) {
        self.mountID = mountID
        self.generation = generation
        self.disk = disk
        self.filesystemID = filesystemID
        self.mountPath = mountPath
        self.accessMode = accessMode
        self.ownerUserID = ownerUserID
    }

    /// A mount is an observation of a POSIX path. Swift's normal String
    /// equality can treat a different sequence of path bytes as the same name.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.mountID == rhs.mountID && lhs.generation == rhs.generation && lhs.disk == rhs.disk &&
            lhs.filesystemID == rhs.filesystemID && lhs.accessMode == rhs.accessMode &&
            lhs.ownerUserID == rhs.ownerUserID && lhs.mountPath.utf8.elementsEqual(rhs.mountPath.utf8)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(mountID)
        hasher.combine(generation)
        hasher.combine(disk)
        hasher.combine(filesystemID)
        hasher.combine(accessMode)
        hasher.combine(ownerUserID)
        hasher.combine(mountPath.utf8.count)
        for byte in mountPath.utf8 { hasher.combine(byte) }
    }
}

/// Filesystem health must be affirmatively clean before a writable NTFS mount is considered.
public enum VolumeHealth: String, Sendable, Codable { case clean, dirty, hibernated, unsupported, unknown }

/// Unknown encryption state cannot authorize preserved-content writes.
public enum VolumeEncryption: String, Sendable, Codable { case none, encrypted, unknown }

/// Volume facts associated with a storage graph node, without claiming unreadable contents are empty.
public struct VolumeSnapshot: Sendable, Codable, Hashable {
    public let filesystem: FilesystemKind
    public let label: String?
    public let uuid: String?
    public let mount: MountIdentity?
    public let freeBytes: UInt64?
    public let health: VolumeHealth
    public let encryption: VolumeEncryption

    public init(filesystem: FilesystemKind, label: String? = nil, uuid: String? = nil, mount: MountIdentity? = nil,
                freeBytes: UInt64? = nil, health: VolumeHealth = .unknown, encryption: VolumeEncryption = .unknown) {
        self.filesystem = filesystem
        self.label = label
        self.uuid = uuid
        self.mount = mount
        self.freeBytes = freeBytes
        self.health = health
        self.encryption = encryption
    }
}

/// Authoritative protection observations which propagate through physical backing stores to siblings.
public enum ProtectionReason: String, Sendable, Codable, Hashable, CaseIterable {
    case internalMedia, startup, system, recovery, timeMachineDestination, activeBackup, apfsBackupRole
    case ambiguousBackupMapping, unknownProtection, unsupportedTopology
}

/// An immutable node in the observed storage graph. Parent IDs refer to attachment IDs in the same catalog.
public struct DiskSnapshot: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID { identity.attachmentID }
    public let identity: DiskIdentity
    public let displayName: String
    public let kind: DiskKind
    public let parentIDs: [UUID]
    public let geometry: DiskGeometry?
    public let isInternal: Bool?
    public let isRemovable: Bool?
    public let isWritable: Bool?
    public let transport: String?
    public let serialNumber: String?
    public let partitionScheme: PartitionScheme?
    public let partitionExtent: PartitionExtent?
    public let partitionUUID: String?
    public let volume: VolumeSnapshot?
    public let protectionReasons: Set<ProtectionReason>
    public let topologyComplete: Bool

    public init(identity: DiskIdentity, displayName: String, kind: DiskKind, parentIDs: [UUID] = [],
                geometry: DiskGeometry? = nil, isInternal: Bool? = nil, isRemovable: Bool? = nil,
                isWritable: Bool? = nil, transport: String? = nil, serialNumber: String? = nil,
                partitionScheme: PartitionScheme? = nil, partitionExtent: PartitionExtent? = nil,
                partitionUUID: String? = nil, volume: VolumeSnapshot? = nil,
                protectionReasons: Set<ProtectionReason> = [], topologyComplete: Bool = false) {
        self.identity = identity
        self.displayName = displayName
        self.kind = kind
        self.parentIDs = parentIDs
        self.geometry = geometry
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isWritable = isWritable
        self.transport = transport
        self.serialNumber = serialNumber
        self.partitionScheme = partitionScheme
        self.partitionExtent = partitionExtent
        self.partitionUUID = partitionUUID
        self.volume = volume
        self.protectionReasons = protectionReasons
        self.topologyComplete = topologyComplete
    }

    private enum CodingKeys: String, CodingKey {
        case identity, displayName, kind, parentIDs, geometry, isInternal, isRemovable, isWritable, transport
        case serialNumber, partitionScheme, partitionExtent, partitionUUID, volume, protectionReasons, topologyComplete
    }

    /// Protection is an unordered set in memory and a deterministic sorted array on the wire.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(identity, forKey: .identity)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(kind, forKey: .kind)
        try container.encode(parentIDs, forKey: .parentIDs)
        try container.encodeIfPresent(geometry, forKey: .geometry)
        try container.encodeIfPresent(isInternal, forKey: .isInternal)
        try container.encodeIfPresent(isRemovable, forKey: .isRemovable)
        try container.encodeIfPresent(isWritable, forKey: .isWritable)
        try container.encodeIfPresent(transport, forKey: .transport)
        try container.encodeIfPresent(serialNumber, forKey: .serialNumber)
        try container.encodeIfPresent(partitionScheme, forKey: .partitionScheme)
        try container.encodeIfPresent(partitionExtent, forKey: .partitionExtent)
        try container.encodeIfPresent(partitionUUID, forKey: .partitionUUID)
        try container.encodeIfPresent(volume, forKey: .volume)
        try container.encode(protectionReasons.sorted { $0.rawValue < $1.rawValue }, forKey: .protectionReasons)
        try container.encode(topologyComplete, forKey: .topologyComplete)
    }
}

/// A discovery revision with independent observation freshness and disk-operation protection completeness.
public struct CatalogSnapshot: Sendable, Codable, Equatable {
    public let revision: UInt64
    public let disks: [DiskSnapshot]
    public let observedAt: Date
    public let protectionComplete: Bool
    public let observationsCurrent: Bool

    public init(revision: UInt64, disks: [DiskSnapshot], observedAt: Date = Date(), protectionComplete: Bool = false,
                observationsCurrent: Bool = false) {
        self.revision = revision
        self.disks = disks
        self.observedAt = observedAt
        self.protectionComplete = protectionComplete
        self.observationsCurrent = observationsCurrent
    }

    /// Returns a node only when the attachment ID is unambiguous within this revision.
    public func disk(id: UUID) -> DiskSnapshot? {
        let matches = disks.filter { $0.id == id }
        return matches.count == 1 ? matches.first : nil
    }
}

/// A pinned backend build, bound into every prepared operation.
public struct ProviderBuildIdentity: Sendable, Codable, Hashable {
    public let identifier: String
    public let version: String
    public let digest: String

    public init(identifier: String, version: String, digest: String) {
        self.identifier = identifier
        self.version = version
        self.digest = digest
    }
}
