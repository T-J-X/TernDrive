import Foundation
import Testing
@testable import TransferKit

/// In-memory file observations. Neither a path lookup nor a Finder request is needed.
struct StorageAnalysisReportChecks {
    private let root = URL(fileURLWithPath: "/fixture/selection", isDirectory: true)

    private func file(_ name: String = "file", inode: UInt64 = 7, bytes: Int64 = 512,
                      allocated: UInt64 = 4096, changed: Int = 3, folder: UInt64 = 2,
                      filesystem: Int32 = 8) -> StorageFile {
        let fingerprint = StorageFingerprint(node: .init(device: 5, inode: inode), size: bytes,
                                             modifiedSeconds: 1, modifiedNanoseconds: 2,
                                             changedSeconds: changed, changedNanoseconds: 4, kind: 0o100000)
        return StorageFile(url: root.appendingPathComponent(name, isDirectory: false), bytes: UInt64(bytes),
                           allocatedBytes: allocated, fingerprint: fingerprint, rootURL: root,
                           rootNode: .init(device: 5, inode: folder),
                           filesystem: .init(first: filesystem, second: 4, type: "apfs"))
    }

    private func report(requested: Bool = true, issues: Int = 0, limited: Bool = false,
                        pathLimit: Bool = false, groups: [StorageDuplicateGroup] = []) -> StorageAnalysisReport {
        StorageAnalysisReport(roots: [root], totalBytes: 1536, allocatedBytes: 12288,
            fileCount: 3, examinedEntries: 4, skippedSymbolicLinks: 0, skippedHardLinks: 0,
            overlappingRoots: 0, largestFiles: [file()], largestFolders: [], duplicateGroups: groups,
            omittedDuplicateGroups: 0, issues: [], issueCount: issues, cancelled: false,
            reachedEntryLimit: limited, duplicateCheckRequested: requested, duplicatePathLimitReached: pathLimit)
    }

    @Test func matchingAnInodeAndPathCannotReplaceTheFileObservation() {
        let scan = report()
        #expect(scan.contains(file()))
        for substitute in [file(bytes: 513), file(allocated: 0), file(changed: 15),
                           file(folder: 3), file(filesystem: 6)] {
            #expect(substitute.id == file().id && substitute.url == file().url)
            #expect(!scan.contains(substitute))
        }
        #expect(!scan.contains(file("moved")))
        #expect(!scan.contains(file(inode: 10)))
    }

    @Test func displayEquivalentPathBytesCannotChangeTheSelectedFile() {
        let composed = file("r\u{e9}sum\u{e9}")
        let decomposed = file("re\u{301}sume\u{301}")
        #expect(composed.url.path == decomposed.url.path)
        #expect(composed.matchesLocation(composed.url))
        #expect(!composed.matchesLocation(decomposed.url))
        #expect(composed != decomposed)
    }

    @Test func cancellationAfterAWorkerReplyPreservesVerifiedGroups() {
        let first = file("one", inode: 8), second = file("two", inode: 9)
        let group = StorageDuplicateGroup(sha256: String(repeating: "a", count: 64),
                                          bytesPerFile: 512, files: [first, second], omittedFiles: 0)
        let completed = report(groups: [group])
        let cancelled = completed.recordingCancellation()
        #expect(!completed.partial && completed.duplicateReview.status == .complete)
        #expect(cancelled.cancelled && cancelled.partial && cancelled.duplicateReview.status == .incomplete)
        #expect(cancelled.duplicateReview.confirmedGroups == 1 && cancelled.contains(first) && cancelled.contains(second))
        #expect(cancelled.totalBytes == completed.totalBytes && cancelled.fileCount == completed.fileCount)
        #expect(!cancelled.contains(file("two", inode: 9, changed: 8)))
    }

    @Test func incompleteOrDisabledChecksCannotReportZero() {
        #expect(report().duplicateReview.confirmedGroups == 0)
        for scan in [report(issues: 1), report(limited: true), report(pathLimit: true), report().recordingCancellation()] {
            #expect(scan.duplicateReview.status == .incomplete && scan.duplicateReview.confirmedGroups == nil)
        }
        let disabled = report(requested: false)
        #expect(!disabled.partial && disabled.duplicateReview.status == .notRequested)
        #expect(disabled.recordingCancellation().duplicateReview.status == .notRequested)
    }

    @Test func progressRejectsRegressionsAndImpossibleCounts() {
        func observation(_ examined: Int, _ files: Int, _ bytes: UInt64, _ hashed: Int) -> StorageAnalysisProgress {
            .init(phase: "Scan", path: "", examinedEntries: examined, uniqueFiles: files, bytes: bytes, hashedFiles: hashed)
        }
        let current = observation(5, 4, 4096, 2)
        #expect(current.follows(nil) && current.follows(current))
        #expect(observation(5, 4, 4096, 3).follows(current))
        for delayed in [observation(4, 4, 4096, 2), observation(5, 3, 4096, 2),
                        observation(5, 4, 4095, 2), observation(5, 4, 4096, 1)] {
            #expect(!delayed.follows(current))
        }
        for invalid in [observation(-1, 0, 0, 0), observation(1, -1, 0, 0), observation(1, 0, 0, -1),
                        observation(2, 3, 0, 0), observation(2, 1, 0, 2)] {
            #expect(!invalid.follows(nil))
        }
    }

    @Test func logicalAndAllocatedTotalsRefuseInvalidOrOverflowingCounts() throws {
        let sparse = try StorageSize(bytes: 65_536, blocks: 1)
        let small = try StorageSize(bytes: 3, blocks: 8)
        let together = try sparse.adding(small)
        #expect(together.logical == 65_539 && together.allocated == 4_608)
        for (bytes, blocks) in [(Int64(-1), Int64(1)), (0, -1), (0, Int64.max)] {
            #expect(throws: StorageAnalysisFailure.invalidSize) { try StorageSize(bytes: bytes, blocks: blocks) }
        }
        let huge = try StorageSize(bytes: .max, blocks: 0)
        let nearLimit = try huge.adding(huge)
        #expect(throws: StorageAnalysisFailure.invalidSize) { try nearLimit.adding(small) }
        let allocated = try StorageSize(bytes: 0, blocks: 1 << 54)
        #expect(throws: StorageAnalysisFailure.invalidSize) { try allocated.adding(allocated) }
    }
}
