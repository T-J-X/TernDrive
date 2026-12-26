#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation

/// Evidence for the exact open file, including changes that preserve its length.
struct RecoveryFileStamp: Sendable, Hashable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    init(_ value: stat) {
        device = value.st_dev
        inode = value.st_ino
        size = value.st_size
        #if os(Linux)
        let modified = value.st_mtim, changed = value.st_ctim
        #else
        let modified = value.st_mtimespec, changed = value.st_ctimespec
        #endif
        modifiedSeconds = modified.tv_sec
        modifiedNanoseconds = modified.tv_nsec
        changedSeconds = changed.tv_sec
        changedNanoseconds = changed.tv_nsec
    }
}

/// Shared by native scans and their regular-file fixtures. Never accepts a device
/// path, follows a directory symlink, or reads bytes before checking the open fd.
enum RecoveryFS {
    /// The writer uses "rec_" + lowercase %08llx + the kind's raw extension.
    static func candidateKind(named fileName: String) -> ParallelFileCarver.CarvedFileKind? {
        guard fileName.hasPrefix("rec_"), fileName.utf8.count <= 27 else { return nil }
        let fields = fileName.dropFirst(4).split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 2, (8...16).contains(fields[0].utf8.count),
              fields[0].utf8.count == 8 || fields[0].first != "0",
              fields[0].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        return ParallelFileCarver.CarvedFileKind(rawValue: String(fields[1]))
    }

    /// Preserve the bits of Darwin's signed dev_t while supporting wider fixture IDs.
    static func deviceID(_ value: dev_t) -> UInt64 {
        #if os(Linux)
        UInt64(value)
        #else
        UInt64(UInt32(bitPattern: value))
        #endif
    }

    static func info(_ fd: Int32) throws -> stat {
        var value = stat()
        guard fstat(fd, &value) == 0 else { throw RecoveryFailure.io(errno) }
        return value
    }

    private static func localPath(_ url: URL) -> Bool {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil, url.path.hasPrefix("/"),
              !url.path.utf8.contains(0), !url.absoluteString.lowercased().contains("%00") else { return false }
        let components = url.path.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) }
        return components.first?.lowercased() != "dev" && !components.contains(".") && !components.contains("..")
    }

    static func directory(_ url: URL) throws -> Int32 {
        guard localPath(url) else { throw RecoveryFailure.invalidPath }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open("/", flags)
        guard fd >= 0 else { throw RecoveryFailure.io(errno) }
        do {
            for part in url.path.utf8.split(separator: 47) {
                let next = openat(fd, String(decoding: part, as: UTF8.self), flags)
                guard next >= 0 else { throw RecoveryFailure.invalidPath }
                close(fd)
                fd = next
            }
            return fd
        } catch { close(fd); throw error }
    }

    private static func imageStamp(_ metadata: stat) throws -> RecoveryFileStamp {
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1,
              metadata.st_size >= RecoveryLimits.minimumImageBytes,
              metadata.st_size <= RecoveryLimits.maximumImageBytes else { throw RecoveryFailure.sourceUnsupported }
        return RecoveryFileStamp(metadata)
    }

    private static func namedStamp(parent: Int32, name: String) throws -> RecoveryFileStamp {
        var value = stat()
        guard fstatat(parent, name, &value, AT_SYMLINK_NOFOLLOW) == 0 else { throw RecoveryFailure.sourceUnsupported }
        return try imageStamp(value)
    }

    static func sourceMatches(_ url: URL, descriptor: Int32, stamp: RecoveryFileStamp) -> Bool {
        guard localPath(url), let parent = try? directory(url.deletingLastPathComponent()) else { return false }
        defer { close(parent) }
        return (try? namedStamp(parent: parent, name: url.lastPathComponent)) == stamp &&
            (try? imageStamp(info(descriptor))) == stamp
    }

    static func source(_ url: URL) throws -> Int32 {
        try openSource(url).descriptor
    }

    static func openSource(_ url: URL) throws -> (descriptor: Int32, stamp: RecoveryFileStamp) {
        guard localPath(url), !url.hasDirectoryPath, !url.lastPathComponent.isEmpty,
              !url.lastPathComponent.utf8.contains(47) else { throw RecoveryFailure.sourceUnsupported }
        let parent = try directory(url.deletingLastPathComponent())
        defer { close(parent) }
        let stamp = try namedStamp(parent: parent, name: url.lastPathComponent)
        let fd = openat(parent, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw RecoveryFailure.sourceUnsupported }
        do {
            guard sourceMatches(url, descriptor: fd, stamp: stamp) else { throw RecoveryFailure.sourceChanged }
            var first = [UInt8](repeating: 0, count: 512), last = first
            guard pread(fd, &first, 512, 0) == 512,
                  pread(fd, &last, 512, stamp.size - 512) == 512 else { throw RecoveryFailure.sourceUnsupported }
            let prefixes: [[UInt8]] = [
                Array("EVF".utf8), Array("LVF".utf8), [0x51, 0x46, 0x49, 0xfb],
                Array("KDMV".utf8), Array("vhdxfile".utf8), Array("DOSEMU".utf8)
            ]
            guard !prefixes.contains(where: { first.starts(with: $0) }), !last.starts(with: Array("koly".utf8)),
                  !last.starts(with: Array("conectix".utf8)) else { throw RecoveryFailure.sourceUnsupported }
            guard sourceMatches(url, descriptor: fd, stamp: stamp) else { throw RecoveryFailure.sourceChanged }
            return (fd, stamp)
        } catch { close(fd); throw error }
    }
}

/// Session-only read-only observation. Reopening a URL never silently substitutes
/// a different image, including a replacement with the same name and byte count.
public struct RecoveryImageSelection: Sendable, Equatable {
    public let image: URL
    let stamp: RecoveryFileStamp

    public static func capture(_ image: URL) throws -> Self {
        let (descriptor, stamp) = try RecoveryFS.openSource(image)
        defer { close(descriptor) }
        return Self(image: image, stamp: stamp)
    }
}

extension RecoveryRequest {
    func openSource() throws -> (descriptor: Int32, stamp: RecoveryFileStamp) {
        let opened = try RecoveryFS.openSource(sourceImage)
        if let selectedSource, selectedSource.stamp != opened.stamp {
            close(opened.descriptor)
            throw RecoveryFailure.sourceChanged
        }
        return opened
    }
}

/// Closing a picker must not pin a mounted volume. Compare the directory's
/// stable metadata on re-open, excluding contents and modification time.
struct RecoveryDirectoryIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    #if os(macOS)
    let createdSeconds: Int
    let createdNanoseconds: Int
    #endif

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        #if os(macOS)
        createdSeconds = info.st_birthtimespec.tv_sec
        createdNanoseconds = info.st_birthtimespec.tv_nsec
        #endif
    }
}
