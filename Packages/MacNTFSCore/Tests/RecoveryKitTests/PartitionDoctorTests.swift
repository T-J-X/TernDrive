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

    let missingMBR = PartitionDoctor.analyze(
        primarySector: primaryData, backupSector: corruptBackup,
        entriesData: entries, diskSectorCount: 204_800
    )
    #expect(missingMBR.primaryValid && !missingMBR.backupValid)
    #expect(missingMBR.mbrStatus == .notExamined && !missingMBR.isRepairable)

    var mbr = Data(repeating: 0, count: 512)
    mbr[510] = 0x55
    mbr[511] = 0xAA
    mbr[450] = 0xEE
    mbr[454] = 1
    withUnsafeBytes(of: UInt32(204_799).littleEndian) { mbr.replaceSubrange(458..<462, with: $0) }
    let analysis = PartitionDoctor.analyze(
        primarySector: primaryData,
        backupSector: corruptBackup,
        entriesData: entries,
        diskSectorCount: 204_800,
        mbrSector: mbr
    )

    #expect(analysis.primaryValid)
    #expect(!analysis.backupValid)
    #expect(analysis.mbrStatus == .validProtective)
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
