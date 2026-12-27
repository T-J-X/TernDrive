import DiskDomain
import Foundation

/// Native tools are available for qualification; no physical-device write contract has passed yet.
public enum NativeProviderReadiness {
    public static let physicalFormattingEnabled = false
    public static let blockedReason = "Physical formatting requires qualified device exclusion, authenticated helper installation, and sacrificial-media evidence."
    public static let candidateFilesystems: [FilesystemKind] = [.fat32, .exfat, .apfs, .hfsPlusJournaled]
}

/// A provider planning refusal; a failed partition plan must never fall back to whole-disk erase.
public enum NativePlanError: String, Error, Sendable {
    case unsupportedFilesystem, unsupportedScheme, unqualifiedGeometry, invalidLabel, invalidLocator
    case invalidScope, missingPartitionLayout, unsupportedPartitionType, partitionLayoutInvalid
    case targetTypeChangeNotReviewed, apfsPartitionCreationUnqualified, unqualifiedWholeDiskLayout
}

/// A discovered ordinary partition, identified by exact extent and current locator.
public struct NativePartitionRecord: Sendable, Equatable {
    public let identity: DiskIdentity
    public let extent: PartitionExtent

    public init(identity: DiskIdentity, extent: PartitionExtent) {
        self.identity = identity
        self.extent = extent
    }
}

/// Typed parameters for an advisory native format plan, never authority to execute it.
public struct NativeFormatRequest: Sendable {
    public let target: DiskIdentity
    public let wholeDisk: DiskIdentity
    public let scope: FormatScope
    public let filesystem: FilesystemKind
    public let scheme: PartitionScheme
    public let label: String
    public let geometry: DiskGeometry
    public let currentPartitions: [NativePartitionRecord]
    public let reviewedWholeDiskLayout: [PartitionExtent]
    public let reviewedTargetTypeIdentifier: String?

    public init(target: DiskIdentity, wholeDisk: DiskIdentity, scope: FormatScope, filesystem: FilesystemKind,
                scheme: PartitionScheme, label: String, geometry: DiskGeometry,
                currentPartitions: [NativePartitionRecord] = [], reviewedWholeDiskLayout: [PartitionExtent] = [],
                reviewedTargetTypeIdentifier: String? = nil) {
        self.target = target
        self.wholeDisk = wholeDisk
        self.scope = scope
        self.filesystem = filesystem
        self.scheme = scheme
        self.label = label
        self.geometry = geometry
        self.currentPartitions = currentPartitions
        self.reviewedWholeDiskLayout = reviewedWholeDiskLayout
        self.reviewedTargetTypeIdentifier = reviewedTargetTypeIdentifier
    }
}

/// A closed Apple-tool command description. It intentionally has no process-execution method.
public struct NativeToolInvocation: Sendable, Equatable {
    public let executablePath = "/usr/sbin/diskutil"
    public let arguments: [String]
    public let requiresFormatCommit: Bool

    fileprivate init(_ arguments: [String], requiresFormatCommit: Bool) {
        self.arguments = arguments
        self.requiresFormatCommit = requiresFormatCommit
    }
}

/// A plan's boundaries are explicit so a helper cannot confuse an unmount with destructive commitment.
public struct NativeFormatPlan: Sendable {
    public let request: NativeFormatRequest
    public let provider: ProviderBuildIdentity
    public let normalUnmount: NativeToolInvocation
    public let destructiveInvocation: NativeToolInvocation
    public let expectedPartitionType: String
    /// The coordinator must durably persist potential mutation before starting destructiveInvocation.
    public let requiresDurableCommitBeforeLaunch = true
    /// diskutil has no qualified safe mid-format cancellation contract for this implementation.
    public let canTerminateAfterDestructiveLaunch = false
    /// Producing an argv proposal never enables physical execution.
    public let physicalExecutionEnabled = false

    fileprivate init(request: NativeFormatRequest, provider: ProviderBuildIdentity,
                     normalUnmount: NativeToolInvocation, destructiveInvocation: NativeToolInvocation,
                     expectedPartitionType: String) {
        self.request = request
        self.provider = provider
        self.normalUnmount = normalUnmount
        self.destructiveInvocation = destructiveInvocation
        self.expectedPartitionType = expectedPartitionType
    }
}

