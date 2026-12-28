import Darwin
import DiskDomain
import Foundation
import Synchronization
@testable import TernDrive
@testable import TransferKit

enum CopyCheckFailure: Error { case assertion(String), fixtureIO }

enum CopyTestIO {
    private static let queue = DispatchQueue(label: "TernDrive.CopyHistoryPrivateFixture")
    static func perform<Value: Sendable>(_ action: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try action()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
}

struct OwnedCopyRoot: Sendable {
    let url: URL
    let descriptor: Int32
    let device: Int32
    let inode: UInt64

    static func create() throws -> OwnedCopyRoot {
        guard getuid() != 0, getuid() == geteuid(), let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw CopyCheckFailure.fixtureIO }
        defer { free(resolved) }
        let url = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("terndrive-copy-history-fixture-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(url.path, 0o700) == 0 else { throw CopyCheckFailure.fixtureIO }
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard descriptor >= 0, fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o7777 == 0o700 else {
            if descriptor >= 0 { close(descriptor) }
            throw CopyCheckFailure.fixtureIO
        }
        return OwnedCopyRoot(url: url, descriptor: descriptor, device: info.st_dev, inode: info.st_ino)
    }

    func seed(_ data: Data, name: String) throws {
        guard !name.contains("/"), name.hasPrefix("run-") || name.hasPrefix("fixture-") else { throw CopyCheckFailure.fixtureIO }
        let file = openat(descriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw CopyCheckFailure.fixtureIO }
        defer { close(file) }
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(file, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw CopyCheckFailure.fixtureIO }
                offset += count
            }
        }
        guard fsync(file) == 0 else { throw CopyCheckFailure.fixtureIO }
    }

    func entries() throws -> [String] {
        let duplicate = dup(descriptor)
        guard duplicate >= 0 else { throw CopyCheckFailure.fixtureIO }
        guard let stream = fdopendir(duplicate) else { close(duplicate); throw CopyCheckFailure.fixtureIO }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            guard names.count < 24, name.hasPrefix("run-") || name.hasPrefix("fixture-") || name.hasPrefix(".pending-") else { throw CopyCheckFailure.fixtureIO }
            names.append(name)
        }
        return names
    }

    func cleanup() throws {
        var path = stat()
        var info = stat()
        guard lstat(url.path, &path) == 0, fstat(descriptor, &info) == 0, path.st_dev == device, path.st_ino == inode,
              info.st_dev == device, info.st_ino == inode, info.st_uid == getuid(), info.st_mode & 0o7777 == 0o700 else { throw CopyCheckFailure.fixtureIO }
        for name in try entries() {
            var original = stat()
            var current = stat()
            guard fstatat(descriptor, name, &original, AT_SYMLINK_NOFOLLOW) == 0, original.st_uid == getuid(),
                  [S_IFREG, S_IFLNK, S_IFIFO].contains(original.st_mode & S_IFMT),
                  fstatat(descriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  original.st_dev == current.st_dev, original.st_ino == current.st_ino,
                  unlinkat(descriptor, name, 0) == 0 else { throw CopyCheckFailure.fixtureIO }
        }
        guard lstat(url.path, &path) == 0, path.st_dev == device, path.st_ino == inode, rmdir(url.path) == 0 else { throw CopyCheckFailure.fixtureIO }
        close(descriptor)
    }
}

actor CopyWriteBarrier {
    private var armed = false
    private var pause: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<CopyHistoryRecord, Never>?
    private var arrived: CopyHistoryRecord?
    private(set) var writes: [CopyHistoryRecord] = []

    func arm() { precondition(!armed && pause == nil && arrival == nil); arrived = nil; armed = true }
    func observe(_ record: CopyHistoryRecord) async {
        writes.append(record)
        guard armed else { return }
        armed = false
        await withCheckedContinuation { continuation in
            pause = continuation; arrived = record
            let waiter = arrival; arrival = nil; waiter?.resume(returning: record)
        }
    }
    func wait() async -> CopyHistoryRecord {
        if let arrived { return arrived }
        return await withCheckedContinuation { arrival = $0 }
    }
    func release() { let owned = pause; pause = nil; owned?.resume() }
}

@MainActor final class CopyReplyProbe {
    private var reply: CheckedContinuation<TransferReceipt, any Error>?
    private var arrival: CheckedContinuation<UUID, Never>?
    private var cancelArrival: CheckedContinuation<Void, Never>?
    private(set) var jobID: UUID?
    private(set) var requests = 0
    private(set) var cancelled = false
    func run(_ id: UUID) async throws -> TransferReceipt {
        try Task.checkCancellation()
        jobID = id; requests += 1
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                reply = continuation
                let waiter = arrival; arrival = nil; waiter?.resume(returning: id)
            }
        } onCancel: { Task { @MainActor [self] in
            cancelled = true
            let waiter = cancelArrival; cancelArrival = nil; waiter?.resume()
        } }
    }
    func wait() async -> UUID {
        if let jobID { return jobID }
        return await withCheckedContinuation { arrival = $0 }
    }
    func waitForCancellation() async {
        if cancelled { return }
        await withCheckedContinuation { cancelArrival = $0 }
    }
    func finish(_ result: Result<TransferReceipt, any Error>) {
        let owned = reply; reply = nil; owned?.resume(with: result)
    }
}

