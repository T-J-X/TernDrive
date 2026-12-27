#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import Synchronization

extension RecoveryFS {
    /// Open a new directory stream. Never advance a retained descriptor's cursor.
    static func eachName(_ descriptor: Int32, maximum: Int, _ body: (String) throws -> Void) throws {
        let fd = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RecoveryFailure.io(errno) }
        guard let directory = fdopendir(fd) else {
            let error = errno
            close(fd)
            throw RecoveryFailure.io(error)
        }
        defer { closedir(directory) }
        var remaining = maximum
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                guard errno == 0 else { throw RecoveryFailure.io(errno) }
                return
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                String(validatingCString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            guard let name else { throw RecoveryFailure.destinationChanged }
            if name == "." || name == ".." { continue }
            guard remaining > 0 else { throw RecoveryFailure.outputLimit }
            remaining -= 1
            try body(name)
        }
    }

    /// A short write advances by the accepted count. An interrupted write must
    /// pass the same destination and cancellation checks before retrying.
    static func writeChunks(byteCount: Int, validateOutput: () throws -> Void,
                            writeChunk: (_ offset: Int, _ length: Int) throws -> Int,
                            sync: () throws -> Void) throws {
        guard byteCount > 0 else { throw RecoveryFailure.outputLimit }
        var offset = 0
        while offset < byteCount {
            let length = min(1_048_576, byteCount - offset)
            try validateOutput()
            let count: Int
            do { count = try writeChunk(offset, length) }
            catch RecoveryFailure.io(let code) where code == EINTR { continue }
            guard count > 0, count <= length else { throw RecoveryFailure.io(EIO) }
            offset += count
        }
        try validateOutput()
        try sync()
        try validateOutput()
    }

    /// Only called with a generated basename. Never truncate or follow existing output.
    fileprivate static func writePrivateFile(_ data: Data, named name: String, at parent: Int32,
                                             validateOutput: () throws -> Void) throws -> RecoveryFileStamp {
        try validateOutput()
        let fd = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RecoveryFailure.io(errno) }
        defer { close(fd) }
        func validateFile() throws {
            let opened = try info(fd)
            var named = stat()
            guard opened.st_mode & S_IFMT == S_IFREG, opened.st_uid == getuid(), opened.st_mode & 0o077 == 0,
                  opened.st_nlink == 1, fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                  named.st_mode & S_IFMT == S_IFREG, named.st_dev == opened.st_dev, named.st_ino == opened.st_ino
            else { throw RecoveryFailure.destinationChanged }
            try validateOutput()
        }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { throw RecoveryFailure.outputLimit }
            try writeChunks(byteCount: raw.count, validateOutput: validateFile, writeChunk: { offset, length in
                let count = write(fd, base.advanced(by: offset), length)
                guard count >= 0 else { throw RecoveryFailure.io(errno) }
                return count
            }, sync: {
                guard fsync(fd) == 0 else { throw RecoveryFailure.io(errno) }
            })
        }
        let metadata = try info(fd)
        var named = stat()
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size == data.count,
              metadata.st_nlink == 1, metadata.st_uid == getuid(), metadata.st_mode & 0o077 == 0,
              fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_mode & S_IFMT == S_IFREG, RecoveryFileStamp(named) == RecoveryFileStamp(metadata)
        else { throw RecoveryFailure.destinationChanged }
        try validateOutput()
        return RecoveryFileStamp(metadata)
    }

    static func privateDirectoryMatches(_ descriptor: Int32, named name: String, at parent: Int32) -> Bool {
        var named = stat()
        guard let opened = try? info(descriptor), let root = try? info(parent),
              opened.st_dev == root.st_dev, opened.st_mode & S_IFMT == S_IFDIR,
              opened.st_uid == getuid(), opened.st_mode & 0o077 == 0,
              fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        return named.st_mode & S_IFMT == S_IFDIR && opened.st_dev == named.st_dev && opened.st_ino == named.st_ino
    }
}

/// Owns only newly created private output folders. The caller retains the job root.
/// Verify every successfully written candidate before accepting a complete scan.
final class CandidateWriter: Sendable {
    private let outputFD: Int32
    private let byteBudget: UInt64
    private let validateOutput: @Sendable () throws -> Void
    static let filesPerDirectory = 1000

