#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import RecoveryKit
import Testing

@Suite("PartitionDoctor image safety")
struct PartitionDoctorSafetyTests {
    private typealias Failure = PartitionDoctor.PartitionDoctorError
    private let primary = 512
    private let backup = 2047 * 512
    private let primaryTable = 1024..<(34 * 512)

    private func put<T: FixedWidthInteger>(_ value: T, _ offset: Int, into bytes: inout Data) {
        withUnsafeBytes(of: value.littleEndian) {
            bytes.replaceSubrange(offset..<(offset + $0.count), with: $0)
        }
    }

    private func updateCRC(_ bytes: inout Data, table: Bool = false) {
        if table {
            put(PartitionDoctor.calculateCRC32(bytes[primaryTable]), primary + 88, into: &bytes)
        }
        put(UInt32(0), primary + 16, into: &bytes)
        put(PartitionDoctor.calculateCRC32(bytes[primary..<(primary + 92)]), primary + 16, into: &bytes)
    }

    private func withImage(_ body: (URL, Data) throws -> Void) throws {
        let (url, _) = try createSyntheticGPTDiskImage()
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url, Data(contentsOf: url))
    }

    private func expectRefusal(_ image: Data, at url: URL) throws -> PartitionDoctor.GPTAnalysis {
        try image.write(to: url)
        let review = try PartitionDoctor.analyze(fileURL: url)
        #expect(!review.isRepairable)
        #expect(!review.isSynchronized)
        #expect(throws: Failure.notRepairable) { try PartitionDoctor.repair(fileURL: url, expected: review) }
        #expect(throws: Failure.notRepairable) { try PartitionDoctor.repair(fileURL: url) }
        let fd = open(url.path, O_RDWR)
        try #require(fd >= 0)
        defer { close(fd) }
        #expect(throws: Failure.self) { try PartitionDoctor.repairPrimaryFromBackup(fd: fd, diskSectorCount: 2048) }
        #expect(throws: Failure.self) { try PartitionDoctor.repairBackupFromPrimary(fd: fd, diskSectorCount: 2048) }
        #expect(try Data(contentsOf: url) == image)
        return review
    }

    @Test(arguments: [512, 2047 * 512, 1024 + 10, 2015 * 512 + 10])
    func reviewedRepairRestoresOnlyDamagedBytesAndCannotBeReplayed(offset: Int) throws {
        try withImage { url, original in
            var damaged = original
            damaged[offset] ^= 0xFF
            try damaged.write(to: url)
            let reviewed = try PartitionDoctor.analyze(fileURL: url)
            try #require(reviewed.isRepairable)
            let result = try PartitionDoctor.repair(fileURL: url, expected: reviewed)
            #expect(result.isSynchronized)
            #expect(!result.isRepairable)
            #expect(try Data(contentsOf: url) == original)
            #expect(throws: Failure.staleAnalysis) { try PartitionDoctor.repair(fileURL: url, expected: reviewed) }
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test func healthyImageCannotBeOverwrittenByEitherDirection() throws {
        try withImage { url, original in
            let fd = open(url.path, O_RDWR)
            try #require(fd >= 0)
            defer { close(fd) }
            #expect(throws: Failure.notRepairable) { try PartitionDoctor.repairPrimaryFromBackup(fd: fd, diskSectorCount: 2048) }
            #expect(throws: Failure.notRepairable) { try PartitionDoctor.repairBackupFromPrimary(fd: fd, diskSectorCount: 2048) }
            #expect(throws: Failure.notRepairable) { try PartitionDoctor.repair(fileURL: url) }
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test func identicalReplacementAndPayloadOnlyChangeInvalidateReview() throws {
        try withImage { url, original in
            var damaged = original
            damaged[primary] = 0
            try damaged.write(to: url)
            let review = try PartitionDoctor.analyze(fileURL: url)
            let held = open(url.path, O_RDONLY)
            try #require(held >= 0)
            defer { close(held) }
            try damaged.write(to: url, options: .atomic)
            #expect(throws: Failure.staleAnalysis) { try PartitionDoctor.repair(fileURL: url, expected: review) }
            #expect(try Data(contentsOf: url) == damaged)

            let updated = try PartitionDoctor.analyze(fileURL: url)
            let handle = try FileHandle(forWritingTo: url)
            let offset = 100 * 512
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: Data([0x31]))
            try handle.close()
            damaged[offset] = 0x31
            // Use a deterministic mtime even on filesystems with coarse timestamp resolution.
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
            #expect(throws: Failure.staleAnalysis) { try PartitionDoctor.repair(fileURL: url, expected: updated) }
            #expect(try Data(contentsOf: url) == damaged)
        }
    }

    @Test func bufferAnalysisCannotAuthorizeFileRepair() throws {
        try withImage { url, original in
            var damaged = original
            damaged[primary] = 0
            try damaged.write(to: url)
            let analysis = PartitionDoctor.analyze(
                primarySector: damaged[primary..<1024], backupSector: damaged.suffix(512),
                entriesData: damaged[primaryTable], diskSectorCount: 2048, mbrSector: damaged.prefix(512))
            #expect(analysis.isRepairable)
            #expect(throws: Failure.staleAnalysis) { try PartitionDoctor.repair(fileURL: url, expected: analysis) }
            #expect(try Data(contentsOf: url) == damaged)
        }
    }

    @Test func sizesAndCallerSuppliedSectorCountsCannotEscapeTheImage() throws {
        try withImage { url, original in
            let fd = open(url.path, O_RDWR)
            try #require(fd >= 0)
            defer { close(fd) }
            for count: UInt64 in [0, 67, 2047, 2049, .max] {
                #expect(throws: Failure.invalidGeometry) { try PartitionDoctor.analyze(fd: fd, diskSectorCount: count) }
                #expect(throws: Failure.invalidGeometry) { try PartitionDoctor.repairBackupFromPrimary(fd: fd, diskSectorCount: count) }
            }
            #expect(try Data(contentsOf: url) == original)
            for length in [0, 67 * 512, original.count - 1, original.count + 1] {
                let malformed = Data((original + Data([0])).prefix(length))
                try malformed.write(to: url)
                #expect(throws: Failure.invalidGeometry) { try PartitionDoctor.analyze(fileURL: url) }
                #expect(throws: Failure.invalidGeometry) { try PartitionDoctor.repair(fileURL: url) }
                #expect(try Data(contentsOf: url) == malformed)
            }
            let truncated = Data(original.dropLast(512))
            try truncated.write(to: url)
            let review = try PartitionDoctor.analyze(fileURL: url)
            #expect(!review.primaryValid && !review.backupValid && !review.isRepairable)
            #expect(throws: Failure.notRepairable) { try PartitionDoctor.repair(fileURL: url) }
            #expect(try Data(contentsOf: url) == truncated)
        }
    }

    @Test func checksumValidButUnsafeHeaderDoesNotBecomeARepairTarget() throws {
        try withImage { url, original in
            for (offset, value): (Int, UInt64) in [(24, 2), (32, 1), (40, 33), (48, 2015), (72, 34), (72, .max)] {
                var bad = original
                put(value, primary + offset, into: &bad)
                updateCRC(&bad)
                #expect(PartitionDoctor.parseGPTHeader(bad[primary..<1024]) == nil)
                let analysis = try expectRefusal(bad, at: url)
                #expect(!analysis.primaryValid && analysis.backupValid)
            }
            for (offset, value): (Int, UInt32) in [(8, 0), (20, 1), (80, 0), (80, .max), (84, .max)] {
                var bad = original
                put(value, primary + offset, into: &bad)
                updateCRC(&bad)
                #expect(PartitionDoctor.parseGPTHeader(bad[primary..<1024]) == nil)
                let analysis = try expectRefusal(bad, at: url)
                #expect(!analysis.primaryValid && analysis.backupValid)
            }
        }
    }

    @Test func conflictingHeadersAndAmbiguousArrayRefuseRepair() throws {
        try withImage { url, original in
            var conflict = original
            conflict[primary + 56] ^= 1
            updateCRC(&conflict)
            let bothValid = try expectRefusal(conflict, at: url)
            #expect(bothValid.primaryValid && bothValid.backupValid)
            conflict[1024] ^= 1
            let damaged = try expectRefusal(conflict, at: url)
            #expect(!damaged.primaryValid && damaged.backupValid)
            var uncertain = original
            uncertain[primary] = 0
            uncertain[1024 + 56] ^= 1
            _ = try expectRefusal(uncertain, at: url)
        }
    }

    @Test func malformedEntriesRemainInvalidWithRecomputedChecksums() throws {
        try withImage { url, original in
            for (offset, value): (Int, UInt64) in [(32, 33), (32, 2001), (40, 2015), (40, .max)] {
                var bad = original
                put(value, 1024 + offset, into: &bad)
                updateCRC(&bad, table: true)
                bad[backup] = 0
                let analysis = try expectRefusal(bad, at: url)
                #expect(!analysis.primaryValid && !analysis.backupValid && analysis.entries.isEmpty)
            }
            for duplicateID in [false, true] {
                var bad = original
                bad.replaceSubrange(1152..<1280, with: original[1024..<1152])
                if !duplicateID { bad[1152 + 16] ^= 1 }
                put(UInt64(duplicateID ? 2001 : 2000), 1152 + 32, into: &bad)
                put(UInt64(2010), 1152 + 40, into: &bad)
                updateCRC(&bad, table: true)
                bad[backup] = 0
                let analysis = try expectRefusal(bad, at: url)
                #expect(!analysis.primaryValid && !analysis.backupValid)
            }
        }
    }

    @Test func protectiveMBRMustCoverEntireImageWithoutLegacyPartitions() throws {
        try withImage { url, original in
            for offset in [446, 454, 458, 466, 510] {
                var bad = original
                bad[primary] = 0
                bad[offset] ^= 1
                let analysis = try expectRefusal(bad, at: url)
                #expect(analysis.backupValid)
                #expect(analysis.mbrStatus != .validProtective)
            }
        }
    }

    @Test func bufferBoundsAndCRCsAreCheckedOnNonzeroBasedSlices() throws {
        try withImage { _, original in
            let header = try #require(PartitionDoctor.parseGPTHeader(original[512..<1024]))
            #expect(PartitionDoctor.inspectMBR((Data([0]) + original).dropFirst()) == .validProtective)
            #expect(PartitionDoctor.parseEntries(original[primaryTable], count: 128)?.first?.name == "TernData")
            #expect(PartitionDoctor.parseEntries(original, count: .max, entrySize: .max) == nil)
            var malformed = Data(original[primaryTable])
            put(UInt64(0), 32, into: &malformed)
            put(UInt64.max, 40, into: &malformed)
            #expect(PartitionDoctor.parseEntries(malformed, count: 1)?.first?.sectorCount == 0)
            for table in [malformed, Data(original[primaryTable].dropLast())] {
                let analysis = PartitionDoctor.analyze(
                    primarySector: original[512..<1024], backupSector: original.suffix(512),
                    entriesData: table, diskSectorCount: 2048)
                #expect(!analysis.primaryValid && !analysis.backupValid)
                #expect(!analysis.isSynchronized && !analysis.isRepairable)
            }
            let truncated = PartitionDoctor.analyze(
                primarySector: original[512..<1024], backupSector: Data(),
                entriesData: original[primaryTable], diskSectorCount: 2048)
            #expect(truncated.primaryValid && !truncated.backupValid && !truncated.isRepairable)
            for count: UInt64 in [0, 1, 67, .max] {
                #expect(PartitionDoctor.rebuildBackupHeader(from: header, diskSectorCount: count).isEmpty)
                #expect(PartitionDoctor.rebuildPrimaryHeader(from: header, diskSectorCount: count).isEmpty)
            }
        }
    }

    @Test func linkedPathsDirectoriesAndFIFOsAreRejectedWithoutOpeningThemAsImages() throws {
        try withImage { url, original in
            var damaged = original
            damaged[primary] = 0
            try damaged.write(to: url)
            let review = try PartitionDoctor.analyze(fileURL: url)
            let manager = FileManager.default
            let folder = url.deletingLastPathComponent()
            let link = url.appendingPathExtension("link")
            let alias = url.appendingPathExtension("alias")
            let fifo = url.appendingPathExtension("fifo")
            try manager.createSymbolicLink(at: link, withDestinationURL: url)
            defer { try? manager.removeItem(at: link) }
            try manager.createSymbolicLink(at: alias, withDestinationURL: folder)
            defer { try? manager.removeItem(at: alias) }
            try #require(mkfifo(fifo.path, 0o600) == 0)
            defer { try? manager.removeItem(at: fifo) }
            for unsafe in [folder, link, alias.appendingPathComponent(url.lastPathComponent), fifo] {
                #expect(throws: Failure.unsafeImage) { try PartitionDoctor.analyze(fileURL: unsafe) }
                #expect(throws: Failure.unsafeImage) { try PartitionDoctor.repair(fileURL: unsafe, expected: review) }
            }
            let hardLink = url.appendingPathExtension("hardlink")
            try manager.linkItem(at: url, to: hardLink)
            defer { try? manager.removeItem(at: hardLink) }
            for name in [url, hardLink] {
                #expect(throws: Failure.unsafeImage) { try PartitionDoctor.analyze(fileURL: name) }
                #expect(throws: Failure.unsafeImage) { try PartitionDoctor.repair(fileURL: name, expected: review) }
            }
            for name in [folder, url] {
                let fd = open(name.path, O_RDONLY)
                try #require(fd >= 0)
                defer { close(fd) }
                #expect(throws: Failure.unsafeImage) { try PartitionDoctor.analyze(fd: fd, diskSectorCount: 2048) }
                #expect(throws: Failure.unsafeImage) { try PartitionDoctor.repairPrimaryFromBackup(fd: fd, diskSectorCount: 2048) }
            }
            #expect(try Data(contentsOf: url) == damaged)
        }
    }

    @Test func exclusiveLockAndUnsafeDescriptorFlagsPreventWrites() throws {
        try withImage { url, original in
            var damaged = original
            damaged[primary] = 0
            try damaged.write(to: url)
            let review = try PartitionDoctor.analyze(fileURL: url)
            let fd = open(url.path, O_RDWR)
            try #require(fd >= 0)
            defer { close(fd) }
            try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
            #expect(throws: Failure.self) { try PartitionDoctor.analyze(fileURL: url) }
            #expect(throws: Failure.self) { try PartitionDoctor.repair(fileURL: url, expected: review) }
            try #require(flock(fd, LOCK_UN) == 0)
            for flags in [O_RDWR | O_APPEND, O_RDONLY] {
                let unsafe = open(url.path, flags)
                try #require(unsafe >= 0)
                defer { close(unsafe) }
                #expect(throws: Failure.unsafeImage) {
                    try PartitionDoctor.repairPrimaryFromBackup(fd: unsafe, diskSectorCount: 2048)
                }
            }
            #expect(try Data(contentsOf: url) == damaged)
        }
    }

    @Test func knownImageContainersCannotBeMistakenForDamagedGPT() throws {
        try withImage { url, original in
            let signatures: [(Int, [UInt8])] = [
                (0, Array("EVF".utf8)), (0, Array("LVF".utf8)), (0, [0x51, 0x46, 0x49, 0xfb]),
                (0, Array("KDMV".utf8)), (0, Array("vhdxfile".utf8)), (0, Array("DOSEMU".utf8)),
                (backup, Array("koly".utf8)), (backup, Array("conectix".utf8)),
            ]
            for (offset, signature) in signatures {
                var image = original
                image[backup] = 0
                image.replaceSubrange(offset..<(offset + signature.count), with: signature)
                try image.write(to: url)
                #expect(throws: Failure.unsafeImage) { try PartitionDoctor.analyze(fileURL: url) }
                #expect(throws: Failure.unsafeImage) { try PartitionDoctor.repair(fileURL: url) }
                #expect(try Data(contentsOf: url) == image)
            }
        }
    }
}
