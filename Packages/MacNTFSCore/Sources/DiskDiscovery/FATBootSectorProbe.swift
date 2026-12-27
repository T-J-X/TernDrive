import DiskDomain
import Foundation

/// Bounded FAT / exFAT boot sector recognition and telemetry probe for bytes independently read from a partition descriptor.
/// This pure parser grants no target authority and performs no direct I/O during in-memory inspections.
/// Zero external tool / subprocess dependencies (no diskutil, no external tools).
public enum FATBootSectorProbe {

    public struct FAT32Geometry: Sendable, Equatable {
        public let bytesPerSector: UInt16
        public let sectorsPerCluster: UInt8
        public let clusterSizeBytes: UInt32
        public let reservedSectors: UInt16
        public let numberOfFATs: UInt8
        public let rootCluster: UInt32
        public let totalSectors: UInt32
        public let sectorsPerFAT: UInt32
        public let clusterCount: UInt32
        public let volumeSizeBytes: UInt64
        public let volumeSerialNumber: UInt32
        public let volumeLabel: String
        public let filesystemType: String
        public let mediaDescriptor: UInt8
        public let fsInfoSector: UInt16
        public let backupBootSector: UInt16

        public init(
            bytesPerSector: UInt16,
            sectorsPerCluster: UInt8,
            clusterSizeBytes: UInt32,
            reservedSectors: UInt16,
            numberOfFATs: UInt8,
            rootCluster: UInt32,
            totalSectors: UInt32,
            sectorsPerFAT: UInt32,
            clusterCount: UInt32,
            volumeSizeBytes: UInt64,
            volumeSerialNumber: UInt32,
            volumeLabel: String,
            filesystemType: String,
            mediaDescriptor: UInt8,
            fsInfoSector: UInt16,
            backupBootSector: UInt16
        ) {
            self.bytesPerSector = bytesPerSector
            self.sectorsPerCluster = sectorsPerCluster
            self.clusterSizeBytes = clusterSizeBytes
            self.reservedSectors = reservedSectors
            self.numberOfFATs = numberOfFATs
            self.rootCluster = rootCluster
            self.totalSectors = totalSectors
            self.sectorsPerFAT = sectorsPerFAT
            self.clusterCount = clusterCount
            self.volumeSizeBytes = volumeSizeBytes
            self.volumeSerialNumber = volumeSerialNumber
            self.volumeLabel = volumeLabel
            self.filesystemType = filesystemType
            self.mediaDescriptor = mediaDescriptor
            self.fsInfoSector = fsInfoSector
            self.backupBootSector = backupBootSector
        }
    }

    public struct ExFATGeometry: Sendable, Equatable {
        public let bytesPerSectorShift: UInt8
        public let sectorsPerClusterShift: UInt8
        public let bytesPerSector: UInt32
        public let sectorsPerCluster: UInt32
        public let clusterSizeBytes: UInt32
        public let fatOffsetSectors: UInt32
        public let fatLengthSectors: UInt32
        public let clusterHeapOffsetSectors: UInt32
        public let clusterCount: UInt32
        public let firstClusterOfRootDir: UInt32
        public let volumeSerialNumber: UInt32
        public let filesystemRevision: UInt16
        public let volumeFlags: UInt16
        /// Only the explicit two-region inspection sets this. Flags and usage
        /// are excluded from both checksums and remain main-sector reports.
        public fileprivate(set) var bootRegionsVerified = false
        /// exFAT 3.1.13. The active table selector does not describe volume health.
        public var activeFATIndex: UInt8 { UInt8(volumeFlags & 0x0001) }
        public var isDirty: Bool { volumeFlags & 0x0002 != 0 }
        public var hasMediaFailure: Bool { volumeFlags & 0x0004 != 0 }
        public var hasUnknownFlags: Bool { volumeFlags & 0xfff0 != 0 }
        /// Header indication only. Never evidence for writable admission or integrity.
        public var isClean: Bool { !isDirty && !hasMediaFailure && !hasUnknownFlags }
        public var reportedUsagePercent: UInt8? { percentInUse <= 100 ? percentInUse : nil }
        public let numberOfFATs: UInt8
        public let percentInUse: UInt8
        public let totalSectors: UInt64
        public let volumeSizeBytes: UInt64

