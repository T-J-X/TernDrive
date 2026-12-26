import DiskDomain
import Foundation
import Testing
@testable import DiskDiscovery

@Suite("FATBootSectorProbe Corruption Injection & Concurrency Challenge")
struct FATBootSectorProbeCorruptionInjectionTests {

    private func makeValidFAT32() -> Data {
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
        bytes.replaceSubrange(3..<11, with: Array("MSWIN4.1".utf8))
        u16(512, 11)
        bytes[13] = 8
        u16(32, 14)
        bytes[16] = 2
        u16(0, 17)
        u16(0, 19)
        bytes[21] = 0xF8
        u16(0, 22)
        u32(2_000_000, 32)
        u32(2000, 36)
        u16(0, 42)
        u32(2, 44)
        u16(1, 48)
        u16(6, 50)
        bytes[66] = 0x29
        u32(0x12345678, 67)
        bytes.replaceSubrange(71..<82, with: Array("TERNDRIVE  ".utf8))
        bytes.replaceSubrange(82..<90, with: Array("FAT32   ".utf8))
        bytes[510] = 0x55
        bytes[511] = 0xAA
        return bytes
    }

    private func makeValidExFAT() -> Data {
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
        u64(2048, 64)
        u64(2_097_152, 72)
        u32(128, 80)
        u32(4096, 84)
        u32(8192, 88)
        u32(260_000, 92)
        u32(2, 96)
        u32(0x98765432, 100)
        u16(0x0100, 104)
        u16(0x0000, 106)
        bytes[108] = 9
        bytes[109] = 3
        bytes[110] = 1
        bytes[111] = 0x80
        bytes[112] = 25
        bytes[510] = 0x55
        bytes[511] = 0xAA
        return bytes
    }

    @Test("Adversarial: Truncated buffers (< 512 bytes)")
    func testTruncatedBuffers() {
        let truncatedSizes = [0, 1, 2, 7, 15, 63, 127, 255, 511]
        for size in truncatedSizes {
            let buffer = Data(repeating: 0x55, count: size)
            #expect(FATBootSectorProbe.recognize(buffer, partitionSizeBytes: 2_000_000_000) == nil)
            #expect(FATBootSectorProbe.inspect(buffer, partitionSizeBytes: 2_000_000_000) == nil)
            #expect(FATBootSectorProbe.inspectFAT32(buffer, partitionSizeBytes: 2_000_000_000) == nil)
            #expect(FATBootSectorProbe.inspectExFAT(buffer, partitionSizeBytes: 2_000_000_000) == nil)
        }
    }

    @Test("Adversarial: Corrupt jump instructions")
    func testCorruptJumpInstructions() {
        let fat32 = makeValidFAT32()
        let exfat = makeValidExFAT()

        // FAT32: Must be 0xE9 or (0xEB with offset 2 == 0x90)
        var fat32Bad1 = fat32; fat32Bad1[0] = 0x00
        #expect(FATBootSectorProbe.inspectFAT32(fat32Bad1, partitionSizeBytes: 2_000_000_000) == nil)
        var fat32Bad2 = fat32; fat32Bad2[0] = 0xEB; fat32Bad2[2] = 0x00
        #expect(FATBootSectorProbe.inspectFAT32(fat32Bad2, partitionSizeBytes: 2_000_000_000) == nil)
        var fat32Bad3 = fat32; fat32Bad3[0] = 0xEA
        #expect(FATBootSectorProbe.inspectFAT32(fat32Bad3, partitionSizeBytes: 2_000_000_000) == nil)

        // exFAT: Must be exactly 0xEB 0x76 0x90
        var exfatBad1 = exfat; exfatBad1[0] = 0xE9
        #expect(FATBootSectorProbe.inspectExFAT(exfatBad1, partitionSizeBytes: 2_000_000_000) == nil)
        var exfatBad2 = exfat; exfatBad2[1] = 0x00
        #expect(FATBootSectorProbe.inspectExFAT(exfatBad2, partitionSizeBytes: 2_000_000_000) == nil)
        var exfatBad3 = exfat; exfatBad3[2] = 0x00
        #expect(FATBootSectorProbe.inspectExFAT(exfatBad3, partitionSizeBytes: 2_000_000_000) == nil)
        var exfatBad4 = exfat; exfatBad4[0] = 0x00
        #expect(FATBootSectorProbe.inspectExFAT(exfatBad4, partitionSizeBytes: 2_000_000_000) == nil)
    }

