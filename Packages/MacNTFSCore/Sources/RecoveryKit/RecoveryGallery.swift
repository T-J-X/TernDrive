#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation

/// Reads the native carver's private, completed output. Callers must additionally
/// validate the live mount with the coordinator on both sides of each operation.
/// All traversal and preview reads are synchronous, for a background worker.
public enum RecoveryGallery {
    private static let filesPerGroup = CandidateWriter.filesPerDirectory
    private static let maximumItems = 200
    public static let maximumPreviewBytes: Int64 = 16 * 1_024 * 1_024

    /// Deliberately carries no public path. A preview requires the original receipt
    /// and a fresh descriptor-based comparison with this observation.
    public struct Candidate: Identifiable, Hashable, Sendable {
        public var id: String { "\(scope.job.uuidString)/\(group)/\(fileName)" }
        public let fileName: String
        public let kind: ParallelFileCarver.CarvedFileKind
        public var offsetHex: String { String(fileName.dropFirst(4).prefix { $0 != "." }) }
        public var byteCount: Int64 { Int64(file.size) }
        public var canPreview: Bool { byteCount <= RecoveryGallery.maximumPreviewBytes }

        fileprivate let scope: Scope
        fileprivate let group: String
        fileprivate let groupStamp: RecoveryFileStamp
        fileprivate let file: RecoveryFileStamp
    }

    fileprivate struct Scope: Hashable, Sendable {
        let job: UUID
        let mount: MountIdentity
        let requiresRegistry: Bool
        let root: RecoveryFileStamp
        let count: Int
        let bytes: UInt64
    }

    /// The writer rolls over after 1,000 files. Check the complete count and byte
    /// tally even for a small page, retaining at most one group and a bounded page.
    public static func candidates(for receipt: RecoveryReceipt, limit: Int = 200) throws -> [Candidate] {
        guard (1...maximumItems).contains(limit) else { throw RecoveryFailure.outputLimit }
        return try withRoot(receipt) { root, scope in
            let groups = max(1, (scope.count + filesPerGroup - 1) / filesPerGroup)
            var found = 0
            // The native writer emits one receipt. Allow one Finder metadata file.
            try RecoveryFS.eachName(root, maximum: groups + 2) { name in
                try Task.checkCancellation()
                // The receipt JSON and Finder's housekeeping files are never candidates.
                guard name.hasPrefix("recovered.") else { return }
                guard let number = Int(name.dropFirst("recovered.".count)),
                      (1...groups).contains(number), name == "recovered.\(number)" else {
                    throw RecoveryFailure.destinationChanged
                }
                found += 1
            }
            guard found == groups else { throw RecoveryFailure.destinationChanged }

            var page = [Candidate]()
            var total: UInt64 = 0
            for number in 1...groups {
                let group = "recovered.\(number)"
                try withGroup(group, root: root, scope: scope) { directory, stamp in
                    let expected = min(filesPerGroup, scope.count - (number - 1) * filesPerGroup)
                    var count = 0
                    var items = [Candidate]()
                    try RecoveryFS.eachName(directory, maximum: expected + 1) { name in
                        try Task.checkCancellation()
                        if name == ".DS_Store" { return }
                        guard count < expected, let kind = RecoveryFS.candidateKind(named: name) else {
                            throw RecoveryFailure.destinationChanged
                        }
                        let file = try fileStamp(named: name, in: directory, scope: scope)
                        guard receipt.candidateStamps?["\(group)/\(name)"] == file else {
                            throw RecoveryFailure.destinationChanged
                        }
                        count += 1
                        // Both factors are bounded by RecoveryLimits before summing.
                        total += UInt64(file.size)
                        if page.count < limit {
                            items.append(Candidate(fileName: name, kind: kind, scope: scope, group: group,
                                                   groupStamp: stamp, file: file))
                        }
                    }
                    guard count == expected else { throw RecoveryFailure.destinationChanged }
                    items.sort {
                        ($0.offsetHex.utf8.count, $0.fileName) < ($1.offsetHex.utf8.count, $1.fileName)
                    }
                    page.append(contentsOf: items.prefix(limit - page.count))
                }
            }
            guard total == scope.bytes else { throw RecoveryFailure.destinationChanged }
            return page
        }
    }

    /// Reads a single selected candidate. No URL from the writable output tree
    /// should be passed to a renderer, thumbnail decoder or Quick Look.
    public static func previewData(for candidate: Candidate, receipt: RecoveryReceipt) throws -> Data {
        try previewData(for: candidate, receipt: receipt, afterFirstRead: {})
    }