        public init(
            bytesPerSectorShift: UInt8,
            sectorsPerClusterShift: UInt8,
            bytesPerSector: UInt32,
            sectorsPerCluster: UInt32,
            clusterSizeBytes: UInt32,
            fatOffsetSectors: UInt32,
            fatLengthSectors: UInt32,
            clusterHeapOffsetSectors: UInt32,
            clusterCount: UInt32,
            firstClusterOfRootDir: UInt32,
            volumeSerialNumber: UInt32,
            filesystemRevision: UInt16,
            volumeFlags: UInt16,
            numberOfFATs: UInt8,
            percentInUse: UInt8,
            totalSectors: UInt64,
            volumeSizeBytes: UInt64
        ) {
            self.bytesPerSectorShift = bytesPerSectorShift
            self.sectorsPerClusterShift = sectorsPerClusterShift
            self.bytesPerSector = bytesPerSector
            self.sectorsPerCluster = sectorsPerCluster
            self.clusterSizeBytes = clusterSizeBytes
            self.fatOffsetSectors = fatOffsetSectors
            self.fatLengthSectors = fatLengthSectors
            self.clusterHeapOffsetSectors = clusterHeapOffsetSectors
            self.clusterCount = clusterCount
            self.firstClusterOfRootDir = firstClusterOfRootDir
            self.volumeSerialNumber = volumeSerialNumber
            self.filesystemRevision = filesystemRevision
            self.volumeFlags = volumeFlags
            self.numberOfFATs = numberOfFATs
            self.percentInUse = percentInUse
            self.totalSectors = totalSectors
            self.volumeSizeBytes = volumeSizeBytes
        }
    }

    public enum ProbedVolume: Sendable, Equatable {
        case fat12(bytesPerSector: UInt16, clusterSizeBytes: UInt32, clusterCount: UInt32)
        case fat16(bytesPerSector: UInt16, clusterSizeBytes: UInt32, clusterCount: UInt32)
        case fat32(FAT32Geometry)
        case exfat(ExFATGeometry)

        public var filesystemKind: FilesystemKind {
            switch self {
            case .fat12: .fat12
            case .fat16: .fat16
            case .fat32: .fat32
            case .exfat: .exfat
            }
        }

        public var clusterSizeBytes: UInt32 {
            switch self {
            case .fat12(_, let c, _): c
            case .fat16(_, let c, _): c
            case .fat32(let g): g.clusterSizeBytes
            case .exfat(let g): g.clusterSizeBytes
            }
        }

        public var bytesPerSector: UInt32 {
            switch self {
            case .fat12(let s, _, _): UInt32(s)
            case .fat16(let s, _, _): UInt32(s)
            case .fat32(let g): UInt32(g.bytesPerSector)
            case .exfat(let g): g.bytesPerSector
            }
        }
    }

    /// Recognizes a FAT/exFAT variant only when BPB/VBR geometry, cluster classification, table capacity, and signatures agree.
    public static func recognize(_ bootSector: Data, partitionSizeBytes: UInt64) -> FilesystemKind? {
        guard partitionSizeBytes > 0 else { return nil }
        return inspect(bootSector, partitionSizeBytes: partitionSizeBytes)?.filesystemKind
    }

