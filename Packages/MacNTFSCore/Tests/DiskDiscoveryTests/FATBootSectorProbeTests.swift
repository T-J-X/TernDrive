import DiskDomain
import Foundation
import Testing
@testable import DiskDiscovery

func fat16BootSector() -> Data {
    var bytes = Data(repeating: 0, count: 512)
    func u16(_ value: UInt16, _ offset: Int) { bytes[offset] = UInt8(value & 255); bytes[offset + 1] = UInt8(value >> 8) }
    bytes[0] = 0xEB; bytes[2] = 0x90
    u16(512, 11); bytes[13] = 2; u16(1, 14); bytes[16] = 2; u16(512, 17)
    bytes[21] = 0xF8; u16(128, 22)
    bytes[34] = 1 // 65,536 sectors in BPB_TotSec32.
    bytes[38] = 0x29; bytes[510] = 0x55; bytes[511] = 0xAA
    return bytes
}

private func fat32BootSector(
    bytesPerSector: UInt16 = 512,
    sectorsPerCluster: UInt8 = 8,
    reservedSectors: UInt16 = 32,
    numberOfFATs: UInt8 = 2,
    totalSectors32: UInt32 = 2_000_000,
    sectorsPerFAT32: UInt32 = 2000,
    rootCluster: UInt32 = 2,
    volumeSerialNumber: UInt32 = 0x12345678,
    volumeLabel: String = "TERNDRIVE  ",
    filesystemType: String = "FAT32   "
) -> Data {
    var bytes = Data(repeating: 0, count: 512)
    func u16(_ value: UInt16, _ offset: Int) {
        bytes[offset] = UInt8(value & 255)
        bytes[offset + 1] = UInt8(value >> 8)
    }
    func u32(_ value: UInt32, _ offset: Int) {
        u16(UInt16(value & 0xFFFF), offset)
        u16(UInt16(value >> 16), offset + 2)
    }

    bytes[0] = 0xEB; bytes[1] = 0x58; bytes[2] = 0x90
    let oem = Array("MSWIN4.1".utf8)
    bytes.replaceSubrange(3..<11, with: oem)

    u16(bytesPerSector, 11)
    bytes[13] = sectorsPerCluster
    u16(reservedSectors, 14)
    bytes[16] = numberOfFATs
    u16(0, 17) // Root entries must be 0 for FAT32
    u16(0, 19) // TotSec16 must be 0 for FAT32
    bytes[21] = 0xF8 // Media descriptor
    u16(0, 22) // FATSz16 must be 0 for FAT32
    u32(totalSectors32, 32)
    u32(sectorsPerFAT32, 36)
    u16(0, 42) // FSVer = 0
    u32(rootCluster, 44)
    u16(1, 48) // FSInfo
    u16(6, 50) // BkBoot
    bytes[66] = 0x29 // BootSig
    u32(volumeSerialNumber, 67)

    let lab = Array(volumeLabel.utf8.prefix(11))
    bytes.replaceSubrange(71..<(71 + lab.count), with: lab)

    let fs = Array(filesystemType.utf8.prefix(8))
    bytes.replaceSubrange(82..<(82 + fs.count), with: fs)

    bytes[510] = 0x55
    bytes[511] = 0xAA
    return bytes
}

func exfatBootSector(
    volumeLength: UInt64 = 2_097_152,
    fatOffset: UInt32 = 128,
    fatLength: UInt32 = 4096,
    clusterHeapOffset: UInt32 = 8192,
    clusterCount: UInt32 = 261_120,
    firstClusterOfRootDir: UInt32 = 2,
    volumeSerialNumber: UInt32 = 0x98765432,
    volumeFlags: UInt16 = 0x0000,
    bytesPerSectorShift: UInt8 = 9,
    sectorsPerClusterShift: UInt8 = 3,
    numberOfFATs: UInt8 = 1,
    percentInUse: UInt8 = 25
) -> Data {
    var bytes = Data(repeating: 0, count: 512)
    func u16(_ value: UInt16, _ offset: Int) {
        bytes[offset] = UInt8(value & 255)
        bytes[offset + 1] = UInt8(value >> 8)
    }
    func u32(_ value: UInt32, _ offset: Int) {
        u16(UInt16(value & 0xFFFF), offset)
        u16(UInt16(value >> 16), offset + 2)
    }
    func u64(_ value: UInt64, _ offset: Int) {
        u32(UInt32(value & 0xFFFF_FFFF), offset)
        u32(UInt32(value >> 32), offset + 4)
    }

    bytes[0] = 0xEB; bytes[1] = 0x76; bytes[2] = 0x90
    bytes.replaceSubrange(3..<11, with: Array("EXFAT   ".utf8))

    u64(2048, 64) // PartitionOffset
    u64(volumeLength, 72)
    u32(fatOffset, 80)
    u32(fatLength, 84)
    u32(clusterHeapOffset, 88)
    u32(clusterCount, 92)
    u32(firstClusterOfRootDir, 96)
    u32(volumeSerialNumber, 100)
    u16(0x0100, 104) // FileSystemRevision
    u16(volumeFlags, 106)
    bytes[108] = bytesPerSectorShift
    bytes[109] = sectorsPerClusterShift
    bytes[110] = numberOfFATs
    bytes[111] = 0x80 // DriveSelect
    bytes[112] = percentInUse

    bytes[510] = 0x55
    bytes[511] = 0xAA
    return bytes
}

