import CryptoKit
import Darwin
import Foundation

private struct AnalysisRoot {
    let url: URL
    let descriptor: Int32
    let node: StorageNode
    let filesystem: FilesystemIdentity
}

/// Holds traversal descriptors only for the current branch and bounds retained file observations.
final class StorageAnalysisWorker {
    private let options: StorageAnalysisOptions
    private let cancellation: TransferCancellation
    private let progress: @Sendable (StorageAnalysisProgress) -> Void
    private let checkpoint: StorageAnalysisCheckpointHandler
    private var results: StorageScanResults
    private var seen: Set<StorageNode> = []
    private var duplicates: [StorageDuplicateGroup] = []
    private var omittedGroups = 0
    private var issues: [StorageAnalysisIssue] = []
    private var issueCount = 0
    private var examined = 0
    private var symbolicLinks = 0
    private var hardLinks = 0
    private var overlappingRoots = 0
    private var total = StorageSize.zero
    private var hashed = 0
    private var cancelled = false
    private var limited = false
    private var lastProgress = ContinuousClock.now
    private var rootDescriptors: [StorageNode: Int32] = [:]
    private var selections = StorageTraversalRoots<StorageNode, FilesystemIdentity>()

    init(options: StorageAnalysisOptions, cancellation: TransferCancellation,
         progress: @escaping @Sendable (StorageAnalysisProgress) -> Void,
         checkpoint: @escaping StorageAnalysisCheckpointHandler) {
        self.options = options
        results = StorageScanResults(findDuplicates: options.findDuplicates)
        self.cancellation = cancellation
        self.progress = progress
        self.checkpoint = checkpoint
    }

    func run() throws -> StorageAnalysisReport {
        guard getuid() != 0, geteuid() == getuid() else { throw TransferFailure.privilegedProcess }
        guard !options.roots.isEmpty else { throw StorageAnalysisFailure.noSources }
        guard options.roots.count <= 32 else { throw StorageAnalysisFailure.tooManyRoots }
        var roots: [StorageNode: AnalysisRoot] = [:]
        defer { for root in roots.values { close(root.descriptor) } }
        do {
            for url in options.roots {
                try cancellation.check()
                do {
                    let parts = try TransferPath.directoryComponents(url)
                    guard !parts.isEmpty else { throw StorageAnalysisFailure.rootFilesystemNotAllowed }
                    let descriptor = try TransferFS.directory(url)
                    var keep = false
                    defer { if !keep { close(descriptor) } }
                    let node = StorageNode(try TransferFS.info(descriptor))
                    let filesystem = FilesystemIdentity(try TransferFS.filesystem(descriptor))
                    switch selections.select(node, filesystem: filesystem, depth: parts.count) {
                    case .duplicate: overlappingRoots += 1; continue
                    case .changed: throw StorageAnalysisFailure.sourceChanged
                    case .keep: break
                    }
                    roots[node] = AnalysisRoot(url: url, descriptor: descriptor, node: node, filesystem: filesystem)
                    keep = true
                } catch { issue(url.path, error) }
            }
            rootDescriptors = roots.mapValues(\.descriptor)
            for node in selections.order where !selections.covered.contains(node) {
                guard let root = roots[node] else { throw StorageAnalysisFailure.sourceChanged }
                do {
                    try cancellation.check()
                    try validate(root)
                    _ = try walk(root.descriptor, url: root.url, root: root, depth: 0)
                }
                catch TransferFailure.cancelled { throw TransferFailure.cancelled }
                catch StorageAnalysisFailure.entryLimit { throw StorageAnalysisFailure.entryLimit }
                catch { issue(root.url.path, error) }
            }
            if options.findDuplicates { try findDuplicates() }
            // A retained descriptor alone cannot prove that a selected path still names this root.
            for root in roots.values {
                try cancellation.check()
                do { try validate(root) }
                catch { issue(root.url.path, error) }
            }
        } catch TransferFailure.cancelled { cancelled = true }
        catch StorageAnalysisFailure.entryLimit { limited = true }
        catch { issue("Analysis", error) }
        emit("Finished", path: "", force: true)
        do { try cancellation.check() } catch { cancelled = true }
        let reportedRoots = selections.order.filter { !selections.covered.contains($0) }.compactMap { roots[$0]?.url }
        return StorageAnalysisReport(roots: reportedRoots, totalBytes: total.logical, allocatedBytes: total.allocated,
                                     fileCount: results.fileCount, examinedEntries: examined,
                                     skippedSymbolicLinks: symbolicLinks, skippedHardLinks: hardLinks,
                                     overlappingRoots: overlappingRoots + selections.covered.count,
                                     largestFiles: results.largestFiles, largestFolders: results.largestFolders,
                                     duplicateGroups: duplicates.sorted { $0.redundantLogicalBytes > $1.redundantLogicalBytes },
                                     omittedDuplicateGroups: omittedGroups, issues: issues, issueCount: issueCount,
                                     cancelled: cancelled, reachedEntryLimit: limited,
                                     duplicateCheckRequested: options.findDuplicates,
                                     duplicatePathLimitReached: results.pathLimitReached)
    }

