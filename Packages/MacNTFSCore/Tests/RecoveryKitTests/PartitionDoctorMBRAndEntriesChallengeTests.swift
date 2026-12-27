import Foundation
import RecoveryKit
import Testing

@Suite("PartitionDoctor MBR and Entries Empirical Challenge Tests")
struct PartitionDoctorMBRAndEntriesChallengeTests {

    // MARK: - 1. MBR Status Inspection Adversarial Challenges

    @Test("MBR Truncated Buffers: counts < 512 return .corrupted without crashing")
    func testMBRTruncatedBuffers() {
        let truncatedCounts = [0, 1, 2, 16, 64, 128, 446, 509, 510, 511]
        for count in truncatedCounts {
            var buf = Data(repeating: 0x55, count: count)
            if count >= 2 {
                buf[count - 2] = 0x55
                buf[count - 1] = 0xAA
            }
            let status = PartitionDoctor.inspectMBR(buf)
            #expect(status == .corrupted, "Buffer of length \(count) must return .corrupted")
        }
    }

    @Test("MBR Missing or Corrupted Boot Signatures return .missingSignature")
    func testMBRMissingOrCorruptSignatures() {
        let badSignatures: [(UInt8, UInt8)] = [
            (0x00, 0x00),
            (0x55, 0x00),
            (0x00, 0xAA),
            (0xAA, 0x55), // Reversed
            (0x55, 0xAB),
            (0x54, 0xAA),
            (0xFF, 0xFF),
            (0x12, 0x34)
        ]

        for (sig0, sig1) in badSignatures {
            var mbr = Data(repeating: 0, count: 512)
            // Add a valid protective partition record at 446
            mbr[446] = 0x00
            mbr[450] = 0xEE
            mbr[454] = 0x01
            mbr[458] = 0xFF; mbr[459] = 0xFF; mbr[460] = 0xFF; mbr[461] = 0xFF
            mbr[510] = sig0
            mbr[511] = sig1

            let status = PartitionDoctor.inspectMBR(mbr)
            #expect(status == .missingSignature, "Signature (0x\(String(sig0, radix: 16)), 0x\(String(sig1, radix: 16))) must return .missingSignature")
        }
    }

    @Test("MBR Bad Boot Flags return .corrupted")
    func testMBRBadBootFlags() {
        let invalidBootFlags: [UInt8] = [0x01, 0x02, 0x42, 0x7F, 0x81, 0xFE, 0xFF]
        let entryOffsets = [446, 462, 478, 494]

        for badFlag in invalidBootFlags {
            for offset in entryOffsets {
                var mbr = Data(repeating: 0, count: 512)
                mbr[510] = 0x55
                mbr[511] = 0xAA

                // Valid protective partition at 446
                mbr[446] = 0x00
                mbr[450] = 0xEE
                mbr[454] = 0x01
                mbr[458] = 0x20

                // Inject bad boot flag into target entry
                mbr[offset] = badFlag
                mbr[offset + 4] = 0x07 // NTFS
                mbr[offset + 12] = 0x10 // sector count > 0

                let status = PartitionDoctor.inspectMBR(mbr)
                #expect(status == .corrupted, "Boot flag 0x\(String(badFlag, radix: 16)) at offset \(offset) must return .corrupted")
            }
        }
    }

    @Test("MBR Multiple 0xEE Partitions: 2x 0xEE partitions with no other partitions return .corrupted")
    func testMBRMultiple0EEWithNoOtherPartitions() {
        var mbr = Data(repeating: 0, count: 512)
        mbr[510] = 0x55
        mbr[511] = 0xAA

        // Entry 1: 0xEE
        mbr[446] = 0x00; mbr[450] = 0xEE; mbr[454] = 0x01; mbr[458] = 0x10
        // Entry 2: 0xEE
        mbr[462] = 0x00; mbr[466] = 0xEE; mbr[470] = 0x11; mbr[474] = 0x10

        let status = PartitionDoctor.inspectMBR(mbr)
        #expect(status == .corrupted)
    }

    @Test("MBR Multiple 0xEE Partitions WITH Legacy Partition (Adversarial Challenge)")
    func testMBRMultiple0EEWithLegacyPartition() {
        var mbr = Data(repeating: 0, count: 512)
        mbr[510] = 0x55
        mbr[511] = 0xAA

        // Entry 1: 0xEE
        mbr[446] = 0x00; mbr[450] = 0xEE; mbr[454] = 0x01; mbr[458] = 0x10
        // Entry 2: 0xEE
        mbr[462] = 0x00; mbr[466] = 0xEE; mbr[470] = 0x11; mbr[474] = 0x10
        // Entry 3: 0x07 (Legacy NTFS)
        mbr[478] = 0x00; mbr[482] = 0x07; mbr[486] = 0x21; mbr[490] = 0x80

        let status = PartitionDoctor.inspectMBR(mbr)
        // Per UEFI Spec 2.10 Section 5.2.1 / 5.2.2, an MBR with more than one 0xEE partition
        // is invalid/corrupted and MUST NOT be accepted as a valid Hybrid MBR.
        #expect(status == .corrupted, "MBR with 2x 0xEE partitions and 1x legacy partition should be .corrupted, got \(status)")
    }

