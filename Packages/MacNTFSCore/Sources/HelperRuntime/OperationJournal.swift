import Foundation
import SQLite3
import Darwin
import OperationContracts
import DiskDomain

/// A kernel-observed principal. Audit session prevents fast-user-switching ownership transfer.
public struct HelperPrincipal: Codable, Hashable, Sendable {
    public let userID: UInt32
    public let auditSessionID: UInt32
    public init(userID: UInt32, auditSessionID: UInt32) {
        self.userID = userID; self.auditSessionID = auditSessionID
    }
}

/// Historical evidence only; recovered records never authorize new execution.
public struct JournalRecord: Codable, Sendable {
    public let operationID: UUID
    public let requestID: UUID
    public let principal: HelperPrincipal
    public let canonicalDigest: String
    public let plan: PreparedOperation
    public var phase: HelperOperationPhase
    public var mutationMayHaveBegun: Bool
    public var events: [HelperOperationEvent]
    public var mount: MountIdentity?
    public var workerMayExist: Bool?

    public init(operationID: UUID, requestID: UUID, principal: HelperPrincipal, canonicalDigest: String,
                plan: PreparedOperation, date: Date) {
        self.operationID = operationID; self.requestID = requestID; self.principal = principal
        self.canonicalDigest = canonicalDigest; self.plan = plan
        phase = .accepted; mutationMayHaveBegun = false
        events = [.init(sequence: 1, phase: .accepted, date: date)]
    }

    public mutating func transition(to phase: HelperOperationPhase, at date: Date) {
        self.phase = phase
        if phase == .mutating { mutationMayHaveBegun = true }
        events.append(.init(sequence: (events.last?.sequence ?? 0) + 1, phase: phase, date: date))
        if events.count > TransportLimits.eventWindow { events.removeFirst(events.count - TransportLimits.eventWindow) }
    }

    public func status(after sequence: UInt64) -> HelperOperationStatus {
        let first = events.first?.sequence ?? 1
        let last = events.last?.sequence ?? 0
        return .init(operationID: operationID, phase: phase, latestSequence: last,
                     mutationMayHaveBegun: mutationMayHaveBegun,
                     eventGap: sequence > last || (sequence < first && first - sequence > 1),
                     events: events.filter { $0.sequence > sequence }, mount: mount, planDigest: plan.digest)
    }
}

/// SQLite access runs on a dedicated serial queue, never on MainActor or a cooperative executor.
/// Opening per transaction keeps SQLite pointer ownership wholly within the queue closure.
public protocol OperationJournaling: Sendable {
    func save(_ record: JournalRecord) async throws
    func load() async throws -> [JournalRecord]
}

public final class OperationJournal: OperationJournaling, ExistingMountJournaling, BootFlashJournaling, Sendable {
    private let queue = DispatchQueue(label: "personal.macntfs.journal", qos: .utility)
    private let path: String

    private init(path: String) { self.path = path }

    /// Opens only the fixed root-controlled namespace. No client path reaches this function.
    public static func production() async throws -> OperationJournal {
        guard geteuid() == 0 else { throw HelperFailure.persistenceFailure }
        let journal = OperationJournal(path: "/Library/Application Support/MacNTFS/Journal/operations.sqlite")
        try await journal.perform {
            try prepareProtectedJournalDirectory()
            try initializeDatabase(path: journal.path)
        }
        return journal
    }

    /// Available to @testable fixture tests only; creates no privileged service or disk target.
    static func fixture(directory: URL) async throws -> OperationJournal {
        guard let canonical = realpath(directory.path, nil) else { throw HelperFailure.persistenceFailure }
        let path = String(cString: canonical) + "/operations.sqlite"
        free(canonical)
        let journal = OperationJournal(path: path)
        try await journal.perform { try initializeDatabase(path: journal.path) }
        return journal
    }

