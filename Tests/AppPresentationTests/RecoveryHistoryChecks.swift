import Darwin
import DiskDomain
import Foundation
import Synchronization
@testable import TernDrive
@testable import TransferKit
@testable import RecoveryKit

enum RecoveryCheckFailure: Error { case assertion(String), fixtureIO }

enum RecoveryTestIO {
    private static let queue = DispatchQueue(label: "TernDrive.RecoveryHistoryPrivateFixture")
    static func perform<Value: Sendable>(_ action: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try action()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
}

struct OwnedRecoveryRoot: Sendable {
    let url: URL
    let descriptor: Int32
    let device: Int32
    let inode: UInt64

    static func create() throws -> OwnedRecoveryRoot {
        guard getuid() != 0, getuid() == geteuid(), let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw RecoveryCheckFailure.fixtureIO }
        defer { free(resolved) }
        let url = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("terndrive-backup-history-fixture-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(url.path, 0o700) == 0 else { throw RecoveryCheckFailure.fixtureIO }
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard descriptor >= 0, fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o7777 == 0o700 else {
            if descriptor >= 0 { close(descriptor) }
            throw RecoveryCheckFailure.fixtureIO
        }
        return OwnedRecoveryRoot(url: url, descriptor: descriptor, device: info.st_dev, inode: info.st_ino)
    }

    func seed(_ data: Data, name: String) throws {
        guard !name.contains("/"), name.hasPrefix("run-") || name.hasPrefix("fixture-") else { throw RecoveryCheckFailure.fixtureIO }
        let file = openat(descriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw RecoveryCheckFailure.fixtureIO }
        defer { close(file) }
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(file, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw RecoveryCheckFailure.fixtureIO }
                offset += count
            }
        }
        guard fsync(file) == 0 else { throw RecoveryCheckFailure.fixtureIO }
    }

    func entries() throws -> [String] {
        let duplicate = dup(descriptor)
        guard duplicate >= 0 else { throw RecoveryCheckFailure.fixtureIO }
        guard let stream = fdopendir(duplicate) else { close(duplicate); throw RecoveryCheckFailure.fixtureIO }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            guard names.count < 24, name.hasPrefix("run-") || name.hasPrefix("fixture-") || name.hasPrefix(".pending-") else { throw RecoveryCheckFailure.fixtureIO }
            names.append(name)
        }
        return names
    }

    func cleanup() throws {
        var path = stat()
        var info = stat()
        guard lstat(url.path, &path) == 0, fstat(descriptor, &info) == 0, path.st_dev == device, path.st_ino == inode,
              info.st_dev == device, info.st_ino == inode, info.st_uid == getuid(), info.st_mode & 0o7777 == 0o700 else { throw RecoveryCheckFailure.fixtureIO }
        for name in try entries() {
            var original = stat()
            var current = stat()
            guard fstatat(descriptor, name, &original, AT_SYMLINK_NOFOLLOW) == 0, original.st_uid == getuid(),
                  [S_IFREG, S_IFLNK, S_IFIFO].contains(original.st_mode & S_IFMT),
                  fstatat(descriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  original.st_dev == current.st_dev, original.st_ino == current.st_ino,
                  unlinkat(descriptor, name, 0) == 0 else { throw RecoveryCheckFailure.fixtureIO }
        }
        guard lstat(url.path, &path) == 0, path.st_dev == device, path.st_ino == inode, rmdir(url.path) == 0 else { throw RecoveryCheckFailure.fixtureIO }
        close(descriptor)
    }
}

actor RecoveryWriteBarrier {
    private var armed = false
    private var pause: CheckedContinuation<Void, Never>?
    private var arrival: CheckedContinuation<RecoveryHistoryRecord, Never>?
    private var arrived: RecoveryHistoryRecord?
    private(set) var writes: [RecoveryHistoryRecord] = []

    func arm() { precondition(!armed && pause == nil && arrival == nil); arrived = nil; armed = true }
    func observe(_ record: RecoveryHistoryRecord) async {
        writes.append(record)
        guard armed else { return }
        armed = false
        await withCheckedContinuation { continuation in
            pause = continuation; arrived = record
            let waiter = arrival; arrival = nil; waiter?.resume(returning: record)
        }
    }
    func wait() async -> RecoveryHistoryRecord {
        if let arrived { return arrived }
        return await withCheckedContinuation { arrival = $0 }
    }
    func release() { let owned = pause; pause = nil; owned?.resume() }
}

actor RecoveryLoadBarrier {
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


@MainActor final class RecoveryReplyProbe {
    private var reply: CheckedContinuation<RecoveryReceipt, any Error>?
    private var waiter: CheckedContinuation<UUID, Never>?
    private var cancellationWaiter: CheckedContinuation<Void, Never>?
    private var progress: (@Sendable (RecoveryProgress) -> Void)?
    private(set) var id: UUID?
    private(set) var calls = 0
    private(set) var deliveries = 0
    private(set) var cancelled = false
    func run(_ id: UUID, _ progress: @escaping @Sendable (RecoveryProgress) -> Void) async throws -> RecoveryReceipt {
        try Task.checkCancellation()
        self.id = id; calls += 1; self.progress = progress
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                reply = continuation
                let owned = waiter; waiter = nil; owned?.resume(returning: id)
            }
        } onCancel: { Task { @MainActor [self] in
            cancelled = true
            let owned = cancellationWaiter; cancellationWaiter = nil; owned?.resume()
        } }
    }
    func wait() async -> UUID {
        if let id { return id }
        return await withCheckedContinuation { waiter = $0 }
    }
    func waitForCancellation() async {
        if cancelled { return }
        await withCheckedContinuation { cancellationWaiter = $0 }
    }
    @discardableResult func finish(_ result: Result<RecoveryReceipt, any Error>) -> Bool {
        guard let owned = reply else { return false }
        reply = nil; deliveries += 1; owned.resume(with: result); return true
    }
    func emit(_ id: UUID) { progress?(RecoveryProgress(jobID: id, imageBytes: 512, bytesRead: 256, phase: "FAKE secret phase")) }
}
@MainActor final class RecoveryOwnerLog {
    var records: [ActivityRecord] = []
    var progress: [Bool] = []
    private var waiter: CheckedContinuation<Bool, Never>?
    func handled(_ value: Bool) {
        progress.append(value)
        let owned = waiter; waiter = nil; owned?.resume(returning: value)
    }
    func next(after count: Int) async -> Bool {
        if progress.count > count { return progress[count] }
        return await withCheckedContinuation { waiter = $0 }
    }
}