/// Pure command planning. Helper identity, protection, authorization, expiry and ownership checks remain mandatory.
public enum NativeFormatPlanner {
    public static func plan(_ request: NativeFormatRequest, provider: ProviderBuildIdentity) throws -> NativeFormatPlan {
        guard NativeProviderReadiness.candidateFilesystems.contains(request.filesystem) else {
            throw NativePlanError.unsupportedFilesystem
        }
        // The current evidence contains GPT/512-byte logical images only, not a range qualification.
        guard request.scheme == .gpt else { throw NativePlanError.unsupportedScheme }
        guard GeometryPolicy.validate(request.geometry).isEmpty,
              request.geometry.logicalSectorSize == 512 else { throw NativePlanError.unqualifiedGeometry }
        try validateLabel(request.label, for: request.filesystem)
        guard isWholeLocator(request.wholeDisk.bsdName), request.target.helperEpoch == request.wholeDisk.helperEpoch else {
            throw NativePlanError.invalidLocator
        }
        let personality = try personality(for: request.filesystem)
        let expectedType = try partitionType(for: request.filesystem)
        let device = "/dev/" + request.target.bsdName
        switch request.scope {
        case .wholeDisk:
            guard request.target == request.wholeDisk else { throw NativePlanError.invalidScope }
            guard !request.reviewedWholeDiskLayout.isEmpty else { throw NativePlanError.missingPartitionLayout }
            guard request.reviewedWholeDiskLayout == (try observedImageLayout(filesystem: request.filesystem, geometry: request.geometry)) else {
                throw NativePlanError.unqualifiedWholeDiskLayout
            }
            var previousEnd: UInt64 = 0
            for extent in request.reviewedWholeDiskLayout.sorted(by: { $0.startBytes < $1.startBytes }) {
                guard GeometryPolicy.validate(extent: extent, on: request.geometry, scheme: request.scheme).isEmpty,
                      extent.startBytes >= previousEnd else { throw NativePlanError.partitionLayoutInvalid }
                previousEnd = extent.startBytes + extent.lengthBytes
            }
            guard request.reviewedWholeDiskLayout.count(where: { $0.typeIdentifier == expectedType }) == 1,
                  request.reviewedWholeDiskLayout.allSatisfy({ $0.typeIdentifier == expectedType || $0.typeIdentifier == "EFI" }) else {
                throw NativePlanError.partitionLayoutInvalid
            }
            return NativeFormatPlan(request: request, provider: provider,
                                    normalUnmount: NativeToolInvocation(["unmountDisk", device], requiresFormatCommit: false),
                                    destructiveInvocation: NativeToolInvocation(["eraseDisk", personality, request.label, "GPT", device], requiresFormatCommit: true),
                                    expectedPartitionType: expectedType)
        case .existingPartition:
            guard request.filesystem != .apfs else { throw NativePlanError.apfsPartitionCreationUnqualified }
            guard isPartitionLocator(request.target.bsdName, whole: request.wholeDisk.bsdName) else {
                throw NativePlanError.invalidScope
            }
            try validatePartitionLayout(request)
            guard let target = request.currentPartitions.first(where: { $0.identity == request.target }) else {
                throw NativePlanError.missingPartitionLayout
            }
            guard ["Microsoft Basic Data", "Apple_HFS"].contains(target.extent.typeIdentifier) else {
                throw NativePlanError.unsupportedPartitionType
            }
            if target.extent.typeIdentifier != expectedType,
               request.reviewedTargetTypeIdentifier != expectedType {
                throw NativePlanError.targetTypeChangeNotReviewed
            }
            return NativeFormatPlan(request: request, provider: provider,
                                    normalUnmount: NativeToolInvocation(["unmount", device], requiresFormatCommit: false),
                                    destructiveInvocation: NativeToolInvocation(["eraseVolume", personality, request.label, device], requiresFormatCommit: true),
                                    expectedPartitionType: expectedType)
        }
    }

    /// Conservative label policy for v1; no silent truncation, rewriting, or option-like labels.
    public static func validateLabel(_ label: String, for filesystem: FilesystemKind) throws {
        let limit: Int
        switch filesystem {
        case .fat32: limit = 11
        case .exfat: limit = 11
        case .apfs, .hfsPlusJournaled: limit = 63
        default: throw NativePlanError.unsupportedFilesystem
        }
        let letters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        let allowed = letters.union(CharacterSet(charactersIn: " _-"))
        guard !label.isEmpty, label.utf8.count <= limit, let first = label.unicodeScalars.first,
              letters.contains(first), label.last != " ", label.unicodeScalars.allSatisfy(allowed.contains),
              filesystem != .fat32 || label == label.uppercased() else { throw NativePlanError.invalidLabel }
    }

    static func personality(for filesystem: FilesystemKind) throws -> String {
        switch filesystem {
        case .fat32: "MS-DOS FAT32"
        case .exfat: "ExFAT"
        case .apfs: "APFS"
        case .hfsPlusJournaled: "JHFS+"
        default: throw NativePlanError.unsupportedFilesystem
        }
    }

