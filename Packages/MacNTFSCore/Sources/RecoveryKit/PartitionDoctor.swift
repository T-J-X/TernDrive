#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation

/// GPT and MBR analysis for buffers and regular disk image files.
/// Only canonical, single-link, 512-byte-sector images are eligible for in-place GPT repair.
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
        case unsafeImage
        case staleAnalysis
        /// A write was attempted but a synchronized result could not be verified.
        case repairUncertain
        case ioError(Int32)
    }

    public enum MBRStatus: String, Sendable, Equatable, CaseIterable {
        case notExamined = "Not examined"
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

        fileprivate var hasSupportedFormat: Bool {
            signature == "EFI PART" && revision == 0x0001_0000 && headerSize == 92 &&
                diskGUID != zeroGUID && (1...1024).contains(numberOfEntries) &&
                [128, 256, 512].contains(entrySizeBytes)
        }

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
            guard endingLBA >= startingLBA, endingLBA - startingLBA < UInt64.max else { return 0 }
            return endingLBA - startingLBA + 1
        }
    }

    public struct GPTAnalysis: Sendable, Equatable {
        public let primaryValid: Bool
        public let backupValid: Bool
        public let primaryHeader: GPTHeader?
        public let backupHeader: GPTHeader?
        /// A sole valid copy or the shared layout. Conflicting valid copies supply no common list.
        public let entries: [GPTPartitionEntry]
        public let mbrStatus: MBRStatus
        public let isRepairable: Bool
        public let isSynchronized: Bool

        // A manually constructed or buffer-only analysis cannot authorize a reviewed file repair.
        fileprivate var review: ImageReview?
        var reviewedStamp: RecoveryFileStamp? { review?.identity.fileStamp }

        public var partitions: [GPTPartitionEntry] { entries }
        public var conflictingCopies: Bool { primaryValid && backupValid && !isSynchronized }
        /// Zero means at least one verified table exists and has no used records.
        public var verifiedRecordCount: Int? {
            guard primaryValid || backupValid, !conflictingCopies else { return nil }
            return entries.count
        }

        public init(
            primaryValid: Bool,
            backupValid: Bool,
            primaryHeader: GPTHeader?,
            backupHeader: GPTHeader?,
            entries: [GPTPartitionEntry],
            mbrStatus: MBRStatus = .notExamined,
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
        let sector = Data(sector.prefix(512))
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
        guard let header = checksummedHeader(sector),
              expectedLBA == nil || header.currentLBA == expectedLBA else { return nil }
        let lastLBA = max(header.currentLBA, header.backupLBA)
        guard lastLBA < UInt64.max,
              layout(header, sector: sector, primary: header.currentLBA == 1, sectors: lastLBA + 1) != nil
        else { return nil }
        return header
    }

    // Retain a checksum-valid but unsupported header as evidence of conflicting geometry.
    // Treating it as a missing header could destroy an intact table of a different layout.
    private static func checksummedHeader(_ sector: Data) -> GPTHeader? {
        guard sector.count >= 92 else { return nil }
        let sector = Data(sector.prefix(512))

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
        headerZeroCRC.resetBytes(in: 16..<20)
        let calculatedCRC = calculateCRC32(headerZeroCRC)
        guard calculatedCRC == declaredCRC else { return nil }

        let currentLBA = u64(24)
        let backupLBA = u64(32)

        let firstUsableLBA = u64(40)
        let lastUsableLBA = u64(48)

        // GUID at offset 56 (16 bytes, mixed-endian as per UEFI spec)
        let diskGUID = parseGUID(sector.subdata(in: 56..<72))

        let partitionEntriesLBA = u64(72)
        let numberOfEntries = u32(80)
        let entrySizeBytes = u32(84)
        let entriesCRC = u32(88)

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
        decodeEntries(data, count: count, entrySize: entrySize, strict: false)
    }

    private static func decodeEntries(
        _ data: Data, count: Int, entrySize: Int, strict: Bool
    ) -> [GPTPartitionEntry]? {
        guard count >= 0, entrySize >= 128 else { return nil }
        guard count <= data.count / entrySize else { return nil }
        var entries: [GPTPartitionEntry] = []

        for i in 0..<count {
            let offset = data.startIndex + i * entrySize
            let entryData = data.subdata(in: offset..<(offset + 128))
            let typeGUID = parseGUID(entryData.subdata(in: 0..<16))

            // Unused entry if type GUID is all zeros (nil UUID)
            if typeGUID == zeroGUID {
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
            if strict {
                // UEFI 2.10 §5.3.3 reserves bits 3...47 and bytes beyond the first 128.
                // Preserve the standard low bits and all type-specific bits (48...63).
                guard attributes & 0x0000_ffff_ffff_fff8 == 0,
                      data[(offset + 128)..<(offset + entrySize)].allSatisfy({ $0 == 0 })
                else { return nil }
            }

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

    // MARK: - Shared geometry, array and agreement checks

    private static let zeroGUID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    /// Supported layout is deliberately narrower than all possible UEFI layouts.
    /// Reserve at least 16 KiB at each end and never infer an arbitrary write offset.
    private struct Layout {
        let byteCount: Int
        let backupEntriesLBA: UInt64

        init?(_ header: GPTHeader, primary: Bool, sectors: UInt64) {
            guard header.hasSupportedFormat,
                  sectors >= 68, sectors <= UInt64(Int64.max / 512) else { return nil }
            byteCount = Int(header.numberOfEntries) * Int(header.entrySizeBytes)
            let tableSectors = UInt64((byteCount + 511) / 512)
            let reserved = max(32, tableSectors)
            guard sectors >= 4 + 2 * reserved else { return nil }
            backupEntriesLBA = sectors - 1 - tableSectors
            guard header.currentLBA == (primary ? 1 : sectors - 1),
                  header.backupLBA == (primary ? sectors - 1 : 1),
                  header.partitionEntriesLBA == (primary ? 2 : backupEntriesLBA),
                  header.firstUsableLBA >= 2 + reserved,
                  header.firstUsableLBA <= header.lastUsableLBA,
                  header.lastUsableLBA < sectors - 1 - reserved else { return nil }
        }
    }

    private static func layout(_ header: GPTHeader?, sector: Data, primary: Bool, sectors: UInt64) -> Layout? {
        guard sector.count >= 512, let header,
              sector.dropFirst(20).prefix(4).allSatisfy({ $0 == 0 }),
              sector.dropFirst(92).prefix(420).allSatisfy({ $0 == 0 }) else { return nil }
        return Layout(header, primary: primary, sectors: sectors)
    }

    private static func validatedEntries(_ data: Data?, for header: GPTHeader?) -> [GPTPartitionEntry]? {
        guard let header, let data, header.hasSupportedFormat else { return nil }
        let count = Int(header.numberOfEntries)
        let size = Int(header.entrySizeBytes)
        guard data.count == count * size, calculateCRC32(data) == header.entriesCRC,
              let entries = decodeEntries(data, count: count, entrySize: size, strict: true)
        else { return nil }
        var unique = Set<UUID>()
        var nextLBA = header.firstUsableLBA
        for entry in entries.sorted(by: { $0.startingLBA < $1.startingLBA }) {
            guard entry.uniqueGUID != zeroGUID, unique.insert(entry.uniqueGUID).inserted,
                  entry.startingLBA >= nextLBA, entry.startingLBA <= entry.endingLBA,
                  entry.endingLBA <= header.lastUsableLBA else { return nil }
            nextLBA = entry.endingLBA + 1
        }
        return entries
    }

    private static func protectiveMBR(_ data: Data, sectors: UInt64) -> MBRStatus {
        let status = inspectMBR(data)
        guard status == .validProtective else { return status }
        let mbr = Data(data.prefix(512))
        let length = UInt32(clamping: sectors > 0 ? sectors - 1 : 0)
        let encodedLength = withUnsafeBytes(of: length.littleEndian, Array.init)
        for offset in stride(from: 446, through: 494, by: 16) {
            if mbr[offset + 4] == 0xEE {
                guard mbr[offset] == 0, mbr[(offset + 8)..<(offset + 12)].elementsEqual([1, 0, 0, 0]),
                      mbr[(offset + 12)..<(offset + 16)].elementsEqual(encodedLength)
                else { return .corrupted }
            } else if mbr[offset..<(offset + 16)].contains(where: { $0 != 0 }) {
                return .corrupted
            }
        }
        return status
    }

    /// Both headers are tested against the supplied table. An omitted MBR leaves
    /// repairability unconfirmed. Only a file review can authorize repair.
    public static func analyze(
        primarySector: Data,
        backupSector: Data,
        entriesData: Data,
        diskSectorCount: UInt64,
        mbrSector: Data? = nil
    ) -> GPTAnalysis {
        analyze(primarySector: primarySector, backupSector: backupSector,
                primaryEntries: entriesData, backupEntries: entriesData,
                diskSectorCount: diskSectorCount, mbrSector: mbrSector)
    }

    /// Compare detached copies without granting authority to repair a file.
    static func analyze(
        primarySector: Data, backupSector: Data,
        primaryEntries: Data, backupEntries: Data,
        diskSectorCount: UInt64, mbrSector: Data? = nil
    ) -> GPTAnalysis {
        inspect(primarySector, backupSector, mbr: mbrSector, sectors: diskSectorCount, identity: nil) { lba, count in
            let bytes = lba == 2 ? primaryEntries : backupEntries
            guard bytes.count >= count else { return nil }
            return bytes.prefix(count)
        }
    }

    private static func inspect(
        _ primary: Data, _ backup: Data, mbr: Data?, sectors: UInt64, identity: ImageIdentity?,
        readTable: (UInt64, Int) throws -> Data?
    ) rethrows -> GPTAnalysis {
        let mbrStatus = mbr.map { protectiveMBR($0, sectors: sectors) } ?? .notExamined
        let p = checksummedHeader(primary)
        let b = checksummedHeader(backup)
        let primaryLayout = layout(p, sector: primary, primary: true, sectors: sectors)
        let backupLayout = layout(b, sector: backup, primary: false, sectors: sectors)
        // Even a missing header has a potential destination table. Review those bytes as well.
        let primaryBytes = try (primaryLayout ?? backupLayout).flatMap { try readTable(2, $0.byteCount) }
        let backupBytes = try (backupLayout ?? primaryLayout).flatMap { try readTable($0.backupEntriesLBA, $0.byteCount) }
        let primaryEntries = validatedEntries(primaryBytes, for: primaryLayout == nil ? nil : p)
        let backupEntries = validatedEntries(backupBytes, for: backupLayout == nil ? nil : b)
        let primaryValid = primaryEntries != nil
        let backupValid = backupEntries != nil

        // A checksum-valid header with an unsupported layout or conflicting intent is
        // ambiguous, even if its own table is damaged and the other copy validates.
        var compatible = primary.count >= 512 && backup.count >= 512 &&
            (p == nil || primaryLayout != nil) && (b == nil || backupLayout != nil)
        if let p, let b {
            compatible = compatible && p.diskGUID == b.diskGUID &&
                p.firstUsableLBA == b.firstUsableLBA && p.lastUsableLBA == b.lastUsableLBA &&
                p.numberOfEntries == b.numberOfEntries && p.entrySizeBytes == b.entrySizeBytes &&
                p.entriesCRC == b.entriesCRC
        }
        let sameTables = primaryBytes == backupBytes
        let synchronized = primaryValid && backupValid && compatible && sameTables
        let conflicting = primaryValid && backupValid && !synchronized
        let damagedBytes = primaryValid ? backupBytes : primaryBytes
        let damagedHeader = primaryValid ? b : p
        // Without an intact opposing header, a different non-empty table may be an
        // independent copy. Require matching bytes or a blank destination in that case.
        // A missing or short read is not evidence of a checksum mismatch.
        let safeDestination = damagedBytes.map { bytes in
            if sameTables || bytes.allSatisfy({ $0 == 0 }) { return true }
            guard let damagedHeader else { return false }
            return calculateCRC32(bytes) != damagedHeader.entriesCRC
        } ?? false
        var result = GPTAnalysis(
            primaryValid: primaryValid, backupValid: backupValid,
            primaryHeader: primaryLayout == nil ? nil : p, backupHeader: backupLayout == nil ? nil : b,
            entries: conflicting ? [] : (primaryEntries ?? backupEntries ?? []), mbrStatus: mbrStatus,
            isRepairable: primaryValid != backupValid && compatible && safeDestination && mbrStatus == .validProtective,
            isSynchronized: synchronized
        )
        if let identity, let mbr {
            result.review = ImageReview(identity: identity, mbr: mbr, primary: primary, backup: backup,
                                        primaryBytes: primaryBytes, backupBytes: backupBytes)
        }
        return result
    }

    /// Returns an empty buffer if the source cannot describe a supported image layout.
    public static func rebuildPrimaryHeader(from backup: GPTHeader, diskSectorCount: UInt64) -> Data {
        rebuild(from: backup, primary: true, sectors: diskSectorCount)
    }

    /// Returns an empty buffer if the source cannot describe a supported image layout.
    public static func rebuildBackupHeader(from primary: GPTHeader, diskSectorCount: UInt64) -> Data {
        rebuild(from: primary, primary: false, sectors: diskSectorCount)
    }

    private static func rebuild(from source: GPTHeader, primary: Bool, sectors: UInt64) -> Data {
        guard let layout = Layout(source, primary: !primary, sectors: sectors) else { return Data() }
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<8, with: "EFI PART".utf8)
        func put<T: FixedWidthInteger>(_ value: T, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) {
                header.replaceSubrange(offset..<(offset + $0.count), with: $0)
            }
        }
        put(source.revision, at: 8)
        put(source.headerSize, at: 12)
        put(source.backupLBA, at: 24)
        put(source.currentLBA, at: 32)
        put(source.firstUsableLBA, at: 40)
        put(source.lastUsableLBA, at: 48)
        writeGUID(source.diskGUID, to: &header, at: 56)
        put(primary ? 2 : layout.backupEntriesLBA, at: 72)
        put(source.numberOfEntries, at: 80)
        put(source.entrySizeBytes, at: 84)
        put(source.entriesCRC, at: 88)
        put(calculateCRC32(header.prefix(92)), at: 16)
        return header
    }

    // MARK: - Mixed-Endian GUID Helpers

    private static func parseGUID(_ data: Data) -> UUID {
        guard data.count >= 16 else { return zeroGUID }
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

    // MARK: - File identity and bounded image I/O

    fileprivate struct ImageIdentity: Sendable, Equatable {
        let fileStamp: RecoveryFileStamp
        var size: off_t { fileStamp.size }

        init(_ info: stat) throws {
            guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_nlink == 1 else {
                throw PartitionDoctorError.unsafeImage
            }
            fileStamp = RecoveryFileStamp(info)
        }
    }

    /// Hold exact metadata bytes, including a damaged destination, across a review.
    /// Payload sectors are never read or retained. Their changes rely on the file stamp.
    fileprivate struct ImageReview: Sendable, Equatable {
        let identity: ImageIdentity
        let mbr: Data
        let primary: Data
        let backup: Data
        let primaryBytes: Data?
        let backupBytes: Data?
    }

    private static func identity(of fd: Int32) throws -> ImageIdentity {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw PartitionDoctorError.ioError(errno) }
        return try ImageIdentity(info)
    }

    // Reject linked or special files before opening, then verify the opened descriptor.
    // Walking from root prevents following any user-selected directory symlink.
    private static func withNamedImage<T>(
        _ url: URL, _ body: (Int32, String, ImageIdentity) throws -> T
    ) throws -> T {
        guard let image = RecoveryPath.image(url) else { throw PartitionDoctorError.unsafeImage }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var parent = open("/", flags)
        guard parent >= 0 else { throw PartitionDoctorError.ioError(errno) }
        defer { close(parent) }
        for part in image.parent {
            let next = openat(parent, part, flags)
            guard next >= 0 else { throw PartitionDoctorError.unsafeImage }
            close(parent)
            parent = next
        }
        var info = stat()
        guard fstatat(parent, image.name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw PartitionDoctorError.ioError(errno)
        }
        return try body(parent, image.name, ImageIdentity(info))
    }

    private static func withImage<T>(_ url: URL, mode: Int32, _ body: (Int32) throws -> T) throws -> T {
        try withNamedImage(url) { parent, name, named in
            let fd = openat(parent, name, mode | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw PartitionDoctorError.ioError(errno) }
            defer { close(fd) }
            guard try identity(of: fd) == named else { throw PartitionDoctorError.staleAnalysis }
            return try body(fd)
        }
    }

    private static func checkIdentity(_ expected: ImageIdentity, fd: Int32, url: URL?) throws {
        if let url {
            let named = try withNamedImage(url) { _, _, current in current }
            guard named == expected else { throw PartitionDoctorError.staleAnalysis }
        }
        guard try identity(of: fd) == expected else { throw PartitionDoctorError.staleAnalysis }
    }

    private static func readBytes(_ fd: Int32, lba: UInt64, count: Int = 512) throws -> Data {
        // All callers use a validated Layout or a fixed sector in a size-checked file.
        var data = Data(count: count)
        let read = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, off_t(lba * 512)) }
        guard read >= 0 else { throw PartitionDoctorError.ioError(errno) }
        guard read == count else { throw PartitionDoctorError.bufferTooSmall }
        return data
    }

    private static func inspectImage(_ fd: Int32, sectors: UInt64?, url: URL?) throws -> GPTAnalysis {
        let stamp = try identity(of: fd)
        guard stamp.fileStamp.hasGPTGeometry else { throw PartitionDoctorError.invalidGeometry }
        let actualSectors = UInt64(stamp.size / 512)
        guard sectors == nil || sectors == actualSectors else { throw PartitionDoctorError.invalidGeometry }
        let mbr = try readBytes(fd, lba: 0)
        let primary = try readBytes(fd, lba: 1)
        let backup = try readBytes(fd, lba: actualSectors - 1)
        // A container footer can occupy the apparent backup GPT sector.
        guard FlatImageAdmission.permits(first: mbr, last: backup) else { throw PartitionDoctorError.unsafeImage }
        let result = try inspect(primary, backup, mbr: mbr, sectors: actualSectors, identity: stamp) {
            try readBytes(fd, lba: $0, count: $1)
        }
        try checkIdentity(stamp, fd: fd, url: url)
        return result
    }

    public static func analyze(fd: Int32, diskSectorCount: UInt64) throws -> GPTAnalysis {
        try inspectImage(fd, sectors: diskSectorCount, url: nil)
    }

    public static func analyze(fileURL: URL) throws -> GPTAnalysis {
        try withImage(fileURL, mode: O_RDONLY) { fd in
            guard flock(fd, LOCK_SH | LOCK_NB) == 0 else { throw PartitionDoctorError.ioError(errno) }
            return try inspectImage(fd, sectors: nil, url: fileURL)
        }
    }

    // MARK: - In-place repair of one damaged copy

    /// Use an unlocked, dedicated regular-image descriptor. The caller retains ownership.
    public static func repairPrimaryFromBackup(fd: Int32, diskSectorCount: UInt64) throws {
        _ = try repair(fd, sectors: diskSectorCount, url: nil, expected: nil, primary: true)
    }

    /// Use an unlocked, dedicated regular-image descriptor. The caller retains ownership.
    public static func repairBackupFromPrimary(fd: Int32, diskSectorCount: UInt64) throws {
        _ = try repair(fd, sectors: diskSectorCount, url: nil, expected: nil, primary: false)
    }

    /// Convenience for a fresh review. Interactive callers should pass the analysis shown to the user.
    public static func repair(fileURL: URL) throws -> GPTAnalysis {
        try repair(fileURL: fileURL, expected: analyze(fileURL: fileURL))
    }

    /// Re-read and compare the reviewed metadata under an exclusive advisory lock.
    /// In-place repair is not transactional. Keep a separate, unmodified copy of the image.
    public static func repair(fileURL: URL, expected: GPTAnalysis) throws -> GPTAnalysis {
        guard expected.review != nil else { throw PartitionDoctorError.staleAnalysis }
        guard expected.isRepairable else { throw PartitionDoctorError.notRepairable }
        return try withImage(fileURL, mode: O_RDWR) {
            try repair($0, sectors: nil, url: fileURL, expected: expected, primary: nil)
        }
    }

    private static func repair(
        _ fd: Int32, sectors: UInt64?, url: URL?, expected: GPTAnalysis?, primary requested: Bool?
    ) throws -> GPTAnalysis {
        let stamp = try identity(of: fd)
        if let expected, stamp != expected.review?.identity { throw PartitionDoctorError.staleAnalysis }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw PartitionDoctorError.ioError(errno) }
        defer { _ = flock(fd, LOCK_UN) }
        let current = try inspectImage(fd, sectors: sectors, url: url)
        guard let review = current.review, expected == nil || expected == current else {
            throw PartitionDoctorError.staleAnalysis
        }
        let primary = requested ?? !current.primaryValid
        guard let source = primary ? current.backupHeader : current.primaryHeader,
              let entries = primary ? review.backupBytes : review.primaryBytes else {
            throw PartitionDoctorError.invalidSignature
        }
        guard calculateCRC32(entries) == source.entriesCRC else { throw PartitionDoctorError.invalidCRC }
        guard current.isRepairable, primary != current.primaryValid else { throw PartitionDoctorError.notRepairable }
        let count = UInt64(review.identity.size / 512)
        let headerBytes = rebuild(from: source, primary: primary, sectors: count)
        guard let target = parseGPTHeader(headerBytes, expectedLBA: source.backupLBA),
              Layout(target, primary: primary, sectors: count) != nil else { throw PartitionDoctorError.invalidGeometry }
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, flags & O_ACCMODE == O_RDWR, flags & O_APPEND == 0 else {
            throw PartitionDoctorError.unsafeImage
        }
        try checkIdentity(review.identity, fd: fd, url: url)
        func write(_ bytes: Data, at lba: UInt64) throws {
            let n = bytes.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, off_t(lba * 512)) }
            guard n == bytes.count else { throw PartitionDoctorError.repairUncertain }
        }

        do {
            // Preserve already-correct bytes. If both need repair, write the table before the header.
            if entries != (primary ? review.primaryBytes : review.backupBytes) {
                try write(entries, at: target.partitionEntriesLBA)
            }
            if headerBytes != (primary ? review.primary : review.backup) {
                try write(headerBytes, at: target.currentLBA)
            }
            guard fsync(fd) == 0 else { throw PartitionDoctorError.repairUncertain }
            let result = try inspectImage(fd, sectors: count, url: url)
            guard result.isSynchronized, let verified = result.review,
                  verified.mbr == review.mbr,
                  verified.primary == (primary ? headerBytes : review.primary),
                  verified.backup == (primary ? review.backup : headerBytes),
                  verified.primaryBytes == entries, verified.backupBytes == entries else {
                throw PartitionDoctorError.repairUncertain
            }
            return result
        } catch {
            // A partial write, sync failure, changed path or failed read-back is never success.
            throw PartitionDoctorError.repairUncertain
        }
    }
}
