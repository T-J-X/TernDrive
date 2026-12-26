import Foundation

/// Firmware architectures actually observed in the installation media.
public enum BootMediaArchitecture: String, Codable, Sendable, CaseIterable {
    case x86, amd64, arm64, unknown
}

/// USB partition table layout for FAT32 installer media.
public enum BootPartitionScheme: String, Codable, Sendable, CaseIterable {
    case gpt
    case mbr
}

/// The image layouts produced by the boot-media implementation.
public enum BootImageKind: String, Codable, Sendable, CaseIterable {
    case linuxHybrid
    case windowsUEFIGPT
    case windowsMBR
    case isoFAT32GPT
    case isoFAT32MBR

    public var requiresExactTargetCapacity: Bool {
        switch self {
        case .linuxHybrid: false
        case .windowsUEFIGPT, .windowsMBR, .isoFAT32GPT, .isoFAT32MBR: true
        }
    }

    public var partitionScheme: BootPartitionScheme? {
        switch self {
        case .linuxHybrid: nil
        case .windowsUEFIGPT, .isoFAT32GPT: .gpt
        case .windowsMBR, .isoFAT32MBR: .mbr
        }
    }
}

/// One independently hashed contiguous range of a prepared image.
public struct BootImageRange: Codable, Equatable, Sendable {
    public let offset: UInt64
    public let byteCount: UInt64
    public let sha256: String

    public init(offset: UInt64, byteCount: UInt64, sha256: String) {
        self.offset = offset
        self.byteCount = byteCount
        self.sha256 = sha256
    }
}

/// A file description, never authority to select or mutate a physical drive.
/// The helper independently validates the file descriptor, these ranges and
/// the disk structures before issuing its own destructive-operation review.
public struct BootImageDescriptor: Codable, Equatable, Sendable {
    public let kind: BootImageKind
    public let logicalByteCount: UInt64
    public let ranges: [BootImageRange]
    public let sourceISOHash: String

    public init(kind: BootImageKind, logicalByteCount: UInt64,
                ranges: [BootImageRange], sourceISOHash: String) {
        self.kind = kind
        self.logicalByteCount = logicalByteCount
        self.ranges = ranges
        self.sourceISOHash = sourceISOHash
    }

    /// Expected trailing bytes to zero on the target device so stale backup GPT headers are cleared.
    public func expectedTrailingClearByteCount(targetBytes: UInt64) -> UInt64 {
        switch kind {
        case .linuxHybrid:
            return targetBytes > logicalByteCount ? min(1_048_576, targetBytes - logicalByteCount) : 0
        case .windowsUEFIGPT, .isoFAT32GPT:
            return 0
        case .windowsMBR, .isoFAT32MBR:
            guard let prefix = ranges.first?.byteCount, targetBytes > prefix else { return 0 }
            return min(1_048_576, targetBytes - prefix)
        }
    }

    /// Structural limits only. This cannot substitute for parsing the source FD.
    public func validate() throws {
        guard logicalByteCount >= 512, logicalByteCount <= 2 * 1_024 * 1_024 * 1_024 * 1_024,
              logicalByteCount % 512 == 0, Self.isHash(sourceISOHash),
              !ranges.isEmpty, ranges.count <= 2 else { throw BootMediaError.invalidLayout }
        var previousEnd: UInt64 = 0
        for range in ranges {
            guard range.byteCount > 0, range.offset % 512 == 0, range.byteCount % 512 == 0,
                  range.offset >= previousEnd, range.offset <= logicalByteCount,
                  range.byteCount <= logicalByteCount - range.offset,
                  Self.isHash(range.sha256) else { throw BootMediaError.invalidLayout }
            previousEnd = range.offset + range.byteCount
        }
        guard ranges[0].offset == 0 else { throw BootMediaError.invalidLayout }
        switch kind {
        case .linuxHybrid:
            // Raw mode copies the reviewed source byte for byte.
            guard ranges.count == 1, ranges[0].byteCount == logicalByteCount,
                  ranges[0].sha256 == sourceISOHash else {
                throw BootMediaError.invalidLayout
            }
        case .windowsUEFIGPT, .isoFAT32GPT:
            guard ranges.count == 2, ranges[1].byteCount == 33 * 512,
                  previousEnd == logicalByteCount else { throw BootMediaError.invalidLayout }
        case .windowsMBR, .isoFAT32MBR:
            guard ranges.count == 1, ranges[0].offset == 0,
                  ranges[0].byteCount <= logicalByteCount,
                  ranges[0].byteCount >= (2048 + 32) * 512 else { throw BootMediaError.invalidLayout }
        }
    }

    private static func isHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// An edition and architecture read from a WIM's own XML metadata.
public struct BootWindowsImage: Equatable, Sendable, Identifiable {
    public let index: Int
    public let name: String
    public let architecture: BootMediaArchitecture
    public var id: Int { index }

    public init(index: Int, name: String, architecture: BootMediaArchitecture) {
        self.index = index; self.name = name; self.architecture = architecture
    }
}

/// Bounded user-context inspection. No URL or root executable is carried here.
public struct BootMediaInspection: Equatable, Sendable {
    public let sourceByteCount: UInt64
    public let sourceSHA256: String
    public let volumeLabel: String
    public let isLinuxHybrid: Bool
    public let isWindowsInstaller: Bool
    public let windowsImages: [BootWindowsImage]
    public let bootArchitectures: [BootMediaArchitecture]
    public let extractedByteCount: UInt64
    public let largestFileByteCount: UInt64
    public let requiresWIMSplit: Bool
    public let fileCount: Int
    public let supportsBIOSBoot: Bool
    public let supportsUEFIBoot: Bool
    public let isUEFIBootableISO: Bool

