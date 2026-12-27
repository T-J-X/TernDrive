#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import RecoveryKit
import Testing

@Suite("PartitionDoctor Empirical Stress Tests")
struct PartitionDoctorStressTests {

    private func createTestGPTDisk(
        sectorCount: UInt64 = 2048,
        partitionName: String = "TernData",
        numberOfEntries: UInt32 = 128
    ) throws -> (url: URL, entriesCRC: UInt32) {
        let fileURL = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("stress_gpt_\(UUID().uuidString).img")
        let totalBytes = Int(sectorCount * 512)
        var diskData = Data(repeating: 0, count: totalBytes)

        // LBA 0: Protective MBR
        diskData[510] = 0x55
        diskData[511] = 0xAA
        diskData[446] = 0x00
        diskData[450] = 0xEE
        diskData[454] = 0x01
        let sectorsLE = UInt32(min(sectorCount - 1, UInt64(UInt32.max)))
        diskData[458] = UInt8(sectorsLE & 0xFF)
        diskData[459] = UInt8((sectorsLE >> 8) & 0xFF)
        diskData[460] = UInt8((sectorsLE >> 16) & 0xFF)
        diskData[461] = UInt8((sectorsLE >> 24) & 0xFF)

        // Partition Entries
        let entriesByteCount = Int(numberOfEntries * 128)
        let entriesSectors = (entriesByteCount + 511) / 512
        var entriesData = Data(repeating: 0, count: entriesByteCount)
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

        let startLBA: UInt64 = UInt64(2 + entriesSectors)
        let endLBA: UInt64 = sectorCount - UInt64(entriesSectors) - 2
        for i in 0..<8 {
            entriesData[32 + i] = UInt8((startLBA >> (i * 8)) & 0xFF)
            entriesData[40 + i] = UInt8((endLBA >> (i * 8)) & 0xFF)
        }

        let nameUTF16 = Array(partitionName.utf16)
        for (i, unit) in nameUTF16.enumerated() {
            entriesData[56 + i * 2] = UInt8(unit & 0xFF)
            entriesData[56 + i * 2 + 1] = UInt8((unit >> 8) & 0xFF)
        }

        let entriesCRC = PartitionDoctor.calculateCRC32(entriesData)

        // Primary entries at LBA 2
        diskData.replaceSubrange(1024..<(1024 + entriesData.count), with: entriesData)

        // Backup entries at LBA sectorCount - 1 - entriesSectors
        let backupEntriesSector = sectorCount - 1 - UInt64(entriesSectors)
        let backupEntriesOffset = Int(backupEntriesSector * 512)
        diskData.replaceSubrange(backupEntriesOffset..<(backupEntriesOffset + entriesData.count), with: entriesData)

        // Helper closures
        func putU32(_ val: UInt32, into data: inout Data, at off: Int) {
            data[off] = UInt8(val & 0xFF); data[off + 1] = UInt8((val >> 8) & 0xFF)
            data[off + 2] = UInt8((val >> 16) & 0xFF); data[off + 3] = UInt8((val >> 24) & 0xFF)
        }
        func putU64(_ val: UInt64, into data: inout Data, at off: Int) {
            putU32(UInt32(val & 0xFFFF_FFFF), into: &data, at: off)
            putU32(UInt32((val >> 32) & 0xFFFF_FFFF), into: &data, at: off + 4)
        }

        let diskGUID = UUID(uuidString: "55555555-6666-7777-8888-999999999999")!
        var dU = diskGUID.uuid

        // LBA 1: Primary Header
        var primaryHeader = Data(repeating: 0, count: 512)
        primaryHeader.replaceSubrange(0..<8, with: Array("EFI PART".utf8))
        putU32(0x0001_0000, into: &primaryHeader, at: 8)
        putU32(92, into: &primaryHeader, at: 12)
        putU32(0, into: &primaryHeader, at: 16)
        putU64(1, into: &primaryHeader, at: 24)
        putU64(sectorCount - 1, into: &primaryHeader, at: 32)
        putU64(startLBA, into: &primaryHeader, at: 40)
        putU64(endLBA, into: &primaryHeader, at: 48)
        withUnsafeBytes(of: &dU) { raw in
            primaryHeader[56] = raw[3]; primaryHeader[57] = raw[2]; primaryHeader[58] = raw[1]; primaryHeader[59] = raw[0]
            primaryHeader[60] = raw[5]; primaryHeader[61] = raw[4]; primaryHeader[62] = raw[7]; primaryHeader[63] = raw[6]
            for i in 8..<16 { primaryHeader[56 + i] = raw[i] }
        }
        putU64(2, into: &primaryHeader, at: 72)
        putU32(numberOfEntries, into: &primaryHeader, at: 80)
        putU32(128, into: &primaryHeader, at: 84)
        putU32(entriesCRC, into: &primaryHeader, at: 88)
        let pCRC = PartitionDoctor.calculateCRC32(primaryHeader.prefix(92))
        putU32(pCRC, into: &primaryHeader, at: 16)
        diskData.replaceSubrange(512..<1024, with: primaryHeader)

        // LBA sectorCount - 1: Backup Header
        var backupHeader = Data(repeating: 0, count: 512)
        backupHeader.replaceSubrange(0..<8, with: Array("EFI PART".utf8))
        putU32(0x0001_0000, into: &backupHeader, at: 8)
        putU32(92, into: &backupHeader, at: 12)
        putU32(0, into: &backupHeader, at: 16)
        putU64(sectorCount - 1, into: &backupHeader, at: 24)
        putU64(1, into: &backupHeader, at: 32)
        putU64(startLBA, into: &backupHeader, at: 40)
        putU64(endLBA, into: &backupHeader, at: 48)
        withUnsafeBytes(of: &dU) { raw in
            backupHeader[56] = raw[3]; backupHeader[57] = raw[2]; backupHeader[58] = raw[1]; backupHeader[59] = raw[0]
            backupHeader[60] = raw[5]; backupHeader[61] = raw[4]; backupHeader[62] = raw[7]; backupHeader[63] = raw[6]
            for i in 8..<16 { backupHeader[56 + i] = raw[i] }
        }
        putU64(backupEntriesSector, into: &backupHeader, at: 72)
        putU32(numberOfEntries, into: &backupHeader, at: 80)
        putU32(128, into: &backupHeader, at: 84)
        putU32(entriesCRC, into: &backupHeader, at: 88)
        let bCRC = PartitionDoctor.calculateCRC32(backupHeader.prefix(92))
        putU32(bCRC, into: &backupHeader, at: 16)

        let backupOffset = Int((sectorCount - 1) * 512)
        diskData.replaceSubrange(backupOffset..<(backupOffset + 512), with: backupHeader)

        try diskData.write(to: fileURL)
        return (fileURL, entriesCRC)
    }

