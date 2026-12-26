import Foundation
import RecoveryKit
import Testing

private func makeSamplePrimaryGPT(diskSectors: UInt64 = 204_800, entriesCRC: UInt32 = 0xCAFE_BABE) -> (headerData: Data, header: PartitionDoctor.GPTHeader) {
    let diskGUID = UUID(uuidString: "12345678-ABCD-EF01-2345-6789ABCDEF01")!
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

    putU32(0x0001_0000, at: 8) // Revision 1.0
    putU32(92, at: 12)          // Header size
    putU32(0, at: 16)           // CRC placeholder
    putU64(1, at: 24)           // Current LBA 1
    putU64(diskSectors - 1, at: 32) // Backup LBA
    putU64(34, at: 40)          // First usable LBA
    putU64(diskSectors - 34, at: 48) // Last usable LBA

    // Write GUID
    var u = diskGUID.uuid
    withUnsafeBytes(of: &u) { raw in
        header[56] = raw[3]; header[57] = raw[2]; header[58] = raw[1]; header[59] = raw[0]
        header[60] = raw[5]; header[61] = raw[4]; header[62] = raw[7]; header[63] = raw[6]
        for i in 8..<16 { header[56 + i] = raw[i] }
    }

    putU64(2, at: 72)           // Entries LBA
    putU32(128, at: 80)         // Number of entries
    putU32(128, at: 84)         // Entry size
    putU32(entriesCRC, at: 88) // Entries CRC

    // Compute CRC32
    let crc = PartitionDoctor.calculateCRC32(header.prefix(92))
    putU32(crc, at: 16)

    let parsed = PartitionDoctor.parseGPTHeader(header, expectedLBA: 1)!
    return (header, parsed)
}

@Test func testValidGPTHeaderParsingAndCRCCheck() {
    let (headerData, parsed) = makeSamplePrimaryGPT()

    #expect(parsed.signature == "EFI PART")
    #expect(parsed.revision == 0x0001_0000)
    #expect(parsed.currentLBA == 1)
    #expect(parsed.backupLBA == 204_799)
    #expect(parsed.firstUsableLBA == 34)
    #expect(parsed.lastUsableLBA == 204_800 - 34)
    #expect(parsed.numberOfEntries == 128)
    #expect(parsed.entriesCRC == 0xCAFE_BABE)

    // Corrupt one byte in header
    var corrupted = headerData
    corrupted[40] = 0xFF
    #expect(PartitionDoctor.parseGPTHeader(corrupted, expectedLBA: 1) == nil)
}

@Test func testRebuildBackupHeaderFromPrimary() {
    let (_, primary) = makeSamplePrimaryGPT(diskSectors: 204_800)

    let backupData = PartitionDoctor.rebuildBackupHeader(from: primary, diskSectorCount: 204_800)
    #expect(backupData.count == 512)

    let parsedBackup = PartitionDoctor.parseGPTHeader(backupData, expectedLBA: 204_799)
    #expect(parsedBackup != nil)
    #expect(parsedBackup?.currentLBA == 204_799)
    #expect(parsedBackup?.backupLBA == 1)
    #expect(parsedBackup?.firstUsableLBA == primary.firstUsableLBA)
    #expect(parsedBackup?.lastUsableLBA == primary.lastUsableLBA)
    #expect(parsedBackup?.partitionEntriesLBA == 204_800 - 33)
    #expect(parsedBackup?.diskGUID == primary.diskGUID)
    #expect(parsedBackup?.entriesCRC == primary.entriesCRC)
}

@Test func testRebuildPrimaryHeaderFromBackup() {
    let (_, primary) = makeSamplePrimaryGPT(diskSectors: 204_800)
    let backupData = PartitionDoctor.rebuildBackupHeader(from: primary, diskSectorCount: 204_800)
    let parsedBackup = PartitionDoctor.parseGPTHeader(backupData, expectedLBA: 204_799)!

    let primaryData = PartitionDoctor.rebuildPrimaryHeader(from: parsedBackup, diskSectorCount: 204_800)
    let parsedPrimary = PartitionDoctor.parseGPTHeader(primaryData, expectedLBA: 1)
    #expect(parsedPrimary != nil)
    #expect(parsedPrimary?.currentLBA == 1)
    #expect(parsedPrimary?.backupLBA == 204_799)
    #expect(parsedPrimary?.partitionEntriesLBA == 2)
    #expect(parsedPrimary?.diskGUID == primary.diskGUID)
    #expect(parsedPrimary?.entriesCRC == primary.entriesCRC)
}

