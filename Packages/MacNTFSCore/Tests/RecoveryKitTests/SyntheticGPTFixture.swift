import Foundation
import RecoveryKit

// Shared regular-file fixture for parser and app review tests.
func createSyntheticGPTDiskImage(sectorCount: UInt64 = 2048) throws -> (url: URL, entriesCRC: UInt32) {
    let fileURL = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("test_gpt_fixture_\(UUID().uuidString).img")
    let totalBytes = Int(sectorCount * 512)
    var diskData = Data(repeating: 0, count: totalBytes)

    // LBA 0: Protective MBR
    diskData[510] = 0x55
    diskData[511] = 0xAA
    diskData[446] = 0x00 // Non-bootable
    diskData[450] = 0xEE // Protective type
    diskData[454] = 0x01 // Start LBA 1
    let sectorsLE = UInt32(min(sectorCount - 1, UInt64(UInt32.max)))
    diskData[458] = UInt8(sectorsLE & 0xFF)
    diskData[459] = UInt8((sectorsLE >> 8) & 0xFF)
    diskData[460] = UInt8((sectorsLE >> 16) & 0xFF)
    diskData[461] = UInt8((sectorsLE >> 24) & 0xFF)

    // LBA 2..33: Partition Entries (128 entries * 128 bytes = 16,384 bytes)
    var entriesData = Data(repeating: 0, count: 128 * 128)
    // Entry 0: Basic Data Partition
    let typeGUID = UUID(uuidString: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")!
    let uniqueGUID = UUID(uuidString: "A1B2C3D4-E5F6-7890-ABCD-EF0123456789")!

    var typeU = typeGUID.uuid
    withUnsafeBytes(of: &typeU) { raw in
        entriesData[0] = raw[3]; entriesData[1] = raw[2]; entriesData[2] = raw[1]; entriesData[3] = raw[0]
        entriesData[4] = raw[5]; entriesData[5] = raw[4]; entriesData[6] = raw[7]; entriesData[7] = raw[6]
        for i in 8..<16 { entriesData[i] = raw[i] }
    }

    var uniqU = uniqueGUID.uuid
    withUnsafeBytes(of: &uniqU) { raw in
        entriesData[16] = raw[3]; entriesData[17] = raw[2]; entriesData[18] = raw[1]; entriesData[19] = raw[0]
        entriesData[20] = raw[5]; entriesData[21] = raw[4]; entriesData[22] = raw[7]; entriesData[23] = raw[6]
        for i in 8..<16 { entriesData[16 + i] = raw[i] }
    }

    // Start LBA 34, End LBA 2000
    let startLBA: UInt64 = 34
    let endLBA: UInt64 = 2000
    for i in 0..<8 {
        entriesData[32 + i] = UInt8((startLBA >> (i * 8)) & 0xFF)
        entriesData[40 + i] = UInt8((endLBA >> (i * 8)) & 0xFF)
    }

    // Name: "TernData" in UTF-16LE
    let nameUTF16 = Array("TernData".utf16)
    for (i, unit) in nameUTF16.enumerated() {
        entriesData[56 + i * 2] = UInt8(unit & 0xFF)
        entriesData[56 + i * 2 + 1] = UInt8((unit >> 8) & 0xFF)
    }

    let entriesCRC = PartitionDoctor.calculateCRC32(entriesData)

    // Copy entries to Primary (LBA 2, offset 1024)
    diskData.replaceSubrange(1024..<(1024 + entriesData.count), with: entriesData)

    // Copy entries to Backup (LBA sectorCount - 33)
    let backupEntriesOffset = Int((sectorCount - 33) * 512)
    diskData.replaceSubrange(backupEntriesOffset..<(backupEntriesOffset + entriesData.count), with: entriesData)

    // LBA 1: Primary GPT Header
    var primaryHeader = Data(repeating: 0, count: 512)
    primaryHeader.replaceSubrange(0..<8, with: Array("EFI PART".utf8))
    func putU32(_ val: UInt32, into data: inout Data, at off: Int) {
        data[off] = UInt8(val & 0xFF); data[off + 1] = UInt8((val >> 8) & 0xFF)
        data[off + 2] = UInt8((val >> 16) & 0xFF); data[off + 3] = UInt8((val >> 24) & 0xFF)
    }
    func putU64(_ val: UInt64, into data: inout Data, at off: Int) {
        putU32(UInt32(val & 0xFFFF_FFFF), into: &data, at: off)
        putU32(UInt32((val >> 32) & 0xFFFF_FFFF), into: &data, at: off + 4)
    }

    let diskGUID = UUID(uuidString: "55555555-6666-7777-8888-999999999999")!
    putU32(0x0001_0000, into: &primaryHeader, at: 8)
    putU32(92, into: &primaryHeader, at: 12)
    putU32(0, into: &primaryHeader, at: 16)
    putU64(1, into: &primaryHeader, at: 24)
    putU64(sectorCount - 1, into: &primaryHeader, at: 32)
    putU64(34, into: &primaryHeader, at: 40)
    putU64(sectorCount - 34, into: &primaryHeader, at: 48)

    var dU = diskGUID.uuid
    withUnsafeBytes(of: &dU) { raw in
        primaryHeader[56] = raw[3]; primaryHeader[57] = raw[2]; primaryHeader[58] = raw[1]; primaryHeader[59] = raw[0]
        primaryHeader[60] = raw[5]; primaryHeader[61] = raw[4]; primaryHeader[62] = raw[7]; primaryHeader[63] = raw[6]
        for i in 8..<16 { primaryHeader[56 + i] = raw[i] }
    }

    putU64(2, into: &primaryHeader, at: 72)
    putU32(128, into: &primaryHeader, at: 80)
    putU32(128, into: &primaryHeader, at: 84)
    putU32(entriesCRC, into: &primaryHeader, at: 88)
    let pCRC = PartitionDoctor.calculateCRC32(primaryHeader.prefix(92))
    putU32(pCRC, into: &primaryHeader, at: 16)

    diskData.replaceSubrange(512..<1024, with: primaryHeader)

    // LBA sectorCount - 1: Backup GPT Header
    var backupHeader = Data(repeating: 0, count: 512)
    backupHeader.replaceSubrange(0..<8, with: Array("EFI PART".utf8))
    putU32(0x0001_0000, into: &backupHeader, at: 8)
    putU32(92, into: &backupHeader, at: 12)
    putU32(0, into: &backupHeader, at: 16)
    putU64(sectorCount - 1, into: &backupHeader, at: 24)
    putU64(1, into: &backupHeader, at: 32)
    putU64(34, into: &backupHeader, at: 40)
    putU64(sectorCount - 34, into: &backupHeader, at: 48)

    withUnsafeBytes(of: &dU) { raw in
        backupHeader[56] = raw[3]; backupHeader[57] = raw[2]; backupHeader[58] = raw[1]; backupHeader[59] = raw[0]
        backupHeader[60] = raw[5]; backupHeader[61] = raw[4]; backupHeader[62] = raw[7]; backupHeader[63] = raw[6]
        for i in 8..<16 { backupHeader[56 + i] = raw[i] }
    }

    putU64(sectorCount - 33, into: &backupHeader, at: 72)
    putU32(128, into: &backupHeader, at: 80)
    putU32(128, into: &backupHeader, at: 84)
    putU32(entriesCRC, into: &backupHeader, at: 88)
    let bCRC = PartitionDoctor.calculateCRC32(backupHeader.prefix(92))
    putU32(bCRC, into: &backupHeader, at: 16)

    let backupHeaderOffset = Int((sectorCount - 1) * 512)
    diskData.replaceSubrange(backupHeaderOffset..<(backupHeaderOffset + 512), with: backupHeader)

    try diskData.write(to: fileURL)
    return (fileURL, entriesCRC)
}