    @Test("MBR All 4 Entries 0xEE return .corrupted")
    func testMBRFour0EEPartitions() {
        var mbr = Data(repeating: 0, count: 512)
        mbr[510] = 0x55
        mbr[511] = 0xAA

        for off in [446, 462, 478, 494] {
            mbr[off] = 0x00; mbr[off + 4] = 0xEE; mbr[off + 8] = 0x01; mbr[off + 12] = 0x10
        }

        let status = PartitionDoctor.inspectMBR(mbr)
        #expect(status == .corrupted)
    }

    @Test("MBR Empty Table (Zero partitions defined, valid signature) returns .corrupted")
    func testMBREmptyTableZeroPartitions() {
        var mbr = Data(repeating: 0, count: 512)
        mbr[510] = 0x55
        mbr[511] = 0xAA
        // All partition entries 446..509 are 0x00

        let status = PartitionDoctor.inspectMBR(mbr)
        #expect(status == .corrupted, "Empty MBR table with no partitions must return .corrupted")
    }

    @Test("MBR Legacy Partition Types (NTFS, FAT32, Linux, HFS+) return .legacy")
    func testMBRLegacyPartitionTypes() {
        let legacyTypes: [UInt8] = [0x07, 0x0B, 0x0C, 0x83, 0xAF]
        for pType in legacyTypes {
            var mbr = Data(repeating: 0, count: 512)
            mbr[510] = 0x55
            mbr[511] = 0xAA

            mbr[446] = 0x80 // Active boot flag
            mbr[450] = pType
            mbr[454] = 0x01
            mbr[458] = 0x10

            let status = PartitionDoctor.inspectMBR(mbr)
            #expect(status == .legacy, "Partition type 0x\(String(pType, radix: 16)) must return .legacy")
        }
    }

    @Test("MBR Valid Hybrid MBR: Exactly 1x 0xEE + 1..3 legacy partitions return .hybrid")
    func testMBRValidHybrid() {
        var mbr = Data(repeating: 0, count: 512)
        mbr[510] = 0x55
        mbr[511] = 0xAA

        // Entry 1: 0xEE
        mbr[446] = 0x00; mbr[450] = 0xEE; mbr[454] = 0x01; mbr[458] = 0x20
        // Entry 2: Legacy NTFS 0x07
        mbr[462] = 0x00; mbr[466] = 0x07; mbr[470] = 0x21; mbr[474] = 0x80

        let status = PartitionDoctor.inspectMBR(mbr)
        #expect(status == .hybrid)
    }

    @Test("MBR Oversized Buffers: counts > 512 are handled safely")
    func testMBROversizedBuffers() {
        for size in [513, 1024, 4096] {
            var mbr = Data(repeating: 0, count: size)
            mbr[510] = 0x55
            mbr[511] = 0xAA
            mbr[446] = 0x00; mbr[450] = 0xEE; mbr[454] = 0x01; mbr[458] = 0x10
            let status = PartitionDoctor.inspectMBR(mbr)
            #expect(status == .validProtective)
        }
    }

    // MARK: - 2. CRC32 Oracle & IEEE 802.3 Check Values

    @Test("CRC32 Standard Test Vectors (IEEE 802.3)")
    func testCRC32StandardTestVectors() {
        // Standard check: empty data has CRC32 = 0x00000000
        #expect(PartitionDoctor.calculateCRC32(Data()) == 0x0000_0000)

        // Standard check: "123456789" ASCII string has CRC32 = 0xCBF43926
        let digits = Data("123456789".utf8)
        let digitsCRC = PartitionDoctor.calculateCRC32(digits)
        #expect(digitsCRC == 0xCBF4_3926, "Expected 0xCBF43926 for '123456789', got 0x\(String(digitsCRC, radix: 16))")

        // Single byte tests
        let zeroByte = Data([0x00])
        #expect(PartitionDoctor.calculateCRC32(zeroByte) == 0xD202_EF8D)

        let ffByte = Data([0xFF])
        #expect(PartitionDoctor.calculateCRC32(ffByte) == 0xFF00_0000)
    }