    private struct State: Sendable {
        var directoryIndex = 0
        var currentDirFD: Int32 = -1
        var filesInCurrentDir = 0
        var directories: [String: ino_t] = [:]
        var files: [String: RecoveryFileStamp] = [:]
        var bytes: UInt64 = 0
    }
    private let state = Mutex(State())

    init(outputFD: Int32, byteBudget: UInt64, validateOutput: @escaping @Sendable () throws -> Void = {}) throws {
        self.byteBudget = byteBudget
        self.outputFD = outputFD
        self.validateOutput = validateOutput
        try validateOutput()
        let root = try RecoveryFS.info(outputFD)
        guard root.st_mode & S_IFMT == S_IFDIR, root.st_uid == getuid(), root.st_mode & 0o077 == 0
        else { throw RecoveryFailure.destinationChanged }
        try state.withLock { try openNextDirectory(&$0) }
    }

    deinit {
        state.withLock { if $0.currentDirFD >= 0 { close($0.currentDirFD) } }
    }

    private func openNextDirectory(_ s: inout State) throws {
        let index = s.directoryIndex + 1
        let name = "recovered.\(index)"
        try validateOutput()
        guard mkdirat(outputFD, name, 0o700) == 0 else {
            throw errno == EEXIST ? RecoveryFailure.destinationChanged : RecoveryFailure.io(errno)
        }
        try validateOutput()
        let fd = openat(outputFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RecoveryFailure.io(errno) }
        guard RecoveryFS.privateDirectoryMatches(fd, named: name, at: outputFD),
              let metadata = try? RecoveryFS.info(fd) else {
            close(fd)
            throw RecoveryFailure.destinationChanged
        }
        if s.currentDirFD >= 0 { close(s.currentDirFD) }
        s.currentDirFD = fd
        s.directories[name] = metadata.st_ino
        s.directoryIndex = index
        s.filesInCurrentDir = 0
    }

    func writeCandidate(_ candidate: ParallelFileCarver.CarvedCandidate) throws {
        guard candidate.byteCount > 0, candidate.byteCount == candidate.data.count,
              candidate.byteCount <= RecoveryLimits.maximumFileBytes else { throw RecoveryFailure.outputLimit }
        let hexOffset = String(format: "%08llx", candidate.offsetInSource)
        let fileName = "rec_\(hexOffset).\(candidate.kind.rawValue)"
        try state.withLock { s in
            try validateOutput()
            // Independently carved extents can overlap. Keep the total checked
            // under the same lock as publication and before creating a file.
            guard s.files.count < RecoveryLimits.maximumCandidateFiles, s.bytes <= byteBudget,
                  candidate.byteCount <= byteBudget - s.bytes else { throw RecoveryFailure.outputLimit }
            if s.filesInCurrentDir == Self.filesPerDirectory { try openNextDirectory(&s) }
            let name = "recovered.\(s.directoryIndex)"
            let group = s.currentDirFD
            let stamp = try RecoveryFS.writePrivateFile(candidate.data, named: fileName, at: group) {
                guard RecoveryFS.privateDirectoryMatches(group, named: name, at: outputFD)
                else { throw RecoveryFailure.destinationChanged }
                try validateOutput()
            }
            s.files["\(name)/\(fileName)"] = stamp
            s.filesInCurrentDir += 1
            // The file and per-candidate limits above bound this sum below UInt64.max.
            s.bytes += candidate.byteCount
        }
    }

    var totalFiles: Int { state.withLock { $0.files.count } }
    var totalBytes: UInt64 { state.withLock { $0.bytes } }

