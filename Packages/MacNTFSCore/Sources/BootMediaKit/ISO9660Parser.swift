#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation

/// Pure Swift clean-room ISO 9660 (ECMA-119) and El Torito Bootable CD/DVD specification parser.
/// Analyzes ISO volume descriptors, Joliet unicode extensions, and El Torito multi-platform boot catalogs
/// without requiring external sub-processes (such as 7zz, isoinfo, or xorriso).
///
/// Attribution & References:
/// - ECMA-119: Volume and File Structure of CDROM for Information Interchange
/// - "El Torito" Bootable CD-ROM Format Specification Version 1.0 (Phoenix Technologies & IBM)
/// - UEFI Specification 2.10 (Section 13.3.2: ISO-9660 / El Torito Media)
public enum ISO9660Parser {

    public enum ISOParserError: Error, Sendable, Equatable {
        case fileTooSmall
        case invalidSystemArea
        case missingPrimaryVolumeDescriptor
        case invalidDescriptorSignature
        case readFailed
    }

    public struct BootCatalogEntry: Sendable, Equatable {
        public let platformID: UInt8
        public let isBootable: Bool
        public let loadLBA: UInt32
        public let sectorCount: UInt16

        public init(platformID: UInt8, isBootable: Bool, loadLBA: UInt32, sectorCount: UInt16) {
            self.platformID = platformID
            self.isBootable = isBootable
            self.loadLBA = loadLBA
            self.sectorCount = sectorCount
        }
    }

    public struct ISOInspection: Sendable, Equatable {
        public let volumeIdentifier: String
        public let systemIdentifier: String
        public let publisherIdentifier: String
        public let applicationIdentifier: String
        /// Observed file length, including any appended partitions beyond the ISO volume.
        public let totalBytes: UInt64
        public let sectorSize: UInt32
        /// Indicates a structurally admissible boot entry, without testing boot loader bytes.
        public let isElToritoBootable: Bool
        public let hasEFIBootImage: Bool
        public let hasBIOSBootImage: Bool
        public let efiBootCatalogLBA: UInt32?
        /// A bounded MBR partition table is present. This says nothing about the OS.
        public let isIsohybrid: Bool
        public let jolietVolumeIdentifier: String?
        public let bootEntries: [BootCatalogEntry]

        public init(
            volumeIdentifier: String,
            systemIdentifier: String,
            publisherIdentifier: String,
            applicationIdentifier: String,
            totalBytes: UInt64,
            sectorSize: UInt32,
            isElToritoBootable: Bool,
            hasEFIBootImage: Bool,
            hasBIOSBootImage: Bool,
            efiBootCatalogLBA: UInt32?,
            isIsohybrid: Bool = false,
            jolietVolumeIdentifier: String? = nil,
            bootEntries: [BootCatalogEntry] = []
        ) {
            self.volumeIdentifier = volumeIdentifier
            self.systemIdentifier = systemIdentifier
            self.publisherIdentifier = publisherIdentifier
            self.applicationIdentifier = applicationIdentifier
            self.totalBytes = totalBytes
            self.sectorSize = sectorSize
            self.isElToritoBootable = isElToritoBootable
            self.hasEFIBootImage = hasEFIBootImage
            self.hasBIOSBootImage = hasBIOSBootImage
            self.efiBootCatalogLBA = efiBootCatalogLBA
            self.isIsohybrid = isIsohybrid
            self.jolietVolumeIdentifier = jolietVolumeIdentifier
            self.bootEntries = bootEntries
        }
    }

    private static let sectorBytes: UInt64 = 2048

