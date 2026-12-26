import CryptoKit
import Darwin
import Foundation

enum ProofFailure: Error {
    case refused(String)
    case system(String, Int32)
    case retained(String, String)
    case removedBeforeSettlement(String, String)
}

func requireProof(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw ProofFailure.refused(message) }
}

enum ProofIO {
    static let queue = DispatchQueue(label: "TernDrive.Performance.PrivateFixtureIO", qos: .utility)

    static func perform<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }
}

struct FixtureIdentity: Codable, Sendable, Equatable {
    let device: Int32
    let inode: UInt64
    let kind: UInt16
    let user: UInt32
    let permissions: UInt16

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        kind = info.st_mode & UInt16(S_IFMT)
        user = info.st_uid
        permissions = info.st_mode & 0o777
    }
}

struct FilesystemFacts: Codable, Sendable, Equatable {
    let type: String
    let filesystemID: String
    let mountPath: String
    let owner: UInt32
    let flags: UInt32
}

struct FileProof: Codable, Sendable {
    let name: String
    let bytes: Int64
    let allocatedBytes: Int64
    let sha256: String
    let identity: FixtureIdentity
}

struct CleanupEntry: Sendable {
    let directory: String
    let name: String
    let identity: FixtureIdentity
}

struct PreparedCorpus: Sendable {
    let files: [FileProof]
    let allocationAvailableBytes: UInt64
}

struct PrivateFixture: Sendable {
    static let repository = "/Users/terry/Documents/ChatGPT/Mac NTFS"
    static let headroomBytes: UInt64 = 5 * 1_024 * 1_024 * 1_024
    static let buildReserveBytes: UInt64 = 512 * 1_024 * 1_024
    static let plannedFixtureBytes: UInt64 = 2 * (3 * 64 * 4_096 + 3 * 16_777_216) + 4 * 1_048_576
    let name: String
    let url: URL
    let parent: Int32
    let root: Int32
    let identity: FixtureIdentity
    let parentIdentity: FixtureIdentity
    let directories: [String: FixtureIdentity]
    let filesystem: FilesystemFacts
    let allocationAvailableBytes: UInt64
    let mode: ProofMode
    let allocationFootprintBytes: UInt64
    let retainedEvidenceBytes: UInt64

    static func validateUser(real: UInt32, effective: UInt32) throws {
        try requireProof(real != 0 && real == effective, "non-root equal real/effective UID required")
    }

    static func validateSpace(_ available: UInt64, footprint: UInt64 = plannedFixtureBytes, retained: UInt64 = 0) throws {
        let required = (headroomBytes + buildReserveBytes + footprint).addingReportingOverflow(retained)
        try requireProof(!required.overflow && available >= required.partialValue,
                         "complete planned footprint plus at least5GiB headroom unavailable")
    }

    static func info(_ descriptor: Int32) throws -> stat {
        var value = stat()
        guard fstat(descriptor, &value) == 0 else { throw ProofFailure.system("fstat", errno) }
        return value
    }

