import DiskDomain
import Foundation

/// Clean-room Swift NTFS record and attribute parser.
/// Operates purely on immutable byte buffers; performs no disk I/O or state modification.
///
/// Attribution and References:
/// - Microsoft NTFS Technical Documentation (MS-FSA / NTFS On-Disk Structures)
/// - Szabolcs Szakacsits and the open-source NTFS-3G contributors
/// - Gary Kessler's File System Forensics (NTFS MFT Analysis)
public enum SwiftNTFSEngine {

    public enum NTFSParseError: Error, Sendable, Equatable {
        case bufferTooSmall
        case invalidMagic
        case tornSectorWrite
        case corruptedAttribute
        case unsupportedAttribute
    }

    /// Windows FILETIME epoch offset: 11,644,473,600 seconds between 1601-01-01 and 1970-01-01.
    private static let windowsEpochOffsetSeconds: Double = 11_644_473_600

    public static func dateFromWindowsFiletime(_ filetime: UInt64) -> Date {
        let seconds = Double(filetime) / 10_000_000.0 - windowsEpochOffsetSeconds
        return Date(timeIntervalSince1970: max(0, seconds))
    }

    // MARK: - Binary Read Helpers

    public static func readU16(_ data: Data, at offset: Int) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        let b0 = UInt16(data[data.startIndex + offset])
        let b1 = UInt16(data[data.startIndex + offset + 1])
        return b0 | (b1 << 8)
    }

    public static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        let low = UInt32(readU16(data, at: offset))
        let high = UInt32(readU16(data, at: offset + 2))
        return low | (high << 16)
    }

    public static func readU64(_ data: Data, at offset: Int) -> UInt64 {
        guard offset + 8 <= data.count else { return 0 }
        let low = UInt64(readU32(data, at: offset))
        let high = UInt64(readU32(data, at: offset + 4))
        return low | (high << 32)
    }

    public static func decodeUTF16LE(_ data: Data) -> String {
        let count = data.count / 2
        var codeUnits = [UInt16]()
        codeUnits.reserveCapacity(count)
        for i in 0..<count {
            let u = UInt16(data[data.startIndex + i * 2]) | (UInt16(data[data.startIndex + i * 2 + 1]) << 8)
            codeUnits.append(u)
        }
        return String(decoding: codeUnits, as: UTF16.self)
    }

    // MARK: - MFT Record Header

    public struct MFTRecordHeader: Sendable, Equatable {
        public let magic: String
        public let updateSequenceOffset: UInt16
        public let updateSequenceCount: UInt16
        public let logFileSequenceNumber: UInt64
        public let sequenceNumber: UInt16
        public let hardLinkCount: UInt16
        public let firstAttributeOffset: UInt16
        public let flags: UInt16
        public let usedBytes: UInt32
        public let allocatedBytes: UInt32
        public let baseRecordReference: UInt64

        public var isInUse: Bool { flags & 0x0001 != 0 }
        public var isDirectory: Bool { flags & 0x0002 != 0 }
    }

    // MARK: - Standard Information ($STANDARD_INFORMATION, 0x10)

    public struct StandardInformation: Sendable, Equatable {
        public let creationTime: Date
        public let modificationTime: Date
        public let mftChangeTime: Date
        public let accessTime: Date
        public let dosPermissions: UInt32
        public let securityID: UInt32?

        public var isReadOnly: Bool { dosPermissions & 0x0001 != 0 }
        public var isHidden: Bool { dosPermissions & 0x0002 != 0 }
        public var isSystem: Bool { dosPermissions & 0x0004 != 0 }
        public var isArchive: Bool { dosPermissions & 0x0020 != 0 }
        public var isCompressed: Bool { dosPermissions & 0x0800 != 0 }
        public var isEncrypted: Bool { dosPermissions & 0x4000 != 0 }
    }

    // MARK: - File Name ($FILE_NAME, 0x30)

    public enum FileNameNamespace: UInt8, Sendable, Equatable {
        case posix = 0
        case win32 = 1
        case dos = 2
        case win32AndDos = 3
        case unknown = 255
    }

    public struct FileNameAttribute: Sendable, Equatable {
        public let parentDirectoryReference: UInt64
        public let creationTime: Date
        public let modificationTime: Date
        public let allocatedSize: UInt64
        public let realSize: UInt64
        public let flags: UInt32
        public let nameNamespace: FileNameNamespace
        public let name: String
    }

    // MARK: - Volume Information ($VOLUME_INFORMATION, 0x70)

    public struct VolumeInformation: Sendable, Equatable {
        public let majorVersion: UInt8
        public let minorVersion: UInt8
        public let flags: UInt16

        public var isDirty: Bool { flags & 0x0001 != 0 }
        public var resizeLogFile: Bool { flags & 0x0002 != 0 }
        public var upgradeOnMount: Bool { flags & 0x0004 != 0 }
        public var mountedOnNT4: Bool { flags & 0x0008 != 0 }
        public var chkdskRan: Bool { flags & 0x8000 != 0 }

        public var volumeHealth: NTFSVolumeHealth {
            if isDirty { return .dirty }
            if majorVersion == 3 && (minorVersion == 0 || minorVersion == 1) {
                return .cleanSupported
            }
            return .unknown
        }
    }

    // MARK: - Data Run ($DATA, 0x80 Non-Resident Extent)

    public struct DataRun: Sendable, Equatable {
        /// Starting cluster on volume (LCN). Nil if this is a sparse run.
        public let startLCN: UInt64?
        /// Number of clusters in this contiguous run.
        public let clusterCount: UInt64

        public var isSparse: Bool { startLCN == nil }
    }

    public struct DataAttribute: Sendable, Equatable {
        public let isNonResident: Bool
        public let name: String?
        public let residentData: Data?
        public let allocatedSize: UInt64?
        public let realSize: UInt64?
        public let initializedSize: UInt64?
        public let runs: [DataRun]?
    }

    // MARK: - Fixup Array Unpack

    /// Applies the Update Sequence Array (fixup array) to repair sector boundaries in the MFT record.
    /// Returns the verified and unpacked 1024-byte record buffer.
    public static func unpackFixups(recordData: Data, sectorSize: Int = 512) throws -> Data {
        guard recordData.count >= 48 else { throw NTFSParseError.bufferTooSmall }
        var buffer = recordData

        let magic = String(decoding: buffer.prefix(4), as: UTF8.self)
        guard magic == "FILE" else { throw NTFSParseError.invalidMagic }

        let usaOffset = Int(readU16(buffer, at: 4))
        let usaCount = Int(readU16(buffer, at: 6))

        guard usaCount >= 1, usaOffset + usaCount * 2 <= buffer.count else {
            throw NTFSParseError.tornSectorWrite
        }

        let updateSequenceNumber = readU16(buffer, at: usaOffset)

        let sectors = buffer.count / sectorSize
        guard usaCount - 1 >= sectors else { throw NTFSParseError.tornSectorWrite }

        for sectorIndex in 0..<sectors {
            let sectorEndOffset = (sectorIndex + 1) * sectorSize - 2
            let sectorUSN = readU16(buffer, at: sectorEndOffset)
            guard sectorUSN == updateSequenceNumber else {
                throw NTFSParseError.tornSectorWrite
            }

            // Restore original bytes from the fixup array
            let fixupEntryOffset = usaOffset + (sectorIndex + 1) * 2
            buffer[sectorEndOffset] = buffer[fixupEntryOffset]
            buffer[sectorEndOffset + 1] = buffer[fixupEntryOffset + 1]
        }

        return buffer
    }

    // MARK: - Record Header Parser

    public static func parseHeader(_ data: Data) throws -> MFTRecordHeader {
        guard data.count >= 48 else { throw NTFSParseError.bufferTooSmall }
        let magic = String(decoding: data.prefix(4), as: UTF8.self)
        return MFTRecordHeader(
            magic: magic,
            updateSequenceOffset: readU16(data, at: 4),
            updateSequenceCount: readU16(data, at: 6),
            logFileSequenceNumber: readU64(data, at: 8),
            sequenceNumber: readU16(data, at: 16),
            hardLinkCount: readU16(data, at: 18),
            firstAttributeOffset: readU16(data, at: 20),
            flags: readU16(data, at: 22),
            usedBytes: readU32(data, at: 24),
            allocatedBytes: readU32(data, at: 28),
            baseRecordReference: readU64(data, at: 32)
        )
    }

    // MARK: - Runlist Decoder

    public static func decodeRunlist(_ data: Data) throws -> [DataRun] {
        var runs: [DataRun] = []
        var offset: Int = 0
        var currentLCN: Int64 = 0

        while offset < data.count {
            let header = data[data.startIndex + offset]
            if header == 0 { break } // End of runlist marker
            offset += 1

            let lengthBytes = Int(header & 0x0F)
            let offsetBytes = Int((header >> 4) & 0x0F)

            guard lengthBytes > 0, lengthBytes <= 8, offsetBytes <= 8,
                  offset + lengthBytes + offsetBytes <= data.count else {
                throw NTFSParseError.corruptedAttribute
            }

            // Decode run length (unsigned)
            var count: UInt64 = 0
            for i in 0..<lengthBytes {
                count |= UInt64(data[data.startIndex + offset + i]) << (i * 8)
            }
            offset += lengthBytes

            if offsetBytes == 0 {
                // Sparse run (no LCN allocated)
                runs.append(DataRun(startLCN: nil, clusterCount: count))
            } else {
                var rawDelta: Int64 = 0
                for i in 0..<offsetBytes {
                    rawDelta |= Int64(data[data.startIndex + offset + i]) << (i * 8)
                }
                // Sign extend if the most significant bit is set in the offset bytes
                let shift = (8 - offsetBytes) * 8
                let delta = (rawDelta << shift) >> shift
                offset += offsetBytes

                currentLCN += delta
                guard currentLCN >= 0 else { throw NTFSParseError.corruptedAttribute }
                runs.append(DataRun(startLCN: UInt64(currentLCN), clusterCount: count))
            }
        }

        return runs
    }

    // MARK: - Attribute Enumeration & Parsing

    public struct ParsedAttributes: Sendable {
        public var standardInformation: StandardInformation?
        public var fileNames: [FileNameAttribute] = []
        public var volumeName: String?
        public var volumeInformation: VolumeInformation?
        public var dataAttributes: [DataAttribute] = []
    }

    public static func parseAttributes(from record: Data) throws -> ParsedAttributes {
        let unpacked = try unpackFixups(recordData: record)
        let header = try parseHeader(unpacked)

        var result = ParsedAttributes()
        var currentOffset = Int(header.firstAttributeOffset)

        while currentOffset + 16 <= unpacked.count {
            let typeCode = readU32(unpacked, at: currentOffset)
            if typeCode == 0xFFFF_FFFF { break } // End of attributes

            let attrLength = readU32(unpacked, at: currentOffset + 4)
            guard attrLength >= 16, currentOffset + Int(attrLength) <= unpacked.count else {
                throw NTFSParseError.corruptedAttribute
            }

            let isNonResident = unpacked[unpacked.startIndex + currentOffset + 8] != 0
            let nameLength = Int(unpacked[unpacked.startIndex + currentOffset + 9])
            let nameOffset = Int(readU16(unpacked, at: currentOffset + 10))

            var attrName: String?
            if nameLength > 0 && currentOffset + nameOffset + nameLength * 2 <= unpacked.count {
                let nameBytes = unpacked.subdata(in: (currentOffset + nameOffset)..<(currentOffset + nameOffset + nameLength * 2))
                attrName = decodeUTF16LE(nameBytes)
            }

            if !isNonResident {
                // Resident Attribute
                let valueLength = Int(readU16(unpacked, at: currentOffset + 16))
                let valueOffset = Int(readU16(unpacked, at: currentOffset + 20))

                guard currentOffset + valueOffset + valueLength <= currentOffset + Int(attrLength) else {
                    throw NTFSParseError.corruptedAttribute
                }

                let valueData = unpacked.subdata(in: (currentOffset + valueOffset)..<(currentOffset + valueOffset + valueLength))

                switch typeCode {
                case 0x10: // $STANDARD_INFORMATION
                    if valueData.count >= 48 {
                        result.standardInformation = parseStandardInformation(valueData)
                    }
                case 0x30: // $FILE_NAME
                    if valueData.count >= 66 {
                        if let fn = parseFileName(valueData) {
                            result.fileNames.append(fn)
                        }
                    }
                case 0x60: // $VOLUME_NAME
                    if valueData.count > 0 && valueData.count % 2 == 0 {
                        result.volumeName = decodeUTF16LE(valueData)
                    }
                case 0x70: // $VOLUME_INFORMATION
                    if valueData.count >= 12 {
                        let flags = readU16(valueData, at: 10)
                        result.volumeInformation = VolumeInformation(
                            majorVersion: valueData[valueData.startIndex + 8],
                            minorVersion: valueData[valueData.startIndex + 9],
                            flags: flags
                        )
                    }
                case 0x80: // $DATA (Resident)
                    result.dataAttributes.append(DataAttribute(
                        isNonResident: false,
                        name: attrName,
                        residentData: valueData,
                        allocatedSize: UInt64(valueLength),
                        realSize: UInt64(valueLength),
                        initializedSize: UInt64(valueLength),
                        runs: nil
                    ))
                default:
                    break
                }
            } else {
                // Non-Resident Attribute
                if typeCode == 0x80 && currentOffset + 64 <= currentOffset + Int(attrLength) { // $DATA
                    let runlistOffset = Int(readU16(unpacked, at: currentOffset + 32))
                    let allocatedSize = readU64(unpacked, at: currentOffset + 40)
                    let realSize = readU64(unpacked, at: currentOffset + 48)
                    let initializedSize = readU64(unpacked, at: currentOffset + 56)

                    if currentOffset + runlistOffset < currentOffset + Int(attrLength) {
                        let runlistData = unpacked.subdata(in: (currentOffset + runlistOffset)..<(currentOffset + Int(attrLength)))
                        let runs = try? decodeRunlist(runlistData)
                        result.dataAttributes.append(DataAttribute(
                            isNonResident: true,
                            name: attrName,
                            residentData: nil,
                            allocatedSize: allocatedSize,
                            realSize: realSize,
                            initializedSize: initializedSize,
                            runs: runs
                        ))
                    }
                }
            }

            currentOffset += Int(attrLength)
        }

        return result
    }

    private static func parseStandardInformation(_ data: Data) -> StandardInformation {
        let creation = dateFromWindowsFiletime(readU64(data, at: 0))
        let mod = dateFromWindowsFiletime(readU64(data, at: 8))
        let mft = dateFromWindowsFiletime(readU64(data, at: 16))
        let acc = dateFromWindowsFiletime(readU64(data, at: 24))
        let permissions = readU32(data, at: 32)
        let security = data.count >= 52 ? readU32(data, at: 48) : nil

        return StandardInformation(
            creationTime: creation,
            modificationTime: mod,
            mftChangeTime: mft,
            accessTime: acc,
            dosPermissions: permissions,
            securityID: security
        )
    }

    private static func parseFileName(_ data: Data) -> FileNameAttribute? {
        guard data.count >= 66 else { return nil }
        let parentRef = readU64(data, at: 0)
        let creation = dateFromWindowsFiletime(readU64(data, at: 8))
        let mod = dateFromWindowsFiletime(readU64(data, at: 16))
        let alloc = readU64(data, at: 40)
        let real = readU64(data, at: 48)
        let flags = readU32(data, at: 56)
        let nameLen = Int(data[data.startIndex + 64])
        let nsRaw = data[data.startIndex + 65]
        let ns = FileNameNamespace(rawValue: nsRaw) ?? .unknown

        guard data.count >= 66 + nameLen * 2 else { return nil }
        let nameData = data.subdata(in: 66..<(66 + nameLen * 2))
        let name = decodeUTF16LE(nameData)

        return FileNameAttribute(
            parentDirectoryReference: parentRef,
            creationTime: creation,
            modificationTime: mod,
            allocatedSize: alloc,
            realSize: real,
            flags: flags,
            nameNamespace: ns,
            name: name
        )
    }
}
