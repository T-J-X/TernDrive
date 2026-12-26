import Darwin
import Foundation

struct ActivityHistoryStore: Sendable {
    static let maximumRows = 256
    static let maximumRecordBytes = 64 * 1024
    private static let queue = DispatchQueue(label: "TernDrive.ActivityHistory", qos: .utility)
    let directory: URL
    var simulateWriteFailure = false
    enum FixtureFailure: Sendable { case inventoryBeforeSave, beforePublication, directoryFlushAfterRename, inventoryAfterPublish }
    var fixtureFailure: FixtureFailure?
    var fixtureFailureProvider: (@Sendable () -> FixtureFailure?)?
    var fixtureBeforeSave: (@Sendable (ActivityRecord) async -> Void)?

    private struct FileStamp: Equatable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        init(_ info: stat) {
            device = info.st_dev; inode = info.st_ino; size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec; modifiedNanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private struct Entry {
        let name: String
        let stamp: FileStamp?
        var record: ActivityRecord?
        var protectedKey: ActivityRecordKey?
    }

    private struct Inventory {
        var entries: [Entry] = []
        var issues: [ActivityHistoryIssue: Int] = [:]
        var overfull = false

        var snapshot: ActivityHistorySnapshot {
            ActivityHistorySnapshot(records: entries.compactMap(\.record).sorted { $0.lastObservedAt > $1.lastObservedAt },
                notices: issues.map { ActivityHistoryNotice(issue: $0.key, count: $0.value) }.sorted { $0.issue.rawValue < $1.issue.rawValue },
                occupiedSlots: overfull ? ActivityHistoryStore.maximumRows + 1 : entries.count, overfull: overfull)
        }
    }

    static var standard: ActivityHistoryStore {
        ActivityHistoryStore(directory: URL.applicationSupportDirectory.appending(path: "TernDrive/ActivityHistory", directoryHint: .isDirectory))
    }

    func load() async -> ActivityHistorySnapshot {
        await Self.perform {
            do {
                let descriptor = try openDirectory()
                defer { close(descriptor) }
                return try inventory(descriptor).snapshot
            } catch {
                return ActivityHistorySnapshot(notices: [ActivityHistoryNotice(issue: .storageUnavailable, count: 1)])
            }
        }
    }

    func save(_ incoming: ActivityRecord) async -> ActivityHistoryWrite {
        if let fixtureBeforeSave { await fixtureBeforeSave(incoming) }
        return await Self.perform {
            var snapshot: ActivityHistorySnapshot?
            let failure = fixtureFailureProvider?() ?? fixtureFailure
            do {
                let descriptor = try openDirectory()
                defer { close(descriptor) }
                guard failure != .inventoryBeforeSave else { throw StoreFailure.unavailable }
                let existing = try inventory(descriptor)
                snapshot = existing.snapshot
                guard incoming.schemaVersion == 1 else { return ActivityHistoryWrite(snapshot: snapshot, publication: .notPublished, issue: .futureSchema) }
                guard incoming.isValid else { return ActivityHistoryWrite(snapshot: snapshot, publication: .notPublished, issue: .oversized) }
                if existing.entries.contains(where: { $0.protectedKey == incoming.key }) {
                    return ActivityHistoryWrite(snapshot: snapshot, publication: .notPublished, issue: .corruptRow)
                }
                let prior = existing.entries.first { $0.record?.key == incoming.key }
                var record = incoming
                if let previous = prior?.record {
                    record.firstObservedAt = previous.firstObservedAt
                    if record.sourceTime == nil { record.sourceTime = previous.sourceTime }
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let bytes = try encoder.encode(record)
                guard bytes.count <= Self.maximumRecordBytes else { return ActivityHistoryWrite(snapshot: snapshot, publication: .notPublished, issue: .oversized) }
                let target: Entry?
                if let prior { target = prior }
                else if existing.overfull { return ActivityHistoryWrite(snapshot: snapshot, publication: .notPublished, issue: .overfullDirectory) }
                else if existing.entries.count >= Self.maximumRows {
                    target = existing.entries.filter { $0.record?.canEvict == true }.min {
                        $0.record!.firstObservedAt < $1.record!.firstObservedAt
                    }
                    guard target != nil else { return ActivityHistoryWrite(snapshot: snapshot, publication: .notPublished, issue: .capacityLimited) }
                } else { target = nil }
                guard !simulateWriteFailure, failure != .beforePublication else { throw StoreFailure.unavailable }
                let durable = try publish(bytes, replacing: target, directory: descriptor, failure: failure)
                let publication: ActivityHistoryPublication = durable ? .publishedDurable : .publishedDurabilityUnknown
                do {
                    guard failure != .inventoryAfterPublish else { throw StoreFailure.unavailable }
                    return ActivityHistoryWrite(snapshot: try inventory(descriptor).snapshot, publication: publication,
                        issue: durable ? nil : .publicationUnconfirmed)
                } catch {
                    return ActivityHistoryWrite(snapshot: nil, publication: publication, issue: .publicationUnconfirmed)
                }
            } catch {
                return ActivityHistoryWrite(snapshot: snapshot, publication: .notPublished, issue: .storageUnavailable)
            }
        }
    }

    private enum StoreFailure: Error { case unavailable }

    private func openDirectory(create: Bool = true) throws -> Int32 {
        let components = directory.pathComponents
        guard getuid() != 0, directory.isFileURL, components.first == "/", components.count > 1,
              !components.dropFirst().contains(where: { $0 == "." || $0 == ".." || $0.contains("/") }) else { throw StoreFailure.unavailable }
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw StoreFailure.unavailable }
        do {
            for component in components.dropFirst() {
                var next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if next < 0, errno == ENOENT, create {
                    let created = mkdirat(descriptor, component, 0o700) == 0
                    guard created || errno == EEXIST else { throw StoreFailure.unavailable }
                    if created, fsync(descriptor) != 0 { throw StoreFailure.unavailable }
                    next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
                guard next >= 0 else { throw StoreFailure.unavailable }
                close(descriptor)
                descriptor = next
            }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR,
                  info.st_mode & 0o077 == 0 else { throw StoreFailure.unavailable }
            return descriptor
        } catch { close(descriptor); throw error }
    }

    private func inventory(_ directory: Int32) throws -> Inventory {
        let duplicate = dup(directory)
        guard duplicate >= 0 else { throw StoreFailure.unavailable }
        guard let stream = fdopendir(duplicate) else { close(duplicate); throw StoreFailure.unavailable }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw StoreFailure.unavailable }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            names.append(name)
            if names.count > Self.maximumRows { break }
        }
        var result = Inventory(overfull: names.count > Self.maximumRows)
        if result.overfull { result.issues[.overfullDirectory] = 1 }
        var knownKeys: [ActivityRecordKey: Int] = [:]
        for name in names.prefix(Self.maximumRows).sorted() {
            var entry = Entry(name: name, stamp: nil)
            var readSucceeded = false
            do {
                let loaded = try read(name, directory: directory)
                readSucceeded = true
                entry = Entry(name: name, stamp: loaded.stamp)
                guard name.hasPrefix("slot-"), name.hasSuffix(".json"),
                      UUID(uuidString: String(name.dropFirst(5).dropLast(5))) != nil else { throw StoreFailure.unavailable }
                let object = try JSONSerialization.jsonObject(with: loaded.bytes) as? [String: Any]
                guard let version = object?["schemaVersion"] as? Int else {
                    result.issues[.corruptRow, default: 0] += 1; result.entries.append(entry); continue
                }
                if version != 1 {
                    entry.protectedKey = (try? JSONDecoder().decode(ActivityRecord.self, from: loaded.bytes))?.key
                    result.issues[.futureSchema, default: 0] += 1; result.entries.append(entry); continue
                }
                let record = try JSONDecoder().decode(ActivityRecord.self, from: loaded.bytes)
                guard record.isValid else { throw StoreFailure.unavailable }
                if let prior = knownKeys[record.key] {
                    result.entries[prior].protectedKey = record.key
                    if result.entries[prior].record != nil { result.issues[.corruptRow, default: 0] += 1 }
                    result.entries[prior].record = nil
                    entry.protectedKey = record.key
                    result.issues[.corruptRow, default: 0] += 1
                } else {
                    knownKeys[record.key] = result.entries.count
                    entry.record = record
                }
            } catch {
                result.issues[readSucceeded ? .corruptRow : .unreadableRow, default: 0] += 1
            }
            result.entries.append(entry)
        }
        return result
    }