    /// The exact diskutil eraseDisk layout observed on a 512 MiB GPT image; never a physical-media qualification.
    public static func observedImageLayout(filesystem: FilesystemKind, geometry: DiskGeometry) throws -> [PartitionExtent] {
        guard geometry.sizeBytes == 536_870_912, geometry.logicalSectorSize == 512 else {
            throw NativePlanError.unqualifiedWholeDiskLayout
        }
        let start: UInt64
        let length: UInt64
        switch filesystem {
        case .fat32, .exfat: start = 1_048_576; length = 534_773_760
        case .apfs, .hfsPlusJournaled: start = 20_480; length = 536_829_952
        default: throw NativePlanError.unsupportedFilesystem
        }
        return [PartitionExtent(startBytes: start, lengthBytes: length, typeIdentifier: try partitionType(for: filesystem))]
    }

    static func partitionType(for filesystem: FilesystemKind) throws -> String {
        switch filesystem {
        case .fat32, .exfat: "Microsoft Basic Data"
        case .apfs: "Apple_APFS"
        case .hfsPlusJournaled: "Apple_HFS"
        default: throw NativePlanError.unsupportedFilesystem
        }
    }

    static func isWholeLocator(_ value: String) -> Bool {
        value.hasPrefix("disk") && !value.dropFirst(4).isEmpty && value.dropFirst(4).allSatisfy(\.isASCIIDigit)
    }

    static func isPartitionLocator(_ value: String, whole: String) -> Bool {
        let prefix = whole + "s"
        return value.hasPrefix(prefix) && !value.dropFirst(prefix.count).isEmpty && value.dropFirst(prefix.count).allSatisfy(\.isASCIIDigit)
    }

    private static func validatePartitionLayout(_ request: NativeFormatRequest) throws {
        let partitions = request.currentPartitions.sorted { $0.extent.startBytes < $1.extent.startBytes }
        guard !partitions.isEmpty, Set(partitions.map(\.identity.bsdName)).count == partitions.count,
              Set(partitions.map(\.identity.attachmentID)).count == partitions.count else {
            throw NativePlanError.missingPartitionLayout
        }
        var previousEnd: UInt64 = 0
        for partition in partitions {
            guard isPartitionLocator(partition.identity.bsdName, whole: request.wholeDisk.bsdName),
                  partition.identity.helperEpoch == request.wholeDisk.helperEpoch,
                  GeometryPolicy.validate(extent: partition.extent, on: request.geometry, scheme: request.scheme).isEmpty,
                  partition.extent.startBytes >= previousEnd else { throw NativePlanError.partitionLayoutInvalid }
            previousEnd = partition.extent.startBytes + partition.extent.lengthBytes
        }
    }
}

/// Non-format operations remain advisory and omit all force, arbitrary mountpoint, and arbitrary option interfaces.
public enum NativeMountPlanner {
    public static func mount(target: DiskIdentity, filesystem: FilesystemKind, access: MountAccessMode) throws -> NativeToolInvocation {
        guard NativeProviderReadiness.candidateFilesystems.contains(filesystem)
                || (filesystem == .ntfs && access == .readOnly) else { throw NativePlanError.unsupportedFilesystem }
        try validate(target)
        return NativeToolInvocation(["mount"] + (access == .readOnly ? ["readOnly"] : []) + ["/dev/" + target.bsdName], requiresFormatCommit: false)
    }

    public static func unmount(target: DiskIdentity, wholeDisk: Bool) throws -> NativeToolInvocation {
        try validate(target)
        if wholeDisk && !NativeFormatPlanner.isWholeLocator(target.bsdName) { throw NativePlanError.invalidScope }
        return NativeToolInvocation([wholeDisk ? "unmountDisk" : "unmount", "/dev/" + target.bsdName], requiresFormatCommit: false)
    }

    public static func eject(target: DiskIdentity) throws -> NativeToolInvocation {
        guard NativeFormatPlanner.isWholeLocator(target.bsdName) else { throw NativePlanError.invalidScope }
        return NativeToolInvocation(["eject", "/dev/" + target.bsdName], requiresFormatCommit: false)
    }

    private static func validate(_ target: DiskIdentity) throws {
        guard target.bsdName.utf8.count <= 64,
              target.bsdName.range(of: #"^disk[0-9]+(?:s[0-9]+)*\z"#, options: .regularExpression) != nil else {
            throw NativePlanError.invalidLocator
        }
    }
}

private extension Character {
    var isASCIIDigit: Bool { self >= "0" && self <= "9" }
}
