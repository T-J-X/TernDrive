import CryptoKit
import Darwin
import DiskDomain
import Foundation
import Synchronization
import Testing
@testable import TransferKit

/// Exercises the publication strategy on owned APFS directories, not provider admission.
private final class HardLinkFixture {
    let root: URL
    let source: URL
    let destination: URL
    let registry = TransferMountRegistry()
    let mount: MountIdentity

    init() throws {
        guard let canonical = realpath(FileManager.default.temporaryDirectory.path, nil) else {
            throw TransferFailure.io(operation: "canonical fixture parent", code: errno)
        }
        defer { free(canonical) }
        root = URL(fileURLWithPath: String(cString: canonical))
            .appendingPathComponent("MacNTFS-hard-link-\(UUID().uuidString)")
        source = root.appendingPathComponent("source")
        destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let descriptor = try TransferFS.directory(destination)
        defer { close(descriptor) }
        let filesystem = try TransferFS.filesystem(descriptor)
        try #require(FilesystemIdentity(filesystem).type == "apfs")
        mount = MountIdentity(mountID: UUID(), generation: 1,
                              disk: DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1,
                                                 bsdName: "owned-hard-link-fixture"),
                              filesystemID: FilesystemIdentity(filesystem).discoveryID,
                              mountPath: TransferFS.mountPath(filesystem), accessMode: .readWrite,
                              ownerUserID: getuid())
        registry.update([mount])
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func coordinator(checkpoint: @escaping TransferCheckpointHandler = { _ in }) -> TransferCoordinator {
        TransferCoordinator(receiptDirectory: root.appendingPathComponent("receipts"),
                            mountRegistry: registry, checkpoint: checkpoint)
    }

    func file(_ name: String = "report.txt", bytes: Data = Data("original bytes".utf8)) throws -> URL {
        let url = source.appendingPathComponent(name)
        try bytes.write(to: url)
        return url
    }

    func plan(_ coordinator: TransferCoordinator, source: URL,
              conflicts: TransferConflictPolicy = .ask,
              publication: TransferPublication = .exclusiveHardLink) async throws -> TransferPlan {
        let captured = try await coordinator.captureDestination(at: destination, mount: mount)
        let output = TransferDestination(directory: captured.directory, registration: captured.registration,
                                         policy: captured.policy, identity: captured.identity,
                                         filesystem: captured.filesystem,
                                         usesNativeCollisionLookup: captured.usesNativeCollisionLookup,
                                         publication: publication)
        return TransferPlan(sources: [source], destination: output, conflicts: conflicts, verifyBytes: true)
    }

    func destinationNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted()
    }
}

private func hardLinkTemporaryFile(in directory: URL) throws -> URL {
    let candidates = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.hasSuffix(".partial") }
    try #require(candidates.count == 1)
    return try #require(candidates.first)
}

private func hardLinkFileInfo(_ url: URL) throws -> stat {
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw TransferFS.failure("open fixture file") }
    defer { close(descriptor) }
    return try TransferFS.info(descriptor)
}

struct HardLinkPublicationTests {
    @Test func capturedPlanExpiresWhenTheSameMountReturns() async throws {
        let fixture = try HardLinkFixture()
        let coordinator = fixture.coordinator()
        let plan = try await fixture.plan(coordinator, source: fixture.file())
        let original = plan.destination.registration
        #expect(coordinator.registration(for: fixture.mount) == original)
        fixture.registry.update([])
        fixture.registry.update([fixture.mount])
        let current = try #require(coordinator.registration(for: fixture.mount))
        #expect(current != original)
        await #expect(throws: TransferFailure.identityChanged) { try await coordinator.copy(plan) }
        #expect(try fixture.destinationNames().isEmpty)
    }

