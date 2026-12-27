import Darwin
import DiskDomain
import Foundation
import Testing
@testable import TransferKit

private final class BackupFixture {
    let root: URL
    let source: URL
    let destination: URL
    let receipts: URL
    let registry = TransferMountRegistry()
    let mount: MountIdentity
    let volumeIdentity = BackupVolumeIdentity(filesystem: .exfat, volumeUUID: "TEST-VOLUME", partitionUUID: "TEST-PARTITION",
        physicalSerial: "TEST-DEVICE", physicalGeometry: DiskGeometry(sizeBytes: 1_048_576, logicalSectorSize: 512, physicalSectorSize: 512),
        partitionExtent: PartitionExtent(startBytes: 512, lengthBytes: 524_288, typeIdentifier: "TEST-DATA"))

    init() throws {
        guard let canonical = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw TransferFailure.invalidPath }
        defer { free(canonical) }
        root = URL(fileURLWithPath: String(cString: canonical)).appendingPathComponent("TernDrive-backup-test-\(UUID().uuidString)")
        source = root.appendingPathComponent("source")
        destination = root.appendingPathComponent("destination")
        receipts = root.appendingPathComponent("receipts")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let descriptor = try TransferFS.directory(destination)
        defer { close(descriptor) }
        let filesystem = try TransferFS.filesystem(descriptor)
        mount = MountIdentity(mountID: UUID(), generation: 1,
                              disk: DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "backup-test"),
                              filesystemID: FilesystemIdentity(filesystem).discoveryID,
                              mountPath: TransferFS.mountPath(filesystem), accessMode: .readWrite, ownerUserID: getuid())
        registry.update([mount])
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    func file(_ name: String = "document", data: Data = Data("verified bytes".utf8)) throws -> URL {
        let url = source.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
    func plan(job: BackupJob? = nil, mount currentMount: MountIdentity? = nil,
              allowReconnection: Bool = false, volumeIdentity override: BackupVolumeIdentity? = nil) async throws -> BackupPlan {
        let transfer = TransferCoordinator(receiptDirectory: receipts, mountRegistry: registry)
        let target = try await transfer.captureDestination(at: destination, mount: currentMount ?? mount)
        return BackupPlan(job: job ?? BackupJob(name: "Test", sources: [source]), destination: target,
                          volumeIdentity: override ?? volumeIdentity, allowReconnection: allowReconnection)
    }
    func reattach() -> MountIdentity {
        let next = MountIdentity(mountID: UUID(), generation: 2,
            disk: DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 2, bsdName: "new-backup-test"),
            filesystemID: mount.filesystemID, mountPath: mount.mountPath, accessMode: .readWrite, ownerUserID: getuid())
        registry.update([next])
        return next
    }
    func service(checkpoint: @escaping TransferCheckpointHandler = { _ in }) -> BackupCoordinator {
        BackupCoordinator(receiptDirectory: receipts, mountRegistry: registry, checkpoint: checkpoint)
    }
    func dataFiles(in directory: URL) throws -> [URL] {
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])!
        return try enumerator.compactMap { $0 as? URL }.filter {
            guard $0.lastPathComponent != ".terndrive-backup-identity" else { return false }
            return try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        }
    }
}