    static func entry(_ descriptor: Int32, _ name: String) throws -> stat {
        try requireProof(!name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0"), "invalid private component")
        var value = stat()
        guard fstatat(descriptor, name, &value, AT_SYMLINK_NOFOLLOW) == 0 else { throw ProofFailure.system("fstatat", errno) }
        return value
    }

    static func directory(_ path: String) throws -> Int32 {
        try requireProof(path.hasPrefix("/") && !path.split(separator: "/").contains(".."), "absolute canonical private path required")
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw ProofFailure.system("open root", errno) }
        do {
            for component in path.split(separator: "/") {
                try requireProof(component != ".", "noncanonical private path")
                let next = openat(descriptor, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw ProofFailure.system("nofollow directory", errno) }
                close(descriptor)
                descriptor = next
            }
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    static func filesystemInfo(_ descriptor: Int32) throws -> statfs {
        var value = statfs()
        guard fstatfs(descriptor, &value) == 0 else { throw ProofFailure.system("fstatfs", errno) }
        return value
    }

    static func facts(_ info: statfs) -> FilesystemFacts {
        var type = info.f_fstypename
        var mount = info.f_mntonname
        return .init(type: withUnsafeBytes(of: &type) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) },
                     filesystemID: "\(info.f_fsid.val.0):\(info.f_fsid.val.1)",
                     mountPath: withUnsafeBytes(of: &mount) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) },
                     owner: info.f_owner, flags: info.f_flags)
    }

    static func create(mode: ProofMode, count: Int, bytes: Int, retainedEvidenceBytes: UInt64) throws -> PrivateFixture {
        try validateUser(real: getuid(), effective: geteuid())
        let footprint = try mode.footprint(count: count, bytes: bytes)
        let parentPath = repository + "/.build"
        guard let resolved = realpath(parentPath, nil) else { throw ProofFailure.system("realpath private parent", errno) }
        let canonical = String(cString: resolved)
        free(resolved)
        try requireProof(canonical == parentPath, "fixture parent must be canonical without symlinks")
        let parent = try directory(parentPath)
        var root: Int32 = -1
        let name = "polish-perf-core-a-owned-" + UUID().uuidString
        let url = URL(fileURLWithPath: parentPath).appendingPathComponent(name)
        var created = false
        do {
            let parentInfo = try info(parent)
            try requireProof(parentInfo.st_uid == getuid(), "private fixture parent owner changed")
            let observed = try filesystemInfo(parent)
            let filesystem = facts(observed)
            try requireProof(filesystem.type == "apfs" && observed.f_flags & UInt32(MNT_RDONLY) == 0, "writable native APFS only")
            let available = observed.f_bavail.multipliedReportingOverflow(by: UInt64(observed.f_bsize))
            try requireProof(!available.overflow, "filesystem capacity overflow")
            try validateSpace(available.partialValue, footprint: footprint, retained: retainedEvidenceBytes)
            guard mkdirat(parent, name, 0o700) == 0 else { throw ProofFailure.system("exclusive private mkdir", errno) }
            created = true
            root = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard root >= 0 else { throw ProofFailure.system("private root open", errno) }
            let rootIdentity = FixtureIdentity(try info(root))
            try requireProof(rootIdentity.user == getuid() && rootIdentity.permissions == 0o700
                             && rootIdentity == FixtureIdentity(try entry(parent, name)), "new root identity/mode mismatch")
            var directories: [String: FixtureIdentity] = [:]
            for child in ["source", "destination", "receipts"] {
                guard mkdirat(root, child, 0o700) == 0 else { throw ProofFailure.system("private child mkdir", errno) }
                directories[child] = FixtureIdentity(try entry(root, child))
            }
            return .init(name: name, url: url, parent: parent, root: root, identity: rootIdentity,
                         parentIdentity: FixtureIdentity(parentInfo), directories: directories,
                         filesystem: filesystem, allocationAvailableBytes: available.partialValue,
                         mode: mode, allocationFootprintBytes: footprint, retainedEvidenceBytes: retainedEvidenceBytes)
        } catch {
            if root >= 0 { close(root) }
            close(parent)
            if created { throw ProofFailure.retained(url.path, String(describing: error)) }
            throw error
        }
    }

    func validate() throws {
        try Self.validateUser(real: getuid(), effective: geteuid())
        let reopenedParent = try Self.directory(Self.repository + "/.build")
        defer { close(reopenedParent) }
        try requireProof(FixtureIdentity(try Self.info(reopenedParent)) == parentIdentity
                         && FixtureIdentity(try Self.info(parent)) == parentIdentity
                         && FixtureIdentity(try Self.entry(parent, name)) == identity
                         && FixtureIdentity(try Self.info(root)) == identity, "private root or ancestor replaced")
        try requireProof(Self.facts(try Self.filesystemInfo(root)) == filesystem, "private APFS identity changed")
    }

    func child(_ name: String) throws -> Int32 {
        try validate()
        guard let expected = directories[name] else { throw ProofFailure.refused("unowned child directory") }
        try requireProof(FixtureIdentity(try Self.entry(root, name)) == expected, "private child replaced")
        let descriptor = openat(root, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw ProofFailure.system("private child open", errno) }
        do {
            try requireProof(FixtureIdentity(try Self.info(descriptor)) == expected
                             && expected.user == getuid() && expected.permissions == 0o700, "private child identity/mode mismatch")
            return descriptor
        } catch { close(descriptor); throw error }
    }

    static func writeAll(_ descriptor: Int32, _ bytes: [UInt8]) throws {
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw ProofFailure.system("private corpus write", errno) }
                offset += written
            }
        }
    }

    func prepare(count: Int, bytes: Int) throws -> PreparedCorpus {
        _ = try mode.footprint(count: count, bytes: bytes)
        let source = try child("source")
        defer { close(source) }
        var files: [FileProof] = []
        for index in 0..<count {
            let name = String(format: "fixture-%03d.bin", index)
            let descriptor = openat(source, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw ProofFailure.system("exclusive corpus create", errno) }
            do {
                let block = (0..<min(65_536, bytes)).map { UInt8(truncatingIfNeeded: ($0 &* 73) ^ ($0 >> 7) ^ (index &* 19) ^ 0xA5) }
                var remaining = bytes
                while remaining > 0 {
                    try Self.writeAll(descriptor, Array(block.prefix(min(remaining, block.count))))
                    remaining -= min(remaining, block.count)
                }
                guard fsync(descriptor) == 0 else { throw ProofFailure.system("corpus fsync", errno) }
                close(descriptor)
            } catch { close(descriptor); throw error }
            let file = try Self.hash(source, name, mode: mode)
            try requireProof(file.bytes == bytes && file.allocatedBytes >= file.bytes, "corpus size/non-sparse proof failed")
            files.append(file)
        }
        guard fsync(source) == 0 else { throw ProofFailure.system("source directory fsync", errno) }
        return .init(files: files, allocationAvailableBytes: allocationAvailableBytes)
    }

    static func validateRegular(_ value: stat, mode: ProofMode = .smallProof) throws {
        try requireProof(value.st_mode & UInt16(S_IFMT) == S_IFREG && value.st_uid == getuid()
                         && value.st_nlink == 1 && value.st_mode & 0o077 == 0
                         && value.st_size >= 0 && value.st_size <= mode.maximumFileBytes, "nonregular/unowned/linked/oversize private input")
    }

    static func openRegular(_ parent: Int32, _ name: String, mode: ProofMode = .smallProof,
                            beforeOpen: (() throws -> Void)? = nil) throws -> (Int32, stat) {
        let expected = try entry(parent, name)
        try validateRegular(expected, mode: mode)
        try beforeOpen?()
        let descriptor = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw ProofFailure.system("nonblocking nofollow regular open", errno) }
        do {
            let opened = try info(descriptor)
            try validateRegular(opened, mode: mode)
            try requireProof(FixtureIdentity(opened) == FixtureIdentity(expected)
                             && FixtureIdentity(try entry(parent, name)) == FixtureIdentity(expected), "opened input/path identity replaced")
            return (descriptor, opened)
        } catch { close(descriptor); throw error }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func hash(_ parent: Int32, _ name: String, mode: ProofMode = .smallProof,
                     beforeOpen: (() throws -> Void)? = nil) throws -> FileProof {
        let (descriptor, initial) = try openRegular(parent, name, mode: mode, beforeOpen: beforeOpen)
        defer { close(descriptor) }
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var total: Int64 = 0
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw ProofFailure.system("stream hash read", errno) }
            if count == 0 { break }
            total += Int64(count)
            try requireProof(total <= initial.st_size, "hash input grew")
            hash.update(data: Data(buffer.prefix(count)))
        }
        let final = try info(descriptor)
        try requireProof(FixtureIdentity(final) == FixtureIdentity(initial) && total == initial.st_size
                         && final.st_size == initial.st_size
                         && final.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec
                         && final.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec
                         && final.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec
                         && final.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec
                         && FixtureIdentity(try entry(parent, name)) == FixtureIdentity(initial), "hash source/path changed")
        return .init(name: name, bytes: total, allocatedBytes: initial.st_blocks * 512,
                     sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(), identity: FixtureIdentity(initial))
    }

    func preflight(_ prepared: PreparedCorpus) throws {
        let source = try child("source")
        defer { close(source) }
        let destination = try child("destination")
        defer { close(destination) }
        let receipts = try child("receipts")
        defer { close(receipts) }
        try requireProof(try Self.names(source, mode: mode) == Set(prepared.files.map(\.name))
                         && Self.names(destination, mode: mode).isEmpty && Self.names(receipts, mode: mode).isEmpty, "unexpected private corpus/output entries")
        for file in prepared.files {
            let current = try Self.hash(source, file.name, mode: mode)
            try requireProof(current.identity == file.identity && current.sha256 == file.sha256 && current.bytes == file.bytes,
                             "prepared source replaced or changed")
        }
    }

    static func names(_ descriptor: Int32, mode: ProofMode = .smallProof) throws -> Set<String> {
        let scan = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard scan >= 0 else { throw ProofFailure.system("private enumeration open", errno) }
        guard let directory = fdopendir(scan) else { close(scan); throw ProofFailure.system("fdopendir", errno) }
        defer { closedir(directory) }
        var names = Set<String>()
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                guard errno == 0 else { throw ProofFailure.system("readdir", errno) }
                return names
            }
            var raw = entry.pointee.d_name
            let count = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: &raw, { String(bytes: $0.prefix(count), encoding: .utf8) }) else {
                throw ProofFailure.refused("nonUTF8 private entry")
            }
            if name != "." && name != ".." { names.insert(name) }
            try requireProof(names.count <= mode.maximumInventoryEntries, "private inventory bound exceeded")
        }
    }

    func cleanup(_ entries: [CleanupEntry]) throws {
        try validate()
        try requireProof(try Self.names(root, mode: mode) == Set(directories.keys), "unowned root entry; preserve fixture")
        for name in directories.keys.sorted() {
            let descriptor = try child(name)
            defer { close(descriptor) }
            let expected = entries.filter { $0.directory == name }
            try requireProof(try Self.names(descriptor, mode: mode) == Set(expected.map(\.name)), "unowned cleanup entry; preserve fixture")
            for item in expected {
                try requireProof(FixtureIdentity(try Self.entry(descriptor, item.name)) == item.identity, "cleanup identity replaced; preserve fixture")
            }
        }
        for name in directories.keys.sorted() {
            let descriptor = try child(name)
            do {
                for item in entries where item.directory == name {
                    try validate()
                    try requireProof(FixtureIdentity(try Self.entry(descriptor, item.name)) == item.identity, "cleanup identity replaced; preserve remainder")
                    guard unlinkat(descriptor, item.name, 0) == 0 else { throw ProofFailure.system("owned file unlink", errno) }
                }
                try requireProof(try Self.names(descriptor, mode: mode).isEmpty, "cleanup directory not empty")
                try requireProof(FixtureIdentity(try Self.entry(root, name)) == directories[name], "cleanup directory replaced")
                guard unlinkat(root, name, AT_REMOVEDIR) == 0 else { throw ProofFailure.system("owned directory unlink", errno) }
                close(descriptor)
            } catch { close(descriptor); throw error }
        }
        try validate()
        try requireProof(try Self.names(root, mode: mode).isEmpty, "cleanup root not empty")
        guard unlinkat(parent, name, AT_REMOVEDIR) == 0 else { throw ProofFailure.system("owned root unlink", errno) }
        var absent = stat()
        try requireProof(fstatat(parent, name, &absent, AT_SYMLINK_NOFOLLOW) == -1 && errno == ENOENT, "owned root absence unconfirmed")
    }

    func closeHandles() { close(root); close(parent) }
}