    @Test("Adversarial: Mismatched OEM names")
    func testMismatchedOEMNames() {
        let exfat = makeValidExFAT()
        let badOEMs = ["NTFS    ", "MSWIN4.1", "EXFAT\0  ", "MSDOS5.0", "        ", "EXFAT2  "]
        for oem in badOEMs {
            var corrupt = exfat
            corrupt.replaceSubrange(3..<11, with: Array(oem.utf8.prefix(8)))
            #expect(FATBootSectorProbe.inspectExFAT(corrupt, partitionSizeBytes: 2_000_000_000) == nil)
            #expect(FATBootSectorProbe.recognize(corrupt, partitionSizeBytes: 2_000_000_000) != .exfat)
        }
    }

    @Test("Adversarial: Invalid boot signatures (!= 0x55AA)")
    func testInvalidBootSignatures() {
        let fat32 = makeValidFAT32()
        let exfat = makeValidExFAT()

        let corruptSigs: [(UInt8, UInt8)] = [
            (0x00, 0x00),
            (0x55, 0x00),
            (0x00, 0xAA),
            (0xAA, 0x55),
            (0xFF, 0xFF),
            (0x54, 0xAA)
        ]

        for (b510, b511) in corruptSigs {
            var c32 = fat32
            c32[510] = b510
            c32[511] = b511
            #expect(FATBootSectorProbe.inspectFAT32(c32, partitionSizeBytes: 2_000_000_000) == nil)
            #expect(FATBootSectorProbe.recognize(c32, partitionSizeBytes: 2_000_000_000) == nil)

            var cx = exfat
            cx[510] = b510
            cx[511] = b511
            #expect(FATBootSectorProbe.inspectExFAT(cx, partitionSizeBytes: 2_000_000_000) == nil)
            #expect(FATBootSectorProbe.recognize(cx, partitionSizeBytes: 2_000_000_000) == nil)
        }
    }

    @Test("Adversarial: Invalid shift values in exFAT (>12 sector, >25 cluster, sum >25)")
    func testInvalidShiftValues() {
        let exfat = makeValidExFAT()

        // Sector shift < 9
        for s: UInt8 in [0, 1, 5, 8] {
            var c = exfat; c[108] = s
            #expect(FATBootSectorProbe.inspectExFAT(c, partitionSizeBytes: 2_000_000_000) == nil)
        }

        // Sector shift > 12
        for s: UInt8 in [13, 14, 16, 20, 255] {
            var c = exfat; c[108] = s
            #expect(FATBootSectorProbe.inspectExFAT(c, partitionSizeBytes: 2_000_000_000) == nil)
        }

        // Cluster shift > 25
        for cs: UInt8 in [26, 27, 30, 64, 255] {
            var c = exfat; c[109] = cs
            #expect(FATBootSectorProbe.inspectExFAT(c, partitionSizeBytes: 2_000_000_000) == nil)
        }

        // Sum of sector shift + cluster shift > 25
        let sumViolations: [(UInt8, UInt8)] = [
            (9, 17),  // 26
            (10, 16), // 26
            (11, 15), // 26
            (12, 14), // 26
            (12, 25), // 37
        ]
        for (sec, clus) in sumViolations {
            var c = exfat
            c[108] = sec
            c[109] = clus
            #expect(FATBootSectorProbe.inspectExFAT(c, partitionSizeBytes: 2_000_000_000) == nil)
        }
    }

