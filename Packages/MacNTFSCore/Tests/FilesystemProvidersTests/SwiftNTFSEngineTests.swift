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

@Test func ntfsFixupStrideIsIndependentOfLogicalSectorSize() throws {
    // A 4 KiB FILE record has eight protected 512-byte strides, even on 4Kn.
    var record = Data(repeating: 0, count: 4096)
    record.replaceSubrange(0..<4, with: "FILE".utf8)
    record[4] = 48
    record[6] = 9
    record[20] = 72
    record[24] = 80
    record[29] = 16
    record.replaceSubrange(72..<76, with: repeatElement(UInt8.max, count: 4))
    record[48] = 0x42
    for i in 0..<8 {
        record[50 + i * 2] = UInt8(i + 1)
        record[(i + 1) * 512 - 2] = 0x42
    }
    for logicalSize in [512, 1024, 2048, 4096] {
        let restored = try SwiftNTFSEngine.unpackFixups(recordData: record, sectorSize: logicalSize)
        for i in 0..<8 {
            #expect(restored[(i + 1) * 512 - 2] == UInt8(i + 1))
        }
    }
    record[510] = 0
    #expect(throws: SwiftNTFSEngine.NTFSParseError.tornSectorWrite) {
        try SwiftNTFSEngine.unpackFixups(recordData: record, sectorSize: 4096)
    }
    // A forged count that protects only the last word must not hide the torn first stride.
    record[6] = 2
    #expect(throws: SwiftNTFSEngine.NTFSParseError.tornSectorWrite) {
        try SwiftNTFSEngine.unpackFixups(recordData: record, sectorSize: 4096)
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
    // ValueLen: 48 (4 bytes), ValueOffset: 24 (2 bytes), Indexed: 0 (2 bytes)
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
    // A single MFT attribute is not a journal, encryption, hibernation or TxF check.
    #expect(parsed.volumeInformation?.volumeHealth == .unknown)
}

@Test func ntfsStandardInformationDistinguishesLegacyAndExtendedFields() throws {
    var attr = Data(repeating: 0, count: 96)
    attr[0] = 0x10
    attr[4] = 96
    attr[16] = 72
    attr[20] = 24
    // Different little-endian $Quota owner and $Secure descriptor keys.
    attr.replaceSubrange(72..<80, with: [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88])
    let parsed = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    let info = try #require(parsed.standardInformation)
    #expect(info.ownerID == 0x4433_2211)
    #expect(info.securityID == 0x8877_6655)
    #expect(info.creationTime.timeIntervalSince1970 == -11_644_473_600)

    for valueLength: UInt8 in [49, 52, 55, 56, 71] {
        attr[16] = valueLength
        #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
            try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
        }
    }
    attr[16] = 48
    let legacy = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    #expect(legacy.standardInformation?.ownerID == nil)
    #expect(legacy.standardInformation?.securityID == nil)
}

@Test func ntfsRecordDoesNotSupplyWritableQualification() throws {
    for flag: UInt8 in [0, 1, 2, 4, 8, 0xff] {
        var info = Data(repeating: 0, count: 40)
        info[0] = 0x70
        info[4] = 40
        info[16] = 12
        info[20] = 24
        info[32] = 3
        info[33] = 1
        info[34] = flag
        let metadata = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [info]))
        let health = try #require(metadata.volumeInformation?.volumeHealth)
        #expect(health == (flag & 1 == 1 ? .dirty : .unknown))
        #expect(throws: NTFSCommandPolicyError.unsafeVolume(health)) {
            try NTFSCommandPolicy.mount(readOnly: false, health: health, backend: .kernel, userID: 501, groupID: 20)
        }
    }
}

@Test func ntfsBufferReadsAndFixupsAreRecordRelative() throws {
    let record = makeMFTRecord()
    var invalidHeader = record
    invalidHeader.replaceSubrange(0..<4, with: "BAAD".utf8)
    #expect(throws: SwiftNTFSEngine.NTFSParseError.invalidMagic) {
        try SwiftNTFSEngine.parseHeader(invalidHeader)
    }
    for offset in [Int.min, -1, 1024, Int.max] {
        #expect(SwiftNTFSEngine.readU16(record, at: offset) == 0)
        #expect(SwiftNTFSEngine.readU32(record, at: offset) == 0)
        #expect(SwiftNTFSEngine.readU64(record, at: offset) == 0)
    }
    let slice = (Data([0, 1, 2]) + record).dropFirst(3)
    let result = try SwiftNTFSEngine.unpackFixups(recordData: slice)
    #expect(result[510] == 0x11)
    #expect(result[1022] == 0x33)
    for size in [Int.min, -1, 0, 1, 511, 513, 2048, Int.max] {
        #expect(throws: SwiftNTFSEngine.NTFSParseError.tornSectorWrite) {
            try SwiftNTFSEngine.unpackFixups(recordData: record, sectorSize: size)
        }
    }
    for (index, byte) in [(4, UInt8(0)), (4, 49), (5, 2), (6, 2), (6, 4)] {
        var broken = record
        broken[index] = byte
        #expect(throws: SwiftNTFSEngine.NTFSParseError.tornSectorWrite) {
            try SwiftNTFSEngine.unpackFixups(recordData: broken)
        }
    }
    #expect(throws: SwiftNTFSEngine.NTFSParseError.tornSectorWrite) {
        try SwiftNTFSEngine.unpackFixups(recordData: record.dropLast())
    }
}

