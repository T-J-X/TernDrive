import BitLockerAccess
import Darwin
import DiskDomain
import Foundation
import OperationContracts

/// Durable ownership only. Credential frames and authorization bearer forms have no field here.
public struct BitLockerRecord: Codable, Sendable {
    public let operationID: UUID
    public let requestID: UUID
    public let principal: HelperPrincipal
    public let target: DiskIdentity
    public let bootSessionID: UUID?
    public var phase: BitLockerAccessStatus.Phase = .preparing
    public var resourcesMayExist = false
    public var mount: MountIdentity?
    public var failure: BitLockerAccessError?

    public var status: BitLockerAccessStatus {
        .init(operationID: operationID, requestID: requestID, target: target,
              phase: phase, mount: mount, failure: failure)
    }
}

public protocol BitLockerJournaling: Sendable {
    func save(_ record: BitLockerRecord) async throws
    func load() async throws -> [BitLockerRecord]
}

/// Small atomic records in the fixed protected journal namespace; I/O runs on a dedicated queue.
public final class BitLockerJournal: BitLockerJournaling, Sendable {
    private let queue = DispatchQueue(label: "personal.macntfs.bitlocker-journal", qos: .utility)
    private let directory: String
    private let owner: UInt32
    private init(directory: String, owner: UInt32) { self.directory = directory; self.owner = owner }

    public static func production() async throws -> BitLockerJournal {
        guard geteuid() == 0 else { throw HelperFailure.persistenceFailure }
        let value = BitLockerJournal(directory: "/Library/Application Support/MacNTFS/Journal/BitLocker", owner: 0)
        try await value.perform {
            var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { throw HelperFailure.persistenceFailure }
            defer { close(descriptor) }
            for component in ["Library", "Application Support", "MacNTFS", "Journal", "BitLocker"] {
                if ["MacNTFS", "Journal", "BitLocker"].contains(component) {
                    guard mkdirat(descriptor, component, 0o700) == 0 || errno == EEXIST else { throw HelperFailure.persistenceFailure }
                }
                let next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw HelperFailure.persistenceFailure }
                do { try validateDirectory(next, owner: 0) }
                catch { close(next); throw error }
                close(descriptor); descriptor = next
            }
        }
        return value
    }

    static func fixture(directory: URL) throws -> BitLockerJournal {
        guard let resolved = realpath(directory.path, nil) else { throw HelperFailure.persistenceFailure }
        defer { free(resolved) }
        return BitLockerJournal(directory: String(cString: resolved), owner: getuid())
    }

    public func save(_ record: BitLockerRecord) async throws {
        let data = try JSONEncoder().encode(record)
        guard data.count <= 16_384 else { throw HelperFailure.persistenceFailure }
        try await perform {
            let parent = try self.openDirectory()
            defer { close(parent) }
            let temporary = UUID().uuidString + ".tmp"
            let name = record.operationID.uuidString + ".json"
            let descriptor = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw HelperFailure.persistenceFailure }
            defer { close(descriptor) }
            let written = data.withUnsafeBytes { bytes -> Bool in
                var count = 0
                while count < bytes.count {
                    let next = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: count), bytes.count - count)
                    if next < 0, errno == EINTR { continue }
                    guard next > 0 else { return false }
                    count += next
                }
                return true
            }
            guard written, fsync(descriptor) == 0, renameat(parent, temporary, parent, name) == 0,
                  fsync(parent) == 0 else { throw HelperFailure.persistenceFailure }
        }
    }

    public func load() async throws -> [BitLockerRecord] {
        try await perform {
            let parent = try self.openDirectory()
            defer { close(parent) }
            let names = try FileManager.default.contentsOfDirectory(atPath: self.directory)
            guard names.count <= 2048 else { throw HelperFailure.persistenceFailure }
            var result: [BitLockerRecord] = []
            for name in names {
                let parts = name.split(separator: ".", omittingEmptySubsequences: false)
                guard parts.count == 2, let id = UUID(uuidString: String(parts[0])),
                      parts[1] == "json" || parts[1] == "tmp" else { throw HelperFailure.persistenceFailure }
                // An uncommitted temporary record cannot authorize a worker and is preserved for diagnosis.
                if parts[1] == "tmp" { continue }
                let descriptor = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard descriptor >= 0 else { throw HelperFailure.persistenceFailure }
                defer { close(descriptor) }
                var info = stat()
                guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_uid == self.owner, info.st_nlink == 1, info.st_mode & 0o077 == 0,
                      (1...16_384).contains(info.st_size) else { throw HelperFailure.persistenceFailure }
                var data = Data(count: Int(info.st_size))
                let read = data.withUnsafeMutableBytes { bytes -> Bool in
                    var count = 0
                    while count < bytes.count {
                        let next = Darwin.read(descriptor, bytes.baseAddress!.advanced(by: count), bytes.count - count)
                        if next < 0, errno == EINTR { continue }
                        guard next > 0 else { return false }
                        count += next
                    }
                    return true
                }
                guard read else { throw HelperFailure.persistenceFailure }
                let record = try JSONDecoder().decode(BitLockerRecord.self, from: data)
                guard record.operationID == id, result.count < 1024 else { throw HelperFailure.persistenceFailure }
                result.append(record)
            }
            return result
        }
    }

    private func openDirectory() throws -> Int32 {
        let descriptor = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw HelperFailure.persistenceFailure }
        do { try Self.validateDirectory(descriptor, owner: owner) }
        catch { close(descriptor); throw error }
        return descriptor
    }

    private static func validateDirectory(_ descriptor: Int32, owner: UInt32) throws {
        var info = stat()
        guard let security = filesec_init() else { throw HelperFailure.persistenceFailure }
        defer { filesec_free(security) }
        guard fstatx_np(descriptor, &info, security) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == owner, info.st_mode & 0o022 == 0 else { throw HelperFailure.persistenceFailure }
        var hasACL: Int32 = 0
        guard filesec_query_property(security, FILESEC_ACL, &hasACL) == 0 else { throw HelperFailure.persistenceFailure }
        if hasACL != 0 {
            var acl: acl_t?
            guard filesec_get_property(security, FILESEC_ACL, &acl) == 0, let acl else { throw HelperFailure.persistenceFailure }
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            var entry: acl_entry_t?
            var index = Int32(ACL_FIRST_ENTRY.rawValue)
            for _ in 0..<128 {
                errno = 0
                let next = acl_get_entry(acl, index, &entry)
                if next == -1, errno == EINVAL { return }
                var tag = ACL_UNDEFINED_TAG
                guard next == 0, let entry, acl_get_tag_type(entry, &tag) == 0,
                      tag == ACL_EXTENDED_DENY else { throw HelperFailure.persistenceFailure }
                index = Int32(ACL_NEXT_ENTRY.rawValue)
            }
            throw HelperFailure.persistenceFailure
        }
    }

    private func perform<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: body)) }
        }
    }
}