@Test func testAnalyzeDetectsCorruptionAndRepairability() {
    let entries = Data(repeating: 0, count: 128 * 128)
    let (primaryData, _) = makeSamplePrimaryGPT(entriesCRC: PartitionDoctor.calculateCRC32(entries))
    let corruptBackup = Data(repeating: 0x00, count: 512)

    let analysis = PartitionDoctor.analyze(
        primarySector: primaryData,
        backupSector: corruptBackup,
        entriesData: entries,
        diskSectorCount: 204_800
    )

    #expect(analysis.primaryValid)
    #expect(!analysis.backupValid)
    #expect(analysis.isRepairable)
    #expect(analysis.primaryHeader?.currentLBA == 1)
    #expect(analysis.backupHeader == nil)
}

// MARK: - MBR Parsing Tests

@Test func testMBRParsingValidProtective() {
    var mbr = Data(repeating: 0, count: 512)
    mbr[510] = 0x55
    mbr[511] = 0xAA

    // Partition 1 at offset 446: Protective GPT
    mbr[446] = 0x00 // Non-bootable
    mbr[450] = 0xEE // Partition type 0xEE
    mbr[454] = 0x01 // Start LBA 1
    mbr[458] = 0xFF; mbr[459] = 0xFF; mbr[460] = 0xFF; mbr[461] = 0xFF // Max size

    #expect(PartitionDoctor.inspectMBR(mbr) == .validProtective)
}

@Test func testMBRParsingHybrid() {
    var mbr = Data(repeating: 0, count: 512)
    mbr[510] = 0x55
    mbr[511] = 0xAA

    // Partition 1: Protective GPT (0xEE)
    mbr[446] = 0x00
    mbr[450] = 0xEE
    mbr[454] = 0x01
    mbr[458] = 0x20

    // Partition 2: Legacy NTFS/exFAT (0x07)
    mbr[462] = 0x00
    mbr[466] = 0x07
    mbr[470] = 0x21
    mbr[474] = 0x80

    #expect(PartitionDoctor.inspectMBR(mbr) == .hybrid)
}

@Test func testMBRParsingLegacy() {
    var mbr = Data(repeating: 0, count: 512)
    mbr[510] = 0x55
    mbr[511] = 0xAA

    // Partition 1: Legacy FAT32 (0x0C)
    mbr[446] = 0x80 // Bootable
    mbr[450] = 0x0C
    mbr[454] = 0x01
    mbr[458] = 0x80

    #expect(PartitionDoctor.inspectMBR(mbr) == .legacy)
}

@Test func testMBRParsingMissingSignature() {
    var mbr = Data(repeating: 0, count: 512)
    mbr[510] = 0x00
    mbr[511] = 0x00

    #expect(PartitionDoctor.inspectMBR(mbr) == .missingSignature)
}

@Test func testMBRParsingCorrupted() {
    // Too small
    #expect(PartitionDoctor.inspectMBR(Data([0x55, 0xAA])) == .corrupted)

    // Invalid boot flag (0x42)
    var mbr = Data(repeating: 0, count: 512)
    mbr[510] = 0x55
    mbr[511] = 0xAA
    mbr[446] = 0x42
    mbr[450] = 0xEE
    mbr[454] = 0x01
    mbr[458] = 0x10
    #expect(PartitionDoctor.inspectMBR(mbr) == .corrupted)

    // Multiple 0xEE partitions
    var multiEE = Data(repeating: 0, count: 512)
    multiEE[510] = 0x55
    multiEE[511] = 0xAA
    multiEE[446] = 0x00; multiEE[450] = 0xEE; multiEE[454] = 0x01; multiEE[458] = 0x10
    multiEE[462] = 0x00; multiEE[466] = 0xEE; multiEE[470] = 0x11; multiEE[474] = 0x10
    #expect(PartitionDoctor.inspectMBR(multiEE) == .corrupted)
}

// MARK: - In-Place Repair Synthetic Disk Image Fixture Tests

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

