import BitLockerAccess
import BootMediaKit
import Darwin
import DiskDomain
import Foundation
import OperationContracts
import Synchronization
@testable import RecoveryKit
@testable import TransferKit

enum ActivityCheckFailure: Error { case assertion(String), fixtureIO }

enum ActivityTestIO {
    private static let queue = DispatchQueue(label: "TernDrive.ActivityPrivateFixture")
    static func perform<Value: Sendable>(_ action: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try action()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
}

struct OwnedActivityRoot: Sendable {
    let url: URL
    let descriptor: Int32
    let device: Int32
    let inode: UInt64

    static func create() throws -> OwnedActivityRoot {
        guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw ActivityCheckFailure.fixtureIO }
        defer { free(resolved) }
        let url = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("terndrive-activity-fixture-\(UUID().uuidString)", isDirectory: true)
        guard getuid() != 0, mkdir(url.path, 0o700) == 0 else { throw ActivityCheckFailure.fixtureIO }
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard descriptor >= 0, fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700 else {
            if descriptor >= 0 { close(descriptor) }
            throw ActivityCheckFailure.fixtureIO
        }
        return OwnedActivityRoot(url: url, descriptor: descriptor, device: info.st_dev, inode: info.st_ino)
    }

    func seed(_ bytes: Data, name: String = "slot-\(UUID().uuidString).json") throws {
        guard !name.contains("/"), name.hasPrefix("slot-") || name.hasPrefix("fixture-") else { throw ActivityCheckFailure.fixtureIO }
        let file = openat(descriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw ActivityCheckFailure.fixtureIO }
        defer { close(file) }
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(file, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw ActivityCheckFailure.fixtureIO }
                offset += count
            }
        }
        guard fsync(file) == 0 else { throw ActivityCheckFailure.fixtureIO }
    }

    func fileBytes() throws -> [String: Data] {
        let names = try entries()
        return try Dictionary(uniqueKeysWithValues: names.map { name in
            (name, try Data(contentsOf: url.appendingPathComponent(name), options: .mappedIfSafe))
        })
    }

    func entries() throws -> [String] {
        let duplicate = dup(descriptor)
        guard duplicate >= 0, let stream = fdopendir(duplicate) else { throw ActivityCheckFailure.fixtureIO }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            guard names.count < 260, name.hasPrefix("slot-") || name.hasPrefix("fixture-") || name.hasPrefix(".pending-") else {
                throw ActivityCheckFailure.fixtureIO
            }
            names.append(name)
        }
        return names
    }

    func cleanup() throws {
        var pathInfo = stat()
        var info = stat()
        guard lstat(url.path, &pathInfo) == 0, fstat(descriptor, &info) == 0,
              pathInfo.st_dev == device, pathInfo.st_ino == inode, info.st_dev == device, info.st_ino == inode,
              info.st_uid == getuid(), info.st_mode & 0o777 == 0o700 else { throw ActivityCheckFailure.fixtureIO }
        for name in try entries() {
            var before = stat()
            var current = stat()
            guard fstatat(descriptor, name, &before, AT_SYMLINK_NOFOLLOW) == 0, before.st_uid == getuid(),
                  [S_IFREG, S_IFLNK].contains(before.st_mode & S_IFMT),
                  fstatat(descriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  before.st_dev == current.st_dev, before.st_ino == current.st_ino,
                  unlinkat(descriptor, name, 0) == 0 else { throw ActivityCheckFailure.fixtureIO }
        }
        guard lstat(url.path, &pathInfo) == 0, pathInfo.st_dev == device, pathInfo.st_ino == inode,
              rmdir(url.path) == 0 else { throw ActivityCheckFailure.fixtureIO }
        close(descriptor)
    }
}

actor ActivityWriteBarrier {
    private var armed = false
    private var arrivedRecord: ActivityRecord?
    private var pause: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<ActivityRecord, Never>?

    var isSuspended: Bool { pause != nil }

    func arm() throws {
        guard !armed, pause == nil, arrival == nil else { throw ActivityCheckFailure.assertion("fixture barrier already owned") }
        arrivedRecord = nil
        armed = true
    }

    func suspendIfArmed(_ record: ActivityRecord) async {
        guard armed else { return }
        armed = false
        await withCheckedContinuation { continuation in
            pause = continuation
            arrivedRecord = record
            let waiter = arrival
            arrival = nil
            waiter?.resume(returning: record)
        }
    }

    func waitForArrival() async -> ActivityRecord {
        if let arrivedRecord { return arrivedRecord }
        return await withCheckedContinuation { arrival = $0 }
    }

    func release() {
        let continuation = pause
        pause = nil
        continuation?.resume()
    }
}