    private func validate(_ root: AnalysisRoot) throws {
        let named = try TransferFS.directory(root.url)
        defer { close(named) }
        guard StorageNode(try TransferFS.info(named)) == root.node,
              FilesystemIdentity(try TransferFS.filesystem(named)) == root.filesystem else {
            throw StorageAnalysisFailure.sourceChanged
        }
    }

    private func walk(_ descriptor: Int32, url: URL, root: AnalysisRoot, depth: Int) throws -> (size: StorageSize, files: Int) {
        try cancellation.check()
        guard depth <= 128 else { throw TransferFailure.tooDeep }
        let before = try TransferFS.info(descriptor)
        guard FilesystemIdentity(try TransferFS.filesystem(descriptor)) == root.filesystem else {
            throw StorageAnalysisFailure.crossedFilesystem
        }
        var folderSize = StorageSize.zero
        var folderFiles = 0
        func examine(_ name: String) throws {
            try cancellation.check()
            var issueURL = url
            do {
                let candidate = try StorageTraversal.inspect(name, includeHidden: options.includeHidden,
                                                             examined: &examined, limit: options.maximumEntries) {
                    guard let entry = try TransferFS.entry(descriptor, name) else { throw StorageAnalysisFailure.sourceChanged }
                    return (entry, entry.st_flags & UInt32(UF_HIDDEN) != 0)
                }
                let entry: stat
                switch candidate {
                case .limit: throw StorageAnalysisFailure.entryLimit
                case .skipped: return
                case .visible(let value): entry = value
                }
                let kind = entry.st_mode & UInt16(S_IFMT)
                let isDirectory = kind == UInt16(S_IFDIR)
                // An explicitly selected nested volume has its own pinned traversal.
                if isDirectory && selections.selectedSeparately(StorageNode(entry), from: root.filesystem) { return }
                let childURL = url.appendingPathComponent(name, isDirectory: isDirectory)
                issueURL = childURL
                emit("Measuring folders", path: childURL.path, force: false)
                try cancellation.check()
                guard entry.st_dev == before.st_dev else { throw StorageAnalysisFailure.crossedFilesystem }
                switch kind {
                case UInt16(S_IFLNK): symbolicLinks += 1
                case UInt16(S_IFDIR):
                    let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { throw TransferFS.failure("open analysis folder") }
                    defer { close(child) }
                    guard StorageNode(try TransferFS.info(child)) == StorageNode(entry) else { throw StorageAnalysisFailure.sourceChanged }
                    let values = try walk(child, url: childURL, root: root, depth: depth + 1)
                    folderSize = try folderSize.adding(values.size)
                    folderFiles += values.files
                case UInt16(S_IFREG):
                    let node = StorageNode(entry)
                    guard !seen.contains(node) else { hardLinks += 1; return }
                    let size = try StorageSize(bytes: entry.st_size, blocks: entry.st_blocks)
                    let next = try total.adding(size)
                    folderSize = try folderSize.adding(size)
                    total = next
                    seen.insert(node)
                    results.add(StorageFile(url: childURL, bytes: size.logical, allocatedBytes: size.allocated,
                                             fingerprint: StorageFingerprint(entry), rootURL: root.url,
                                             rootNode: root.node, filesystem: root.filesystem))
                    folderFiles += 1
                default: issue(childURL.path, TransferFailure.unsupportedFileType)
                }
            } catch TransferFailure.cancelled { throw TransferFailure.cancelled }
            catch StorageAnalysisFailure.entryLimit { throw StorageAnalysisFailure.entryLimit }
            catch { issue(issueURL.path, error) }
        }
        try StorageTraversal.enumerate(names: { sawEntry in
            try TransferFS.eachName(descriptor) { name in
                sawEntry()
                try examine(name)
            }
        },
            validate: {
                guard TransferFS.sameContentObservation(before, try TransferFS.info(descriptor)) else {
                    throw StorageAnalysisFailure.sourceChanged
                }
            }, partial: { issue(url.path, $0) })
        if depth > 0 { selections.visitedDescendant(StorageNode(before), filesystem: root.filesystem) }
        results.add(StorageFolder(url: url, bytes: folderSize.logical, allocatedBytes: folderSize.allocated,
                                     fileCount: folderFiles))
        return (folderSize, folderFiles)
    }

