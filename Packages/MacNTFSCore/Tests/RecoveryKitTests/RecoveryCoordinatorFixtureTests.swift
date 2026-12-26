#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation
import Synchronization
import Testing
import TransferKit
@testable import RecoveryKit

/// Only the volume facts are simulated. The coordinator, source checks, carver,
/// writer, receipt and gallery use real descriptors within a private test folder.
struct RecoveryCoordinatorFixtureTests {
    private enum Mode: Sendable {
        case ready, same, tooSmall, overflow, noBlockSize, unknownID, remote, readOnly, wrongType, changed
    }

    private final class Fixture: Sendable {
        let root: URL
        let source: URL
        let output: URL
        let registry = TransferMountRegistry()
        let mode = Mutex(Mode.ready)
        let jpeg = Data([0xff, 0xd8, 0xff, 0xe0]) + Data(repeating: 0x41, count: 200) + Data([0xff, 0xd9])

        init() throws {
            root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appending(path: "RecoveryFlow-" + UUID().uuidString, directoryHint: .isDirectory)
            source = root.appending(path: "input.img")
            output = root.appending(path: "output", directoryHint: .isDirectory)
            let manager = FileManager.default
            try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try manager.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var bytes = Data(repeating: 0, count: 4096)
            bytes.replaceSubrange(512..<(512 + jpeg.count), with: jpeg)
            let pdf = Data("%PDF-1.4\n1 0 obj <</Type/Catalog>> endobj\n%%EOF\n".utf8)
            bytes.replaceSubrange(2048..<(2048 + pdf.count), with: pdf)
            try bytes.write(to: source, options: .withoutOverwriting)
        }

        func clean() throws { try FileManager.default.removeItem(at: root) }

        func coordinator() -> RecoveryCoordinator {
            let storage = RecoveryStorage { [self] descriptor in
                let value = mode.withLock { $0 }
                let isSource = try RecoveryFS.info(descriptor).st_mode & S_IFMT == S_IFREG
                let sourceID = value == .same ? "2:1" : (value == .unknownID ? "0:0" : "1:1")
                return RecoveryVolume(
                    filesystemID: isSource ? sourceID : (value == .changed ? "2:2" : "2:1"),
                    mountPath: output.path, type: value == .wrongType ? "msdos" : "apfs",
                    local: value != .remote, readOnly: value == .readOnly,
                    availableBlocks: value == .overflow ? UInt64.max : (value == .tooSmall ? 7 : 16_384),
                    blockSize: value == .noBlockSize ? 0 : 512
                )
            }
            return RecoveryCoordinator(mountRegistry: registry, storage: storage)
        }

        func request(_ coordinator: RecoveryCoordinator) async throws -> RecoveryRequest {
            let selected = try RecoveryImageSelection.capture(source)
            let folder = try await coordinator.captureOutputFolder(output)
            return RecoveryRequest(selectedSource: selected, output: folder, allowedKinds: [.jpeg])
        }

        func checkEmpty(_ url: URL) throws {
            #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty)
        }
    }

    @Test func selectionThroughReceiptAndPreviewUsesTheOriginalCandidateBytes() async throws {
        let fixture = try Fixture()
        defer { try? fixture.clean() }
        let coordinator = fixture.coordinator()
        let original = try Data(contentsOf: fixture.source)
        let request = try await fixture.request(coordinator)
        let receipt = try await coordinator.run(request)
        #expect(receipt.jobID == request.id)
        #expect(receipt.scanCompleted && receipt.sourceObservationUnchanged && !receipt.cancelled)
        #expect(receipt.issue == nil)
        #expect(receipt.candidateFiles == 1)
        #expect(receipt.candidateBytes == UInt64(fixture.jpeg.count))
        let folder = try await coordinator.validatedDirectory(for: receipt)
        #expect(folder == receipt.directory)
        let record = try Data(contentsOf: folder.appending(path: NativeRecoveryScan.receiptName))
        let fields = try #require(JSONSerialization.jsonObject(with: record) as? [String: Any])
        #expect(fields["engine"] as? String == "ParallelFileCarver")
        #expect(fields["allowedKinds"] as? [String] == ["jpg"])
        #expect(fields["scanCompleted"] as? Bool == true)
        let candidates = try RecoveryGallery.candidates(for: receipt)
        #expect(candidates.count == 1)
        let candidate = try #require(candidates.first)
        #expect(try RecoveryGallery.previewData(for: candidate, receipt: receipt) == fixture.jpeg)
        #expect(try Data(contentsOf: fixture.source) == original)
        await #expect(throws: RecoveryFailure.destinationChanged) { try await coordinator.run(request) }
        fixture.mode.withLock { $0 = .changed }
        await #expect(throws: RecoveryFailure.destinationChanged) { try await coordinator.validatedDirectory(for: receipt) }
    }

