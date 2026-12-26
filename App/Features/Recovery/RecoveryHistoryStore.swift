import Darwin
import Foundation
import Synchronization

struct RecoveryHistoryStore: Sendable {
    static let maximumRecords = 20
    static let maximumBytes = 1_048_576
    private static let queue = DispatchQueue(label: "TernDrive.RecoveryHistory", qos: .utility)
    let directory: URL
    enum FixtureFailure: Sendable { case inventoryBeforeSave, beforePublication, directoryFlushAfterRename, inventoryAfterPublish }
    var fixtureFailure: (@Sendable () -> FixtureFailure?)?
    var fixtureBeforeSave: (@Sendable (RecoveryHistoryRecord) async -> Void)?
    var fixtureBeforeLoad: (@Sendable () async -> Void)?
    var fixtureBeforeReadOpen: (@Sendable (Int32, String) throws -> Void)?
    private let binding = Binding()

    private final class Binding: Sendable {
        let stamp = Mutex<RootStamp?>(nil)
    }

    private struct RootStamp: Equatable, Sendable {
        let device: Int32
        let inode: UInt64
        init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
    }

    private struct FileStamp: Equatable {
        let root: RootStamp
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
        init(_ info: stat) {
            root = RootStamp(info); size = info.st_size
            seconds = info.st_mtimespec.tv_sec; nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private struct Entry {
        let name: String
        var stamp: FileStamp?
        var record: RecoveryHistoryRecord?
    }

    private struct Inventory {
        var entries: [Entry] = []
        var issues: Set<RecoveryHistoryIssue> = []
        var overfull = false
        var snapshot: RecoveryHistorySnapshot {
            RecoveryHistorySnapshot(records: entries.compactMap(\.record).sorted { $0.requested.date > $1.requested.date },
                issues: issues.sorted { $0.rawValue < $1.rawValue }, occupiedSlots: overfull ? 21 : entries.count)
        }
    }

    static var standard: RecoveryHistoryStore {
        RecoveryHistoryStore(directory: URL.applicationSupportDirectory.appending(path: "TernDrive/RecoveryHistory", directoryHint: .isDirectory))
    }

    func load() async -> RecoveryHistorySnapshot? {
        if let fixtureBeforeLoad { await fixtureBeforeLoad() }
        return await Self.perform {
            do {
                let descriptor = try openDirectory()
                defer { close(descriptor) }
                return try inventory(descriptor).snapshot
            } catch { return nil }
        }
    }

    func save(_ incoming: RecoveryHistoryRecord) async -> RecoveryHistoryWrite {
        if let fixtureBeforeSave { await fixtureBeforeSave(incoming) }
        return await Self.perform {
            var snapshot: RecoveryHistorySnapshot?
            do {
                let descriptor = try openDirectory()
                defer { close(descriptor) }
                let failure = fixtureFailure?()
                guard failure != .inventoryBeforeSave else { throw StoreFailure.issue(.unavailable) }
                let existing = try inventory(descriptor)
                snapshot = existing.snapshot
                guard incoming.isValid else { throw StoreFailure.issue(.bounds) }
                guard !existing.overfull else { throw StoreFailure.issue(.capacity) }
                let name = Self.name(incoming.id)
                let prior = existing.entries.first { $0.name == name }
                if let prior {
                    guard let previous = prior.record, previous.requested == incoming.requested,
                          previous.isSimulation == incoming.isSimulation,
                          previous.phase == .requested || incoming.phase != .requested else { throw StoreFailure.issue(.corrupt) }
                } else if existing.entries.count >= Self.maximumRecords { throw StoreFailure.issue(.capacity) }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let bytes = try encoder.encode(incoming)
                guard bytes.count <= Self.maximumBytes else { throw StoreFailure.issue(.bounds) }
                guard failure != .beforePublication else { throw StoreFailure.issue(.unavailable) }
                let durable = try publish(bytes, name: name, replacing: prior, directory: descriptor, failure: failure)
                let publication: RecoveryHistoryPublication = durable ? .publishedDurable : .publishedDurabilityUnknown
                do {
                    guard failure != .inventoryAfterPublish else { throw StoreFailure.issue(.unavailable) }
                    let reloaded = try inventory(descriptor).snapshot
                    return RecoveryHistoryWrite(snapshot: reloaded, publication: publication,
                        issue: durable && reloaded.records.contains(incoming) ? nil : .publicationUnknown)
                } catch { return RecoveryHistoryWrite(snapshot: nil, publication: publication, issue: .publicationUnknown) }
            } catch StoreFailure.issue(let issue) {
                return RecoveryHistoryWrite(snapshot: snapshot, publication: .notPublished, issue: issue)
            } catch { return RecoveryHistoryWrite(snapshot: snapshot, publication: .notPublished, issue: .unavailable) }
        }
    }

    static func name(_ id: UUID) -> String { "run-\(id.uuidString).json" }
    private enum StoreFailure: Error { case issue(RecoveryHistoryIssue) }

    private func openDirectory(create: Bool = true) throws -> Int32 {
        let components = directory.pathComponents
        guard getuid() != 0, getuid() == geteuid(), directory.isFileURL, components.first == "/", components.count > 1,
              !components.dropFirst().contains(where: { $0 == "." || $0 == ".." || $0.contains("/") }) else { throw StoreFailure.issue(.unsafeEntry) }
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw StoreFailure.issue(.unavailable) }
        do {
            let allowCreation = create && binding.stamp.withLock { $0 == nil }
            for component in components.dropFirst() {
                var next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if next < 0, errno == ENOENT, allowCreation {
                    let created = mkdirat(descriptor, component, 0o700) == 0
                    guard created || errno == EEXIST else { throw StoreFailure.issue(.unavailable) }
                    if created, fsync(descriptor) != 0 { throw StoreFailure.issue(.unavailable) }
                    next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
                guard next >= 0 else { throw StoreFailure.issue(.unsafeEntry) }
                close(descriptor); descriptor = next
            }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR,
                  info.st_mode & 0o7777 == 0o700 else { throw StoreFailure.issue(.unsafeEntry) }
            let stamp = RootStamp(info)
            let matches = binding.stamp.withLock { bound in
                if let bound { return bound == stamp }
                bound = stamp
                return true
            }
            guard matches else { throw StoreFailure.issue(.unsafeEntry) }
            return descriptor
        } catch { close(descriptor); throw error }
    }

    private func validateRoot(_ descriptor: Int32) throws {
        let current = try openDirectory(create: false)
        defer { close(current) }
        var info = stat()
        var currentInfo = stat()
        guard fstat(descriptor, &info) == 0, fstat(current, &currentInfo) == 0,
              RootStamp(info) == RootStamp(currentInfo) else { throw StoreFailure.issue(.unsafeEntry) }
    }

    private func inventory(_ directory: Int32) throws -> Inventory {
        try validateRoot(directory)
        let duplicate = dup(directory)
        guard duplicate >= 0 else { throw StoreFailure.issue(.unavailable) }
        guard let stream = fdopendir(duplicate) else { close(duplicate); throw StoreFailure.issue(.unavailable) }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while names.count <= Self.maximumRecords {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw StoreFailure.issue(.unavailable) }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        var result = Inventory(overfull: names.count > Self.maximumRecords)
        if result.overfull { result.issues.insert(.capacity) }
        for name in names.prefix(Self.maximumRecords).sorted() {
            var entry = Entry(name: name)
            do {
                guard name.hasPrefix("run-"), name.hasSuffix(".json"),
                      let id = UUID(uuidString: String(name.dropFirst(4).dropLast(5))), name == Self.name(id) else {
                    throw StoreFailure.issue(.unsafeEntry)
                }
                let loaded = try read(name, directory: directory)
                entry.stamp = loaded.stamp
                let object = try JSONSerialization.jsonObject(with: loaded.bytes) as? [String: Any]
                guard let version = object?["schemaVersion"] as? Int else { throw StoreFailure.issue(.corrupt) }
                guard version == 1 else { throw StoreFailure.issue(.futureSchema) }
                let record = try JSONDecoder().decode(RecoveryHistoryRecord.self, from: loaded.bytes)
                guard record.isValid, record.id == id else { throw StoreFailure.issue(.corrupt) }
                entry.record = record
            } catch StoreFailure.issue(let issue) { result.issues.insert(issue) }
            catch { result.issues.insert(.corrupt) }
            result.entries.append(entry)
        }
        try validateRoot(directory)
        return result
    }

    private static func safeFile(_ info: stat) -> Bool {
        info.st_uid == getuid() && info.st_mode & S_IFMT == S_IFREG && info.st_mode & 0o7777 == 0o600 &&
            info.st_nlink == 1 && info.st_size >= 0 && info.st_size <= maximumBytes
    }

    private func read(_ name: String, directory: Int32) throws -> (bytes: Data, stamp: FileStamp) {
        var original = stat()
        guard fstatat(directory, name, &original, AT_SYMLINK_NOFOLLOW) == 0, Self.safeFile(original) else { throw StoreFailure.issue(.unsafeEntry) }
        try fixtureBeforeReadOpen?(directory, name)
        let descriptor = openat(directory, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw StoreFailure.issue(.unsafeEntry) }
        defer { close(descriptor) }
        var info = stat()
        var path = stat()
        guard fstat(descriptor, &info) == 0, Self.safeFile(info), FileStamp(info) == FileStamp(original),
              fstatat(directory, name, &path, AT_SYMLINK_NOFOLLOW) == 0, Self.safeFile(path),
              FileStamp(path) == FileStamp(info) else { throw StoreFailure.issue(.unsafeEntry) }
        var bytes = Data(count: Int(info.st_size))
        try bytes.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.read(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw StoreFailure.issue(.corrupt) }
                offset += count
            }
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0, Self.safeFile(after), FileStamp(after) == FileStamp(info),
              fstatat(directory, name, &path, AT_SYMLINK_NOFOLLOW) == 0, Self.safeFile(path),
              FileStamp(path) == FileStamp(info) else { throw StoreFailure.issue(.unsafeEntry) }
        return (bytes, FileStamp(info))
    }