    @Test("Adversarial: Partition size smaller than metadata clusters")
    func testPartitionSizeSmallerThanMetadata() {
        let fat32 = makeValidFAT32()
        let exfat = makeValidExFAT()

        // Partition size smaller than volume size
        #expect(FATBootSectorProbe.inspectFAT32(fat32, partitionSizeBytes: 512) == nil)
        #expect(FATBootSectorProbe.inspectFAT32(fat32, partitionSizeBytes: 1_000_000) == nil)
        #expect(FATBootSectorProbe.inspectExFAT(exfat, partitionSizeBytes: 512) == nil)
        #expect(FATBootSectorProbe.inspectExFAT(exfat, partitionSizeBytes: 1_000_000) == nil)

        // FAT32: Total sectors <= metadata sectors
        var c32 = fat32
        // totalSectors = 32 reserved + 2 * 2000 FAT = 4032. Setting total to 4032 or less:
        c32[32] = 0xC0; c32[33] = 0x0F; c32[34] = 0; c32[35] = 0 // 4032 sectors
        #expect(FATBootSectorProbe.inspectFAT32(c32, partitionSizeBytes: 2_000_000_000) == nil)

        // Total sectors providing < 65,525 clusters
        var smallClusters = fat32
        let count: UInt32 = 528_224
        smallClusters[32] = UInt8(count & 0xFF)
        smallClusters[33] = UInt8((count >> 8) & 0xFF)
        smallClusters[34] = UInt8((count >> 16) & 0xFF)
        smallClusters[35] = UInt8((count >> 24) & 0xFF)
        #expect(FATBootSectorProbe.inspectFAT32(smallClusters, partitionSizeBytes: 2_000_000_000) == nil)
    }

    @Test("Adversarial: FAT32 sectorsPerFAT32 = 0xFFFFFFFF safe rejection")
    func testFAT32MaxSectorsPerFAT() {
        let fat32 = makeValidFAT32()
        var maxFAT = fat32
        maxFAT[36] = 0xFF; maxFAT[37] = 0xFF; maxFAT[38] = 0xFF; maxFAT[39] = 0xFF
        maxFAT[16] = 2
        let result = FATBootSectorProbe.inspectFAT32(maxFAT, partitionSizeBytes: 2_000_000_000)
        #expect(result == nil)
    }

    @Test("Adversarial: High-concurrency race and stress challenge")
    func testStrictConcurrencyUnderAdversarialAssault() async {
        let fat32 = makeValidFAT32()
        let exfat = makeValidExFAT()

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<100 {
                group.addTask {
                    var corrupted = (i % 2 == 0) ? fat32 : exfat
                    corrupted[i % 512] ^= UInt8((i * 31) & 0xFF)
                    _ = FATBootSectorProbe.recognize(corrupted, partitionSizeBytes: 2_000_000_000)
                    _ = FATBootSectorProbe.inspect(corrupted, partitionSizeBytes: 2_000_000_000)
                    _ = FATBootSectorProbe.inspectFAT32(corrupted, partitionSizeBytes: 2_000_000_000)
                    _ = FATBootSectorProbe.inspectExFAT(corrupted, partitionSizeBytes: 2_000_000_000)
                }
            }
        }
    }

    @Test("Adversarial: exFAT clusterCount = 0xFFFFFFFF overflow")
    func testExFATClusterCountMaxOverflow() {
        let exfat = makeValidExFAT()
        var maxClusters = exfat
        maxClusters[92] = 0xFF; maxClusters[93] = 0xFF; maxClusters[94] = 0xFF; maxClusters[95] = 0xFF
        let result = FATBootSectorProbe.inspectExFAT(maxClusters, partitionSizeBytes: 2_000_000_000)
        #expect(result == nil)
    }

    @Test("Adversarial: exFAT fatLength = 0x80000000 with 2 FATs overflow")
    func testExFATFatLengthMultiplicationOverflow() {
        let exfat = makeValidExFAT()
        var largeFat = exfat
        largeFat[84] = 0x00; largeFat[85] = 0x00; largeFat[86] = 0x00; largeFat[87] = 0x80
        largeFat[110] = 2
        let result = FATBootSectorProbe.inspectExFAT(largeFat, partitionSizeBytes: 2_000_000_000)
        #expect(result == nil)
    }

    @Test("Adversarial: exFAT fatOffset = 0xFFFFFFFF addition overflow")
    func testExFATFatOffsetAdditionOverflow() {
        let exfat = makeValidExFAT()
        var largeFatOffset = exfat
        largeFatOffset[80] = 0xFF; largeFatOffset[81] = 0xFF; largeFatOffset[82] = 0xFF; largeFatOffset[83] = 0xFF
        let result = FATBootSectorProbe.inspectExFAT(largeFatOffset, partitionSizeBytes: 2_000_000_000)
        #expect(result == nil)
    }
}
