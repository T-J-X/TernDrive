import Darwin
import DiskDomain
import Foundation
import Synchronization
@testable import TernDrive
@testable import TransferKit

enum BackupCheckFailure: Error { case assertion(String), fixtureIO }

enum BackupTestIO {
    private static let queue = DispatchQueue(label: "TernDrive.BackupHistoryPrivateFixture")
    static func perform<Value: Sendable>(_ action: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try action()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
}

struct OwnedBackupRoot: Sendable {
    let url: URL
    let descriptor: Int32
    let device: Int32
    let inode: UInt64

    static func create() throws -> OwnedBackupRoot {
        guard getuid() != 0, getuid() == geteuid(), let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw BackupCheckFailure.fixtureIO }
        defer { free(resolved) }
        let url = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("terndrive-backup-history-fixture-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(url.path, 0o700) == 0 else { throw BackupCheckFailure.fixtureIO }
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard descriptor >= 0, fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o7777 == 0o700 else {
            if descriptor >= 0 { close(descriptor) }
            throw BackupCheckFailure.fixtureIO
        }
        return OwnedBackupRoot(url: url, descriptor: descriptor, device: info.st_dev, inode: info.st_ino)
    }

    func seed(_ data: Data, name: String) throws {
        guard !name.contains("/"), name.hasPrefix("run-") || name.hasPrefix("fixture-") else { throw BackupCheckFailure.fixtureIO }
        let file = openat(descriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw BackupCheckFailure.fixtureIO }
        defer { close(file) }
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(file, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw BackupCheckFailure.fixtureIO }
                offset += count
            }
        }
        guard fsync(file) == 0 else { throw BackupCheckFailure.fixtureIO }
    }

    func entries() throws -> [String] {
        let duplicate = dup(descriptor)
        guard duplicate >= 0 else { throw BackupCheckFailure.fixtureIO }
        guard let stream = fdopendir(duplicate) else { close(duplicate); throw BackupCheckFailure.fixtureIO }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            guard names.count < 24, name.hasPrefix("run-") || name.hasPrefix("fixture-") || name.hasPrefix(".pending-") else { throw BackupCheckFailure.fixtureIO }
            names.append(name)
        }
        return names
    }

    func cleanup() throws {
        var path = stat()
        var info = stat()
        guard lstat(url.path, &path) == 0, fstat(descriptor, &info) == 0, path.st_dev == device, path.st_ino == inode,
              info.st_dev == device, info.st_ino == inode, info.st_uid == getuid(), info.st_mode & 0o7777 == 0o700 else { throw BackupCheckFailure.fixtureIO }
        for name in try entries() {
            var original = stat()
            var current = stat()
            guard fstatat(descriptor, name, &original, AT_SYMLINK_NOFOLLOW) == 0, original.st_uid == getuid(),
                  [S_IFREG, S_IFLNK, S_IFIFO].contains(original.st_mode & S_IFMT),
                  fstatat(descriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  original.st_dev == current.st_dev, original.st_ino == current.st_ino,
                  unlinkat(descriptor, name, 0) == 0 else { throw BackupCheckFailure.fixtureIO }
        }
        guard lstat(url.path, &path) == 0, path.st_dev == device, path.st_ino == inode, rmdir(url.path) == 0 else { throw BackupCheckFailure.fixtureIO }
        close(descriptor)
    }
}

actor BackupWriteBarrier {
    private var armed = false
    private var pause: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<BackupHistoryRecord, Never>?
    private var arrived: BackupHistoryRecord?
    private(set) var writes: [BackupHistoryRecord] = []

    func arm() { precondition(!armed && pause == nil && arrival == nil); arrived = nil; armed = true }
    func observe(_ record: BackupHistoryRecord) async {
        writes.append(record)
        guard armed else { return }
        armed = false
        await withCheckedContinuation { continuation in
            pause = continuation; arrived = record
            let waiter = arrival; arrival = nil; waiter?.resume(returning: record)
        }
    }
    func wait() async -> BackupHistoryRecord {
        if let arrived { return arrived }
        return await withCheckedContinuation { arrival = $0 }
    }
    func release() { let owned = pause; pause = nil; owned?.resume() }
}

actor BackupLoadBarrier {
    private var pause: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?
    private var arrived = false
    func suspend() async {
        await withCheckedContinuation { continuation in
            pause = continuation; arrived = true
            let owned = waiter; waiter = nil; owned?.resume()
        }
    }
    func wait() async {
        if arrived { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func release() { let owned = pause; pause = nil; owned?.resume() }
}

struct BackupRunBinding: Equatable, Sendable { let runID: UUID; let jobID: UUID }

@MainActor final class BackupReplyProbe {
    private var reply: CheckedContinuation<BackupReceipt, any Error>?
    private var waiter: CheckedContinuation<BackupRunBinding, Never>?
    private var cancelWaiter: CheckedContinuation<Void, Never>?
    private var progress: (@Sendable (BackupProgress) -> Void)?
    private(set) var binding: BackupRunBinding?
    private(set) var calls = 0
    private(set) var deliveries = 0
    private(set) var cancelled = false

    func run(_ runID: UUID, _ jobID: UUID, _ progress: @escaping @Sendable (BackupProgress) -> Void) async throws -> BackupReceipt {
        try Task.checkCancellation()
        binding = BackupRunBinding(runID: runID, jobID: jobID); calls += 1; self.progress = progress
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                reply = continuation
                let owned = waiter; waiter = nil; owned?.resume(returning: binding!)
            }
        } onCancel: { Task { @MainActor [self] in
            cancelled = true
            let owned = cancelWaiter; cancelWaiter = nil; owned?.resume()
        } }
    }
    func wait() async -> BackupRunBinding {
        if let binding { return binding }
        return await withCheckedContinuation { waiter = $0 }
    }
    func waitForCancellation() async {
        if cancelled { return }
        await withCheckedContinuation { cancelWaiter = $0 }
    }
    @discardableResult func finish(_ result: Result<BackupReceipt, any Error>) -> Bool {
        guard let owned = reply else { return false }
        reply = nil; deliveries += 1; owned.resume(with: result); return true
    }
    func emit(_ runID: UUID) {
        progress?(BackupProgress(runID: runID, phase: "FAKE progress", path: "FAKE child",
            copiedFiles: 0, verifiedUnchangedFiles: 0, bytesCopied: 0))
    }
}