    private func findDuplicates() throws {
        let bySize = Dictionary(grouping: results.candidates, by: \.bytes)
        for candidates in bySize.values where candidates.count > 1 {
            try cancellation.check()
            var byHash: [String: [StorageFile]] = [:]
            for file in candidates {
                do {
                    let value = try hash(file)
                    byHash[value, default: []].append(file)
                    hashed += 1
                } catch TransferFailure.cancelled { throw TransferFailure.cancelled }
                catch { issue(file.url.path, error) }
            }
            for (digest, matching) in byHash where matching.count > 1 {
                guard let first = matching.first else { continue }
                var confirmed = [first]
                for file in matching.dropFirst() {
                    do {
                        try cancellation.check()
                        emit("Comparing duplicate bytes", path: file.url.path, force: false)
                        try cancellation.check()
                        try checkpoint(.init(kind: .beforeCompare, url: file.url))
                        if try equalBytes(first, file) { confirmed.append(file) }
                        else { issue(file.url.path, TransferFailure.verificationFailed) }
                    } catch TransferFailure.cancelled { throw TransferFailure.cancelled }
                    catch { issue(file.url.path, error) }
                }
                var current: [StorageFile] = []
                for file in confirmed {
                    try cancellation.check()
                    do { let fd = try openForReading(file); close(fd); current.append(file) }
                    catch { issue(file.url.path, error) }
                }
                guard current.count > 1 else { continue }
                if duplicates.count < 1_000 {
                    duplicates.append(StorageDuplicateGroup(sha256: digest, bytesPerFile: first.bytes,
                                                            files: Array(current.prefix(100)), omittedFiles: max(0, current.count - 100)))
                } else { omittedGroups += 1 }
            }
        }
    }