    /// Inspects the boot sector and returns detailed geometry telemetry if valid.
    public static func inspect(_ bootSector: Data, partitionSizeBytes: UInt64) -> ProbedVolume? {
        if let exfat = inspectExFAT(bootSector, partitionSizeBytes: partitionSizeBytes) {
            return .exfat(exfat)
        }
        if let fat32 = inspectFAT32(bootSector, partitionSizeBytes: partitionSizeBytes) {
            return .fat32(fat32)
        }

        // Check for FAT12 or FAT16
        guard bootSector.count >= 512 else { return nil }
        return bootSector.withUnsafeBytes { raw -> ProbedVolume? in
            guard raw[510] == 0x55, raw[511] == 0xAA else { return nil }
            guard raw[0] == 0xE9 || (raw[0] == 0xEB && raw[2] == 0x90) else { return nil }

            func u16(_ offset: Int) -> UInt64 { UInt64(raw[offset]) | (UInt64(raw[offset + 1]) << 8) }
            func u32(_ offset: Int) -> UInt64 { u16(offset) | (u16(offset + 2) << 16) }

            let sector = u16(11)
            let clusterSectors = UInt64(raw[13])
            let reserved = u16(14)
            let tables = UInt64(raw[16])
            let rootEntries = u16(17)
            let sectors16 = u16(19)
            let sectors32 = u32(32)

            guard [512, 1024, 2048, 4096].contains(sector),
                  clusterSectors > 0, clusterSectors <= 128, clusterSectors.nonzeroBitCount == 1,
                  reserved > 0, tables == 1 || tables == 2,
                  (sectors16 == 0) != (sectors32 == 0),
                  raw[21] >= 0xF0 else { return nil }

            let totalSectors = sectors16 == 0 ? sectors32 : sectors16
            let fat16Sectors = u16(22)
            guard fat16Sectors > 0 else { return nil }

            let volumeSize = totalSectors * sector
            if partitionSizeBytes > 0 {
                guard volumeSize <= partitionSizeBytes else { return nil }
            }

            let rootSectors = (rootEntries * 32 + sector - 1) / sector
            let metadataSectors = reserved + tables * fat16Sectors + rootSectors
            guard totalSectors > metadataSectors else { return nil }

            let clusters = (totalSectors - metadataSectors) / clusterSectors
            guard clusters > 0, clusters < 65_525 else { return nil }

            let kind: FilesystemKind = clusters < 4_085 ? .fat12 : .fat16
            let bitsPerEntry: UInt64 = kind == .fat12 ? 12 : 16
            guard (fat16Sectors * sector * 8) / bitsPerEntry >= clusters + 2 else { return nil }

            guard rootEntries > 0, raw[38] == 0x28 || raw[38] == 0x29 else { return nil }

            let clusterSize = UInt32(sector * clusterSectors)
            if kind == .fat12 {
                return .fat12(bytesPerSector: UInt16(sector), clusterSizeBytes: clusterSize, clusterCount: UInt32(clusters))
            } else {
                return .fat16(bytesPerSector: UInt16(sector), clusterSizeBytes: clusterSize, clusterCount: UInt32(clusters))
            }
        }
    }