struct BackupTests {
    @Test func `Volume identity capture requires current unique exact disk observations`() throws {
        let fixture = try BackupFixture()
        let mount = fixture.mount
        let physical = DiskSnapshot(identity: DiskIdentity(helperEpoch: mount.disk.helperEpoch, attachmentID: UUID(),
            generation: 1, bsdName: "fixture-parent"), displayName: "Fixture", kind: .physical,
            geometry: fixture.volumeIdentity.physicalGeometry, serialNumber: "TEST-DEVICE", topologyComplete: true)
        func partition(identity: DiskIdentity = mount.disk, observed: MountIdentity = mount) -> DiskSnapshot {
            DiskSnapshot(identity: identity, displayName: "Same label is irrelevant", kind: .partition,
                parentIDs: [physical.id], partitionExtent: fixture.volumeIdentity.partitionExtent, partitionUUID: "TEST-PARTITION",
                volume: VolumeSnapshot(filesystem: .exfat, uuid: "TEST-VOLUME", mount: observed), topologyComplete: true)
        }
        let disk = partition()
        let catalog = CatalogSnapshot(revision: 1, disks: [physical, disk], protectionComplete: true, observationsCurrent: true)
        #expect(BackupVolumeIdentity.capture(for: mount, in: catalog) == fixture.volumeIdentity)
        let duplicate = partition(identity: DiskIdentity(helperEpoch: mount.disk.helperEpoch, attachmentID: UUID(), generation: 1, bsdName: "clone"))
        #expect(BackupVolumeIdentity.capture(for: mount, in: CatalogSnapshot(revision: 2, disks: [physical, disk, duplicate],
            protectionComplete: true, observationsCurrent: true)) == nil)
        #expect(BackupVolumeIdentity.capture(for: mount, in: CatalogSnapshot(revision: 3, disks: [physical, disk],
            protectionComplete: true, observationsCurrent: false)) == nil)
        let observed = MountIdentity(mountID: UUID(), generation: 7, disk: mount.disk, filesystemID: mount.filesystemID,
            mountPath: mount.mountPath, accessMode: mount.accessMode, ownerUserID: mount.ownerUserID)
        #expect(BackupVolumeIdentity.capture(for: mount, in: CatalogSnapshot(revision: 4, disks: [physical, partition(observed: observed)],
            protectionComplete: true, observationsCurrent: true)) == fixture.volumeIdentity)
        let wrong = MountIdentity(mountID: UUID(), generation: 8, disk: mount.disk, filesystemID: "replacement-fsid",
            mountPath: mount.mountPath, accessMode: mount.accessMode, ownerUserID: mount.ownerUserID)
        #expect(BackupVolumeIdentity.capture(for: mount, in: CatalogSnapshot(revision: 5, disks: [physical, partition(observed: wrong)],
            protectionComplete: true, observationsCurrent: true)) == nil)
        let remapped = fixture.reattach()
        #expect(BackupVolumeIdentity.capture(for: remapped, in: catalog) == nil)
    }

    @Test func `Fresh attachment requires explicit reconnect and reverifies old versions`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        let next = fixture.reattach()
        await #expect(throws: BackupFailure.reconnectionRequired) {
            try await fixture.service().run(try await fixture.plan(job: plan.job, mount: next))
        }
        let second = try await fixture.service().run(try await fixture.plan(job: plan.job, mount: next, allowReconnection: true))
        #expect(second.complete && second.copiedFiles == 0 && second.verifiedUnchangedFiles == 1)
        let third = try await fixture.service().run(try await fixture.plan(job: plan.job, mount: next))
        #expect(third.complete && third.verifiedUnchangedFiles == 1)
        #expect(try fixture.dataFiles(in: first.backupDirectory).count == 1)
    }

    @Test func `Reconnection accepts changed transient filesystem and device observations only with durable binding`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        // A pure persisted-history fixture models old device/fsid values; it does not mount any media.
        let lines = try Data(contentsOf: first.manifestURL).split(separator: 10)
        var changed = Data()
        for line in lines {
            var record = try #require(JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
            if var header = record["header"] as? [String: Any] {
                for key in ["destinationNode", "backupNode", "markerNode"] {
                    var node = try #require(header[key] as? [String: Any])
                    node["device"] = -123
                    header[key] = node
                }
                header["filesystemID"] = "old-fixture-fsid"
                record["header"] = header
            }
            if var entry = record["entry"] as? [String: Any], var node = entry["destinationNode"] as? [String: Any] {
                node["device"] = -123
                entry["destinationNode"] = node
                record["entry"] = entry
            }
            changed.append(try JSONSerialization.data(withJSONObject: record))
            changed.append(10)
        }
        try changed.write(to: first.manifestURL)
        let next = fixture.reattach()
        let result = try await fixture.service().run(try await fixture.plan(job: plan.job, mount: next, allowReconnection: true))
        #expect(result.complete && result.verifiedUnchangedFiles == 1 && result.copiedFiles == 0)
    }

    @Test func `Wrong drive identity cannot reconnect even with the original backup marker`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        let wrong = BackupVolumeIdentity(filesystem: .exfat, volumeUUID: "OTHER-VOLUME", partitionUUID: "OTHER-PARTITION",
            physicalSerial: "OTHER-DEVICE", physicalGeometry: fixture.volumeIdentity.physicalGeometry,
            partitionExtent: fixture.volumeIdentity.partitionExtent)
        let next = fixture.reattach()
        await #expect(throws: BackupFailure.reconnectIdentityMismatch) {
            try await fixture.service().run(try await fixture.plan(job: plan.job, mount: next,
                allowReconnection: true, volumeIdentity: wrong))
        }
        #expect(try fixture.dataFiles(in: first.backupDirectory).count == 1)
    }

    @Test func `Replaced folder with copied authentic marker is refused before writes`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        let saved = fixture.root.appendingPathComponent("original-backup")
        try FileManager.default.moveItem(at: first.backupDirectory, to: saved)
        try FileManager.default.createDirectory(at: first.backupDirectory, withIntermediateDirectories: false)
        try FileManager.default.copyItem(at: saved.appendingPathComponent(".terndrive-backup-identity"),
            to: first.backupDirectory.appendingPathComponent(".terndrive-backup-identity"))
        let next = fixture.reattach()
        await #expect(throws: BackupFailure.changedBackupRoot) {
            try await fixture.service().run(try await fixture.plan(job: plan.job, mount: next, allowReconnection: true))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: first.backupDirectory.path) == [".terndrive-backup-identity"])
        #expect(try fixture.dataFiles(in: saved).count == 1)
    }

    @Test(arguments: [false, true]) func `Wrong or symbolic link marker never authorizes reconnection`(symlink: Bool) async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        let marker = first.backupDirectory.appendingPathComponent(".terndrive-backup-identity")
        if symlink {
            let outside = fixture.root.appendingPathComponent("marker-copy")
            try FileManager.default.moveItem(at: marker, to: outside)
            try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: outside)
        } else { try Data(repeating: 0, count: 32).write(to: marker) }
        let next = fixture.reattach()
        await #expect(throws: BackupFailure.invalidBackupMarker) {
            try await fixture.service().run(try await fixture.plan(job: plan.job, mount: next, allowReconnection: true))
        }
        #expect(try fixture.dataFiles(in: first.backupDirectory).count == 1)
    }

    @Test func `Reconnection cannot reuse a revoked old destination capability`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        _ = fixture.reattach()
        let stale = BackupPlan(job: plan.job, destination: plan.destination, volumeIdentity: fixture.volumeIdentity, allowReconnection: true)
        await #expect(throws: TransferFailure.identityChanged) { try await fixture.service().run(stale) }
        #expect(try fixture.dataFiles(in: first.backupDirectory).count == 1)
    }

    @Test func `Repeat run hashes source and previous backup then skips verified bytes`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let empty = fixture.source.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        #expect(first.complete)
        #expect(first.copiedFiles == 1)
        #expect(first.warningCount > 0 && first.warnings.contains("Ownership, ACLs and filesystem flags are not preserved."))
        let second = try await fixture.service().run(try await fixture.plan(job: plan.job))
        #expect(second.complete)
        #expect(second.copiedFiles == 0)
        #expect(second.verifiedUnchangedFiles == 1)
        #expect(try fixture.dataFiles(in: first.backupDirectory).count == 1)
        #expect(FileManager.default.fileExists(atPath: first.backupDirectory.appendingPathComponent(plan.runID.uuidString + "/source-1/empty").path))
    }

    @Test func `Same length and restored mtime cannot hide changed source bytes`() async throws {
        let fixture = try BackupFixture()
        let source = try fixture.file(data: Data("AAAA".utf8))
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        let metadata = try FileManager.default.attributesOfItem(atPath: source.path)
        try Data("BBBB".utf8).write(to: source)
        try FileManager.default.setAttributes([.modificationDate: metadata[.modificationDate]!], ofItemAtPath: source.path)
        let second = try await fixture.service().run(try await fixture.plan(job: plan.job))
        #expect(second.complete && second.copiedFiles == 1 && second.verifiedUnchangedFiles == 0)
        let versions = try fixture.dataFiles(in: first.backupDirectory).map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(Set(versions) == ["AAAA", "BBBB"])
    }

    @Test func `Corrupted previous backup is retained and a verified new version is created`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file(data: Data("safe".utf8))
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        let old = try #require(fixture.dataFiles(in: first.backupDirectory).first)
        try Data("oops".utf8).write(to: old)
        let second = try await fixture.service().run(try await fixture.plan(job: plan.job))
        #expect(second.complete && second.copiedFiles == 1 && second.verifiedUnchangedFiles == 0)
        #expect(try Data(contentsOf: old) == Data("oops".utf8))
        #expect(try fixture.dataFiles(in: first.backupDirectory).count == 2)
    }

    @Test func `Cancellation cleans only its temporary and durable manifest resumes next run`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file(data: Data(repeating: 42, count: 2_000_000))
        let plan = try await fixture.plan()
        let interrupted = fixture.service { event in
            if event.kind == .afterWrite { throw TransferFailure.cancelled }
        }
        let first = try await interrupted.run(plan)
        #expect(first.cancelled && first.copiedFiles == 0)
        #expect(try fixture.dataFiles(in: first.backupDirectory).isEmpty)
        let resumed = try await fixture.service().run(try await fixture.plan(job: plan.job))
        #expect(resumed.complete && resumed.copiedFiles == 1)
    }

    @Test func cancellationAfterPublicationKeepsAndDisclosesTheUncommittedCopy() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        let interrupted = fixture.service { event in
            if event.kind == .afterPublication { throw TransferFailure.cancelled }
        }
        let first = try await interrupted.run(plan)
        #expect(first.cancelled && first.copiedFiles == 0 && first.issueCount == 1)
        #expect(first.issues.first?.path == plan.runID.uuidString + "/source-1/document")
        #expect(try fixture.dataFiles(in: first.backupDirectory).count == 1)
        let resumed = try await fixture.service().run(try await fixture.plan(job: plan.job))
        #expect(resumed.complete && resumed.copiedFiles == 1 && resumed.verifiedUnchangedFiles == 0)
        #expect(try fixture.dataFiles(in: resumed.backupDirectory).count == 2)
    }

    @Test func aReplacementFolderCannotBeCopiedAsThePreviouslyCheckedFile() async throws {
        let fixture = try BackupFixture()
        let file = try fixture.file()
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        let preserved = fixture.root.appendingPathComponent("original")
        let replacement = file.appendingPathComponent("unexpected")
        let result = try await fixture.service().run(try await fixture.plan(job: plan.job)) { event in
            guard event.phase == "Verifying previous backup" else { return }
            do {
                try FileManager.default.moveItem(at: file, to: preserved)
                try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
                try Data("other".utf8).write(to: replacement)
            } catch { Issue.record("Failed to prepare the replacement folder") }
        }
        #expect(try Data(contentsOf: replacement) == Data("other".utf8))
        #expect(!result.complete && result.verifiedUnchangedFiles == 0 && result.copiedFiles == 0)
        #expect(try fixture.dataFiles(in: first.backupDirectory).count == 1)
    }

    @Test func aMovedManifestAtDeliveryPreservesCountsAndWithholdsFinder() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        let manifest = fixture.receipts.appendingPathComponent("backup-\(plan.job.id.uuidString).jsonl")
        let preserved = fixture.root.appendingPathComponent("previous-manifest")
        let result = try await fixture.service().run(plan) { event in
            guard event.phase == "Finished" else { return }
            do { try FileManager.default.moveItem(at: manifest, to: preserved) }
            catch { Issue.record("Failed to move the fixture manifest") }
        }
        #expect(!result.complete && result.copiedFiles == 1 && result.registration == nil)
        #expect(try Data(contentsOf: preserved).isEmpty == false)
    }

    @Test func `Changed source during copying is never recorded as verified`() async throws {
        let fixture = try BackupFixture()
        let source = try fixture.file()
        let plan = try await fixture.plan()
        let service = fixture.service { event in
            if event.kind == .afterWrite { try Data("changed".utf8).write(to: source) }
        }
        let result = try await service.run(plan)
        #expect(!result.complete && result.copiedFiles == 0 && result.issueCount > 0)
        #expect(try fixture.dataFiles(in: result.backupDirectory).isEmpty)
    }

    @Test func `Overlapping source roots refuse before backup creation`() async throws {
        let fixture = try BackupFixture()
        let child = fixture.source.appendingPathComponent("child")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        let job = BackupJob(name: "Overlap", sources: [fixture.source, child])
        let plan = try await fixture.plan(job: job)
        await #expect(throws: BackupFailure.overlappingSources) { try await fixture.service().run(plan) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }

    @Test func `Symbolic links and hardlinks are reported without traversal`() async throws {
        let fixture = try BackupFixture()
        let source = try fixture.file()
        try FileManager.default.linkItem(at: source, to: fixture.source.appendingPathComponent("hardlink"))
        try FileManager.default.createSymbolicLink(at: fixture.source.appendingPathComponent("loop"), withDestinationURL: fixture.source)
        let result = try await fixture.service().run(try await fixture.plan())
        #expect(result.copiedFiles == 0 && result.issueCount == 3 && !result.complete)
    }

    @Test func `A replaced saved source root cannot silently resume`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        _ = try await fixture.service().run(plan)
        try FileManager.default.moveItem(at: fixture.source, to: fixture.root.appendingPathComponent("original-source"))
        try FileManager.default.createDirectory(at: fixture.source, withIntermediateDirectories: false)
        _ = try fixture.file()
        let next = try await fixture.plan(job: plan.job)
        await #expect(throws: BackupFailure.changedSourceRoot) { try await fixture.service().run(next) }
    }

    @Test func `Stale destination admission never starts a backup`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        fixture.registry.update([])
        await #expect(throws: TransferFailure.identityChanged) { try await fixture.service().run(plan) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }

    @Test func `Torn trailing manifest record is discarded and completed versions are reverified`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        let handle = try FileHandle(forWritingTo: first.manifestURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"incomplete".utf8))
        try handle.close()
        let resumed = try await fixture.service().run(try await fixture.plan(job: plan.job))
        #expect(resumed.complete && resumed.verifiedUnchangedFiles == 1 && resumed.copiedFiles == 0)
    }

    @Test func `Saved jobs round trip without starting file operations`() async throws {
        let fixture = try BackupFixture()
        let service = fixture.service()
        let job = BackupJob(name: "Manual", sources: [fixture.source])
        try await service.saveJobs([job])
        #expect(try await service.loadJobs() == [job])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }

    @Test func aStaleJobListCannotReplaceAConcurrentFirstOrLaterSave() async throws {
        let fixture = try BackupFixture()
        let first = fixture.service(), second = fixture.service()
        #expect(try await first.loadJobs().isEmpty)
        #expect(try await second.loadJobs().isEmpty)
        let existing = BackupJob(name: "Original", sources: [fixture.source])
        let late = BackupJob(name: "Another", sources: [fixture.source])
        try await first.saveJobs([existing])
        await #expect(throws: TransferFailure.identityChanged) { try await second.saveJobs([late]) }
        #expect(try await second.loadJobs() == [existing])
        try await first.saveJobs([existing, late])
        await #expect(throws: TransferFailure.identityChanged) { try await second.saveJobs([existing]) }
        #expect(try await second.loadJobs() == [existing, late])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }

    @Test func aRefusedReconnectDoesNotTruncateTheTornJournal() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let plan = try await fixture.plan()
        let first = try await fixture.service().run(plan)
        let handle = try FileHandle(forWritingTo: first.manifestURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{".utf8))
        try handle.close()
        let original = try Data(contentsOf: first.manifestURL)
        let next = fixture.reattach()
        let reconnect = try await fixture.plan(job: plan.job, mount: next, allowReconnection: false)
        let service = fixture.service()
        await #expect(throws: BackupFailure.reconnectionRequired) { try await service.run(reconnect) }
        #expect(try Data(contentsOf: first.manifestURL) == original)
    }

    @Test func `Backup excludes its own changing receipt directory within a source tree`() async throws {
        let fixture = try BackupFixture()
        _ = try fixture.file()
        let service = BackupCoordinator(receiptDirectory: fixture.source.appendingPathComponent("active-receipts"),
                                        mountRegistry: fixture.registry)
        let result = try await service.run(try await fixture.plan())
        #expect(result.complete && result.copiedFiles == 1 && result.excludedPrivateDirectories == 1)
        #expect(try fixture.dataFiles(in: result.backupDirectory).count == 1)
    }
}
