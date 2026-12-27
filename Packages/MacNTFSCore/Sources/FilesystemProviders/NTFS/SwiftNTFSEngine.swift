import DiskDomain
import Foundation

/// Clean-room Swift NTFS record and attribute parser.
/// Operates purely on immutable byte buffers; performs no disk I/O or state modification.
///
/// Attribution and References:
/// - https://learn.microsoft.com/en-us/windows/win32/devnotes/multi-sector-header
/// - https://learn.microsoft.com/en-us/windows/win32/devnotes/attribute-record-header
/// - https://learn.microsoft.com/en-us/windows/win32/devnotes/file-record-segment-header
/// - Szabolcs Szakacsits and the NTFS-3G contributors, STANDARD_INFORMATION and ATTR_RECORD
///   https://github.com/tuxera/ntfs-3g/blob/edge/include/ntfs-3g/layout.h
/// - Sparse and compressed extent headers, Linux ntfs3 mi_enum_attr
///   https://github.com/torvalds/linux/blob/master/fs/ntfs3/record.c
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
        return Date(timeIntervalSince1970: seconds)
    }

    // MARK: - Binary Read Helpers

    public static func readU16(_ data: Data, at offset: Int) -> UInt16 {
        guard offset >= 0, offset <= data.count - 2 else { return 0 }
        let b0 = UInt16(data[data.startIndex + offset])
        let b1 = UInt16(data[data.startIndex + offset + 1])
        return b0 | (b1 << 8)
    }

    public static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        guard offset >= 0, offset <= data.count - 4 else { return 0 }
        let low = UInt32(readU16(data, at: offset))
        let high = UInt32(readU16(data, at: offset + 2))
        return low | (high << 16)
    }

    public static func readU64(_ data: Data, at offset: Int) -> UInt64 {
        guard offset >= 0, offset <= data.count - 8 else { return 0 }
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
        /// $Quota owner key and $Secure descriptor key are independent in NTFS 3.
        public let ownerID: UInt32?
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

        /// A clear dirty bit says nothing about hibernation, the journal, TxF or
        /// encryption. Only a complete, independent provider check can qualify a mount.
        public var volumeHealth: NTFSVolumeHealth {
            if isDirty { return .dirty }
            guard majorVersion == 3, minorVersion <= 1 else { return .unsupportedFeatures }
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
        /// First virtual cluster of this extent. Nil for resident values.
        public let lowestVCN: UInt64?
        /// Stream sizes are undefined on nonresident continuation extents.
        public let allocatedSize: UInt64?
        public let realSize: UInt64?
        public let initializedSize: UInt64?
        public let runs: [DataRun]?
    }

    // MARK: - Fixup Array Unpack

    /// MULTI_SECTOR_HEADER protects every 512-byte stride independently of device geometry.
    /// The caller's logical sector size only constrains the alignment of the complete record.
    public static func unpackFixups(recordData: Data, sectorSize: Int = 512) throws -> Data {
        guard recordData.count >= 48 else { throw NTFSParseError.bufferTooSmall }
        guard [512, 1024, 2048, 4096].contains(sectorSize),
              recordData.count.isMultiple(of: sectorSize) else { throw NTFSParseError.tornSectorWrite }
        // Offsets in a record are relative to byte zero, including when Data is a slice.
        var buffer = Data(recordData)

        let magic = String(decoding: buffer.prefix(4), as: UTF8.self)
        guard magic == "FILE" else { throw NTFSParseError.invalidMagic }

        let usaOffset = Int(readU16(buffer, at: 4))
        let usaCount = Int(readU16(buffer, at: 6))

        let strideBytes = 512
        let strideCount = buffer.count / strideBytes
        guard usaCount == strideCount + 1, usaOffset >= 42, usaOffset.isMultiple(of: 2),
              usaOffset + usaCount * 2 <= strideBytes - 2 else {
            throw NTFSParseError.tornSectorWrite
        }
        let updateSequenceNumber = readU16(buffer, at: usaOffset)

        for index in 1...strideCount {
            guard readU16(buffer, at: index * strideBytes - 2) == updateSequenceNumber else {
                throw NTFSParseError.tornSectorWrite
            }
        }
        for index in 1...strideCount {
            let end = index * strideBytes - 2
            let entry = usaOffset + index * 2
            buffer[end] = buffer[entry]
            buffer[end + 1] = buffer[entry + 1]
        }

        return buffer
    }

    // MARK: - Record Header Parser

    public static func parseHeader(_ data: Data) throws -> MFTRecordHeader {
        guard data.count >= 48 else { throw NTFSParseError.bufferTooSmall }
        let magic = String(decoding: data.prefix(4), as: UTF8.self)
        guard magic == "FILE" else { throw NTFSParseError.invalidMagic }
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
        var virtualClusters: UInt64 = 0

        while offset < data.count {
            let header = data[data.startIndex + offset]
            if header == 0 { return runs } // End of runlist marker
            offset += 1

            let lengthBytes = Int(header & 0x0F)
            let offsetBytes = Int((header >> 4) & 0x0F)

            guard lengthBytes > 0, lengthBytes <= 8, offsetBytes <= 8,
                  offset + lengthBytes + offsetBytes <= data.count else {
                throw NTFSParseError.corruptedAttribute
            }

            // ATTRIBUTE_RECORD_HEADER encodes NextVcn deltas as signed little-endian
            // integers. A run must advance, and the exclusive end must fit a VCN.
            guard data[data.startIndex + offset + lengthBytes - 1] & 0x80 == 0 else {
                throw NTFSParseError.corruptedAttribute
            }
            var count: UInt64 = 0
            for i in 0..<lengthBytes {
                count |= UInt64(data[data.startIndex + offset + i]) << (i * 8)
            }
            offset += lengthBytes
            guard count > 0, count <= UInt64(Int64.max) - virtualClusters else {
                throw NTFSParseError.corruptedAttribute
            }
            virtualClusters += count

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

                let (nextLCN, lcnOverflow) = currentLCN.addingReportingOverflow(delta)
                guard !lcnOverflow, nextLCN >= 0,
                      count - 1 <= UInt64(Int64.max - nextLCN)
                else { throw NTFSParseError.corruptedAttribute }
                currentLCN = nextLCN
                runs.append(DataRun(startLCN: UInt64(currentLCN), clusterCount: count))
            }
        }

        // A missing terminator is a truncated mapping, never a complete extent list.
        throw NTFSParseError.corruptedAttribute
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

        let used = Int(header.usedBytes)
        let fixupEnd = Int(header.updateSequenceOffset) + Int(header.updateSequenceCount) * 2
        guard currentOffset >= fixupEnd, currentOffset.isMultiple(of: 8),
              used <= Int(header.allocatedBytes), Int(header.allocatedBytes) <= unpacked.count
        else { throw NTFSParseError.corruptedAttribute }

        while currentOffset + 4 <= used {
            let typeCode = readU32(unpacked, at: currentOffset)
            if typeCode == 0xFFFF_FFFF { return result }
            guard currentOffset + 16 <= used else { throw NTFSParseError.corruptedAttribute }
            let attrLength = Int(readU32(unpacked, at: currentOffset + 4))
            let form = unpacked[currentOffset + 8]
            let isNonResident = form == 1
            var headerSize = isNonResident ? 64 : 24
            guard form <= 1, attrLength >= headerSize, attrLength.isMultiple(of: 8),
                  attrLength <= used - currentOffset else { throw NTFSParseError.corruptedAttribute }
            if isNonResident {
                // These four metadata attributes must be resident. Silently skipping one
                // would let a malformed record look like it contained no such metadata.
                guard ![0x10, 0x30, 0x60, 0x70].contains(typeCode) else {
                    throw NTFSParseError.corruptedAttribute
                }
                // Compressed or sparse first extents reserve an extra allocation word.
                let flags = readU16(unpacked, at: currentOffset + 12)
                if flags & 0x80ff != 0, readU64(unpacked, at: currentOffset + 16) == 0 {
                    headerSize = 72
                    guard attrLength >= headerSize else { throw NTFSParseError.corruptedAttribute }
                }
            }
            let nameLength = Int(unpacked[unpacked.startIndex + currentOffset + 9])
            let nameOffset = Int(readU16(unpacked, at: currentOffset + 10))

            var attrName: String?
            var contentStart = headerSize
            if nameLength > 0 {
                contentStart = nameOffset + nameLength * 2
                guard nameOffset >= headerSize, contentStart <= attrLength else {
                    throw NTFSParseError.corruptedAttribute
                }
                attrName = decodeUTF16LE(unpacked[(currentOffset + nameOffset)..<(currentOffset + contentStart)])
            }

            if !isNonResident {
                // Resident Attribute
                let valueLength = Int(readU32(unpacked, at: currentOffset + 16))
                let valueOffset = Int(readU16(unpacked, at: currentOffset + 20))

                guard valueOffset >= contentStart, valueOffset + valueLength <= attrLength else {
                    throw NTFSParseError.corruptedAttribute
                }

                let valueData = unpacked.subdata(in: (currentOffset + valueOffset)..<(currentOffset + valueOffset + valueLength))

                switch typeCode {
                case 0x10: // $STANDARD_INFORMATION
                    guard (valueData.count == 48 || valueData.count == 72), result.standardInformation == nil
                    else { throw NTFSParseError.corruptedAttribute }
                    result.standardInformation = parseStandardInformation(valueData)
                case 0x30: // $FILE_NAME
                    guard let fileName = parseFileName(valueData) else { throw NTFSParseError.corruptedAttribute }
                    result.fileNames.append(fileName)
                case 0x60: // $VOLUME_NAME
                    guard valueData.count.isMultiple(of: 2), result.volumeName == nil
                    else { throw NTFSParseError.corruptedAttribute }
                    result.volumeName = decodeUTF16LE(valueData)
                case 0x70: // $VOLUME_INFORMATION
                    guard valueData.count >= 12, result.volumeInformation == nil
                    else { throw NTFSParseError.corruptedAttribute }
                    result.volumeInformation = VolumeInformation(
                        majorVersion: valueData[valueData.startIndex + 8],
                        minorVersion: valueData[valueData.startIndex + 9],
                        flags: readU16(valueData, at: 10)
                    )
                case 0x80: // $DATA (Resident)
                    result.dataAttributes.append(DataAttribute(
                        isNonResident: false,
                        name: attrName,
                        residentData: valueData,
                        lowestVCN: nil,
                        allocatedSize: UInt64(valueLength),
                        realSize: UInt64(valueLength),
                        initializedSize: UInt64(valueLength),
                        runs: nil
                    ))
                default:
                    break
                }
            } else if typeCode == 0x80 {
                let lowestVCN = readU64(unpacked, at: currentOffset + 16)
                let highestVCN = readU64(unpacked, at: currentOffset + 24)
                let runlistOffset = Int(readU16(unpacked, at: currentOffset + 32))
                guard runlistOffset >= contentStart, runlistOffset < attrLength else {
                    throw NTFSParseError.corruptedAttribute
                }
                let runs = try decodeRunlist(unpacked[(currentOffset + runlistOffset)..<(currentOffset + attrLength)])
                // Only the first extent defines these signed stream-wide sizes.
                var allocatedSize, realSize, initializedSize: UInt64?
                if lowestVCN == 0 {
                    let allocated = readU64(unpacked, at: currentOffset + 40)
                    let real = readU64(unpacked, at: currentOffset + 48)
                    let initialized = readU64(unpacked, at: currentOffset + 56)
                    let physical = headerSize == 72 ? readU64(unpacked, at: currentOffset + 64) : allocated
                    // Even a hole occupies logical space. A mapped run also consumes a
                    // physical cluster. Neither cluster size nor later extents are known.
                    guard allocated <= UInt64(Int64.max), real <= allocated, initialized <= real,
                          runs.isEmpty || allocated > 0, physical <= allocated,
                          physical > 0 || runs.allSatisfy(\.isSparse) else {
                        throw NTFSParseError.corruptedAttribute
                    }
                    allocatedSize = allocated
                    realSize = real
                    initializedSize = initialized
                }
                // HighestVCN is inclusive. A zero-length stream may use -1.
                // decodeRunlist already guards the total count against overflow.
                if runs.isEmpty {
                    guard lowestVCN == 0, highestVCN == UInt64.max, realSize == 0, allocatedSize == 0
                    else { throw NTFSParseError.corruptedAttribute }
                } else {
                    guard lowestVCN <= highestVCN, highestVCN < UInt64(Int64.max),
                          runs.reduce(UInt64(0), { $0 + $1.clusterCount }) == highestVCN - lowestVCN + 1
                    else { throw NTFSParseError.corruptedAttribute }
                }
                result.dataAttributes.append(DataAttribute(
                    isNonResident: true, name: attrName, residentData: nil, lowestVCN: lowestVCN,
                    allocatedSize: allocatedSize, realSize: realSize, initializedSize: initializedSize,
                    runs: runs
                ))
            }

            currentOffset += attrLength
        }

        // A partial attribute header, or a missing end marker, cannot prove a complete record.
        throw NTFSParseError.corruptedAttribute
    }

    private static func parseStandardInformation(_ data: Data) -> StandardInformation {
        let creation = dateFromWindowsFiletime(readU64(data, at: 0))
        let mod = dateFromWindowsFiletime(readU64(data, at: 8))
        let mft = dateFromWindowsFiletime(readU64(data, at: 16))
        let acc = dateFromWindowsFiletime(readU64(data, at: 24))
        let permissions = readU32(data, at: 32)
        // NTFS-3G STANDARD_INFORMATION v3 adds owner_id at 0x30 and security_id
        // at 0x34. The 48-byte legacy value has neither field.
        let extended = data.count == 72

        return StandardInformation(
            creationTime: creation,
            modificationTime: mod,
            mftChangeTime: mft,
            accessTime: acc,
            dosPermissions: permissions,
            ownerID: extended ? readU32(data, at: 48) : nil,
            securityID: extended ? readU32(data, at: 52) : nil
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

        guard nameLen > 0, data.count >= 66 + nameLen * 2 else { return nil }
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