@Test func FATProbeRequiresConsistentGeometryAndTableCapacity() {
    let valid = fat16BootSector()
    #expect(FATBootSectorProbe.recognize(valid, partitionSizeBytes: 33_554_432) == .fat16)
    let prefixed = Data(repeating: 0, count: 512) + valid
    #expect(FATBootSectorProbe.recognize(prefixed.dropFirst(512), partitionSizeBytes: 33_554_432) == .fat16)
    #expect(FATBootSectorProbe.recognize(valid, partitionSizeBytes: 1_048_576) == nil)
    var smallTable = valid; smallTable[22] = 1
    #expect(FATBootSectorProbe.recognize(smallTable, partitionSizeBytes: 33_554_432) == nil)
    var badCluster = valid; badCluster[13] = 3
    #expect(FATBootSectorProbe.recognize(badCluster, partitionSizeBytes: 33_554_432) == nil)
    var competingSizes = valid; competingSizes[19] = 1
    #expect(FATBootSectorProbe.recognize(competingSizes, partitionSizeBytes: 33_554_432) == nil)
}

@Test func FATMagicOrLabelAloneCannotResolveBackupUncertainty() {
    var bytes = Data(repeating: 0, count: 512)
    bytes[510] = 0x55; bytes[511] = 0xAA
    bytes.replaceSubrange(54..<62, with: Array("FAT16   ".utf8))
    #expect(FATBootSectorProbe.recognize(bytes, partitionSizeBytes: 33_554_432) == nil)
    #expect(FATBootSectorProbe.recognize(Data(), partitionSizeBytes: 33_554_432) == nil)
}

@Test func testFAT32BPBInspectionAndTelemetry() {
    let valid = fat32BootSector()
    #expect(FATBootSectorProbe.recognize(valid, partitionSizeBytes: 2_000_000_000) == .fat32)

    guard let geo = FATBootSectorProbe.inspectFAT32(valid, partitionSizeBytes: 2_000_000_000) else {
        Issue.record("Expected valid FAT32 geometry")
        return
    }

    #expect(geo.bytesPerSector == 512)
    #expect(geo.sectorsPerCluster == 8)
    #expect(geo.clusterSizeBytes == 4096)
    #expect(geo.reservedSectors == 32)
    #expect(geo.numberOfFATs == 2)
    #expect(geo.rootCluster == 2)
    #expect(geo.totalSectors == 2_000_000)
    #expect(geo.sectorsPerFAT == 2000)
    #expect(geo.clusterCount == 249_496)
    #expect(geo.volumeSizeBytes == 1_024_000_000)
    #expect(geo.volumeSerialNumber == 0x12345678)
    #expect(geo.volumeLabel == "TERNDRIVE")
    #expect(geo.filesystemType == "FAT32")
    #expect(geo.mediaDescriptor == 0xF8)
    #expect(geo.fsInfoSector == 1)
    #expect(geo.backupBootSector == 6)

    #expect(FATBootSectorProbe.inspect(valid, partitionSizeBytes: 2_000_000_000) == .fat32(geo))

    // Varied geometry: 4096-byte sectors, 1 sector per cluster
    let largeSector = fat32BootSector(
        bytesPerSector: 4096,
        sectorsPerCluster: 1,
        reservedSectors: 32,
        numberOfFATs: 2,
        totalSectors32: 200_000,
        sectorsPerFAT32: 300,
        volumeLabel: "FLASH_4K   "
    )
    guard let largeGeo = FATBootSectorProbe.inspectFAT32(largeSector, partitionSizeBytes: 2_000_000_000) else {
        Issue.record("Expected valid 4096-byte sector FAT32 geometry")
        return
    }
    #expect(largeGeo.bytesPerSector == 4096)
    #expect(largeGeo.sectorsPerCluster == 1)
    #expect(largeGeo.clusterSizeBytes == 4096)
    #expect(largeGeo.volumeLabel == "FLASH_4K")
}

