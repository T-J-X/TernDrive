import DiskDomain

/// Only positive filesystem evidence may establish the clean supported state.
public enum NTFSVolumeHealth: String, Codable, CaseIterable, Sendable {
    case cleanSupported
    case dirty
    case hibernated
    case encrypted
    case unsupportedFeatures
    case unknown
}

/// Fixed artifact roles; callers cannot supply executable paths.
public enum NTFSArtifactRole: String, Codable, Sendable {
    case formatter
    case mountWorker
}

/// Symbolic operands must be bound by the helper after independent admission.
public enum NTFSCommandArgument: Equatable, Sendable {
    case literal(String)
    case admittedPartitionDevice
    case protectedMountpoint
}

/// An inert command proposal. This type cannot launch a process or resolve a path.
public struct NTFSCommandProposal: Equatable, Sendable {
    public let artifact: NTFSArtifactRole
    public let arguments: [NTFSCommandArgument]
    public let requiresDurableMutationBoundary: Bool
    public let requiredWorkerUID: UInt32?
}

/// Invalid provider parameters are refused before a proposal is created.
public enum NTFSCommandPolicyError: Error, Equatable {
    case unsafeVolume(NTFSVolumeHealth)
    case invalidUser
    case invalidGeometry
    case invalidPartitionStart
    case invalidLabel
}

/// Fixed NTFS-3G options; execution requires separate qualified helper admission.
public enum NTFSCommandPolicy {
    /// Bump when fixed options or worker execution assumptions change; evidence binds this value.
    public static let configurationRevision: UInt32 = 2

    /// A supervised worker runs as the requesting user; root cannot silently substitute.
    /// These options require qualification with the selected macFUSE backend.
    public static func mount(
        readOnly: Bool, health: NTFSVolumeHealth, backend: NTFSBackend,
        userID: UInt32, groupID: UInt32
    ) throws -> NTFSCommandProposal {
        guard health == .cleanSupported else { throw NTFSCommandPolicyError.unsafeVolume(health) }
        guard userID > 0, userID != UInt32.max, groupID != UInt32.max else {
            throw NTFSCommandPolicyError.invalidUser
        }
        // Suppress on-volume .NTFS-3G/UserMapping, which otherwise overrides owner
        // and mask options. /dev/null is a fixed system source, never client input.
        var options = [readOnly ? "ro" : "rw", "norecover", "no_def_opts", "no_detach",
                       "windows_names", "nosuid", "nodev", "noexec",
                       "uid=\(userID)", "gid=\(groupID)", "fmask=0177", "dmask=0077",
                       "usermapping=/dev/null"]
        // Upstream macFUSE defaults to the kernel backend; FSKit must be explicit.
        // The kernel route remains a distinct qualified deployment, not fallback.
        if backend == .fskit { options.append("backend=fskit") }
        if backend == .kernel {
            // Native attributes preserve literal user ._ companion files. The
            // earlier auto_xattr preset could overwrite or remove those files.
            options += ["local", "native_xattr", "streams_interface=openxattr"]
        }
        return NTFSCommandProposal(
            artifact: .mountWorker,
            arguments: [.literal("-o"), .literal(options.joined(separator: ",")),
                        .admittedPartitionDevice, .protectedMountpoint],
            requiresDurableMutationBoundary: !readOnly,
            requiredWorkerUID: userID
        )
    }

    /// Formats one preplanned partition with known geometry; never partitions a disk.
    /// There is no force flag, probe-and-repair mode, shell, or arbitrary extra option.
    public static func formatPartition(
        geometry: DiskGeometry, partitionStartSector: UInt64, label: String
    ) throws -> NTFSCommandProposal {
        guard let physicalSectorSize = geometry.physicalSectorSize,
              [UInt32(512), 4096].contains(geometry.logicalSectorSize),
              physicalSectorSize >= geometry.logicalSectorSize,
              physicalSectorSize.isMultiple(of: geometry.logicalSectorSize),
              geometry.sizeBytes > 0,
              geometry.sizeBytes.isMultiple(of: UInt64(geometry.logicalSectorSize)) else {
            throw NTFSCommandPolicyError.invalidGeometry
        }
        guard partitionStartSector > 0, partitionStartSector <= UInt64(UInt32.max) else {
            throw NTFSCommandPolicyError.invalidPartitionStart
        }
        guard !label.isEmpty, label.utf16.count <= 32,
              !label.unicodeScalars.contains(where: {
                  $0.value < 32 || $0.value == 127 || "\\/:*?\"<>|".unicodeScalars.contains($0)
              }) else {
            throw NTFSCommandPolicyError.invalidLabel
        }
        return NTFSCommandProposal(
            artifact: .formatter,
            arguments: [.literal("--quick"), .literal("--sector-size"),
                        .literal(String(geometry.logicalSectorSize)),
                        .literal("--partition-start"), .literal(String(partitionStartSector)),
                        .literal("--heads"), .literal("0"), .literal("--sectors-per-track"), .literal("0"),
                        .literal("--label"), .literal(label), .admittedPartitionDevice,
                        .literal(String(geometry.sizeBytes / UInt64(geometry.logicalSectorSize)))],
            requiresDurableMutationBoundary: true,
            requiredWorkerUID: nil
        )
    }
}
