#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation
import Synchronization
import Testing
@testable import RecoveryKit

/// Regular-file fixtures exercise the same native scan and writer used by the
/// coordinator. No mount is registered and no device or worker is opened.
struct NativeRecoveryTests {
    private typealias Kind = ParallelFileCarver.CarvedFileKind

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "NativeRecovery-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return root
    }

    private func request(in root: URL, kinds: Set<Kind>?) -> RecoveryRequest {
        let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "fixture")
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: disk, filesystemID: "fixture",
                                  mountPath: root.path, accessMode: .readWrite, ownerUserID: 501)
        return RecoveryRequest(sourceImage: root.appending(path: "source.img"),
                               destinationDirectory: root.appending(path: "out", directoryHint: .isDirectory),
                               destinationMount: mount, allowedKinds: kinds)
    }

    private func candidate(_ offset: UInt64 = 0) -> ParallelFileCarver.CarvedCandidate {
        .init(kind: .jpeg, offsetInSource: offset, byteCount: 3, data: Data([1, 2, 3]))
    }

    @Test func ordinaryUserAndExplicitSignatureSelectionAreRequired() throws {
        #expect(NativeRecoveryScan.permitsUser(real: 501, effective: 501))
        #expect(!NativeRecoveryScan.permitsUser(real: 0, effective: 0))
        #expect(!NativeRecoveryScan.permitsUser(real: 501, effective: 0))
        #expect(!NativeRecoveryScan.permitsUser(real: 0, effective: 501))
        #expect(!NativeRecoveryScan.permitsUser(real: 501, effective: 502))
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try NativeRecoveryScan(request(in: root, kinds: nil)).allowedKinds == Set(Kind.allCases))
        #expect(throws: RecoveryFailure.workerRefused) { try NativeRecoveryScan(request(in: root, kinds: [])) }
    }

    @Test func nativeScanHonorsRequestAndIdentifiesActualEngine() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let job = request(in: root, kinds: [.jpeg])
        var image = Data(repeating: 0, count: 4096)
        let jpeg = Data([0xff, 0xd8, 0xff, 0xe0]) + Data(repeating: 0x42, count: 200) + Data([0xff, 0xd9])
        let pdf = Data("%PDF-1.4\n1 0 obj <</Type/Catalog>> endobj\n%%EOF\n".utf8)
        image.replaceSubrange(512..<(512 + jpeg.count), with: jpeg)
        image.replaceSubrange(1536..<(1536 + pdf.count), with: pdf)
        #expect(Set(ParallelFileCarver.carve(in: image).map(\.kind)) == [.jpeg, .pdf])
        try image.write(to: job.sourceImage)
        try FileManager.default.createDirectory(at: job.destinationDirectory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let (source, stamp) = try RecoveryFS.openSource(job.sourceImage)
        defer { close(source) }
        let output = try RecoveryFS.directory(job.destinationDirectory)
        defer { close(output) }
        let writer = try CandidateWriter(outputFD: output, byteBudget: RecoveryLimits.maximumImageBytes)
        let scan = try NativeRecoveryScan(job)
        let progress = Mutex<RecoveryProgress?>(nil)
        try await scan.run(descriptor: source, imageBytes: UInt64(stamp.size), cancellation: { false },
                           progress: { event in progress.withLock { $0 = event } },
                           onCandidate: { try writer.writeCandidate($0) })
        let last = try #require(progress.withLock { $0 })
        #expect(last.jobID == job.id)
        #expect(last.candidatesFound == 1)
        #expect(RecoveryFS.sourceMatches(job.sourceImage, descriptor: source, stamp: stamp))
        #expect(try Data(contentsOf: job.sourceImage) == image)
        let counts = try writer.verifiedCounts()
        let path = "recovered.1/rec_00000200.jpg"
        #expect(counts.files == 1)
        #expect(counts.bytes == UInt64(jpeg.count))
        #expect(Array(counts.stamps.keys) == [path])
        #expect(try Data(contentsOf: job.destinationDirectory.appending(path: path)) == jpeg)
        let metadata = try RecoveryFS.info(output)
        let receipt = RecoveryReceipt(jobID: job.id, destinationMount: job.destinationMount,
                                      directory: job.destinationDirectory, candidateFiles: counts.files,
                                      candidateBytes: counts.bytes, scanCompleted: true, cancelled: false,
                                      sourceObservationUnchanged: true, issue: nil,
                                      directoryDevice: RecoveryFS.deviceID(metadata.st_dev), directoryInode: UInt64(metadata.st_ino),
                                      requiresDiscoveryRegistry: false, candidateStamps: counts.stamps)
        let wrongDirectory = try RecoveryFS.directory(root)
        defer { close(wrongDirectory) }
        #expect(throws: RecoveryFailure.destinationChanged) { try scan.writeReceipt(receipt, at: wrongDirectory) }
        try scan.writeReceipt(receipt, at: output)
        #expect(throws: RecoveryFailure.io(EEXIST)) { try scan.writeReceipt(receipt, at: output) }
        let bytes = try Data(contentsOf: job.destinationDirectory.appending(path: "TernDrive-recovery-receipt.json"))
        #expect(try bytes == scan.receiptData(receipt))
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(json["schema"] as? Int == 2)
        #expect(json["jobID"] as? String == job.id.uuidString)
        #expect(json["engine"] as? String == "ParallelFileCarver")
        #expect(json["execution"] as? String == "in-process")
        #expect(json["allowedKinds"] as? [String] == ["jpg"])
        #expect(json["providerSHA256"] == nil)
        #expect(!String(decoding: bytes, as: UTF8.self).contains(root.lastPathComponent))
        #expect(!String(decoding: bytes, as: UTF8.self).contains("rec_00000200"))
        let other = try NativeRecoveryScan(request(in: root, kinds: [.jpeg]))
        #expect(throws: RecoveryFailure.workerRefused) { try other.receiptData(receipt) }
    }

    @Test func cancelledScanDoesNotEmitAnotherCandidate() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let job = request(in: root, kinds: [.pdf])
        let bytes = Data("%PDF-1.4\n%%EOF".utf8) + Data(repeating: 0, count: 512)
        try bytes.write(to: job.sourceImage)
        let (source, stamp) = try RecoveryFS.openSource(job.sourceImage)
        defer { close(source) }
        let scan = try NativeRecoveryScan(job)
        await #expect(throws: RecoveryFailure.cancelled) {
            try await scan.run(descriptor: source, imageBytes: UInt64(stamp.size), cancellation: { true },
                               progress: { _ in }, onCandidate: { _ in Issue.record("Unexpected candidate after cancellation") })
        }
        #expect(RecoveryFS.sourceMatches(job.sourceImage, descriptor: source, stamp: stamp))
    }

    @Test func sourceRejectsLinksAndDetectsNamedReplacement() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appending(path: "source.img")
        let bytes = Data(repeating: 0, count: 4096)
        try bytes.write(to: image)
        let (source, stamp) = try RecoveryFS.openSource(image)
        defer { close(source) }
        #expect(fcntl(source, F_GETFL) & O_ACCMODE == O_RDONLY)
        let alias = root.appending(path: "alias.img")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: image)
        #expect(throws: RecoveryFailure.sourceUnsupported) { try RecoveryFS.source(alias) }
        let linkedRoot = root.appending(path: "folder", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
        #expect(throws: RecoveryFailure.invalidPath) { try RecoveryFS.source(linkedRoot.appending(path: "source.img")) }
        try FileManager.default.moveItem(at: image, to: root.appending(path: "old.img"))
        try bytes.write(to: image)
        #expect(!RecoveryFS.sourceMatches(image, descriptor: source, stamp: stamp))
        try FileManager.default.linkItem(at: image, to: root.appending(path: "second.img"))
        #expect(throws: RecoveryFailure.sourceUnsupported) { try RecoveryFS.source(image) }
    }

    @Test func directSourceRejectsNonregularAndUnsupportedImages() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: RecoveryFailure.sourceUnsupported) { try RecoveryFS.source(root) }
        let image = root.appending(path: "source.img")
        try Data(repeating: 0, count: 511).write(to: image)
        #expect(throws: RecoveryFailure.sourceUnsupported) { try RecoveryFS.source(image) }
        var bytes = Data(repeating: 0, count: 4096)
        bytes.replaceSubrange(3584..<3588, with: Data("koly".utf8))
        try bytes.write(to: image)
        #expect(throws: RecoveryFailure.sourceUnsupported) { try RecoveryFS.source(image) }
        let remote = try #require(URL(string: "file://untrusted.invalid" + image.path))
        let nullPath = try #require(URL(string: image.absoluteString + "%00suffix"))
        #expect(throws: RecoveryFailure.sourceUnsupported) { try RecoveryFS.source(remote) }
        #expect(throws: RecoveryFailure.sourceUnsupported) { try RecoveryFS.source(nullPath) }
    }

    @Test func writerRefusesExistingOrSwappedFolders() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let output = try RecoveryFS.directory(root)
        defer { close(output) }
        let writer = try CandidateWriter(outputFD: output, byteBudget: RecoveryLimits.maximumImageBytes)
        #expect(throws: RecoveryFailure.destinationChanged) { try CandidateWriter(outputFD: output, byteBudget: RecoveryLimits.maximumImageBytes) }
        let subdirectory = root.appending(path: "recovered.1", directoryHint: .isDirectory)
        let moved = root.appending(path: "moved", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: subdirectory, to: moved)
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        #expect(throws: RecoveryFailure.destinationChanged) { try writer.writeCandidate(candidate()) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: subdirectory.path).isEmpty)
    }

    @Test func writerRefusesCollisionsAndSameSizeReplacements() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let output = try RecoveryFS.directory(root)
        defer { close(output) }
        let writer = try CandidateWriter(outputFD: output, byteBudget: RecoveryLimits.maximumImageBytes)
        let malformed = ParallelFileCarver.CarvedCandidate(kind: .jpeg, offsetInSource: 0, byteCount: 4, data: Data([0]))
        #expect(throws: RecoveryFailure.outputLimit) { try writer.writeCandidate(malformed) }
        try writer.writeCandidate(candidate())
        #expect(throws: RecoveryFailure.io(EEXIST)) { try writer.writeCandidate(candidate()) }
        let file = root.appending(path: "recovered.1/rec_00000000.jpg")
        #expect(try Data(contentsOf: file) == candidate().data)
        #expect(try writer.verifiedCounts().files == 1)
        try Data([3, 2, 1]).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(throws: RecoveryFailure.destinationChanged) { try writer.verifiedCounts() }
        #expect(writer.totalFiles == 1)
        #expect(writer.totalBytes == 3)
    }

    @Test func enumerationIsBoundedAndExcludesInjectedFilesFromAccounting() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let output = try RecoveryFS.directory(root)
        defer { close(output) }
        let writer = try CandidateWriter(outputFD: output, byteBudget: RecoveryLimits.maximumImageBytes)
        try writer.writeCandidate(candidate())
        let extra = root.appending(path: "recovered.1/rec_00000200.jpg")
        try candidate().data.write(to: extra)
        #expect(throws: RecoveryFailure.outputLimit) { try RecoveryFS.eachName(output, maximum: 0) { _ in } }
        var names: [String] = []
        try RecoveryFS.eachName(output, maximum: 1) { names.append($0) }
        #expect(names == ["recovered.1"])
        #expect(throws: RecoveryFailure.destinationChanged) { try writer.verifiedCounts() }
        #expect(writer.totalFiles == 1)
    }

    @Test func writerRotatesAndPreservesPartialTotals() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let output = try RecoveryFS.directory(root)
        defer { close(output) }
        let writer = try CandidateWriter(outputFD: output, byteBudget: RecoveryLimits.maximumImageBytes)
        let limit = CandidateWriter.filesPerDirectory
        for i in 0..<limit { try writer.writeCandidate(candidate(UInt64(i))) }
        let second = root.appending(path: "recovered.2", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        #expect(throws: RecoveryFailure.destinationChanged) { try writer.writeCandidate(candidate(UInt64(limit))) }
        #expect(writer.totalFiles == limit)
        #expect(writer.totalBytes == UInt64(limit * 3))
        #expect(try FileManager.default.contentsOfDirectory(atPath: second.path).isEmpty)
        try FileManager.default.removeItem(at: second)
        try writer.writeCandidate(candidate(UInt64(limit)))
        let counts = try writer.verifiedCounts()
        #expect(counts.files == limit + 1)
        #expect(counts.bytes == UInt64((limit + 1) * 3))
        #expect(counts.stamps.keys.filter { $0.hasPrefix("recovered.2/") }.count == 1)
    }

    @Test func writerNamesAreCanonical() {
        for kind in Kind.allCases {
            #expect(RecoveryFS.candidateKind(named: "rec_00000000." + kind.rawValue) == kind)
            #expect(RecoveryFS.candidateKind(named: "rec_ffffffffffffffff." + kind.rawValue) == kind)
        }
        for name in ["rec_0000000.jpg", "rec_000000000.jpg", "rec_FFFFFFFF.jpg", "rec_10000000000000000.jpg",
                     "rec_00000000.jpeg", "rec_00000000.jpg.txt", "rec_00000000.JPG", "rec_00000000/1.jpg"] {
            #expect(RecoveryFS.candidateKind(named: name) == nil)
        }
    }
}