@Test func testInPlaceRepairPrimaryFromBackupOnSyntheticDiskImage() throws {
    let (url, expectedEntriesCRC) = try createSyntheticGPTDiskImage(sectorCount: 2048)
    defer { try? FileManager.default.removeItem(at: url) }

    let fd = open(url.path, O_RDWR)
    #expect(fd >= 0)
    defer { close(fd) }

    // 1. Initial State: Valid Primary & Backup
    let initialAnalysis = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
    #expect(initialAnalysis.primaryValid)
    #expect(initialAnalysis.backupValid)
    #expect(initialAnalysis.mbrStatus == .validProtective)
    #expect(!initialAnalysis.isRepairable)
    #expect(initialAnalysis.entries.count == 1)
    #expect(initialAnalysis.entries[0].name == "TernData")
    #expect(initialAnalysis.primaryHeader?.entriesCRC == expectedEntriesCRC)

    // 2. Corrupt LBA 1 (Primary GPT Header)
    let zeroes = Data(repeating: 0, count: 512)
    let written = zeroes.withUnsafeBytes { buf in
        pwrite(fd, buf.baseAddress, 512, 512)
    }
    #expect(written == 512)
    #expect(fsync(fd) == 0)

    // 3. Verify analyze detects primary is corrupt, backup is valid, and state is repairable
    let corruptedAnalysis = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
    #expect(!corruptedAnalysis.primaryValid)
    #expect(corruptedAnalysis.backupValid)
    #expect(corruptedAnalysis.isRepairable)
    #expect(corruptedAnalysis.mbrStatus == .validProtective)

    // 4. Run 1-click in-place repair
    try PartitionDoctor.repairPrimaryFromBackup(fd: fd, diskSectorCount: 2048)

    // 5. Verify analyze confirms both headers are valid and CRC32 is restored
    let repairedAnalysis = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
    #expect(repairedAnalysis.primaryValid)
    #expect(repairedAnalysis.backupValid)
    #expect(!repairedAnalysis.isRepairable)
    #expect(repairedAnalysis.primaryHeader?.currentLBA == 1)
    #expect(repairedAnalysis.primaryHeader?.backupLBA == 2047)
    #expect(repairedAnalysis.primaryHeader?.entriesCRC == expectedEntriesCRC)
    #expect(repairedAnalysis.entries.count == 1)
    #expect(repairedAnalysis.entries[0].name == "TernData")
}

@Test func testInPlaceRepairBackupFromPrimaryOnSyntheticDiskImage() throws {
    let (url, expectedEntriesCRC) = try createSyntheticGPTDiskImage(sectorCount: 2048)
    defer { try? FileManager.default.removeItem(at: url) }

    let fd = open(url.path, O_RDWR)
    #expect(fd >= 0)
    defer { close(fd) }

    // 1. Corrupt LBA 2047 (Backup GPT Header)
    let zeroes = Data(repeating: 0, count: 512)
    let backupOffset = off_t((2048 - 1) * 512)
    let written = zeroes.withUnsafeBytes { buf in
        pwrite(fd, buf.baseAddress, 512, backupOffset)
    }
    #expect(written == 512)
    #expect(fsync(fd) == 0)

    // 2. Verify analyze detects backup corrupted, primary valid, repairable
    let corruptedAnalysis = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
    #expect(corruptedAnalysis.primaryValid)
    #expect(!corruptedAnalysis.backupValid)
    #expect(corruptedAnalysis.isRepairable)

    // 3. Run in-place repair: rebuild backup from primary
    try PartitionDoctor.repairBackupFromPrimary(fd: fd, diskSectorCount: 2048)

    // 4. Verify analyze confirms both headers valid
    let repairedAnalysis = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
    #expect(repairedAnalysis.primaryValid)
    #expect(repairedAnalysis.backupValid)
    #expect(!repairedAnalysis.isRepairable)
    #expect(repairedAnalysis.backupHeader?.currentLBA == 2047)
    #expect(repairedAnalysis.backupHeader?.backupLBA == 1)
    #expect(repairedAnalysis.backupHeader?.entriesCRC == expectedEntriesCRC)
}