    /// Advisory descriptor inspection only. Neither a boot catalog nor an MBR
    /// establishes the payload's architecture, operating system or bootability on a USB target.
    public static func inspect(fileURL: URL) throws -> ISOInspection {
        let path = fileURL.path
        var before = stat()
        guard fileURL.isFileURL, (fileURL.host ?? "").isEmpty || fileURL.host == "localhost",
              !path.utf8.contains(0), lstat(path, &before) == 0, before.st_mode & S_IFMT == S_IFREG else {
            throw ISOParserError.readFailed
        }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ISOParserError.readFailed }
        defer { close(fd) }
        var observed = stat()
        guard fstat(fd, &observed) == 0, unchanged(before, observed) else { throw ISOParserError.readFailed }
        let result = try inspect(fd: fd)
        guard lstat(path, &observed) == 0, unchanged(before, observed) else { throw ISOParserError.readFailed }
        return result
    }

    /// Reads at most the system-area header, 48 volume descriptors and one
    /// catalog sector. The caller keeps ownership of the descriptor and its offset.
    public static func inspect(fd: Int32) throws -> ISOInspection {
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG else { throw ISOParserError.readFailed }
        guard before.st_size >= 17 * 2048 else { throw ISOParserError.fileTooSmall }
        let fileBytes = UInt64(before.st_size)
        let systemArea = try sector(0, fd: fd)
        var primary: [UInt8]?
        var joliet: String?
        var catalogLBA: UInt32?
        var terminator: UInt32?

        // ECMA-119 requires a contiguous descriptor set beginning at sector 16.
        for index in UInt32(16)..<64 {
            guard UInt64(index + 1) * sectorBytes <= fileBytes else { break }
            let bytes = try sector(index, fd: fd)
            guard bytes[1..<6].elementsEqual("CD001".utf8) else {
                throw primary == nil ? ISOParserError.missingPrimaryVolumeDescriptor : .invalidDescriptorSignature
            }
            if bytes[0] == 255 {
                guard bytes[6] == 1 else { throw ISOParserError.invalidDescriptorSignature }
                terminator = index
                break
            }
            switch bytes[0] {
            case 1:
                guard bytes[6] == 1, primary == nil || primary == bytes else {
                    throw ISOParserError.invalidDescriptorSignature
                }
                primary = bytes
            case 2 where bytes[6] == 1 && bytes[88] == 0x25 && bytes[89] == 0x2f &&
                    [0x40, 0x43, 0x45].contains(bytes[90]):
                if let label = String(data: Data(bytes[40..<72]), encoding: .utf16BigEndian) {
                    let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
                    if !trimmed.isEmpty { joliet = trimmed }
                }
            case 0 where index == 17 && bytes[6] == 1:
                // El Torito figure 7. A longer identifier sharing this prefix is unrelated.
                let name = "EL TORITO SPECIFICATION".utf8
                if bytes[7..<(7 + name.count)].elementsEqual(name),
                   bytes[(7 + name.count)..<71].allSatisfy({ $0 == 0 }) {
                    catalogLBA = little32(bytes, 71)
                }
            default:
                continue
            }
        }
        guard let primary else { throw ISOParserError.missingPrimaryVolumeDescriptor }
        guard let terminator else { throw ISOParserError.invalidDescriptorSignature }
        let layout = try volumeLayout(primary, through: terminator, fileBytes: fileBytes)
        var entries: [BootCatalogEntry] = []
        if let lba = catalogLBA, lba > terminator {
            let start = UInt64(lba) * sectorBytes
            if start + sectorBytes <= layout.volumeBytes, !layout.root.contains(start) {
                entries = parseCatalog(try sector(lba, fd: fd), at: start, layout: layout, fileBytes: fileBytes)
            }
        }
        var after = stat()
        guard fstat(fd, &after) == 0, unchanged(before, after) else { throw ISOParserError.readFailed }
        let efi = entries.contains { $0.isBootable && $0.platformID == 0xef }
        let bios = entries.contains { $0.isBootable && $0.platformID == 0 }
        return ISOInspection(
            volumeIdentifier: joliet ?? readPaddedString(primary[40..<72]),
            systemIdentifier: readPaddedString(primary[8..<40]),
            publisherIdentifier: readPaddedString(primary[318..<446]),
            applicationIdentifier: readPaddedString(primary[574..<702]),
            totalBytes: fileBytes,
            sectorSize: UInt32(sectorBytes),
            isElToritoBootable: entries.contains(where: \.isBootable),
            hasEFIBootImage: efi, hasBIOSBootImage: bios, efiBootCatalogLBA: efi ? catalogLBA : nil,
            isIsohybrid: hasHybridLayout(systemArea, fileBytes: fileBytes),
            jolietVolumeIdentifier: joliet, bootEntries: entries
        )
    }

    private struct Layout {
        let volumeBytes: UInt64
        let descriptorsEnd: UInt64
        let root: Range<UInt64>
    }

    /// ECMA-119 stores two copies of these fields, least-significant byte
    /// first then most-significant byte first. Never infer file size from either.
    private static func volumeLayout(_ bytes: [UInt8], through terminator: UInt32, fileBytes: UInt64) throws -> Layout {
        let block = UInt64(little16(bytes, 128))
        let volumeBytes = UInt64(little32(bytes, 80)) * block
        let descriptorsEnd = UInt64(terminator + 1) * sectorBytes
        guard [512, 1024, 2048].contains(block), little16(bytes, 130).byteSwapped == block,
              little32(bytes, 84).byteSwapped == little32(bytes, 80),
              volumeBytes >= descriptorsEnd, volumeBytes <= fileBytes else {
            throw ISOParserError.invalidDescriptorSignature
        }

        // BP 157 through 190 contain the root directory record. Check its
        // declared extent without traversing any directories or extracting files.
        let extent = little32(bytes, 158)
        let length = little32(bytes, 166)
        let start = UInt64(extent) * block
        let end = start + UInt64(bytes[157]) * block + UInt64(length)
        guard bytes[156] == 34, bytes[181] & 0x82 == 2, bytes[188] == 1, bytes[189] == 0,
              little32(bytes, 162).byteSwapped == extent, little32(bytes, 170).byteSwapped == length,
              start >= descriptorsEnd, start.isMultiple(of: sectorBytes),
              bytes[182] == 0, bytes[183] == 0, length > 0,
              UInt64(length).isMultiple(of: sectorBytes), end <= volumeBytes else { throw ISOParserError.invalidDescriptorSignature }
        return Layout(volumeBytes: volumeBytes, descriptorsEnd: descriptorsEnd, root: start..<end)
    }

    /// A catalog entry is evidence of a possible boot image only when enabled
    /// and in bounds. No file content is read via an untrusted load address.
    private static func parseCatalog(
        _ bytes: [UInt8], at catalogOffset: UInt64, layout: Layout, fileBytes: UInt64
    ) -> [BootCatalogEntry] {
        guard bytes[0] == 1, bytes[2] == 0, bytes[3] == 0, bytes[30] == 0x55, bytes[31] == 0xaa,
              stride(from: 0, to: 32, by: 2).reduce(UInt16(0), { $0 &+ little16(bytes, $1) }) == 0
        else { return [] }

        func entry(at offset: Int, platform: UInt8) -> BootCatalogEntry? {
            let indicator = bytes[offset]
            let media = bytes[offset + 1]
            let count = little16(bytes, offset + 6)
            let loadLBA = little32(bytes, offset + 8)
            guard indicator == 0x88 || indicator == 0, bytes[offset + 5] == 0,
                  media & 0x0f <= 4, media & 0x10 == 0,
                  offset != 32 || media & 0xf0 == 0 else { return nil }
            let start = UInt64(loadLBA) * sectorBytes
            // El Torito load addresses use 2,048-byte sectors but load counts
            // use 512-byte virtual sectors. UEFI 13.3.2.1 gives 0 and 1 a
            // special meaning: the no-emulation image extends to the end of the disc.
            let efi = platform == 0xef
            let end = efi && count <= 1 ? fileBytes : start + UInt64(count) * 512
            let supportedPlatform = platform <= 2 || efi
            let admissible = indicator == 0x88 && supportedPlatform && (!efi || media & 0x0f == 0) &&
                start >= layout.descriptorsEnd && start + 512 <= end && end <= fileBytes &&
                !(start..<end).overlaps(layout.root) &&
                !(start..<end).overlaps(catalogOffset..<(catalogOffset + sectorBytes))
            return BootCatalogEntry(platformID: platform, isBootable: admissible, loadLBA: loadLBA, sectorCount: count)
        }

        guard let initial = entry(at: 32, platform: bytes[1]) else { return [] }
        var entries = [initial]
        var cursor = 64
        // A section is indivisible. Retain the independent default entry but
        // make no claim for a partial, malformed or unsupported section chain.
        while cursor + 32 <= bytes.count {
            let header = bytes[cursor]
            if cursor == 64 && header == 0 { return entries }
            guard header == 0x90 || header == 0x91 else { return [initial] }
            let platform = bytes[cursor + 1]
            let count = Int(little16(bytes, cursor + 2))
            cursor += 32
            guard count > 0, count <= (bytes.count - cursor) / 32 else { return [initial] }
            for _ in 0..<count {
                guard cursor + 32 <= bytes.count, let item = entry(at: cursor, platform: platform) else {
                    return [initial]
                }
                entries.append(item)
                var extensionFollows = bytes[cursor + 1] & 0x20 != 0
                cursor += 32
                while extensionFollows {
                    guard cursor + 32 <= bytes.count, bytes[cursor] == 0x44 else { return [initial] }
                    extensionFollows = bytes[cursor + 1] & 0x20 != 0
                    cursor += 32
                }
            }
            if header == 0x91 { return entries }
        }
        return [initial]
    }

    /// Allow an authored LBA-zero overlay, including active type-zero
    /// isohybrid entries. A type, flag or signature alone identifies nothing.
    private static func hasHybridLayout(_ bytes: [UInt8], fileBytes: UInt64) -> Bool {
        guard bytes[510] == 0x55, bytes[511] == 0xaa else { return false }
        var hasExtent = false
        for offset in stride(from: 446, to: 510, by: 16) {
            let flag = bytes[offset]
            let type = bytes[offset + 4]
            let start = UInt64(little32(bytes, offset + 8))
            let count = UInt64(little32(bytes, offset + 12))
            if flag == 0, type == 0, start == 0, count == 0 { continue }
            guard flag == 0 || flag == 0x80, count > 0, start + count <= fileBytes / 512,
                  type != 0 || (flag == 0x80 && start == 0) else { return false }
            hasExtent = true
        }
        return hasExtent
    }

    private static func sector(_ number: UInt32, fd: Int32) throws -> [UInt8] {
        let offset = off_t(UInt64(number) * sectorBytes)
        var bytes = [UInt8](repeating: 0, count: Int(sectorBytes))
        try bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { throw ISOParserError.readFailed }
            var done = 0
            while done < buffer.count {
                try Task.checkCancellation()
                let n = pread(fd, base.advanced(by: done), buffer.count - done, offset + off_t(done))
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw ISOParserError.readFailed }
                done += n
            }
        }
        return bytes
    }

    private static func unchanged(_ first: stat, _ last: stat) -> Bool {
        guard first.st_dev == last.st_dev, first.st_ino == last.st_ino,
              first.st_mode == last.st_mode, first.st_size == last.st_size else { return false }
        #if os(Linux)
        let a = first.st_mtim, b = last.st_mtim, c = first.st_ctim, d = last.st_ctim
        #else
        let a = first.st_mtimespec, b = last.st_mtimespec, c = first.st_ctimespec, d = last.st_ctimespec
        #endif
        return a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec && c.tv_sec == d.tv_sec && c.tv_nsec == d.tv_nsec
    }

    private static func little16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func little32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(little16(bytes, offset)) | (UInt32(little16(bytes, offset + 2)) << 16)
    }

    private static func readPaddedString(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    }
}