@Test func fat32ActiveTableSelectorRequiresAnExistingFAT() {
    let size: UInt64 = 1_024_000_000
    for tables in [UInt8(1), 2] {
        var header = fat32BootSector(numberOfFATs: tables)
        for selector in UInt8(0)...15 {
            header[40] = 0x80 | selector
            let geometry = FATBootSectorProbe.inspectFAT32(header, partitionSizeBytes: size)
            let kind = FATBootSectorProbe.recognize(header, partitionSizeBytes: size)
            if selector < tables {
                #expect(geometry?.numberOfFATs == tables)
                #expect(kind == .fat32)
            } else {
                #expect(geometry == nil)
                #expect(kind == nil)
            }
        }
    }
}

@Test func fat32MirroringIgnoresSelectorAndPreservesFAT16() throws {
    let size: UInt64 = 1_024_000_000
    for tables in [UInt8(1), 2] {
        var header = fat32BootSector(numberOfFATs: tables)
        let expected = try #require(FATBootSectorProbe.inspectFAT32(header, partitionSizeBytes: size))
        for selector in UInt8(0)...15 {
            header[40] = selector
            #expect(FATBootSectorProbe.inspectFAT32(header, partitionSizeBytes: size) == expected)
            #expect(FATBootSectorProbe.recognize(header, partitionSizeBytes: size) == .fat32)
        }
        // Reserved bits do not select a table or disable mirroring.
        header[40] = 0x7f
        header[41] = 0x80
        #expect(FATBootSectorProbe.inspectFAT32(header, partitionSizeBytes: size) == expected)
        #expect(FATBootSectorProbe.recognize(header, partitionSizeBytes: size) == .fat32)
    }

    // In a FAT16 extended BPB these bytes belong to the volume serial number.
    var fat16 = fat16BootSector()
    fat16[40] = 0x8f
    fat16[41] = 0xff
    #expect(FATBootSectorProbe.inspectFAT32(fat16) == nil)
    #expect(FATBootSectorProbe.recognize(fat16, partitionSizeBytes: 33_554_432) == .fat16)
}

@Test func testExFATVBRInspectionCleanAndDirty() {
    let cleanSector = exfatBootSector(volumeFlags: 0x0000)
    #expect(FATBootSectorProbe.recognize(cleanSector, partitionSizeBytes: 2_000_000_000) == .exfat)

    guard let cleanGeo = FATBootSectorProbe.inspectExFAT(cleanSector, partitionSizeBytes: 2_000_000_000) else {
        Issue.record("Expected valid exFAT geometry")
        return
    }

    #expect(cleanGeo.isClean == true)
    #expect(cleanGeo.isDirty == false)
    #expect(cleanGeo.bytesPerSector == 512)
    #expect(cleanGeo.sectorsPerCluster == 8)
    #expect(cleanGeo.clusterSizeBytes == 4096)
    #expect(cleanGeo.fatOffsetSectors == 128)
    #expect(cleanGeo.fatLengthSectors == 4096)
    #expect(cleanGeo.clusterHeapOffsetSectors == 8192)
    #expect(cleanGeo.clusterCount == 261_120)
    #expect(cleanGeo.firstClusterOfRootDir == 2)
    #expect(cleanGeo.volumeSerialNumber == 0x98765432)
    #expect(cleanGeo.filesystemRevision == 0x0100)
    #expect(cleanGeo.percentInUse == 25)
    #expect(cleanGeo.numberOfFATs == 1)
    #expect(cleanGeo.totalSectors == 2_097_152)
    #expect(cleanGeo.volumeSizeBytes == 1_073_741_824)

    #expect(FATBootSectorProbe.inspect(cleanSector, partitionSizeBytes: 2_000_000_000) == .exfat(cleanGeo))

    // Active FAT 1 requires two distinct, non-overlapping tables.
    #expect(FATBootSectorProbe.inspectExFAT(exfatBootSector(volumeFlags: 1)) == nil)
    let secondTable = exfatBootSector(fatLength: 2048, volumeFlags: 1, numberOfFATs: 2)
    let active = FATBootSectorProbe.inspectExFAT(secondTable)
    #expect(active?.activeFATIndex == 1)
    #expect(active?.isClean == true)
    #expect(active?.isDirty == false)

    // VolumeDirty (0x0002)
    let dirtyFlag2 = exfatBootSector(volumeFlags: 0x0002)
    guard let dirtyGeo2 = FATBootSectorProbe.inspectExFAT(dirtyFlag2, partitionSizeBytes: 2_000_000_000) else {
        Issue.record("Expected valid exFAT geometry for flag 0x0002")
        return
    }
    #expect(dirtyGeo2.isClean == false)
    #expect(dirtyGeo2.isDirty == true)

    // Combined active/dirty (0x0003)
    let dirtyFlag3 = exfatBootSector(fatLength: 2048, volumeFlags: 0x0003, numberOfFATs: 2)
    guard let dirtyGeo3 = FATBootSectorProbe.inspectExFAT(dirtyFlag3, partitionSizeBytes: 2_000_000_000) else {
        Issue.record("Expected valid exFAT geometry for flag 0x0003")
        return
    }
    #expect(dirtyGeo3.isClean == false)
    #expect(dirtyGeo3.isDirty == true)
}