@Test func testURLConvenienceRepair() throws {
    let (url, _) = try createSyntheticGPTDiskImage(sectorCount: 2048)
    defer { try? FileManager.default.removeItem(at: url) }

    // Corrupt Primary Header
    let fd = open(url.path, O_RDWR)
    #expect(fd >= 0)
    let zeroes = Data(repeating: 0, count: 512)
    _ = zeroes.withUnsafeBytes { buf in pwrite(fd, buf.baseAddress, 512, 512) }
    fsync(fd)
    close(fd)

    // Test URL-based repair
    let postRepairAnalysis = try PartitionDoctor.repair(fileURL: url)
    #expect(postRepairAnalysis.primaryValid)
    #expect(postRepairAnalysis.backupValid)
    #expect(!postRepairAnalysis.isRepairable)
    #expect(postRepairAnalysis.isSynchronized)
    #expect(postRepairAnalysis.entries.count == 1)
    #expect(postRepairAnalysis.entries[0].name == "TernData")
}

@Test func testInspectMBRMultipleEEWithLegacyReturnsCorrupted() {
    var mbr = Data(repeating: 0, count: 512)
    mbr[510] = 0x55
    mbr[511] = 0xAA

    // 2x 0xEE + 1x Legacy (0x07 NTFS)
    mbr[446] = 0x00; mbr[450] = 0xEE; mbr[454] = 0x01; mbr[458] = 0x10
    mbr[462] = 0x00; mbr[466] = 0xEE; mbr[470] = 0x11; mbr[474] = 0x10
    mbr[478] = 0x00; mbr[482] = 0x07; mbr[486] = 0x21; mbr[490] = 0x80

    #expect(PartitionDoctor.inspectMBR(mbr) == .corrupted)

    // 3x 0xEE + 1x Legacy
    mbr[494] = 0x00; mbr[498] = 0xEE; mbr[502] = 0x31; mbr[506] = 0x10
    #expect(PartitionDoctor.inspectMBR(mbr) == .corrupted)

    // 1x 0xEE + 1x Legacy -> .hybrid
    var hybridMBR = Data(repeating: 0, count: 512)
    hybridMBR[510] = 0x55; hybridMBR[511] = 0xAA
    hybridMBR[446] = 0x00; hybridMBR[450] = 0xEE; hybridMBR[454] = 0x01; hybridMBR[458] = 0x10
    hybridMBR[462] = 0x00; hybridMBR[466] = 0x07; hybridMBR[470] = 0x11; hybridMBR[474] = 0x10
    #expect(PartitionDoctor.inspectMBR(hybridMBR) == .hybrid)
}

@Test func testParseEntriesGuardBoundsValidation() {
    let dummyData = Data(repeating: 0xAA, count: 512)

    // Negative count
    #expect(PartitionDoctor.parseEntries(dummyData, count: -1, entrySize: 128) == nil)

    // Entry size below minimum 128
    #expect(PartitionDoctor.parseEntries(dummyData, count: 1, entrySize: 64) == nil)
    #expect(PartitionDoctor.parseEntries(dummyData, count: 1, entrySize: 0) == nil)
    #expect(PartitionDoctor.parseEntries(dummyData, count: 1, entrySize: -1) == nil)

    // Zero count with valid entry size -> empty array
    let zeroResult = PartitionDoctor.parseEntries(dummyData, count: 0, entrySize: 128)
    #expect(zeroResult != nil)
    #expect(zeroResult?.isEmpty == true)
}

