import Darwin
import Foundation
import IOKit
import DiskDomain
import OperationContracts

/// A local recovery pointer, never authorization to repeat a disk operation.
struct SavedHelperOperation: Codable, Sendable, Identifiable {
    let plan: PreparedOperation
    let target: DiskSnapshot?
    let affected: [DiskSnapshot]
    let commitRequestID: UUID
    var status: HelperOperationStatus?
    var rejectedBeforeAdmission: HelperFailure? = nil
    var id: UUID { plan.id }
}

enum HelperMountObservation {
    private static let queue = DispatchQueue(label: "TernDrive.MountObservation", qos: .utility)

    /// A journaled mount is history. Finder navigation additionally requires an OS observation.
    static func isCurrent(_ mount: MountIdentity) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let sameMedia = mount.disk.registryEntryID == nil || mediaIsCurrent(mount.disk)
                continuation.resume(returning: sameMedia && observeMount(mount))
            }
        }
    }

    static func isCurrentFreshNTFS(_ mount: MountIdentity, physicalDisk: DiskIdentity) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: mount.disk.helperEpoch == physicalDisk.helperEpoch &&
                    mediaIsCurrent(physicalDisk) && mediaIsCurrent(mount.disk) &&
                    observeMount(mount, filesystem: "macfuse"))
            }
        }
    }

    static func isCurrentExisting(_ mount: MountIdentity) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: mediaIsCurrent(mount.disk) && observeMount(mount, filesystem: "macfuse"))
            }
        }
    }

    private static func observeMount(_ mount: MountIdentity, filesystem: String? = nil) -> Bool {
        var pointer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&pointer, MNT_NOWAIT)
        guard let pointer else { return false }
        defer { free(pointer) }
        guard count > 0, count <= 4096 else { return false }
        var rows: [FinderMountRow] = []
        for entry in UnsafeBufferPointer(start: pointer, count: Int(count)) {
            guard let path = withUnsafeBytes(of: entry.f_mntonname, { FinderMountRow.field($0) }),
                  path == mount.mountPath else { continue }
            rows.append(FinderMountRow(path: path,
                filesystemID: "\(entry.f_fsid.val.0):\(entry.f_fsid.val.1)", owner: entry.f_owner,
                access: entry.f_flags & UInt32(MNT_RDONLY) == 0 ? .readWrite : .readOnly,
                type: withUnsafeBytes(of: entry.f_fstypename) { FinderMountRow.field($0) },
                source: withUnsafeBytes(of: entry.f_mntfromname) { FinderMountRow.field($0) }))
        }
        return FinderMountRow.confirms(mount, filesystem: filesystem, in: rows)
    }

    private static func mediaIsCurrent(_ identity: DiskIdentity) -> Bool {
        guard let expected = identity.registryEntryID,
              let matching = IOBSDNameMatching(kIOMainPortDefault, 0, identity.bsdName) else { return false }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(iterator) }
        let first = IOIteratorNext(iterator), second = IOIteratorNext(iterator)
        defer {
            if first != 0 { IOObjectRelease(first) }
            if second != 0 { IOObjectRelease(second) }
        }
        guard first != 0, second == 0, IOObjectConformsTo(first, "IOMedia") != 0 else { return false }
        var observed: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(first, &observed) == KERN_SUCCESS && observed == expected
    }
}

enum OperationReceiptStore {
    private static let queue = DispatchQueue(label: "TernDrive.OperationReceipts", qos: .utility)
    private static let maximumBytes = 256 * 1024

    static func save(_ receipt: SavedHelperOperation, createOnly: Bool = false) async throws {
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

    static func load() async throws -> [SavedHelperOperation] {
        try await perform {
            let directory = try openDirectory()
            defer { close(directory) }
            let names = try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
                .filter { $0.hasSuffix(".json") }.sorted()
            guard names.count <= 256 else { throw HelperFailure.limitExceeded }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .deferredToDate
            var receipts = try names.map { name -> SavedHelperOperation in
                guard UUID(uuidString: String(name.dropLast(5))) != nil else { throw HelperFailure.persistenceFailure }
                let receipt = try decoder.decode(SavedHelperOperation.self, from: read(directory: directory, name: name))
                guard receipt.id.uuidString + ".json" == name else { throw HelperFailure.planMismatch }
                return receipt
            }
            // Import the earlier explicitly authorized workflow without copying its credentials
            // (none were persisted). The helper must authenticate every imported status.
            let legacyURL = FileManager.default.temporaryDirectory.appending(path: "TernDrive-lexar-operation.json")
            let legacyFD = open(legacyURL.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            if legacyFD >= 0 {
                defer { close(legacyFD) }
                struct Legacy: Decodable {
                    let preparedPlan: PreparedOperation?
                    let operation: HelperOperationStatus?
                    let commitRequestID: UUID?
                }
                let old = try decoder.decode(Legacy.self, from: read(descriptor: legacyFD))
                if let plan = old.preparedPlan, let request = old.commitRequestID,
                   !receipts.contains(where: { $0.id == plan.id }) {
                    receipts.append(SavedHelperOperation(plan: plan, target: nil, affected: [],
                                                        commitRequestID: request, status: old.operation))
                }
            } else if errno != ENOENT {
                throw HelperFailure.persistenceFailure
            }
            return receipts.sorted { $0.plan.createdAt > $1.plan.createdAt }
        }
    }

    private static var directoryURL: URL {
        URL.applicationSupportDirectory.appending(path: "TernDrive/Operations", directoryHint: .isDirectory)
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
