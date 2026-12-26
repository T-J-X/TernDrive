import DiskDomain
import FilesystemProviders
import Foundation
import Testing

private func makeMFTRecord(
    usn: UInt16 = 0x4242,
    sector1EndBytes: (UInt8, UInt8) = (0x11, 0x22),
    sector2EndBytes: (UInt8, UInt8) = (0x33, 0x44),
    firstAttrOffset: UInt16 = 56,
    attributes: [Data] = []
) -> Data {
    var record = Data(repeating: 0, count: 1024)
    func u16(_ val: UInt16, _ off: Int) {
        record[off] = UInt8(val & 0xFF)
        record[off + 1] = UInt8((val >> 8) & 0xFF)
    }
    func u32(_ val: UInt32, _ off: Int) {
        record[off] = UInt8(val & 0xFF)
        record[off + 1] = UInt8((val >> 8) & 0xFF)
        record[off + 2] = UInt8((val >> 16) & 0xFF)
        record[off + 3] = UInt8((val >> 24) & 0xFF)
    }

    // Magic: "FILE"
    record.replaceSubrange(0..<4, with: Array("FILE".utf8))
    // USA offset: 48 (0x30), count: 3 (USN + 2 sectors)
    u16(48, 4)
    u16(3, 6)
    // LSN
    u32(1, 8); u32(0, 12)
    // Sequence: 1, Hard link count: 1
    u16(1, 16); u16(1, 18)
    // First attr offset
    u16(firstAttrOffset, 20)
    // Flags: InUse (1)
    u16(1, 22)
    // Used size: 1024, Allocated size: 1024
    u32(1024, 24); u32(1024, 28)

    // USA table at offset 48:
    // Entry 0: USN (2 bytes)
    u16(usn, 48)
    // Entry 1: sector 1 original end bytes
    record[50] = sector1EndBytes.0
    record[51] = sector1EndBytes.1
    // Entry 2: sector 2 original end bytes
    record[52] = sector2EndBytes.0
    record[53] = sector2EndBytes.1

    // Write USN into sector 1 end (510..511) and sector 2 end (1022..1023)
    u16(usn, 510)
    u16(usn, 1022)

    // Append attributes starting at firstAttrOffset
    var offset = Int(firstAttrOffset)
    for attr in attributes {
        if offset + attr.count <= 1020 {
            record.replaceSubrange(offset..<(offset + attr.count), with: attr)
            offset += attr.count
        }
    }
    // End marker: 0xFFFF_FFFF
    if offset + 4 <= 1020 {
        u32(0xFFFF_FFFF, offset)
    }

    return record
}

@Test func testFixupArrayUnpackValidAndDetectsTornWrites() throws {
    let valid = makeMFTRecord(
        usn: 0x99AA,
        sector1EndBytes: (0xAA, 0xBB),
        sector2EndBytes: (0xCC, 0xDD)
    )

    let unpacked = try SwiftNTFSEngine.unpackFixups(recordData: valid)
    #expect(unpacked.count == 1024)
    // Sector 1 end should have original bytes restored
    #expect(unpacked[510] == 0xAA)
    #expect(unpacked[511] == 0xBB)
    // Sector 2 end should have original bytes restored
    #expect(unpacked[1022] == 0xCC)
    #expect(unpacked[1023] == 0xDD)

    // Corrupt sector 1 USN
    var corrupted = valid
    corrupted[510] = 0x00
    #expect(throws: SwiftNTFSEngine.NTFSParseError.tornSectorWrite) {
        _ = try SwiftNTFSEngine.unpackFixups(recordData: corrupted)
    }
}

@Test func testRunlistDecoderContiguousAndSparse() throws {
    // Runlist bytes:
    // Run 1: length 4 clusters, offset +100
    // Header byte: 0x21 (length field = 1 byte, offset field = 2 bytes)
    // length = 4 (0x04)
    // offset = 100 (0x64, 0x00)
    //
    // Run 2: sparse run of 8 clusters
    // Header byte: 0x01 (length field = 1 byte, offset field = 0 bytes)
    // length = 8 (0x08)
    //
    // Run 3: length 16 clusters, offset -20
    // Header byte: 0x12 (length field = 2 bytes, offset field = 1 byte)
    // length = 16 (0x10, 0x00)
    // offset delta = -20 (0xEC in signed 8-bit)
    // Cumulative LCN = 100 + (-20) = 80
    //
    // End of runlist: 0x00
    let runlistData = Data([
        0x21, 0x04, 0x64, 0x00,
        0x01, 0x08,
        0x12, 0x10, 0x00, 0xEC,
        0x00
    ])

    let runs = try SwiftNTFSEngine.decodeRunlist(runlistData)
    #expect(runs.count == 3)

    #expect(runs[0].startLCN == 100)
    #expect(runs[0].clusterCount == 4)
    #expect(!runs[0].isSparse)

    #expect(runs[1].startLCN == nil)
    #expect(runs[1].clusterCount == 8)
    #expect(runs[1].isSparse)

    #expect(runs[2].startLCN == 80)
    #expect(runs[2].clusterCount == 16)
    #expect(!runs[2].isSparse)
}

