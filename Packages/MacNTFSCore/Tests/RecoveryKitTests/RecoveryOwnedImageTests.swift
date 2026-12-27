import CryptoKit
import Darwin
import DiskDomain
import Foundation
import Testing
import TransferKit
@testable import RecoveryKit

/// Opt-in harness only. These tests exercise the linked scanner. The harness
/// checks any signed or legacy PhotoRec worker separately from this runtime.
@Suite("Owned-image recovery runtime", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["TERNDRIVE_RECOVERY_OWNED_PROOF"] == "1"))
struct RecoveryOwnedImageTests {
    @Test func nativeCarverReturnsVerifiedReceipt() async throws {
        let fixture = try fixture()
        let coordinator = RecoveryCoordinator(mountRegistry: fixture.registry)
        let receipt = try await coordinator.run(fixture.request)
        #expect(receipt.scanCompleted)
        #expect(receipt.sourceObservationUnchanged)
        #expect(receipt.candidateFiles >= 1)
        let bytes = try Data(contentsOf: receipt.directory.appending(path: "TernDrive-recovery-receipt.json"))
        let evidence = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(evidence["engine"] as? String == "ParallelFileCarver")
        #expect(evidence["execution"] as? String == "in-process")
        #expect(evidence["providerSHA256"] == nil)
        #expect(evidence["allowedKinds"] as? [String] == ["png"])
        #expect(try await coordinator.validatedDirectory(for: receipt) == receipt.directory)
        #expect(try await containsExpectedPNG(directory: receipt.directory, expected: fixture.base.appending(path: "expected.png")))
    }

    @Test func cancellationDrainsNativeScannerAndKeepsPartialDirectory() async throws {
        let fixture = try fixture()
        let coordinator = RecoveryCoordinator(mountRegistry: fixture.registry)
        let task = Task {
            try await coordinator.run(fixture.request) { _ in
                Task { await coordinator.cancel(jobID: fixture.request.id) }
            }
        }
        let receipt = try await task.value
        #expect(receipt.cancelled)
        #expect(!receipt.scanCompleted)
        #expect(receipt.sourceObservationUnchanged)
        #expect(FileManager.default.fileExists(atPath: receipt.directory.path))
    }

    @Test func capturedInternalFolderAcceptsImageOnSeparateOwnedVolume() async throws {
        let fixture = try fixture()
        let source = fixture.request.destinationDirectory.appending(path: "owned-source.img")
        try FileManager.default.copyItem(at: fixture.request.sourceImage, to: source)
        let before = SHA256.hash(data: try Data(contentsOf: source))
        let coordinator = RecoveryCoordinator(mountRegistry: TransferMountRegistry())
        let output = try await coordinator.captureOutputFolder(fixture.base)
        #expect(output.mount.filesystemID != fixture.request.destinationMount.filesystemID)
        let receipt = try await coordinator.run(RecoveryRequest(sourceImage: source, output: output))
        #expect(receipt.scanCompleted)
        #expect(receipt.sourceObservationUnchanged)
        #expect(SHA256.hash(data: try Data(contentsOf: source)) == before)
        #expect(try await containsExpectedPNG(directory: receipt.directory, expected: fixture.base.appending(path: "expected.png")))
        #expect(try await coordinator.validatedDirectory(for: receipt) == receipt.directory)
        await #expect(throws: RecoveryFailure.destinationChanged) {
            try await coordinator.run(RecoveryRequest(sourceImage: source, output: output))
        }
    }

    @Test func replacedOutputPathCannotRedirectWritesOrFinder() async throws {
        let fixture = try fixture()
        let coordinator = RecoveryCoordinator(mountRegistry: fixture.registry)
        let original = fixture.request.destinationDirectory.appending(path: "TernDrive Recovery " + fixture.request.id.uuidString)
        let retained = fixture.request.destinationDirectory.appending(path: "Moved-" + fixture.request.id.uuidString)
        let outside = fixture.base.appending(path: "outside-" + fixture.request.id.uuidString)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let receipt = try await coordinator.run(fixture.request) { value in
            if value.bytesRead == 0 {
                _ = rename(original.path, retained.path)
                _ = symlink(outside.path, original.path)
            }
        }
        #expect(!receipt.scanCompleted)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        await #expect(throws: RecoveryFailure.self) { try await coordinator.validatedDirectory(for: receipt) }
    }

    private func fixture() throws -> (base: URL, registry: TransferMountRegistry, request: RecoveryRequest) {
        let env = ProcessInfo.processInfo.environment
        let base = URL(fileURLWithPath: try #require(env["TERNDRIVE_RECOVERY_PROOF_DIRECTORY"]))
        #expect(base.deletingLastPathComponent().path == "/private/tmp")
        guard base.deletingLastPathComponent().path == "/private/tmp", base.lastPathComponent.hasPrefix("TernDriveRecoveryProof-") else {
            throw RecoveryFailure.invalidPath
        }
        let destination = base.appending(path: "mounted")
        let fd = try RecoveryFS.directory(destination); defer { close(fd) }
        let fs = try RecoveryFS.filesystem(fd)
        guard RecoveryFS.mountPath(fs).utf8.elementsEqual(destination.path.utf8),
              RecoveryFS.type(fs) == "apfs" else { throw RecoveryFailure.destinationChanged }
        let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "owned-image-fixture")
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: disk, filesystemID: RecoveryFS.filesystemID(fs),
                                  mountPath: destination.path, accessMode: .readWrite, ownerUserID: fs.f_owner)
        let registry = TransferMountRegistry(); registry.update([mount])
        return (base, registry, RecoveryRequest(sourceImage: base.appending(path: "source.img"),
                                               destinationDirectory: destination, destinationMount: mount, allowedKinds: [.png]))
    }

    private func containsExpectedPNG(directory: URL, expected: URL) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    let bytes = try Data(contentsOf: expected)
                    guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return false }
                    for case let url as URL in enumerator where url.pathExtension == "png" {
                        if try Data(contentsOf: url) == bytes { return true }
                    }
                    return false
                })
            }
        }
    }
}