    private func read(_ name: String, directory: Int32) throws -> (bytes: Data, stamp: FileStamp) {
        let descriptor = openat(directory, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw StoreFailure.unavailable }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size >= 0,
              info.st_size <= Self.maximumRecordBytes else { throw StoreFailure.unavailable }
        var bytes = Data(count: Int(info.st_size))
        try bytes.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.read(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw StoreFailure.unavailable }
                offset += count
            }
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0, FileStamp(after) == FileStamp(info) else { throw StoreFailure.unavailable }
        return (bytes, FileStamp(info))
    }

    private func publish(_ bytes: Data, replacing target: Entry?, directory descriptor: Int32, failure: FixtureFailure?) throws -> Bool {
        var directoryInfo = stat()
        guard fstat(descriptor, &directoryInfo) == 0 else { throw StoreFailure.unavailable }
        let name = target?.name ?? "slot-\(UUID().uuidString).json"
        let temporary = ".pending-\(UUID().uuidString)"
        let file = openat(descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw StoreFailure.unavailable }
        var created = stat()
        guard fstat(file, &created) == 0 else { close(file); throw StoreFailure.unavailable }
        var published = false
        defer {
            close(file)
            if !published {
                var current = stat()
                if fstatat(descriptor, temporary, &current, AT_SYMLINK_NOFOLLOW) == 0,
                   current.st_dev == created.st_dev, current.st_ino == created.st_ino { unlinkat(descriptor, temporary, 0) }
            }
        }
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(file, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw StoreFailure.unavailable }
                offset += count
            }
        }
        guard fsync(file) == 0 else { throw StoreFailure.unavailable }
        let currentDirectory = try openDirectory(create: false)
        defer { close(currentDirectory) }
        var currentInfo = stat()
        guard fstat(currentDirectory, &currentInfo) == 0, currentInfo.st_dev == directoryInfo.st_dev,
              currentInfo.st_ino == directoryInfo.st_ino else { throw StoreFailure.unavailable }
        if let target {
            var current = stat()
            guard fstatat(descriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  target.stamp == FileStamp(current), current.st_nlink == 1, current.st_uid == getuid(),
                  renameat(descriptor, temporary, descriptor, name) == 0 else { throw StoreFailure.unavailable }
        } else {
            guard renameatx_np(descriptor, temporary, descriptor, name, UInt32(RENAME_EXCL)) == 0 else { throw StoreFailure.unavailable }
        }
        published = true
        guard failure != .directoryFlushAfterRename else { return false }
        return fsync(descriptor) == 0
    }

    private static func perform<Value: Sendable>(_ action: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: action()) } }
    }

    static func redactedExport(_ records: [ActivityRecord]) async -> Data? {
        await perform { try? ActivityRedactedExport.encode(records) }
    }
}
