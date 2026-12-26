import Darwin
import DiskDomain
import Foundation
import Synchronization
import Testing
@testable import TransferKit

private final class Fixture {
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
        root = URL(fileURLWithPath: String(cString: canonical)).appendingPathComponent("MacNTFS-transfer-\(UUID().uuidString)")
        source = root.appendingPathComponent("source")
        destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let descriptor = open(destination.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw TransferFailure.invalidPath }
        defer { close(descriptor) }
        let filesystem = try TransferFS.filesystem(descriptor)
        mount = MountIdentity(mountID: UUID(), generation: 1,
                              disk: DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "owned-fixture"),
                              filesystemID: FilesystemIdentity(filesystem).discoveryID,
                              mountPath: TransferFS.mountPath(filesystem), accessMode: .readWrite,
                              ownerUserID: getuid())
        registry.update([mount])
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func coordinator(checkpoint: @escaping TransferCheckpointHandler = { _ in }) -> TransferCoordinator {
        TransferCoordinator(receiptDirectory: root.appendingPathComponent("receipts"), mountRegistry: registry, checkpoint: checkpoint)
    }

    func file(_ name: String, bytes: Data = Data("original bytes".utf8)) throws -> URL {
        let url = source.appendingPathComponent(name)
        try bytes.write(to: url)
        return url
    }

    func plan(_ coordinator: TransferCoordinator, sources: [URL], conflicts: TransferConflictPolicy = .ask,
              policy: TransferDestinationPolicy = .native, verify: Bool = true) async throws -> TransferPlan {
        let captured = try await coordinator.captureDestination(at: destination, mount: mount, policy: policy)
        return TransferPlan(sources: sources, destination: captured, conflicts: conflicts, verifyBytes: verify)
    }

    func destinationNames() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: destination.path) }
}