@Test func testParseResidentStandardInformationAndFileName() throws {
    // 1. $STANDARD_INFORMATION resident attribute:
    // Attribute Header (24 bytes):
    // Type: 0x10 (4 bytes), Length: 72 (4 bytes), Non-resident: 0 (1 byte),
    // NameLen: 0 (1 byte), NameOffset: 0 (2 bytes), Flags: 0 (2 bytes), AttrID: 1 (2 bytes),
    // ValueLen: 48 (2 bytes), ValueOffset: 24 (2 bytes), Indexed: 0 (2 bytes)
    var stdInfoAttr = Data(repeating: 0, count: 72)
    stdInfoAttr[0] = 0x10 // Type 0x10
    stdInfoAttr[4] = 72   // Attr length 72
    stdInfoAttr[16] = 48  // Value length 48
    stdInfoAttr[20] = 24  // Value offset 24

    // Content of $STANDARD_INFORMATION at offset 24:
    // Creation time: 132000000000000000 (~2019)
    // Mod time: 132500000000000000 (~2020)
    // DOS Permissions: Archive (0x20)
    let creationFiletime: UInt64 = 132_000_000_000_000_000
    for i in 0..<8 {
        stdInfoAttr[24 + i] = UInt8((creationFiletime >> (i * 8)) & 0xFF)
    }
    stdInfoAttr[24 + 32] = 0x20 // DOS Permission: Archive

    // 2. $FILE_NAME resident attribute ("TernDrive.txt"):
    // Name length = 13 characters = 26 bytes
    // Content length = 66 + 26 = 92 bytes
    // Attribute header = 24 bytes, Total length = 24 + 92 = 116 bytes, padded to 8-byte boundary = 120 bytes
    var fnAttr = Data(repeating: 0, count: 120)
    fnAttr[0] = 0x30  // Type 0x30
    fnAttr[4] = 120   // Attr length 120
    fnAttr[16] = 92   // Value length 92
    fnAttr[20] = 24   // Value offset 24

    // Content of $FILE_NAME at offset 24:
    // Parent dir ref: 5 (Root directory in NTFS is record 5)
    fnAttr[24] = 5
    // Real size: 1024 bytes (offset 24 + 48)
    fnAttr[24 + 48] = 0x00; fnAttr[24 + 49] = 0x04
    // Name length: 13 (offset 24 + 64)
    fnAttr[24 + 64] = 13
    // Namespace: Win32 & DOS (3) (offset 24 + 65)
    fnAttr[24 + 65] = 3
    // Name: "TernDrive.txt" in UTF-16LE (offset 24 + 66)
    let nameUTF16 = Array("TernDrive.txt".utf16)
    for (idx, charCode) in nameUTF16.enumerated() {
        fnAttr[24 + 66 + idx * 2] = UInt8(charCode & 0xFF)
        fnAttr[24 + 66 + idx * 2 + 1] = UInt8((charCode >> 8) & 0xFF)
    }

    // 3. $VOLUME_INFORMATION resident attribute:
    // Header (24 bytes) + Value (12 bytes) = 36 bytes -> 40 bytes
    var volInfoAttr = Data(repeating: 0, count: 40)
    volInfoAttr[0] = 0x70 // Type 0x70
    volInfoAttr[4] = 40   // Length 40
    volInfoAttr[16] = 12  // Value length 12
    volInfoAttr[20] = 24  // Value offset 24
    // Value at offset 24: Major 3, Minor 1, Flags 0 (clean)
    volInfoAttr[24 + 8] = 3
    volInfoAttr[24 + 9] = 1
    volInfoAttr[24 + 10] = 0 // Clean

    let record = makeMFTRecord(
        firstAttrOffset: 56,
        attributes: [stdInfoAttr, fnAttr, volInfoAttr]
    )

    let parsed = try SwiftNTFSEngine.parseAttributes(from: record)

    #expect(parsed.standardInformation != nil)
    #expect(parsed.standardInformation?.isArchive == true)
    #expect(parsed.standardInformation?.isReadOnly == false)

    #expect(parsed.fileNames.count == 1)
    #expect(parsed.fileNames[0].name == "TernDrive.txt")
    #expect(parsed.fileNames[0].parentDirectoryReference == 5)
    #expect(parsed.fileNames[0].realSize == 1024)
    #expect(parsed.fileNames[0].nameNamespace == .win32AndDos)

    #expect(parsed.volumeInformation != nil)
    #expect(parsed.volumeInformation?.majorVersion == 3)
    #expect(parsed.volumeInformation?.minorVersion == 1)
    #expect(parsed.volumeInformation?.isDirty == false)
    #expect(parsed.volumeInformation?.volumeHealth == .cleanSupported)
}
