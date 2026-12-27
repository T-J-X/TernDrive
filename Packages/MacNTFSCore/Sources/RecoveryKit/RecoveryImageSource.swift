#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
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

    var hasGPTGeometry: Bool { size >= 68 * 512 && size % 512 == 0 }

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

/// Reject known container markers in the two windows already read by recovery
/// and GPT inspection. Passing this check alone cannot establish a flat image.
enum FlatImageAdmission {
    private static let headers = [
        "EVF", "LVF", "KDMV", "vhdxfile", "DOSEMU", "encrcdsa", "sprs", "COWD",
        "conectix", // Dynamic and differencing VHDs can retain a leading copy of the footer.
    ]
    private static let vdiPreambles = [
        "<<< Oracle VM VirtualBox Disk Image >>>",
        "<<< Sun VirtualBox Disk Image >>>",
        "<<< innotek VirtualBox Disk Image >>>",
    ]

    static func permits(first: some Collection<UInt8>, last: some Collection<UInt8>) -> Bool {
        // A short flat image can have overlapping windows, including a single 512-byte image.
        guard first.count == 512, last.count == 512,
              !headers.contains(where: { first.starts(with: $0.utf8) }),
              !first.starts(with: [0x51, 0x46, 0x49, 0xfb]),
              !last.starts(with: "koly".utf8), !last.starts(with: "conectix".utf8) else { return false }

        // The little-endian VDI signature follows a 64-byte description field.
        // Require both fields to avoid rejecting ordinary boot code on four bytes alone.
        if first.dropFirst(64).starts(with: [0x7f, 0x10, 0xda, 0xbe]) {
            return !vdiPreambles.contains(where: { first.starts(with: $0.utf8) })
        }
        return true
    }
}

/// Decode once, before any URL path manipulation. Split on the POSIX slash
/// scalar even when the next name starts with a combining mark.
enum RecoveryPath {
    static func image(_ url: URL) -> (parent: ArraySlice<String>, name: String)? {
        guard !url.hasDirectoryPath, let parts = components(url, directory: false),
              let name = parts.last else { return nil }
        return (parts.dropLast(), name)
    }

    static func directory(_ url: URL) -> [String]? {
        components(url, directory: true)
    }

    private static func components(_ url: URL, directory: Bool) -> [String]? {
        guard let path = try? LocalFileURLSyntax.absolutePath(of: url) else { return nil }
        var parts = path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        // One trailing slash is valid for folders, including the root directory.
        if directory && parts.last == "" { parts.removeLast() }
        guard parts.first?.lowercased() != "dev",
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return parts
    }
}

extension RecoveryImageSelection {
    /// Syntax only. Capturing the selection still verifies the opened image.
    public static func acceptsLocation(_ url: URL) -> Bool { RecoveryPath.image(url) != nil }

    public static func sameLocation(_ first: URL, _ second: URL) -> Bool {
        acceptsLocation(first) && acceptsLocation(second) &&
            first.absoluteString.utf8.elementsEqual(second.absoluteString.utf8)
    }

    /// The app captures and inspects the same URL in separate opens. Never combine
    /// observations across a replacement, even one with the original length.
    public static func agrees(_ selection: Self?, at image: URL, with review: PartitionDoctor.GPTAnalysis?,
                              afterRepairOf previous: PartitionDoctor.GPTAnalysis? = nil) -> Bool {
        if let review, review.reviewedStamp == nil { return false }
        if let previous {
            guard previous.isRepairable, previous.reviewedStamp != nil,
                  review?.isSynchronized == true else { return false }
        }
        return agrees(selection, at: image, reviewedStamp: review?.reviewedStamp, original: previous?.reviewedStamp)
    }

