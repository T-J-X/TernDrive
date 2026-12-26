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
        public let totalBytes: UInt64
        public let sectorSize: UInt32
        public let isElToritoBootable: Bool
        public let hasEFIBootImage: Bool
        public let hasBIOSBootImage: Bool
        public let efiBootCatalogLBA: UInt32?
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

    /// Inspects an opened ISO file descriptor.
    public static func inspect(fd: Int32) throws -> ISOInspection {
        var statBuf = stat()
        guard fstat(fd, &statBuf) == 0 else { throw ISOParserError.readFailed }
        let fileSize = UInt64(statBuf.st_size)
        // ISO requires at least 16 system sectors (32 KiB) + 1 Volume Descriptor (2 KiB)
        guard fileSize >= 34_816 else { throw ISOParserError.fileTooSmall }

        // System Area inspection (Sector 0, LBA 0, 512 bytes):
        // Check for MBR signature (0x55AA) and inspect partition table entries at offsets 446, 462, 478, 494.
        var mbrBuffer = [UInt8](repeating: 0, count: 512)
        var isIsohybridDetected = false
        if pread(fd, &mbrBuffer, 512, 0) == 512 {
            if mbrBuffer[510] == 0x55 && mbrBuffer[511] == 0xAA {
                let partitionOffsets = [446, 462, 478, 494]
                for pOffset in partitionOffsets {
                    let bootIndicator = mbrBuffer[pOffset]
                    let pType = mbrBuffer[pOffset + 4]
                    let sectorCountLE = UInt32(mbrBuffer[pOffset + 12]) | (UInt32(mbrBuffer[pOffset + 13]) << 8) |
                                        (UInt32(mbrBuffer[pOffset + 14]) << 16) | (UInt32(mbrBuffer[pOffset + 15]) << 24)
                    if bootIndicator == 0x80 || pType == 0x83 || pType == 0xEF || (pType != 0x00 && sectorCountLE > 0) {
                        isIsohybridDetected = true
                        break
                    }
                }
            }
        }

        let sectorSize: UInt32 = 2048
        var currentSector: UInt32 = 16 // Volume descriptors start at Sector 16 (0x8000)

        var volumeID = ""
        var systemID = ""
        var publisherID = ""
        var applicationID = ""
        var reportedVolumeBytes: UInt64 = 0
        var hasPVD = false

        var jolietVolumeID: String? = nil

        var isElTorito = false
        var bootCatalogLBA: UInt32? = nil

        var sectorBuffer = [UInt8](repeating: 0, count: Int(sectorSize))

        // Walk volume descriptors until Volume Descriptor Set Terminator (type 255)
        while currentSector < 64 {
            let offset = off_t(UInt64(currentSector) * UInt64(sectorSize))
            guard pread(fd, &sectorBuffer, Int(sectorSize), offset) == Int(sectorSize) else {
                break
            }

            let typeCode = sectorBuffer[0]
            let identifier = String(decoding: sectorBuffer[1..<6], as: UTF8.self)

            if typeCode == 255 || identifier != "CD001" {
                // Terminator or non-standard descriptor reached
                if typeCode == 255 { break }
                currentSector += 1
                continue
            }

            if typeCode == 1 {
                // Primary Volume Descriptor
                hasPVD = true
                systemID = readPaddedString(sectorBuffer[8..<40])
                volumeID = readPaddedString(sectorBuffer[40..<72])

                let blockCountLE = UInt32(sectorBuffer[80]) | (UInt32(sectorBuffer[81]) << 8) |
                                   (UInt32(sectorBuffer[82]) << 16) | (UInt32(sectorBuffer[83]) << 24)
                let blockSizeLE = UInt16(sectorBuffer[128]) | (UInt16(sectorBuffer[129]) << 8)

                if blockCountLE > 0 && blockSizeLE > 0 {
                    reportedVolumeBytes = UInt64(blockCountLE) * UInt64(blockSizeLE)
                }

                publisherID = readPaddedString(sectorBuffer[318..<446])
                applicationID = readPaddedString(sectorBuffer[574..<702])
            } else if typeCode == 2 {
                // Supplementary Volume Descriptor (SVD / Joliet)
                // Check escape sequences at bytes 88..91 (e.g. %/@, %/C, %/E for Joliet levels 1, 2, 3)
                let esc0 = sectorBuffer[88]
                let esc1 = sectorBuffer[89]
                let esc2 = sectorBuffer[90]
                let isJolietEscape = (esc0 == 0x25 && esc1 == 0x2F && (esc2 == 0x40 || esc2 == 0x43 || esc2 == 0x45))

                // Extract Joliet Unicode volume identifier from bytes 40..<72 (decoding UTF-16BE / UCS-2)
                if isJolietEscape || (esc0 == 0 && esc1 == 0) {
                    if let decoded = decodeUTF16BE(sectorBuffer[40..<72]) {
                        var trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                        while trimmed.hasSuffix("\0") {
                            trimmed.removeLast()
                        }
                        trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            jolietVolumeID = trimmed
                        }
                    }
                }
            } else if typeCode == 0 {
                // Boot Record Descriptor
                let bootSysID = readPaddedString(sectorBuffer[7..<39])
                if bootSysID.hasPrefix("EL TORITO SPECIFICATION") {
                    isElTorito = true
                    let catalogPointer = UInt32(sectorBuffer[71]) | (UInt32(sectorBuffer[72]) << 8) |
                                         (UInt32(sectorBuffer[73]) << 16) | (UInt32(sectorBuffer[74]) << 24)
                    if catalogPointer > 0 {
                        bootCatalogLBA = catalogPointer
                    }
                }
            }

            currentSector += 1
        }

        guard hasPVD else {
            throw ISOParserError.missingPrimaryVolumeDescriptor
        }

        // If Joliet volume identifier is present and non-empty, use it to enhance volumeIdentifier if PVD was ASCII/truncated
        if let joliet = jolietVolumeID, !joliet.isEmpty {
            if volumeID.isEmpty || volumeID.count <= 32 {
                volumeID = joliet
            }
        }

        var hasEFI = false
        var hasBIOS = false
        var bootEntries: [BootCatalogEntry] = []

        // Parse El Torito Boot Catalog if present
        if let catalogLBA = bootCatalogLBA {
            let catOffset = off_t(UInt64(catalogLBA) * UInt64(sectorSize))
            var catalogBuffer = [UInt8](repeating: 0, count: Int(sectorSize))
            if pread(fd, &catalogBuffer, Int(sectorSize), catOffset) == Int(sectorSize) {
                // Validation Entry (First 32 bytes)
                // Header ID 0x01, Key 0x55, 0xAA at 30..31
                if catalogBuffer[0] == 0x01 && catalogBuffer[30] == 0x55 && catalogBuffer[31] == 0xAA {
                    let defaultPlatform = catalogBuffer[1]

                    // Initial Default Boot Entry (Bytes 32..63)
                    let initialBootIndicator = catalogBuffer[32]
                    let isInitialBootable = (initialBootIndicator == 0x88)
                    let initialSectorCount = UInt16(catalogBuffer[38]) | (UInt16(catalogBuffer[39]) << 8)
                    let initialLoadLBA = UInt32(catalogBuffer[40]) | (UInt32(catalogBuffer[41]) << 8) |
                                         (UInt32(catalogBuffer[42]) << 16) | (UInt32(catalogBuffer[43]) << 24)

                    if isInitialBootable {
                        if defaultPlatform == 0xEF {
                            hasEFI = true
                        } else {
                            hasBIOS = true
                        }
                    }

                    bootEntries.append(BootCatalogEntry(
                        platformID: defaultPlatform,
                        isBootable: isInitialBootable,
                        loadLBA: initialLoadLBA,
                        sectorCount: initialSectorCount
                    ))

                    // Section Headers and Section Entries (Bytes 64 onwards)
                    var currentSectionPlatform: UInt8 = defaultPlatform
                    var entryOffset = 64
                    while entryOffset + 32 <= catalogBuffer.count {
                        let headerIndicator = catalogBuffer[entryOffset]
                        if headerIndicator == 0x90 || headerIndicator == 0x91 {
                            // Section Header: Platform ID at offset + 1
                            currentSectionPlatform = catalogBuffer[entryOffset + 1]
                            if currentSectionPlatform == 0xEF {
                                hasEFI = true
                            } else if currentSectionPlatform == 0x00 {
                                hasBIOS = true
                            }
                            entryOffset += 32
                            continue
                        }

                        // Check if entry is zero-padded end of catalog
                        if catalogBuffer[entryOffset..<(entryOffset + 32)].allSatisfy({ $0 == 0 }) {
                            break
                        }

                        // Section Entry (Bytes 0..31 of entry):
                        let bootIndicator = catalogBuffer[entryOffset]
                        let isBootable = (bootIndicator == 0x88)
                        let sectorCount = UInt16(catalogBuffer[entryOffset + 6]) | (UInt16(catalogBuffer[entryOffset + 7]) << 8)
                        let loadLBA = UInt32(catalogBuffer[entryOffset + 8]) | (UInt32(catalogBuffer[entryOffset + 9]) << 8) |
                                      (UInt32(catalogBuffer[entryOffset + 10]) << 16) | (UInt32(catalogBuffer[entryOffset + 11]) << 24)

                        let entryPlatform = (currentSectionPlatform != 0) ? currentSectionPlatform : catalogBuffer[entryOffset + 1]
                        if isBootable {
                            if entryPlatform == 0xEF {
                                hasEFI = true
                            } else if entryPlatform == 0x00 {
                                hasBIOS = true
                            }
                        }

                        bootEntries.append(BootCatalogEntry(
                            platformID: entryPlatform,
                            isBootable: isBootable,
                            loadLBA: loadLBA,
                            sectorCount: sectorCount
                        ))

                        entryOffset += 32
                    }
                }
            }
        }

        return ISOInspection(
            volumeIdentifier: volumeID,
            systemIdentifier: systemID,
            publisherIdentifier: publisherID,
            applicationIdentifier: applicationID,
            totalBytes: reportedVolumeBytes > 0 ? reportedVolumeBytes : fileSize,
            sectorSize: sectorSize,
            isElToritoBootable: isElTorito,
            hasEFIBootImage: hasEFI,
            hasBIOSBootImage: hasBIOS,
            efiBootCatalogLBA: bootCatalogLBA,
            isIsohybrid: isIsohybridDetected,
            jolietVolumeIdentifier: jolietVolumeID,
            bootEntries: bootEntries
        )
    }

    /// Inspects an ISO file at a specified URL.
    public static func inspect(fileURL: URL) throws -> ISOInspection {
        let fd = open(fileURL.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw ISOParserError.readFailed }
        defer { close(fd) }
        return try inspect(fd: fd)
    }

    private static func readPaddedString<T: Collection>(_ slice: T) -> String where T.Element == UInt8 {
        var str = String(decoding: slice, as: UTF8.self)
        str = str.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip trailing null characters if present
        while str.hasSuffix("\0") {
            str.removeLast()
        }
        return str.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeUTF16BE<T: Collection>(_ slice: T) -> String? where T.Element == UInt8 {
        let array = Array(slice)
        guard array.count >= 2 else { return nil }
        let data = Data(array)
        if let decoded = String(data: data, encoding: .utf16BigEndian) {
            return decoded
        }
        var codeUnits: [UInt16] = []
        for i in stride(from: 0, to: array.count - 1, by: 2) {
            codeUnits.append((UInt16(array[i]) << 8) | UInt16(array[i + 1]))
        }
        return String(utf16CodeUnits: codeUnits, count: codeUnits.count)
    }
}
