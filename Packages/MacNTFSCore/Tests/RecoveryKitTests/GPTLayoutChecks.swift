import Foundation
import Testing
@testable import RecoveryKit

/// Synthetic GPT buffers only. Each header is sealed after its table is complete.
struct GPTLayoutChecks {
    private let sectors: UInt64 = 2048
    private let legalAttributes: UInt64 = 0xffff_0000_0000_0007

    private func put<T: FixedWidthInteger>(_ value: T, at offset: Int, in bytes: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { raw in
            bytes.replaceSubrange(offset..<(offset + raw.count), with: raw)
        }
    }

    private var protectiveMBR: Data {
        var bytes = Data(repeating: 0, count: 512)
        bytes[450] = 0xEE
        bytes[454] = 1
        put(UInt32(sectors - 1), at: 458, in: &bytes)
        bytes[510] = 0x55
        bytes[511] = 0xAA
        return bytes
    }

    private func table(size: Int = 128, start: UInt64 = 300) -> Data {
        var bytes = Data(repeating: 0, count: 128 * size)
        let base = 3 * size // A used entry after three unused slots.
        bytes[base] = 1
        bytes[base + 16] = 2
        put(start, at: base + 32, in: &bytes)
        put(start + 99, at: base + 40, in: &bytes)
        put(legalAttributes, at: base + 48, in: &bytes)
        return bytes
    }

    private func header(_ table: Data, backup: Bool = false, disk: UInt8 = 3, reserved: UInt8 = 0) -> Data {
        var bytes = Data(repeating: 0, count: 512)
        bytes.replaceSubrange(0..<8, with: "EFI PART".utf8)
        put(UInt32(0x0001_0000), at: 8, in: &bytes)
        put(UInt32(92), at: 12, in: &bytes)
        bytes[20] = reserved
        put(backup ? sectors - 1 : 1, at: 24, in: &bytes)
        put(backup ? 1 : sectors - 1, at: 32, in: &bytes)
        put(UInt64(136), at: 40, in: &bytes)
        put(UInt64(1800), at: 48, in: &bytes)
        bytes[56] = disk
        let backupTable = sectors - 1 - UInt64(table.count / 512)
        put(backup ? backupTable : 2, at: 72, in: &bytes)
        put(UInt32(128), at: 80, in: &bytes)
        put(UInt32(table.count / 128), at: 84, in: &bytes)
        put(PartitionDoctor.calculateCRC32(table), at: 88, in: &bytes)
        let crc = PartitionDoctor.calculateCRC32(bytes.prefix(92))
        put(crc, at: 16, in: &bytes)
        return bytes
    }

    private func shared(_ bytes: Data) -> PartitionDoctor.GPTAnalysis {
        PartitionDoctor.analyze(primarySector: header(bytes), backupSector: header(bytes, backup: true),
                                entriesData: (Data([0xee]) + bytes).dropFirst(), diskSectorCount: sectors)
    }

    @Test func strictHeaderRequiresTheEntireReservedTail() {
        let bytes = table()
        let primary = (Data([0xff]) + header(bytes)).dropFirst()
        #expect(PartitionDoctor.parseGPTHeader(primary, expectedLBA: 1) != nil)
        #expect(PartitionDoctor.parseGPTHeader(primary + Data([1])) != nil)
        for count in [92, 93, 511] {
            let short = primary.prefix(count)
            #expect(PartitionDoctor.parseGPTHeader(short) == nil)
            let result = PartitionDoctor.analyze(
                primarySector: short, backupSector: header(bytes, backup: true),
                entriesData: bytes, diskSectorCount: sectors)
            #expect(!result.primaryValid && result.backupValid && !result.isRepairable)
        }
        var tail = header(bytes)
        tail[511] = 1
        #expect(PartitionDoctor.parseGPTHeader(tail) == nil)
        #expect(PartitionDoctor.parseGPTHeader(header(bytes, reserved: 1)) == nil)
    }

    private func expectRejectedDespiteValidCRCs(_ bytes: Data, size: Int) {
        let result = shared(bytes)
        let crc = PartitionDoctor.calculateCRC32(bytes)
        #expect(result.primaryHeader?.entriesCRC == crc && result.backupHeader?.entriesCRC == crc)
        #expect(!result.primaryValid && !result.backupValid && result.entries.isEmpty)
        #expect(!result.conflictingCopies && result.verifiedRecordCount == nil)
        #expect(!result.isRepairable && !result.isSynchronized)
        #expect(PartitionDoctor.parseEntries(bytes, count: 128, entrySize: size)?.count == 1)
    }