    // MARK: - Objective 1: Primary corrupt, backup valid -> repairPrimaryFromBackup
    @Test("Objective 1: In-place repair of corrupt Primary from valid Backup")
    func testPrimaryCorruptBackupValidRepair() throws {
        let (url, expectedEntriesCRC) = try createTestGPTDisk(sectorCount: 2048)
        defer { try? FileManager.default.removeItem(at: url) }

        let fd = open(url.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }

        // Corrupt Primary Header at LBA 1 (fill with 0xAA)
        let corruptData = Data(repeating: 0xAA, count: 512)
        _ = corruptData.withUnsafeBytes { pwrite(fd, $0.baseAddress, 512, 512) }
        fsync(fd)

        // Analyze: Primary must be corrupt, Backup must be valid, isRepairable == true
        let analysisBefore = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
        #expect(!analysisBefore.primaryValid, "Primary must be detected as invalid")
        #expect(analysisBefore.backupValid, "Backup must be valid")
        #expect(analysisBefore.isRepairable, "Disk must be reported as repairable")

        // Run repairPrimaryFromBackup
        try PartitionDoctor.repairPrimaryFromBackup(fd: fd, diskSectorCount: 2048)

        // Verify post-repair state
        let analysisAfter = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
        #expect(analysisAfter.primaryValid, "Primary must be valid after repair")
        #expect(analysisAfter.backupValid, "Backup must remain valid after repair")
        #expect(!analysisAfter.isRepairable, "Disk should no longer require repair")

        guard let p = analysisAfter.primaryHeader, let b = analysisAfter.backupHeader else {
            Issue.record("Both headers must be non-nil")
            return
        }

        #expect(p.signature == "EFI PART")
        #expect(b.signature == "EFI PART")
        #expect(p.currentLBA == 1)
        #expect(p.backupLBA == 2047)
        #expect(b.currentLBA == 2047)
        #expect(b.backupLBA == 1)
        #expect(p.entriesCRC == b.entriesCRC, "Entries CRC must match between primary and backup")
        #expect(p.entriesCRC == expectedEntriesCRC)
        #expect(p.diskGUID == b.diskGUID, "Disk GUID must match")
        #expect(analysisAfter.entries.count == 1)
        #expect(analysisAfter.entries.first?.name == "TernData")
    }

