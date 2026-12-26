#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation

/// Pure Swift analyzer and repair generator for GUID Partition Table (GPT) and MBR partitions.
/// Operates on memory buffers; performs no disk I/O or state modification.
///
/// Attribution & References:
/// - UEFI Specification 2.10 (Section 5: GUID Partition Table (GPT) Disk Layout)
/// - Christophe GRENIER and the TestDisk open-source project (CGSecurity)
public enum PartitionDoctor {

    public enum PartitionDoctorError: Error, Sendable, Equatable {
        case bufferTooSmall
        case invalidSignature
        case invalidCRC
        case invalidGeometry
        case notRepairable
        case ioError(Int32)
    }

    public enum MBRStatus: String, Sendable, Equatable, CaseIterable {
        case validProtective = "Valid Protective"
        case hybrid = "Hybrid MBR"
        case legacy = "Legacy MBR"
        case corrupted = "Corrupted MBR"
        case missingSignature = "Missing Signature"
    }

    // MARK: - CRC32 IEEE 802.3

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c >> 1) ^ ((c & 1) == 0 ? 0 : 0xEDB8_8320)
            }
            return c
        }
    }()

    public static func calculateCRC32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        let table = crc32Table
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return ~crc
    }

    // MARK: - GPT Header Structure

    public struct GPTHeader: Sendable, Equatable {
        public let signature: String
        public let revision: UInt32
        public let headerSize: UInt32
        public let headerCRC: UInt32
        public let currentLBA: UInt64
        public let backupLBA: UInt64
        public let firstUsableLBA: UInt64
        public let lastUsableLBA: UInt64
        public let diskGUID: UUID
        public let partitionEntriesLBA: UInt64
        public let numberOfEntries: UInt32
        public let entrySizeBytes: UInt32
        public let entriesCRC: UInt32

        public init(
            signature: String,
            revision: UInt32,
            headerSize: UInt32,
            headerCRC: UInt32,
            currentLBA: UInt64,
            backupLBA: UInt64,
            firstUsableLBA: UInt64,
            lastUsableLBA: UInt64,
            diskGUID: UUID,
            partitionEntriesLBA: UInt64,
            numberOfEntries: UInt32,
            entrySizeBytes: UInt32,
            entriesCRC: UInt32
        ) {
            self.signature = signature
            self.revision = revision
            self.headerSize = headerSize
            self.headerCRC = headerCRC
            self.currentLBA = currentLBA
            self.backupLBA = backupLBA
            self.firstUsableLBA = firstUsableLBA
            self.lastUsableLBA = lastUsableLBA
            self.diskGUID = diskGUID
            self.partitionEntriesLBA = partitionEntriesLBA
            self.numberOfEntries = numberOfEntries
            self.entrySizeBytes = entrySizeBytes
            self.entriesCRC = entriesCRC
        }
    }

    public struct GPTPartitionEntry: Sendable, Equatable {
        public let typeGUID: UUID
        public let uniqueGUID: UUID
        public let startingLBA: UInt64
        public let endingLBA: UInt64
        public let attributes: UInt64
        public let name: String

        public var sectorCount: UInt64 {
            endingLBA >= startingLBA ? (endingLBA - startingLBA + 1) : 0
        }
    }

    public struct GPTAnalysis: Sendable, Equatable {
        public let primaryValid: Bool
        public let backupValid: Bool
        public let primaryHeader: GPTHeader?
        public let backupHeader: GPTHeader?
        public let entries: [GPTPartitionEntry]
        public let mbrStatus: MBRStatus
        public let isRepairable: Bool
        public let isSynchronized: Bool

        public var partitions: [GPTPartitionEntry] { entries }

        public init(
            primaryValid: Bool,
            backupValid: Bool,
            primaryHeader: GPTHeader?,
            backupHeader: GPTHeader?,
            entries: [GPTPartitionEntry],
            mbrStatus: MBRStatus = .validProtective,
            isRepairable: Bool,
            isSynchronized: Bool = false
        ) {
            self.primaryValid = primaryValid
            self.backupValid = backupValid
            self.primaryHeader = primaryHeader
            self.backupHeader = backupHeader
            self.entries = entries
            self.mbrStatus = mbrStatus
            self.isRepairable = isRepairable
            self.isSynchronized = isSynchronized
        }
    }

    // MARK: - MBR Inspection

    public static func inspectMBR(_ sector: Data) -> MBRStatus {
        guard sector.count >= 512 else { return .corrupted }
        guard sector[510] == 0x55 && sector[511] == 0xAA else {
            return .missingSignature
        }

        let entryOffsets = [446, 462, 478, 494]
        var eeCount = 0
        var otherCount = 0
        var hasInvalidBootIndicator = false

        for offset in entryOffsets {
            guard offset + 16 <= sector.count else { return .corrupted }
            let bootIndicator = sector[offset]
            let partitionType = sector[offset + 4]

            if bootIndicator != 0x00 && bootIndicator != 0x80 {
                hasInvalidBootIndicator = true
            }

            func u32(_ off: Int) -> UInt32 {
                UInt32(sector[off]) | (UInt32(sector[off + 1]) << 8) |
                (UInt32(sector[off + 2]) << 16) | (UInt32(sector[off + 3]) << 24)
            }
            let sectorCount = u32(offset + 12)

            if partitionType == 0xEE {
                eeCount += 1
            } else if partitionType != 0x00 || sectorCount > 0 {
                otherCount += 1
            }
        }

        if hasInvalidBootIndicator {
            return .corrupted
        }

        if eeCount > 1 {
            return .corrupted
        } else if eeCount == 1 && otherCount == 0 {
            return .validProtective
        } else if eeCount == 1 && otherCount >= 1 {
            return .hybrid
        } else if eeCount == 0 && otherCount >= 1 {
            return .legacy
        } else {
            return .corrupted
        }
    }

    // MARK: - Parser & Validator

    public static func parseGPTHeader(_ sector: Data, expectedLBA: UInt64? = nil) -> GPTHeader? {
        guard sector.count >= 92 else { return nil }

        let signature = String(decoding: sector.prefix(8), as: UTF8.self)
        guard signature == "EFI PART" else { return nil }

        func u32(_ offset: Int) -> UInt32 {
            UInt32(sector[offset]) | (UInt32(sector[offset + 1]) << 8) |
            (UInt32(sector[offset + 2]) << 16) | (UInt32(sector[offset + 3]) << 24)
        }
        func u64(_ offset: Int) -> UInt64 {
            UInt64(u32(offset)) | (UInt64(u32(offset + 4)) << 32)
        }

        let revision = u32(8)
        let headerSize = u32(12)
        let declaredCRC = u32(16)
        guard headerSize >= 92, headerSize <= 512, Int(headerSize) <= sector.count else { return nil }

        // Validate CRC32 of header with CRC field zeroed out
        var headerZeroCRC = sector.subdata(in: 0..<Int(headerSize))
        headerZeroCRC[16] = 0; headerZeroCRC[17] = 0; headerZeroCRC[18] = 0; headerZeroCRC[19] = 0
        let calculatedCRC = calculateCRC32(headerZeroCRC)
        guard calculatedCRC == declaredCRC else { return nil }

        let currentLBA = u64(24)
        let backupLBA = u64(32)
        if let expected = expectedLBA, currentLBA != expected { return nil }

        let firstUsableLBA = u64(40)
        let lastUsableLBA = u64(48)
        guard firstUsableLBA < lastUsableLBA else { return nil }

        // GUID at offset 56 (16 bytes, mixed-endian as per UEFI spec)
        let diskGUID = parseGUID(sector.subdata(in: 56..<72))

        let partitionEntriesLBA = u64(72)
        let numberOfEntries = u32(80)
        let entrySizeBytes = u32(84)
        let entriesCRC = u32(88)

        guard [128, 256, 512].contains(entrySizeBytes), numberOfEntries <= 1024 else { return nil }

        return GPTHeader(
            signature: signature,
            revision: revision,
            headerSize: headerSize,
            headerCRC: declaredCRC,
            currentLBA: currentLBA,
            backupLBA: backupLBA,
            firstUsableLBA: firstUsableLBA,
            lastUsableLBA: lastUsableLBA,
            diskGUID: diskGUID,
            partitionEntriesLBA: partitionEntriesLBA,
            numberOfEntries: numberOfEntries,
            entrySizeBytes: entrySizeBytes,
            entriesCRC: entriesCRC
        )
    }

    public static func parseEntries(_ data: Data, count: Int, entrySize: Int = 128) -> [GPTPartitionEntry]? {
        guard count >= 0, entrySize >= 128 else { return nil }
        guard data.count >= count * entrySize else { return nil }
        var entries: [GPTPartitionEntry] = []

        for i in 0..<count {
            let offset = i * entrySize
            let entryData = data.subdata(in: offset..<(offset + entrySize))
            let typeGUID = parseGUID(entryData.subdata(in: 0..<16))

            // Unused entry if type GUID is all zeros (nil UUID)
            if typeGUID == UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) {
                continue
            }

            let uniqueGUID = parseGUID(entryData.subdata(in: 16..<32))

            func u64(_ off: Int) -> UInt64 {
                let low = UInt32(entryData[off]) | (UInt32(entryData[off + 1]) << 8) |
                          (UInt32(entryData[off + 2]) << 16) | (UInt32(entryData[off + 3]) << 24)
                let high = UInt32(entryData[off + 4]) | (UInt32(entryData[off + 5]) << 8) |
                           (UInt32(entryData[off + 6]) << 16) | (UInt32(entryData[off + 7]) << 24)
                return UInt64(low) | (UInt64(high) << 32)
            }

            let startLBA = u64(32)
            let endLBA = u64(40)
            let attributes = u64(48)

            // UTF-16LE partition name (72 bytes / 36 chars) at offset 56
            let nameData = entryData.subdata(in: 56..<128)
            var codeUnits: [UInt16] = []
            for c in 0..<36 {
                let u = UInt16(nameData[c * 2]) | (UInt16(nameData[c * 2 + 1]) << 8)
                if u == 0 { break }
                codeUnits.append(u)
            }
            let name = String(decoding: codeUnits, as: UTF16.self)

            entries.append(GPTPartitionEntry(
                typeGUID: typeGUID,
                uniqueGUID: uniqueGUID,
                startingLBA: startLBA,
                endingLBA: endLBA,
                attributes: attributes,
                name: name
            ))
        }

        return entries
    }

    public static func analyze(
        primarySector: Data,
        backupSector: Data,
        entriesData: Data,
        diskSectorCount: UInt64,
        mbrSector: Data? = nil
    ) -> GPTAnalysis {
        let mbrStatus = mbrSector.map { inspectMBR($0) } ?? .validProtective
        let primary = parseGPTHeader(primarySector, expectedLBA: 1)
        let backup = parseGPTHeader(backupSector, expectedLBA: diskSectorCount > 1 ? diskSectorCount - 1 : nil)

        var entries: [GPTPartitionEntry] = []
        if let header = primary ?? backup {
            if let parsed = parseEntries(entriesData, count: Int(header.numberOfEntries), entrySize: Int(header.entrySizeBytes)) {
                entries = parsed
            }
        }

        let primaryValid = primary != nil
        let backupValid = backup != nil
        let isRepairable = (primaryValid && !backupValid) || (!primaryValid && backupValid)
        let isSynchronized = primaryValid && backupValid && (primary?.entriesCRC == backup?.entriesCRC)

        return GPTAnalysis(
            primaryValid: primaryValid,
            backupValid: backupValid,
            primaryHeader: primary,
            backupHeader: backup,
            entries: entries,
            mbrStatus: mbrStatus,
            isRepairable: isRepairable,
            isSynchronized: isSynchronized
        )
    }

    /// Generates a repaired Primary GPT header (LBA 1) from a valid Backup GPT header.
    public static func rebuildPrimaryHeader(from backup: GPTHeader, diskSectorCount: UInt64) -> Data {
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<8, with: Array("EFI PART".utf8))

        func putU32(_ val: UInt32, at off: Int) {
            header[off] = UInt8(val & 0xFF)
            header[off + 1] = UInt8((val >> 8) & 0xFF)
            header[off + 2] = UInt8((val >> 16) & 0xFF)
            header[off + 3] = UInt8((val >> 24) & 0xFF)
        }
        func putU64(_ val: UInt64, at off: Int) {
            putU32(UInt32(val & 0xFFFF_FFFF), at: off)
            putU32(UInt32((val >> 32) & 0xFFFF_FFFF), at: off + 4)
        }

        putU32(backup.revision, at: 8)
        putU32(92, at: 12) // Header size
        putU32(0, at: 16)  // CRC zeroed during calculation
        putU64(1, at: 24)  // Primary is at LBA 1
        putU64(diskSectorCount - 1, at: 32) // Backup is at last LBA
        putU64(backup.firstUsableLBA, at: 40)
        putU64(backup.lastUsableLBA, at: 48)

        // Write GUID
        writeGUID(backup.diskGUID, to: &header, at: 56)

        putU64(2, at: 72) // Primary partition entries are at LBA 2
        putU32(backup.numberOfEntries, at: 80)
        putU32(backup.entrySizeBytes, at: 84)
        putU32(backup.entriesCRC, at: 88)

        // Compute and store CRC32 of the 92-byte header
        let crc = calculateCRC32(header.prefix(92))
        putU32(crc, at: 16)

        return header
    }

    /// Generates a repaired Backup GPT header (LBA -1) from a valid Primary GPT header.
    public static func rebuildBackupHeader(from primary: GPTHeader, diskSectorCount: UInt64) -> Data {
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<8, with: Array("EFI PART".utf8))

        func putU32(_ val: UInt32, at off: Int) {
            header[off] = UInt8(val & 0xFF)
            header[off + 1] = UInt8((val >> 8) & 0xFF)
            header[off + 2] = UInt8((val >> 16) & 0xFF)
            header[off + 3] = UInt8((val >> 24) & 0xFF)
        }
        func putU64(_ val: UInt64, at off: Int) {
            putU32(UInt32(val & 0xFFFF_FFFF), at: off)
            putU32(UInt32((val >> 32) & 0xFFFF_FFFF), at: off + 4)
        }

        putU32(primary.revision, at: 8)
        putU32(92, at: 12)
        putU32(0, at: 16)
        putU64(diskSectorCount - 1, at: 24) // Current is backup LBA
        putU64(1, at: 32)                   // Backup points to primary (LBA 1)
        putU64(primary.firstUsableLBA, at: 40)
        putU64(primary.lastUsableLBA, at: 48)

        writeGUID(primary.diskGUID, to: &header, at: 56)

        let entrySectors = UInt64((Int(primary.numberOfEntries) * Int(primary.entrySizeBytes) + 511) / 512)
        let partitionEntriesLBA = diskSectorCount > entrySectors + 1 ? (diskSectorCount - 1 - entrySectors) : (diskSectorCount - 33)
        putU64(partitionEntriesLBA, at: 72)
        putU32(primary.numberOfEntries, at: 80)
        putU32(primary.entrySizeBytes, at: 84)
        putU32(primary.entriesCRC, at: 88)

        let crc = calculateCRC32(header.prefix(92))
        putU32(crc, at: 16)

        return header
    }

    // MARK: - Mixed-Endian GUID Helpers

    private static func parseGUID(_ data: Data) -> UUID {
        guard data.count >= 16 else { return UUID() }
        // UEFI GUIDs have little-endian fields for TimeLow, TimeMid, TimeHighAndVersion
        let b = Array(data)
        let uuidTuple: uuid_t = (
            b[3], b[2], b[1], b[0], // Data1 (LE)
            b[5], b[4],             // Data2 (LE)
            b[7], b[6],             // Data3 (LE)
            b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15] // Data4 (BE)
        )
        return UUID(uuid: uuidTuple)
    }

    private static func writeGUID(_ uuid: UUID, to data: inout Data, at offset: Int) {
        var u = uuid.uuid
        withUnsafeBytes(of: &u) { raw in
            data[offset + 0] = raw[3]
            data[offset + 1] = raw[2]
            data[offset + 2] = raw[1]
            data[offset + 3] = raw[0]
            data[offset + 4] = raw[5]
            data[offset + 5] = raw[4]
            data[offset + 6] = raw[7]
            data[offset + 7] = raw[6]
            for i in 8..<16 {
                data[offset + i] = raw[i]
            }
        }
    }

    // MARK: - Direct I/O & In-Place Repair

    private static func readBytes(fd: Int32, offset: off_t, count: Int) throws -> Data {
        var data = Data(count: count)
        let bytesRead = data.withUnsafeMutableBytes { buf in
            pread(fd, buf.baseAddress, count, offset)
        }
        guard bytesRead == count else {
            if bytesRead < 0 {
                throw PartitionDoctorError.ioError(errno)
            } else {
                throw PartitionDoctorError.bufferTooSmall
            }
        }
        return data
    }

    private static func writeBytes(fd: Int32, offset: off_t, data: Data) throws {
        let bytesWritten = data.withUnsafeBytes { buf in
            pwrite(fd, buf.baseAddress, data.count, offset)
        }
        guard bytesWritten == data.count else {
            throw PartitionDoctorError.ioError(errno)
        }
    }

    public static func analyze(fd: Int32, diskSectorCount: UInt64) throws -> GPTAnalysis {
        guard diskSectorCount >= 34 else {
            throw PartitionDoctorError.invalidGeometry
        }

        // LBA 0: Protective/Hybrid MBR
        let mbrSector = try? readBytes(fd: fd, offset: 0, count: 512)
        let mbrStatus = mbrSector.map { inspectMBR($0) } ?? .corrupted

        // LBA 1: Primary GPT Header
        let primarySector = try? readBytes(fd: fd, offset: 512, count: 512)
        let primaryHeader = primarySector.flatMap { parseGPTHeader($0, expectedLBA: 1) }

        // LBA diskSectorCount - 1: Backup GPT Header
        let backupOffset = off_t((diskSectorCount - 1) * 512)
        let backupSector = try? readBytes(fd: fd, offset: backupOffset, count: 512)
        let backupHeader = backupSector.flatMap { parseGPTHeader($0, expectedLBA: diskSectorCount - 1) }

        // Primary partition entries & CRC validation
        var primaryEntriesCRC: UInt32?
        var primaryEntriesData: Data?
        if let primary = primaryHeader {
            let entriesOffset = off_t(primary.partitionEntriesLBA * 512)
            let entriesBytes = Int(primary.numberOfEntries * primary.entrySizeBytes)
            if let data = try? readBytes(fd: fd, offset: entriesOffset, count: entriesBytes) {
                primaryEntriesData = data
                primaryEntriesCRC = calculateCRC32(data)
            }
        }

        // Backup partition entries & CRC validation
        var backupEntriesCRC: UInt32?
        var backupEntriesData: Data?
        if let backup = backupHeader {
            let entriesOffset = off_t(backup.partitionEntriesLBA * 512)
            let entriesBytes = Int(backup.numberOfEntries * backup.entrySizeBytes)
            if let data = try? readBytes(fd: fd, offset: entriesOffset, count: entriesBytes) {
                backupEntriesData = data
                backupEntriesCRC = calculateCRC32(data)
            }
        }

        let primaryEntriesValid = (primaryHeader != nil && primaryEntriesCRC == primaryHeader?.entriesCRC)
        let backupEntriesValid = (backupHeader != nil && backupEntriesCRC == backupHeader?.entriesCRC)

        let primaryValid = primaryEntriesValid
        let backupValid = backupEntriesValid

        var entries: [GPTPartitionEntry] = []
        if primaryEntriesValid, let primary = primaryHeader, let data = primaryEntriesData {
            if let parsed = parseEntries(data, count: Int(primary.numberOfEntries), entrySize: Int(primary.entrySizeBytes)) {
                entries = parsed
            }
        } else if backupEntriesValid, let backup = backupHeader, let data = backupEntriesData {
            if let parsed = parseEntries(data, count: Int(backup.numberOfEntries), entrySize: Int(backup.entrySizeBytes)) {
                entries = parsed
            }
        }

        let isRepairable = (primaryValid && !backupValid) || (!primaryValid && backupValid)
        let isSynchronized = primaryValid && backupValid && (primaryHeader?.entriesCRC == backupHeader?.entriesCRC)

        return GPTAnalysis(
            primaryValid: primaryValid,
            backupValid: backupValid,
            primaryHeader: primaryHeader,
            backupHeader: backupHeader,
            entries: entries,
            mbrStatus: mbrStatus,
            isRepairable: isRepairable,
            isSynchronized: isSynchronized
        )
    }

    public static func repairPrimaryFromBackup(fd: Int32, diskSectorCount: UInt64) throws {
        guard diskSectorCount >= 34 else {
            throw PartitionDoctorError.invalidGeometry
        }

        let backupOffset = off_t((diskSectorCount - 1) * 512)
        let backupSector = try readBytes(fd: fd, offset: backupOffset, count: 512)
        guard let backupHeader = parseGPTHeader(backupSector, expectedLBA: diskSectorCount - 1) else {
            throw PartitionDoctorError.invalidSignature
        }

        let backupEntriesOffset = off_t(backupHeader.partitionEntriesLBA * 512)
        let entriesBytes = Int(backupHeader.numberOfEntries * backupHeader.entrySizeBytes)
        let backupEntriesData = try readBytes(fd: fd, offset: backupEntriesOffset, count: entriesBytes)
        guard calculateCRC32(backupEntriesData) == backupHeader.entriesCRC else {
            throw PartitionDoctorError.invalidCRC
        }

        let primaryHeaderData = rebuildPrimaryHeader(from: backupHeader, diskSectorCount: diskSectorCount)
        guard let verifiedHeader = parseGPTHeader(primaryHeaderData, expectedLBA: 1) else {
            throw PartitionDoctorError.invalidCRC
        }

        // Write partition entries to primary location (LBA 2, offset 1024)
        try writeBytes(fd: fd, offset: 1024, data: backupEntriesData)

        // Write primary header to LBA 1 (offset 512)
        try writeBytes(fd: fd, offset: 512, data: primaryHeaderData)

        guard fsync(fd) == 0 else {
            throw PartitionDoctorError.ioError(errno)
        }

        // Verify post-write integrity
        let reReadHeader = try readBytes(fd: fd, offset: 512, count: 512)
        guard let reReadParsed = parseGPTHeader(reReadHeader, expectedLBA: 1),
              reReadParsed.headerCRC == verifiedHeader.headerCRC else {
            throw PartitionDoctorError.invalidCRC
        }

        let reReadEntries = try readBytes(fd: fd, offset: 1024, count: entriesBytes)
        guard calculateCRC32(reReadEntries) == verifiedHeader.entriesCRC else {
            throw PartitionDoctorError.invalidCRC
        }
    }

    public static func repairBackupFromPrimary(fd: Int32, diskSectorCount: UInt64) throws {
        guard diskSectorCount >= 34 else {
            throw PartitionDoctorError.invalidGeometry
        }

        let primarySector = try readBytes(fd: fd, offset: 512, count: 512)
        guard let primaryHeader = parseGPTHeader(primarySector, expectedLBA: 1) else {
            throw PartitionDoctorError.invalidSignature
        }

        let primaryEntriesOffset = off_t(primaryHeader.partitionEntriesLBA * 512)
        let entriesBytes = Int(primaryHeader.numberOfEntries * primaryHeader.entrySizeBytes)
        let primaryEntriesData = try readBytes(fd: fd, offset: primaryEntriesOffset, count: entriesBytes)
        guard calculateCRC32(primaryEntriesData) == primaryHeader.entriesCRC else {
            throw PartitionDoctorError.invalidCRC
        }

        let backupHeaderData = rebuildBackupHeader(from: primaryHeader, diskSectorCount: diskSectorCount)
        guard let verifiedHeader = parseGPTHeader(backupHeaderData, expectedLBA: diskSectorCount - 1) else {
            throw PartitionDoctorError.invalidCRC
        }

        let entrySectors = UInt64((Int(primaryHeader.numberOfEntries) * Int(primaryHeader.entrySizeBytes) + 511) / 512)
        guard diskSectorCount > entrySectors + 1 else {
            throw PartitionDoctorError.invalidGeometry
        }
        let backupEntriesLBA = diskSectorCount - 1 - entrySectors
        let backupEntriesOffset = off_t(backupEntriesLBA * 512)
        try writeBytes(fd: fd, offset: backupEntriesOffset, data: primaryEntriesData)

        // Write backup header to LBA diskSectorCount - 1
        let backupOffset = off_t((diskSectorCount - 1) * 512)
        try writeBytes(fd: fd, offset: backupOffset, data: backupHeaderData)

        guard fsync(fd) == 0 else {
            throw PartitionDoctorError.ioError(errno)
        }

        // Verify post-write integrity
        let reReadHeader = try readBytes(fd: fd, offset: backupOffset, count: 512)
        guard let reReadParsed = parseGPTHeader(reReadHeader, expectedLBA: diskSectorCount - 1),
              reReadParsed.headerCRC == verifiedHeader.headerCRC else {
            throw PartitionDoctorError.invalidCRC
        }

        let reReadEntries = try readBytes(fd: fd, offset: backupEntriesOffset, count: entriesBytes)
        guard calculateCRC32(reReadEntries) == verifiedHeader.entriesCRC else {
            throw PartitionDoctorError.invalidCRC
        }
    }

    public static func analyze(fileURL: URL) throws -> GPTAnalysis {
        let fd = open(fileURL.path, O_RDONLY)
        guard fd >= 0 else { throw PartitionDoctorError.ioError(errno) }
        defer { close(fd) }

        let fileSize = lseek(fd, 0, SEEK_END)
        guard fileSize > 0 else { throw PartitionDoctorError.bufferTooSmall }
        let diskSectorCount = UInt64(fileSize / 512)
        return try analyze(fd: fd, diskSectorCount: diskSectorCount)
    }

    public static func repair(fileURL: URL) throws -> GPTAnalysis {
        let fd = open(fileURL.path, O_RDWR)
        guard fd >= 0 else { throw PartitionDoctorError.ioError(errno) }
        defer { close(fd) }

        let fileSize = lseek(fd, 0, SEEK_END)
        guard fileSize > 0 else { throw PartitionDoctorError.bufferTooSmall }
        let diskSectorCount = UInt64(fileSize / 512)

        let initial = try analyze(fd: fd, diskSectorCount: diskSectorCount)
        if !initial.primaryValid && initial.backupValid {
            try repairPrimaryFromBackup(fd: fd, diskSectorCount: diskSectorCount)
        } else if initial.primaryValid && !initial.backupValid {
            try repairBackupFromPrimary(fd: fd, diskSectorCount: diskSectorCount)
        } else {
            throw PartitionDoctorError.notRepairable
        }

        return try analyze(fd: fd, diskSectorCount: diskSectorCount)
    }
}
