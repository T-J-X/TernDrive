import CryptoKit
import Darwin
import DiskDomain
import Foundation
import Testing
import TransferKit
@testable import RecoveryKit

@Suite("Recovery image and evidence admission") struct RecoveryAdmissionTests {
    @Test func unqualifiedProviderDoesNotBecomeReadyFromSourcePresence() async {
        let coordinator = RecoveryCoordinator(mountRegistry: TransferMountRegistry())
        if RecoveryProviderIdentity.qualifiedSHA256 == nil { #expect(await !coordinator.providerAvailable()) }
    }
    @Test func sourceDescriptorIsReadOnlyAndDetectsConcurrentChanges() throws {
        let root = try fixtureDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appending(path: "source.img")
        try Data(repeating: 0, count: 4096).write(to: image)
        let fd = try RecoveryFS.source(image); defer { close(fd) }
        #expect(fcntl(fd, F_GETFL) & O_ACCMODE == O_RDONLY)
        let before = RecoveryFileStamp(try RecoveryFS.info(fd))
        let writer = try FileHandle(forWritingTo: image); try writer.seek(toOffset: 1024); try writer.write(contentsOf: Data([9])); try writer.close()
        #expect(RecoveryFileStamp(try RecoveryFS.info(fd)) != before)
        var byte: UInt8 = 5
        #expect(pwrite(fd, &byte, 1, 0) == -1)
        #expect(errno == EBADF)
    }
    @Test func sourceSymlinksAndNonregularNodesAreRefused() throws {
        let root = try fixtureDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appending(path: "source.img"), link = root.appending(path: "linked.img")
        try Data(repeating: 0, count: 4096).write(to: image)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: image)
        #expect(throws: RecoveryFailure.sourceUnsupported) { try RecoveryFS.source(link) }
        #expect(throws: RecoveryFailure.sourceUnsupported) { try RecoveryFS.source(root) }
    }
    @Test func compressedContainerIsNotMistakenForFlatImage() throws {
        let root = try fixtureDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appending(path: "compressed.img")
        var bytes = Data(repeating: 0, count: 4096)
        bytes.replaceSubrange(3584..<3588, with: Data("koly".utf8)); try bytes.write(to: image)
        #expect(throws: RecoveryFailure.sourceUnsupported) { try RecoveryFS.source(image) }
        bytes = Data(repeating: 0, count: 4096); bytes.replaceSubrange(0..<4, with: Data([0x51, 0x46, 0x49, 0xfb])); try bytes.write(to: image)
        #expect(throws: RecoveryFailure.sourceUnsupported) { try RecoveryFS.source(image) }
    }
    @Test func staleFilesystemIdentityCannotCaptureDestination() throws {
        let root = try fixtureDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let fd = try RecoveryFS.directory(root); defer { close(fd) }
        let fs = try RecoveryFS.filesystem(fd)
        let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "fixture")
        let stale = MountIdentity(mountID: UUID(), generation: 1, disk: disk, filesystemID: "wrong", mountPath: RecoveryFS.mountPath(fs), accessMode: .readWrite)
        #expect(throws: RecoveryFailure.destinationChanged) { try RecoveryFS.validateDestination(fd, mount: stale) }
    }
    @Test func finderReceiptCannotCrossRevokedAttachment() async throws {
        let coordinator = RecoveryCoordinator(mountRegistry: TransferMountRegistry())
        let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "fixture")
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: disk, filesystemID: "1:2", mountPath: "/unopened-fixture", accessMode: .readWrite)
        let receipt = RecoveryReceipt(jobID: UUID(), destinationMount: mount, directory: URL(fileURLWithPath: "/unopened-fixture/Recovery"),
                                      candidateFiles: 1, candidateBytes: 3, scanCompleted: true, cancelled: false, sourceObservationUnchanged: true,
                                      issue: nil, directoryDevice: 1, directoryInode: 2, requiresDiscoveryRegistry: true)
        await #expect(throws: RecoveryFailure.destinationChanged) { try await coordinator.validatedDirectory(for: receipt) }
    }
    @Test func workerEvidenceRejectsMalformedOrOverflowedResult() {
        #expect(RecoveryWorkerReport.parse("TERNDRIVE_RECOVERY_RESULT_V1 completed=1 candidates=2 source_write_attempts=0 reads=4096") == .init(complete: true, candidates: 2, writeAttempts: 0, reads: 4096))
        #expect(RecoveryWorkerReport.parse("TERNDRIVE_RECOVERY_RESULT_V1 completed=1 candidates=-2 source_write_attempts=0 reads=4096") == nil)
        #expect(RecoveryWorkerReport.parse("TERNDRIVE_RECOVERY_RESULT_V1 completed=2 candidates=2 source_write_attempts=0 reads=4096") == nil)
        #expect(RecoveryWorkerReport.parse("TERNDRIVE_RECOVERY_RESULT_V1 completed=1 candidates=100001 source_write_attempts=0 reads=4096") == nil)
        #expect(RecoveryWorkerReport.parse("TERNDRIVE_RECOVERY_RESULT_V1 completed=1 candidates=2 source_write_attempts=0 reads=18446744073709551616") == nil)
    }
    @Test func releasedOutputCaptureCannotAuthorizeAnotherRun() async throws {
        let root = try fixtureDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = RecoveryCoordinator(mountRegistry: TransferMountRegistry())
        let capture = try await coordinator.captureOutputFolder(root)
        await coordinator.releaseOutputFolder()
        let request = RecoveryRequest(sourceImage: root.appending(path: "unopened.img"), output: capture)
        await #expect(throws: RecoveryFailure.destinationChanged) { try await coordinator.run(request) }
    }
    @Test func outputCaptureRejectsNamedFolderReplacementBeforeCreatingFiles() async throws {
        let root = try fixtureDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let output = root.appending(path: "output"), moved = root.appending(path: "moved"), source = root.appending(path: "source.img")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        try Data(repeating: 0, count: 4096).write(to: source)
        let path = "/usr/bin/true"
        let hash = SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: path))).map { String(format: "%02x", $0) }.joined()
        let coordinator = RecoveryCoordinator(mountRegistry: TransferMountRegistry(), provider: .init(path: path, sha256: hash, protected: false))
        let capture = try await coordinator.captureOutputFolder(output)
        try FileManager.default.moveItem(at: output, to: moved)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        await #expect(throws: RecoveryFailure.destinationChanged) { try await coordinator.run(RecoveryRequest(sourceImage: source, output: capture)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path).isEmpty)
    }
    private func fixtureDirectory() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appending(path: "TernDriveRecoveryTest-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]); return url
    }
}