    @Test func overlappingCandidatesCannotExceedTheAdmittedImageSize() async throws {
        let fixture = try Fixture()
        defer { try? fixture.clean() }
        let coordinator = fixture.coordinator()
        let mebibyte = 1_024 * 1_024
        var image = Data(repeating: 0, count: 8 * mebibyte)
        // Two independently valid extents cross a worker boundary. Together
        // their declared lengths would require 12 MiB in an 8 MiB budget.
        for (offset, pagesHigh) in [(0, UInt8(8)), (4 * mebibyte - 65_536, UInt8(4))] {
            image.replaceSubrange(offset..<(offset + 16), with: "SQLite format 3\0".utf8)
            image[offset + 16] = 0x10
            image[offset + 30] = pagesHigh
        }
        try image.write(to: fixture.source)
        let selected = try RecoveryImageSelection.capture(fixture.source)
        let folder = try await coordinator.captureOutputFolder(fixture.output)
        let request = RecoveryRequest(selectedSource: selected, output: folder, allowedKinds: [.sqlite])
        let receipt = try await coordinator.run(request)
        #expect(!receipt.scanCompleted && !receipt.cancelled && receipt.sourceObservationUnchanged)
        #expect(receipt.candidateFiles == 1)
        #expect(receipt.candidateBytes == UInt64(4 * mebibyte) || receipt.candidateBytes == UInt64(8 * mebibyte))
        #expect(receipt.issue?.contains("output limit") == true)
        let directory = receipt.directory.appending(path: "recovered.1")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let file = try #require(files.first)
        #expect(try Data(contentsOf: file).count == receipt.candidateBytes)
        let record = try Data(contentsOf: receipt.directory.appending(path: NativeRecoveryScan.receiptName))
        let fields = try #require(JSONSerialization.jsonObject(with: record) as? [String: Any])
        #expect(fields["scanCompleted"] as? Bool == false)
        #expect(fields["candidateFiles"] as? Int == 1)
        #expect(try Data(contentsOf: fixture.source) == image)
    }

    @Test func admissionRejectsUnknownStorageAndOverflowBeforeCreatingOutput() async throws {
        let fixture = try Fixture()
        defer { try? fixture.clean() }
        let coordinator = fixture.coordinator()
        for (mode, failure) in [(Mode.same, RecoveryFailure.sameFilesystem), (.tooSmall, .insufficientSpace),
                                (.overflow, .insufficientSpace), (.noBlockSize, .insufficientSpace),
                                (.unknownID, .sourceUnsupported)] {
            fixture.mode.withLock { $0 = mode }
            let job = try await fixture.request(coordinator)
            await #expect(throws: failure) { try await coordinator.run(job) }
            try fixture.checkEmpty(fixture.output)
        }
        for (mode, failure) in [(Mode.remote, RecoveryFailure.unsupportedDestination),
                                (.readOnly, .readOnlyDestination), (.wrongType, .unsupportedDestination)] {
            fixture.mode.withLock { $0 = mode }
            await #expect(throws: failure) { try await coordinator.captureOutputFolder(fixture.output) }
            try fixture.checkEmpty(fixture.output)
        }
    }

    @Test func replacingEitherSelectionDoesNotRedirectTheScan() async throws {
        let fixture = try Fixture()
        defer { try? fixture.clean() }
        let coordinator = fixture.coordinator()
        let first = try await fixture.request(coordinator)
        let bytes = try Data(contentsOf: fixture.source)
        try bytes.write(to: fixture.source, options: .atomic)
        await #expect(throws: RecoveryFailure.sourceChanged) { try await coordinator.run(first) }
        try fixture.checkEmpty(fixture.output)
        let second = try await fixture.request(coordinator)
        let moved = fixture.root.appending(path: "old", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: fixture.output, to: moved)
        try FileManager.default.createDirectory(at: fixture.output, withIntermediateDirectories: false)
        await #expect(throws: RecoveryFailure.destinationChanged) { try await coordinator.run(second) }
        try fixture.checkEmpty(fixture.output)
        try fixture.checkEmpty(moved)
    }

    @Test func registryMustStillContainTheSelectedMountForReview() async throws {
        let fixture = try Fixture()
        defer { try? fixture.clean() }
        let coordinator = fixture.coordinator()
        let mount = try await coordinator.captureOutputFolder(fixture.output).mount
        await coordinator.releaseOutputFolder()
        let job = RecoveryRequest(sourceImage: fixture.source, destinationDirectory: fixture.output,
                                  destinationMount: mount, allowedKinds: [.jpeg])
        await #expect(throws: RecoveryFailure.destinationChanged) { try await coordinator.run(job) }
        try fixture.checkEmpty(fixture.output)
        fixture.registry.update([mount])
        let receipt = try await coordinator.run(job)
        #expect(receipt.scanCompleted)
        #expect(try await coordinator.validatedDirectory(for: receipt) == receipt.directory)
        fixture.registry.update([])
        await #expect(throws: RecoveryFailure.destinationChanged) { try await coordinator.validatedDirectory(for: receipt) }
    }

    @Test func lostDestinationDuringScanPreventsCompletionAndReceiptPublication() async throws {
        let fixture = try Fixture()
        defer { try? fixture.clean() }
        let coordinator = fixture.coordinator()
        let job = try await fixture.request(coordinator)
        let receipt = try await coordinator.run(job) { _ in fixture.mode.withLock { $0 = .changed } }
        #expect(!receipt.scanCompleted && receipt.issue != nil && receipt.candidateStamps == nil)
        #expect(!FileManager.default.fileExists(atPath: receipt.directory.appending(path: NativeRecoveryScan.receiptName).path))
        #expect(throws: (any Error).self) { try RecoveryGallery.candidates(for: receipt) }
    }

    @Test func occupiedReceiptPathCannotBeReplacedOrReportedAsSuccess() async throws {
        let fixture = try Fixture()
        defer { try? fixture.clean() }
        let coordinator = fixture.coordinator()
        let job = try await fixture.request(coordinator)
        let record = fixture.output.appending(path: "TernDrive Recovery " + job.id.uuidString, directoryHint: .isDirectory)
            .appending(path: NativeRecoveryScan.receiptName)
        let marker = Data("preserve".utf8)
        let receipt = try await coordinator.run(job) { _ in
            try? marker.write(to: record, options: .withoutOverwriting)
        }
        #expect(try Data(contentsOf: record) == marker)
        #expect(!receipt.scanCompleted && receipt.issue != nil && receipt.candidateStamps == nil)
        #expect(receipt.candidateFiles == 1)
        #expect(throws: (any Error).self) { try RecoveryGallery.candidates(for: receipt) }
    }
}