    @Test(arguments: [TransferPublication.exclusiveRename, .exclusiveHardLink])
    func replacementAtTheLastPrepublicationCheckPreservesTheStagedFile(_ method: TransferPublication) async throws {
        let fixture = try HardLinkFixture()
        let registry = fixture.registry, mount = fixture.mount
        let coordinator = fixture.coordinator { event in
            if event.kind == .beforePublicationSystemCall {
                registry.update([])
                registry.update([mount])
            }
        }
        let plan = try await fixture.plan(coordinator, source: fixture.file(), publication: method)
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.recentItems.last?.failure == .identityChanged)
        let deferred = try #require(receipt.cleanupDeferred.first)
        #expect(deferred.hasSuffix(".partial"))
        #expect(try fixture.destinationNames() == [deferred])
    }

    @Test(arguments: [TransferPublication.exclusiveRename, .exclusiveHardLink], [false, true])
    func replacementAfterPublicationCannotReportSuccess(_ method: TransferPublication, atLastCheck: Bool) async throws {
        let fixture = try HardLinkFixture()
        let registry = fixture.registry, mount = fixture.mount
        let boundary: TransferCheckpoint.Kind = atLastCheck ? .afterPublication :
            (method == .exclusiveHardLink ? .afterLink : .afterRename)
        let coordinator = fixture.coordinator { event in
            if event.kind == boundary {
                registry.update([])
                registry.update([mount])
            }
        }
        let plan = try await fixture.plan(coordinator, source: fixture.file(), publication: method)
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.failedItems == 1)
        #expect(receipt.recentItems.last?.failure == .publicationUncertain(path: "report.txt"))
        #expect(receipt.cleanupDeferred.count == (method == .exclusiveHardLink && !atLastCheck ? 1 : 0))
        let target = fixture.destination.appendingPathComponent("report.txt")
        #expect(try Data(contentsOf: target) == Data("original bytes".utf8))
    }

    @Test(arguments: [TransferPublication.exclusiveRename, .exclusiveHardLink], [false, true])
    func foldedNameAtPublicationPreservesBothWriters(_ method: TransferPublication, sameInode: Bool) async throws {
        let fixture = try HardLinkFixture()
        let input = try fixture.file()
        let target = fixture.destination.appendingPathComponent("report.txt")
        let alias = fixture.destination.appendingPathComponent("REPORT.TXT")
        let other = try fixture.file("other", bytes: Data("other bytes".utf8))
        let linkSource = sameInode ? target : other
        let inserted = Mutex<Bool?>(nil)
        let coordinator = fixture.coordinator { event in
            guard event.kind == .afterPublication else { return }
            let created = Darwin.link(linkSource.path, alias.path) == 0
            guard created || errno == EEXIST else { throw TransferFS.failure("create folded-name competitor") }
            inserted.withLock { $0 = created }
        }
        let plan = try await fixture.plan(coordinator, source: input, publication: method)
        let receipt = try await coordinator.copy(plan)
        let attempted = inserted.withLock { $0 }
        let created = try #require(attempted)
        #expect(try Data(contentsOf: target) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: other) == Data("other bytes".utf8))
        #expect(receipt.cleanupDeferred.isEmpty)
        if created {
            #expect(receipt.copiedFiles == 0)
            #expect(receipt.failedItems == 1)
            #expect(receipt.recentItems.last?.failure == .publicationUncertain(path: "report.txt"))
            #expect(receipt.recentItems.last?.sha256 == nil)
            #expect(try fixture.destinationNames() == ["REPORT.TXT", "report.txt"])
            #expect(try FileIdentity(hardLinkFileInfo(alias)) == FileIdentity(hardLinkFileInfo(linkSource)))
        } else {
            // Case-insensitive APFS already excludes the competitor by name.
            #expect(receipt.copiedFiles == 1)
            #expect(receipt.failedItems == 0)
            #expect(try fixture.destinationNames() == ["report.txt"])
            #expect(try FileIdentity(hardLinkFileInfo(alias)) == FileIdentity(hardLinkFileInfo(target)))
        }
    }

    @Test func `NTFS directory metadata follows the same omission policy as file metadata`() async throws {
        let fixture = try HardLinkFixture()
        let folder = fixture.source.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let child = folder.appendingPathComponent("child.txt")
        let bytes = Data("child content".utf8)
        try bytes.write(to: child)
        let attribute = Data("directory metadata".utf8)
        let sourceFD = try TransferFS.directory(folder)
        defer { close(sourceFD) }
        try #require(attribute.withUnsafeBytes {
            fsetxattr(sourceFD, "user.terndrive.directory", $0.baseAddress, $0.count, 0, 0)
        } == 0)

        let coordinator = fixture.coordinator()
        let plan = try await fixture.plan(coordinator, source: folder)
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.failedItems == 0)
        #expect(receipt.copiedFiles == 1)
        let copiedFolder = fixture.destination.appendingPathComponent("folder")
        #expect(try Data(contentsOf: copiedFolder.appendingPathComponent("child.txt")) == bytes)
        let destinationFD = try TransferFS.directory(copiedFolder)
        defer { close(destinationFD) }
        let copiedAttributeSize = fgetxattr(destinationFD, "user.terndrive.directory", nil, 0, 0, 0)
        let attributeError = errno
        #expect(copiedAttributeSize == -1 && attributeError == ENOATTR)
        #expect(receipt.recentItems.contains {
            $0.relativePath == "folder" && $0.warnings.contains(
                "Extended attributes and resource forks are not preserved by NTFS hard-link publication.")
        })
        #expect(!receipt.recentItems.contains {
            $0.relativePath == "folder" && $0.warnings.contains("Sparse extents were copied as ordinary bytes.")
        })
        #expect(try fixture.destinationNames() == ["folder"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: copiedFolder.path) == ["child.txt"])
    }

    @Test func `Fresh NTFS capture refuses a native filesystem despite a claimed provider identity`() async throws {
        let fixture = try HardLinkFixture()
        let coordinator = fixture.coordinator()
        let claimedProvider = ProviderBuildIdentity(identifier: TransferNTFSQualification.providerIdentifier,
                                                    version: TransferNTFSQualification.providerVersion,
                                                    digest: String(repeating: "0", count: 64))

        await #expect(throws: TransferFailure.unqualifiedFilesystem("apfs")) {
            try await coordinator.captureFreshNTFSDestination(at: fixture.destination, mount: fixture.mount,
                                                              providerBuild: claimedProvider)
        }

        #expect(try fixture.destinationNames().isEmpty)
        let native = try await coordinator.captureDestination(at: fixture.destination, mount: fixture.mount)
        #expect(native.publication == .exclusiveRename)
    }

    @Test func `Provider qualification rejects a foreign provider identity`() {
        let foreignProvider = ProviderBuildIdentity(identifier: "unqualified-provider",
                                                    version: TransferNTFSQualification.providerVersion,
                                                    digest: String(repeating: "0", count: 64))
        #expect(throws: TransferFailure.unqualifiedFilesystem("NTFS host or provider build")) {
            try TransferNTFSQualification.validate(providerBuild: foreignProvider)
        }
    }

    @Test func `Hard link publication verifies bytes and removes only its staging name`() async throws {
        let fixture = try HardLinkFixture()
        let bytes = Data(repeating: 0x67, count: 2_100_038)
        let input = try fixture.file(bytes: bytes)
        let coordinator = fixture.coordinator()
        let plan = try await fixture.plan(coordinator, source: input)

        let receipt = try await coordinator.copy(plan)

        let copied = try #require(receipt.recentItems.first)
        let target = fixture.destination.appendingPathComponent("report.txt")
        #expect(receipt.copiedFiles == 1)
        #expect(receipt.failedItems == 0)
        #expect(receipt.cleanupDeferred.isEmpty)
        #expect(copied.outcome == .copied)
        #expect(copied.bytesCopied == UInt64(bytes.count))
        #expect(copied.sha256 == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        #expect(try Data(contentsOf: target) == bytes)
        #expect(try Data(contentsOf: input) == bytes)
        #expect(try hardLinkFileInfo(target).st_nlink == 1)
        #expect(try fixture.destinationNames() == ["report.txt"])
    }

    @Test(arguments: [TransferConflictPolicy.ask, .skip, .keepBoth])
    func `Late conflicts preserve intervening bytes for every policy`(policy: TransferConflictPolicy) async throws {
        let fixture = try HardLinkFixture()
        let input = try fixture.file()
        let target = fixture.destination.appendingPathComponent("report.txt")
        let intervening = Data("intervening writer".utf8)
        let coordinator = fixture.coordinator { event in
            if event.kind == .beforePublication { try intervening.write(to: target) }
        }
        let plan = try await fixture.plan(coordinator, source: input, conflicts: policy)

        let receipt = try await coordinator.copy(plan)

        #expect(try Data(contentsOf: target) == intervening)
        #expect(try Data(contentsOf: input) == Data("original bytes".utf8))
        #expect(receipt.cleanupDeferred.isEmpty)
        #expect(try !fixture.destinationNames().contains { $0.hasSuffix(".partial") })
        let item = try #require(receipt.recentItems.first)
        if policy == .keepBoth {
            let alternate = fixture.destination.appendingPathComponent("report (2).txt")
            #expect(receipt.copiedFiles == 1)
            #expect(receipt.failedItems == 0)
            #expect(item.relativePath == "report (2).txt")
            #expect(item.outcome == .copied)
            #expect(try Data(contentsOf: alternate) == Data("original bytes".utf8))
            #expect(try hardLinkFileInfo(alternate).st_nlink == 1)
        } else {
            #expect(receipt.copiedFiles == 0)
            #expect(item.failure == .conflict)
            #expect(item.outcome == (policy == .skip ? .skipped : .conflict))
            #expect(try fixture.destinationNames() == ["report.txt"])
        }
    }

    @Test func `Replaced staging entry prevents publication and is not removed`() async throws {
        let fixture = try HardLinkFixture()
        let input = try fixture.file()
        let directory = fixture.destination
        let retained = directory.appendingPathComponent("retained-original-staging")
        let foreign = Data("replacement staging entry".utf8)
        let coordinator = fixture.coordinator { event in
            if event.kind == .beforePublication {
                let temporary = try hardLinkTemporaryFile(in: directory)
                try FileManager.default.moveItem(at: temporary, to: retained)
                try foreign.write(to: temporary)
            }
        }
        let plan = try await fixture.plan(coordinator, source: input)

        let receipt = try await coordinator.copy(plan)

        let deferred = try #require(receipt.cleanupDeferred.first)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.cleanupDeferred.count == 1)
        #expect(receipt.recentItems.last?.failure == .identityChanged)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("report.txt").path))
        #expect(try Data(contentsOf: directory.appendingPathComponent(deferred)) == foreign)
        #expect(try Data(contentsOf: retained) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: input) == Data("original bytes".utf8))
    }

    @Test func `Replacement after linking reports uncertainty and preserves both writers`() async throws {
        let fixture = try HardLinkFixture()
        let input = try fixture.file()
        let target = fixture.destination.appendingPathComponent("report.txt")
        let retained = fixture.destination.appendingPathComponent("retained-published-file")
        let foreign = Data("replacement published entry".utf8)
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterLink {
                try FileManager.default.moveItem(at: target, to: retained)
                try foreign.write(to: target)
            }
        }
        let plan = try await fixture.plan(coordinator, source: input)

        let receipt = try await coordinator.copy(plan)

        #expect(receipt.copiedFiles == 0)
        #expect(receipt.failedItems == 1)
        #expect(receipt.recentItems.last?.failure == .publicationUncertain(path: "report.txt"))
        #expect(receipt.recentItems.last?.sha256 == nil)
        #expect(receipt.cleanupDeferred.isEmpty)
        #expect(try Data(contentsOf: target) == foreign)
        #expect(try Data(contentsOf: retained) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: input) == Data("original bytes".utf8))
        #expect(try fixture.destinationNames() == ["report.txt", "retained-published-file"])
    }

    @Test(arguments: [TransferCheckpoint.Kind.beforePublicationSystemCall, .afterPublicationChecks])
    func stagingReplacementCannotClaimAVerifiedPublication(_ boundary: TransferCheckpoint.Kind) async throws {
        let fixture = try HardLinkFixture()
        let input = try fixture.file()
        let directory = fixture.destination
        let retained = directory.appendingPathComponent("retained-original-staging")
        let foreign = Data("foreign bytes published by the raced pathname".utf8)
        let coordinator = fixture.coordinator { event in
            if event.kind == boundary {
                let temporary = try hardLinkTemporaryFile(in: directory)
                try FileManager.default.moveItem(at: temporary, to: retained)
                try foreign.write(to: temporary)
            }
        }
        let plan = try await fixture.plan(coordinator, source: input)

        let receipt = try await coordinator.copy(plan)

        let deferred = try #require(receipt.cleanupDeferred.first)
        let target = directory.appendingPathComponent("report.txt")
        let temporary = directory.appendingPathComponent(deferred)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.failedItems == 1)
        #expect(receipt.cleanupDeferred.count == 1)
        #expect(receipt.recentItems.last?.sha256 == nil)
        #expect(try Data(contentsOf: temporary) == foreign)
        if boundary == .beforePublicationSystemCall {
            #expect(receipt.recentItems.last?.failure == .identityChanged)
            #expect(try !fixture.destinationNames().contains("report.txt"))
        } else {
            #expect(receipt.recentItems.last?.failure == .publicationUncertain(path: "report.txt"))
            #expect(try Data(contentsOf: target) == foreign)
            #expect(try FileIdentity(hardLinkFileInfo(target)) == FileIdentity(hardLinkFileInfo(temporary)))
        }
        #expect(try Data(contentsOf: retained) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: input) == Data("original bytes".utf8))
    }

    @Test(arguments: [TransferCheckpoint.Kind.afterLink, .beforeTemporaryCleanup, .afterPublication])
    func lateCancellationPreservesTheLastCompletedFile(_ boundary: TransferCheckpoint.Kind) async throws {
        let fixture = try HardLinkFixture()
        let input = try fixture.file()
        let cancellationRequested = Mutex(false)
        let coordinator = fixture.coordinator { event in
            if event.kind == boundary {
                cancellationRequested.withLock { $0 = true }
                throw TransferFailure.cancelled
            }
        }
        let plan = try await fixture.plan(coordinator, source: input)

        let receipt = try await coordinator.copy(plan)

        let requested = cancellationRequested.withLock { $0 }
        #expect(requested)
        #expect(receipt.copiedFiles == 1)
        #expect(receipt.failedItems == 0)
        #expect(!receipt.cancelled)
        #expect(receipt.itemCount == 1)
        #expect(receipt.cleanupDeferred.isEmpty)
        #expect(receipt.recentItems.first?.outcome == .copied)
        #expect(receipt.recentItems.first?.sha256 != nil)
        #expect(receipt.recentItems.first?.failure == nil)
        #expect(try fixture.destinationNames() == ["report.txt"])
        #expect(try Data(contentsOf: fixture.destination.appendingPathComponent("report.txt")) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: input) == Data("original bytes".utf8))
    }

    @Test func lateCancellationStopsBeforeTheNextFile() async throws {
        let fixture = try HardLinkFixture()
        let first = try fixture.file("first")
        let second = try fixture.file("second")
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterLink { throw TransferFailure.cancelled }
        }
        let captured = try await fixture.plan(coordinator, source: first)
        let plan = TransferPlan(sources: [first, second], destination: captured.destination, verifyBytes: true)
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.cancelled)
        #expect(receipt.copiedFiles == 1)
        #expect(receipt.recentItems.first?.outcome == .copied)
        #expect(receipt.recentItems.last?.failure == .cancelled)
        #expect(try fixture.destinationNames() == ["first"])
    }

    @Test func `Revocation after linking retains both names and reports uncertain publication`() async throws {
        let fixture = try HardLinkFixture()
        let input = try fixture.file()
        let registry = fixture.registry
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterLink { registry.update([]) }
        }
        let plan = try await fixture.plan(coordinator, source: input)

        let receipt = try await coordinator.copy(plan)

        let deferred = try #require(receipt.cleanupDeferred.first)
        let target = fixture.destination.appendingPathComponent("report.txt")
        let temporary = fixture.destination.appendingPathComponent(deferred)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.failedItems == 1)
        #expect(receipt.cleanupDeferred.count == 1)
        #expect(receipt.recentItems.last?.failure == .publicationUncertain(path: "report.txt"))
        #expect(try Data(contentsOf: target) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: temporary) == Data("original bytes".utf8))
        #expect(try FileIdentity(hardLinkFileInfo(target)) == FileIdentity(hardLinkFileInfo(temporary)))
        #expect(try hardLinkFileInfo(target).st_nlink == 2)
        #expect(try Data(contentsOf: input) == Data("original bytes".utf8))
    }

    @Test func `Deferred staging names survive decoding the completed receipt journal`() async throws {
        let fixture = try HardLinkFixture()
        let input = try fixture.file()
        let registry = fixture.registry
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterLink { registry.update([]) }
        }
        let plan = try await fixture.plan(coordinator, source: input)

        let receipt = try await coordinator.copy(plan)
        let journalData = try Data(contentsOf: receipt.journalURL)
        let records = try journalData.split(separator: UInt8(10)).map {
            try JSONDecoder().decode(TransferItemReceipt.self, from: Data($0))
        }

        let persisted = try #require(records.last)
        #expect(records.count == receipt.itemCount)
        #expect(persisted.relativePath == "report.txt")
        #expect(persisted.failure == .publicationUncertain(path: "report.txt"))
        #expect(persisted.remainingTemporaryPaths == receipt.cleanupDeferred)
        #expect(persisted.remainingTemporaryPaths?.count == 1)
        let deferred = try #require(persisted.remainingTemporaryPaths?.first)
        #expect(try Data(contentsOf: fixture.destination.appendingPathComponent(deferred)) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: input) == Data("original bytes".utf8))
    }

    @Test func `Uncertain publication stops the job before its remaining sources`() async throws {
        let fixture = try HardLinkFixture()
        let first = try fixture.file("first")
        let second = try fixture.file("second", bytes: Data("second source".utf8))
        let target = fixture.destination.appendingPathComponent("first")
        let retained = fixture.destination.appendingPathComponent("retained-first")
        let foreign = Data("foreign first entry".utf8)
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterLink, event.relativePath == "first" {
                try FileManager.default.moveItem(at: target, to: retained)
                try foreign.write(to: target)
            }
        }
        let capturedPlan = try await fixture.plan(coordinator, source: first)
        let plan = TransferPlan(sources: [first, second], destination: capturedPlan.destination, verifyBytes: true)

        let receipt = try await coordinator.copy(plan)

        #expect(receipt.copiedFiles == 0)
        #expect(receipt.failedItems == 1)
        #expect(receipt.itemCount == 1)
        #expect(receipt.recentItems.last?.relativePath == "first")
        #expect(receipt.recentItems.last?.failure == .publicationUncertain(path: "first"))
        #expect(try fixture.destinationNames() == ["first", "retained-first"])
        #expect(try Data(contentsOf: target) == foreign)
        #expect(try Data(contentsOf: retained) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: first) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: second) == Data("second source".utf8))
    }

    @Test func `Staging replacement before cleanup preserves foreign bytes and warns on the copied receipt`() async throws {
        let fixture = try HardLinkFixture()
        let input = try fixture.file()
        let directory = fixture.destination
        let retained = directory.appendingPathComponent("retained-staging-link")
        let foreign = Data("foreign staging bytes".utf8)
        let coordinator = fixture.coordinator { event in
            if event.kind == .beforeTemporaryCleanup {
                let temporary = try hardLinkTemporaryFile(in: directory)
                try FileManager.default.moveItem(at: temporary, to: retained)
                try foreign.write(to: temporary)
            }
        }
        let plan = try await fixture.plan(coordinator, source: input)

        let receipt = try await coordinator.copy(plan)

        let copied = try #require(receipt.recentItems.first)
        let deferred = try #require(receipt.cleanupDeferred.first)
        let target = directory.appendingPathComponent("report.txt")
        #expect(receipt.copiedFiles == 1)
        #expect(receipt.failedItems == 0)
        #expect(receipt.cleanupDeferred.count == 1)
        #expect(copied.outcome == .copied)
        #expect(copied.failure == nil)
        #expect(copied.warnings.contains("The copied file is published; its staging name could not be safely removed."))
        #expect(try Data(contentsOf: directory.appendingPathComponent(deferred)) == foreign)
        #expect(try Data(contentsOf: target) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: retained) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: input) == Data("original bytes".utf8))
    }
}
