#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation
import Testing
@testable import RecoveryKit

@Suite("Recovery gallery receipt and preview safety")
struct RecoveryGalleryTests {
    private final class Fixture {
        private var stamps = [String: RecoveryFileStamp]()
        let container: URL
        let root: URL
        let job = UUID()
        let mount: MountIdentity

        init(createGroup: Bool = true) throws {
            let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            container = temporary.appendingPathComponent(UUID().uuidString, isDirectory: true)
            root = container.appendingPathComponent("TernDrive Recovery " + job.uuidString, isDirectory: true)
            let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "synthetic")
            mount = MountIdentity(mountID: UUID(), generation: 1, disk: disk, filesystemID: "123:456",
                                  mountPath: temporary.path, accessMode: .readWrite, ownerUserID: getuid())
            try Self.createDirectory(container)
            try Self.createDirectory(root)
            if createGroup { try Self.createDirectory(group()) }
        }

        static func createDirectory(_ url: URL) throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }

        func group(_ index: Int = 1) -> URL { root.appendingPathComponent("recovered.\(index)", isDirectory: true) }
        func cleanUp() { try? FileManager.default.removeItem(at: container) }

        @discardableResult
        func write(_ name: String = "rec_000012ab.jpg", bytes: Data = Data([1, 2, 3]), in folder: URL? = nil) throws -> URL {
            let url = (folder ?? group()).appendingPathComponent(name)
            try bytes.write(to: url, options: .withoutOverwriting)
            guard chmod(url.path, 0o600) == 0 else { throw RecoveryFailure.io(errno) }
            if RecoveryFS.candidateKind(named: name) != nil, url.deletingLastPathComponent() != root {
                try remember(url)
            }
            return url
        }

        func remember(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw RecoveryFailure.io(errno) }
            let group = url.deletingLastPathComponent().lastPathComponent
            stamps["\(group)/\(url.lastPathComponent)"] = RecoveryFileStamp(info)
        }

        func receipt(count: Int = 1, bytes: UInt64 = 3, completed: Bool = true, cancelled: Bool = false,
                     unchanged: Bool = true, issue: String? = nil, jobID: UUID? = nil, directory: URL? = nil,
                     mountID: MountIdentity? = nil, device: UInt64? = nil, inode: UInt64? = nil) throws -> RecoveryReceipt {
            var info = stat()
            guard lstat(root.path, &info) == 0 else { throw RecoveryFailure.io(errno) }
            #if os(Linux)
            let rootDevice = UInt64(info.st_dev)
            #else
            let rootDevice = UInt64(UInt32(bitPattern: info.st_dev))
            #endif
            return RecoveryReceipt(jobID: jobID ?? job, destinationMount: mountID ?? mount, directory: directory ?? root,
                                   candidateFiles: count, candidateBytes: bytes, scanCompleted: completed,
                                   cancelled: cancelled, sourceObservationUnchanged: unchanged, issue: issue,
                                   directoryDevice: device ?? rootDevice, directoryInode: inode ?? UInt64(info.st_ino),
                                   requiresDiscoveryRegistry: true, candidateStamps: stamps)
        }
    }

    @Test func nativeWriterEvidenceBindsTheFirstGalleryRead() throws {
        let fixture = try Fixture(createGroup: false)
        defer { fixture.cleanUp() }
        let root = try RecoveryFS.directory(fixture.root)
        defer { close(root) }
        let writer = try CandidateWriter(outputFD: root, byteBudget: RecoveryLimits.maximumImageBytes)
        let bytes = Data([0xff, 0xd8, 0xff, 0xd9])
        try writer.writeCandidate(.init(kind: .jpeg, offsetInSource: 0x1_2345_6789,
                                        byteCount: UInt64(bytes.count), data: bytes))
        let verified = try writer.verifiedCounts()
        var receipt = try fixture.receipt(count: verified.files, bytes: verified.bytes)
        receipt.candidateStamps = verified.stamps
        try fixture.write("TernDrive-recovery-receipt.json", in: fixture.root)
        let candidate = try #require(RecoveryGallery.candidates(for: receipt).first)
        #expect(candidate.fileName == "rec_123456789.jpg")
        #expect(try RecoveryGallery.previewData(for: candidate, receipt: receipt) == bytes)
        var missingEvidence = receipt
        missingEvidence.candidateStamps = nil
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryGallery.candidates(for: missingEvidence)
        }
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryGallery.previewData(for: candidate, receipt: missingEvidence)
        }
        let source = fixture.group().appendingPathComponent(candidate.fileName)
        try FileManager.default.moveItem(at: source, to: fixture.container.appendingPathComponent("original"))
        try fixture.write(candidate.fileName, bytes: bytes)
        #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryGallery.candidates(for: receipt) }
    }

    @Test func verifiedFilesOnlyAndExactPreviewBytes() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("TernDrive-recovery-receipt.json", in: fixture.root)
        try fixture.write("rec_00001111.png", in: fixture.root)
        try fixture.write(".DS_Store", in: fixture.group())
        let kinds = ParallelFileCarver.CarvedFileKind.allCases
        for (index, kind) in kinds.enumerated() {
            try fixture.write("rec_0000000\(index).\(kind.rawValue)", bytes: Data([UInt8(index)]))
        }
        let receipt = try fixture.receipt(count: kinds.count, bytes: UInt64(kinds.count))
        let candidates = try RecoveryGallery.candidates(for: receipt)
        #expect(candidates.map(\.kind) == kinds)
        #expect(Set(candidates.map(\.id)).count == kinds.count)
        for (index, candidate) in candidates.enumerated() {
            #expect(candidate.canPreview)
            #expect(candidate.byteCount == 1)
            #expect(candidate.offsetHex == "0000000\(index)")
            #expect(!candidate.id.contains(fixture.root.path))
            #expect(try RecoveryGallery.previewData(for: candidate, receipt: receipt) == Data([UInt8(index)]))
        }
        #expect(try RecoveryGallery.candidates(for: receipt, limit: 2) == Array(candidates.prefix(2)))
    }

    @Test func partialAndMismatchedReceiptsCannotSelectOrPreview() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write()
        let candidate = try #require(RecoveryGallery.candidates(for: fixture.receipt()).first)
        let invalid = try [
            fixture.receipt(count: 2, bytes: 6), fixture.receipt(bytes: 4), fixture.receipt(bytes: 0),
            fixture.receipt(count: -1), fixture.receipt(count: Int.max), fixture.receipt(bytes: UInt64.max),
            fixture.receipt(completed: false), fixture.receipt(cancelled: true),
            fixture.receipt(unchanged: false), fixture.receipt(issue: "partial"),
            fixture.receipt(jobID: UUID()), fixture.receipt(device: .max), fixture.receipt(inode: .max)
        ]
        for receipt in invalid {
            #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryGallery.candidates(for: receipt) }
            #expect(throws: RecoveryFailure.destinationChanged) {
                try RecoveryGallery.previewData(for: candidate, receipt: receipt)
            }
        }
        let remount = MountIdentity(mountID: UUID(), generation: 2, disk: fixture.mount.disk,
                                    filesystemID: fixture.mount.filesystemID, mountPath: fixture.mount.mountPath,
                                    accessMode: .readWrite)
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryGallery.previewData(for: candidate, receipt: fixture.receipt(mountID: remount))
        }
    }

    @Test func rejectsLinksAndDirectoriesWithoutOpeningCandidateContent() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let target = fixture.container.appendingPathComponent("target.bin")
        let leaf = try fixture.write("rec_12345678.pdf")
        let receipt = try fixture.receipt()
        let manager = FileManager.default
        try manager.moveItem(at: leaf, to: target)
        try manager.createSymbolicLink(at: leaf, withDestinationURL: target)
        #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryGallery.candidates(for: receipt) }
        try manager.removeItem(at: leaf)
        try manager.linkItem(at: target, to: leaf)
        #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryGallery.candidates(for: receipt) }
        try manager.removeItem(at: leaf)
        try Fixture.createDirectory(leaf)
        #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryGallery.candidates(for: receipt) }
    }

    @Test func refusesSymlinkAncestorsAndReplacedGroup() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write()
        let manager = FileManager.default
        let receipt = try fixture.receipt()
        let candidate = try #require(RecoveryGallery.candidates(for: receipt).first)
        let alias = fixture.container.appendingPathComponent("alias", isDirectory: true)
        try manager.createSymbolicLink(at: alias, withDestinationURL: fixture.container)
        let redirected = try fixture.receipt(directory: alias.appendingPathComponent(fixture.root.lastPathComponent))
        #expect(throws: RecoveryFailure.invalidPath) { try RecoveryGallery.candidates(for: redirected) }
        let displaced = fixture.container.appendingPathComponent("old-group")
        try manager.moveItem(at: fixture.group(), to: displaced)
        try manager.createSymbolicLink(at: fixture.group(), withDestinationURL: displaced)
        #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryGallery.candidates(for: receipt) }
        try manager.removeItem(at: fixture.group())
        try Fixture.createDirectory(fixture.group())
        try fixture.write(bytes: Data([4, 5, 6]))
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryGallery.previewData(for: candidate, receipt: receipt)
        }
    }

    @Test func sameSizeChangesAndInodeReplacementInvalidateSelection() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let file = try fixture.write()
        let receipt = try fixture.receipt()
        let original = try #require(RecoveryGallery.candidates(for: receipt).first)
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data([9, 8, 7]))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryGallery.previewData(for: original, receipt: receipt)
        }
        #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryGallery.candidates(for: receipt) }
        try fixture.remember(file)
        let fresh = try fixture.receipt()
        let updated = try #require(RecoveryGallery.candidates(for: fresh).first)
        try FileManager.default.moveItem(at: file, to: fixture.container.appendingPathComponent("prior"))
        try fixture.write()
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryGallery.previewData(for: updated, receipt: fresh)
        }
    }

    @Test func replacementOfOutputAtIdenticalPathIsRejected() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write()
        let receipt = try fixture.receipt()
        let candidate = try #require(RecoveryGallery.candidates(for: receipt).first)
        try FileManager.default.moveItem(at: fixture.root, to: fixture.container.appendingPathComponent("prior"))
        try Fixture.createDirectory(fixture.root)
        try Fixture.createDirectory(fixture.group())
        try fixture.write()
        #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryGallery.candidates(for: receipt) }
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryGallery.previewData(for: candidate, receipt: receipt)
        }
    }

    @Test func refusesUnboundedOrPartialPreviewReads() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let bytes = Data(repeating: 0x74, count: 131_073)
        let file = try fixture.write(bytes: bytes)
        let receipt = try fixture.receipt(bytes: UInt64(bytes.count))
        let candidate = try #require(RecoveryGallery.candidates(for: receipt).first)
        #expect(try RecoveryGallery.previewData(for: candidate, receipt: receipt) == bytes)
        let handle = try FileHandle(forWritingTo: file)
        let largeSize = UInt64(RecoveryGallery.maximumPreviewBytes) + 1
        try handle.truncate(atOffset: largeSize)
        try handle.close()
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryGallery.previewData(for: candidate, receipt: receipt)
        }
        try fixture.remember(file)
        let largeReceipt = try fixture.receipt(bytes: largeSize)
        let oversized = try #require(RecoveryGallery.candidates(for: largeReceipt).first)
        #expect(!oversized.canPreview)
        #expect(throws: RecoveryFailure.outputLimit) {
            try RecoveryGallery.previewData(for: oversized, receipt: largeReceipt)
        }
    }

    @Test func previewDiscardsShortReadsAndReplacementDuringRead() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let bytes = Data(repeating: 0x74, count: 131_073)
        let file = try fixture.write(bytes: bytes)
        let receipt = try fixture.receipt(bytes: UInt64(bytes.count))
        let candidate = try #require(RecoveryGallery.candidates(for: receipt).first)
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryGallery.previewData(for: candidate, receipt: receipt) {
                try FileManager.default.moveItem(at: file, to: fixture.container.appendingPathComponent("old"))
                try fixture.write(bytes: bytes)
            }
        }
        let fresh = try fixture.receipt(bytes: UInt64(bytes.count))
        let replaced = try #require(RecoveryGallery.candidates(for: fresh).first)
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryGallery.previewData(for: replaced, receipt: fresh) {
                let handle = try FileHandle(forWritingTo: file)
                try handle.truncate(atOffset: 0)
                try handle.close()
            }
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.size] as? NSNumber)?.intValue == 0)
    }

    @Test func permissiveFilesAndUnexpectedOutputNamesAreRefused() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let file = try fixture.write()
        let receipt = try fixture.receipt()
        #expect(chmod(file.path, 0o644) == 0)
        try fixture.remember(file)
        let exposed = try fixture.receipt()
        #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryGallery.candidates(for: exposed) }
        #expect(chmod(file.path, 0o600) == 0)
        try fixture.remember(file)
        let restored = try fixture.receipt()
        try fixture.write("rec_000012AZ.jpg")
        #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryGallery.candidates(for: restored) }
        #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryGallery.candidates(for: receipt) }
    }

    @Test func enumerationBoundsAndCancellation() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let empty = try fixture.receipt(count: 0, bytes: 0)
        #expect(try RecoveryGallery.candidates(for: empty).isEmpty)
        for invalid in [Int.min, -1, 0, 201, Int.max] {
            #expect(throws: RecoveryFailure.outputLimit) { try RecoveryGallery.candidates(for: empty, limit: invalid) }
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try RecoveryGallery.candidates(for: empty)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        for index in 0..<3 { try fixture.write("extra-\(index)", in: fixture.root) }
        #expect(throws: RecoveryFailure.outputLimit) { try RecoveryGallery.candidates(for: empty) }
    }

    @Test func rolloverGroupsAreCheckedBeyondTheDisplayLimit() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        for index in (0..<1_000).reversed() {
            try fixture.write(String(format: "rec_%08x.png", index))
        }
        try Fixture.createDirectory(fixture.group(2))
        let last = try fixture.write("rec_123456789.mp4", in: fixture.group(2))
        let receipt = try fixture.receipt(count: 1_001, bytes: 3_003)
        let items = try RecoveryGallery.candidates(for: receipt)
        #expect(items.count == 200)
        #expect(items.first?.offsetHex == "00000000")
        #expect(items.last?.offsetHex == "000000c7")
        try FileManager.default.removeItem(at: last)
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryGallery.candidates(for: receipt, limit: 1)
        }
    }
}