    @Test("CRC32 Bit Inversion & Avalanche Effect")
    func testCRC32AvalancheEffect() {
        let block = Data(repeating: 0xAA, count: 512)
        let baseCRC = PartitionDoctor.calculateCRC32(block)

        // Flipping any single bit in any byte must produce a strictly different CRC
        for byteIdx in [0, 16, 91, 255, 511] {
            for bitIdx in 0..<8 {
                var mutated = block
                mutated[byteIdx] ^= (1 << bitIdx)
                let mutatedCRC = PartitionDoctor.calculateCRC32(mutated)
                #expect(mutatedCRC != baseCRC, "Flipping bit \(bitIdx) at byte \(byteIdx) must alter CRC32")
            }
        }
    }

    // MARK: - 3. GPT Entry Parsing (`parseEntries`) Adversarial Challenges

    private func makeEntry(
        typeGUID: UUID,
        uniqueGUID: UUID = UUID(),
        startLBA: UInt64 = 34,
        endLBA: UInt64 = 2000,
        attributes: UInt64 = 0,
        name: String,
        entrySize: Int = 128
    ) -> Data {
        var entry = Data(repeating: 0, count: entrySize)

        // Write typeGUID (offset 0..15)
        var tU = typeGUID.uuid
        withUnsafeBytes(of: &tU) { raw in
            entry[0] = raw[3]; entry[1] = raw[2]; entry[2] = raw[1]; entry[3] = raw[0]
            entry[4] = raw[5]; entry[5] = raw[4]; entry[6] = raw[7]; entry[7] = raw[6]
            for i in 8..<16 { entry[i] = raw[i] }
        }

        // Write uniqueGUID (offset 16..31)
        var uU = uniqueGUID.uuid
        withUnsafeBytes(of: &uU) { raw in
            entry[16] = raw[3]; entry[17] = raw[2]; entry[18] = raw[1]; entry[19] = raw[0]
            entry[20] = raw[5]; entry[21] = raw[4]; entry[22] = raw[7]; entry[23] = raw[6]
            for i in 8..<16 { entry[16 + i] = raw[i] }
        }

        // startLBA (32..39), endLBA (40..47), attributes (48..55)
        for i in 0..<8 {
            entry[32 + i] = UInt8((startLBA >> (i * 8)) & 0xFF)
            entry[40 + i] = UInt8((endLBA >> (i * 8)) & 0xFF)
            entry[48 + i] = UInt8((attributes >> (i * 8)) & 0xFF)
        }

        // UTF-16LE partition name (56..127)
        let utf16Units = Array(name.utf16)
        for (i, unit) in utf16Units.prefix(36).enumerated() {
            entry[56 + i * 2] = UInt8(unit & 0xFF)
            entry[56 + i * 2 + 1] = UInt8((unit >> 8) & 0xFF)
        }

        return entry
    }

    @Test("GPT Entries Parsing: Zero partition count returns empty array without crashing")
    func testParseEntriesZeroCount() {
        let data = Data(repeating: 0, count: 512)
        let entries = PartitionDoctor.parseEntries(data, count: 0, entrySize: 128)
        #expect(entries != nil)
        #expect(entries?.isEmpty == true)
    }