@Test func ntfsRunlistsRequireCompleteRepresentableExtents() throws {
    let cases: [[UInt8]] = [
        [], [0x01, 4], [0x01, 0, 0], [0x11, 1, 0xff, 0],
        [0x01, 0x80, 0], [0x12, 0xff, 0xff, 1, 0],
        [0x08, 255, 255, 255, 255, 255, 255, 255, 127, 0x01, 1, 0],
        [0x81, 1, 255, 255, 255, 255, 255, 255, 255, 127, 0x11, 1, 1, 0],
        [0x81, 2, 255, 255, 255, 255, 255, 255, 255, 127, 0],
        [0x08, 255, 255, 255, 255, 255, 255, 255, 255, 0x01, 1, 0]
    ]
    for bytes in cases {
        #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
            try SwiftNTFSEngine.decodeRunlist(Data(bytes))
        }
    }
    let last = try SwiftNTFSEngine.decodeRunlist(Data([0x81, 1, 255, 255, 255, 255, 255, 255, 255, 127, 0]))
    #expect(last.first?.startLCN == UInt64(Int64.max))
    let positive = try SwiftNTFSEngine.decodeRunlist(Data([0x02, 0x80, 0, 0]))
    #expect(positive.first?.clusterCount == 128)
}

@Test func ntfsAttributesStayWithinTheirOwnHeaderAndUsedBytes() throws {
    var attr = Data(repeating: 0, count: 32)
    attr[0] = 0x80
    attr[4] = 32
    attr[16] = 1
    attr[20] = 24
    attr[24] = 42
    let record = makeMFTRecord(attributes: [attr])
    let parsed = try SwiftNTFSEngine.parseAttributes(from: record)
    #expect(parsed.dataAttributes.first?.residentData == Data([42]))
    // A resident length is 32 bits, not 16. Names and values may not cross
    // their own attribute, or overlap its header or the fixup array.
    let invalid: [(Int, UInt8)] = [
        (20, 48), (25, 0), (29, 0), (56 + 4, 16), (56 + 8, 2), (56 + 9, 20),
        (56 + 18, 1), (56 + 20, 8), (56 + 20, 32), (88, 0)
    ]
    for (index, byte) in invalid {
        var broken = record
        broken[index] = byte
        #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
            try SwiftNTFSEngine.parseAttributes(from: broken)
        }
    }
}

@Test func ntfsNonresidentDataPropagatesInvalidMappingPairs() throws {
    var attr = Data(repeating: 0, count: 72)
    attr[0] = 0x80
    attr[4] = 72
    attr[8] = 1
    attr[32] = 64
    attr[41] = 16 // 4096 bytes preallocated, file size still zero.
    attr[64] = 0x11
    attr[65] = 1
    attr[66] = 7
    let good = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    #expect(good.dataAttributes.first?.runs?.first?.startLCN == 7)
    for (index, byte) in [(16, UInt8(1)), (24, 1), (32, 63), (32, 72), (56, 1), (64, 0), (64, 0xff), (65, 0)] {
        var broken = attr
        broken[index] = byte
        #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
            try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [broken]))
        }
    }
}

@Test func ntfsZeroAllocationDistinguishesEmptyMappedAndContinuationExtents() throws {
    var attr = Data(repeating: 0, count: 72)
    attr[0] = 0x80
    attr[4] = 72
    attr[8] = 1
    attr[32] = 64
    attr.replaceSubrange(24..<32, with: repeatElement(UInt8.max, count: 8)) // HighestVCN = -1
    let empty = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    let stream = try #require(empty.dataAttributes.first)
    #expect(stream.runs?.isEmpty == true)
    #expect(stream.allocatedSize == 0 && stream.realSize == 0 && stream.initializedSize == 0)

    attr.replaceSubrange(24..<32, with: repeatElement(UInt8(0), count: 8))
    attr.replaceSubrange(64..<68, with: [0x11, 1, 7, 0])
    #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
        try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    }
    // The same zero size fields are undefined on a continuation extent.
    attr[16] = 5
    attr[24] = 5
    let next = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    let extent = try #require(next.dataAttributes.first)
    #expect(extent.lowestVCN == 5 && extent.runs?.first?.startLCN == 7)
    #expect(extent.allocatedSize == nil && extent.realSize == nil && extent.initializedSize == nil)
}

