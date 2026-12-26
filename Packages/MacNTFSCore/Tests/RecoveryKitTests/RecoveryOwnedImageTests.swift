import CryptoKit
import Darwin
import DiskDomain
import Foundation
import Testing
import TransferKit
@testable import RecoveryKit

/// Invoked only by the owned-image harness, never by default package tests.
@Suite("Owned-image recovery runtime", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["TERNDRIVE_RECOVERY_OWNED_PROOF"] == "1"))
struct RecoveryOwnedImageTests {
    @Test func actualWorkerReturnsVerifiedReceipt() async throws {
        let fixture = try fixture()
        let coordinator = RecoveryCoordinator(mountRegistry: fixture.registry, provider: fixture.provider)
        let receipt = try await coordinator.run(fixture.request)
        #expect(receipt.scanCompleted)
        #expect(receipt.sourceObservationUnchanged)
        #expect(receipt.candidateFiles >= 1)
        #expect(try await coordinator.validatedDirectory(for: receipt) == receipt.directory)
        #expect(try await containsExpectedPNG(directory: receipt.directory, expected: fixture.base.appending(path: "expected.png")))
    }

    @Test func cancellationDrainsWorkerAndKeepsPartialDirectory() async throws {
        let fixture = try fixture()
        let coordinator = RecoveryCoordinator(mountRegistry: fixture.registry, provider: fixture.provider)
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
        let coordinator = RecoveryCoordinator(mountRegistry: TransferMountRegistry(), provider: fixture.provider)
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
        let coordinator = RecoveryCoordinator(mountRegistry: fixture.registry, provider: fixture.provider)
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

    private func fixture() throws -> (base: URL, registry: TransferMountRegistry, provider: RecoveryProvider, request: RecoveryRequest) {
        let env = ProcessInfo.processInfo.environment
        let base = URL(fileURLWithPath: try #require(env["TERNDRIVE_RECOVERY_PROOF_DIRECTORY"]))
        #expect(base.deletingLastPathComponent().path == "/private/tmp")
        guard base.deletingLastPathComponent().path == "/private/tmp", base.lastPathComponent.hasPrefix("TernDriveRecoveryProof-") else {
            throw RecoveryFailure.invalidPath
        }
        let providerPath = try #require(env["TERNDRIVE_RECOVERY_PROOF_WORKER"])
        guard providerPath.contains("/.local/RecoveryProviders/photorec-build-"), providerPath.hasSuffix("/bin/terndrive-photorec") else { throw RecoveryFailure.providerUnavailable }
        let hash = SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: providerPath))).map { String(format: "%02x", $0) }.joined()
        let provider = RecoveryProvider(path: providerPath, sha256: hash, protected: false)
        let destination = base.appending(path: "mounted")
        let fd = try RecoveryFS.directory(destination); defer { close(fd) }
        let fs = try RecoveryFS.filesystem(fd)
        guard RecoveryFS.mountPath(fs) == destination.path, RecoveryFS.type(fs) == "apfs" else { throw RecoveryFailure.destinationChanged }
        let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "owned-image-fixture")
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: disk, filesystemID: RecoveryFS.filesystemID(fs), mountPath: destination.path, accessMode: .readWrite)
        let registry = TransferMountRegistry(); registry.update([mount])
        return (base, registry, provider, RecoveryRequest(sourceImage: base.appending(path: "source.img"), destinationDirectory: destination, destinationMount: mount))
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