struct TransferTests {
    @Test func `Task cancellation before worker admission prevents all output`() async throws {
        let fixture = try Fixture()
        let input = try fixture.file("file")
        let coordinator = fixture.coordinator()
        let plan = try await fixture.plan(coordinator, sources: [input])
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await coordinator.copy(plan)
        }
        await #expect(throws: TransferFailure.cancelled) { try await operation.value }
        #expect(try fixture.destinationNames().isEmpty)
    }

    @Test func `A replaced destination ancestor cannot escape into another directory`() async throws {
        let fixture = try Fixture()
        let folder = fixture.source.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appendingPathComponent("child"))
        let outside = fixture.root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("untouched".utf8).write(to: outside.appendingPathComponent("marker"))
        let originalDestination = fixture.destination.appendingPathComponent("folder")
        let movedDestination = fixture.root.appendingPathComponent("moved-folder")
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterWrite {
                try FileManager.default.moveItem(at: originalDestination, to: movedDestination)
                try FileManager.default.createSymbolicLink(at: originalDestination, withDestinationURL: outside)
            }
        }
        let plan = try await fixture.plan(coordinator, sources: [folder])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.recentItems.last?.failure == .identityChanged)
        #expect(receipt.cleanupDeferred.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["marker"])
        #expect(try String(contentsOf: outside.appendingPathComponent("marker"), encoding: .utf8) == "untouched")
    }

    @Test func `Stale discovery filesystem identity is rejected during capture`() async throws {
        let fixture = try Fixture()
        let stale = MountIdentity(mountID: fixture.mount.mountID, generation: fixture.mount.generation,
                                  disk: fixture.mount.disk, filesystemID: "-1:-1", mountPath: fixture.mount.mountPath,
                                  accessMode: .readWrite)
        fixture.registry.update([stale])
        let coordinator = fixture.coordinator()
        await #expect(throws: TransferFailure.identityChanged) {
            try await coordinator.captureDestination(at: fixture.destination, mount: stale)
        }
        #expect(try fixture.destinationNames().isEmpty)
    }

    @Test(arguments: [false, true])
    func `Late staging mutation cannot publish a clean verified result`(replacePath: Bool) async throws {
        let fixture = try Fixture()
        let input = try fixture.file("file")
        let directory = fixture.destination
        let coordinator = fixture.coordinator { event in
            if event.kind == .beforePublication {
                let partial = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first!
                if replacePath {
                    try FileManager.default.moveItem(at: partial, to: directory.appendingPathComponent("retained-original-partial"))
                    try Data("intervening staging file".utf8).write(to: partial)
                } else {
                    let handle = try FileHandle(forWritingTo: partial)
                    try handle.write(contentsOf: Data([0]))
                    try handle.close()
                }
            }
        }
        let plan = try await fixture.plan(coordinator, sources: [input])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.recentItems.last?.failure == .identityChanged)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("file").path))
        if replacePath {
            #expect(receipt.cleanupDeferred.count == 1)
            let partial = try #require(fixture.destinationNames().first(where: { $0.hasSuffix(".partial") }))
            #expect(try String(contentsOf: directory.appendingPathComponent(partial), encoding: .utf8) == "intervening staging file")
        }
    }

    @Test func `Late source mutation prevents publication`() async throws {
        let fixture = try Fixture()
        let input = try fixture.file("file")
        let coordinator = fixture.coordinator { event in
            if event.kind == .beforePublication { try Data("changed".utf8).write(to: input) }
        }
        let plan = try await fixture.plan(coordinator, sources: [input])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.recentItems.last?.failure == .sourceChanged)
        #expect(try fixture.destinationNames().isEmpty)
    }

    @Test func `Cancellation after publication retains truthful completed counts`() async throws {
        let fixture = try Fixture()
        let first = try fixture.file("first")
        let second = try fixture.file("second")
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterPublication { throw TransferFailure.cancelled }
        }
        let plan = try await fixture.plan(coordinator, sources: [first, second])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.copiedFiles == 1)
        #expect(receipt.cancelled)
        #expect(try fixture.destinationNames() == ["first"])
        #expect(receipt.recentItems.first?.outcome == .copied)
    }

    @Test func `Nested cancellation records the child and directory metadata omissions remain visible`() async throws {
        let fixture = try Fixture()
        let folder = fixture.source.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appendingPathComponent("child"))
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterWrite { throw TransferFailure.cancelled }
        }
        let plan = try await fixture.plan(coordinator, sources: [folder])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.recentItems.last?.relativePath == "folder/child")
        #expect(receipt.recentItems.last?.failure == .cancelled)
        let empty = fixture.source.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let normal = fixture.coordinator()
        let emptyPlan = try await fixture.plan(normal, sources: [empty])
        let emptyReceipt = try await normal.copy(emptyPlan)
        #expect(emptyReceipt.recentItems.contains(where: { $0.warnings.contains("Ownership, ACLs and filesystem flags are not preserved.") }))
    }

    @Test func `Streams bytes verifies hash preserves xattr and reports metadata limits`() async throws {
        let fixture = try Fixture()
        let input = try fixture.file("file.bin", bytes: Data(repeating: 0x67, count: 2_100_000))
        let fd = open(input.path, O_RDWR)
        try #require(fd >= 0)
        let attribute = Data("metadata".utf8)
        let attributeResult = attribute.withUnsafeBytes { fsetxattr(fd, "user.macntfs", $0.baseAddress, $0.count, 0, 0) }
        try #require(attributeResult == 0)
        close(fd)
        let coordinator = fixture.coordinator()
        let plan = try await fixture.plan(coordinator, sources: [input])
        let result = try await coordinator.copy(plan)
        #expect(result.copiedFiles == 1)
        #expect(result.failedItems == 0)
        #expect(result.bytesCopied == 2_100_000)
        #expect(result.recentItems.first?.sha256?.count == 64)
        #expect(result.recentItems.first?.warnings.isEmpty == false)
        #expect(try Data(contentsOf: fixture.destination.appendingPathComponent("file.bin")) == Data(contentsOf: input))
        let copiedFD = open(fixture.destination.appendingPathComponent("file.bin").path, O_RDONLY)
        defer { close(copiedFD) }
        var value = [UInt8](repeating: 0, count: 8)
        #expect(fgetxattr(copiedFD, "user.macntfs", &value, value.count, 0, 0) == 8)
        #expect(Data(value) == attribute)
        #expect(try fixture.destinationNames() == ["file.bin"])
    }

    @Test(arguments: [TransferConflictPolicy.ask, .skip, .keepBoth])
    func `An intervening file at publication is never overwritten`(policy: TransferConflictPolicy) async throws {
        let fixture = try Fixture()
        let input = try fixture.file("report.txt")
        let target = fixture.destination.appendingPathComponent("report.txt")
        let coordinator = fixture.coordinator { event in
            if event.kind == .beforePublication { try Data("intervening".utf8).write(to: target) }
        }
        let plan = try await fixture.plan(coordinator, sources: [input], conflicts: policy)
        let result = try await coordinator.copy(plan)
        #expect(try String(contentsOf: target, encoding: .utf8) == "intervening")
        #expect(try String(contentsOf: input, encoding: .utf8) == "original bytes")
        #expect(try !fixture.destinationNames().contains(where: { $0.hasSuffix(".partial") }))
        if policy == .keepBoth {
            #expect(result.copiedFiles == 1)
            #expect(try String(contentsOf: fixture.destination.appendingPathComponent("report (2).txt"), encoding: .utf8) == "original bytes")
        } else {
            #expect(result.copiedFiles == 0)
            #expect(result.recentItems.first?.failure == .conflict)
        }
    }

    @Test func `Destination pathname replacement cannot receive writes or cleanup`() async throws {
        let fixture = try Fixture()
        let input = try fixture.file("report.bin", bytes: Data(repeating: 1, count: 2_000_000))
        let destination = fixture.destination
        let old = fixture.root.appendingPathComponent("old-destination")
        let once = Mutex(false)
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterWrite, once.withLock({ value in let was = value; value = true; return !was }) {
                try FileManager.default.moveItem(at: destination, to: old)
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
                try Data("replacement".utf8).write(to: destination.appendingPathComponent("marker"))
            }
        }
        let plan = try await fixture.plan(coordinator, sources: [input])
        let result = try await coordinator.copy(plan)
        #expect(result.copiedFiles == 0)
        #expect(result.recentItems.last?.failure == .identityChanged)
        #expect(result.cleanupDeferred.count == 1)
        #expect(try fixture.destinationNames() == ["marker"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: old.path).count == 1)
    }

    @Test func `Attachment revocation leaves only owned partials and never finalizes`() async throws {
        let fixture = try Fixture()
        let input = try fixture.file("file")
        let registry = fixture.registry
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterWrite { registry.update([]) }
        }
        let plan = try await fixture.plan(coordinator, sources: [input])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.cleanupDeferred.count == 1)
        #expect(receipt.recentItems.last?.failure == .identityChanged)
    }

    @Test func `Source mutation invalidates copy and byte verification`() async throws {
        let fixture = try Fixture()
        let input = try fixture.file("mutable", bytes: Data(repeating: 4, count: 2_000_000))
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterWrite {
                let handle = try FileHandle(forWritingTo: input)
                try handle.seek(toOffset: 0)
                try handle.write(contentsOf: Data([9]))
                try handle.close()
            }
        }
        let plan = try await fixture.plan(coordinator, sources: [input])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.recentItems.first?.failure == .sourceChanged)
        #expect(try fixture.destinationNames().isEmpty)
    }

    @Test func `Source path replaced with a symlink is never followed`() async throws {
        let fixture = try Fixture()
        let input = try fixture.file("mutable")
        let unrelated = try fixture.file("unrelated", bytes: Data("private".utf8))
        let coordinator = fixture.coordinator { event in
            if event.kind == .beforeRead {
                try FileManager.default.removeItem(at: input)
                try FileManager.default.createSymbolicLink(at: input, withDestinationURL: unrelated)
            }
        }
        let plan = try await fixture.plan(coordinator, sources: [input])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.recentItems.first?.failure == .sourceChanged)
        #expect(try fixture.destinationNames().isEmpty)
        #expect(try String(contentsOf: unrelated, encoding: .utf8) == "private")
    }

    @Test func `Symbolic hard links and special files have explicit outcomes`() async throws {
        let fixture = try Fixture()
        let input = try fixture.file("file")
        let hard = fixture.source.appendingPathComponent("hard")
        try FileManager.default.linkItem(at: input, to: hard)
        let symlink = fixture.source.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: fixture.source)
        let fifo = fixture.source.appendingPathComponent("pipe")
        try #require(mkfifo(fifo.path, 0o600) == 0)
        let coordinator = fixture.coordinator()
        let plan = try await fixture.plan(coordinator, sources: [input, hard, symlink, fifo])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.skippedItems == 3)
        #expect(receipt.failedItems == 1)
        #expect(try fixture.destinationNames().isEmpty)
    }

    @Test(arguments: [TransferFailure.noSpace, .cancelled])
    func `Midstream failure removes owned partial and preserves source`(failure: TransferFailure) async throws {
        let fixture = try Fixture()
        let input = try fixture.file("file")
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterWrite { throw failure }
        }
        let plan = try await fixture.plan(coordinator, sources: [input])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.copiedFiles == 0)
        #expect(receipt.cancelled == (failure == .cancelled))
        #expect(receipt.recentItems.last?.failure == failure)
        #expect(try fixture.destinationNames().isEmpty)
        #expect(try String(contentsOf: input, encoding: .utf8) == "original bytes")
    }

    @Test func `Verification detects temporary byte corruption`() async throws {
        let fixture = try Fixture()
        let input = try fixture.file("file")
        let directory = fixture.destination
        let coordinator = fixture.coordinator { event in
            if event.kind == .afterWrite {
                let partial = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first!
                let handle = try FileHandle(forWritingTo: partial)
                try handle.write(contentsOf: Data([0]))
                try handle.close()
            }
        }
        let plan = try await fixture.plan(coordinator, sources: [input])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.recentItems.first?.failure == .verificationFailed)
        #expect(receipt.copiedFiles == 0)
        #expect(try fixture.destinationNames().isEmpty)
    }

    @Test func `FAT32 oversized sparse file fails before staging`() async throws {
        let fixture = try Fixture()
        let input = try fixture.file("too-big", bytes: Data())
        let descriptor = open(input.path, O_RDWR)
        try #require(descriptor >= 0)
        try #require(ftruncate(descriptor, 4_294_967_296) == 0)
        close(descriptor)
        let coordinator = fixture.coordinator()
        let plan = try await fixture.plan(coordinator, sources: [input], policy: .fat32)
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.recentItems.first?.failure == .fileTooLarge(limit: 4_294_967_295))
        #expect(try fixture.destinationNames().isEmpty)
    }

    @Test(arguments: ["CON.txt", "LPT1", "bad:name", "trailing.", "trailing ", "COM¹.txt", "bad?name"])
    func `Windows portability refuses invalid names without rewriting`(name: String) {
        #expect(throws: TransferFailure.invalidName) {
            try TransferDestinationPolicy.fat32.validate(name: name, relativePath: name, byteCount: 1)
        }
    }

    @Test(arguments: [UInt64(4_294_967_294), 4_294_967_295])
    func `FAT32 below and at limit are admitted by size policy`(size: UInt64) throws {
        try TransferDestinationPolicy.fat32.validate(name: "file", relativePath: "file", byteCount: size)
    }

    @Test func `Case and Unicode equivalents become conflicts`() async throws {
        let fixture = try Fixture()
        let input = try fixture.file("CAFÉ.txt")
        let existing = fixture.destination.appendingPathComponent("cafe\u{301}.txt")
        try Data("preserve".utf8).write(to: existing)
        let coordinator = fixture.coordinator()
        let plan = try await fixture.plan(coordinator, sources: [input])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.recentItems.first?.failure == .conflict)
        #expect(try String(contentsOf: existing, encoding: .utf8) == "preserve")
    }

    @Test func `Destination ancestor symlink is refused`() async throws {
        let fixture = try Fixture()
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.destination)
        let coordinator = fixture.coordinator()
        await #expect(throws: TransferFailure.self) {
            try await coordinator.captureDestination(at: alias, mount: fixture.mount)
        }
    }

    @Test func `Nested copy topology is refused`() async throws {
        let fixture = try Fixture()
        let coordinator = fixture.coordinator()
        let plan = try await fixture.plan(coordinator, sources: [fixture.root])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.recentItems.first?.failure == .nestedSourceAndDestination)
        #expect(try fixture.destinationNames().isEmpty)
    }

    @Test func `Incremental tree copying journals every item while bounding retained receipts`() async throws {
        let fixture = try Fixture()
        let folder = fixture.source.appendingPathComponent("Sample.app")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("empty"), withIntermediateDirectories: true)
        for index in 0..<300 { try Data().write(to: folder.appendingPathComponent("item-\(index)")) }
        let coordinator = fixture.coordinator()
        let plan = try await fixture.plan(coordinator, sources: [folder])
        let receipt = try await coordinator.copy(plan)
        #expect(receipt.copiedFiles == 300)
        #expect(receipt.failedItems == 0)
        #expect(receipt.recentItems.count == 256)
        #expect(receipt.itemCount >= 302)
        let lines = try String(contentsOf: receipt.journalURL, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == receipt.itemCount)
        #expect(FileManager.default.fileExists(atPath: fixture.destination.appendingPathComponent("Sample.app/empty").path))
    }
}