    /// Inspects a FAT32 BIOS Parameter Block (BPB).
    public static func inspectFAT32(_ bootSector: Data, partitionSizeBytes: UInt64 = 0) -> FAT32Geometry? {
        guard bootSector.count >= 512 else { return nil }
        return bootSector.withUnsafeBytes { raw -> FAT32Geometry? in
            guard raw[510] == 0x55, raw[511] == 0xAA else { return nil }
            guard raw[0] == 0xE9 || (raw[0] == 0xEB && raw[2] == 0x90) else { return nil }

            func u16(_ offset: Int) -> UInt64 { UInt64(raw[offset]) | (UInt64(raw[offset + 1]) << 8) }
            func u32(_ offset: Int) -> UInt64 { u16(offset) | (u16(offset + 2) << 16) }

            let sector = u16(11)
            let clusterSectors = UInt64(raw[13])
            let reserved = u16(14)
            let tables = UInt64(raw[16])
            let rootEntries = u16(17)
            let sectors16 = u16(19)
            let media = raw[21]
            let fat16Sectors = u16(22)
            let sectors32 = u32(32)
            let fat32Sectors = u32(36)

            guard [512, 1024, 2048, 4096].contains(sector),
                  clusterSectors > 0, clusterSectors <= 128, clusterSectors.nonzeroBitCount == 1,
                  reserved > 0, tables == 1 || tables == 2,
                  media >= 0xF0,
                  sectors16 == 0, sectors32 > 0,
                  fat16Sectors == 0, fat32Sectors > 0,
                  rootEntries == 0 else { return nil }

            let clusterSizeBytes = UInt32(sector * clusterSectors)
            guard clusterSizeBytes <= 65536 else { return nil }

            let totalSectors = sectors32
            let volumeSize = totalSectors * sector
            if partitionSizeBytes > 0 {
                guard volumeSize <= partitionSizeBytes else { return nil }
            }

            let metadataSectors = reserved + tables * fat32Sectors
            guard totalSectors > metadataSectors else { return nil }
            let dataSectors = totalSectors - metadataSectors
            let clusters = dataSectors / clusterSectors
            guard clusters >= 65_525, clusters + 1 < 0x0fff_fff7 else { return nil }

            // Table capacity check: 4 bytes per 32-bit FAT entry
            let tableEntries = (fat32Sectors * sector) / 4
            guard tableEntries >= clusters + 2 else { return nil }

            // BPB_ExtFlags selects a zero-based table only when bit 7 disables mirroring.
            let extFlags = u16(40)
            guard extFlags & 0x0080 == 0 || (extFlags & 0x000f) < tables else { return nil }

            let fsVer = u16(42)
            guard fsVer == 0 else { return nil }

            let rootClus = u32(44)
            guard rootClus >= 2, rootClus < clusters + 2 else { return nil }

            let bootSig = raw[66]
            guard bootSig == 0x28 || bootSig == 0x29 else { return nil }

            let volID = UInt32(u32(67))

            // Volume label (11 bytes at 71)
            let labelBytes = (71..<82).map { raw[$0] }
            let volumeLabel = String(decoding: labelBytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)

            // Filesystem type string (8 bytes at 82)
            let fsTypeBytes = (82..<90).map { raw[$0] }
            let fsType = String(decoding: fsTypeBytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)

            let fsInfo = UInt16(u16(48))
            let bkBoot = UInt16(u16(50))

            return FAT32Geometry(
                bytesPerSector: UInt16(sector),
                sectorsPerCluster: UInt8(clusterSectors),
                clusterSizeBytes: clusterSizeBytes,
                reservedSectors: UInt16(reserved),
                numberOfFATs: UInt8(tables),
                rootCluster: UInt32(rootClus),
                totalSectors: UInt32(totalSectors),
                sectorsPerFAT: UInt32(fat32Sectors),
                clusterCount: UInt32(clusters),
                volumeSizeBytes: volumeSize,
                volumeSerialNumber: volID,
                volumeLabel: volumeLabel,
                filesystemType: fsType,
                mediaDescriptor: media,
                fsInfoSector: fsInfo,
                backupBootSector: bkBoot
            )
        }
    }