    public func save(_ record: JournalRecord) async throws {
        let data = try JSONEncoder().encode(record)
        guard data.count <= 262_144 else { throw HelperFailure.persistenceFailure }
        try await perform {
            try withDatabase(path: self.path) { db in
                try execute(db, "BEGIN IMMEDIATE")
                do {
                    let sql = "INSERT INTO operations(id, principal, request_id, digest, record) VALUES(?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET record=excluded.record"
                    var statement: OpaquePointer?
                    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                        throw HelperFailure.persistenceFailure
                    }
                    defer { sqlite3_finalize(statement) }
                    try bind(record.operationID.uuidString, index: 1, statement: statement)
                    try bind("\(record.principal.userID):\(record.principal.auditSessionID)", index: 2, statement: statement)
                    try bind(record.requestID.uuidString, index: 3, statement: statement)
                    try bind(record.canonicalDigest, index: 4, statement: statement)
                    let result = data.withUnsafeBytes { bytes in
                        sqlite3_bind_blob(statement, 5, bytes.baseAddress, Int32(bytes.count), transientDestructor)
                    }
                    guard result == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw HelperFailure.persistenceFailure }
                    try execute(db, "COMMIT")
                } catch {
                    try? execute(db, "ROLLBACK")
                    throw error
                }
            }
        }
    }

    public func load() async throws -> [JournalRecord] {
        try await perform {
            try withDatabase(path: self.path) { db in
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, "SELECT record FROM operations ORDER BY rowid LIMIT 4097", -1, &statement, nil) == SQLITE_OK,
                      let statement else { throw HelperFailure.persistenceFailure }
                defer { sqlite3_finalize(statement) }
                var records: [JournalRecord] = []
                while true {
                    let result = sqlite3_step(statement)
                    if result == SQLITE_DONE { break }
                    guard result == SQLITE_ROW, records.count < 4096 else { throw HelperFailure.persistenceFailure }
                    let count = Int(sqlite3_column_bytes(statement, 0))
                    guard count > 0, count <= 262_144, let bytes = sqlite3_column_blob(statement, 0) else {
                        throw HelperFailure.persistenceFailure
                    }
                    records.append(try JSONDecoder().decode(JournalRecord.self, from: Data(bytes: bytes, count: count)))
                }
                return records
            }
        }
    }

    public func saveBootFlash(_ record: BootFlashRecord) async throws {
        try await saveBounded(record, key: record.status.id.uuidString, table: "boot_flashes")
    }

    public func loadBootFlashes() async throws -> [BootFlashRecord] {
        try await loadBounded(BootFlashRecord.self, table: "boot_flashes", limit: 1024)
    }

    public func saveExistingMount(_ record: ExistingMountRecord) async throws {
        try await saveBounded(record, key: record.operationID.uuidString, table: "existing_mounts")
    }

    public func loadExistingMounts() async throws -> [ExistingMountRecord] {
        try await loadBounded(ExistingMountRecord.self, table: "existing_mounts", limit: 4096)
    }

    public func saveAutomaticMountPolicy(_ policy: SavedAutomaticMountPolicy) async throws {
        try await saveBounded(policy, key: String(policy.userID), table: "automatic_mount_policies", maximumBytes: 262_144)
    }

    public func loadAutomaticMountPolicies() async throws -> [SavedAutomaticMountPolicy] {
        try await loadBounded(SavedAutomaticMountPolicy.self, table: "automatic_mount_policies", limit: 64, maximumBytes: 262_144)
    }

    /// Table identifiers are private constants from the four typed methods above, never request input.
    private func saveBounded<T: Encodable & Sendable>(_ record: T, key: String, table: String, maximumBytes: Int = 65_536) async throws {
        let data = try JSONEncoder().encode(record)
        guard data.count <= maximumBytes else { throw HelperFailure.persistenceFailure }
        try await perform {
            try withDatabase(path: self.path) { db in
                try execute(db, "BEGIN IMMEDIATE")
                do {
                    var statement: OpaquePointer?
                    guard sqlite3_prepare_v2(db, "INSERT INTO \(table)(id, record) VALUES(?, ?) ON CONFLICT(id) DO UPDATE SET record=excluded.record",
                        -1, &statement, nil) == SQLITE_OK, let statement else { throw HelperFailure.persistenceFailure }
                    defer { sqlite3_finalize(statement) }
                    try bind(key, index: 1, statement: statement)
                    let result = data.withUnsafeBytes {
                        sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transientDestructor)
                    }
                    guard result == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw HelperFailure.persistenceFailure }
                    try execute(db, "COMMIT")
                } catch { try? execute(db, "ROLLBACK"); throw error }
            }
        }
    }

    private func loadBounded<T: Decodable & Sendable>(_ type: T.Type, table: String, limit: Int, maximumBytes: Int = 65_536) async throws -> [T] {
        try await perform {
            try withDatabase(path: self.path) { db in
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, "SELECT record FROM \(table) ORDER BY rowid LIMIT \(limit + 1)", -1,
                    &statement, nil) == SQLITE_OK, let statement else { throw HelperFailure.persistenceFailure }
                defer { sqlite3_finalize(statement) }
                var result: [T] = []
                while true {
                    let step = sqlite3_step(statement)
                    if step == SQLITE_DONE { return result }
                    let count = Int(sqlite3_column_bytes(statement, 0))
                    guard step == SQLITE_ROW, result.count < limit, count > 0, count <= maximumBytes,
                          let bytes = sqlite3_column_blob(statement, 0) else { throw HelperFailure.persistenceFailure }
                    result.append(try JSONDecoder().decode(type, from: Data(bytes: bytes, count: count)))
                }
            }
        }
    }

    private func perform<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try body()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
}