@MainActor final class BackupOwnerLog {
    var records: [ActivityRecord] = []
    var progress: [Bool] = []
    private var waiter: CheckedContinuation<Bool, Never>?
    func progressHandled(_ value: Bool) {
        progress.append(value)
        let owned = waiter; waiter = nil; owned?.resume(returning: value)
    }
    func nextProgress(after count: Int) async -> Bool {
        if progress.count > count { return progress[count] }
        return await withCheckedContinuation { waiter = $0 }
    }
}

@main struct BackupHistoryChecks {
    static let date = Date(timeIntervalSince1970: 1_790_768_000.125)
    static let sensitive = "FAKE_SECRET_PASSWORD_SERIAL_USER_ABSOLUTE_LOCATOR"
    static let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 7, bsdName: "FAKE disk", registryEntryID: 42)
    static let mount = MountIdentity(mountID: UUID(), generation: 8, disk: disk, filesystemID: "FAKE FSID",
        mountPath: "/fixture-only/FAKE-not-a-device", accessMode: .readWrite)
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw BackupCheckFailure.assertion(message) }
    }
    static func receipt(_ binding: BackupRunBinding, copied: Int = 1, unchanged: Int = 2, bytes: UInt64 = 512,
                        examined: Int = 6, excluded: Int = 1, issues: [BackupIssue] = [], issueCount: Int = 0,
                        warnings: [String] = [], warningCount: Int = 0, cancelled: Bool = false) -> BackupReceipt {
        BackupReceipt(runID: binding.runID, jobID: binding.jobID, copiedFiles: copied,
            verifiedUnchangedFiles: unchanged, bytesCopied: bytes, examinedFiles: examined,
            excludedPrivateDirectories: excluded, issues: issues, issueCount: issueCount,
            warnings: warnings, warningCount: warningCount, cancelled: cancelled,
            manifestURL: URL(filePath: "/fixture-only/\(sensitive)/manifest", directoryHint: .notDirectory),
            backupDirectory: URL(filePath: "/fixture-only/\(sensitive)/backup", directoryHint: .isDirectory),
            directoryIdentity: FileIdentity(stat()))
    }
    static func request(_ binding: BackupRunBinding = BackupRunBinding(runID: UUID(), jobID: UUID())) -> BackupHistoryRecord {
        .request(runID: binding.runID, jobID: binding.jobID, date: date, isSimulation: true)
    }
    static func result(_ request: BackupHistoryRecord, bytes: UInt64 = 512) -> BackupHistoryRecord {
        request.returned(receipt(BackupRunBinding(runID: request.id, jobID: request.jobID), bytes: bytes), date: date.addingTimeInterval(2))
    }

    @MainActor static func withRoot(_ name: String, _ test: (OwnedBackupRoot) async throws -> Void) async throws {
        let root = try await BackupTestIO.perform { try OwnedBackupRoot.create() }
        do {
            try await test(root)
            try await BackupTestIO.perform { try root.cleanup() }
            print("PASS \(name); owned root cleaned \(root.url.lastPathComponent)")
        } catch {
            print("FAILED \(name); own private root retained \(root.url.path)")
            throw error
        }
    }

    static func decoded(_ record: BackupHistoryRecord, summaryChanges: [String: Int]) async throws -> BackupHistoryRecord {
        try await BackupTestIO.perform {
            let data = try JSONEncoder().encode(record)
            var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            var summary = object["summary"] as! [String: Any]
            for (key, value) in summaryChanges { summary[key] = value }
            object["summary"] = summary
            return try JSONDecoder().decode(BackupHistoryRecord.self, from: JSONSerialization.data(withJSONObject: object))
        }
    }

    @MainActor static func adaptersAndBounds() async throws {
        let stub = request()
        let binding = BackupRunBinding(runID: stub.id, jobID: stub.jobID)
        let positive = result(stub, bytes: .max)
        try require(positive.isValid && positive.summary?.newVersionBytes == .max && positive.outcome == .backupFinished,
            "new-version bytes exact UInt64, not unchanged or whole-job byte aggregate")
        let globalIssue = BackupIssue(path: "Backup", message: sensitive)
        let empty = stub.returned(receipt(binding, copied: 0, unchanged: 0, bytes: 0, examined: 0, excluded: 0,
            issues: [globalIssue], issueCount: 100), date: date)
        try require(empty.isValid && empty.outcome == .partial && empty.summary?.omittedIssueDetails == 99,
            "global repeated issue observations may exceed examined entries; not unique failures")
        let directories = stub.returned(receipt(binding, copied: 0, unchanged: 0, bytes: 0, examined: 4, excluded: 2), date: date)
        try require(directories.isValid && directories.outcome == .backupFinished, "directory and exclusion counts need no equality or byte success")
        for changes in [["copiedFiles": 999, "examinedEntries": 0], ["verifiedUnchangedFiles": 999],
                        ["excludedPrivateDirectories": 999], ["copiedFiles": Int.max, "verifiedUnchangedFiles": 1],
                        ["copiedFiles": 1, "verifiedUnchangedFiles": 0, "excludedPrivateDirectories": Int.max],
                        ["issueCount": -1], ["warningObservationCount": -1], ["copiedFiles": -1],
                        ["providedIssueCount": 201, "issueCount": 201]] {
            let invalid = try await decoded(positive, summaryChanges: changes)
            try require(!invalid.isValid, "decoded producer-justified count/overflow bound \(changes)")
        }
        let cancelled = stub.returned(receipt(binding, cancelled: true), date: date)
        try require(cancelled.isValid && cancelled.outcome == .cancelled, "cancelled receipt never complete")
        let failed = stub.failed(TransferFailure.receiptUnavailable, date: date)
        try require(failed.isValid && failed.failure == .receiptUnavailable && failed.summary == nil && failed.outcome == .unknown,
            "no receipt after published work means unknown totals, not rollback")
        try require(stub.isValid && stub.outcome == .unknown && stub.summary == nil, "missing terminal not cancelled or completed")
        try require(stub.returned(receipt(BackupRunBinding(runID: UUID(), jobID: stub.jobID))).failure == .resultBindingMismatch,
            "adapter wrong run refusal")
        try require(stub.returned(receipt(BackupRunBinding(runID: stub.id, jobID: UUID()))).summary == nil, "wrong job refusal")
        for (error, expected) in [(BackupFailure.tooManyItems, BackupHistoryFailure.entryLimit),
                                  (.invalidManifest, .invalidBackupEvidence), (.manifestTooLarge, .invalidBackupEvidence),
                                  (.overlappingSources, .invalidPlan), (.unsupportedSource, .unsupportedSource),
                                  (.changedBackupRoot, .backupBindingRefused), (.reconnectionRequired, .backupBindingRefused)] {
            try require(stub.failed(error).failure == expected, "actual typed BackupFailure meaning, no freeform parsing")
        }
        print("PASS actual typed backup receipts/decode: count sums/overflow/exclusions/directories/global repeated issues/cancel/stub/no-receipt/run-job binding/UInt64 MAX")

        let secretIssue = BackupIssue(path: "/\(sensitive)", message: sensitive)
        let lossyReceipt = receipt(binding, issues: [secretIssue, globalIssue], issueCount: 1000,
            warnings: [sensitive], warningCount: 50)
        let lossy = stub.returned(lossyReceipt)
        let encoded = try await BackupTestIO.perform { try JSONEncoder().encode(lossy) }
        let string = String(decoding: encoded, as: UTF8.self)
        try require(lossy.isValid && lossy.summary?.issueCount == 1000 && lossy.summary?.warningObservationCount == 50 &&
            lossy.summary?.providedDistinctWarningCount == 1 && !string.contains(sensitive) &&
            !string.contains("manifestURL") && !string.contains("backupDirectory") && !string.contains("directoryIdentity"),
            "unknown meanings never none; locators/freeform omitted")
        let export = try await BackupTestIO.perform { try ActivityRedactedExport.encode([ActivityAdapters.backup(lossyReceipt, ownerFinished: true)]) }
        try require(!String(decoding: export, as: UTF8.self).contains(sensitive) && !String(decoding: export, as: UTF8.self).contains("runID"), "unchanged allowlisted export")
        for (name, count, valid) in [(String(repeating: "a", count: 1024), 1, true), (String(repeating: "a", count: 1025), 1, false),
                                    (String(repeating: "\"", count: 1024), 40, false), (String(repeating: "\\", count: 1), 1, true),
                                    (String(repeating: "\u{1}", count: 1000), 12, false), (String(repeating: "é", count: 500), 12, false)] {
            let value = stub.returned(receipt(binding, issues: Array(repeating: BackupIssue(path: name, message: sensitive), count: count), issueCount: count))
            try require(value.isValid == valid, "UTF8 and conservative escaped encoded strings before allocation")
        }
        print("PASS producer sample/omissions/privacy/export/name UTF8/escaped-control-Unicode encoded-string bounds")
    }

    @MainActor static func storeChecks() async throws {
        try await withRoot("restart distinct run IDs/same job/stub/no-receipt/partial/cancelled exact focus") { root in
            let store = BackupHistoryStore(directory: root.url)
            let jobID = UUID()
            for index in 0..<6 {
                let stub = request(BackupRunBinding(runID: UUID(), jobID: jobID))
                let record = index == 0 ? stub : index == 1 ? stub.failed(TransferFailure.receiptUnavailable) :
                    stub.returned(receipt(BackupRunBinding(runID: stub.id, jobID: jobID), issueCount: index == 2 ? 2 : 0, cancelled: index == 3))
                let saved = await store.save(record)
                try require(saved.confirmed, "actual private store save")
            }
            let model = BackupHistoryModel(isFixture: false, store: BackupHistoryStore(directory: root.url))
            model.start(); await model.flush()
            try require(model.records.count == 6 && Set(model.records.map(\.id)).count == 6, "run dedup not saved job dedup")
            model.focus(model.records[0].id)
            try require(model.focusedRecord == model.records[0], "exact historical focus")
            model.focus(UUID()); try require(model.focusedRecord == nil, "missing exact ID never substitutes")
            await model.stop()
        }
        for fault in [BackupHistoryStore.FixtureFailure.beforePublication, .directoryFlushAfterRename, .inventoryAfterPublish] {
            try await withRoot("typed store fault \(fault) and same-key history-only repair") { root in
                let failure = Mutex<BackupHistoryStore.FixtureFailure?>(nil)
                var store = BackupHistoryStore(directory: root.url)
                store.fixtureFailure = { failure.withLock { $0 } }
                let stub = request(); let terminal = result(stub)
                let first = await store.save(stub); try require(first.confirmed, "stub initial save")
                failure.withLock { $0 = fault }
                let attempt = await store.save(terminal)
                try require(!attempt.confirmed && (fault == .beforePublication ? attempt.publication == .notPublished : attempt.publication != .notPublished),
                    "postrename not rollback or preserved-old-bytes")
                let loaded = await store.load()
                try require(loaded?.records.first == (fault == .beforePublication ? stub : terminal), "actual file publication state")
                failure.withLock { $0 = nil }
                let repaired = await store.save(terminal); try require(repaired.confirmed, "same-key retry not replay")
            }
        }
        try await withRoot("20 request stubs protected/no eviction/21 sentinel") { root in
            let store = BackupHistoryStore(directory: root.url)
            for _ in 0..<20 { let saved = await store.save(request()); try require(saved.confirmed, "20 slots") }
            let refused = await store.save(request()); try require(refused.issue == .capacity && refused.publication == .notPublished, "capacity refusal")
            try await BackupTestIO.perform { try root.seed(Data(), name: "fixture-unknown") }
            let loaded = await store.load()
            try require(loaded?.occupiedSlots == 21 && loaded?.issues.contains(.capacity) == true, "bounded sentinel refuses overfull")
        }
        try await withRoot("valid plus truncated/future/wrong-run/oversize originals preserved") { root in
            let store = BackupHistoryStore(directory: root.url); let stub = request()
            let saved = await store.save(stub); try require(saved.confirmed, "valid original")
            let future = BackupHistoryRecord(schemaVersion: 9, id: UUID(), jobID: UUID(), requested: stub.requested,
                resultObserved: nil, phase: .requested, summary: nil, failure: nil, isSimulation: true)
            try await BackupTestIO.perform {
                try root.seed(Data("{".utf8), name: BackupHistoryStore.name(UUID()))
                try root.seed(JSONEncoder().encode(future), name: BackupHistoryStore.name(future.id))
                try root.seed(JSONEncoder().encode(stub), name: BackupHistoryStore.name(UUID()))
                try root.seed(Data(repeating: 0, count: 1_048_577), name: BackupHistoryStore.name(UUID()))
            }
            let loaded = await store.load()
            try require(loaded?.records == [stub] && loaded?.issues.contains(.futureSchema) == true && loaded?.issues.contains(.corrupt) == true && loaded?.occupiedSlots == 5,
                "read-only bounded invalid evidence inventory")
        }
        try await withRoot("oversize update and changed immutable job refuse preserving saved request") { root in
            let store = BackupHistoryStore(directory: root.url); let stub = request()
            let saved = await store.save(stub); try require(saved.confirmed, "initial request")
            let binding = BackupRunBinding(runID: stub.id, jobID: stub.jobID)
            let oversized = stub.returned(receipt(binding, issues: [BackupIssue(path: String(repeating: "a", count: 1025), message: sensitive)], issueCount: 1))
            let refused = await store.save(oversized); try require(refused.issue == .bounds && refused.publication == .notPublished, "oversize before write")
            let changed = BackupHistoryRecord(schemaVersion: 1, id: stub.id, jobID: UUID(), requested: stub.requested,
                resultObserved: nil, phase: .requested, summary: nil, failure: nil, isSimulation: true)
            let mismatch = await store.save(changed); try require(mismatch.issue == .corrupt && mismatch.publication == .notPublished, "immutable job binding")
            let loaded = await store.load(); try require(loaded?.records == [stub], "old request bytes preserved")
        }
        for mode in ["fifo", "symlink", "hardlink", "replacement"] {
            try await withRoot("nonblocking before-open \(mode) refusal") { root in
                let stub = request(); var store = BackupHistoryStore(directory: root.url)
                let saved = await store.save(stub); try require(saved.confirmed, "original")
                let switched = Mutex(false)
                store.fixtureBeforeReadOpen = { descriptor, name in
                    guard !switched.withLock({ done in if done { return true }; done = true; return false }) else { return }
                    guard renameat(descriptor, name, descriptor, "fixture-original") == 0 else { throw BackupCheckFailure.fixtureIO }
                    let result: Int32
                    switch mode {
                    case "fifo": result = mkfifoat(descriptor, name, 0o600)
                    case "symlink": result = symlinkat("fixture-original", descriptor, name)
                    case "hardlink": result = linkat(descriptor, "fixture-original", descriptor, name, 0)
                    default: try root.seed(Data("{}".utf8), name: name); result = 0
                    }
                    guard result == 0 else { throw BackupCheckFailure.fixtureIO }
                }
                let loaded = await store.load()
                try require(loaded?.records.isEmpty == true && loaded?.issues.contains(.unsafeEntry) == true, "descriptor protection/original identity refusal")
            }
        }
    }

    @MainActor static func modelChecks() async throws {
        for mode in ["latestA", "identicalB", "latestD", "failedLatestRetry"] {
            try await withRoot("actual awaited in-flight facts \(mode)") { root in
                let barrier = BackupWriteBarrier()
                let failure = Mutex<BackupHistoryStore.FixtureFailure?>(nil)
                var store = BackupHistoryStore(directory: root.url)
                store.fixtureBeforeSave = { await barrier.observe($0) }
                store.fixtureFailure = { failure.withLock { $0 } }
                let model = BackupHistoryModel(isFixture: false, store: store)
                let stub = request(); let first = result(stub, bytes: 1); let second = result(stub, bytes: 2)
                model.observe(first); await model.flush(); await barrier.arm()
                model.observe(second); let writing = await barrier.wait()
                try require(writing == second, "awaited store boundary actually suspended")
                let expected: BackupHistoryRecord
                if mode == "latestA" { model.observe(first); expected = first }
                else if mode == "identicalB" { model.observe(second); expected = second }
                else { model.observe(result(stub, bytes: 3)); expected = result(stub, bytes: 4); model.observe(expected) }
                if mode == "failedLatestRetry" { failure.withLock { $0 = .beforePublication } }
                await barrier.release(); await model.flush()
                if mode == "failedLatestRetry" {
                    try require(model.unsaved[stub.id] == expected && model.displayedRecords.first == expected, "latest failure retained not old result")
                    failure.withLock { $0 = nil }; model.retryUnsaved(); await model.flush()
                }
                try require(model.records.first == expected && model.unsaved.isEmpty, "latest actual facts win")
                let count = await barrier.writes.count
                model.observe(expected); await model.flush()
                let dedupCount = await barrier.writes.count
                try require(count == dedupCount && (mode != "identicalB" || count == 2), "persisted/in-flight identical facts dedup")
                await model.stop()
            }
        }
        try await withRoot("last-good unavailable inventory/explicit retry/sticky refusal") { root in
            let failure = Mutex<BackupHistoryStore.FixtureFailure?>(nil)
            var store = BackupHistoryStore(directory: root.url); store.fixtureFailure = { failure.withLock { $0 } }
            let model = BackupHistoryModel(isFixture: false, store: store)
            let first = result(request()); model.observe(first); await model.flush()
            failure.withLock { $0 = .inventoryBeforeSave }
            let second = result(request()); model.observe(second); await model.flush()
            try require(model.records == [first] && model.unsaved[second.id] == second && model.writeIssue == .unavailable, "nil inventory preserves real last good")
            model.retryUnsaved(); await model.flush(); try require(model.unsaved.count == 1, "retry unavailable bounded/no auto loop")
            failure.withLock { $0 = nil }; model.retryUnsaved(); await model.flush()
            try require(model.records.count == 2 && model.unsaved.isEmpty, "recovered history-only retry")
            await model.stop()
        }
        try await withRoot("suspended initial load/request before terminal/immutable job and timestamp") { root in
            let load = BackupLoadBarrier(); let writes = BackupWriteBarrier()
            var store = BackupHistoryStore(directory: root.url)
            store.fixtureBeforeLoad = { await load.suspend() }; store.fixtureBeforeSave = { await writes.observe($0) }
            let model = BackupHistoryModel(isFixture: false, store: store)
            model.start(); await load.wait()
            let stub = request(); let terminal = result(stub)
            model.observe(stub); model.observe(terminal)
            await load.release(); await model.flush()
            let written = await writes.writes
            try require(written == [stub, terminal] && model.records == [terminal], "stale load never overwrites latest; stub durable first")
            let changedJob = BackupHistoryRecord(schemaVersion: 1, id: terminal.id, jobID: UUID(), requested: terminal.requested,
                resultObserved: terminal.resultObserved, phase: terminal.phase, summary: terminal.summary, failure: nil, isSimulation: true)
            model.observe(changedJob); await model.flush()
            try require(model.observationIssue == .corrupt && model.records == [terminal], "immutable original job binding")
            await model.stop()
        }
    }

    @MainActor static func configure(_ model: BackupsModel) async throws {
        model.acceptSources(.success([URL(filePath: "/fixture-only/FAKE_SOURCE", directoryHint: .isDirectory)]))
        await model.saveJob()
        let choice = TransferDestinationChoice(mount: mount, physicalDisk: disk, label: "FAKE choice", filesystem: .exfat)
        model.updateDestinations([choice]); model.selectedDestinationID = choice.id
        try require(model.canStart, "explicit fake owner complete admission")
    }

    @MainActor static func session(_ archive: BackupHistoryModel, _ probe: BackupReplyProbe, _ log: BackupOwnerLog) -> AppSession {
        AppSession(arguments: ["--ui-testing-fixtures", "--fixture", "backupHistoryVerified"], backupHistoryFixtureModel: archive,
            backupFixtureBoundary: { try await probe.run($0, $1, $2) }, backupProgressHandled: { log.progressHandled($0) })
    }

    @MainActor static func suspendedDestinationChecks() async throws {
        enum Reply: CaseIterable { case complete, partial, cancelled, labelOnly }
        for kind in Reply.allCases {
            let archive = BackupHistoryModel(isFixture: true)
            let probe = BackupReplyProbe()
            let session = session(archive, probe, BackupOwnerLog())
            let model = session.backups
            try await configure(model)
            let choices = model.destinations
            model.startBackup()
            let binding = await probe.wait()
            let reply: BackupReceipt
            switch kind {
            case .complete, .labelOnly:
                reply = receipt(binding)
            case .partial:
                reply = receipt(binding, copied: 2, unchanged: 3, bytes: 1024,
                    issues: [BackupIssue(path: "FAKE child", message: "FAKE issue")], issueCount: 2)
            case .cancelled:
                reply = receipt(binding, copied: 3, unchanged: 1, bytes: 1536, cancelled: true)
            }
            if kind == .labelOnly {
                model.updateDestinations([TransferDestinationChoice(mount: mount, physicalDisk: disk,
                    label: "FAKE new label", filesystem: .exfat)])
            } else {
                model.updateDestinations([])
                model.updateDestinations(choices)
            }
            let cancelling = model.isCancelling
            try require(probe.finish(.success(reply)), "one suspended backup reply")
            await model.waitForCompletion()
            guard let observed = model.receipt,
                  let terminal = archive.records.first(where: { $0.id == binding.runID }) else {
                throw BackupCheckFailure.assertion("lost returned backup facts for \(kind)")
            }
            let expected: ActivityOutcome = kind == .labelOnly ? .backupFinished : .partial
            try require(observed.destinationChanged == (kind != .labelOnly),
                        "a label refresh is distinct from a withdrawn destination")
            try require(cancelling == (kind != .labelOnly) && model.selectedDestinationID == (kind == .labelOnly ? mount.mountID : nil) &&
                !model.canShowInFinder && observed.registration == nil && probe.calls == 1 && probe.deliveries == 1,
                "only label refresh preserves selection and no fixture grants Finder access")
            try require(observed.runID == binding.runID && observed.jobID == binding.jobID &&
                observed.copiedFiles == reply.copiedFiles && observed.verifiedUnchangedFiles == reply.verifiedUnchangedFiles &&
                observed.bytesCopied == reply.bytesCopied && observed.cancelled == reply.cancelled,
                "late reply preserves verified counts and actual cancellation")
            if kind == .complete {
                try require(!observed.complete && observed.issueCount == 1 &&
                    observed.issues.first?.message.lowercased().contains("destination") == true,
                    "restoring the same mount cannot turn a disconnected backup into a success")
            } else {
                try require(observed.complete == reply.complete && observed.issueCount == reply.issueCount &&
                    observed.issues.map(\.id) == reply.issues.map(\.id), "preserve returned issues without duplication")
            }
            try require(terminal.phase == .receiptObserved && terminal.jobID == binding.jobID &&
                terminal.summary == BackupHistorySummary.observed(observed) && terminal.outcome == expected &&
                session.activity.records.contains { $0.key.runID == binding.runID && $0.outcome == expected },
                "receipt, in-memory backup history and Activity agree for \(kind)")
            await model.stop()
        }
        print("PASS suspended backup replies preserve partial facts after disconnect and tolerate label refresh")
    }

    @MainActor static func ownerChecks() async throws {
        try await withRoot("real owner start/double-start/complete admission/late progress/old historical focus/quit archive barrier") { root in
            let barrier = BackupWriteBarrier(); var store = BackupHistoryStore(directory: root.url)
            store.fixtureBeforeSave = { await barrier.observe($0) }
            let archive = BackupHistoryModel(isFixture: false, store: store)
            let probe = BackupReplyProbe(); let log = BackupOwnerLog(); let session = session(archive, probe, log)
            try await configure(session.backups)
            session.backups.resolveBackupVolumeIdentity = { _ in throw BackupCheckFailure.assertion("production resolution called") }
            let job = session.backups.selectedJobID; let destination = session.backups.selectedDestinationID
            session.backups.diskOperationBlocksCopy = true; try require(!session.backups.canStart, "disk competing blocker")
            session.backups.diskOperationBlocksCopy = false
            session.backups.existingMountBlocksCopy = { true }; try require(!session.backups.canStart, "mount competing blocker")
            session.backups.existingMountBlocksCopy = { false }
            session.backups.otherTransferBlocksBackup = { true }; try require(!session.backups.canStart, "other transfer blocker")
            session.backups.otherTransferBlocksBackup = { false }
            session.backups.selectedJobID = UUID(); try require(!session.backups.canStart, "missing saved job")
            session.backups.selectedJobID = job; session.backups.selectedDestinationID = UUID()
            try require(!session.backups.canStart, "missing destination"); session.backups.selectedDestinationID = destination
            session.backups.blockedVolumes.insert(mount.disk); try require(!session.backups.canStart, "blocked volume")
            session.backups.blockedVolumes = []; session.backups.blockedPhysicalDisks.insert(disk)
            try require(!session.backups.canStart, "blocked physical disk"); session.backups.blockedPhysicalDisks = []
            session.backups.startBackup(); let binding = await probe.wait(); await archive.flush()
            session.backups.startBackup(); session.backups.reconnectBackup()
            try require(probe.calls == 1 && binding.jobID == job && session.backups.isRunning, "same original run once; no second/reconnect fake call")
            let before = log.progress.count; probe.emit(binding.runID)
            try require(await log.nextProgress(after: before), "actual owner current progress callback")
            let late = log.progress.count; probe.emit(UUID())
            let rejected = await log.nextProgress(after: late); try require(!rejected, "late unrelated progress refused")
            let old = archive.records.first { $0.id != binding.runID }!
            var oldActivity = ActivityAdapters.requested(.backup, runID: old.id); oldActivity.outcome = .backupFinished
            session.activity.observe(oldActivity); session.showActivityRecord(oldActivity.key)
            try require(session.selection == .backups && archive.focusedID == old.id && session.backups.selectedJobID == job &&
                session.backups.selectedDestinationID == destination && session.backups.receipt == nil && session.backups.isRunning,
                "historical focus cannot substitute current job/result/selection or start")
            await barrier.arm()
            var quitFinished = false
            let quit = Task { @MainActor in await session.prepareToQuit(); quitFinished = true }
            await probe.waitForCancellation()
            try require(!archive.isClosing && !quitFinished && !session.backups.canStart, "quit awaits actual owner before history closing")
            let delivered = probe.finish(.success(receipt(binding, cancelled: true))); try require(delivered, "one actual simulated result delivery")
            let terminal = await barrier.wait()
            try require(terminal.id == binding.runID && terminal.jobID == job && terminal.summary?.cancelled == true && !quitFinished &&
                session.backups.receipt?.runID == binding.runID && session.activity.records.contains(where: { $0.key.runID == binding.runID && $0.outcome == .cancelled }),
                "actual current result/Activity before awaited archive drain")
            await barrier.release(); await quit.value
            let finalProgress = log.progress.count; probe.emit(binding.runID)
            let accepted = await log.nextProgress(after: finalProgress)
            try require(!accepted && quitFinished && archive.isClosing && archive.records.contains(terminal) && probe.calls == 1 && probe.deliveries == 1 &&
                !probe.finish(.success(receipt(binding))), "quit closes owner/history; late progress and duplicate reply refused")
        }
        for mode in ["wrongRun", "wrongJob", "receiptUnavailable", "stopBeforeRegistration"] {
            try await withRoot("actual owner \(mode) refusal without production I/O") { root in
                let archive = BackupHistoryModel(isFixture: false, store: BackupHistoryStore(directory: root.url))
                let probe = BackupReplyProbe(); let log = BackupOwnerLog(); let session = session(archive, probe, log)
                try await configure(session.backups)
                session.backups.startBackup()
                if mode == "stopBeforeRegistration" {
                    await session.backups.stop()
                    try require(probe.calls == 0 && session.backups.receipt == nil && archive.isClosing, "pre-registration cancellation never suspends fake continuation")
                } else {
                    let binding = await probe.wait()
                    if mode == "receiptUnavailable" { probe.finish(.failure(TransferFailure.receiptUnavailable)) }
                    else { probe.finish(.success(receipt(BackupRunBinding(runID: mode == "wrongRun" ? UUID() : binding.runID,
                        jobID: mode == "wrongJob" ? UUID() : binding.jobID)))) }
                    await session.backups.waitForCompletion(); await archive.flush()
                    let terminal = archive.records.first { $0.id == binding.runID }
                    try require(session.backups.receipt == nil && session.backups.errorMessage != nil && terminal?.phase == .failureObserved &&
                        terminal?.summary == nil && terminal?.outcome == .unknown, "mismatch/no-receipt cannot publish success or zero totals")
                    await session.backups.stop()
                }
            }
        }
        try await withRoot("actual positive result survives archive write failure and history-only retry") { root in
            let failure = Mutex<BackupHistoryStore.FixtureFailure?>(.beforePublication)
            var store = BackupHistoryStore(directory: root.url); store.fixtureFailure = { failure.withLock { $0 } }
            let archive = BackupHistoryModel(isFixture: false, store: store)
            let probe = BackupReplyProbe(); let log = BackupOwnerLog(); let session = session(archive, probe, log)
            try await configure(session.backups); session.backups.startBackup(); let binding = await probe.wait()
            probe.finish(.success(receipt(binding))); await session.backups.waitForCompletion(); await archive.flush()
            try require(session.backups.receipt?.complete == true && session.backups.errorMessage == nil && archive.unsaved[binding.runID]?.summary != nil &&
                archive.writeIssue == .unavailable, "persistence fault never relabels actual success")
            failure.withLock { $0 = nil }; archive.retryUnsaved(); await archive.flush()
            try require(archive.unsaved.isEmpty && session.backups.receipt?.runID == binding.runID && probe.calls == 1 && probe.deliveries == 1,
                "bounded storage-only retry cannot start/resume/reconnect copy")
            await session.backups.stop()
        }
        try await withRoot("explicit cancel awaits suspended owner and preserves partial returned facts") { root in
            let archive = BackupHistoryModel(isFixture: false, store: BackupHistoryStore(directory: root.url))
            let probe = BackupReplyProbe(); let log = BackupOwnerLog(); let session = session(archive, probe, log)
            try await configure(session.backups); session.backups.startBackup(); let binding = await probe.wait()
            var waited = false
            let cancellation = Task { @MainActor in await session.backups.cancelAndWait(); waited = true }
            await probe.waitForCancellation()
            try require(!waited && session.backups.isRunning && session.backups.isCancelling, "cancel awaits safe owner result")
            probe.finish(.success(receipt(binding, issueCount: 2, cancelled: true)))
            await cancellation.value; await archive.flush()
            let terminal = archive.records.first { $0.id == binding.runID }
            try require(waited && terminal?.outcome == .cancelled && terminal?.summary?.newVersionBytes == 512 && terminal?.summary?.issueCount == 2,
                "cancellation preserves returned checked-version facts and issues")
            await session.backups.stop()
        }
        try await withRoot("20 observations during suspended load preserve refused21 disclosure after actual positive owner") { root in
            let barrier = BackupLoadBarrier(); var store = BackupHistoryStore(directory: root.url)
            store.fixtureBeforeLoad = { await barrier.suspend() }
            let archive = BackupHistoryModel(isFixture: false, store: store)
            archive.start(); await barrier.wait()
            let probe = BackupReplyProbe(); let log = BackupOwnerLog(); let session = session(archive, probe, log)
            for _ in 0..<20 { archive.observe(request()) }
            try await configure(session.backups); session.backups.startBackup(); let binding = await probe.wait()
            probe.finish(.success(receipt(binding))); await session.backups.waitForCompletion()
            try require(session.backups.receipt?.runID == binding.runID && archive.observationIssue == .capacity, "actual successful result unchanged by refused archive admission")
            await barrier.release(); await archive.flush()
            try require(archive.records.count == 20 && archive.observationIssue == .capacity && archive.unsaved.isEmpty &&
                session.backups.receipt?.complete == true, "unrelated successful writes cannot clear dropped observation notice")
            await session.backups.stop()
        }
        let registry = TransferMountRegistry(); let probe = BackupReplyProbe()
        let ordinary = BackupsModel(coordinator: TransferCoordinator(receiptDirectory: URL(fileURLWithPath: "/fixture-only/not-used"), mountRegistry: registry),
            backupCoordinator: BackupCoordinator(receiptDirectory: URL(fileURLWithPath: "/fixture-only/not-used"), mountRegistry: registry),
            isFixture: true, fixtureName: "populated", fixtureResult: { try await probe.run($0, $1, $2) })
        ordinary.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/FAKE_SOURCE")])); await ordinary.saveJob()
        let choice = TransferDestinationChoice(mount: mount, physicalDisk: disk, label: "FAKE", filesystem: .exfat)
        ordinary.updateDestinations([choice]); ordinary.selectedDestinationID = choice.id
        ordinary.startBackup(); ordinary.reconnectBackup(); await ordinary.stop()
        try require(!ordinary.canStart && probe.calls == 0, "ordinary fixture remains refused even with injected boundary")
        print("PASS ordinary fixtures/default closed result boundary never execute backup/capture/XPC/I/O")
    }

    /// No AppSession, history store, filesystem observations or backup worker.
    @MainActor static func interruptionModel(_ probe: BackupReplyProbe) -> BackupsModel {
        let registry = TransferMountRegistry()
        let unused = URL(filePath: "/fixture-only/unused", directoryHint: .isDirectory)
        return BackupsModel(
            coordinator: TransferCoordinator(receiptDirectory: unused, mountRegistry: registry),
            backupCoordinator: BackupCoordinator(receiptDirectory: unused, mountRegistry: registry),
            isFixture: true, fixtureName: "backupHistoryVerified",
            fixtureResult: { try await probe.run($0, $1, $2) })
    }

    @MainActor static func interruptedWithoutReceipt() async throws {
        let cases: [(withdraw: Bool, signal: any Error, failure: BackupHistoryFailure, code: ActivityCode, text: String)] = [
            (false, CancellationError(), .cancelled, .cancelled, "without a returned receipt"),
            (false, TransferFailure.cancelled, .cancelled, .cancelled, "without a returned receipt"),
            (true, CancellationError(), .identityChanged, .identityChanged, "destination changed"),
            (true, TransferFailure.cancelled, .identityChanged, .identityChanged, "destination changed"),
            (false, TransferFailure.receiptUnavailable, .receiptUnavailable, .receiptUnavailable, "totals are unknown"),
            (true, TransferFailure.receiptUnavailable, .receiptUnavailable, .receiptUnavailable, "totals are unknown"),
            (true, TransferFailure.sourceChanged, .backupBindingRefused, .sourceChanged, "source changed"),
            (true, BackupFailure.changedSourceRoot, .backupBindingRefused, .sourceChanged, "source folder")
        ]
        for sample in cases {
            let probe = BackupReplyProbe()
            let model = interruptionModel(probe)
            var activity: [ActivityRecord] = []
            model.activityObserver = { activity.append($0) }
            try await configure(model)
            let choices = model.destinations
            model.startBackup()
            let binding = await probe.wait()
            if sample.withdraw {
                model.updateDestinations([])
                model.updateDestinations(choices)
                // A newly selected identical row cannot undo the active run's withdrawal.
                model.selectedDestinationID = mount.mountID
            } else { model.cancel() }
            try require(model.isCancelling && model.isRunning, "the original request is draining")
            await probe.waitForCancellation()
            try require(probe.finish(.failure(sample.signal)), "one suspended error delivered")
            await model.waitForCompletion()
            let saved = model.backupHistory.records.first
            try require(probe.calls == 1 && probe.deliveries == 1 && !model.isRunning &&
                        model.receipt == nil && !model.canShowInFinder && model.errorMessage?.contains(sample.text) == true,
                        "interruption has an accurate reason without invented counts or Finder authority")
            try require(saved?.id == binding.runID && saved?.jobID == binding.jobID && saved?.isValid == true &&
                        saved?.phase == .failureObserved && saved?.failure == sample.failure && saved?.summary == nil,
                        "history records the original failure and no returned totals")
            let encoded = try JSONEncoder().encode(saved)
            let restored = try JSONDecoder().decode(BackupHistoryRecord.self, from: encoded)
            try require((restored.sourceChanged == true) == (sample.code == .sourceChanged) && restored.isValid,
                        "saved source changes survive a history round trip")
            try require(activity.count == 2 && activity.last?.key.runID == binding.runID &&
                        activity.last?.resources == .unknown && activity.last?.metrics.isEmpty == true &&
                        activity.last?.failures.first?.code == sample.code,
                        "Activity distinguishes source loss, destination loss and actual cancellation")
            await model.stop()
        }
    }

    @MainActor static func interruptedWithReceipt() async throws {
        let cases: [(withdraw: Bool, cancelled: Bool, priorIssues: Int)] = [
            (false, true, 0), (false, false, 2), (true, false, 0),
            (true, false, 2), (true, true, 0), (true, true, 2)
        ]
        for sample in cases {
            let probe = BackupReplyProbe()
            let model = interruptionModel(probe)
            var activity: [ActivityRecord] = []
            model.activityObserver = { activity.append($0) }
            try await configure(model)
            let choices = model.destinations
            model.startBackup()
            let binding = await probe.wait()
            let issues = sample.priorIssues > 0 ? [BackupIssue(path: "Backup", message: sensitive)] : []
            let reply = receipt(binding, issues: issues, issueCount: sample.priorIssues, cancelled: sample.cancelled)
            if sample.withdraw {
                model.updateDestinations([])
                model.updateDestinations(choices)
                model.selectedDestinationID = mount.mountID
            } else if sample.cancelled { model.cancel() }
            if sample.withdraw || sample.cancelled { await probe.waitForCancellation() }
            try require(probe.finish(.success(reply)), "one suspended receipt delivered")
            await model.waitForCompletion()
            guard let observed = model.receipt, let saved = model.backupHistory.records.first,
                  let event = activity.last else { throw BackupCheckFailure.assertion("missing backup observations") }
            let outcome: ActivityOutcome = sample.cancelled && !sample.withdraw ? .cancelled : .partial
            let addedIssue = sample.withdraw && reply.complete
            let expectedIssues = addedIssue ? 1 : sample.priorIssues
            try require(observed.destinationChanged == sample.withdraw && observed.cancelled == sample.cancelled &&
                        observed.issueCount == expectedIssues && observed.workerIssueCount == sample.priorIssues &&
                        observed.bytesCopied == reply.bytesCopied && !model.canShowInFinder,
                        "the original receipt and withdrawal remain distinct without new Finder authority")
            if !addedIssue {
                try require(observed.issues.map(\.id) == issues.map(\.id), "no prior issue was replaced")
            }
            let bytes = try JSONEncoder().encode(saved)
            let decoded = try JSONDecoder().decode(BackupHistoryRecord.self, from: bytes)
            let encoded = String(decoding: bytes, as: UTF8.self)
            try require(decoded.isValid && decoded.id == binding.runID && decoded.outcome == outcome &&
                        decoded.summary?.cancelled == sample.cancelled && decoded.summary?.issueCount == expectedIssues &&
                        (decoded.summary?.destinationChanged == true) == sample.withdraw,
                        "history round trip preserves observed cancellation, withdrawal and issue totals")
            try require(encoded.contains("destinationChanged") == sample.withdraw && !encoded.contains(sensitive),
                        "old schema-one records omit the observation and private locators stay out of history")
            var failures: [ActivityCodeCount] = []
            if sample.withdraw {
                failures.append(.init(code: .identityChanged, count: 1))
                if sample.cancelled { failures.append(.init(code: .cancelled, count: 1)) }
            }
            if sample.priorIssues > 0 {
                failures.append(.init(code: .unknownDetailsOmitted, count: UInt64(sample.priorIssues)))
            }
            try require(activity.count == 2 && event.key.runID == binding.runID && event.outcome == outcome &&
                        event.resources == (sample.withdraw ? .unknown : .released) && event.failures == failures,
                        "Activity preserves cancellation and prior issues without double-counting withdrawal")
            await model.stop()
        }
    }

    @MainActor static func main() async throws {
        try await interruptedWithoutReceipt()
        try await interruptedWithReceipt()
        if CommandLine.arguments.dropFirst().contains("--interruptions-only") {
            print("PASS backup interruptions using only injected replies and in-memory history.")
            return
        }
        try await adaptersAndBounds()
        try await storeChecks()
        try await modelChecks()
        try await suspendedDestinationChecks()
        try await ownerChecks()
        print("PASS all BackupHistory checks. Actual candidate modules/typed receipt constructors/private ordinary owned roots; no real backup/copy/manifest loader/Finder/XPC/panel/UI/media action. Simulated faults are not OS durability qualification. UI UNRUN.")
    }
}