    // MARK: - Objective 2: Backup corrupt, primary valid -> repairBackupFromPrimary
    @Test("Objective 2: In-place repair of corrupt Backup from valid Primary")
    func testBackupCorruptPrimaryValidRepair() throws {
        let (url, expectedEntriesCRC) = try createTestGPTDisk(sectorCount: 2048)
        defer { try? FileManager.default.removeItem(at: url) }

        let fd = open(url.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }

        // Corrupt Backup Header at LBA 2047 (fill with 0x00)
        let corruptData = Data(repeating: 0x00, count: 512)
        let backupOffset = off_t((2048 - 1) * 512)
        _ = corruptData.withUnsafeBytes { pwrite(fd, $0.baseAddress, 512, backupOffset) }
        fsync(fd)

        // Analyze: Primary valid, Backup corrupt, isRepairable == true
        let analysisBefore = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
        #expect(analysisBefore.primaryValid, "Primary must be valid")
        #expect(!analysisBefore.backupValid, "Backup must be detected as invalid")
        #expect(analysisBefore.isRepairable, "Disk must be reported as repairable")

        // Run repairBackupFromPrimary
        try PartitionDoctor.repairBackupFromPrimary(fd: fd, diskSectorCount: 2048)

        // Verify post-repair state
        let analysisAfter = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
        #expect(analysisAfter.primaryValid, "Primary must remain valid")
        #expect(analysisAfter.backupValid, "Backup must be valid after repair")
        #expect(!analysisAfter.isRepairable, "Disk should no longer require repair")

        guard let p = analysisAfter.primaryHeader, let b = analysisAfter.backupHeader else {
            Issue.record("Both headers must be non-nil")
            return
        }

        #expect(p.entriesCRC == b.entriesCRC, "Entries CRC must match")
        #expect(b.entriesCRC == expectedEntriesCRC)
        #expect(p.diskGUID == b.diskGUID)
        #expect(b.currentLBA == 2047)
        #expect(b.backupLBA == 1)
        #expect(analysisAfter.entries.count == 1)
    }