@Test func testFAT32BPBCorruptionsAndBoundaries() {
    let valid = fat32BootSector()

    // Corrupted signature
    var badSig = valid
    badSig[511] = 0x00
    #expect(FATBootSectorProbe.inspectFAT32(badSig, partitionSizeBytes: 2_000_000_000) == nil)

    // Corrupted jump opcode
    var badJump = valid
    badJump[0] = 0x00
    #expect(FATBootSectorProbe.inspectFAT32(badJump, partitionSizeBytes: 2_000_000_000) == nil)

    // Invalid sector size (not 512, 1024, 2048, 4096)
    var badSectorSize = valid
    badSectorSize[11] = 0x00; badSectorSize[12] = 0x01 // 256 bytes
    #expect(FATBootSectorProbe.inspectFAT32(badSectorSize, partitionSizeBytes: 2_000_000_000) == nil)

    // Non-power-of-2 sectors per cluster (e.g. 3)
    var badClusterSectors = valid
    badClusterSectors[13] = 3
    #expect(FATBootSectorProbe.inspectFAT32(badClusterSectors, partitionSizeBytes: 2_000_000_000) == nil)

    // Non-zero root entries for FAT32
    var nonZeroRoot = valid
    nonZeroRoot[17] = 0x20
    #expect(FATBootSectorProbe.inspectFAT32(nonZeroRoot, partitionSizeBytes: 2_000_000_000) == nil)

    // Non-zero 16-bit total sectors for FAT32
    var nonZeroTot16 = valid
    nonZeroTot16[19] = 0x10
    #expect(FATBootSectorProbe.inspectFAT32(nonZeroTot16, partitionSizeBytes: 2_000_000_000) == nil)

    // Non-zero 16-bit FAT size for FAT32
    var nonZeroFATSz16 = valid
    nonZeroFATSz16[22] = 0x80
    #expect(FATBootSectorProbe.inspectFAT32(nonZeroFATSz16, partitionSizeBytes: 2_000_000_000) == nil)

    // Zero 32-bit FAT size
    var zeroFATSz32 = valid
    zeroFATSz32[36] = 0; zeroFATSz32[37] = 0; zeroFATSz32[38] = 0; zeroFATSz32[39] = 0
    #expect(FATBootSectorProbe.inspectFAT32(zeroFATSz32, partitionSizeBytes: 2_000_000_000) == nil)

    // Non-zero FS version
    var badFSVer = valid
    badFSVer[42] = 1
    #expect(FATBootSectorProbe.inspectFAT32(badFSVer, partitionSizeBytes: 2_000_000_000) == nil)

    // Invalid boot signature byte (not 0x28 or 0x29)
    var badBootSig = valid
    badBootSig[66] = 0x00
    #expect(FATBootSectorProbe.inspectFAT32(badBootSig, partitionSizeBytes: 2_000_000_000) == nil)

    // Partition size smaller than volume size
    #expect(FATBootSectorProbe.inspectFAT32(valid, partitionSizeBytes: 100_000) == nil)
}