@Test func testDynamicEntrySectorsCalculation() {
    let (_, standardPrimary) = makeSamplePrimaryGPT(diskSectors: 204_800)
    let standardBackupData = PartitionDoctor.rebuildBackupHeader(from: standardPrimary, diskSectorCount: 204_800)
    let standardBackup = PartitionDoctor.parseGPTHeader(standardBackupData, expectedLBA: 204_799)
    // 128 entries * 128 bytes = 16,384 bytes = 32 sectors -> diskSectorCount - 1 - 32 = diskSectorCount - 33
    #expect(standardBackup?.partitionEntriesLBA == 204_800 - 33)

    // Custom primary with 256 entries * 128 bytes = 32,768 bytes = 64 sectors
    let customGUID = UUID()
    let primary256 = PartitionDoctor.GPTHeader(
        signature: "EFI PART",
        revision: 0x0001_0000,
        headerSize: 92,
        headerCRC: 0x1234_5678,
        currentLBA: 1,
        backupLBA: 204_799,
        firstUsableLBA: 68,
        lastUsableLBA: 204_700,
        diskGUID: customGUID,
        partitionEntriesLBA: 2,
        numberOfEntries: 256,
        entrySizeBytes: 128,
        entriesCRC: 0xDEAD_BEEF
    )
    let backup256Data = PartitionDoctor.rebuildBackupHeader(from: primary256, diskSectorCount: 204_800)
    let backup256 = PartitionDoctor.parseGPTHeader(backup256Data, expectedLBA: 204_799)
    // 64 sectors -> diskSectorCount - 1 - 64 = diskSectorCount - 65
    #expect(backup256?.partitionEntriesLBA == 204_800 - 65)

    // Custom primary with 128 entries * 256 bytes = 32,768 bytes = 64 sectors
    let primaryOversized = PartitionDoctor.GPTHeader(
        signature: "EFI PART",
        revision: 0x0001_0000,
        headerSize: 92,
        headerCRC: 0x1234_5678,
        currentLBA: 1,
        backupLBA: 204_799,
        firstUsableLBA: 68,
        lastUsableLBA: 204_700,
        diskGUID: customGUID,
        partitionEntriesLBA: 2,
        numberOfEntries: 128,
        entrySizeBytes: 256,
        entriesCRC: 0xDEAD_BEEF
    )
    let backupOversizedData = PartitionDoctor.rebuildBackupHeader(from: primaryOversized, diskSectorCount: 204_800)
    let backupOversized = PartitionDoctor.parseGPTHeader(backupOversizedData, expectedLBA: 204_799)
    #expect(backupOversized?.partitionEntriesLBA == 204_800 - 65)
}

@Test func testAnalysisSynchronizationStatus() {
    let dummyGUID = UUID()
    let header1 = PartitionDoctor.GPTHeader(
        signature: "EFI PART", revision: 0x0001_0000, headerSize: 92, headerCRC: 1,
        currentLBA: 1, backupLBA: 2047, firstUsableLBA: 34, lastUsableLBA: 2000,
        diskGUID: dummyGUID, partitionEntriesLBA: 2, numberOfEntries: 128,
        entrySizeBytes: 128, entriesCRC: 0xAAAA_BBBB
    )
    let header2Matching = PartitionDoctor.GPTHeader(
        signature: "EFI PART", revision: 0x0001_0000, headerSize: 92, headerCRC: 2,
        currentLBA: 2047, backupLBA: 1, firstUsableLBA: 34, lastUsableLBA: 2000,
        diskGUID: dummyGUID, partitionEntriesLBA: 2014, numberOfEntries: 128,
        entrySizeBytes: 128, entriesCRC: 0xAAAA_BBBB
    )
    let header2Differing = PartitionDoctor.GPTHeader(
        signature: "EFI PART", revision: 0x0001_0000, headerSize: 92, headerCRC: 3,
        currentLBA: 2047, backupLBA: 1, firstUsableLBA: 34, lastUsableLBA: 2000,
        diskGUID: dummyGUID, partitionEntriesLBA: 2014, numberOfEntries: 128,
        entrySizeBytes: 128, entriesCRC: 0xCCCC_DDDD
    )

    let synced = PartitionDoctor.GPTAnalysis(
        primaryValid: true, backupValid: true,
        primaryHeader: header1, backupHeader: header2Matching,
        entries: [], isRepairable: false, isSynchronized: true
    )
    #expect(synced.isSynchronized)
    #expect(!synced.isRepairable)

    let desynced = PartitionDoctor.GPTAnalysis(
        primaryValid: true, backupValid: true,
        primaryHeader: header1, backupHeader: header2Differing,
        entries: [], isRepairable: false, isSynchronized: false
    )
    #expect(!desynced.isSynchronized)
    #expect(!desynced.isRepairable)

    let repairablePrimary = PartitionDoctor.GPTAnalysis(
        primaryValid: true, backupValid: false,
        primaryHeader: header1, backupHeader: nil,
        entries: [], isRepairable: true, isSynchronized: false
    )
    #expect(!repairablePrimary.isSynchronized)
    #expect(repairablePrimary.isRepairable)
}