private var transientDestructor: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

private func bind(_ value: String, index: Int32, statement: OpaquePointer) throws {
    guard sqlite3_bind_text(statement, index, value, -1, transientDestructor) == SQLITE_OK else {
        throw HelperFailure.persistenceFailure
    }
}

private func execute(_ database: OpaquePointer, _ sql: String) throws {
    guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw HelperFailure.persistenceFailure }
}

private func withDatabase<T>(path: String, _ body: (OpaquePointer) throws -> T) throws -> T {
    var database: OpaquePointer?
    guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
          let database else {
        if let database { sqlite3_close(database) }
        throw HelperFailure.persistenceFailure
    }
    defer { sqlite3_close(database) }
    sqlite3_busy_timeout(database, 2000)
    try execute(database, "PRAGMA synchronous=FULL")
    try execute(database, "PRAGMA fullfsync=ON")
    return try body(database)
}

private func initializeDatabase(path: String) throws {
    let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw HelperFailure.persistenceFailure }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
          info.st_mode & 0o077 == 0, info.st_nlink == 1 else { throw HelperFailure.persistenceFailure }
    try withDatabase(path: path) { db in
        try execute(db, "PRAGMA journal_mode=DELETE")
        try execute(db, "CREATE TABLE IF NOT EXISTS operations(id TEXT PRIMARY KEY, principal TEXT NOT NULL, request_id TEXT NOT NULL, digest TEXT NOT NULL, record BLOB NOT NULL, UNIQUE(principal, request_id))")
        try execute(db, "CREATE TABLE IF NOT EXISTS boot_flashes(id TEXT PRIMARY KEY, record BLOB NOT NULL)")
        try execute(db, "CREATE TABLE IF NOT EXISTS existing_mounts(id TEXT PRIMARY KEY, record BLOB NOT NULL)")
        try execute(db, "CREATE TABLE IF NOT EXISTS automatic_mount_policies(id TEXT PRIMARY KEY, record BLOB NOT NULL)")
        var version: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &version, nil) == SQLITE_OK, let version else {
            throw HelperFailure.persistenceFailure
        }
        defer { sqlite3_finalize(version) }
        guard sqlite3_step(version) == SQLITE_ROW, [0, 1].contains(sqlite3_column_int(version, 0)) else {
            throw HelperFailure.persistenceFailure
        }
        try execute(db, "PRAGMA user_version=1")
    }
}

private func prepareProtectedJournalDirectory() throws {
    var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw HelperFailure.persistenceFailure }
    defer { close(descriptor) }
    for component in ["Library", "Application Support", "MacNTFS", "Journal"] {
        if component == "MacNTFS" || component == "Journal" {
            guard mkdirat(descriptor, component, 0o700) == 0 || errno == EEXIST else { throw HelperFailure.persistenceFailure }
        }
        let next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard next >= 0 else { throw HelperFailure.persistenceFailure }
        var info = stat()
        guard fstat(next, &info) == 0, info.st_uid == 0, info.st_mode & 0o022 == 0 else {
            close(next); throw HelperFailure.persistenceFailure
        }
        close(descriptor); descriptor = next
    }
}