@Test func testExFATVBRCorruptionsAndBoundaries() {
    let valid = exfatBootSector()

    // Non-zero in MustBeZero 53-byte region (offset 11..<64)
    var nonZeroMBZ = valid
    nonZeroMBZ[20] = 0xFF
    #expect(FATBootSectorProbe.inspectExFAT(nonZeroMBZ, partitionSizeBytes: 2_000_000_000) == nil)

    // Bad OEM string
    var badOEM = valid
    badOEM.replaceSubrange(3..<11, with: Array("NTFS    ".utf8))
    #expect(FATBootSectorProbe.inspectExFAT(badOEM, partitionSizeBytes: 2_000_000_000) == nil)

    // Invalid jump instruction
    var badJump = valid
    badJump[1] = 0x58
    #expect(FATBootSectorProbe.inspectExFAT(badJump, partitionSizeBytes: 2_000_000_000) == nil)

    // Out-of-range sector shift (< 9)
    var smallSectorShift = valid
    smallSectorShift[108] = 8
    #expect(FATBootSectorProbe.inspectExFAT(smallSectorShift, partitionSizeBytes: 2_000_000_000) == nil)

    // Out-of-range sector shift (> 12)
    var largeSectorShift = valid
    largeSectorShift[108] = 13
    #expect(FATBootSectorProbe.inspectExFAT(largeSectorShift, partitionSizeBytes: 2_000_000_000) == nil)

    // Cluster shift sum out of range (N + M > 25)
    var hugeClusterShift = valid
    hugeClusterShift[108] = 12
    hugeClusterShift[109] = 14 // 12 + 14 = 26 > 25
    #expect(FATBootSectorProbe.inspectExFAT(hugeClusterShift, partitionSizeBytes: 2_000_000_000) == nil)

    // Number of FATs not 1 or 2
    var badNumFATs = valid
    badNumFATs[110] = 3
    #expect(FATBootSectorProbe.inspectExFAT(badNumFATs, partitionSizeBytes: 2_000_000_000) == nil)

    // FatOffset < 24
    var smallFatOffset = valid
    smallFatOffset[80] = 16; smallFatOffset[81] = 0
    #expect(FATBootSectorProbe.inspectExFAT(smallFatOffset, partitionSizeBytes: 2_000_000_000) == nil)

    // ClusterHeapOffset preceding FAT end
    var badHeapOffset = valid
    badHeapOffset[88] = 100; badHeapOffset[89] = 0 // < 128 + 4096
    #expect(FATBootSectorProbe.inspectExFAT(badHeapOffset, partitionSizeBytes: 2_000_000_000) == nil)

    // Zero volume length
    var zeroVolLen = valid
    for i in 72..<80 { zeroVolLen[i] = 0 }
    #expect(FATBootSectorProbe.inspectExFAT(zeroVolLen, partitionSizeBytes: 2_000_000_000) == nil)

    // Zero cluster count
    var zeroClusters = valid
    for i in 92..<96 { zeroClusters[i] = 0 }
    #expect(FATBootSectorProbe.inspectExFAT(zeroClusters, partitionSizeBytes: 2_000_000_000) == nil)

    // First cluster of root dir < 2
    var badRootDirClus = valid
    badRootDirClus[96] = 1; badRootDirClus[97] = 0; badRootDirClus[98] = 0; badRootDirClus[99] = 0
    #expect(FATBootSectorProbe.inspectExFAT(badRootDirClus, partitionSizeBytes: 2_000_000_000) == nil)

    // Non-zero in 7-byte reserved region (offset 113..<120)
    var nonZeroReserved = valid
    nonZeroReserved[115] = 0x01
    #expect(FATBootSectorProbe.inspectExFAT(nonZeroReserved, partitionSizeBytes: 2_000_000_000) == nil)

    // Partition size smaller than volume size
    #expect(FATBootSectorProbe.inspectExFAT(valid, partitionSizeBytes: 100_000) == nil)
}

