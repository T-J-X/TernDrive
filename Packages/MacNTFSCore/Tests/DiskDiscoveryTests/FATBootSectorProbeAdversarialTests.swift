import DiskDomain
import Foundation
import Testing
@testable import DiskDiscovery

@Suite("FATBootSectorProbe Adversarial & Stress Challenge")
struct FATBootSectorProbeAdversarialTests {

    private func makeFAT32BootSector(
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
        u16(0, 17)
        u16(0, 19)
        bytes[21] = 0xF8
        u16(0, 22)
        u32(totalSectors32, 32)
        u32(sectorsPerFAT32, 36)
        u16(0, 42)
        u32(rootCluster, 44)
        u16(1, 48)
        u16(6, 50)
        bytes[66] = 0x29
        u32(volumeSerialNumber, 67)

        let lab = Array(volumeLabel.utf8.prefix(11))
        bytes.replaceSubrange(71..<(71 + lab.count), with: lab)

        let fs = Array(filesystemType.utf8.prefix(8))
        bytes.replaceSubrange(82..<(82 + fs.count), with: fs)

        bytes[510] = 0x55
        bytes[511] = 0xAA
        return bytes
    }

    private func makeExFATBootSector(
        volumeLength: UInt64 = 2_097_152,
        fatOffset: UInt32 = 128,
        fatLength: UInt32 = 4096,
        clusterHeapOffset: UInt32 = 8192,
        clusterCount: UInt32 = 260_000,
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

        u64(2048, 64)
        u64(volumeLength, 72)
        u32(fatOffset, 80)
        u32(fatLength, 84)
        u32(clusterHeapOffset, 88)
        u32(clusterCount, 92)
        u32(firstClusterOfRootDir, 96)
        u32(volumeSerialNumber, 100)
        u16(0x0100, 104)
        u16(volumeFlags, 106)
        bytes[108] = bytesPerSectorShift
        bytes[109] = sectorsPerClusterShift
        bytes[110] = numberOfFATs
        bytes[111] = 0x80
        bytes[112] = percentInUse

        bytes[510] = 0x55
        bytes[511] = 0xAA
        return bytes
    }

    // MARK: - Challenge 1: Boundary Sector Sizes (512, 1024, 2048, 4096 bytes)

    @Test("FAT32 Boundary Sector Sizes: 512, 1024, 2048, 4096 bytes")
    func testFAT32BoundarySectorSizes() {
        let validSectorSizes: [(UInt16, UInt8)] = [
            (512, 1),
            (512, 8),
            (512, 128),
            (1024, 1),
            (1024, 4),
            (1024, 64),
            (2048, 1),
            (2048, 32),
            (4096, 1),
            (4096, 16)
        ]

        for (secSize, spc) in validSectorSizes {
            // totalSectors scaled so clusters >= 65,525
            let totalSecs = UInt32(32 + 2 * 2000 + 70_000 * UInt32(spc))
            let bpb = makeFAT32BootSector(
                bytesPerSector: secSize,
                sectorsPerCluster: spc,
                totalSectors32: totalSecs,
                sectorsPerFAT32: 2000
            )

            guard let geo = FATBootSectorProbe.inspectFAT32(bpb, partitionSizeBytes: 0) else {
                Issue.record("Failed to inspect valid FAT32 with sector size \(secSize) and spc \(spc)")
                continue
            }

            #expect(geo.bytesPerSector == secSize)
            #expect(geo.sectorsPerCluster == spc)
            #expect(geo.clusterSizeBytes == UInt32(secSize) * UInt32(spc))
            #expect(geo.clusterSizeBytes <= 65536)
        }

        // Invalid FAT32 sector sizes MUST be rejected
        let invalidSectorSizes: [UInt16] = [0, 64, 128, 256, 511, 513, 1000, 1023, 1025, 2047, 2049, 4095, 4097, 8192, 16384, 65535]
        for badSec in invalidSectorSizes {
            let bpb = makeFAT32BootSector(bytesPerSector: badSec, sectorsPerCluster: 8)
            #expect(FATBootSectorProbe.inspectFAT32(bpb, partitionSizeBytes: 0) == nil, "Accepted invalid sector size \(badSec)")
            #expect(FATBootSectorProbe.recognize(bpb, partitionSizeBytes: 0) == nil)
        }

        // Sector size / spc combos exceeding 64 KiB MUST be rejected
        let tooLargeClusters: [(UInt16, UInt8)] = [
            (4096, 32),  // 128 KiB
            (2048, 64),  // 128 KiB
            (1024, 128), // 128 KiB
            (4096, 64),  // 256 KiB
            (4096, 128)  // 512 KiB
        ]
        for (secSize, spc) in tooLargeClusters {
            let bpb = makeFAT32BootSector(bytesPerSector: secSize, sectorsPerCluster: spc)
            #expect(FATBootSectorProbe.inspectFAT32(bpb, partitionSizeBytes: 0) == nil, "Accepted cluster size > 64 KiB (\(secSize)*\(spc))")
        }
    }