    @Test("GPT Entries Parsing: Truncated Buffer returns nil")
    func testParseEntriesTruncatedBuffer() {
        let typeGUID = UUID(uuidString: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")!
        let validEntry = makeEntry(typeGUID: typeGUID, name: "Test")
        // Declared count = 2, but only 1 entry provided (128 bytes < 256 bytes)
        let result = PartitionDoctor.parseEntries(validEntry, count: 2, entrySize: 128)
        #expect(result == nil)
    }

    @Test("GPT Entries Parsing: Oversized Entry Sizes (256, 512 bytes) are parsed accurately")
    func testParseEntriesOversizedEntrySize() {
        let typeGUID = UUID(uuidString: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")!

        // Test 256-byte entry size
        let entry256 = makeEntry(typeGUID: typeGUID, startLBA: 100, endLBA: 200, name: "Oversized256", entrySize: 256)
        let entries256 = PartitionDoctor.parseEntries(entry256, count: 1, entrySize: 256)
        #expect(entries256 != nil)
        #expect(entries256?.count == 1)
        #expect(entries256?.first?.name == "Oversized256")
        #expect(entries256?.first?.startingLBA == 100)
        #expect(entries256?.first?.endingLBA == 200)

        // Test 512-byte entry size
        let entry512 = makeEntry(typeGUID: typeGUID, startLBA: 500, endLBA: 1000, name: "Oversized512", entrySize: 512)
        let entries512 = PartitionDoctor.parseEntries(entry512, count: 1, entrySize: 512)
        #expect(entries512 != nil)
        #expect(entries512?.count == 1)
        #expect(entries512?.first?.name == "Oversized512")
        #expect(entries512?.first?.startingLBA == 500)
        #expect(entries512?.first?.endingLBA == 1000)
    }

    @Test("GPT Entries Parsing: Non-ASCII Partition Names (Chinese, Emojis, European accents)")
    func testParseEntriesNonASCIINames() {
        let typeGUID = UUID(uuidString: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")!

        let testCases: [(name: String, expected: String)] = [
            ("系統數據儲存", "系統數據儲存"),
            ("🚀💾✨", "🚀💾✨"),
            ("Système Réservé", "Système Réservé"),
            ("ディスク", "ディスク"),
            ("РазделДанных", "РазделДанных"),
            ("A\0HiddenPart", "A") // Premature null terminator stops reading
        ]

        for (name, expected) in testCases {
            let entryData = makeEntry(typeGUID: typeGUID, name: name)
            let parsed = PartitionDoctor.parseEntries(entryData, count: 1, entrySize: 128)
            #expect(parsed != nil)
            #expect(parsed?.first?.name == expected, "Partition name '\(name)' expected '\(expected)', got '\(parsed?.first?.name ?? "")'")
        }
    }

    @Test("GPT Entries Parsing: Exactly 36 UTF-16 Code Units with NO Null Terminator")
    func testParseEntriesFull36CharsWithoutNullTerminator() {
        let typeGUID = UUID(uuidString: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")!
        // 36 'X' characters (each 'X' = 0x0058 in UTF-16LE) fills exactly 72 bytes
        let full36 = String(repeating: "X", count: 36)
        let entryData = makeEntry(typeGUID: typeGUID, name: full36)

        let parsed = PartitionDoctor.parseEntries(entryData, count: 1, entrySize: 128)
        #expect(parsed != nil)
        #expect(parsed?.first?.name == full36)
        #expect(parsed?.first?.name.count == 36)
    }

    @Test("GPT Entries Parsing: Inverted LBA Range (endingLBA < startingLBA) yields sectorCount == 0")
    func testParseEntriesInvertedLBARange() {
        let typeGUID = UUID(uuidString: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")!
        let entryData = makeEntry(typeGUID: typeGUID, startLBA: 5000, endLBA: 1000, name: "Inverted")

        let parsed = PartitionDoctor.parseEntries(entryData, count: 1, entrySize: 128)
        #expect(parsed != nil)
        #expect(parsed?.first?.sectorCount == 0)
    }

    // MARK: - 4. Fuzzing & Crash Resistance

    @Test("Fuzzing inspectMBR: 2,000 pseudo-random 512-byte sectors never crash")
    func testFuzzMBRNeverCrashes() {
        var seed: UInt64 = 0xDEADBEEF_CAFEBABE
        func nextByte() -> UInt8 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt8((seed >> 32) & 0xFF)
        }

        for attempt in 0..<2000 {
            var sector = Data(count: 512)
            for i in 0..<512 {
                sector[i] = nextByte()
            }
            // An unconstrained random sector almost always stops at the signature.
            if attempt.isMultiple(of: 2) {
                sector[510] = 0x55
                sector[511] = 0xAA
                if attempt.isMultiple(of: 4) {
                    for slot in [446, 462, 478, 494] { sector[slot] &= 0x80 }
                }
            }
            let status = PartitionDoctor.inspectMBR((Data([1]) + sector).dropFirst())
            #expect((status == .missingSignature) == (sector[510] != 0x55 || sector[511] != 0xAA))
        }
    }

    @Test("Fuzzing parseEntries: 2,000 pseudo-random data buffers never crash")
    func testFuzzParseEntriesNeverCrashes() {
        var seed: UInt64 = 0x12345678_9ABCDEF0
        func nextByte() -> UInt8 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt8((seed >> 32) & 0xFF)
        }

        let sizes = [0, 16, 64, 128, 256, 512, 1024, 2048]
        let widths = [Int.min, -1, 0, 127, 128, 129, 256, 512, Int.max]
        let counts = [Int.min, -1, 0, 1, 2, 3, 4, 16, 128, Int.max]
        for attempt in 0..<2000 {
            let s = attempt < sizes.count ? sizes[attempt] : (Int(nextByte()) * 256 + Int(nextByte())) % 2049
            var data = Data(count: s)
            for i in 0..<s {
                data[i] = nextByte()
            }
            if attempt < sizes.count {
                for count in [0, 1, 2, 4, 16, 128] {
                    for width in [128, 256, 512] {
                        let parsed = PartitionDoctor.parseEntries(data, count: count, entrySize: width)
                        #expect((parsed != nil) == (count * width <= s))
                    }
                }
            }
            let width = widths[attempt % widths.count], count = counts[attempt % counts.count]
            let input = (Data([1, 2]) + data).dropFirst(2)
            let parsed = PartitionDoctor.parseEntries(input, count: count, entrySize: width)
            let extent = count.multipliedReportingOverflow(by: width)
            let fits = count >= 0 && width >= 128 && !extent.overflow && extent.partialValue <= s
            #expect((parsed != nil) == fits)
        }
    }
}