    // Keep the descriptor private while allowing deterministic interruption tests.
    static func previewData(for candidate: Candidate, receipt: RecoveryReceipt,
                            afterFirstRead: () throws -> Void) throws -> Data {
        guard candidate.canPreview else { throw RecoveryFailure.outputLimit }
        return try withRoot(receipt) { root, scope in
            let key = "\(candidate.group)/\(candidate.fileName)"
            guard candidate.scope == scope, receipt.candidateStamps?[key] == candidate.file else {
                throw RecoveryFailure.destinationChanged
            }
            return try withGroup(candidate.group, root: root, scope: scope) { directory, stamp in
                guard stamp == candidate.groupStamp,
                      try fileStamp(named: candidate.fileName, in: directory, scope: scope) == candidate.file else {
                    throw RecoveryFailure.destinationChanged
                }
                let fd = openat(directory, candidate.fileName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                guard fd >= 0 else { throw RecoveryFailure.destinationChanged }
                defer { close(fd) }
                guard try checkedFile(RecoveryFS.info(fd), scope: scope) == candidate.file else {
                    throw RecoveryFailure.destinationChanged
                }
                var data = Data(count: Int(candidate.byteCount))
                try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                    guard let base = buffer.baseAddress else { throw RecoveryFailure.destinationChanged }
                    var offset = 0
                    while offset < buffer.count {
                        try Task.checkCancellation()
                        let count = pread(fd, base.advanced(by: offset), min(65_536, buffer.count - offset), off_t(offset))
                        if count < 0 && errno == EINTR { continue }
                        guard count > 0 else { throw RecoveryFailure.destinationChanged }
                        if offset == 0 { try afterFirstRead() }
                        offset += count
                    }
                }
                guard try checkedFile(RecoveryFS.info(fd), scope: scope) == candidate.file,
                      try fileStamp(named: candidate.fileName, in: directory, scope: scope) == candidate.file else {
                    throw RecoveryFailure.destinationChanged
                }
                return data
            }
        }
    }

    private static func withRoot<T>(_ receipt: RecoveryReceipt, _ body: (Int32, Scope) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard NativeRecoveryScan.permitsUser(real: getuid(), effective: geteuid()) else {
            throw RecoveryFailure.privilegedProcess
        }
        guard receipt.scanCompleted, !receipt.cancelled, receipt.issue == nil, receipt.sourceObservationUnchanged,
              receipt.destinationObservationUnchanged,
              receipt.destinationMount.accessMode == .readWrite,
              receipt.candidateStamps?.count == receipt.candidateFiles,
              receipt.directory.lastPathComponent == "TernDrive Recovery " + receipt.jobID.uuidString,
              (0...RecoveryLimits.maximumCandidateFiles).contains(receipt.candidateFiles),
              receipt.candidateBytes >= UInt64(receipt.candidateFiles),
              receipt.candidateBytes <= UInt64(receipt.candidateFiles) * RecoveryLimits.maximumFileBytes
        else { throw RecoveryFailure.destinationChanged }

        let root = try RecoveryFS.directory(receipt.directory)
        defer { close(root) }
        let stamp = try checkedDirectory(RecoveryFS.info(root))
        #if os(Linux)
        let device = UInt64(stamp.device)
        #else
        let device = UInt64(UInt32(bitPattern: stamp.device))
        #endif
        guard device == receipt.directoryDevice, UInt64(stamp.inode) == receipt.directoryInode else {
            throw RecoveryFailure.destinationChanged
        }
        let scope = Scope(job: receipt.jobID, mount: receipt.destinationMount,
                          requiresRegistry: receipt.requiresDiscoveryRegistry, root: stamp,
                          count: receipt.candidateFiles, bytes: receipt.candidateBytes)
        let value = try body(root, scope)
        try Task.checkCancellation()
        let named = try RecoveryFS.directory(receipt.directory)
        defer { close(named) }
        guard try checkedDirectory(RecoveryFS.info(root)) == stamp,
              try checkedDirectory(RecoveryFS.info(named)) == stamp else { throw RecoveryFailure.destinationChanged }
        try Task.checkCancellation()
        return value
    }

    private static func withGroup<T>(_ name: String, root: Int32, scope: Scope,
                                     _ body: (Int32, RecoveryFileStamp) throws -> T) throws -> T {
        let stamp = try checkedDirectory(namedInfo(name, in: root))
        guard stamp.device == scope.root.device else { throw RecoveryFailure.destinationChanged }
        let directory = openat(root, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw RecoveryFailure.destinationChanged }
        defer { close(directory) }
        guard try checkedDirectory(RecoveryFS.info(directory)) == stamp else { throw RecoveryFailure.destinationChanged }
        let value = try body(directory, stamp)
        guard try checkedDirectory(RecoveryFS.info(directory)) == stamp,
              try checkedDirectory(namedInfo(name, in: root)) == stamp else { throw RecoveryFailure.destinationChanged }
        return value
    }

    private static func checkedDirectory(_ metadata: stat) throws -> RecoveryFileStamp {
        guard metadata.st_mode & S_IFMT == S_IFDIR, metadata.st_uid == getuid(),
              metadata.st_mode & 0o077 == 0 else { throw RecoveryFailure.destinationChanged }
        return RecoveryFileStamp(metadata)
    }

    private static func checkedFile(_ metadata: stat, scope: Scope) throws -> RecoveryFileStamp {
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_nlink == 1, metadata.st_uid == getuid(),
              metadata.st_mode & 0o077 == 0, metadata.st_dev == scope.root.device, metadata.st_size > 0,
              UInt64(metadata.st_size) <= RecoveryLimits.maximumFileBytes else { throw RecoveryFailure.destinationChanged }
        return RecoveryFileStamp(metadata)
    }

    private static func namedInfo(_ name: String, in parent: Int32) throws -> stat {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw RecoveryFailure.destinationChanged }
        return info
    }

    private static func fileStamp(named name: String, in directory: Int32, scope: Scope) throws -> RecoveryFileStamp {
        try checkedFile(namedInfo(name, in: directory), scope: scope)
    }
}