    private func hash(_ file: StorageFile) throws -> String {
        try cancellation.check()
        try checkpoint(.init(kind: .beforeHash, url: file.url))
        try cancellation.check()
        let descriptor = try openForReading(file)
        defer { close(descriptor) }
        var digest = SHA256()
        let capacity = Int(min(max(file.bytes, 1), UInt64(StorageByteComparison.maximumRead)))
        var buffer = [UInt8](repeating: 0, count: capacity)
        var bytes: UInt64 = 0
        while true {
            try cancellation.check()
            emit("Hashing duplicate candidates", path: file.url.path, force: false)
            let count = try readChunk(descriptor, buffer: &buffer)
            if count == 0 { break }
            bytes += UInt64(count)
            guard bytes <= file.bytes else { throw StorageAnalysisFailure.sourceChanged }
            buffer.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    digest.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                }
            }
        }
        try checkpoint(.init(kind: .afterHash, url: file.url))
        try cancellation.check()
        guard bytes == file.bytes, StorageFingerprint(try TransferFS.info(descriptor)) == file.fingerprint else {
            throw StorageAnalysisFailure.sourceChanged
        }
        let current = try openForReading(file)
        close(current)
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func equalBytes(_ first: StorageFile, _ second: StorageFile) throws -> Bool {
        try cancellation.check()
        guard first.bytes == second.bytes, UInt64(exactly: first.fingerprint.size) == first.bytes,
              UInt64(exactly: second.fingerprint.size) == second.bytes else { throw StorageAnalysisFailure.sourceChanged }
        let left = try openForReading(first)
        defer { close(left) }
        try cancellation.check()
        let right = try openForReading(second)
        defer { close(right) }
        let equal: Bool
        do {
            equal = try StorageByteComparison.equal(byteCount: first.bytes,
                readLeft: { try readChunk(left, buffer: &$0) },
                readRight: { try readChunk(right, buffer: &$0) },
                checkCancellation: cancellation.check)
        } catch TransferFailure.sourceChanged { throw StorageAnalysisFailure.sourceChanged }
        guard StorageFingerprint(try TransferFS.info(left)) == first.fingerprint,
              StorageFingerprint(try TransferFS.info(right)) == second.fingerprint else { throw StorageAnalysisFailure.sourceChanged }
        try cancellation.check()
        return equal
    }

    private func openForReading(_ file: StorageFile) throws -> Int32 {
        guard let root = rootDescriptors[file.rootNode] else { throw StorageAnalysisFailure.sourceChanged }
        return try Self.openValidated(file, retainedRoot: root)
    }

    static func openValidated(_ file: StorageFile, retainedRoot: Int32? = nil) throws -> Int32 {
        let root = try retainedRoot.map { descriptor in
            let result = dup(descriptor)
            guard result >= 0 else { throw TransferFS.failure("duplicate analysis root") }
            return result
        } ?? TransferFS.directory(file.rootURL)
        defer { close(root) }
        guard StorageNode(try TransferFS.info(root)) == file.rootNode,
              FilesystemIdentity(try TransferFS.filesystem(root)) == file.filesystem else {
            throw StorageAnalysisFailure.sourceChanged
        }
        if retainedRoot != nil {
            let namedRoot = try TransferFS.directory(file.rootURL)
            defer { close(namedRoot) }
            guard StorageNode(try TransferFS.info(namedRoot)) == file.rootNode,
                  FilesystemIdentity(try TransferFS.filesystem(namedRoot)) == file.filesystem else {
                throw StorageAnalysisFailure.sourceChanged
            }
        }
        let rootComponents = try TransferPath.directoryComponents(file.rootURL)
        let fileComponents = try TransferPath.directoryComponents(file.url)
        guard fileComponents.count > rootComponents.count,
              fileComponents.starts(with: rootComponents, by: { $0.utf8.elementsEqual($1.utf8) }),
              let leaf = fileComponents.last else { throw TransferFailure.invalidPath }
        var parent = dup(root)
        guard parent >= 0 else { throw TransferFS.failure("duplicate analysis directory") }
        defer { close(parent) }
        for component in fileComponents.dropFirst(rootComponents.count).dropLast() {
            let next = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw TransferFS.failure("open analysis ancestor") }
            close(parent)
            parent = next
            guard FilesystemIdentity(try TransferFS.filesystem(parent)) == file.filesystem else {
                throw StorageAnalysisFailure.crossedFilesystem
            }
        }
        guard FilesystemIdentity(try TransferFS.filesystem(parent)) == file.filesystem,
              try TransferFS.isAncestor(root, of: parent) else { throw StorageAnalysisFailure.crossedFilesystem }
        guard file.fingerprint.kind == UInt16(S_IFREG),
              let entry = try TransferFS.entry(parent, leaf), StorageFingerprint(entry) == file.fingerprint else {
            throw StorageAnalysisFailure.sourceChanged
        }
        let descriptor = openat(parent, leaf, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw TransferFS.failure("open analysis file") }
        do {
            guard StorageFingerprint(try TransferFS.info(descriptor)) == file.fingerprint,
                  let current = try TransferFS.entry(parent, leaf), StorageFingerprint(current) == file.fingerprint,
                  FilesystemIdentity(try TransferFS.filesystem(descriptor)) == file.filesystem else {
                throw StorageAnalysisFailure.sourceChanged
            }
            return descriptor
        } catch { close(descriptor); throw error }
    }

    private func readChunk(_ descriptor: Int32, buffer: inout [UInt8]) throws -> Int {
        while true {
            try cancellation.check()
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw TransferFS.failure("read analysis bytes") }
            return count
        }
    }

    private func issue(_ path: String, _ error: any Error) {
        issueCount += 1
        if issues.count < 200 { issues.append(StorageAnalysisIssue(path: path, message: String(describing: error))) }
    }

    private func emit(_ phase: String, path: String, force: Bool) {
        let now = ContinuousClock.now
        guard force || now - lastProgress > .milliseconds(150) else { return }
        lastProgress = now
        progress(StorageAnalysisProgress(phase: phase, path: path, examinedEntries: examined,
                                         uniqueFiles: results.fileCount, bytes: total.logical, hashedFiles: hashed))
    }
}