#if !COPY_HISTORY_COUNTERFACTUAL
@main
#endif
struct CopyHistoryChecks {
    static let date = Date(timeIntervalSince1970: 1_790_768_000.125)
    static let fake = "FAKE_PRIVATE_LOCATOR_PASSWORD_SERIAL_CONSOLE"
    static let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 7, bsdName: fake, registryEntryID: 42)
    static let mount = MountIdentity(mountID: UUID(), generation: 8, disk: disk, filesystemID: fake,
        mountPath: "/fixture-only/\(fake)", accessMode: .readWrite)
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw CopyCheckFailure.assertion(message) }
    }
    static func item(_ outcome: TransferItemOutcome = .copied, name: String = "folder/file.txt", bytes: UInt64 = 4096,
                     failure: TransferFailure? = nil, sha: Bool = true, warnings: [String] = [], temps: [String] = []) -> TransferItemReceipt {
        TransferItemReceipt(relativePath: name, outcome: outcome, bytesCopied: bytes, sha256: sha ? String(repeating: "a", count: 64) : nil,
            failure: failure, warnings: warnings, remainingTemporaryPaths: temps)
    }
    static func receipt(_ items: [TransferItemReceipt], id: UUID = UUID(), copied: Int = 1, failed: Int = 0,
                        skipped: Int = 0, attempted: UInt64 = 4096, cancelled: Bool = false, total: Int? = nil,
                        cleanup: [String] = []) -> TransferReceipt {
        TransferReceipt(jobID: id, destination: mount, copiedFiles: copied, skippedItems: skipped, failedItems: failed,
            bytesCopied: attempted, cancelled: cancelled, recentItems: items, itemCount: total ?? items.count,
            journalURL: URL(filePath: "/fixture-only/\(fake)", directoryHint: .notDirectory), cleanupDeferred: cleanup)
    }
    static func record(_ receipt: TransferReceipt) -> CopyHistoryRecord {
        CopyHistoryRecord.requested(id: receipt.jobID, date: date).returned(TransferResultSummary(receipt: receipt, sourceRoots: ["folder"]), observedAt: date.addingTimeInterval(2))
    }
    static func text(_ value: LocalizedStringResource) -> String { String(localized: value) }

    @MainActor static func withRoot(_ name: String, _ test: (OwnedCopyRoot) async throws -> Void) async throws {
        let root = try await CopyTestIO.perform { try OwnedCopyRoot.create() }
        do {
            try await test(root)
            try await CopyTestIO.perform { try root.cleanup() }
            print("PASS \(name); owned root cleaned \(root.url.lastPathComponent)")
        } catch {
            print("FAILED \(name); own private root retained \(root.url.path)")
            throw error
        }
    }

    @MainActor static func adapters() async throws {
        let verified = record(receipt([item()]))
        try require(verified.isValid && verified.summary?.displaySummary.verifiedBytesInShownItems == 4096, "actual verified receipt suffix")
        let copied = record(receipt([item(sha: false)]))
        try require(copied.summary?.displaySummary.copiedBytesInShownItems == 4096 && copied.summary?.displaySummary.verifiedBytesInShownItems == 0, "copy without verification")
        let directories = record(receipt([item(.directoryCreated, name: "folder", bytes: 0, sha: false), item(), item(.directoryCreated, name: "folder", bytes: 0, sha: false)]))
        try require(directories.isValid && directories.summary?.totalItemRecords == 3 && text(directories.summary!.displaySummary.title).contains("Copy Complete"), "two directory records plus confirmed child")
        let empty = record(receipt([item(.directoryCreated, bytes: 0, sha: false), item(.directoryCreated, bytes: 0, sha: false)], copied: 0, attempted: 0))
        try require(empty.isValid && empty.summary?.displaySummary.copiedBytesInShownItems == 0 && text(empty.summary!.displaySummary.title).contains("Copy Complete"), "empty directory no descendant byte claim")
        let partial = record(receipt([item(.directoryCreated, bytes: 0, sha: false), item(.failed, bytes: 0, failure: .noSpace)], copied: 0, failed: 1, attempted: 123))
        try require(text(partial.summary!.displaySummary.title).contains("Issues") && partial.summary?.displaySummary.verifiedBytesInShownItems == 0, "failing child SHA not verification")
        let cancelled = record(receipt([item()], cancelled: true))
        try require(text(cancelled.summary!.displaySummary.title).contains("Cancelled"), "cancelled partial is not complete")
        let uncertain = record(receipt([item(.copied, bytes: 0, failure: .publicationUncertain(path: "/fixture-only/\(fake)"))], copied: 0, failed: 1, attempted: 512, cleanup: ["temporary.partial"]))
        try require(uncertain.isValid && text(uncertain.summary!.displaySummary.title).contains("Uncertain") && uncertain.summary?.displaySummary.verifiedBytesInShownItems == 0, "uncertain published SHA zero confirmed and verified")
        let truncated = record(receipt([item()], copied: 400, total: 900))
        try require(truncated.summary?.totalItemRecords == 900 && truncated.summary?.displaySummary.verifiedBytesInShownItems == 4096, "suffix not whole job total")
        let failure = CopyHistoryRecord.requested(id: UUID(), date: date).failed(TransferFailure.receiptUnavailable)
        try require(failure.phase == .failureObserved && failure.summary == nil && failure.observedFailure == .receiptUnavailable && failure.isValid, "receiptUnavailable after possible publication has unknown totals")
        let stub = CopyHistoryRecord.requested(id: UUID(), date: date)
        try require(stub.phase == .requested && stub.resultObserved == nil && stub.summary == nil, "missing terminal unknown")
        let omission = record(receipt([item(warnings: Array(repeating: fake, count: 11), temps: Array(repeating: "same.partial", count: 12)), item(.failed, bytes: 0, failure: .io(operation: fake, code: 5), warnings: [fake], temps: ["same.partial"])], failed: 1, cleanup: Array(repeating: "same.partial", count: 260)))
        try require(omission.isValid && omission.summary?.items[0].omittedWarnings == 3 && omission.summary?.items[0].omittedTemporaryNames == 4 && omission.summary?.omittedCleanupNames == 4, "bounded cumulative cleanup and warning omissions")
        let encoded = try await CopyTestIO.perform { try JSONEncoder().encode(omission) }
        let content = String(decoding: encoded, as: UTF8.self)
        try require(!content.contains(fake) && !content.contains(mount.mountID.uuidString) && !content.contains(disk.attachmentID.uuidString) && !content.contains("journalURL"), "no source/journal/mount authority or error/warning contexts")
        let exported = try await CopyTestIO.perform {
            try ActivityRedactedExport.encode([ActivityAdapters.copy(receipt([item(warnings: [fake])]), ownerFinished: true)])
        }
        try require(!String(decoding: exported, as: UTF8.self).contains(fake) && !String(decoding: exported, as: UTF8.self).contains("runID"), "unchanged redacted export")
        print("PASS actual receipt adapters: verified/copied/duplicate-directory/empty-directory/partial/cancelled/uncertain/truncated/no-receipt/stub/omissions/privacy/export")
    }

    @MainActor static func bounds() throws {
        func named(_ name: String, count: Int) -> CopyHistoryRecord {
            record(receipt((0..<count).map { _ in item(name: name, bytes: 0, sha: false) }, copied: count, attempted: 0))
        }
        try require(named(String(repeating: "x", count: 1024), count: 1).isValid && !named(String(repeating: "x", count: 1025), count: 1).isValid, "UTF8 name boundary")
        for (name, accepted, refused) in [(String(repeating: "\"", count: 1024), 31, 32), (String(repeating: "\\", count: 1024), 31, 32), (String(repeating: "\n", count: 1024), 10, 11), (String(repeating: "😀", count: 128), 21, 22)] {
            try require(named(name, count: accepted).isValid && !named(name, count: refused).isValid, "conservative escaped aggregate string boundary")
        }
        try require(!record(receipt([item()], copied: 0)).isValid && !record(receipt([item()], attempted: 4095)).isValid, "confirmed counts/bytes cannot exceed aggregates")
        try require(!record(receipt([item(bytes: UInt64.max), item(bytes: 1)], copied: 2, attempted: UInt64.max)).isValid, "UInt64 sum overflow")
        try require(record(receipt([item(bytes: UInt64.max)], attempted: UInt64.max)).isValid, "UInt64 max exact record")
        var injected = CopyHistoryRecord.requested(id: UUID(), date: date).failed(TransferFailure.noSpace)
        injected.observedFailure = .io(operation: fake, code: 5)
        try require(!injected.isValid, "decoded unsafe associated failure refused")
        let names = Array(repeating: "root", count: 257)
        try require(!CopyHistoryRecord.requested(id: UUID(), date: date).returned(TransferResultSummary(receipt: receipt([]), sourceRoots: names)).isValid, "source basename count boundary")
        print("PASS name/escaped-string/control/Unicode/count/UInt64/decoded-context/source-root bounds before encoding")
    }

    @MainActor static func aggregateCountBounds() async throws {
        for result in [receipt([], copied: 999, attempted: 0), receipt([], copied: 0, skipped: 999, attempted: 0),
                       receipt([], copied: 0, failed: 999, attempted: 0), receipt([], copied: 1, failed: 1, skipped: 1, attempted: 0, total: 2),
                       receipt([], copied: Int.max, skipped: 1, attempted: 0, total: Int.max),
                       receipt([], copied: 1, failed: Int.max, attempted: 0, total: Int.max)] {
            let encodedRecord = record(result)
            let decoded = try await CopyTestIO.perform {
                try JSONDecoder().decode(CopyHistoryRecord.self, from: JSONEncoder().encode(encodedRecord))
            }
            try require(!decoded.isValid, "aggregate copied/skipped/failed exceeds total item records or overflows")
        }
        let folder = record(receipt([item(.directoryCreated, bytes: 0, sha: false), item(), item(.directoryCreated, bytes: 0, sha: false)]))
        let emptyFolder = record(receipt([item(.directoryCreated, bytes: 0, sha: false), item(.directoryCreated, bytes: 0, sha: false)], copied: 0, attempted: 0))
        let decoded = try await CopyTestIO.perform {
            try [folder, emptyFolder].map { try JSONDecoder().decode(CopyHistoryRecord.self, from: JSONEncoder().encode($0)) }
        }
        try require(decoded.allSatisfy(\.isValid), "duplicate directory records permit aggregate count less than total, not equality")
        print("PASS decoded aggregate outcome counts versus total item records; copied/skipped/failed/sum/overflow refusals and duplicate/empty-directory positives")
    }

    @MainActor static func storeTests() async throws {
        try await withRoot("restart retains positive/partial/cancelled/uncertain/stub/no-receipt") { root in
            let store = CopyHistoryStore(directory: root.url)
            let receipts = [receipt([item()]), receipt([item(.failed, bytes: 0, failure: .noSpace)], copied: 0, failed: 1), receipt([item()], cancelled: true), receipt([item(.failed, bytes: 0, failure: .publicationUncertain(path: fake))], copied: 0, failed: 1)]
            var expected = receipts.map(record)
            expected.append(.requested(id: UUID(), date: date))
            expected.append(CopyHistoryRecord.requested(id: UUID(), date: date).failed(TransferFailure.receiptUnavailable))
            for record in expected { try require(await store.save(record).confirmed, "saved real bounded display") }
            let reopened = CopyHistoryModel(isFixture: false, store: CopyHistoryStore(directory: root.url))
            reopened.start(); await reopened.flush()
            try require(Set(reopened.records.map(\.id)) == Set(expected.map(\.id)), "restart same UUIDs")
            for record in expected {
                reopened.focus(record.id)
                try require(reopened.focusedRecord == record && reopened.focusedRecord?.requested.provenance == .appRequested, "exact historical snapshot and timestamp provenance")
            }
            reopened.focus(UUID()); try require(reopened.focusedRecord == nil, "missing exact key no substitution")
            await reopened.stop()
        }
        for fault in [CopyHistoryStore.FixtureFailure.beforePublication, .directoryFlushAfterRename, .inventoryAfterPublish] {
            try await withRoot("typed publication fault \(fault)") { root in
                var store = CopyHistoryStore(directory: root.url)
                let stub = CopyHistoryRecord.requested(id: UUID(), date: date)
                try require(await store.save(stub).confirmed, "prior stub saved")
                let result = stub.returned(TransferResultSummary(receipt: receipt([item()], id: stub.id)))
                store.fixtureFailure = { fault }
                let write = await store.save(result)
                let reopened = await CopyHistoryStore(directory: root.url).load()
                if fault == .beforePublication {
                    try require(write.publication == .notPublished && reopened?.records == [stub], "prepublish old bytes preserved")
                } else {
                    try require(write.issue == .publicationUnknown && write.publication != .notPublished && reopened?.records == [result], "postrename published not rollback")
                    if fault == .inventoryAfterPublish { try require(write.snapshot == nil, "reload unavailable not empty inventory") }
                }
                try require(try await CopyTestIO.perform { try root.entries().count } == 1, "no leaked owned pending temp")
            }
        }
        try await withRoot("capacity preserves all20 request stubs and refuses21") { root in
            let store = CopyHistoryStore(directory: root.url)
            var stubs: [CopyHistoryRecord] = []
            for _ in 0..<20 {
                let stub = CopyHistoryRecord.requested(id: UUID(), date: date)
                stubs.append(stub); try require(await store.save(stub).confirmed, "create bounded request")
            }
            try require(await store.save(.requested(id: UUID(), date: date)).issue == .capacity, "full no eviction")
            let update = stubs[0].failed(TransferFailure.receiptUnavailable)
            try require(await store.save(update).confirmed, "existing exact key can update at capacity")
            try await CopyTestIO.perform { try root.seed(Data("preserved".utf8), name: "fixture-unknown") }
            let refused = await store.save(update)
            let overfull = await store.load()
            try require(refused.issue == .capacity && overfull?.occupiedSlots == 21, "bounded sentinel overfull refusal")
        }
        try await withRoot("valid/truncated/future/mismatched/oversized unknown evidence") { root in
            let store = CopyHistoryStore(directory: root.url)
            let valid = CopyHistoryRecord.requested(id: UUID(), date: date)
            try require(await store.save(valid).confirmed, "valid history")
            let truncated = UUID(), futureID = UUID(), mismatch = UUID(), oversized = UUID()
            var future = CopyHistoryRecord.requested(id: futureID, date: date); future.schemaVersion = 2
            let futureRecord = future
            try await CopyTestIO.perform {
                try root.seed(Data("{".utf8), name: CopyHistoryStore.name(truncated))
                try root.seed(JSONEncoder().encode(futureRecord), name: CopyHistoryStore.name(futureID))
                try root.seed(JSONEncoder().encode(valid), name: CopyHistoryStore.name(mismatch))
                try root.seed(Data(repeating: 32, count: 1_048_577), name: CopyHistoryStore.name(oversized))
                try root.seed(Data("unread unknown".utf8), name: "fixture-unknown")
            }
            let loaded = await store.load()
            try require(loaded?.records == [valid] && loaded?.occupiedSlots == 6 && loaded!.issues.contains(.corrupt) && loaded!.issues.contains(.futureSchema) && loaded!.issues.contains(.unsafeEntry), "bounded load valid plus warnings without repair")
            try require(await store.save(.requested(id: futureID, date: date)).publication == .notPublished, "future exact slot protected")
            try require(try await CopyTestIO.perform { try root.entries().count } == 6, "invalid bytes and filenames preserved")
        }
        for kind in ["fifo", "symlink", "hardlink", "replacement"] {
            try await withRoot("before-open \(kind) identity refusal") { root in
                var store = CopyHistoryStore(directory: root.url)
                let original = CopyHistoryRecord.requested(id: UUID(), date: date)
                try require(await store.save(original).confirmed, "original regular file")
                let armed = Mutex(true)
                store.fixtureBeforeReadOpen = { descriptor, name in
                    guard armed.withLock({ value in let before = value; value = false; return before }) else { return }
                    guard renameat(descriptor, name, descriptor, "fixture-preserved") == 0 else { throw CopyCheckFailure.fixtureIO }
                    switch kind {
                    case "fifo": guard mkfifoat(descriptor, name, 0o600) == 0 else { throw CopyCheckFailure.fixtureIO }
                    case "symlink": guard symlinkat("fixture-preserved", descriptor, name) == 0 else { throw CopyCheckFailure.fixtureIO }
                    case "hardlink": guard linkat(descriptor, "fixture-preserved", descriptor, name, 0) == 0 else { throw CopyCheckFailure.fixtureIO }
                    default: try root.seed(JSONEncoder().encode(original), name: name)
                    }
                }
                let refused = await store.load()
                try require(refused?.records.isEmpty == true && refused!.issues.contains(.unsafeEntry), "nonblocking opened FD/path binding before read")
                try require(try await CopyTestIO.perform { try root.entries().count } == 2, "replacement and original preserved")
            }
        }
        try await withRoot("oversize update preserves old stub before encoder/file creation") { root in
            let store = CopyHistoryStore(directory: root.url)
            let stub = CopyHistoryRecord.requested(id: UUID(), date: date)
            try require(await store.save(stub).confirmed, "stub saved")
            let oversized = stub.returned(TransferResultSummary(receipt: receipt([item(name: String(repeating: "x", count: 1025))], id: stub.id)))
            let refused = await store.save(oversized)
            let preserved = await store.load()
            try require(refused.issue == .bounds && preserved?.records == [stub], "oversize preserves last saved evidence")
        }
    }

    @MainActor static func modelTests() async throws {
        try await withRoot("postpublication retry upserts same history key without operation replay") { root in
            let failure = Mutex<CopyHistoryStore.FixtureFailure?>(.directoryFlushAfterRename)
            var store = CopyHistoryStore(directory: root.url)
            store.fixtureFailure = { failure.withLock { $0 } }
            let model = CopyHistoryModel(isFixture: false, store: store)
            let result = record(receipt([item()]))
            model.observe(result); await model.flush()
            try require(model.records == [result] && model.unsaved[result.id] == result && model.writeIssue == .publicationUnknown, "published result keeps uncertain save warning")
            failure.withLock { $0 = nil }; model.retryUnsaved(); await model.flush()
            try require(model.unsaved.isEmpty && model.records == [result] && model.writeIssue == nil, "same key confirmed after history-only retry")
            try require(try await CopyTestIO.perform { try root.entries().count } == 1, "no duplicate or rollback")
            await model.stop()
        }
        try await withRoot("unavailable retry stays bounded with no automatic loop") { root in
            var store = CopyHistoryStore(directory: root.url)
            store.fixtureFailure = { .inventoryBeforeSave }
            let barrier = CopyWriteBarrier()
            store.fixtureBeforeSave = { await barrier.observe($0) }
            let model = CopyHistoryModel(isFixture: false, store: store)
            for _ in 0..<21 { model.observe(record(receipt([item()]))) }
            await model.flush()
            try require(model.unsaved.count == 20 && model.displayedRecords.count == 20, "bounded unsaved actual results")
            let before = await barrier.writes.count
            model.retryUnsaved(); await model.flush()
            let retried = await barrier.writes.count
            try require(model.unsaved.count == 20 && retried == before + 20, "one explicit bounded retry pass, not loop")
            await model.stop()
        }
        try await withRoot("last-good unavailable inventory/history-only explicit retry/dedup") { root in
            let failures = Mutex<CopyHistoryStore.FixtureFailure?>(nil)
            let barrier = CopyWriteBarrier()
            var store = CopyHistoryStore(directory: root.url)
            store.fixtureFailure = { failures.withLock { $0 } }
            store.fixtureBeforeSave = { await barrier.observe($0) }
            let model = CopyHistoryModel(isFixture: false, store: store)
            let first = record(receipt([item()]))
            model.observe(first); await model.flush()
            failures.withLock { $0 = .inventoryBeforeSave }
            let second = record(receipt([item(sha: false)]))
            model.observe(second); await model.flush()
            try require(model.records == [first] && model.unsaved[second.id] == second && model.displayedRecords.contains(second), "unavailable inventory keeps last good and actual result")
            let count = await barrier.writes.count
            model.observe(second); await model.flush()
            try require(await barrier.writes.count == count, "unchanged failed observation no retry loop")
            failures.withLock { $0 = nil }
            model.retryUnsaved(); await model.flush()
            try require(model.unsaved.isEmpty && model.records.count == 2 && model.writeIssue == nil, "explicit history-only recover saves unchanged success")
            let savedCount = await barrier.writes.count
            model.observe(second); model.retryUnsaved(); await model.flush()
            try require(await barrier.writes.count == savedCount, "persisted dedup")
            failures.withLock { $0 = .beforePublication }
            let older = second.failed(TransferFailure.noSpace, observedAt: date)
            model.observe(older); await model.flush()
            failures.withLock { $0 = nil }
            let newer = second.failed(TransferFailure.receiptUnavailable, observedAt: date)
            model.observe(newer); await model.flush()
            try require(model.unsaved.isEmpty && model.displayedRecords.contains(newer) && !model.displayedRecords.contains(older), "successful newer facts clear older unsaved observation")
            await model.stop(); model.focus(first.id); model.observe(.requested(id: UUID(), date: date))
            try require(model.focusedID == nil && model.records.count == 2, "closing focus/start admission")
        }
        for variant in ["latestA", "identicalB", "latestD", "failedLatestRetry"] {
            try await withRoot("actual awaited write \(variant)") { root in
                let barrier = CopyWriteBarrier()
                let failure = Mutex<CopyHistoryStore.FixtureFailure?>(nil)
                var store = CopyHistoryStore(directory: root.url)
                store.fixtureBeforeSave = { await barrier.observe($0) }
                store.fixtureFailure = { failure.withLock { $0 } }
                let model = CopyHistoryModel(isFixture: false, store: store)
                let base = CopyHistoryRecord.requested(id: UUID(), date: date)
                let first = base.returned(TransferResultSummary(receipt: receipt([item()], id: base.id)), observedAt: date)
                let second = base.returned(TransferResultSummary(receipt: receipt([item(sha: false)], id: base.id)), observedAt: date)
                let third = base.failed(TransferFailure.noSpace, observedAt: date)
                let latest = base.failed(TransferFailure.receiptUnavailable, observedAt: date)
                model.observe(first); await model.flush()
                await barrier.arm(); model.observe(second)
                try require(await barrier.wait() == second, "actual in-flight second record")
                switch variant {
                case "latestA": model.observe(first)
                case "identicalB": model.observe(second)
                default: model.observe(third); model.observe(latest)
                }
                if variant == "failedLatestRetry" { failure.withLock { $0 = .beforePublication } }
                await barrier.release(); await model.flush()
                let expected = variant == "latestA" ? first : variant == "identicalB" ? second : latest
                if variant == "failedLatestRetry" {
                    try require(model.unsaved[base.id] == latest, "failed write preserves newest facts")
                    failure.withLock { $0 = nil }; model.retryUnsaved(); await model.flush()
                }
                try require(model.records == [expected] && model.unsaved.isEmpty, "latest record final and persisted")
                let writes = await barrier.writes
                try require(!writes.contains(third) && writes.count == (variant == "identicalB" ? 2 : variant == "failedLatestRetry" ? 4 : 3), "bounded coalescing no extra identical or superseded write")
                await model.stop()
            }
        }
        try await withRoot("initial load cannot overwrite pending result and request stub ordering") { root in
            let loading = CopyWriteBarrier()
            let writing = CopyWriteBarrier()
            await loading.arm()
            var store = CopyHistoryStore(directory: root.url)
            let stub = CopyHistoryRecord.requested(id: UUID(), date: date)
            store.fixtureBeforeLoad = { await loading.observe(stub) }
            store.fixtureBeforeSave = { await writing.observe($0) }
            let model = CopyHistoryModel(isFixture: false, store: store)
            model.start(); _ = await loading.wait()
            model.observe(stub)
            let terminal = stub.failed(TransferFailure.receiptUnavailable)
            model.observe(terminal); model.focus(stub.id)
            let writesBeforeLoad = await writing.writes
            try require(model.focusedRecord == terminal && writesBeforeLoad.isEmpty, "pending newest remains visible during initial load")
            await loading.release(); await model.flush()
            try require(await writing.writes.map(\.phase) == [.requested, .failureObserved] && model.records == [terminal], "request stub saved before result, same UUID")
            await model.stop()
        }
    }

    @MainActor static func pickerAdmissionChecks() async throws {
        let coordinator = TransferCoordinator(receiptDirectory: URL(fileURLWithPath: "/fixture-only/no-I-O"), mountRegistry: TransferMountRegistry())
        let model = TransferModel(coordinator: coordinator, copyHistory: CopyHistoryModel(isFixture: true))
        let original = [URL(fileURLWithPath: "/fixture-only/original-source")]
        model.acceptSources(.success(original))
        try require(model.canChooseSources && !model.canCopy && model.selectedDestinationID == nil,
            "ordinary source choice remains admitted before a destination is selected")
        model.chooseSources()
        try require(model.isChoosingSources, "actual ordinary request changes presentation state only")
        model.setSourcePickerPresented(false)
        model.setSourcePickerPresented(true)
        try require(model.isChoosingSources, "shared binding admits an idle ordinary picker")
        model.acceptSources(.failure(TransferFailure.identityChanged))
        let originalError = text(model.errorMessage!)
        model.beginClosing()
        model.chooseSources(); model.setSourcePickerPresented(true); model.startCopy()
        model.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/late-source")]))
        model.acceptSources(.failure(TransferFailure.receiptUnavailable))
        try require(!model.canChooseSources && !model.isChoosingSources && !model.canCopy && !model.isRunning &&
            model.sources == original && text(model.errorMessage!) == originalError && model.receipt == nil,
            "beginClosing dismisses presentation and refuses late source changes without erasing current facts")
        await model.stop()
        try require(model.copyHistory.isClosing && !model.canChooseSources, "stop retains closed admission and drains history")
        print("PASS actual transfer picker idle request/binding/source-before-destination and immediate closing refusal")

        let fixture = TransferModel(coordinator: coordinator, isFixture: true, copyHistory: CopyHistoryModel(isFixture: true))
        fixture.setSourcePickerPresented(true)
        try require(fixture.canChooseSources && !fixture.isChoosingSources, "fixture source admission never presents a native picker")
        fixture.chooseSources()
        let fixtureSources = fixture.sources
        let fixtureError = text(fixture.errorMessage!)
        try require(fixture.fixtureSourceDeliveryCount == 1 && fixtureSources.count == 1 && !fixture.canCopy,
            "ordinary fixture request keeps the existing one simulated source delivery without a destination")
        await fixture.stop()
        fixture.chooseSources(); fixture.setSourcePickerPresented(true)
        fixture.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/late-fixture-source")]))
        fixture.acceptSources(.failure(TransferFailure.receiptUnavailable))
        try require(fixture.fixtureSourceDeliveryCount == 1 && fixture.sources == fixtureSources &&
            text(fixture.errorMessage!) == fixtureError && !fixture.isChoosingSources && !fixture.canChooseSources,
            "stopped fixture requests and late callbacks cannot deliver or overwrite source/error facts")
        print("PASS actual transfer picker fixture simulation preserved and stopped late callbacks refused")

        let earlier = CopyWriteBarrier()
        await earlier.arm()
        let marker = CopyHistoryRecord.requested(id: UUID(), date: date, isSimulation: true)
        let session = AppSession(arguments: ["fixture-check", "--ui-testing-fixtures", "--fixture", "recoveryHistoryMissing"],
            recoveryFixtureEarlierQuit: { await earlier.observe(marker) })
        session.transfers.chooseSources()
        let sourcesBeforeQuit = session.transfers.sources
        let errorBeforeQuit = text(session.transfers.errorMessage!)
        let deliveryCount = session.transfers.fixtureSourceDeliveryCount
        let receiptBeforeQuit = session.transfers.receipt?.jobID
        let progressBeforeQuit = session.transfers.progress?.jobID
        var quitFinished = false
        let quitting = Task { @MainActor in await session.prepareToQuit(); quitFinished = true }
        _ = await earlier.wait()
        session.transfers.chooseSources(); session.transfers.setSourcePickerPresented(true); session.transfers.startCopy()
        session.transfers.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/late-quit-source")]))
        session.transfers.acceptSources(.failure(TransferFailure.receiptUnavailable))
        try require(!quitFinished && !session.transfers.canChooseSources && !session.transfers.isChoosingSources &&
            !session.transfers.canCopy && !session.transfers.isRunning && !session.transfers.copyHistory.isClosing &&
            session.transfers.sources == sourcesBeforeQuit && text(session.transfers.errorMessage!) == errorBeforeQuit &&
            session.transfers.fixtureSourceDeliveryCount == deliveryCount && session.transfers.receipt?.jobID == receiptBeforeQuit &&
            session.transfers.progress?.jobID == progressBeforeQuit,
            "actual earlier AppSession quit await closes transfer admission before transfer.stop while preserving facts")
        await earlier.release(); await quitting.value
        try require(quitFinished && session.transfers.copyHistory.isClosing && session.transfers.sources == sourcesBeforeQuit,
            "actual session quit later reaches transfer stop and history drain without another source delivery")
        print("PASS actual transfer picker admission closes during existing allowlisted earlier AppSession quit await")
    }

    @MainActor static func ownerTests() async throws {
        try await withRoot("capacity-refused actual result stays visible after unrelated pending saves succeed") { root in
            let loading = CopyWriteBarrier()
            await loading.arm()
            let marker = CopyHistoryRecord.requested(id: UUID(), date: date)
            var store = CopyHistoryStore(directory: root.url)
            store.fixtureBeforeLoad = { await loading.observe(marker) }
            let archive = CopyHistoryModel(isFixture: false, store: store)
            archive.start(); _ = await loading.wait()
            let previous = (0..<20).map { _ in record(receipt([item()])) }
            for result in previous { archive.observe(result) }
            let coordinator = TransferCoordinator(receiptDirectory: URL(fileURLWithPath: "/fixture-only/no-I-O"), mountRegistry: TransferMountRegistry())
            let model = TransferModel(coordinator: coordinator, isFixture: true, copyHistory: archive,
                fixtureCopyResultBoundary: { id in receipt([item()], id: id) })
            let choice = TransferDestinationChoice(mount: mount, physicalDisk: disk, label: "Fixture", filesystem: .exfat)
            model.updateDestinations([choice]); model.selectedDestinationID = choice.id
            model.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/source")]))
            model.startCopy(); await model.waitForCompletion()
            try require(model.receipt?.copiedFiles == 1 && model.resultSummary?.verifiedBytesInShownItems == 4096 && archive.observationIssue == .capacity,
                "21st actual result unaffected by bounded history admission refusal")
            await loading.release(); await archive.flush()
            try require(archive.records.count == 20 && archive.unsaved.isEmpty && archive.observationIssue == .capacity && archive.writeIssue == nil,
                "other20 successful writes cannot erase independent refused-observation notice")
            try require(Set(archive.records.map(\.id)) == Set(previous.map(\.id)), "no history eviction or hidden replacement")
            await model.stop()
        }
        try await withRoot("actual AppSession quit waits final owner observation then archive drain") { root in
            let barrier = CopyWriteBarrier()
            var store = CopyHistoryStore(directory: root.url)
            store.fixtureBeforeSave = { await barrier.observe($0) }
            let archive = CopyHistoryModel(isFixture: false, store: store)
            let probe = CopyReplyProbe()
            let session = AppSession(arguments: ["fixture-check", "--ui-testing-fixtures", "--fixture", "copyHistoryMissing"],
                copyHistoryFixtureModel: archive, copyFixtureBoundary: { try await probe.run($0) })
            let oldReceipt = receipt([item()])
            let oldRecord = record(oldReceipt)
            archive.observe(oldRecord); await archive.flush()
            let oldActivity = ActivityAdapters.copy(oldReceipt, ownerFinished: true)
            session.activity.observe(oldActivity)
            let choice = TransferDestinationChoice(mount: mount, physicalDisk: disk, label: "Fixture", filesystem: .exfat)
            session.transfers.updateDestinations([choice]); session.transfers.selectedDestinationID = choice.id
            session.transfers.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/source")]))
            session.transfers.startCopy(); let id = await probe.wait(); await archive.flush()
            session.showActivityRecord(oldActivity.key)
            try require(session.selection == .transfers && archive.focusedRecord == oldRecord && session.transfers.selectedDestinationID == choice.id && session.transfers.isRunning,
                "actual exact Activity routing changes historical focus only, not current job/destination")
            await barrier.arm()
            var quitFinished = false
            let quit = Task { @MainActor in await session.prepareToQuit(); quitFinished = true }
            await probe.waitForCancellation()
            try require(probe.cancelled && !archive.isClosing && !quitFinished, "quit waits suspended transfer while archive still accepts final result")
            probe.finish(.success(receipt([item(sha: false)], id: id, cancelled: true)))
            let terminal = await barrier.wait()
            try require(terminal.id == id && !quitFinished && session.activity.records.contains(where: { $0.key.runID == id && $0.outcome == .cancelled }), "original owner result observed before awaited save/Activity flush")
            await barrier.release(); await quit.value
            try require(quitFinished && archive.isClosing && archive.records.contains(terminal) && archive.records.contains(oldRecord), "actual session quit drains final copy archive before completion")
        }
        try await withRoot("stop before fake reply registration never suspends or starts I/O") { root in
            let archive = CopyHistoryModel(isFixture: false, store: CopyHistoryStore(directory: root.url))
            let probe = CopyReplyProbe()
            let coordinator = TransferCoordinator(receiptDirectory: URL(fileURLWithPath: "/fixture-only/no-I-O"), mountRegistry: TransferMountRegistry())
            let model = TransferModel(coordinator: coordinator, isFixture: true, copyHistory: archive, fixtureCopyResultBoundary: { try await probe.run($0) })
            let choice = TransferDestinationChoice(mount: mount, physicalDisk: disk, label: "Fixture", filesystem: .exfat)
            model.updateDestinations([choice]); model.selectedDestinationID = choice.id
            model.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/source")]))
            model.startCopy(); await model.stop()
            try require(probe.requests == 0 && archive.records.count == 1 && archive.records[0].observedFailure == .cancelled && archive.records[0].summary == nil && archive.isClosing,
                "pre-registration cancellation saves observed failure without invented receipt")
        }
        try await withRoot("actual owner request/result/stop awaited archive order and exact old focus") { root in
            let barrier = CopyWriteBarrier()
            var store = CopyHistoryStore(directory: root.url)
            store.fixtureBeforeSave = { await barrier.observe($0) }
            let archive = CopyHistoryModel(isFixture: false, store: store)
            let old = record(receipt([item()]))
            archive.observe(old); await archive.flush()
            let probe = CopyReplyProbe()
            let coordinator = TransferCoordinator(receiptDirectory: URL(fileURLWithPath: "/fixture-only/no-I-O"), mountRegistry: TransferMountRegistry())
            let model = TransferModel(coordinator: coordinator, isFixture: true, copyHistory: archive,
                fixtureCopyResultBoundary: { try await probe.run($0) })
            let choice = TransferDestinationChoice(mount: mount, physicalDisk: disk, label: "Fixture", filesystem: .exfat)
            model.updateDestinations([choice]); model.selectedDestinationID = choice.id
            model.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/folder")]))
            var activity: [ActivityRecord] = []
            model.activityObserver = { activity.append($0) }
            model.startCopy(); let id = await probe.wait(); model.startCopy()
            try require(probe.requests == 1 && model.isRunning && activity.count == 1 && activity[0].key.runID == id, "actual request UUID and double start refusal")
            let runningSources = model.sources
            let runningReceipt = model.receipt?.jobID
            model.chooseSources(); model.setSourcePickerPresented(true)
            model.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/late-running-source")]))
            model.acceptSources(.failure(TransferFailure.receiptUnavailable))
            try require(!model.canChooseSources && !model.isChoosingSources && model.sources == runningSources &&
                model.errorMessage == nil && model.receipt?.jobID == runningReceipt && model.fixtureSourceDeliveryCount == 0,
                "actual suspended running copy refuses chooser requests and late callbacks without changing current owner facts")
            await archive.flush(); archive.focus(old.id)
            try require(archive.focusedRecord == old && model.selectedDestinationID == choice.id && model.isRunning, "history does not change live job/destination")
            await barrier.arm()
            let stop = Task { @MainActor in await model.stop() }
            await probe.waitForCancellation()
            try require(!archive.isClosing, "archive remains open for final actual owner callback")
            probe.finish(.success(receipt([item(sha: false)], id: id, cancelled: true)))
            let terminal = await barrier.wait()
            try require(terminal.id == id && terminal.phase == .receiptObserved && terminal.summary?.cancelled == true,
                "returned cancelled receipt not reconstructed completion")
            try require(activity.count == 2 && activity[1].key.runID == id && model.receipt?.jobID == id && !model.isRunning,
                "feature completion and Activity observed before awaited archive effects")
            await barrier.release(); await stop.value
            try require(archive.isClosing && archive.records.contains(terminal) && archive.focusedRecord == old && probe.requests == 1,
                "quit drains final archive then closes; old focus not current receipt")
            model.chooseSources(); model.setSourcePickerPresented(true)
            model.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/late-after-receipt")]))
            model.acceptSources(.failure(TransferFailure.receiptUnavailable))
            try require(!model.canChooseSources && !model.isChoosingSources && model.sources == runningSources &&
                model.receipt?.jobID == id && model.errorMessage == nil && activity.count == 2 && probe.requests == 1,
                "stopped late chooser callbacks preserve the actual final receipt and exactly-once owner observations")
            let reopened = CopyHistoryModel(isFixture: false, store: CopyHistoryStore(directory: root.url))
            reopened.start(); await reopened.flush(); reopened.focus(id)
            try require(reopened.focusedRecord == terminal && terminal.isSimulation, "same UUID restart display remains simulation only")
            await reopened.stop()
        }
        try await withRoot("actual receiptUnavailable result unchanged by archive failure") { root in
            var store = CopyHistoryStore(directory: root.url)
            store.fixtureFailure = { .beforePublication }
            let archive = CopyHistoryModel(isFixture: false, store: store)
            let probe = CopyReplyProbe()
            let coordinator = TransferCoordinator(receiptDirectory: URL(fileURLWithPath: "/fixture-only/no-I-O"), mountRegistry: TransferMountRegistry())
            let model = TransferModel(coordinator: coordinator, isFixture: true, copyHistory: archive,
                fixtureCopyResultBoundary: { try await probe.run($0) })
            let choice = TransferDestinationChoice(mount: mount, physicalDisk: disk, label: "Fixture", filesystem: .exfat)
            model.updateDestinations([choice]); model.selectedDestinationID = choice.id
            model.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/source")]))
            model.startCopy(); let id = await probe.wait()
            probe.finish(.failure(TransferFailure.receiptUnavailable)); await model.waitForCompletion(); await archive.flush()
            try require(model.receipt == nil && model.resultSummary == nil && text(model.errorMessage!).contains("receipt could not be written"), "actual feature error retained")
            try require(archive.unsaved[id]?.observedFailure == .receiptUnavailable && archive.unsaved[id]?.summary == nil && archive.writeIssue != nil,
                "unknown totals and storage warning separate from actual receipt-unavailable failure")
            await model.stop()
        }
    }

    /// Injected owner replies and in-memory history only. No file workers or live catalogs.
    @MainActor static func interruptionChecks() async throws {
        let choice = TransferDestinationChoice(mount: mount, physicalDisk: disk, label: "Fixture", filesystem: .exfat)
        func makeModel(_ probe: CopyReplyProbe) -> TransferModel {
            let coordinator = TransferCoordinator(
                receiptDirectory: URL(filePath: "/fixture-only/unused", directoryHint: .isDirectory),
                mountRegistry: TransferMountRegistry())
            let model = TransferModel(coordinator: coordinator, isFixture: true,
                                      fixtureCopyResultBoundary: { try await probe.run($0) })
            model.updateDestinations([choice])
            model.selectedDestinationID = choice.id
            model.acceptSources(.success([URL(filePath: "/fixture-only/source", directoryHint: .notDirectory)]))
            return model
        }
        let early = CopyReplyProbe()
        let pending = makeModel(early)
        pending.activityObserver = { [weak pending] _ in pending?.cancel() }
        pending.startCopy()
        await pending.waitForCompletion()
        try require(early.requests == 0 && pending.copyHistory.records.first?.observedFailure == .cancelled,
                    "cancellation from the synchronous request observer reaches the installed task")
        let cancelledMessage = text(TransferResultSummary.withoutReceipt(.cancelled))
        try require(pending.errorMessage.map(text) == cancelledMessage && cancelledMessage.contains("unknown") &&
                    !cancelledMessage.contains("safe boundary"), "a lost receipt does not establish a safe stopping point")
        await pending.stop()

        for interruption in ["cancel", "removed", "ambiguous"] {
            let lost = interruption != "cancel"
            let probe = CopyReplyProbe()
            let model = makeModel(probe)
            var activity: [ActivityRecord] = []
            model.activityObserver = { activity.append($0) }
            model.startCopy()
            let id = await probe.wait()
            if lost {
                model.updateDestinations(interruption == "ambiguous" ? [choice, choice] : [])
                model.updateDestinations([choice])
                try require(model.selectedDestinationID == nil, "a later refresh must not restore the old selection")
            } else { model.cancel() }
            await probe.waitForCancellation()
            probe.finish(.failure(CancellationError()))
            await model.waitForCompletion()
            let reason: TransferFailure = lost ? .identityChanged : .cancelled
            let code: ActivityCode = lost ? .identityChanged : .cancelled
            try require(model.copyHistory.records.first?.id == id &&
                        model.copyHistory.records.first?.observedFailure == reason &&
                        activity.count == 2 && activity.last?.failures.first?.code == code,
                        "withdrawal and user cancellation stay distinct through Activity and History")
            await model.stop()
        }

        for uncertain in [false, true] {
            let probe = CopyReplyProbe()
            let model = makeModel(probe)
            var activity: [ActivityRecord] = []
            model.activityObserver = { activity.append($0) }
            model.startCopy()
            let id = await probe.wait()
            model.updateDestinations([])
            await probe.waitForCancellation()
            var items = [item()]
            if uncertain {
                items.append(item(.failed, name: "second", bytes: 0,
                                  failure: .publicationUncertain(path: "second"), sha: false))
            }
            probe.finish(.success(receipt(items, id: id, failed: uncertain ? 1 : 0,
                                          attempted: 8200, cancelled: !uncertain)))
            await model.waitForCompletion()
            guard let saved = model.copyHistory.records.first else { throw CopyCheckFailure.assertion("missing result") }
            let decoded = try JSONDecoder().decode(CopyHistoryRecord.self, from: JSONEncoder().encode(saved))
            let expectedTitle = uncertain ? "Uncertain" : "Destination Changed"
            try require(decoded.isValid && decoded.summary?.displaySummary.destinationChanged == true &&
                        text(decoded.summary!.displaySummary.title).contains(expectedTitle) &&
                        decoded.summary?.displaySummary.verifiedBytesInShownItems == 4096 &&
                        model.receipt?.bytesCopied == 8200 && model.receipt?.copiedFiles == 1,
                        "late withdrawal preserves partial counts, uncertainty and the saved result")
            try require(activity.last?.outcome == (uncertain ? .unknown : .partial) &&
                        activity.last?.failures.contains(where: { $0.code == .identityChanged }) == true,
                        "activity records late withdrawal separately from worker results")
            await model.stop()
        }

        let directory = item(.directoryCreated, bytes: 0, sha: false)
        for impossible in [receipt([directory], copied: 1), receipt([directory], copied: 0, failed: 1),
                           receipt([directory], copied: 0, skipped: 1)] {
            let bytes = try JSONEncoder().encode(record(impossible))
            let decoded = try JSONDecoder().decode(CopyHistoryRecord.self, from: bytes)
            try require(!decoded.isValid, "directory metadata cannot provide evidence of a file outcome")
        }
        let original = record(receipt([item()], cancelled: true))
        let bytes = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(CopyHistoryRecord.self, from: bytes)
        try require(!String(decoding: bytes, as: UTF8.self).contains("destinationChanged") &&
                    decoded.isValid && decoded.summary?.displaySummary.destinationChanged == false &&
                    text(decoded.summary!.displaySummary.title).contains("Cancelled"),
                    "earlier schema-one records retain their recorded cancellation")
    }

    @MainActor static func main() async throws {
        try await interruptionChecks()
        if CommandLine.arguments.dropFirst().contains("--interruptions-only") {
            print("PASS copy interruptions and receipt display using only injected replies and in-memory history.")
            return
        }
        try await adapters()
        try bounds()
        try await aggregateCountBounds()
        try await storeTests()
        try await modelTests()
        try await pickerAdmissionChecks()
        try await ownerTests()
        print("PASS all CopyHistory checks. Actual compiled module and real typed receipt constructors; private self-created ordinary temp roots only. No copy/source/destination I/O, XPC, Finder, NSWorkspace, panel, desktop or media action. Simulated storage faults are not OS durability qualification; UI remains UNRUN.")
    }
}