@main struct RecoveryHistoryChecks {
    static let date = Date(timeIntervalSince1970: 1_790_768_000.125)
    static let sensitive = "FAKE_SECRET_USER_SERIAL_ABSOLUTE_LOCATOR"
    static let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 7, bsdName: "FAKE disk", registryEntryID: 42)
    static let mount = MountIdentity(mountID: UUID(), generation: 8, disk: disk, filesystemID: "FAKE FSID",
        mountPath: "/fixture-only/FAKE-not-a-device", accessMode: .readWrite, ownerUserID: getuid())
    static let output = RecoveryOutputFolder(id: UUID(), directory: URL(fileURLWithPath: "/fixture-only/FAKE-output", isDirectory: true), mount: mount)
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw RecoveryCheckFailure.assertion(message) }
    }
    static func receipt(_ id: UUID, files: Int = 2, bytes: UInt64 = 512, complete: Bool = true,
                        cancelled: Bool = false, unchanged: Bool = true, issue: String? = nil) -> RecoveryReceipt {
        RecoveryReceipt(jobID: id, destinationMount: mount,
            directory: URL(fileURLWithPath: "/fixture-only/" + sensitive, isDirectory: true),
            candidateFiles: files, candidateBytes: bytes, scanCompleted: complete, cancelled: cancelled,
            sourceObservationUnchanged: unchanged, issue: issue, directoryDevice: 1, directoryInode: 2, requiresDiscoveryRegistry: true)
    }
    static func request() -> RecoveryHistoryRecord { .request(runID: UUID(), date: date, isSimulation: true) }
    static func result(_ request: RecoveryHistoryRecord, bytes: UInt64 = 512) -> RecoveryHistoryRecord {
        request.returned(receipt(request.id, bytes: bytes), date: date.addingTimeInterval(2))
    }
    @MainActor static func withRoot(_ name: String, _ test: (OwnedRecoveryRoot) async throws -> Void) async throws {
        let root = try await RecoveryTestIO.perform { try OwnedRecoveryRoot.create() }
        do {
            try await test(root)
            try await RecoveryTestIO.perform { try root.cleanup() }
            print("PASS \(name); owned root cleaned \(root.url.lastPathComponent)")
        } catch {
            print("FAILED \(name); own private root retained \(root.url.path)")
            throw error
        }
    }
    static func roundtrip(_ record: RecoveryHistoryRecord) async throws -> RecoveryHistoryRecord {
        try await RecoveryTestIO.perform { try JSONDecoder().decode(RecoveryHistoryRecord.self, from: JSONEncoder().encode(record)) }
    }
    @MainActor static func adapters() async throws {
        let stub = request()
        try require(stub.isValid && stub.outcome == .unknown && stub.summary == nil, "missing terminal unknown")
        for issue in [nil, "", sensitive] as [String?] {
            let record = stub.returned(receipt(stub.id, complete: true, cancelled: true, issue: issue), date: date)
            let decoded = try await roundtrip(record)
            try require(decoded.isValid && decoded.outcome == .cancelled && decoded.summary?.scanCompleted == true &&
                decoded.summary?.issueDetailsOmitted == (issue != nil), "producer-valid late cancellation preserves completion/issue")
        }
        let lost = try await roundtrip(stub.returned(receipt(stub.id, cancelled: true).recordingDestinationChange()))
        try require(lost.isValid && lost.outcome == .partial && lost.summary?.destinationObservationUnchanged == false &&
            lost.summary?.candidateFiles == 2 && lost.summary?.candidateBytes == 512 && lost.summary?.cancelled == false,
            "changed destination preserves counts and overrides cancellation")
        var invalid = lost
        invalid.summary?.scanCompleted = true
        try require(!invalid.isValid, "lost destination cannot establish completion")
        invalid = lost; invalid.summary?.cancelled = true
        try require(!invalid.isValid, "lost destination cannot be reduced to cancellation")
        var legacy = stub.returned(receipt(stub.id))
        legacy.summary?.destinationObservationUnchanged = nil
        let decodedLegacy = try await roundtrip(legacy)
        try require(decodedLegacy == legacy && decodedLegacy.isValid && decodedLegacy.outcome == .candidatesRecovered,
                    "schema 1 summaries read without a destination observation")
        let completedZero = try await roundtrip(stub.returned(receipt(stub.id, files: 0, bytes: 0, cancelled: true)))
        try require(completedZero.isValid && completedZero.summary?.enumerationEstablished == true &&
            completedZero.outcome == .cancelled, "completed zero cancellation enumeration independent")
        let partialZero = stub.returned(receipt(stub.id, files: 0, bytes: 0, complete: false))
        try require(partialZero.isValid && partialZero.summary?.enumerationEstablished == false && partialZero.outcome == .partial, "partial zero unknown")
        let partialPositive = stub.returned(receipt(stub.id, complete: false, issue: ""))
        try require(partialPositive.isValid && partialPositive.summary?.enumerationEstablished == true &&
            partialPositive.outcome == .partial && partialPositive.summary?.issueDetailsOmitted == true, "recorded positive only")
        try require(stub.returned(receipt(stub.id, files: 1, bytes: 0)).isValid, "empty candidate valid")
        try require(!stub.returned(receipt(stub.id, files: -1)).isValid &&
            !stub.returned(receipt(stub.id, files: 100_001)).isValid &&
            !stub.returned(receipt(stub.id, files: 0, bytes: 1)).isValid &&
            !stub.returned(receipt(stub.id, unchanged: false)).isValid, "producer-supported contradictions refused")
        let maximum = try await roundtrip(stub.returned(receipt(stub.id, files: 100_000, bytes: UInt64.max)))
        try require(maximum.isValid && maximum.summary?.candidateBytes == UInt64.max, "no invented image/perfile byte limit or clamp")
        let failures: [RecoveryFailure] = [.alreadyRunning, .privilegedProcess, .providerUnavailable, .sourceUnsupported, .sourceChanged,
            .sameFilesystem, .destinationChanged, .readOnlyDestination, .unsupportedDestination, .insufficientSpace,
            .invalidPath, .io(123456789), .workerRefused, .outputLimit, .cancelled]
        for failure in failures {
            let record = try await roundtrip(stub.failed(failure))
            try require(record.isValid && record.summary == nil && record.phase == .failureObserved, "all existing typed errors no returned totals")
        }
        try require(stub.returned(receipt(UUID())).failure == .resultBindingMismatch, "returned original binding")
        let encoded = try await RecoveryTestIO.perform { try JSONEncoder().encode(stub.returned(receipt(stub.id, issue: sensitive))) }
        let text = String(decoding: encoded, as: UTF8.self)
        try require(!text.contains(sensitive) && !text.contains("/fixture") && !text.contains("directory") && !text.contains("mount") &&
            !text.contains("123456789") && !text.contains("digest"), "no freeform or live locators")
        print("PASS actual typed receipts/decoded cancellation race/zero scope/count bounds/all15 failures/privacy")
        print("PASS exact UInt64 and no invented detail/name/type/verification/provider timing facts")
    }
    @MainActor static func storeChecks() async throws {
        try await withRoot("restart completed/partial/cancelled/stub/no-receipt exact historical focus") { root in
            let store = RecoveryHistoryStore(directory: root.url)
            for index in 0..<6 {
                let stub = request()
                let record = index == 0 ? stub : index == 1 ? stub.failed(RecoveryFailure.io(1)) :
                    stub.returned(receipt(stub.id, complete: index != 2, cancelled: index == 3, issue: index == 4 ? "" : nil))
                let saved = await store.save(record); try require(saved.confirmed, "real store")
            }
            let model = RecoveryHistoryModel(isFixture: false, store: RecoveryHistoryStore(directory: root.url))
            model.start(); await model.flush()
            try require(model.records.count == 6, "restart read bounded observations")
            model.focus(model.records[0].id); try require(model.focusedRecord == model.records[0], "exact focus")
            model.focus(UUID()); try require(model.focusedRecord == nil, "no substitution")
            await model.stop()
        }
        for fault in [RecoveryHistoryStore.FixtureFailure.beforePublication, .directoryFlushAfterRename, .inventoryAfterPublish] {
            try await withRoot("publication fault \(fault)") { root in
                let failure = Mutex<RecoveryHistoryStore.FixtureFailure?>(nil)
                var store = RecoveryHistoryStore(directory: root.url); store.fixtureFailure = { failure.withLock { $0 } }
                let stub = request(); let terminal = result(stub)
                try require(await store.save(stub).confirmed, "stub")
                failure.withLock { $0 = fault }
                let saved = await store.save(terminal)
                try require(!saved.confirmed && (fault == .beforePublication ? saved.publication == .notPublished : saved.publication != .notPublished), "typed postrename uncertainty")
                try require(await store.load()?.records == [fault == .beforePublication ? stub : terminal], "no rollback")
                failure.withLock { $0 = nil }; try require(await store.save(terminal).confirmed, "history-only retry")
            }
        }
        try await withRoot("all20 unresolved protected capacity/21 sentinel") { root in
            let store = RecoveryHistoryStore(directory: root.url)
            for _ in 0..<20 { try require(await store.save(request()).confirmed, "20") }
            try require(await store.save(request()).issue == .capacity, "no eviction")
            try await RecoveryTestIO.perform { try root.seed(Data(), name: "fixture-unknown") }
            let loaded = await store.load()
            try require(loaded?.occupiedSlots == 21 && loaded?.issues.contains(.capacity) == true, "sentinel")
        }
        try await withRoot("valid truncated future wrong-run oversized originals preserved") { root in
            let store = RecoveryHistoryStore(directory: root.url); let stub = request()
            try require(await store.save(stub).confirmed, "valid")
            var future = request(); future.schemaVersion = 9
            let captured = future
            try await RecoveryTestIO.perform {
                try root.seed(Data("{".utf8), name: RecoveryHistoryStore.name(UUID()))
                try root.seed(JSONEncoder().encode(captured), name: RecoveryHistoryStore.name(captured.id))
                try root.seed(JSONEncoder().encode(stub), name: RecoveryHistoryStore.name(UUID()))
                try root.seed(Data(repeating: 0, count: 1_048_577), name: RecoveryHistoryStore.name(UUID()))
            }
            let loaded = await store.load()
            try require(loaded?.records == [stub] && loaded?.occupiedSlots == 5 &&
                loaded?.issues.contains(.futureSchema) == true && loaded?.issues.contains(.corrupt) == true, "bytes preserved")
        }
        try await withRoot("all-corrupt20 capacity preserves every original") { root in
            try await RecoveryTestIO.perform {
                for _ in 0..<20 { try root.seed(Data("{".utf8), name: RecoveryHistoryStore.name(UUID())) }
            }
            let store = RecoveryHistoryStore(directory: root.url)
            let refused = await store.save(request())
            try require(refused.issue == .capacity && refused.publication == .notPublished &&
                refused.snapshot?.occupiedSlots == 20 && refused.snapshot?.records.isEmpty == true,
                "corrupt evidence occupies protected capacity without eviction")
            let count = try await RecoveryTestIO.perform { try root.entries().count }
            try require(count == 20, "all original corrupt files preserved")
        }
        try await withRoot("invalid update and immutable original timing/simulation preserve stub") { root in
            let store = RecoveryHistoryStore(directory: root.url); let stub = request()
            try require(await store.save(stub).confirmed, "stub")
            let invalid = stub.returned(receipt(stub.id, files: 0, bytes: 1))
            try require(await store.save(invalid).issue == .bounds, "refuse inconsistent bound before encode")
            let changed = RecoveryHistoryRecord.request(runID: stub.id, date: date.addingTimeInterval(1), isSimulation: true)
            try require(await store.save(changed).issue == .corrupt, "immutable timing")
            try require(await store.load()?.records == [stub], "old bytes")
        }
        for mode in ["fifo", "symlink", "hardlink", "replacement"] {
            try await withRoot("nonblocking before-open \(mode) refusal") { root in
                var store = RecoveryHistoryStore(directory: root.url)
                try require(await store.save(request()).confirmed, "original")
                let switched = Mutex(false)
                store.fixtureBeforeReadOpen = { descriptor, name in
                    guard !switched.withLock({ done in if done { return true }; done = true; return false }) else { return }
                    guard renameat(descriptor, name, descriptor, "fixture-original") == 0 else { throw RecoveryCheckFailure.fixtureIO }
                    let result: Int32
                    switch mode {
                    case "fifo": result = mkfifoat(descriptor, name, 0o600)
                    case "symlink": result = symlinkat("fixture-original", descriptor, name)
                    case "hardlink": result = linkat(descriptor, "fixture-original", descriptor, name, 0)
                    default: try root.seed(Data("{}".utf8), name: name); result = 0
                    }
                    guard result == 0 else { throw RecoveryCheckFailure.fixtureIO }
                }
                let loaded = await store.load()
                try require(loaded?.records.isEmpty == true && loaded?.issues.contains(.unsafeEntry) == true, "descriptor type and identity before read")
            }
        }
    }
    @MainActor static func modelChecks() async throws {
        for mode in ["latestA", "identicalB", "latestD", "failedLatestRetry"] {
            try await withRoot("actual awaited in-flight \(mode)") { root in
                let barrier = RecoveryWriteBarrier(); let failure = Mutex<RecoveryHistoryStore.FixtureFailure?>(nil)
                var store = RecoveryHistoryStore(directory: root.url)
                store.fixtureBeforeSave = { await barrier.observe($0) }; store.fixtureFailure = { failure.withLock { $0 } }
                let model = RecoveryHistoryModel(isFixture: false, store: store)
                let stub = request(); let first = result(stub, bytes: 1); let second = result(stub, bytes: 2)
                model.observe(first); await model.flush(); await barrier.arm()
                model.observe(second); try require(await barrier.wait() == second, "real suspension")
                let expected: RecoveryHistoryRecord
                if mode == "latestA" { model.observe(first); expected = first }
                else if mode == "identicalB" { model.observe(second); expected = second }
                else { model.observe(result(stub, bytes: 3)); expected = result(stub, bytes: 4); model.observe(expected) }
                if mode == "failedLatestRetry" { failure.withLock { $0 = .beforePublication } }
                await barrier.release(); await model.flush()
                if mode == "failedLatestRetry" {
                    try require(model.unsaved[stub.id] == expected, "latest unsaved")
                    failure.withLock { $0 = nil }; model.retryUnsaved(); await model.flush()
                }
                try require(model.records.first == expected && model.unsaved.isEmpty, "latest facts win")
                let writes = await barrier.writes.count
                model.observe(expected); await model.flush()
                try require(await barrier.writes.count == writes && (mode != "identicalB" || writes == 2), "inflight and persisted dedup")
                await model.stop()
            }
        }
        try await withRoot("last-good unavailable inventory/bounded history retry") { root in
            let failure = Mutex<RecoveryHistoryStore.FixtureFailure?>(nil)
            var store = RecoveryHistoryStore(directory: root.url); store.fixtureFailure = { failure.withLock { $0 } }
            let model = RecoveryHistoryModel(isFixture: false, store: store)
            let first = result(request()); model.observe(first); await model.flush()
            failure.withLock { $0 = .inventoryBeforeSave }
            let second = result(request()); model.observe(second); await model.flush()
            try require(model.records == [first] && model.unsaved[second.id] == second, "last good")
            model.retryUnsaved(); await model.flush(); try require(model.unsaved.count == 1, "bounded retry")
            failure.withLock { $0 = nil }; model.retryUnsaved(); await model.flush()
            try require(model.records.count == 2 && model.unsaved.isEmpty, "no feature replay")
            await model.stop()
        }
        try await withRoot("suspended load latest terminal/sticky21st refusal") { root in
            let load = RecoveryLoadBarrier(); var store = RecoveryHistoryStore(directory: root.url)
            store.fixtureBeforeLoad = { await load.suspend() }
            let model = RecoveryHistoryModel(isFixture: false, store: store)
            model.start(); await load.wait()
            let stub = request(); let terminal = result(stub)
            model.observe(stub); model.observe(terminal)
            for _ in 0..<20 { model.observe(result(request())) }
            try require(model.observationIssue == .capacity, "drop21 notice")
            await load.release(); await model.flush()
            try require(model.records.count == 20 && model.records.contains(terminal) && model.observationIssue == .capacity, "unrelated writes never clear capacity or latest")
            await model.stop()
            model.focus(UUID()); try require(model.focusedID == nil, "closing focus")
        }
    }
    @MainActor static func makeSession(_ archive: RecoveryHistoryModel, _ probe: RecoveryReplyProbe, _ log: RecoveryOwnerLog,
                                      earlierQuit: (@MainActor @Sendable () async -> Void)? = nil) -> AppSession {
        AppSession(arguments: ["--ui-testing-fixtures", "--fixture", "recoveryHistoryComplete"], recoveryHistoryFixtureModel: archive,
            recoveryFixtureSelection: { (URL(fileURLWithPath: "/fixture-only/FAKE-source.img"), output) },
            recoveryFixtureBoundary: { try await probe.run($0, $1) }, recoveryProgressHandled: { log.handled($0) },
            recoveryFixtureEarlierQuit: earlierQuit)
    }
    @MainActor static func configure(_ model: RecoveryModel) async throws {
        await model.prepareFixtureSelection()
        model.updateDestinations([TransferDestinationChoice(mount: mount, physicalDisk: disk, label: "FAKE choice", filesystem: .apfs)])
        try require(model.canStart, "full admitted fake selection")
    }
    /// Only injected observations and in-memory history. No provider, disk, store or Finder calls.
    @MainActor static func destinationChecks() async throws {
        enum Case: CaseIterable {
            case beforeStart, automaticStop, typedStop, lateComplete, bothChanged, workerLoss, userCancel, afterAdoption
            case unsupported, readOnly
        }
        let choice = TransferDestinationChoice(mount: mount, physicalDisk: disk, label: "FAKE choice", filesystem: .apfs)
        for scenario in Case.allCases {
            let probe = RecoveryReplyProbe(), log = RecoveryOwnerLog()
            let history = RecoveryHistoryModel(isFixture: true)
            let model = RecoveryModel(registry: TransferMountRegistry(), isFixture: true,
                fixtureName: "recoveryHistoryComplete", history: history,
                fixtureSelection: { (URL(fileURLWithPath: "/fixture-only/FAKE.img", isDirectory: false), output) },
                fixtureResult: { try await probe.run($0, $1) }, fixtureProgressHandled: { log.handled($0) })
            model.activityObserver = { log.records.append($0) }
            try await configure(model)
            model.start()
            guard let id = log.records.first?.key.runID else { throw RecoveryCheckFailure.assertion("missing request") }
            if scenario == .beforeStart {
                model.updateDestinations([])
            } else {
                try require(await probe.wait() == id, "one admitted callback")
                switch scenario {
                case .beforeStart: break
                case .automaticStop, .typedStop:
                    model.updateDestinations([])
                    probe.emit(id)
                    try require(await log.next(after: 0) == false, "progress after removal is rejected")
                    if scenario == .typedStop { probe.finish(.failure(RecoveryFailure.cancelled)) }
                    else { probe.finish(.failure(CancellationError())) }
                case .lateComplete:
                    // The reply is queued, but the main actor has not adopted it.
                    probe.finish(.success(receipt(id)))
                    model.updateDestinations([])
                    model.updateDestinations([choice])
                case .bothChanged:
                    model.cancel()
                    model.updateDestinations([])
                    probe.finish(.success(receipt(id, complete: false, cancelled: true, unchanged: false)))
                case .workerLoss:
                    probe.finish(.success(receipt(id).recordingDestinationChange()))
                case .unsupported:
                    probe.finish(.failure(RecoveryFailure.unsupportedDestination))
                case .readOnly:
                    probe.finish(.failure(RecoveryFailure.readOnlyDestination))
                case .userCancel:
                    model.cancel()
                    probe.finish(.success(receipt(id, complete: false, cancelled: true)))
                case .afterAdoption:
                    probe.finish(.success(receipt(id)))
                }
            }
            await model.waitForCompletion()
            guard let record = history.records.first, let activity = log.records.last else {
                throw RecoveryCheckFailure.assertion("missing owner observations")
            }
            try require(!model.isRunning && log.records.count == 2 && history.records.count == 1 &&
                record.id == id && activity.key.runID == id && record.outcome == activity.outcome, "one matching settlement")
            switch scenario {
            case .beforeStart, .automaticStop, .typedStop:
                try require(model.receipt == nil && record.summary == nil && record.failure == .destinationChanged &&
                    activity.outcome == .failed && probe.calls == (scenario == .beforeStart ? 0 : 1),
                    "automatic cancellation without receipt identifies destination loss")
            case .userCancel:
                try require(record.outcome == .cancelled && model.receipt?.cancelled == true && model.canStart,
                            "ordinary cancellation on a current destination remains cancellation")
            case .unsupported, .readOnly:
                let expected: RecoveryHistoryFailure = scenario == .unsupported ? .unsupportedDestination : .readOnlyDestination
                try require(model.receipt == nil && record.summary == nil && record.failure == expected &&
                    activity.outcome == .failed, "a withdrawn output capability requires another selection")
            case .afterAdoption:
                model.updateDestinations([])
                try require(record.outcome == .candidatesRecovered && history.records.first == record && log.records.count == 2,
                            "later unplug cannot rewrite an earlier observation")
            case .lateComplete, .bothChanged, .workerLoss:
                try require(record.outcome == .partial && record.summary?.destinationObservationUnchanged == false &&
                    record.summary?.candidateFiles == 2 && record.summary?.candidateBytes == 512 &&
                    record.summary?.sourceObservationUnchanged == (scenario != .bothChanged) &&
                    activity.metric(.candidateBytes) == 512 && activity.failures.contains { $0.code == .identityChanged },
                    "partial counts and independent source status survive destination loss")
            }
            if scenario != .userCancel {
                try require(!model.canStart && !model.canRevealResults && model.gallery.previewURL == nil &&
                    model.receipt?.destinationObservationUnchanged != true && model.receipt?.scanCompleted != true,
                    "a lost selection cannot authorize reuse or live display")
            }
            await model.stop()
        }
        print("PASS injected destination loss, late adoption, progress refusal, observed counts and user cancellation")
    }

    @MainActor static func ownerChecks() async throws {
        let production = RecoveryModel(registry: TransferMountRegistry())
        try require(production.canChooseImage && production.canChooseOutput, "production idle picker admission without service calls")
        production.requestImagePicker()
        try require(production.isChoosingImage, "guarded production picker state, no panel invoked")
        production.setImagePickerPresented(false)
        try require(!production.isChoosingImage, "picker dismissal state")
        production.requestImagePicker(); production.setDirectoryPickerPresented(true)
        try require(production.isChoosingImage && !production.isChoosingDirectory && !production.canChooseOutput,
                    "an image picker excludes the destination picker")
        production.setImagePickerPresented(false)
        production.setDirectoryPickerPresented(true)
        production.requestImagePicker()
        try require(production.isChoosingDirectory && !production.isChoosingImage && !production.canChooseImage,
                    "a destination picker excludes the image picker")
        production.beginClosing()
        production.requestImagePicker(); production.setImagePickerPresented(true); production.setDirectoryPickerPresented(true)
        try require(!production.canChooseImage && !production.canChooseOutput && !production.isChoosingImage &&
            !production.isChoosingDirectory && production.sourceImage == nil && production.receipt == nil,
            "closing clears both presentations and denies late requests without service calls")
        print("PASS actual production picker admission/dismissal/closing clears both; no file panel or service execution")
        let idleArchive = RecoveryHistoryModel(isFixture: true)
        let idleProbe = RecoveryReplyProbe(); let idleLog = RecoveryOwnerLog(); let idleEarlier = RecoveryLoadBarrier()
        let idleSession = makeSession(idleArchive, idleProbe, idleLog, earlierQuit: { await idleEarlier.suspend() })
        try await configure(idleSession.recovery)
        let idleSource = idleSession.recovery.sourceImage
        let idleFocus = idleArchive.focusedID
        idleSession.recovery.requestImagePicker(); idleSession.recovery.setImagePickerPresented(true)
        try require(!idleSession.recovery.canChooseImage && !idleSession.recovery.isChoosingImage,
            "idle exact fixture cannot request native importer")
        var idleQuitFinished = false
        let idleQuitting = Task { @MainActor in await idleSession.prepareToQuit(); idleQuitFinished = true }
        await idleEarlier.wait()
        idleSession.recovery.requestImagePicker(); idleSession.recovery.setDirectoryPickerPresented(true)
        idleSession.recovery.start(); await idleSession.recovery.prepareFixtureSelection()
        idleArchive.focus(UUID())
        try require(!idleQuitFinished && !idleSession.recovery.canStart && !idleSession.recovery.isChoosingImage &&
            !idleSession.recovery.isChoosingDirectory && idleSession.recovery.sourceImage == idleSource &&
            idleArchive.focusedID == idleFocus && idleProbe.calls == 0,
            "idle actual AppSession earlier await denies pickers/request/draft/focus")
        await idleEarlier.release(); await idleQuitting.value
        try require(idleQuitFinished && idleArchive.isClosing && idleProbe.calls == 0, "idle quit settles without provider")
        print("PASS actual idle fixture/earlier AppSession quit-await picker and draft/focus refusal without native calls")
        for name in ["ordinary", "recoveryHistoryTypo"] {
            let probe = RecoveryReplyProbe()
            let model = RecoveryModel(registry: TransferMountRegistry(), isFixture: true, fixtureName: name,
                fixtureSelection: { (URL(fileURLWithPath: "/fixture-only/FAKE.img"), output) },
                fixtureResult: { try await probe.run($0, $1) })
            await model.prepareFixtureSelection(); model.start(); await model.stop()
            try require(!model.canStart && probe.calls == 0 && model.sourceImage == nil, "ordinary fixtures default closed")
        }
        print("PASS exact allowlist/default closed/no provider branch")
        for mode in ["nonfileSource", "nonfileOutput", "readonly", "wrongOwner", "unavailable"] {
            let probe = RecoveryReplyProbe()
            let chosenMount = MountIdentity(mountID: UUID(), generation: 8, disk: disk, filesystemID: "FAKE FSID",
                mountPath: "/fixture-only/FAKE-output", accessMode: mode == "readonly" ? .readOnly : .readWrite,
                ownerUserID: mode == "wrongOwner" ? getuid() + 1 : getuid())
            let chosenOutput = RecoveryOutputFolder(id: UUID(),
                directory: mode == "nonfileOutput" ? URL(string: "https://example.invalid/FAKE")! : output.directory, mount: chosenMount)
            let model = RecoveryModel(registry: TransferMountRegistry(), isFixture: true, fixtureName: "recoveryHistoryComplete",
                fixtureSelection: {
                    if mode == "unavailable" { throw RecoveryFailure.destinationChanged }
                    return (mode == "nonfileSource" ? URL(string: "https://example.invalid/FAKE")! : URL(fileURLWithPath: "/fixture-only/FAKE.img"), chosenOutput)
                }, fixtureResult: { try await probe.run($0, $1) })
            await model.prepareFixtureSelection(); model.start(); await model.stop()
            try require(!model.canStart && probe.calls == 0 && model.sourceImage == nil, "injected selection fact refusal \(mode)")
        }
        print("PASS genuine injected fileURL/readWrite/owner/unavailable selection refusals without OS reads")
        try await withRoot("actual owner complete admission/one delivery/late progress/focus/quit drain") { root in
            let barrier = RecoveryWriteBarrier(); var store = RecoveryHistoryStore(directory: root.url)
            store.fixtureBeforeSave = { if $0.phase != .requested { await barrier.observe($0) } }
            let archive = RecoveryHistoryModel(isFixture: false, store: store)
            let earlier = RecoveryLoadBarrier()
            let probe = RecoveryReplyProbe(); let log = RecoveryOwnerLog()
            let session = makeSession(archive, probe, log, earlierQuit: { await earlier.suspend() })
            let model = session.recovery
            model.activityObserver = { log.records.append($0); session.activity.observe($0) }
            try await configure(model)
            await archive.flush()
            model.diskOperationBlocksCopy = true; try require(!model.canStart, "disk")
            model.diskOperationBlocksCopy = false
            model.existingMountBlocksCopy = { true }; try require(!model.canStart, "mount"); model.existingMountBlocksCopy = { false }
            model.otherTransferBlocksRecovery = { true }; try require(!model.canStart, "copy/backup"); model.otherTransferBlocksRecovery = { false }
            model.blockedVolumes.insert(disk); try require(!model.canStart, "volume"); model.blockedVolumes.remove(disk)
            model.blockedPhysicalDisks.insert(disk); try require(!model.canStart, "physical"); model.blockedPhysicalDisks.remove(disk)
            await barrier.arm(); model.start(); let id = await probe.wait(); model.start()
            try require(probe.calls == 1 && !model.canStart, "double start")
            model.requestImagePicker(); model.setDirectoryPickerPresented(true)
            try require(!model.canChooseImage && !model.isChoosingImage && !model.isChoosingDirectory,
                "running owner cannot request pickers")
            probe.emit(id); try require(await log.next(after: 0), "actual current progress")
            probe.emit(UUID()); try require(await log.next(after: 1) == false, "wrong progress")
            var quitFinished = false
            let quitting = Task { @MainActor in await session.prepareToQuit(); quitFinished = true }
            await earlier.wait()
            let sourceBeforeClosing = model.sourceImage
            let focusBeforeClosing = archive.focusedID
            let activityFocusBeforeClosing = session.activity.focusedKey
            model.start(); await model.prepareFixtureSelection()
            model.acceptImage(.success([URL(fileURLWithPath: "/fixture-only/FAKE-late.img")]))
            archive.focus(UUID())
            session.showActivityRecord(ActivityRecordKey(family: .recovery, runID: id))
            probe.emit(id); try require(await log.next(after: 2) == false, "quit-entry progress denied before previous await settles")
            try require(!quitFinished && model.isRunning && !model.canStart && probe.calls == 1 && model.sourceImage == sourceBeforeClosing &&
                archive.focusedID == focusBeforeClosing && session.activity.focusedKey == activityFocusBeforeClosing,
                "actual AppSession earlier await closes start/draft/focus but preserves current run")
            await earlier.release()
            await probe.waitForCancellation()
            probe.emit(id); try require(await log.next(after: 3) == false, "closing/cancelling progress")
            try require(probe.finish(.success(receipt(id, cancelled: true, issue: ""))), "one response")
            let writing = await barrier.wait()
            try require(!quitFinished && writing.id == id && model.receipt?.jobID == id &&
                log.records.filter { $0.key.runID == id }.count == 2 && writing.outcome == .cancelled, "owner Activity before awaited archive")
            await barrier.release(); await quitting.value
            try require(quitFinished && archive.records.contains(where: { $0.id == id }) && archive.isClosing && !model.canStart &&
                probe.deliveries == 1 && !probe.finish(.failure(RecoveryFailure.io(7))), "quit awaited/late reply exactly once")
            let source = model.sourceImage; let current = model.receipt?.jobID
            session.showActivityRecord(ActivityRecordKey(family: .recovery, runID: id))
            try require(model.sourceImage == source && model.receipt?.jobID == current, "history route no authority")
        }
        for mode in ["wrongID", "error", "stopBeforeRegistration", "cancel"] {
            try await withRoot("actual owner \(mode) callback and unknown scope") { root in
                let archive = RecoveryHistoryModel(isFixture: false, store: RecoveryHistoryStore(directory: root.url))
                let probe = RecoveryReplyProbe(); let log = RecoveryOwnerLog()
                let session = makeSession(archive, probe, log); let model = session.recovery
                try await configure(model); model.start()
                if mode == "stopBeforeRegistration" {
                    await model.stop()
                    try require(probe.calls == 0 && model.receipt == nil && archive.records.first?.phase == .failureObserved, "cancel before continuation registration")
                } else {
                    let id = await probe.wait()
                    if mode == "cancel" {
                        model.cancel(); await probe.waitForCancellation()
                        probe.finish(.success(receipt(id, files: 0, bytes: 0, cancelled: true)))
                    } else if mode == "wrongID" { probe.finish(.success(receipt(UUID()))) }
                    else { probe.finish(.failure(RecoveryFailure.io(123456789))) }
                    await model.waitForCompletion(); await archive.flush()
                    try require(mode == "cancel" ? model.receipt?.cancelled == true : model.receipt == nil, "current owner result guards")
                    let exact = archive.records.first { $0.id == id }
                    try require(exact != nil &&
                        (mode == "cancel" ? exact?.summary?.enumerationEstablished == true : exact?.summary == nil), "unknown no-receipt not zero")
                    await model.stop()
                }
            }
        }
        try await withRoot("owner success unchanged by archive failure/history-only retry") { root in
            let fault = Mutex<RecoveryHistoryStore.FixtureFailure?>(.beforePublication)
            var store = RecoveryHistoryStore(directory: root.url); store.fixtureFailure = { fault.withLock { $0 } }
            let archive = RecoveryHistoryModel(isFixture: false, store: store)
            let probe = RecoveryReplyProbe(); let log = RecoveryOwnerLog(); let session = makeSession(archive, probe, log)
            try await configure(session.recovery); session.recovery.start(); let id = await probe.wait()
            probe.finish(.success(receipt(id))); await session.recovery.waitForCompletion(); await archive.flush()
            try require(session.recovery.receipt?.jobID == id && archive.unsaved[id]?.outcome == .candidatesRecovered, "actual outcome not storage failure")
            fault.withLock { $0 = nil }; archive.retryUnsaved(); await archive.flush()
            try require(archive.records.first?.id == id && archive.unsaved.isEmpty && probe.calls == 1, "only history retry")
            archive.focus(id); let image = session.recovery.sourceImage
            archive.focus(UUID()); try require(archive.focusedRecord == nil && session.recovery.sourceImage == image, "missing history no live substitution")
            await session.prepareToQuit()
        }
    }
    @MainActor static func launchObservationChecks() async throws {
        let flag = "--polish-fixture-launch-diagnostic"
        let closedCases: [([String], String?)] = [([flag], nil), (["--fixture", "selectionHappy"], "selectionHappy"),
            ([flag, "--fixture", sensitive], sensitive), ([flag, "--fixture"], nil)]
        for (arguments, selected) in closedCases {
            try require(FixtureLaunchObservation.capture(arguments: arguments, selectedFixture: selected, devices: []) == nil,
                "diagnostic absent/production/unknown/malformed selection default closed")
        }
        print("PASS launch diagnostic default closed without fixture/flag/known first selection")
        for values in [["empty", "selectionHappy"], ["selectionHappy", "empty"]] {
            let session = AppSession(arguments: ["--ui-testing-fixtures", "--fixture", values[0], flag, "--fixture", values[1]])
            try require(session.fixture == values[0], "original first fixture remains selected")
            let observation = session.fixtureLaunchObservation
            try require(observation?.selected.rawValue == values[0] &&
                observation?.occurrences.map(\.marker) == values && observation?.totalOccurrences == 2,
                "actual owner preserves observed fixture occurrence order")
            await session.prepareToQuit()
        }
        print("PASS launch diagnostic actual first selection unchanged in both duplicate orders")
        let repeated = ["--ui-testing-fixtures", "--fixture", "selectionHappy", flag] +
            Array(repeating: ["--fixture", sensitive], count: 10).flatMap { $0 } + ["--fixture"]
        let bounded = FixtureLaunchObservation.capture(arguments: repeated, selectedFixture: "selectionHappy", devices: [])
        try require(bounded?.occurrences.count == 8 && bounded?.totalOccurrences == 12 && bounded?.omittedOccurrences == 4 &&
            bounded?.unknownOccurrences == 10 && bounded?.missingOccurrences == 1 &&
            bounded?.marker.contains(sensitive) == false, "bounded typed samples/counts omit FAKE secret")
        let malformed = FixtureLaunchObservation.capture(arguments: ["--ui-testing-fixtures", "--fixture", "empty", flag, "--fixture", "--fixture", "selectionDelayed"],
            selectedFixture: "empty", devices: [])
        try require(malformed?.occurrences == [.known(.empty), .redactedUnknown, .known(.selectionDelayed)],
            "malformed adjacent fixture flag recorded only as unknown value")
        print("PASS launch diagnostic eight samples/exact omissions/malformed tokens/FAKE redaction")
        for fixture in ["empty", "selectionHappy", "selectionDelayed", "backupUncertainCopy"] {
            let session = AppSession(arguments: ["--ui-testing-fixtures", "--fixture", fixture, flag])
            let seeded = session.fixtureLaunchObservation
            let expectsSelection = fixture == "selectionHappy" || fixture == "selectionDelayed"
            try require(seeded?.stage == .seedPublished && seeded?.startEntered == false && seeded?.deviceCount == session.devices.count &&
                seeded?.deviceCount == (fixture == "empty" ? 0 : expectsSelection ? 3 : 1) &&
                seeded?.publishedDisk90 == expectsSelection && seeded?.publishedDisk91 == expectsSelection,
                "actual post-seed facts, not reconstructed device authority")
            session.start()
            try require(session.fixtureLaunchObservation == seeded?.recordingStart() && !session.operations.isBusy &&
                session.operations.receipts.isEmpty && !session.transfers.isRunning && !session.backups.isRunning && !session.recovery.isRunning,
                "actual start hook only observes, no operation request")
            await session.prepareToQuit()
            try require(session.fixtureLaunchObservation == seeded?.recordingStart(), "quit preserves immutable diagnostic facts")
        }
        print("PASS launch diagnostic actual four fixture owner publication/start/quit without operations")
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.count > 1 {
            try require(Array(CommandLine.arguments.dropFirst()) == ["--destination-checks-only"],
                        "unrecognized test selection")
            try await destinationChecks()
            return
        }
        try await launchObservationChecks()
        try await adapters()
        try await destinationChecks()
        try await storeChecks()
        try await modelChecks()
        try await ownerChecks()
        print("ALL RecoveryHistoryChecks PASS; actual candidate modules/privateJSON/no-I/O owner only")
    }
}