    @Test(arguments: [128, 256, 512])
    func onlyStandardAndTypeSpecificAttributeBitsAreAllowed(size: Int) {
        let bytes = table(size: size)
        let valid = shared(bytes)
        #expect(valid.isSynchronized && valid.entries.count == 1)
        #expect(!valid.conflictingCopies && valid.verifiedRecordCount == 1)
        #expect(valid.entries.first?.attributes == legalAttributes)
        for bit in [3, 28, 47] {
            var malformed = bytes
            let attributes = legalAttributes | (UInt64(1) << bit)
            put(attributes, at: 3 * size + 48, in: &malformed)
            expectRejectedDespiteValidCRCs(malformed, size: size)
            let raw = PartitionDoctor.parseEntries(malformed, count: 128, entrySize: size)
            #expect(raw?.first?.attributes == attributes)
        }
    }

    @Test(arguments: [256, 512])
    func usedEntryExtensionsAreReserved(size: Int) {
        for offset in [128, size - 1] {
            var malformed = table(size: size)
            malformed[3 * size + offset] = 1
            expectRejectedDespiteValidCRCs(malformed, size: size)
        }
    }

    @Test func validButConflictingCopiesHaveNoCommonLayout() {
        let primary = table()
        let different = table(start: 700)
        let disagreement = PartitionDoctor.analyze(
            primarySector: header(primary), backupSector: header(different, backup: true),
            primaryEntries: primary, backupEntries: different, diskSectorCount: sectors)
        let differentDisk = PartitionDoctor.analyze(
            primarySector: header(primary), backupSector: header(primary, backup: true, disk: 4),
            entriesData: primary, diskSectorCount: sectors)
        for result in [disagreement, differentDisk] {
            #expect(result.primaryValid && result.backupValid)
            #expect(!result.isSynchronized && !result.isRepairable && result.entries.isEmpty)
            #expect(result.conflictingCopies && result.verifiedRecordCount == nil)
        }
    }

    @Test func aVerifiedEmptyTableCanReportZeroRecords() {
        let result = shared(Data(repeating: 0, count: 128 * 128))
        #expect(result.isSynchronized && result.verifiedRecordCount == 0)
        #expect(!result.conflictingCopies && result.entries.isEmpty)
    }

    @Test func aProtectiveEntryMustCoverThisImageBeforeRepairIsConsidered() {
        let bytes = table()
        func inspect(_ mbr: Data?) -> PartitionDoctor.GPTAnalysis {
            PartitionDoctor.analyze(primarySector: header(bytes), backupSector: Data(repeating: 0, count: 512),
                                    entriesData: bytes, diskSectorCount: sectors, mbrSector: mbr)
        }
        let unobserved = inspect(nil)
        #expect(unobserved.mbrStatus == .notExamined && unobserved.primaryValid && !unobserved.isRepairable)
        for offset in [446, 454, 458, 462] {
            var changed = protectiveMBR
            changed[offset] ^= 1
            let refused = inspect(changed)
            #expect(refused.mbrStatus != .validProtective && !refused.isRepairable)
        }
        #expect(!inspect(protectiveMBR.dropLast()).isRepairable)
        let reviewed = inspect((Data([8]) + protectiveMBR).dropFirst())
        #expect(reviewed.mbrStatus == .validProtective && reviewed.isRepairable && reviewed.reviewedStamp == nil)
    }

    @Test func aShortOpposingTableIsNotEvidenceOfCorruption() {
        let bytes = table()
        func inspect(_ opposite: Data) -> PartitionDoctor.GPTAnalysis {
            PartitionDoctor.analyze(primarySector: header(bytes), backupSector: header(bytes, backup: true),
                                    primaryEntries: bytes, backupEntries: opposite, diskSectorCount: sectors,
                                    mbrSector: protectiveMBR)
        }
        let short = inspect(bytes.dropLast())
        #expect(short.primaryValid && !short.backupValid && !short.isRepairable)
        #expect(short.entries.first?.startingLBA == 300)
        #expect(short.verifiedRecordCount == 1)
        var damaged = bytes
        damaged[3 * 128 + 32] ^= 1
        let complete = inspect(damaged)
        #expect(complete.primaryValid && !complete.backupValid && complete.isRepairable)
        #expect(complete.entries == short.entries)
    }
}
