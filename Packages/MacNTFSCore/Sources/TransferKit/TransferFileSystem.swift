import Darwin
import Foundation

struct FileIdentity: Sendable, Equatable {
    let device: Int32
    let inode: UInt64
    let kind: UInt16

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        kind = info.st_mode & UInt16(S_IFMT)
    }
}

struct FilesystemIdentity: Sendable, Equatable {
    let first: Int32
    let second: Int32
    let type: String
    var discoveryID: String { "\(first):\(second)" }

    init(_ info: statfs) {
        first = info.f_fsid.val.0
        second = info.f_fsid.val.1
        type = withUnsafePointer(to: info.f_fstypename) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) {
                String(cString: $0)
            }
        }
    }
}

enum TransferFS {
    /// Reads the documented volume capability bitmap; unknown capability retains conservative scanning.
    static func caseSensitiveNames(_ descriptor: Int32) -> Bool? {
        volumeCapability(descriptor, index: Int(VOL_CAPABILITIES_FORMAT), mask: UInt32(VOL_CAP_FMT_CASE_SENSITIVE))
    }

    /// Without this advertised capability, XNU can mutate literal ._ siblings during creation/removal.
    static func nativeExtendedAttributes(_ descriptor: Int32) -> Bool? {
        volumeCapability(descriptor, index: Int(VOL_CAPABILITIES_INTERFACES), mask: UInt32(VOL_CAP_INT_EXTENDED_ATTR))
    }