    @Test("exFAT Boundary Sector Sizes: Shifts 9 (512), 10 (1024), 11 (2048), 12 (4096)")
    func testExFATBoundarySectorSizes() {
        let validShifts: [(UInt8, UInt32)] = [
            (9, 512),
            (10, 1024),
            (11, 2048),
            (12, 4096)
        ]

        for (shift, expectedBytes) in validShifts {
            let vbr = makeExFATBootSector(
                bytesPerSectorShift: shift,
                sectorsPerClusterShift: 2 // 4 sectors per cluster
            )

            guard let geo = FATBootSectorProbe.inspectExFAT(vbr, partitionSizeBytes: 0) else {
                Issue.record("Failed to inspect valid exFAT with sector shift \(shift)")
                continue
            }

            #expect(geo.bytesPerSectorShift == shift)
            #expect(geo.bytesPerSector == expectedBytes)
            #expect(geo.sectorsPerCluster == 4)
            #expect(geo.clusterSizeBytes == expectedBytes * 4)
        }

        // Invalid exFAT sector shifts (< 9 or > 12) MUST be rejected
        let invalidShifts: [UInt8] = [0, 1, 2, 7, 8, 13, 14, 16, 20, 255]
        for badShift in invalidShifts {
            let vbr = makeExFATBootSector(bytesPerSectorShift: badShift, sectorsPerClusterShift: 2)
            #expect(FATBootSectorProbe.inspectExFAT(vbr, partitionSizeBytes: 0) == nil, "Accepted invalid sector shift \(badShift)")
            #expect(FATBootSectorProbe.recognize(vbr, partitionSizeBytes: 0) == nil)
        }
    }

    // MARK: - Challenge 2: Large Cluster Shift Calculations (2^25 = 32 MiB)