@Test func testFATBootSectorProbeFileAndDescriptorInspection() throws {
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // Test FAT32 file and descriptor inspection
    let fat32File = tempDir.appendingPathComponent("fat32.img")
    let fat32Data = fat32BootSector()
    try fat32Data.write(to: fat32File)

    guard let probedFat32 = FATBootSectorProbe.inspect(fileURL: fat32File) else {
        Issue.record("Expected FATBootSectorProbe to inspect fileURL")
        return
    }
    #expect(probedFat32.filesystemKind == .fat32)
    #expect(probedFat32.clusterSizeBytes == 4096)
    #expect(probedFat32.bytesPerSector == 512)

    let fd32 = open(fat32File.path, O_RDONLY)
    #expect(fd32 >= 0)
    if fd32 >= 0 {
        defer { close(fd32) }
        guard let probedFd = FATBootSectorProbe.inspect(fd: fd32) else {
            Issue.record("Expected FATBootSectorProbe to inspect fd")
            return
        }
        #expect(probedFd.filesystemKind == .fat32)
    }

    let link = tempDir.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fat32File)
    #expect(FATBootSectorProbe.inspect(fileURL: link) == nil)
    #expect(FATBootSectorProbe.inspect(fileURL: tempDir) == nil)
    let remote = try #require(URL(string: "https://example.invalid" + fat32File.path))
    #expect(FATBootSectorProbe.inspect(fileURL: remote) == nil)

    // Test exFAT file inspection
    let exfatFile = tempDir.appendingPathComponent("exfat.img")
    let exfatData = exfatBootSector()
    try exfatData.write(to: exfatFile)

    guard let probedExfat = FATBootSectorProbe.inspect(fileURL: exfatFile) else {
        Issue.record("Expected FATBootSectorProbe to inspect exFAT fileURL")
        return
    }
    #expect(probedExfat.filesystemKind == .exfat)
    #expect(probedExfat.clusterSizeBytes == 4096)
    #expect(probedExfat.bytesPerSector == 512)
}

@Test func testSwift6ConcurrencyAndSendableSafety() async {
    let fat32 = fat32BootSector()
    let exfat = exfatBootSector()

    await withTaskGroup(of: FilesystemKind?.self) { group in
        for _ in 0..<10 {
            group.addTask {
                FATBootSectorProbe.recognize(fat32, partitionSizeBytes: 2_000_000_000)
            }
            group.addTask {
                FATBootSectorProbe.recognize(exfat, partitionSizeBytes: 2_000_000_000)
            }
        }
        for await result in group {
            #expect(result == .fat32 || result == .exfat)
        }
    }
}

@Test func fatRecognitionNeedsIndependentBounds() {
    for header in [fat16BootSector(), fat32BootSector(), exfatBootSector()] {
        #expect(FATBootSectorProbe.inspect(header, partitionSizeBytes: 0) != nil)
        #expect(FATBootSectorProbe.recognize(header, partitionSizeBytes: 0) == nil)
        #expect(FATBootSectorProbe.recognize(header, partitionSizeBytes: 511) == nil)
    }
    let tooManyClusters = fat32BootSector(
        sectorsPerCluster: 1, totalSectors32: 300_000_000, sectorsPerFAT32: 3_000_000)
    #expect(FATBootSectorProbe.inspectFAT32(tooManyClusters) == nil)
}

@Test func exfatRejectsInvalidUsageRevisionAndHeapGeometry() {
    for usage in UInt8.min...UInt8.max {
        let parsed = FATBootSectorProbe.inspectExFAT(exfatBootSector(percentInUse: usage))
        #expect((parsed != nil) == (usage <= 100 || usage == 0xff))
        #expect(parsed?.reportedUsagePercent == (usage <= 100 ? usage : nil))
    }
    for (offset, byte) in [(104, UInt8(100)), (105, 0), (105, 2)] {
        var header = exfatBootSector()
        header[offset] = byte
        #expect(FATBootSectorProbe.inspectExFAT(header) == nil)
    }
    #expect(FATBootSectorProbe.inspectExFAT(exfatBootSector(clusterCount: 261_119)) == nil)
    #expect(FATBootSectorProbe.inspectExFAT(exfatBootSector(volumeLength: 2_097_159)) != nil)
    #expect(FATBootSectorProbe.inspectExFAT(exfatBootSector(volumeLength: 2_097_160)) == nil)
    #expect(FATBootSectorProbe.inspectExFAT(exfatBootSector(volumeLength: 1)) == nil)
    let tiny = exfatBootSector(volumeLength: 1024, fatOffset: 24, fatLength: 8,
                                clusterHeapOffset: 32, clusterCount: 124)
    #expect(FATBootSectorProbe.inspectExFAT(tiny) == nil)
}