    /// Provisional recognition only. A single sector has no checksum evidence.
    public static func inspectExFAT(_ bootSector: Data, partitionSizeBytes: UInt64 = 0) -> ExFATGeometry? {
        guard bootSector.count >= 512 else { return nil }
        return bootSector.withUnsafeBytes { raw -> ExFATGeometry? in
            guard raw[510] == 0x55, raw[511] == 0xAA else { return nil }
            // Jump instruction: 0xEB 0x76 0x90
            guard raw[0] == 0xEB, raw[1] == 0x76, raw[2] == 0x90 else { return nil }

            // OEM Name: "EXFAT   "
            guard raw[3] == 0x45, raw[4] == 0x58, raw[5] == 0x46, raw[6] == 0x41,
                  raw[7] == 0x54, raw[8] == 0x20, raw[9] == 0x20, raw[10] == 0x20 else { return nil }

            // 53 bytes MustBeZero (offset 11..<64)
            for i in 11..<64 {
                guard raw[i] == 0 else { return nil }
            }

            func u16(_ offset: Int) -> UInt16 { UInt16(raw[offset]) | (UInt16(raw[offset + 1]) << 8) }
            func u32(_ offset: Int) -> UInt32 { UInt32(u16(offset)) | (UInt32(u16(offset + 2)) << 16) }
            func u64(_ offset: Int) -> UInt64 { UInt64(u32(offset)) | (UInt64(u32(offset + 4)) << 32) }

            let volumeLength = u64(72)
            guard volumeLength > 0 else { return nil }

            let fatOffset = u32(80)
            guard fatOffset >= 24 else { return nil }

            let fatLength = u32(84)
            guard fatLength > 0 else { return nil }

            let clusterHeapOffset = u32(88)
            let clusterCount = u32(92)
            guard clusterCount > 0 else { return nil }

            let firstClusterOfRootDir = u32(96)
            guard firstClusterOfRootDir >= 2, UInt64(firstClusterOfRootDir) <= UInt64(clusterCount) + 1 else { return nil }

            let volumeSerialNumber = u32(100)
            let filesystemRevision = u16(104)
            guard filesystemRevision >> 8 == 1, filesystemRevision & 0xff <= 99 else { return nil }
            let volumeFlags = u16(106)

            let bytesPerSectorShift = raw[108]
            guard bytesPerSectorShift >= 9, bytesPerSectorShift <= 12 else { return nil }

            let sectorsPerClusterShift = raw[109]
            guard sectorsPerClusterShift <= 25,
                  (UInt32(bytesPerSectorShift) + UInt32(sectorsPerClusterShift)) <= 25 else { return nil }

            let numberOfFATs = raw[110]
            guard numberOfFATs == 1 || numberOfFATs == 2 else { return nil }

            guard volumeFlags & 1 == 0 || numberOfFATs == 2 else { return nil }
            let percentInUse = raw[112]
            guard percentInUse <= 100 || percentInUse == 0xff else { return nil }

            // 7 bytes reserved (offset 113..<120) must be 0
            for i in 113..<120 {
                guard raw[i] == 0 else { return nil }
            }

            let totalFatSectors = UInt64(fatLength) * UInt64(numberOfFATs)
            guard UInt64(clusterHeapOffset) >= UInt64(fatOffset) + totalFatSectors else { return nil }

            let bytesPerSector = UInt32(1) << bytesPerSectorShift
            let sectorsPerCluster = UInt32(1) << sectorsPerClusterShift
            let clusterSizeBytes = bytesPerSector * sectorsPerCluster

            let (volumeSize, overflow) = volumeLength.multipliedReportingOverflow(by: UInt64(bytesPerSector))
            guard !overflow, volumeSize >= 1_048_576 else { return nil }

            if partitionSizeBytes > 0 {
                guard volumeSize <= partitionSizeBytes else { return nil }
            }

            // exFAT 3.1.9. A final partial cluster is allowed. The subtraction
            // must be bounded before computing the count from untrusted fields.
            guard UInt64(clusterHeapOffset) < volumeLength else { return nil }
            let possibleClusters = (volumeLength - UInt64(clusterHeapOffset)) / UInt64(sectorsPerCluster)
            guard UInt64(clusterCount) == min(possibleClusters, 0xffff_fff5) else { return nil }

            // Table capacity check: 4 bytes per 32-bit FAT entry
            let fatCapacityEntries = (UInt64(fatLength) * UInt64(bytesPerSector)) / 4
            guard fatCapacityEntries >= UInt64(clusterCount) + 2 else { return nil }

            return ExFATGeometry(
                bytesPerSectorShift: bytesPerSectorShift,
                sectorsPerClusterShift: sectorsPerClusterShift,
                bytesPerSector: bytesPerSector,
                sectorsPerCluster: sectorsPerCluster,
                clusterSizeBytes: clusterSizeBytes,
                fatOffsetSectors: fatOffset,
                fatLengthSectors: fatLength,
                clusterHeapOffsetSectors: clusterHeapOffset,
                clusterCount: clusterCount,
                firstClusterOfRootDir: firstClusterOfRootDir,
                volumeSerialNumber: volumeSerialNumber,
                filesystemRevision: filesystemRevision,
                volumeFlags: volumeFlags,
                numberOfFATs: numberOfFATs,
                percentInUse: percentInUse,
                totalSectors: volumeLength,
                volumeSizeBytes: volumeSize
            )
        }
    }

