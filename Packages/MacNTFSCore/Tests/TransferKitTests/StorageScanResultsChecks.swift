import Foundation
import Testing
@testable import TransferKit

/// Synthetic observations only. No paths are opened or enumerated.
struct StorageScanResultsChecks {
    private let root = URL(fileURLWithPath: "/fixture/selection", isDirectory: true)

    private func file(_ name: String, inode: UInt64, bytes: UInt64) -> StorageFile {
        let fingerprint = StorageFingerprint(node: .init(device: 5, inode: inode), size: Int64(bytes),
            modifiedSeconds: 1, modifiedNanoseconds: 2, changedSeconds: 3, changedNanoseconds: 4, kind: 0o100000)
        return StorageFile(url: root.appendingPathComponent(name, isDirectory: false), bytes: bytes,
            allocatedBytes: 4096, fingerprint: fingerprint, rootURL: root, rootNode: .init(device: 5, inode: 2),
            filesystem: .init(first: 8, second: 4, type: "apfs"))
    }

    private func folder(_ name: String, bytes: UInt64) -> StorageFolder {
        StorageFolder(url: root.appendingPathComponent(name, isDirectory: true), bytes: bytes,
                      allocatedBytes: 4096, fileCount: 1)
    }

    @Test(arguments: [false, true])
    func boundedRankingsBreakSizeTiesByPathInEitherOrder(reverse: Bool) {
        var results = StorageScanResults(findDuplicates: false, maximumPathBytes: 0)
        var numbers = Array(1000..<1260)
        if reverse { numbers.reverse() }
        for n in numbers {
            let bytes = UInt64(n % 4)
            results.add(file("item-\(n)", inode: UInt64(n), bytes: bytes))
            results.add(folder("folder-\(n)", bytes: bytes))
        }
        let ranked = numbers.sorted { a, b in a % 4 == b % 4 ? a < b : a % 4 > b % 4 }
        let files = results.largestFiles.map { $0.url.lastPathComponent }
        let folders = results.largestFolders.map { $0.url.lastPathComponent }
        let expectedFiles = ranked.prefix(200).map { "item-\($0)" }
        let expectedFolders = ranked.prefix(100).map { "folder-\($0)" }
        #expect(files == expectedFiles)
        #expect(folders == expectedFolders)
        #expect(results.fileCount == 260 && results.candidates.isEmpty && !results.pathLimitReached)
    }

    @Test func equivalentDisplayNamesRemainDistinctInExactURLOrder() {
        let composed = file("r\u{e9}sum\u{e9}", inode: 3, bytes: 7)
        let decomposed = file("re\u{301}sume\u{301}", inode: 4, bytes: 7)
        var results = StorageScanResults(findDuplicates: false)
        results.add(decomposed)
        results.add(composed)
        #expect(composed.url.path == decomposed.url.path)
        #expect(results.largestFiles == [composed, decomposed])
    }

    @Test func encodedPathsFitExactlyBeforeTheFirstOmission() {
        let first = file("one", inode: 3, bytes: 90)
        let second = file("two spaces here", inode: 4, bytes: 1)
        let cost = first.url.absoluteString.utf8.count + second.url.absoluteString.utf8.count
        var results = StorageScanResults(findDuplicates: true, maximumPathBytes: cost)
        results.add(first)
        results.add(folder("never charged", bytes: 91))
        results.add(second)
        #expect(results.candidates == [first, second] && !results.pathLimitReached)
        results.add(file("third", inode: 5, bytes: 500))
        #expect(results.pathLimitReached && results.candidates == [first, second])
        #expect(results.fileCount == 3 && results.largestFiles.first?.bytes == 500)

        var short = StorageScanResults(findDuplicates: true, maximumPathBytes: cost - 1)
        short.add(first)
        short.add(second)
        #expect(short.pathLimitReached && short.candidates == [first])
    }

    @Test func oversizedPathStopsCandidateRetentionButNotMeasurement() {
        let small = file("a", inode: 3, bytes: 2)
        let large = file("would exceed the remaining path budget", inode: 4, bytes: 3)
        var results = StorageScanResults(findDuplicates: true, maximumPathBytes: small.url.absoluteString.utf8.count)
        results.add(large)
        results.add(small)
        results.add(folder("later", bytes: 5))
        #expect(results.pathLimitReached && results.candidates.isEmpty)
        #expect(results.fileCount == 2 && results.largestFiles == [large, small])
        #expect(results.largestFolders.first?.bytes == 5)
    }

    @Test func candidatesPreserveTraversalOrderBeyondTheDisplayLimit() {
        var results = StorageScanResults(findDuplicates: true)
        let files = (1...205).map { file("item-\($0)", inode: UInt64($0 + 2), bytes: UInt64($0)) }
        for file in files { results.add(file) }
        #expect(results.candidates == files && !results.pathLimitReached)
        #expect(results.fileCount == 205 && results.largestFiles.count == 200)
        #expect(results.largestFiles.first == files.last && results.largestFiles.last == files[5])
    }
}
