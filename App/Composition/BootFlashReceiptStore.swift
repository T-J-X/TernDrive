import BootMediaKit
import Darwin
import Foundation
import DiskDomain
import OperationContracts

/// A recovery pointer only. It contains no authorization bearer and never grants replay permission.
struct SavedBootFlash: Codable, Sendable, Identifiable {
    let requestID: UUID
    let planID: UUID
    let digest: String
    let target: DiskIdentity
    let displayName: String
    let createdAt: Date
    var status: BootFlashStatus?
    var refused: HelperFailure?
    var cleanupReceipt: BootImageCleanupReceipt?
    var id: UUID { requestID }
}

enum BootFlashReceiptStore {
    private static let queue = DispatchQueue(label: "TernDrive.BootFlashReceipts", qos: .utility)
    private static let maximumBytes = 256 * 1024

    static func save(_ receipt: SavedBootFlash, createOnly: Bool = false) async throws {
        try await perform {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            // Preserve subsecond plan dates used by the canonical helper digest.
            encoder.dateEncodingStrategy = .deferredToDate
            let bytes = try encoder.encode(receipt)
            guard bytes.count <= maximumBytes else { throw HelperFailure.limitExceeded }
            let directory = try openDirectory()
            defer { close(directory) }
            let name = receipt.id.uuidString + ".json"
            if createOnly {
                try write(bytes, directory: directory, name: name)
            } else {
                let temporary = UUID().uuidString + ".pending"
                try write(bytes, directory: directory, name: temporary)
                guard renameat(directory, temporary, directory, name) == 0 else {
                    unlinkat(directory, temporary, 0)
                    throw HelperFailure.persistenceFailure
                }
            }
            guard fsync(directory) == 0 else { throw HelperFailure.persistenceFailure }
        }
    }

    static func load() async throws -> [SavedBootFlash] {
        try await perform {
            let directory = try openDirectory()
            defer { close(directory) }
            let names = try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
                .filter { $0.hasSuffix(".json") }.sorted()
            guard names.count <= 256 else { throw HelperFailure.limitExceeded }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .deferredToDate
            let receipts = try names.map { name -> SavedBootFlash in
                guard UUID(uuidString: String(name.dropLast(5))) != nil else { throw HelperFailure.persistenceFailure }
                let receipt = try decoder.decode(SavedBootFlash.self, from: read(directory: directory, name: name))
                guard receipt.id.uuidString + ".json" == name else { throw HelperFailure.planMismatch }
                return receipt
            }
            return receipts.sorted { $0.createdAt > $1.createdAt }
        }
    }

    private static var directoryURL: URL {
        URL.applicationSupportDirectory.appending(path: "TernDrive/BootFlashes", directoryHint: .isDirectory)
    }

    private static func openDirectory() throws -> Int32 {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let descriptor = open(directoryURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw HelperFailure.persistenceFailure }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else {
            close(descriptor)
            throw HelperFailure.persistenceFailure
        }
        return descriptor
    }

    private static func write(_ bytes: Data, directory: Int32, name: String) throws {
        let descriptor = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw HelperFailure.persistenceFailure }
        defer { close(descriptor) }
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw HelperFailure.persistenceFailure }
                offset += count
            }
        }
        guard fsync(descriptor) == 0 else { throw HelperFailure.persistenceFailure }
    }

    private static func read(directory: Int32, name: String) throws -> Data {
        let descriptor = openat(directory, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw HelperFailure.persistenceFailure }
        defer { close(descriptor) }
        return try read(descriptor: descriptor)
    }

    private static func read(descriptor: Int32) throws -> Data {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0, info.st_size <= Int64(maximumBytes) else {
            throw HelperFailure.persistenceFailure
        }
        var data = Data(count: Int(info.st_size))
        try data.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.read(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw HelperFailure.persistenceFailure }
                offset += count
            }
        }
        return data
    }

    private static func perform<Value: Sendable>(_ action: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: action)) }
        }
    }
}