    /// exFAT §§3.1, 3.2 and 3.4. The sector size comes from the descriptor,
    /// never from the bytes under inspection. No fallback to a lone good copy.
    static func inspectExFATBootRegions(_ bytes: Data, sectorSize: UInt32, partitionSizeBytes: UInt64,
                                       partitionStartBytes: UInt64) -> ExFATGeometry? {
        guard [512, 1024, 2048, 4096].contains(sectorSize),
              bytes.count == 24 * Int(sectorSize), UInt64(bytes.count) <= partitionSizeBytes else { return nil }
        let sector = Int(sectorSize)
        let backup = 12 * sector
        let verified = bytes.withUnsafeBytes { raw -> Bool in
            func word(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            for start in [0, backup] {
                for number in 1...8 {
                    guard word(start + (number + 1) * sector - 4) == 0xaa55_0000 else { return false }
                }
                var checksum: UInt32 = 0
                for index in 0..<(11 * sector) where index != 106 && index != 107 && index != 112 {
                    checksum = ((checksum >> 1) | (checksum << 31)) &+ UInt32(raw[start + index])
                }
                for index in stride(from: 11 * sector, to: 12 * sector, by: 4) {
                    guard word(start + index) == checksum else { return false }
                }
            }
            // Compare the protected boot parameters, including the serial and
            // partition offset. Boot code and OEM data are checked per copy.
            for range in [0..<106, 108..<112, 113..<120] {
                guard raw[range].elementsEqual(raw[(backup + range.lowerBound)..<(backup + range.upperBound)])
                else { return false }
            }
            let offset = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 64, as: UInt64.self))
            // A partition offset of zero is explicitly unspecified (§3.1.4).
            return offset == 0 || (partitionStartBytes.isMultiple(of: UInt64(sectorSize)) &&
                                   offset == partitionStartBytes / UInt64(sectorSize))
        }
        guard verified,
              var main = inspectExFAT(bytes.prefix(512), partitionSizeBytes: partitionSizeBytes),
              main.bytesPerSector == sectorSize,
              inspectExFAT(bytes.dropFirst(backup).prefix(512), partitionSizeBytes: partitionSizeBytes) != nil
        else { return nil }
        main.bootRegionsVerified = true
        return main
    }

    /// Reads a local regular image or header fixture. Device access belongs to
    /// the catalog, which binds an open descriptor to an observed attachment.
    public static func inspect(fileURL: URL, partitionSizeBytes: UInt64 = 0) -> ProbedVolume? {
        guard let path = try? LocalFileURLSyntax.absolutePath(of: fileURL, allowingLocalhost: true) else { return nil }
        var before = stat()
        guard lstat(path, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size >= 512 else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              opened.st_dev == before.st_dev, opened.st_ino == before.st_ino,
              opened.st_size == before.st_size else { return nil }
        return inspect(fd: fd, partitionSizeBytes: partitionSizeBytes)
    }

    /// Inspects the boot sector using an open file descriptor.
    public static func inspect(fd: Int32, partitionSizeBytes: UInt64 = 0) -> ProbedVolume? {
        var buffer = [UInt8](repeating: 0, count: 512)
        let bytesRead = pread(fd, &buffer, 512, 0)
        guard bytesRead == 512 else { return nil }
        let data = Data(buffer)
        return inspect(data, partitionSizeBytes: partitionSizeBytes)
    }
}
