import Darwin
import DiskDomain
import Foundation
import Testing
@testable import TransferKit

struct ExistingNTFSCaptureTests {
    @Test func `Existing NTFS copy qualification is independent of fresh and arbitrary providers`() {
        let claims = [
            ProviderBuildIdentity(identifier: "ntfs-3g-existing", version: "unqualified", digest: String(repeating: "a", count: 64)),
            ProviderBuildIdentity(identifier: TransferNTFSQualification.providerIdentifier,
                                  version: TransferNTFSQualification.providerVersion, digest: String(repeating: "b", count: 64)),
            ProviderBuildIdentity(identifier: "macfuse", version: "any", digest: String(repeating: "0", count: 64))
        ]
        for claim in claims {
            #expect(!TransferCoordinator.supportsExistingNTFS(providerBuild: claim))
            #expect(throws: TransferFailure.unqualifiedFilesystem("existing NTFS copy qualification")) {
                try TransferExistingNTFSQualification.validate(providerBuild: claim)
            }
        }
    }

    @Test func `Closed existing qualification cannot relabel an ordinary native destination`() async throws {
        guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw TransferFailure.invalidPath }
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent("TernDrive-existing-capture-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let descriptor = try TransferFS.directory(root)
        defer { close(descriptor) }
        let filesystem = try TransferFS.filesystem(descriptor)
        let mount = MountIdentity(mountID: UUID(), generation: 1,
            disk: DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "fixture-only"),
            filesystemID: FilesystemIdentity(filesystem).discoveryID, mountPath: TransferFS.mountPath(filesystem),
            accessMode: .readWrite, ownerUserID: getuid())
        let registry = TransferMountRegistry()
        registry.update([mount])
        let coordinator = TransferCoordinator(receiptDirectory: root.appendingPathComponent("unused-receipts"), mountRegistry: registry)
        let claim = ProviderBuildIdentity(identifier: "ntfs-3g-existing", version: "unqualified", digest: String(repeating: "0", count: 64))
        await #expect(throws: TransferFailure.unqualifiedFilesystem("existing NTFS copy qualification")) {
            try await coordinator.captureExistingNTFSDestination(at: root, mount: mount, providerBuild: claim)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        let native = try await coordinator.captureDestination(at: root, mount: mount)
        #expect(native.publication == .exclusiveRename)
        registry.update([])
        await #expect(throws: TransferFailure.unqualifiedFilesystem("existing NTFS copy qualification")) {
            try await coordinator.captureExistingNTFSDestination(at: root, mount: mount, providerBuild: claim)
        }
    }

    @Test func `Qualification profile refuses incomplete or replaceable artifact closures`() {
        let build = ProviderBuildIdentity(identifier: "fixture-existing", version: "fixture", digest: String(repeating: "a", count: 64))
        let worker = TransferExistingNTFSQualification.Artifact(role: .worker, path: "/Library/fixture-worker", sha256: String(repeating: "b", count: 64))
        #expect(!TransferExistingNTFSQualification.Profile(hostBuild: "fixture", providerBuild: build, artifacts: [worker]).isComplete)
        let complete = TransferExistingNTFSQualification.ArtifactRole.allCases.map { role in
            TransferExistingNTFSQualification.Artifact(role: role, path: "/Users/fixture/\(role.rawValue)", sha256: String(repeating: "c", count: 64))
        }
        #expect(!TransferExistingNTFSQualification.Profile(hostBuild: "fixture", providerBuild: build, artifacts: complete).isComplete)
    }
}