    @Test("exFAT Maximum Cluster Shift: Exactly 2^25 bytes (32 MiB) and Rejection of > 2^25")
    func testExFATLargeClusterShiftCalculations() {
        // According to Microsoft exFAT specification, the maximum cluster size is 32 MiB (2^25 bytes).
        // That means (bytesPerSectorShift + sectorsPerClusterShift) <= 25.
        // Let's test all valid boundary cases reaching exactly 2^25:
        let maxCombinations: [(UInt8, UInt8, UInt32, UInt32)] = [
            (9, 16, 512, 65536),    // 512 * 65536 = 33,554,432 (32 MiB)
            (10, 15, 1024, 32768),  // 1024 * 32768 = 33,554,432 (32 MiB)
            (11, 14, 2048, 16384),  // 2048 * 16384 = 33,554,432 (32 MiB)
            (12, 13, 4096, 8192)    // 4096 * 8192 = 33,554,432 (32 MiB)
        ]

        for (secShift, clusShift, expectedSec, expectedSpc) in maxCombinations {
            let clusterCount: UInt32 = 1000
            let spc = UInt64(1) << clusShift
            let heapSectors = UInt64(clusterCount) * spc
            let volumeLen = 8192 + heapSectors + 100

            let vbr = makeExFATBootSector(
                volumeLength: volumeLen,
                fatOffset: 128,
                fatLength: 4096,
                clusterHeapOffset: 8192,
                clusterCount: clusterCount,
                bytesPerSectorShift: secShift,
                sectorsPerClusterShift: clusShift
            )

            guard let geo = FATBootSectorProbe.inspectExFAT(vbr, partitionSizeBytes: 0) else {
                Issue.record("Failed to inspect max 2^25 cluster size for secShift=\(secShift), clusShift=\(clusShift)")
                continue
            }

            #expect(geo.bytesPerSectorShift == secShift)
            #expect(geo.sectorsPerClusterShift == clusShift)
            #expect(geo.bytesPerSector == expectedSec)
            #expect(geo.sectorsPerCluster == expectedSpc)
            #expect(geo.clusterSizeBytes == 33_554_432) // Exactly 32 MiB = 2^25
        }

        // Test boundary exceedings: N + M = 26 (64 MiB), which exceeds exFAT specification max of 32 MiB
        let exceedingCombinations: [(UInt8, UInt8)] = [
            (9, 17),  // 9 + 17 = 26
            (10, 16), // 10 + 16 = 26
            (11, 15), // 11 + 15 = 26
            (12, 14), // 12 + 14 = 26
            (9, 25),  // 9 + 25 = 34
            (12, 25), // 12 + 25 = 37
            (9, 26),  // sectorsPerClusterShift > 25 alone
            (12, 50)  // extreme overflow
        ]

        for (secShift, clusShift) in exceedingCombinations {
            let vbr = makeExFATBootSector(
                bytesPerSectorShift: secShift,
                sectorsPerClusterShift: clusShift
            )
            #expect(FATBootSectorProbe.inspectExFAT(vbr, partitionSizeBytes: 0) == nil, "Accepted cluster shift sum > 25: \(secShift)+\(clusShift)")
        }

        // Test minimum cluster shift: M = 0 (1 sector per cluster)
        let minShifts: [(UInt8, UInt32)] = [
            (9, 512),
            (10, 1024),
            (11, 2048),
            (12, 4096)
        ]
        for (secShift, expectedClusterBytes) in minShifts {
            let vbr = makeExFATBootSector(
                bytesPerSectorShift: secShift,
                sectorsPerClusterShift: 0
            )
            guard let geo = FATBootSectorProbe.inspectExFAT(vbr, partitionSizeBytes: 0) else {
                Issue.record("Failed to inspect minimal cluster shift 0 with secShift=\(secShift)")
                continue
            }
            #expect(geo.sectorsPerClusterShift == 0)
            #expect(geo.sectorsPerCluster == 1)
            #expect(geo.clusterSizeBytes == expectedClusterBytes)
        }
    }

    // MARK: - Challenge 3: exFAT Dirty Flags Exhaustive Verification

    @Test("exFAT Dirty Flags: 0x0000, 0x0001, 0x0002, 0x0003 and All Bit Combinations")
    func testExFATDirtyFlagsCombinations() {
        // Flags matrix: (flagValue, expectedIsClean, expectedIsDirty)
        let flagTestCases: [(UInt16, Bool, Bool)] = [
            // Standard clean
            (0x0000, true, false),

            // ActiveFat dirty bit (0x0001)
            (0x0001, false, true),

            // VolumeDirty / MediaFailure bit (0x0002)
            (0x0002, false, true),

            // Both dirty bits set (0x0003)
            (0x0003, false, true),

            // ClearToZero bit set alone (bit 2 = 0x0004), dirty bits are 0
            (0x0004, true, false),

            // ClearToZero + ActiveFat (0x0005)
            (0x0005, false, true),

            // ClearToZero + VolumeDirty (0x0006)
            (0x0006, false, true),

            // ClearToZero + ActiveFat + VolumeDirty (0x0007)
            (0x0007, false, true),

            // High bit combinations without dirty bits
            (0x0008, true, false),
            (0x0080, true, false),
            (0x0100, true, false),
            (0x8000, true, false),
            (0xFFFC, true, false), // bits 0 and 1 are 0, all upper 14 bits set

            // High bit combinations with dirty bits
            (0x0009, false, true),
            (0x0081, false, true),
            (0x8002, false, true),
            (0xFFFD, false, true), // bit 0 set, bit 1 clear
            (0xFFFE, false, true), // bit 0 clear, bit 1 set
            (0xFFFF, false, true)  // all 16 bits set
        ]

        for (flags, expectedClean, expectedDirty) in flagTestCases {
            let vbr = makeExFATBootSector(volumeFlags: flags)
            guard let geo = FATBootSectorProbe.inspectExFAT(vbr, partitionSizeBytes: 0) else {
                Issue.record("Failed to inspect exFAT with flags 0x\(String(flags, radix: 16))")
                continue
            }

            #expect(geo.volumeFlags == flags)
            #expect(geo.isClean == expectedClean, "Failed isClean for flags 0x\(String(flags, radix: 16))")
            #expect(geo.isDirty == expectedDirty, "Failed isDirty for flags 0x\(String(flags, radix: 16))")
        }
    }