    private static func volumeCapability(_ descriptor: Int32, index: Int, mask: UInt32) -> Bool? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = UInt32(ATTR_VOL_INFO) | UInt32(ATTR_VOL_CAPABILITIES)
        // uint32 length followed by vol_capabilities_attr_t's four capabilities and four valid words.
        var words = [UInt32](repeating: 0, count: 9)
        guard fgetattrlist(descriptor, &attributes, &words, words.count * MemoryLayout<UInt32>.size, 0) == 0,
              words[0] == 36,
              words[5 + index] & mask != 0 else { return nil }
        return words[1 + index] & mask != 0
    }

    static func mountPath(_ info: statfs) -> String {
        withUnsafePointer(to: info.f_mntonname) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
    }

    static func failure(_ operation: String) -> TransferFailure {
        errno == ENOSPC || errno == EDQUOT ? .noSpace : .io(operation: operation, code: errno)
    }

    static func info(_ descriptor: Int32) throws -> stat {
        var value = stat()
        guard fstat(descriptor, &value) == 0 else { throw failure("fstat") }
        return value
    }

    static func filesystem(_ descriptor: Int32) throws -> statfs {
        var value = statfs()
        guard fstatfs(descriptor, &value) == 0 else { throw failure("fstatfs") }
        return value
    }

    static func entry(_ parent: Int32, _ name: String) throws -> stat? {
        var value = stat()
        if fstatat(parent, name, &value, AT_SYMLINK_NOFOLLOW) == 0 { return value }
        if errno == ENOENT { return nil }
        throw failure("fstatat")
    }

    /// Every path component is opened relative to a directory handle with no-follow semantics.
    static func directory(_ url: URL) throws -> Int32 {
        guard url.isFileURL, url.path.hasPrefix("/") else { throw TransferFailure.invalidPath }
        let components = url.path.split(separator: "/")
        guard !components.contains("..") else { throw TransferFailure.invalidPath }
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw failure("open root") }
        do {
            for component in components where component != "." {
                let next = openat(descriptor, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw failure("open directory") }
                close(descriptor)
                descriptor = next
            }
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    static func eachName(_ descriptor: Int32, _ body: (String) throws -> Void) throws {
        // A new open-file description avoids sharing the original descriptor's readdir offset.
        let scan = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard scan >= 0 else { throw failure("open enumeration") }
        guard let directory = fdopendir(scan) else {
            close(scan)
            throw failure("fdopendir")
        }
        defer { closedir(directory) }
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                if errno != 0 { throw failure("readdir") }
                return
            }
            let count = Int(entry.pointee.d_namlen)
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: UInt8.self, capacity: count) { bytes in
                    String(bytes: UnsafeBufferPointer(start: bytes, count: count), encoding: .utf8)
                }
            }
            guard let name else { throw TransferFailure.invalidName }
            if name != ".", name != ".." { try body(name) }
        }
    }

    static func sameContentObservation(_ first: stat, _ second: stat) -> Bool {
        FileIdentity(first) == FileIdentity(second) && first.st_size == second.st_size
            && first.st_mtimespec.tv_sec == second.st_mtimespec.tv_sec
            && first.st_mtimespec.tv_nsec == second.st_mtimespec.tv_nsec
            && first.st_ctimespec.tv_sec == second.st_ctimespec.tv_sec
            && first.st_ctimespec.tv_nsec == second.st_ctimespec.tv_nsec
    }

    static func isAncestor(_ ancestor: Int32, of descendant: Int32) throws -> Bool {
        let target = FileIdentity(try info(ancestor))
        var current = dup(descendant)
        guard current >= 0 else { throw failure("dup") }
        defer { close(current) }
        for _ in 0..<256 {
            let identity = FileIdentity(try info(current))
            if identity == target { return true }
            let parent = openat(current, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard parent >= 0 else { throw failure("open parent") }
            let parentIdentity = FileIdentity(try info(parent))
            close(current)
            current = parent
            if identity == parentIdentity { return false }
        }
        throw TransferFailure.tooDeep
    }

    static func applyMetadata(from source: Int32, to destination: Int32, info: stat,
                              preserveExtendedAttributes: Bool) -> [String] {
        var warnings = ["Ownership, ACLs and filesystem flags are not preserved."]
        if info.st_mode & S_IFMT == S_IFREG, info.st_size > 0,
           UInt64(info.st_blocks) * 512 < UInt64(info.st_size) {
            warnings.append("Sparse extents were copied as ordinary bytes.")
        }
        if fchmod(destination, info.st_mode & 0o777) != 0
            || (try? self.info(destination).st_mode & 0o777) != info.st_mode & 0o777 {
            warnings.append("File mode could not be preserved.")
        }
        let count = flistxattr(source, nil, 0, 0)
        if !preserveExtendedAttributes {
            warnings.append("Extended attributes and resource forks are not preserved by NTFS hard-link publication.")
        } else if count > 65_536 || count < 0 {
            warnings.append("Extended attributes could not be enumerated.")
        } else if count > 0 {
            var names = [CChar](repeating: 0, count: count)
            let readCount = flistxattr(source, &names, names.count, 0)
            if readCount != count {
                warnings.append("Extended attributes changed during copying.")
            } else {
                let groups = names.split(separator: 0)
                for group in groups {
                    let name = String(decoding: group.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    let length = fgetxattr(source, name, nil, 0, 0, 0)
                    guard length >= 0, length <= 1_048_576 else {
                        warnings.append("An extended attribute exceeded the supported size or was unreadable.")
                        continue
                    }
                    var data = [UInt8](repeating: 0, count: max(1, length))
                    let readLength = fgetxattr(source, name, &data, length, 0, 0)
                    if readLength != length || fsetxattr(destination, name, &data, length, 0, 0) != 0 {
                        warnings.append("An extended attribute could not be preserved.")
                    }
                }
            }
        }
        var times = [info.st_atimespec, info.st_mtimespec]
        if futimens(destination, &times) != 0 { warnings.append("Timestamps could not be preserved.") }
        return warnings
    }

    static func isFinderAlias(_ descriptor: Int32) -> Bool {
        var data = [UInt8](repeating: 0, count: 32)
        return fgetxattr(descriptor, "com.apple.FinderInfo", &data, data.count, 0, 0) >= 10
            && data[8] & 0x80 != 0
    }
}
