import Foundation
import DiskDomain

/// Fixed metadata blocks for a helper-owned exclusive whole-device descriptor, never an IPC write API.
public struct NativeGPTBlock: Sendable, Equatable {
    public let offsetBytes: UInt64
    public let data: Data

    public init(offsetBytes: UInt64, data: Data) {
        self.offsetBytes = offsetBytes
        self.data = data
    }
}

public enum NativeGPTEncodingError: Error, Sendable, Equatable {
    case unsupportedGeometry, unsupportedLayout, invalidGUID
}

/// Encodes only the reviewed 512-byte-sector, single Microsoft Basic Data GPT layout.
/// Disk identity, exclusivity, the durable mutation marker, flushing, and reprobe belong to the executor.
public enum NativeGPTEncoder {
    private static let sectorBytes: UInt64 = 512
    private static let entryBytes = 128
    private static let entryCount = 128
    private static let typeGUID = UUID(uuidString: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")!
    private static let zeroGUID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    public static func encode(layout: WholeDiskLayout, diskGUID: UUID = UUID(), partitionGUID: UUID = UUID()) throws -> [NativeGPTBlock] {
        let geometry = layout.geometry
        guard geometry.logicalSectorSize == 512,
              geometry.physicalSectorSize == 512 || geometry.physicalSectorSize == 4096,
              geometry.sizeBytes <= UInt64(Int64.max),
              GeometryPolicy.validate(geometry, scheme: .gpt).isEmpty else {
            throw NativeGPTEncodingError.unsupportedGeometry
        }
        let total = geometry.sizeBytes / sectorBytes
        let firstPartition: UInt64 = 2048
        guard total > firstPartition + 33 else { throw NativeGPTEncodingError.unsupportedGeometry }
        let partitionSectors = ((total - 33 - firstPartition) / 2048) * 2048
        guard partitionSectors >= 131_072, layout.scheme == .gpt, layout.partitions.count == 1,
              let partition = layout.partitions.first,
              partition.startBytes == firstPartition * sectorBytes,
              partition.lengthBytes == partitionSectors * sectorBytes,
              UUID(uuidString: partition.typeIdentifier) == typeGUID else {
            throw NativeGPTEncodingError.unsupportedLayout
        }
        guard diskGUID != zeroGUID, partitionGUID != zeroGUID, diskGUID != partitionGUID else {
            throw NativeGPTEncodingError.invalidGUID
        }

        var entries = Data(repeating: 0, count: entryBytes * entryCount)
        entries.replaceSubrange(0..<16, with: gptBytes(typeGUID))
        entries.replaceSubrange(16..<32, with: gptBytes(partitionGUID))
        put(firstPartition, in: &entries, at: 32)
        put(firstPartition + partitionSectors - 1, in: &entries, at: 40)
        // Attributes and UTF-16 partition name remain zero. Filesystem label is a separate reviewed option.
        let entriesCRC = crc32(entries)
        let lastLBA = total - 1
        let backupEntriesLBA = total - 33
        let primary = header(currentLBA: 1, alternateLBA: lastLBA, entriesLBA: 2,
                             lastUsableLBA: total - 34, diskGUID: diskGUID, entriesCRC: entriesCRC)
        let backup = header(currentLBA: lastLBA, alternateLBA: 1, entriesLBA: backupEntriesLBA,
                            lastUsableLBA: total - 34, diskGUID: diskGUID, entriesCRC: entriesCRC)

        var mbr = Data(repeating: 0, count: Int(sectorBytes))
        mbr[447] = 0; mbr[448] = 2; mbr[449] = 0
        mbr[450] = 0xee
        mbr[451] = 0xff; mbr[452] = 0xff; mbr[453] = 0xff
        put(UInt32(1), in: &mbr, at: 454)
        put(UInt32(min(total - 1, UInt64(UInt32.max))), in: &mbr, at: 458)
        mbr[510] = 0x55; mbr[511] = 0xaa

        // Backup structures first; interruption still reports an uncertain destructive outcome.
        return [
            NativeGPTBlock(offsetBytes: backupEntriesLBA * sectorBytes, data: entries),
            NativeGPTBlock(offsetBytes: lastLBA * sectorBytes, data: backup),
            NativeGPTBlock(offsetBytes: 2 * sectorBytes, data: entries),
            NativeGPTBlock(offsetBytes: sectorBytes, data: primary),
            NativeGPTBlock(offsetBytes: 0, data: mbr)
        ]
    }

    private static func header(currentLBA: UInt64, alternateLBA: UInt64, entriesLBA: UInt64,
                               lastUsableLBA: UInt64, diskGUID: UUID, entriesCRC: UInt32) -> Data {
        var bytes = Data(repeating: 0, count: Int(sectorBytes))
        bytes.replaceSubrange(0..<8, with: "EFI PART".utf8)
        put(UInt32(0x0001_0000), in: &bytes, at: 8)
        put(UInt32(92), in: &bytes, at: 12)
        put(currentLBA, in: &bytes, at: 24)
        put(alternateLBA, in: &bytes, at: 32)
        put(UInt64(34), in: &bytes, at: 40)
        put(lastUsableLBA, in: &bytes, at: 48)
        bytes.replaceSubrange(56..<72, with: gptBytes(diskGUID))
        put(entriesLBA, in: &bytes, at: 72)
        put(UInt32(entryCount), in: &bytes, at: 80)
        put(UInt32(entryBytes), in: &bytes, at: 84)
        put(entriesCRC, in: &bytes, at: 88)
        put(crc32(Data(bytes.prefix(92))), in: &bytes, at: 16)
        return bytes
    }

    /// UEFI GUID representation reverses its first 32-, 16-, and 16-bit fields only.
    private static func gptBytes(_ guid: UUID) -> [UInt8] {
        var tuple = guid.uuid
        let bytes = withUnsafeBytes(of: &tuple) { Array($0) }
        return [bytes[3], bytes[2], bytes[1], bytes[0], bytes[5], bytes[4], bytes[7], bytes[6]] + bytes[8..<16]
    }

    private static func put<T: FixedWidthInteger>(_ value: T, in bytes: inout Data, at offset: Int) {
        for index in 0..<MemoryLayout<T>.size {
            bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
        }
    }

    /// IEEE CRC-32 used by UEFI, with initial/final inversion and reflected polynomial.
    static func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1 }
        }
        return crc ^ UInt32.max
    }
}