@main
struct ActivityHistoryChecks {
    static let date = Date(timeIntervalSince1970: 1_790_768_000)
    static let observed = ActivityObservation(sessionID: UUID(uuidString: "00000000-0000-0000-0002-000000000001")!, date: date)
    static let fake = "FAKE_SENSITIVE_USERNAME_SERIAL_PATH_PASSWORD_ANSWERFILE_CONSOLE"
    static let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: fake, registryEntryID: 42)
    static let mount = MountIdentity(mountID: UUID(), generation: 1, disk: disk, filesystemID: fake,
        mountPath: "/fixture-only/\(fake)", accessMode: .readWrite)

    static func require(_ condition: Bool, _ name: String) throws {
        if !condition { throw ActivityCheckFailure.assertion(name) }
    }

    static func item(_ outcome: TransferItemOutcome, bytes: UInt64 = 0, failure: TransferFailure? = nil,
                     verified: Bool = false, temporary: Bool = false) -> TransferItemReceipt {
        TransferItemReceipt(relativePath: fake, outcome: outcome, bytesCopied: bytes,
            sha256: verified ? String(repeating: "a", count: 64) : nil, failure: failure,
            warnings: [fake], remainingTemporaryPaths: temporary ? [fake] : nil)
    }

    static func copy(_ items: [TransferItemReceipt], copied: Int = 0, failed: Int = 0, skipped: Int = 0,
                     cancelled: Bool = false, total: Int? = nil) -> TransferReceipt {
        TransferReceipt(jobID: UUID(), destination: mount, copiedFiles: copied, skippedItems: skipped, failedItems: failed,
            bytesCopied: 4096, cancelled: cancelled, recentItems: items, itemCount: total ?? items.count,
            journalURL: URL(fileURLWithPath: "/fixture-only/\(fake)"), cleanupDeferred: [])
    }

    static func analysis(cancelled: Bool = false, issues: Int = 0, limited: Bool = false,
                         duplicates: Bool = true, pathLimit: Bool = false) -> StorageAnalysisReport {
        StorageAnalysisReport(roots: [URL(fileURLWithPath: "/fixture-only/\(fake)", isDirectory: true)], totalBytes: 512, allocatedBytes: 4096,
            fileCount: 1, examinedEntries: 1, skippedSymbolicLinks: 0, skippedHardLinks: 0, overlappingRoots: 0,
            largestFiles: [], largestFolders: [], duplicateGroups: [], omittedDuplicateGroups: 0, issues: [],
            issueCount: issues, cancelled: cancelled, reachedEntryLimit: limited, duplicateCheckRequested: duplicates,
            duplicatePathLimitReached: pathLimit)
    }

    static func adapters() throws -> [ActivityRecord] {
        let draft = FormatDraft(target: disk, scope: .wholeDisk, filesystem: .ntfs, scheme: .gpt, label: fake)
        let provider = ProviderBuildIdentity(identifier: fake, version: "fixture", digest: String(repeating: "a", count: 64))
        let plan = PreparedOperation(id: UUID(), requestID: UUID(), clientSessionID: UUID(), helperEpoch: disk.helperEpoch, draft: draft,
            topologyRevision: 1, affectedIdentities: [disk], providerBuild: provider, createdAt: date, expiresAt: date.addingTimeInterval(60),
            digest: String(repeating: "b", count: 64))
        let status = HelperOperationStatus(operationID: UUID(), phase: .externallyRemoved, latestSequence: 1,
            mutationMayHaveBegun: true, eventGap: false, events: [HelperOperationEvent(sequence: 1, phase: .externallyRemoved, date: date)], planDigest: plan.digest)
        var formatReceipt = SavedHelperOperation(plan: plan, target: nil, affected: [], commitRequestID: UUID(), status: status)
        let format = ActivityAdapters.format(formatReceipt, observed: observed)
        try require(format.outcome == .externallyRemoved && format.canEvict && format.outcome != .ejectedOwned, "external removal is not clean eject")
        try require(format.sourceTime?.provenance == .planPrepared && format.resultTime?.provenance == .helperTransition, "format actual timestamp provenance")
        formatReceipt.status = HelperOperationStatus(operationID: status.operationID, phase: .succeeded, latestSequence: 2,
            mutationMayHaveBegun: true, eventGap: false, events: [], planDigest: plan.digest)
        let formatted = ActivityAdapters.format(formatReceipt, observed: observed)
        try require(formatted.outcome == .formatted && !formatted.canEvict && formatted.resources == .unknown && formatted.resultTime == nil, "terminal format does not prove release or timing")
        formatReceipt.status = HelperOperationStatus(operationID: status.operationID, phase: .ejectedOwned, latestSequence: 3,
            mutationMayHaveBegun: true, eventGap: false, events: [], planDigest: "mismatch")
        try require(ActivityAdapters.format(formatReceipt, observed: observed).outcome == .unknown, "format digest mismatch")
        let intent = ExistingVolumeMountIntent(target: disk, filesystem: .ntfs, access: .readOnly)
        let request = UUID()
        var mountReceipt = SavedExistingMount(requestID: request, intent: intent, digest: fake, displayName: fake, createdAt: date,
            status: ExistingVolumeMountStatus(operationID: UUID(), requestID: request, intent: intent, phase: .mounted, mutationMayHaveBegun: false, sequence: 1), refused: nil)
        let mounted = ActivityAdapters.existingMount(mountReceipt, observed: observed)
        try require(mounted.outcome == .mountedReadOnly && !mounted.canEvict && mounted.resultTime == nil, "mount is historical held with unavailable event timing")
        mountReceipt.status = ExistingVolumeMountStatus(operationID: UUID(), requestID: UUID(), intent: intent,
            phase: .ejected, mutationMayHaveBegun: false, sequence: 2)
        try require(ActivityAdapters.existingMount(mountReceipt, observed: observed).resources == .unknown, "mount binding mismatch")
        let bootID = UUID(), bootPlanID = UUID()
        let bootReceipt = SavedBootFlash(requestID: bootID, planID: bootPlanID, digest: fake, target: disk, displayName: fake, createdAt: date,
            status: BootFlashStatus(requestID: bootID, planID: bootPlanID, planDigest: fake, target: disk, phase: .ejected,
                completedBytes: 512, totalBytes: 512, resourcesReleased: true), refused: nil, cleanupReceipt: nil)
        let boot = ActivityAdapters.boot(bootReceipt, observed: observed)
        try require(boot.outcome == .ejectedOwned && boot.canEvict, "boot explicit bound release")
        let bitID = UUID()
        let bitReceipt = SavedBitLockerUnlock(requestID: bitID, target: disk, displayName: fake, createdAt: date,
            status: BitLockerAccessStatus(operationID: UUID(), requestID: bitID, target: disk, phase: .mounted))
        let bitlocker = ActivityAdapters.bitlocker(bitReceipt, observed: observed)
        try require(bitlocker.outcome == .mountedReadOnly && !bitlocker.canEvict, "BitLocker held is not released")
        let folder = ActivityAdapters.copy(copy([item(.directoryCreated), item(.copied, bytes: 512, verified: true)], copied: 1), ownerFinished: true, observed: observed)
        try require(folder.outcome == .copyFinished && folder.metric(.verifiedBytesInRetainedItems) == 512, "successful folder and child finish")
        let emptyFolder = ActivityAdapters.copy(copy([item(.directoryCreated)]), ownerFinished: true, observed: observed)
        try require(emptyFolder.outcome == .copyFinished && emptyFolder.metric(.confirmedBytesInRetainedItems) == 0 && emptyFolder.metric(.copiedFiles) == 0, "empty directory has no descendant byte claim")
        let partial = ActivityAdapters.copy(copy([item(.directoryCreated), item(.failed, failure: .noSpace)], failed: 1), ownerFinished: true, observed: observed)
        try require(partial.outcome == .partial, "failed child remains partial")
        let uncertain = ActivityAdapters.copy(copy([item(.failed, bytes: 512, failure: .publicationUncertain(path: fake), verified: true, temporary: true)], failed: 1), ownerFinished: true, observed: observed)
        try require(uncertain.outcome == .unknown && !uncertain.canEvict && uncertain.metric(.attemptedBytes) == 4096 && uncertain.metric(.verifiedBytesInRetainedItems) == 0, "unpublished attempt and SHA never advertise success")
        let truncated = ActivityAdapters.copy(copy([item(.copied, bytes: 512)], copied: 300, total: 300), ownerFinished: true, observed: observed)
        try require(truncated.metric(.copiedFiles) == 300 && truncated.metric(.retainedItemRecords) == 1 && truncated.metric(.confirmedBytesInRetainedItems) == 512 && truncated.metric(.verifiedBytesInRetainedItems) == 0, "bounded copied-only suffix not whole job")
        let cancelled = ActivityAdapters.copy(copy([item(.copied, bytes: 512)], copied: 1, cancelled: true), ownerFinished: true, observed: observed)
        try require(cancelled.outcome == .cancelled, "cancelled partial receipt cannot read complete")
        var directoryInfo = stat(); directoryInfo.st_dev = 1; directoryInfo.st_ino = 2; directoryInfo.st_mode = UInt16(S_IFDIR)
        let backupReceipt = BackupReceipt(runID: UUID(), jobID: UUID(), copiedFiles: 1, verifiedUnchangedFiles: 2, bytesCopied: 512,
            examinedFiles: 3, excludedPrivateDirectories: 0, issues: [], issueCount: 1, warnings: [fake], warningCount: 1,
            cancelled: false, manifestURL: URL(fileURLWithPath: "/fixture-only/\(fake)"), backupDirectory: URL(fileURLWithPath: "/fixture-only/\(fake)"), directoryIdentity: FileIdentity(directoryInfo))
        let backup = ActivityAdapters.backup(backupReceipt, ownerFinished: true, observed: observed)
        try require(backup.outcome == .partial && backup.sourceTime == nil && backup.resultTime?.provenance == .resultObserved, "backup incomplete and missing provider timing")
        let recoveryReceipt = RecoveryReceipt(jobID: UUID(), destinationMount: mount, directory: URL(fileURLWithPath: "/fixture-only/\(fake)"),
            candidateFiles: 1, candidateBytes: 512, scanCompleted: true, cancelled: false, sourceObservationUnchanged: false, issue: fake,
            directoryDevice: 1, directoryInode: 2, requiresDiscoveryRegistry: false)
        let recovery = ActivityAdapters.recovery(recoveryReceipt, observed: observed)
        try require(recovery.outcome == .partial && !recovery.canEvict, "candidate and changed-source receipt not clean success or release")
        let lost = ActivityAdapters.recovery(recoveryReceipt.recordingDestinationChange(), observed: observed)
        try require(lost.outcome == .partial && lost.failures.contains { $0.code == .sourceChanged } &&
            lost.failures.contains { $0.code == .identityChanged }, "independent source and destination changes survive")
        let token = UUID()
        let started = ActivityAdapters.requested(.analysis, runID: token, observed: observed)
        let analysisResult = ActivityAdapters.analysis(analysis(issues: 1), runID: token, ownerFinished: true, observed: observed)
        try require(started.key == analysisResult.key && started.sourceTime?.provenance == .appRequested && analysisResult.outcome == .partial, "same existing analysis token, no refresh UUID")
        try require(ActivityAdapters.analysis(analysis(cancelled: true), runID: token, ownerFinished: true, observed: observed).outcome == .cancelled, "analysis cancellation")
        try require(ActivityAdapters.analysis(analysis(limited: true), runID: token, ownerFinished: true, observed: observed).outcome == .partial, "analysis entry limit")
        let bounded = ActivityAdapters.analysis(analysis(pathLimit: true), runID: token, ownerFinished: true, observed: observed)
        try require(bounded.outcome == .partial && bounded.warnings.contains { $0.code == .entryLimit },
                    "duplicate path limit is a bounded partial scan")
        for source in [analysis(duplicates: false), analysis(limited: true), analysis(cancelled: true),
                       analysis(issues: 1), analysis(pathLimit: true)] {
            let record = ActivityAdapters.analysis(source, runID: token, ownerFinished: true, observed: observed)
            try require(!record.metrics.contains { $0.kind == .duplicateGroups || $0.kind == .omittedGroups },
                        "an unrequested or incomplete duplicate check cannot record zero matches")
        }
        let complete = ActivityAdapters.analysis(analysis(), runID: token, ownerFinished: true, observed: observed)
        try require(complete.metrics.first { $0.kind == .duplicateGroups }?.value == 0,
                    "a complete duplicate check can record an empty result")
        let records = [format, mounted, boot, bitlocker, uncertain, backup, recovery, analysisResult]
        try require(Set(records.map(\.key.family)).count == 8, "eight actual adapters")
        return records
    }

    @MainActor
    static func models(_ records: [ActivityRecord]) async throws {
        let model = ActivityHistoryModel(isFixture: true)
        for record in records { model.observe(record); model.observe(record) }
        try require(model.records.count == 8, "stable family plus job dedup")
        let expected: [SidebarSelection] = [.operations, .existingMounts, .bootMedia, .bitlocker, .transfers, .backups, .recovery, .storageAnalysis]
        for (index, family) in ActivityFamily.allCases.enumerated() { try require(family.owningSelection == expected[index], "owning surface route \(family)") }
        let sharedID = UUID()
        let familyKeys = [ActivityRecordKey(family: .copy, runID: sharedID), ActivityRecordKey(family: .backup, runID: sharedID)]
        try require(Set(familyKeys).count == 2, "same UUID in different families does not collide")
        let token = UUID()
        model.observe(ActivityAdapters.requested(.analysis, runID: token, observed: observed))
        model.observe(ActivityAdapters.analysis(analysis(), runID: token, ownerFinished: true, observed: observed))
        try require(model.records.filter { $0.key.runID == token }.count == 1 && model.records.first { $0.key.runID == token }?.sourceTime?.provenance == .appRequested, "analysis dedup preserves actual requested time")
        model.simulateReopen()
        try require(model.records.allSatisfy { $0.observerSessionID != model.sessionID }, "reopen historical, not new job ownership")
        model.prepareExport(openPanel: true)
        await model.flush()
        try require(!model.isExporting && model.exportData != nil, "fixture export cannot open panel")
        model.exportFailed()
        try require(model.exportIssue && model.records.count == 9, "export failure separate from operation outcome")
        let limited = ActivityHistoryModel(isFixture: true)
        limited.applyFixture("activityLimited")
        try require(limited.records.count == 256 && limited.writeIssue == .capacityLimited && limited.records.allSatisfy { !$0.canEvict }, "unknown resources protected at capacity")
        let interrupted = ActivityHistoryModel(isFixture: true)
        interrupted.observe(ActivityAdapters.requested(.analysis, runID: UUID(), observed: observed))
        interrupted.simulateReopen()
        try require(interrupted.records.first?.outcome == .requested && interrupted.records.first?.canEvict == false && interrupted.records.first?.resultTime == nil, "absent owner callback stays historical uncertain, no forced lifetime or completion")
    }

    static func export(_ records: [ActivityRecord]) async throws {
        guard let bytes = await ActivityHistoryStore.redactedExport(records), let text = String(data: bytes, encoding: .utf8) else { throw ActivityCheckFailure.fixtureIO }
        try require(!text.contains(fake) && !text.contains("runID") && !text.contains("observerSessionID") && !text.contains("target") && !text.contains("digest"), "redaction seeded fake sensitive fields and identifiers")
        for record in records { try require(!text.contains(record.key.runID.uuidString) && !text.contains(record.observerSessionID.uuidString), "export omits all job and observer identifiers") }
        let keys = try await ActivityTestIO.perform { () -> Set<String> in
            let payload = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
            let rows = payload["records"] as! [[String: Any]]
            return rows.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        }
        try require(keys == ["family", "timestamps", "outcome", "failures", "warnings", "metrics"], "exact typed export allowlist")
    }

    static func withRoot(_ body: @Sendable (OwnedActivityRoot) async throws -> Void) async throws {
        let root = try await ActivityTestIO.perform { try OwnedActivityRoot.create() }
        do { try await body(root) }
        catch { try await ActivityTestIO.perform { try root.cleanup() }; throw error }
        try await ActivityTestIO.perform { try root.cleanup() }
    }

    static func storeChecks() async throws {
        try await withRoot { root in
            let store = ActivityHistoryStore(directory: root.url)
            let token = UUID()
            let started = ActivityAdapters.requested(.analysis, runID: token, observed: observed)
            let startedWrite = await store.save(started)
            try require(startedWrite.saved, "started row saved")
            let finished = ActivityAdapters.analysis(analysis(), runID: token, ownerFinished: true, observed: observed)
            try require(await store.save(finished).saved, "completion updates same row")
            let reopened = await ActivityHistoryStore(directory: root.url).load()
            try require(reopened.records.count == 1 && reopened.records[0].sourceTime?.provenance == .appRequested && reopened.occupiedSlots == 1, "durable dedup and actual request time preserved")
            let before = try await ActivityTestIO.perform { try root.fileBytes() }
            var oversized = finished
            oversized.warnings = Array(repeating: ActivityCodeCount(code: .unknownDetailsOmitted, count: 1), count: 10000)
            try require(await store.save(oversized).issue == .oversized, "oversize update refused")
            let after = try await ActivityTestIO.perform { try root.fileBytes() }
            try require(before == after, "oversize previous bytes untouched")
            var failing = store; failing.simulateWriteFailure = true
            let failure = await failing.save(finished)
            try require(!failure.saved && failure.publication == .notPublished && failure.issue == .storageUnavailable && failure.snapshot?.records.first?.outcome == .analysisFinished, "history write failure does not relabel success")
            try require(try await ActivityTestIO.perform { try root.fileBytes() } == before, "write failure original bytes preserved")
        }
        print("PASS store: dedup/reopen, requested-time merge, oversized-update byte preservation, failed-storage success separation; owned root removed")
        try await withRoot { root in
            let records = (0..<256).map { index in
                ActivityObservation(sessionID: observed.sessionID, date: date.addingTimeInterval(Double(index)))
                    .record(family: .format, runID: UUID(), outcome: index == 0 ? .formatted : .unknown, resources: .unknown)
            }
            try await ActivityTestIO.perform { for record in records { try root.seed(JSONEncoder().encode(record)) } }
            let store = ActivityHistoryStore(directory: root.url)
            let fresh = observed.record(family: .copy, runID: UUID(), outcome: .copyFinished, resources: .released)
            let before = try await ActivityTestIO.perform { try root.fileBytes() }
            try require(await store.save(fresh).issue == .capacityLimited, "terminal unknown release not eligible")
            try require(try await ActivityTestIO.perform { try root.fileBytes() } == before, "all unresolved capacity preserves every byte")
            var released = records[0]; released.resources = .released
            try require(await store.save(released).saved, "explicit release updates existing row at capacity")
            let result = await store.save(fresh)
            try require(result.saved && result.snapshot?.occupiedSlots == 256 && result.snapshot?.records.contains { $0.key == released.key } == false && result.snapshot?.records.contains { $0.key == fresh.key } == true, "settled released only atomic slot replacement")
            try require(result.snapshot?.records.filter { $0.outcome == .unknown }.count == 255, "no unresolved deletion")
        }
        print("PASS store: 256 unknown/terminal-protected capacity, bound explicit release, eligible slot replacement only; owned root removed")
        try await withRoot { root in
            let first = ActivityObservation(sessionID: observed.sessionID, date: date.addingTimeInterval(-10)).record(family: .copy, runID: UUID(), outcome: .copyFinished, resources: .released)
            let second = observed.record(family: .analysis, runID: UUID(), outcome: .analysisFinished, resources: .released)
            try await ActivityTestIO.perform {
                try root.seed(JSONEncoder().encode(first)); try root.seed(JSONEncoder().encode(second))
                for _ in 0..<254 { try root.seed(Data("{truncated".utf8)) }
            }
            let fresh = observed.record(family: .backup, runID: UUID(), outcome: .backupFinished, resources: .released)
            let result = await ActivityHistoryStore(directory: root.url).save(fresh)
            try require(result.saved && result.snapshot?.records.contains { $0.key == first.key } == false && result.snapshot?.records.contains { $0.key == second.key } == true, "oldest eligible only, corrupt protected")
            try require(result.snapshot?.notices.first { $0.issue == .corruptRow }?.count == 254, "corrupt bytes retained at capacity")
        }
        print("PASS store: oldest eligible selection with 254 corrupt protected slots; owned root removed")
        try await withRoot { root in
            let valid = observed.record(family: .copy, runID: UUID(), outcome: .copyFinished, resources: .released)
            var future = observed.record(family: .format, runID: UUID(), outcome: .ejectedOwned, resources: .released); future.schemaVersion = 2
            let futureBytesRecord = future
            try await ActivityTestIO.perform {
                try root.seed(JSONEncoder().encode(valid)); try root.seed(JSONEncoder().encode(futureBytesRecord)); try root.seed(Data("{truncated".utf8))
            }
            let store = ActivityHistoryStore(directory: root.url)
            let before = try await ActivityTestIO.perform { try root.fileBytes() }
            let snapshot = await store.load()
            try require(snapshot.records.count == 1 && snapshot.notices.contains { $0.issue == .futureSchema } && snapshot.notices.contains { $0.issue == .corruptRow }, "valid plus future and truncated bounded load")
            future.schemaVersion = 1
            try require(await store.save(future).issue == .corruptRow, "future key cannot overwrite original")
            try require(try await ActivityTestIO.perform { try root.fileBytes() } == before, "future and truncated original bytes preserved")
        }
        print("PASS store: mixed valid/truncated/future, same-key future overwrite refusal; owned root removed")
        try await withRoot { root in
            try await ActivityTestIO.perform { for _ in 0..<257 { try root.seed(Data("{truncated".utf8)) } }
            let store = ActivityHistoryStore(directory: root.url)
            let before = try await ActivityTestIO.perform { try root.fileBytes() }
            let snapshot = await store.load()
            try require(snapshot.overfull && snapshot.occupiedSlots == 257 && snapshot.records.isEmpty, "overfull load bounded")
            try require(await store.save(observed.record(family: .copy, runID: UUID(), outcome: .copyFinished, resources: .released)).issue == .overfullDirectory, "overfull blocks new create")
            try require(try await ActivityTestIO.perform { try root.fileBytes() } == before, "overfull has no automatic cleanup")
        }
        print("PASS store: 257 corrupt overfull bounded load and blocked create, no deletion; owned root removed")
        try await withRoot { root in
            try await ActivityTestIO.perform { for _ in 0..<256 { try root.seed(Data("{truncated".utf8)) } }
            let before = try await ActivityTestIO.perform { try root.fileBytes() }
            let result = await ActivityHistoryStore(directory: root.url).save(observed.record(family: .copy, runID: UUID(), outcome: .copyFinished, resources: .released))
            try require(!result.saved && result.issue == .capacityLimited && result.snapshot?.occupiedSlots == 256, "all-corrupt capacity has no eligible slot")
            try require(try await ActivityTestIO.perform { try root.fileBytes() } == before, "all-corrupt capacity preserves every original byte")
        }
        print("PASS store: 256 all-corrupt capacity blocks new summary and preserves bytes; owned root removed")
        try await withRoot { root in
            let duplicate = observed.record(family: .format, runID: UUID(), outcome: .ejectedOwned, resources: .released)
            try await ActivityTestIO.perform { try root.seed(JSONEncoder().encode(duplicate)); try root.seed(JSONEncoder().encode(duplicate)) }
            let result = await ActivityHistoryStore(directory: root.url).save(duplicate)
            try require(!result.saved && result.issue == .corruptRow && result.snapshot?.records.isEmpty == true && result.snapshot?.occupiedSlots == 2, "duplicate identities protected not authoritative")
        }
        print("PASS store: duplicate keys both protected; owned root removed")
        try await withRoot { root in
            try await ActivityTestIO.perform {
                try root.seed(Data(repeating: 65, count: 65537))
                try root.seed(Data("fixture-only".utf8), name: "fixture-target")
                guard symlinkat("fixture-target", root.descriptor, "slot-\(UUID().uuidString).json") == 0 else { throw ActivityCheckFailure.fixtureIO }
                guard linkat(root.descriptor, "fixture-target", root.descriptor, "slot-\(UUID().uuidString).json", 0) == 0 else { throw ActivityCheckFailure.fixtureIO }
            }
            let snapshot = await ActivityHistoryStore(directory: root.url).load()
            try require(snapshot.records.isEmpty && snapshot.occupiedSlots == 4 && snapshot.notices.contains { $0.issue == .unreadableRow }, "oversize, symlink and hardlink preserved unreadable protected")
            let unavailable = await ActivityHistoryStore(directory: root.url.appendingPathComponent("fixture-target")).load()
            try require(unavailable.notices.first?.issue == .storageUnavailable, "non-directory private root refused")
        }
        print("PASS store: oversize/symlink/hardlink/nondirectory refusal; owned root removed")
    }

    @MainActor
    static func publicationAndModelChecks() async throws {
        try await withRoot { root in
            let original = observed.record(family: .analysis, runID: UUID(), outcome: .analysisFinished, resources: .released)
            let store = ActivityHistoryStore(directory: root.url)
            try require(await store.save(original).saved, "initial durable row")
            var incoming = original; incoming.outcome = .partial
            var failing = store; failing.fixtureFailure = .directoryFlushAfterRename
            let flushResult = await failing.save(incoming)
            try require(!flushResult.saved && flushResult.publication == .publishedDurabilityUnknown && flushResult.issue == .publicationUnconfirmed && flushResult.snapshot?.records.first?.outcome == .partial, "postrename flush failure retains actual publication, no old-byte claim")
            incoming.outcome = .cancelled
            failing.fixtureFailure = .inventoryAfterPublish
            let reloadResult = await failing.save(incoming)
            try require(!reloadResult.saved && reloadResult.publication == .publishedDurable && reloadResult.snapshot == nil && reloadResult.issue == .publicationUnconfirmed, "postpublish reload failure not unpublished")
            try require(await store.load().records.first?.outcome == .cancelled, "postpublish bytes persisted and not rolled back")
        }
        print("PASS store: after-rename directory-flush and postpublication reload faults explicitly published/unconfirmed, no rollback; owned root removed")
        let root = try await ActivityTestIO.perform { try OwnedActivityRoot.create() }
        do {
            let original = observed.record(family: .backup, runID: UUID(), outcome: .backupFinished, resources: .released)
            let another = observed.record(family: .copy, runID: UUID(), outcome: .copyFinished, resources: .released)
            let store = ActivityHistoryStore(directory: root.url)
            let firstSave = await store.save(original)
            let secondSave = await store.save(another)
            try require(firstSave.saved && secondSave.saved, "model initial lastgood rows")
            var failing = store; failing.fixtureFailure = .inventoryBeforeSave
            let model = ActivityHistoryModel(isFixture: false, store: failing)
            model.start(); await model.flush()
            let actual = observed.record(family: .analysis, runID: UUID(), outcome: .analysisFinished, resources: .released)
            model.observe(actual); await model.flush()
            try require(model.records.count == 3 && model.records.contains { $0.key == original.key } && model.records.contains { $0.key == another.key } && model.records.contains { $0.key == actual.key && $0.outcome == .analysisFinished }, "unavailable inventory preserves lastgood history and actual unsaved success")
            try require(model.writeIssue == .storageUnavailable && model.unsavedKey == actual.key, "history warning separate")
            let later = observed.record(family: .recovery, runID: UUID(), outcome: .partial, resources: .unknown)
            model.observe(later); await model.flush()
            try require(model.records.count == 4 && model.records.contains { $0.key == actual.key }, "later unavailable save retains prior actual result")
            try require(await store.load().records.count == 2, "no publication on preinventory failure")
        } catch { try await ActivityTestIO.perform { try root.cleanup() }; throw error }
        try await ActivityTestIO.perform { try root.cleanup() }
        print("PASS model: no-inventory failure preserves lastgood and multiple bounded unsaved actual results, warning only; owned root removed")
    }

    @MainActor
    static func retryChecks() async throws {
        for initialFailure in [ActivityHistoryStore.FixtureFailure.beforePublication, .directoryFlushAfterRename, .inventoryAfterPublish] {
            let root = try await ActivityTestIO.perform { try OwnedActivityRoot.create() }
            do {
                let state = Mutex((failure: Optional(initialFailure), attempts: 0))
                var store = ActivityHistoryStore(directory: root.url)
                store.fixtureFailureProvider = { state.withLock { value in value.attempts += 1; return value.failure } }
                let model = ActivityHistoryModel(isFixture: false, store: store)
                model.start(); await model.flush()
                let actual = observed.record(family: .copy, runID: UUID(), outcome: .copyFinished, resources: .released)
                model.observe(actual); await model.flush()
                try require(model.unsavedKey == actual.key && model.records.first?.outcome == .copyFinished && state.withLock { $0.attempts } == 1, "one failed history attempt preserves success")
                for _ in 0..<100 { model.observe(actual) }
                await model.flush()
                try require(state.withLock { $0.attempts } == 2 && model.unsavedKey == actual.key, "unchanged unavailable observations coalesce to one bounded retry")
                await model.flush()
                try require(state.withLock { $0.attempts } == 2, "flush never self-retries unavailable history")
                state.withLock { $0.failure = nil }
                for _ in 0..<100 { model.observe(actual) }
                await model.flush()
                let recovered = await store.load()
                try require(state.withLock { $0.attempts } == 3 && model.unsavedKey == nil && model.writeIssue == nil && recovered.records.count == 1 && recovered.records[0].key == actual.key && recovered.records[0].outcome == .copyFinished, "recovered unchanged success upserts same historical key and clears unsaved")
                for _ in 0..<100 { model.observe(actual) }
                await model.flush()
                try require(state.withLock { $0.attempts } == 3 && model.records.count == 1, "already persisted identical result deduplicates without storage attempt")
            } catch { try await ActivityTestIO.perform { try root.cleanup() }; throw error }
            try await ActivityTestIO.perform { try root.cleanup() }
        }
        print("PASS retry: prepublication, published-durability-unknown and published-reload-unknown recover via one coalesced observation retry; persisted dedup/flush no retry; three owned roots removed")
        let root = try await ActivityTestIO.perform { try OwnedActivityRoot.create() }
        do {
            try await ActivityTestIO.perform {
                for _ in 0..<256 {
                    try root.seed(JSONEncoder().encode(observed.record(family: .format, runID: UUID(), outcome: .unknown, resources: .unknown)))
                }
            }
            let attempts = Mutex(0)
            var store = ActivityHistoryStore(directory: root.url)
            store.fixtureFailureProvider = { attempts.withLock { $0 += 1 }; return nil }
            let model = ActivityHistoryModel(isFixture: false, store: store)
            model.start(); await model.flush()
            let before = try await ActivityTestIO.perform { try root.fileBytes() }
            let actual = observed.record(family: .copy, runID: UUID(), outcome: .copyFinished, resources: .released)
            model.observe(actual); await model.flush()
            for _ in 0..<100 { model.observe(actual) }
            await model.flush(); await model.flush()
            try require(attempts.withLock { $0 } == 2 && model.records.count == 256 && model.writeIssue == .capacityLimited && model.unsavedKey == actual.key, "capacity refusal retry bounded without deleting unresolved rows")
            try require(try await ActivityTestIO.perform { try root.fileBytes() } == before, "capacity retry preserves all original bytes")
        } catch { try await ActivityTestIO.perform { try root.cleanup() }; throw error }
        try await ActivityTestIO.perform { try root.cleanup() }
        print("PASS retry: all-unknown capacity remains bounded/history-limited and byte-preserving; owned root removed")
    }

    @MainActor
    static func inFlightChecks() async throws {
        for scenario in ["latestA", "identicalB", "latestD"] {
            for failWrites in [false, true] {
                let root = try await ActivityTestIO.perform { try OwnedActivityRoot.create() }
                let barrier = ActivityWriteBarrier()
                let state = Mutex((fail: false, attempts: 0))
                var store = ActivityHistoryStore(directory: root.url)
                store.fixtureBeforeSave = { record in await barrier.suspendIfArmed(record) }
                store.fixtureFailureProvider = {
                    state.withLock { value in
                        value.attempts += 1
                        return value.fail ? .beforePublication : nil
                    }
                }
                let model = ActivityHistoryModel(isFixture: false, store: store)
                do {
                    model.start(); await model.flush()
                    var original = observed.record(family: .copy, runID: UUID(), outcome: .copyFinished, resources: .unknown)
                    original.metrics = [ActivityMetric(kind: .attemptedBytes, value: 1)]
                    var changed = original; changed.metrics = [ActivityMetric(kind: .attemptedBytes, value: 2)]
                    var newer = original; newer.metrics = [ActivityMetric(kind: .attemptedBytes, value: 3)]
                    var latest = original; latest.metrics = [ActivityMetric(kind: .attemptedBytes, value: 4)]
                    model.observe(original); await model.flush()
                    try require(await store.load().records.first?.metric(.attemptedBytes) == 1 && state.withLock { $0.attempts } == 1, "A facts actually persisted before interleave")
                    state.withLock { $0.fail = failWrites }
                    try await barrier.arm()
                    model.observe(changed)
                    let suspended = await barrier.waitForArrival()
                    try require(suspended.key == changed.key && suspended.metric(.attemptedBytes) == 2, "actual awaited store write reached B barrier")
                    try require(await barrier.isSuspended && state.withLock { $0.attempts } == 1, "B remains suspended before dispatch, not a pre-drain batch")
                    let expected: ActivityRecord
                    switch scenario {
                    case "latestA":
                        expected = original
                        for _ in 0..<100 { model.observe(original) }
                    case "identicalB":
                        expected = changed
                        for _ in 0..<100 { model.observe(changed) }
                    default:
                        expected = latest
                        model.observe(newer)
                        for _ in 0..<100 { model.observe(latest) }
                    }
                    try require(await barrier.isSuspended && state.withLock { $0.attempts } == 1, "owner observations occur while actual B write awaits")
                    await barrier.release()
                    await model.flush()
                    let expectedAttempts = scenario == "identicalB" ? 2 : 3
                    try require(state.withLock { $0.attempts } == expectedAttempts && model.records.count == 1 &&
                        model.records[0].metric(.attemptedBytes) == expected.metric(.attemptedBytes), "latest observed facts win and in-flight duplicates coalesce")
                    if failWrites {
                        try require(model.unsavedKey == expected.key && model.writeIssue == .storageUnavailable, "failed interleaved write retains latest actual facts separately")
                        try require(await store.load().records.first?.metric(.attemptedBytes) == 1, "prepublication failure leaves original durable A")
                        await model.flush()
                        try require(state.withLock { $0.attempts } == expectedAttempts, "failed interleave never self-retries")
                        state.withLock { $0.fail = false }
                        for _ in 0..<100 { model.observe(expected) }
                        await model.flush()
                        try require(state.withLock { $0.attempts } == expectedAttempts + 1 && model.unsavedKey == nil && model.writeIssue == nil,
                            "unchanged latest facts retry once after recovery")
                    }
                    let saved = await store.load()
                    try require(saved.records.count == 1 && saved.records[0].key == expected.key &&
                        saved.records[0].metric(.attemptedBytes) == expected.metric(.attemptedBytes), "same historical key has latest final A/B/D facts")
                    let settledAttempts = state.withLock { $0.attempts }
                    for _ in 0..<100 { model.observe(expected) }
                    await model.flush()
                    try require(state.withLock { $0.attempts } == settledAttempts, "persisted final facts deduplicate after interleaved success or retry")
                } catch {
                    await barrier.release()
                    await model.flush()
                    try await ActivityTestIO.perform { try root.cleanup() }
                    throw error
                }
                try await ActivityTestIO.perform { try root.cleanup() }
            }
            print("PASS in-flight \(scenario): real awaited-write barrier, successful and failed writes, bounded latest/coalesced facts, history-only recovery retry; two owned roots removed")
        }
    }

    @MainActor
    static func main() async throws {
        let records = try adapters()
        print("PASS adapters: eight real receipt families, bound statuses, unknown timing/resources, external != clean eject, folder/empty-folder/failed-child, partial/cancel/truncated/uncertain bytes")
        try await models(records)
        print("PASS model: eight owner routes/dedup, same analysis token/request timing, reopened historical, fixture export no panel, capacity feedback")
        try await export(records)
        print("PASS export: strict six-field row allowlist, fake-sensitive original context and all identifiers omitted")
        try await storeChecks()
        try await publicationAndModelChecks()
        try await retryChecks()
        try await inFlightChecks()
        print("PASS Activity-A focused checks: 18 groups; twenty private identity-bound roots normally removed; no feature job, helper/XPC, device, UI, NSWorkspace, file panel or installed I/O")
    }
}