    /// The totals of unrelated, replaced or partially written files never become a successful receipt.
    func verifiedCounts() throws -> (files: Int, bytes: UInt64, stamps: [String: RecoveryFileStamp]) {
        try state.withLock { s in
            try validateOutput()
            var files = 0, directories = 0
            var bytes: UInt64 = 0
            try RecoveryFS.eachName(outputFD, maximum: s.directoryIndex + 1) { name in
                if name == ".DS_Store" { return }
                try validateOutput()
                guard let inode = s.directories[name] else { throw RecoveryFailure.destinationChanged }
                directories += 1
                let fd = openat(outputFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { throw RecoveryFailure.destinationChanged }
                defer { close(fd) }
                guard RecoveryFS.privateDirectoryMatches(fd, named: name, at: outputFD),
                      try RecoveryFS.info(fd).st_ino == inode else { throw RecoveryFailure.destinationChanged }
                try RecoveryFS.eachName(fd, maximum: Self.filesPerDirectory + 1) { file in
                    if file == ".DS_Store" { return }
                    try validateOutput()
                    var metadata = stat()
                    guard RecoveryFS.candidateKind(named: file) != nil,
                          let expected = s.files["\(name)/\(file)"],
                          fstatat(fd, file, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
                          metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1,
                          metadata.st_uid == getuid(), metadata.st_mode & 0o077 == 0,
                          RecoveryFileStamp(metadata) == expected else { throw RecoveryFailure.destinationChanged }
                    files += 1
                    bytes += UInt64(expected.size)
                }
                guard RecoveryFS.privateDirectoryMatches(fd, named: name, at: outputFD)
                else { throw RecoveryFailure.destinationChanged }
            }
            guard directories == s.directoryIndex, files == s.files.count, bytes == s.bytes
            else { throw RecoveryFailure.destinationChanged }
            try validateOutput()
            return (files, bytes, s.files)
        }
    }
}

extension NativeRecoveryScan {
    static let receiptName = "TernDrive-recovery-receipt.json"

    /// The public name is reserved for a fully written and synced receipt.
    /// Any failure stops here, without retrying publication on a different mount.
    static func publishReceipt<Stamp>(validateOutput: () throws -> Void, prepare: () throws -> Stamp,
                                      install: (Stamp) throws -> Void, confirm: (Stamp) throws -> Void) throws {
        try validateOutput()
        let stamp = try prepare()
        try validateOutput()
        try install(stamp)
        try validateOutput()
        try confirm(stamp)
        try validateOutput()
    }

    /// The caller revalidates the destination mount and selected parent before this write.
    func writeReceipt(_ receipt: RecoveryReceipt, at directory: Int32, validateOutput: () throws -> Void = {}) throws {
        try validateOutput()
        let root = try RecoveryFS.info(directory)
        guard root.st_mode & S_IFMT == S_IFDIR, root.st_uid == getuid(), root.st_mode & 0o077 == 0,
              RecoveryFS.deviceID(root.st_dev) == receipt.directoryDevice,
              UInt64(root.st_ino) == receipt.directoryInode else { throw RecoveryFailure.destinationChanged }
        let pending = ".TernDrive-receipt-\(UUID().uuidString).pending"
        func verify(_ name: String, _ expected: RecoveryFileStamp, links: Int = 1) throws {
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
                  info.st_nlink == links else { throw RecoveryFailure.destinationChanged }
            let stamp = RecoveryFileStamp(info)
            // An exclusive rename or link can update ctime.
            guard stamp.inode == expected.inode, stamp.device == expected.device, stamp.size == expected.size,
                  stamp.modifiedSeconds == expected.modifiedSeconds, stamp.modifiedNanoseconds == expected.modifiedNanoseconds
            else { throw RecoveryFailure.destinationChanged }
        }
        try Self.publishReceipt(validateOutput: validateOutput, prepare: {
            try RecoveryFS.writePrivateFile(receiptData(receipt), named: pending, at: directory,
                                            validateOutput: validateOutput)
        }, install: { stamp in
            try verify(pending, stamp)
            try validateOutput()
            #if os(Linux)
            // The portable harness has no Darwin renameatx_np. A hard link
            // also fails on a pre-existing final name, including symlinks.
            guard linkat(directory, pending, directory, Self.receiptName, 0) == 0 else { throw RecoveryFailure.io(errno) }
            try validateOutput()
            try verify(Self.receiptName, stamp, links: 2)
            try verify(pending, stamp, links: 2)
            guard unlinkat(directory, pending, 0) == 0 else { throw RecoveryFailure.io(errno) }
            #else
            guard renameatx_np(directory, pending, directory, Self.receiptName, UInt32(RENAME_EXCL)) == 0
            else { throw RecoveryFailure.io(errno) }
            #endif
        }, confirm: { stamp in
            try verify(Self.receiptName, stamp)
        })
    }
}