    static func agrees(_ selection: Self?, at image: URL, reviewedStamp: RecoveryFileStamp?,
                       original: RecoveryFileStamp? = nil) -> Bool {
        guard acceptsLocation(image) else { return false }
        if let selection {
            guard sameLocation(image, selection.image), selection.stamp.size >= RecoveryLimits.minimumImageBytes,
                  selection.stamp.size <= RecoveryLimits.maximumImageBytes else { return false }
        }
        guard let reviewedStamp else {
            // A small or unaligned raw capture can still be carved without a GPT review.
            return original == nil && selection?.stamp.hasGPTGeometry == false
        }
        guard reviewedStamp.hasGPTGeometry else { return false }
        if let original {
            // Repair changes the timestamps. The post-repair capture must match
            // the read-back stamp in full, on the original file of the same size.
            guard original.device == reviewedStamp.device, original.inode == reviewedStamp.inode,
                  original.size == reviewedStamp.size else { return false }
        }
        guard let selection else { return reviewedStamp.size > RecoveryLimits.maximumImageBytes }
        return selection.stamp == reviewedStamp
    }
}

extension RecoveryOutputFolder {
    /// Syntax only. The coordinator still verifies the selected folder and mount.
    public static func acceptsLocation(_ url: URL) -> Bool { RecoveryPath.directory(url) != nil }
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

    static func directory(_ url: URL) throws -> Int32 {
        guard let parts = RecoveryPath.directory(url) else { throw RecoveryFailure.invalidPath }
        return try openDirectory(parts)
    }

    private static func openDirectory(_ parts: some Collection<String>) throws -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open("/", flags)
        guard fd >= 0 else { throw RecoveryFailure.io(errno) }
        do {
            for part in parts {
                let next = openat(fd, part, flags)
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
        guard let image = RecoveryPath.image(url), let parent = try? openDirectory(image.parent) else { return false }
        defer { close(parent) }
        return (try? namedStamp(parent: parent, name: image.name)) == stamp &&
            (try? imageStamp(info(descriptor))) == stamp
    }

    static func source(_ url: URL) throws -> Int32 {
        try openSource(url).descriptor
    }

    static func openSource(_ url: URL) throws -> (descriptor: Int32, stamp: RecoveryFileStamp) {
        guard let image = RecoveryPath.image(url) else { throw RecoveryFailure.sourceUnsupported }
        let parent = try openDirectory(image.parent)
        defer { close(parent) }
        let stamp = try namedStamp(parent: parent, name: image.name)
        let fd = openat(parent, image.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw RecoveryFailure.sourceUnsupported }
        do {
            guard sourceMatches(url, descriptor: fd, stamp: stamp) else { throw RecoveryFailure.sourceChanged }
            var first = [UInt8](repeating: 0, count: 512), last = first
            guard pread(fd, &first, 512, 0) == 512,
                  pread(fd, &last, 512, stamp.size - 512) == 512 else { throw RecoveryFailure.sourceUnsupported }
            guard FlatImageAdmission.permits(first: first, last: last) else { throw RecoveryFailure.sourceUnsupported }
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

    /// An ancestor that disappeared or became a link invalidates this source
    /// selection. Destination errors are handled at a different boundary.
    func reopen<Handle>(using open: (URL) throws -> (descriptor: Handle, stamp: RecoveryFileStamp),
                        discard: (Handle) -> Void) throws -> (descriptor: Handle, stamp: RecoveryFileStamp) {
        let opened: (descriptor: Handle, stamp: RecoveryFileStamp)
        do { opened = try open(image) }
        catch RecoveryFailure.invalidPath { throw RecoveryFailure.sourceChanged }
        guard opened.stamp == stamp else {
            discard(opened.descriptor)
            throw RecoveryFailure.sourceChanged
        }
        return opened
    }
}

extension RecoveryRequest {
    func openSource() throws -> (descriptor: Int32, stamp: RecoveryFileStamp) {
        guard let selectedSource else { return try RecoveryFS.openSource(sourceImage) }
        guard RecoveryImageSelection.sameLocation(selectedSource.image, sourceImage) else {
            throw RecoveryFailure.sourceChanged
        }
        return try selectedSource.reopen(using: RecoveryFS.openSource, discard: { _ = close($0) })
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
