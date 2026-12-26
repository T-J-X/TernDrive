import Darwin
import DiskDomain
import Foundation

struct RecoveryFileStamp: Sendable, Equatable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int
    init(_ value: stat) {
        device = value.st_dev; inode = value.st_ino; size = value.st_size
        modifiedSeconds = value.st_mtimespec.tv_sec; modifiedNanoseconds = value.st_mtimespec.tv_nsec
        changedSeconds = value.st_ctimespec.tv_sec; changedNanoseconds = value.st_ctimespec.tv_nsec
    }
}

enum RecoveryFS {
    static func info(_ fd: Int32) throws -> stat {
        var value = stat(); guard fstat(fd, &value) == 0 else { throw RecoveryFailure.io(errno) }; return value
    }
    static func filesystem(_ fd: Int32) throws -> statfs {
        var value = statfs(); guard fstatfs(fd, &value) == 0 else { throw RecoveryFailure.io(errno) }; return value
    }
    static func filesystemID(_ value: statfs) -> String { "\(value.f_fsid.val.0):\(value.f_fsid.val.1)" }
    static func type(_ value: statfs) -> String {
        var name = value.f_fstypename
        return withUnsafeBytes(of: &name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }
    static func mountPath(_ value: statfs) -> String {
        var name = value.f_mntonname
        return withUnsafeBytes(of: &name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }
    static func directory(_ url: URL) throws -> Int32 {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.split(separator: "/").contains("..") else { throw RecoveryFailure.invalidPath }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RecoveryFailure.io(errno) }
        do {
            for part in url.path.split(separator: "/") where part != "." {
                let next = openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw RecoveryFailure.invalidPath }
                close(fd); fd = next
            }
            return fd
        } catch { close(fd); throw error }
    }
    static func source(_ url: URL) throws -> Int32 {
        let parent = try directory(url.deletingLastPathComponent()); defer { close(parent) }
        let fd = openat(parent, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw RecoveryFailure.sourceUnsupported }
        do {
            let metadata = try info(fd)
            guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size >= RecoveryLimits.minimumImageBytes,
                  metadata.st_size <= RecoveryLimits.maximumImageBytes else { throw RecoveryFailure.sourceUnsupported }
            var first = [UInt8](repeating: 0, count: 512), last = first
            guard pread(fd, &first, first.count, 0) == first.count,
                  pread(fd, &last, last.count, metadata.st_size - 512) == last.count else { throw RecoveryFailure.sourceUnsupported }
            let prefixes: [[UInt8]] = [Array("EVF".utf8), Array("LVF".utf8), [0x51, 0x46, 0x49, 0xfb], Array("KDMV".utf8), Array("vhdxfile".utf8), Array("DOSEMU".utf8)]
            guard !prefixes.contains(where: { first.starts(with: $0) }), !last.starts(with: Array("koly".utf8)),
                  !last.starts(with: Array("conectix".utf8)) else { throw RecoveryFailure.sourceUnsupported }
            return fd
        } catch { close(fd); throw error }
    }
    static func validateDestination(_ descriptor: Int32, mount: MountIdentity) throws -> statfs {
        guard mount.accessMode == .readWrite else { throw RecoveryFailure.readOnlyDestination }
        let current = try filesystem(descriptor)
        guard filesystemID(current) == mount.filesystemID, mountPath(current) == mount.mountPath else { throw RecoveryFailure.destinationChanged }
        guard current.f_flags & UInt32(MNT_RDONLY) == 0 else { throw RecoveryFailure.readOnlyDestination }
        guard ["apfs", "hfs"].contains(type(current)) else { throw RecoveryFailure.unsupportedDestination }
        let mountRoot = try directory(URL(fileURLWithPath: mount.mountPath)); defer { close(mountRoot) }
        guard filesystemID(try filesystem(mountRoot)) == mount.filesystemID else { throw RecoveryFailure.destinationChanged }
        return current
    }
    static func eachName(_ descriptor: Int32, _ body: (String) throws -> Void) throws {
        let fd = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RecoveryFailure.io(errno) }
        guard let directory = fdopendir(fd) else { close(fd); throw RecoveryFailure.io(errno) }
        defer { closedir(directory) }
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                guard errno == 0 else { throw RecoveryFailure.io(errno) }
                break
            }
            var bytes = entry.pointee.d_name
            let name = withUnsafeBytes(of: &bytes) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
            if name != ".", name != ".." { try body(name) }
        }
    }
    static func countCandidates(_ root: Int32) throws -> (files: Int, bytes: UInt64) {
        var files = 0, bytes: UInt64 = 0, directories = 0
        try eachName(root) { name in
            guard name.hasPrefix("recovered.") else { return }
            directories += 1; guard directories <= 1024 else { throw RecoveryFailure.outputLimit }
            let directory = openat(root, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directory >= 0 else { throw RecoveryFailure.destinationChanged }; defer { close(directory) }
            try eachName(directory) { name in
                var metadata = stat()
                guard fstatat(directory, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
                      metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1, metadata.st_uid == getuid(), metadata.st_size >= 0 else {
                    throw RecoveryFailure.destinationChanged
                }
                files += 1; guard files <= RecoveryLimits.maximumCandidateFiles else { throw RecoveryFailure.outputLimit }
                bytes += UInt64(metadata.st_size)
            }
        }
        return (files, bytes)
    }
}