    private func publish(_ bytes: Data, name: String, replacing prior: Entry?, directory descriptor: Int32,
                         failure: FixtureFailure?) throws -> Bool {
        try validateRoot(descriptor)
        let temporary = ".pending-\(UUID().uuidString)"
        let file = openat(descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw StoreFailure.issue(.unavailable) }
        var created = stat()
        guard fstat(file, &created) == 0, Self.safeFile(created) else { close(file); throw StoreFailure.issue(.unsafeEntry) }
        var published = false
        defer {
            close(file)
            if !published {
                var current = stat()
                if fstatat(descriptor, temporary, &current, AT_SYMLINK_NOFOLLOW) == 0,
                   RootStamp(current) == RootStamp(created), Self.safeFile(current) { unlinkat(descriptor, temporary, 0) }
            }
        }
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(file, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw StoreFailure.issue(.unavailable) }
                offset += count
            }
        }
        guard fsync(file) == 0 else { throw StoreFailure.issue(.unavailable) }
        try validateRoot(descriptor)
        var current = stat()
        var opened = stat()
        guard fstatat(descriptor, temporary, &current, AT_SYMLINK_NOFOLLOW) == 0, Self.safeFile(current),
              fstat(file, &opened) == 0, Self.safeFile(opened), FileStamp(current) == FileStamp(opened),
              RootStamp(opened) == RootStamp(created), opened.st_size == bytes.count else { throw StoreFailure.issue(.unsafeEntry) }
        if let prior {
            guard fstatat(descriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0, Self.safeFile(current),
                  prior.stamp == FileStamp(current), renameat(descriptor, temporary, descriptor, name) == 0 else {
                throw StoreFailure.issue(.unsafeEntry)
            }
        } else {
            guard renameatx_np(descriptor, temporary, descriptor, name, UInt32(RENAME_EXCL)) == 0 else { throw StoreFailure.issue(.unsafeEntry) }
        }
        published = true
        guard failure != .directoryFlushAfterRename, fsync(descriptor) == 0 else { return false }
        do {
            try validateRoot(descriptor)
            guard fstatat(descriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0, Self.safeFile(current),
                  FileStamp(current) == FileStamp(opened) else { return false }
            return true
        } catch { return false }
    }

    private static func perform<Value: Sendable>(_ action: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: action()) } }
    }
}