    // MARK: - Challenge 4: Corruptions, Truncation & Fuzz Stress

    @Test("Adversarial Buffer Truncation Safety (< 512 bytes)")
    func testAdversarialBufferTruncation() {
        let full = makeExFATBootSector()
        let truncatedCounts = [0, 1, 2, 16, 64, 128, 256, 510, 511]

        for count in truncatedCounts {
            let truncated = full.prefix(count)
            #expect(FATBootSectorProbe.recognize(truncated, partitionSizeBytes: 0) == nil)
            #expect(FATBootSectorProbe.inspect(truncated, partitionSizeBytes: 0) == nil)
            #expect(FATBootSectorProbe.inspectFAT32(truncated, partitionSizeBytes: 0) == nil)
            #expect(FATBootSectorProbe.inspectExFAT(truncated, partitionSizeBytes: 0) == nil)
        }
    }

    @Test("exFAT Volume Length Arithmetic Overflow Resistance")
    func testExFATVolumeLengthArithmeticOverflow() {
        // volumeLength * bytesPerSector overflowing UInt64.max
        var vbr = makeExFATBootSector(
            volumeLength: UInt64.max / 256,
            bytesPerSectorShift: 12 // 4096 bytes per sector -> UInt64.max/256 * 4096 overflows UInt64!
        )
        // Set clusterHeapOffset and clusterCount safely to isolate volume length overflow check
        #expect(FATBootSectorProbe.inspectExFAT(vbr, partitionSizeBytes: 0) == nil)

        // Directly UInt64.max
        for i in 72..<80 { vbr[i] = 0xFF }
        #expect(FATBootSectorProbe.inspectExFAT(vbr, partitionSizeBytes: 0) == nil)
    }

    @Test("Synthetic Memory Fuzzing: 5,000 Random Corruptions Never Trap or Panic")
    func testSyntheticMemoryFuzzingRobustness() {
        var rng = SplitMix64(seed: 0xFEEDFACECAFEBEEF)

        for _ in 0..<5000 {
            let length = Int(rng.next() % 1024)
            var buffer = Data(count: length)
            for i in 0..<length {
                buffer[i] = UInt8(truncatingIfNeeded: rng.next())
            }

            // These must NEVER panic, crash, or cause out-of-bounds index exceptions
            _ = FATBootSectorProbe.recognize(buffer, partitionSizeBytes: rng.next())
            _ = FATBootSectorProbe.inspect(buffer, partitionSizeBytes: rng.next())
            _ = FATBootSectorProbe.inspectFAT32(buffer, partitionSizeBytes: rng.next())
            _ = FATBootSectorProbe.inspectExFAT(buffer, partitionSizeBytes: rng.next())
        }
    }
}

/// Deterministic 64-bit PRNG for test fuzzing reproducibility
private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z &>> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z &>> 27)) &* 0x94d049bb133111eb
        return z ^ (z &>> 31)
    }
}