@Test(arguments: [false, true])
func ntfsSparseAndCompressedFirstExtentsCheckPhysicalAllocation(compressed: Bool) throws {
    var attr = Data(repeating: 0, count: 80)
    attr[0] = 0x80
    attr[4] = 80
    attr[8] = 1
    if compressed {
        attr[12] = 1
        attr[34] = 4 // 16 clusters per compression unit
    } else {
        attr[13] = 0x80
    }
    attr[24] = 31
    attr[32] = 72
    for index in [42, 50, 58] { attr[index] = 2 } // 32 logical clusters of 4096 bytes
    attr.replaceSubrange(72..<75, with: [0x01, 32, 0])
    let holes = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    #expect(holes.dataAttributes.first?.runs?.first?.isSparse == true)
    var noLogicalSpace = attr
    for index in [42, 50, 58] { noLogicalSpace[index] = 0 }
    #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
        try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [noLogicalSpace]))
    }

    // A leading hole must not hide a later physical run in the same extent.
    attr.replaceSubrange(72..<80, with: [0x01, 16, 0x11, 1, 7, 0x01, 15, 0])
    #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
        try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    }
    attr[65] = 16 // One allocated cluster.
    let mapped = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    let runs = try #require(mapped.dataAttributes.first?.runs)
    #expect(runs.map(\.startLCN) == [nil, 7, nil])
}

@Test func ntfsContinuationExtentsDoNotPublishStreamSizes() throws {
    var attr = Data(repeating: 0, count: 72)
    attr[0] = 0x80
    attr[4] = 72
    attr[8] = 1
    attr[32] = 64
    attr[41] = 16 // allocation 4096
    attr[49] = 8  // data 2048
    attr[57] = 4  // initialized 1024
    attr.replaceSubrange(64..<68, with: [0x11, 1, 7, 0])
    let first = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    let base = try #require(first.dataAttributes.first)
    #expect(base.lowestVCN == 0)
    #expect(base.allocatedSize == 4096)
    #expect(base.realSize == 2048)
    #expect(base.initializedSize == 1024)
    for index in [47, 55, 63, 49] {
        var invalid = attr
        invalid[index] = 0x80 // Negative size, or data size greater than allocation.
        #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
            try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [invalid]))
        }
    }
    attr[16] = 5
    attr[24] = 5
    attr.replaceSubrange(40..<64, with: repeatElement(UInt8.max, count: 24))
    let next = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    let extent = try #require(next.dataAttributes.first)
    #expect(extent.lowestVCN == 5)
    #expect(extent.allocatedSize == nil)
    #expect(extent.realSize == nil)
    #expect(extent.initializedSize == nil)
    #expect(extent.runs?.first?.startLCN == 7)
}

@Test func ntfsRejectsInvalidAttributeResidencyAndOverlappingMappings() throws {
    var attr = Data(repeating: 0, count: 80)
    attr[4] = 80
    attr[8] = 1
    attr[32] = 64
    attr.replaceSubrange(64..<68, with: [0x11, 1, 7, 0])
    for type: UInt8 in [0x10, 0x30, 0x60, 0x70] {
        attr[0] = type
        #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
            try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
        }
    }
    // The extra allocated-size word of a compressed first extent is not a runlist.
    attr[0] = 0x80
    attr[12] = 1
    attr[34] = 4
    attr[41] = 16
    attr[49] = 8
    attr[57] = 8
    #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
        try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    }
    attr[32] = 72
    attr.replaceSubrange(64..<72, with: [0, 16, 0, 0, 0, 0, 0, 0])
    attr.replaceSubrange(72..<76, with: [0x11, 1, 7, 0])
    let parsed = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    #expect(parsed.dataAttributes.first?.runs?.first?.startLCN == 7)
    for (index, value) in [(65, UInt8(32)), (71, 128), (49, 32)] {
        var invalid = attr
        invalid[index] = value
        #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
            try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [invalid]))
        }
    }
    attr[12] = 0
    attr[13] = 0x80 // sparse
    attr[34] = 0
    attr[65] = 0 // No physical allocation for a hole.
    attr.replaceSubrange(72..<76, with: [0x01, 1, 0, 0])
    let sparse = try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    #expect(sparse.dataAttributes.first?.runs?.first?.isSparse == true)
    attr[65] = 32
    #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
        try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    }
    attr[32] = 64
    attr.replaceSubrange(64..<68, with: [0x11, 1, 7, 0])
    #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
        try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
    }
}

@Test func ntfsRejectsTruncatedOrContradictoryMetadata() throws {
    var attr = Data(repeating: 0, count: 40)
    attr[4] = 40
    attr[16] = 11
    attr[20] = 24
    for type: UInt8 in [0x10, 0x30, 0x60, 0x70] {
        attr[0] = type
        #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
            try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [attr]))
        }
    }
    attr[0] = 0x70
    attr[16] = 12
    attr[32] = 3
    var dirty = attr
    dirty[34] = 1
    #expect(throws: SwiftNTFSEngine.NTFSParseError.corruptedAttribute) {
        try SwiftNTFSEngine.parseAttributes(from: makeMFTRecord(attributes: [dirty, attr]))
    }
}