    public init(sourceByteCount: UInt64, sourceSHA256: String, volumeLabel: String,
                isLinuxHybrid: Bool, isWindowsInstaller: Bool, windowsImages: [BootWindowsImage],
                bootArchitectures: [BootMediaArchitecture], extractedByteCount: UInt64,
                largestFileByteCount: UInt64, requiresWIMSplit: Bool, fileCount: Int,
                supportsBIOSBoot: Bool = false, supportsUEFIBoot: Bool = false,
                isUEFIBootableISO: Bool = false) {
        self.sourceByteCount = sourceByteCount
        self.sourceSHA256 = sourceSHA256
        self.volumeLabel = volumeLabel
        self.isLinuxHybrid = isLinuxHybrid
        self.isWindowsInstaller = isWindowsInstaller
        self.windowsImages = windowsImages
        self.bootArchitectures = bootArchitectures
        self.extractedByteCount = extractedByteCount
        self.largestFileByteCount = largestFileByteCount
        self.requiresWIMSplit = requiresWIMSplit
        self.fileCount = fileCount
        self.supportsBIOSBoot = supportsBIOSBoot
        self.supportsUEFIBoot = supportsUEFIBoot
        self.isUEFIBootableISO = isUEFIBootableISO
    }
}

/// Progress describes only local preparation; helper write progress is separate.
public struct BootMediaProgress: Sendable {
    public enum Phase: String, Sendable { case inspecting, hashing, extracting, splittingWIM, assembling, verifying }
    public let phase: Phase
    public let completedBytes: UInt64
    public let totalBytes: UInt64

    public init(phase: Phase, completedBytes: UInt64 = 0, totalBytes: UInt64 = 0) {
        self.phase = phase; self.completedBytes = completedBytes; self.totalBytes = totalBytes
    }
}

/// Preparation failures contain bounded explanations, never subprocess output.
public enum BootMediaError: Error, Equatable, Sendable, LocalizedError {
    case invalidLayout, malformedMedia, unsupportedMedia, unsafeArchivePath, sourceChanged
    case unavailableTool, insufficientSpace, cancelled, busy, fileIO, processFailed
    case fileTooLarge, invalidAnswerFile

    public var errorDescription: String? {
        switch self {
        case .invalidLayout: "The image layout or target capacity is unsupported."
        case .malformedMedia: "The installation media contains invalid or inconsistent metadata."
        case .unsupportedMedia: "This media does not provide a supported bootable layout."
        case .unsafeArchivePath: "The archive contains an unsafe, duplicate or unsupported file name."
        case .sourceChanged: "The source changed during preparation. Select and inspect it again."
        case .unavailableTool: "The reviewed boot-media tools are unavailable."
        case .insufficientSpace: "More free space is needed to prepare this installer safely."
        case .cancelled: "Local preparation was cancelled."
        case .busy: "Boot-media preparation is already running."
        case .fileIO: "A local preparation file could not be read or written."
        case .processFailed: "A boot-media preparation tool failed."
        case .fileTooLarge: "A file exceeds FAT32's limit and cannot be split safely."
        case .invalidAnswerFile: "The Windows answer file is invalid or conflicts with this media."
        }
    }
}

/// FAT32 extraction copies ordinary files. The partition scheme never adds
/// BIOS bootstrap code or preserves an ISO's El Torito boot images.
extension BootMediaInspection {
    public var supportsFAT32Preparation: Bool {
        !isLinuxHybrid && isWindowsInstaller != isUEFIBootableISO && supportsUEFIBoot &&
            !bootArchitectures.isEmpty && !bootArchitectures.contains(.unknown) &&
            Set(bootArchitectures).count == bootArchitectures.count
    }
}

/// Structural file requirements only. These names are not proof of authentic
/// binaries or a successful firmware boot. Callers supply nonempty files only.
enum BootFirmwareFiles {
    static func architectures(in files: Set<String>) -> [BootMediaArchitecture] {
        let names: [(String, BootMediaArchitecture)] = [
            ("efi/boot/bootx64.efi", .amd64), ("efi/boot/bootia32.efi", .x86), ("efi/boot/bootaa64.efi", .arm64),
        ]
        return names.compactMap { files.contains($0.0) ? $0.1 : nil }
    }

    static func supportsWindows(in files: Set<String>, prepared: Bool) -> Bool {
        let installers = prepared ? ["sources/install.wim", "sources/install.esd", "sources/install.swm"] :
            ["sources/install.wim", "sources/install.esd"]
        return !architectures(in: files).isEmpty && files.contains("boot/bcd") && files.contains("sources/boot.wim") &&
            installers.count(where: files.contains) == 1
    }

    static func admits(_ kind: BootImageKind, files: Set<String>) -> Bool {
        switch kind {
        case .windowsUEFIGPT, .windowsMBR:
            supportsWindows(in: files, prepared: true)
        case .isoFAT32GPT, .isoFAT32MBR:
            !architectures(in: files).isEmpty &&
                files.isDisjoint(with: ["sources/install.wim", "sources/install.esd", "sources/install.swm"])
        case .linuxHybrid:
            false
        }
    }
}