    // MARK: - Objective 3: Desynchronized entries detection
    @Test("Objective 3: Detection of desynchronized partition entry tables")
    func testDesynchronizedEntriesDetection() throws {
        let (url, initialCRC) = try createTestGPTDisk(sectorCount: 2048, partitionName: "TernData")
        defer { try? FileManager.default.removeItem(at: url) }

        let fd = open(url.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }

        // Create a different entries table for Primary
        var newEntriesData = Data(repeating: 0, count: 128 * 128)
        let originalEntryData = try Data(contentsOf: url).subdata(in: 1024..<(1024 + 128))
        newEntriesData.replaceSubrange(0..<128, with: originalEntryData)

        let secondType = UUID(uuidString: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")!
        let secondUniq = UUID(uuidString: "B2C3D4E5-F6A7-8901-BCDE-F01234567890")!
        var sTU = secondType.uuid; var sUU = secondUniq.uuid
        withUnsafeBytes(of: &sTU) { raw in
            newEntriesData[128] = raw[3]; newEntriesData[129] = raw[2]; newEntriesData[130] = raw[1]; newEntriesData[131] = raw[0]
            newEntriesData[132] = raw[5]; newEntriesData[133] = raw[4]; newEntriesData[134] = raw[7]; newEntriesData[135] = raw[6]
            for i in 8..<16 { newEntriesData[128 + i] = raw[i] }
        }
        withUnsafeBytes(of: &sUU) { raw in
            newEntriesData[144] = raw[3]; newEntriesData[145] = raw[2]; newEntriesData[146] = raw[1]; newEntriesData[147] = raw[0]
            newEntriesData[148] = raw[5]; newEntriesData[149] = raw[4]; newEntriesData[150] = raw[7]; newEntriesData[151] = raw[6]
            for i in 8..<16 { newEntriesData[144 + i] = raw[i] }
        }
        let sStart: UInt64 = 2001; let sEnd: UInt64 = 2010
        for i in 0..<8 {
            // Make room for the second partition so the two arrays are independently valid.
            newEntriesData[40 + i] = UInt8(((sStart - 1) >> (i * 8)) & 0xFF)
            newEntriesData[128 + 32 + i] = UInt8((sStart >> (i * 8)) & 0xFF)
            newEntriesData[128 + 40 + i] = UInt8((sEnd >> (i * 8)) & 0xFF)
        }
        let sName = Array("SecondPart".utf16)
        for (i, u) in sName.enumerated() {
            newEntriesData[128 + 56 + i * 2] = UInt8(u & 0xFF)
            newEntriesData[128 + 56 + i * 2 + 1] = UInt8((u >> 8) & 0xFF)
        }

        let newEntriesCRC = PartitionDoctor.calculateCRC32(newEntriesData)
        #expect(newEntriesCRC != initialCRC)

        // Write new entries to Primary entries location (offset 1024)
        _ = newEntriesData.withUnsafeBytes { pwrite(fd, $0.baseAddress, newEntriesData.count, 1024) }

        // Read and update Primary Header with new entriesCRC and recompute headerCRC
        var pHeader = try Data(contentsOf: url).subdata(in: 512..<1024)
        pHeader[88] = UInt8(newEntriesCRC & 0xFF)
        pHeader[89] = UInt8((newEntriesCRC >> 8) & 0xFF)
        pHeader[90] = UInt8((newEntriesCRC >> 16) & 0xFF)
        pHeader[91] = UInt8((newEntriesCRC >> 24) & 0xFF)
        pHeader[16] = 0; pHeader[17] = 0; pHeader[18] = 0; pHeader[19] = 0
        let newHCRC = PartitionDoctor.calculateCRC32(pHeader.prefix(92))
        pHeader[16] = UInt8(newHCRC & 0xFF)
        pHeader[17] = UInt8((newHCRC >> 8) & 0xFF)
        pHeader[18] = UInt8((newHCRC >> 16) & 0xFF)
        pHeader[19] = UInt8((newHCRC >> 24) & 0xFF)
        _ = pHeader.withUnsafeBytes { pwrite(fd, $0.baseAddress, 512, 512) }
        fsync(fd)

        // Primary has entriesCRC = newEntriesCRC, Backup has entriesCRC = initialCRC
        let analysis = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)

        #expect(analysis.primaryValid)
        #expect(analysis.backupValid)
        #expect(analysis.primaryHeader != nil)
        #expect(analysis.backupHeader != nil)

        #expect(!analysis.isSynchronized)
        #expect(analysis.entries.isEmpty && analysis.verifiedRecordCount == nil)
        #expect(!analysis.isRepairable)
        let before = try Data(contentsOf: url)
        #expect(throws: PartitionDoctor.PartitionDoctorError.notRepairable) {
            try PartitionDoctor.repairPrimaryFromBackup(fd: fd, diskSectorCount: 2048)
        }
        #expect(throws: PartitionDoctor.PartitionDoctorError.notRepairable) {
            try PartitionDoctor.repairBackupFromPrimary(fd: fd, diskSectorCount: 2048)
        }
        #expect(try Data(contentsOf: url) == before)

        // Verification: Entries are desynchronized because entriesCRC differs
        let primaryCRC = analysis.primaryHeader?.entriesCRC
        let backupCRC = analysis.backupHeader?.entriesCRC
        #expect(primaryCRC != backupCRC, "Desynchronization verified: Primary CRC \(String(format: "%08X", primaryCRC ?? 0)) != Backup CRC \(String(format: "%08X", backupCRC ?? 0))")
    }

    // MARK: - Objective 3B: Corrupted partition entries array behavior
    @Test("Objective 3B: Primary partition entries corrupted on disk while header is intact")
    func testPrimaryEntriesCorruptedBehavior() throws {
        let (url, _) = try createTestGPTDisk(sectorCount: 2048)
        defer { try? FileManager.default.removeItem(at: url) }

        let fd = open(url.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }

        // Corrupt LBA 2 (first sector of Primary entries) with a byte flip
        var corruptByte: UInt8 = 0xFF
        _ = withUnsafeBytes(of: &corruptByte) { pwrite(fd, $0.baseAddress, 1, 1024 + 10) }
        fsync(fd)

        let analysis = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
        // Backup entries are intact, so entries array was recovered from backup
        #expect(analysis.backupValid)
        #expect(analysis.entries.count == 1)
        #expect(analysis.entries.first?.name == "TernData")

        // Direct repairPrimaryFromBackup restores the corrupted LBA 2 entries from backup
        try PartitionDoctor.repairPrimaryFromBackup(fd: fd, diskSectorCount: 2048)

        // After direct repair, re-read confirms entries are restored
        let repaired = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
        #expect(repaired.primaryValid)
        #expect(repaired.backupValid)
        #expect(repaired.entries.count == 1)
    }

    // MARK: - Objective 4: Both corrupted -> isRepairable == false
    @Test("Objective 4: Both Primary and Backup corrupted -> graceful rejection without crash")
    func testBothCorruptedGracefulRejection() throws {
        let (url, _) = try createTestGPTDisk(sectorCount: 2048)
        defer { try? FileManager.default.removeItem(at: url) }

        let fd = open(url.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }

        // Corrupt both Primary (LBA 1) and Backup (LBA 2047)
        let zeroes = Data(repeating: 0, count: 512)
        _ = zeroes.withUnsafeBytes { pwrite(fd, $0.baseAddress, 512, 512) }
        _ = zeroes.withUnsafeBytes { pwrite(fd, $0.baseAddress, 512, off_t((2048 - 1) * 512)) }
        fsync(fd)

        // Analyze: both invalid, isRepairable == false
        let analysis = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
        #expect(!analysis.primaryValid, "Primary must be invalid")
        #expect(!analysis.backupValid, "Backup must be invalid")
        #expect(!analysis.isRepairable, "Disk must NOT be repairable when both are corrupted")
        #expect(analysis.primaryHeader == nil)
        #expect(analysis.backupHeader == nil)
        #expect(analysis.entries.isEmpty)

        // Attempting repair should throw notRepairable, NOT crash
        #expect(throws: PartitionDoctor.PartitionDoctorError.notRepairable) {
            try PartitionDoctor.repair(fileURL: url)
        }

        #expect(throws: PartitionDoctor.PartitionDoctorError.invalidSignature) {
            try PartitionDoctor.repairPrimaryFromBackup(fd: fd, diskSectorCount: 2048)
        }

        #expect(throws: PartitionDoctor.PartitionDoctorError.invalidSignature) {
            try PartitionDoctor.repairBackupFromPrimary(fd: fd, diskSectorCount: 2048)
        }
    }

    // MARK: - Adversarial: Sector Corruptions & Geometry
    @Test("Adversarial: Invalid disk geometry (< 34 sectors)")
    func testInvalidDiskGeometry() throws {
        let fileURL = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("adversarial_tiny_\(UUID().uuidString).img")
        let smallData = Data(repeating: 0, count: 33 * 512)
        try smallData.write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let fd = open(fileURL.path, O_RDONLY)
        #expect(fd >= 0)
        defer { close(fd) }

        #expect(throws: PartitionDoctor.PartitionDoctorError.invalidGeometry) {
            _ = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 33)
        }

        #expect(throws: PartitionDoctor.PartitionDoctorError.invalidGeometry) {
            try PartitionDoctor.repairPrimaryFromBackup(fd: fd, diskSectorCount: 33)
        }

        #expect(throws: PartitionDoctor.PartitionDoctorError.invalidGeometry) {
            try PartitionDoctor.repairBackupFromPrimary(fd: fd, diskSectorCount: 33)
        }
    }

    @Test("Adversarial: Truncated disk image during repair")
    func testTruncatedDiskImage() throws {
        let fileURL = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("adversarial_truncated_\(UUID().uuidString).img")
        let truncatedData = Data(repeating: 0, count: 100)
        try truncatedData.write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        #expect(throws: PartitionDoctor.PartitionDoctorError.self) {
            _ = try PartitionDoctor.repair(fileURL: fileURL)
        }
    }

    @Test("Adversarial: Header size tampering (headerSize > 512 or < 92)")
    func testTamperedHeaderSize() throws {
        let (url, _) = try createTestGPTDisk(sectorCount: 2048)
        defer { try? FileManager.default.removeItem(at: url) }

        let fd = open(url.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }

        // Set header size to 600 at byte 12
        var badSize: UInt32 = 600
        _ = withUnsafeBytes(of: &badSize) { pwrite(fd, $0.baseAddress, 4, 512 + 12) }
        fsync(fd)

        let analysis = try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048)
        #expect(!analysis.primaryValid)
        #expect(analysis.backupValid)
        #expect(analysis.isRepairable)
    }

    @Test(arguments: [129, 256])
    func testVariableLengthArrayPreservesPaddingAndPayload(count: Int) throws {
        let (url, _) = try createTestGPTDisk(numberOfEntries: UInt32(count))
        defer { try? FileManager.default.removeItem(at: url) }
        let byteCount = count * 128
        let sectors = (byteCount + 511) / 512
        let offset = (2047 - sectors) * 512
        var original = try Data(contentsOf: url)
        original[offset - 1] = 0x77
        if byteCount % 512 != 0 { original[offset + byteCount] = 0x31 }
        var damaged = original
        damaged.resetBytes(in: offset..<(offset + byteCount))
        damaged.resetBytes(in: (2047 * 512)..<damaged.count)
        try damaged.write(to: url)
        let review = try PartitionDoctor.analyze(fileURL: url)
        try #require(review.isRepairable)
        let result = try PartitionDoctor.repair(fileURL: url, expected: review)
        #expect(result.isSynchronized)
        #expect(try Data(contentsOf: url) == original)
    }
}
