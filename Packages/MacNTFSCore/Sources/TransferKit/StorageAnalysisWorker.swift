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
    private var files: [StorageFile] = []
    private var folders: [StorageFolder] = []
    private var seen: Set<StorageNode> = []
    private var duplicates: [StorageDuplicateGroup] = []
    private var omittedGroups = 0
    private var issues: [StorageAnalysisIssue] = []
    private var issueCount = 0
    private var examined = 0
    private var symbolicLinks = 0
    private var hardLinks = 0
    private var overlappingRoots = 0
    private var total: UInt64 = 0
    private var allocated: UInt64 = 0
    private var hashed = 0
    private var cancelled = false
    private var limited = false
    private var lastProgress = ContinuousClock.now
    private var rootDescriptors: [StorageNode: Int32] = [:]

    init(options: StorageAnalysisOptions, cancellation: TransferCancellation,
         progress: @escaping @Sendable (StorageAnalysisProgress) -> Void,
         checkpoint: @escaping StorageAnalysisCheckpointHandler) {
        self.options = options
        self.cancellation = cancellation
        self.progress = progress
        self.checkpoint = checkpoint
    }

    func run() throws -> StorageAnalysisReport {
        guard getuid() != 0, geteuid() == getuid() else { throw TransferFailure.privilegedProcess }
        guard !options.roots.isEmpty else { throw StorageAnalysisFailure.noSources }
        guard options.roots.count <= 32 else { throw StorageAnalysisFailure.tooManyRoots }
        var roots: [AnalysisRoot] = []
        defer { for root in roots { close(root.descriptor) } }
        do {
            for url in options.roots {
                try cancellation.check()
                do {
                    guard url.path.split(separator: "/").contains(where: { $0 != "." }) else {
                        throw StorageAnalysisFailure.rootFilesystemNotAllowed
                    }
                    let descriptor = try TransferFS.directory(url)
                    var keep = false
                    defer { if !keep { close(descriptor) } }
                    let node = StorageNode(try TransferFS.info(descriptor))
                    let filesystem = FilesystemIdentity(try TransferFS.filesystem(descriptor))
                    var alreadyCovered = false
                    for existing in roots {
                        if try TransferFS.isAncestor(existing.descriptor, of: descriptor) {
                            alreadyCovered = true
                            break
                        }
                    }
                    if alreadyCovered { overlappingRoots += 1; continue }
                    var survivors: [AnalysisRoot] = []
                    var covered: [AnalysisRoot] = []
                    for existing in roots {
                        if try TransferFS.isAncestor(descriptor, of: existing.descriptor) {
                            covered.append(existing)
                        } else { survivors.append(existing) }
                    }
                    for existing in covered { close(existing.descriptor) }
                    overlappingRoots += covered.count
                    roots = survivors
                    roots.append(AnalysisRoot(url: url, descriptor: descriptor, node: node, filesystem: filesystem))
                    keep = true
                } catch { issue(url.path, error) }
            }
            rootDescriptors = Dictionary(uniqueKeysWithValues: roots.map { ($0.node, $0.descriptor) })
            for root in roots {
                do { _ = try walk(root.descriptor, url: root.url, root: root, depth: 0) }
                catch TransferFailure.cancelled { throw TransferFailure.cancelled }
                catch StorageAnalysisFailure.entryLimit { throw StorageAnalysisFailure.entryLimit }
                catch { issue(root.url.path, error) }
            }
            if options.findDuplicates { try findDuplicates() }
        } catch TransferFailure.cancelled { cancelled = true }
        catch StorageAnalysisFailure.entryLimit { limited = true }
        catch { issue("Analysis", error) }
        emit("Finished", path: "", force: true)
        return StorageAnalysisReport(roots: roots.map(\.url), totalBytes: total, allocatedBytes: allocated,
                                     fileCount: files.count, examinedEntries: examined,
                                     skippedSymbolicLinks: symbolicLinks, skippedHardLinks: hardLinks,
                                     overlappingRoots: overlappingRoots,
                                     largestFiles: Array(files.sorted { $0.bytes > $1.bytes }.prefix(200)),
                                     largestFolders: Array(folders.sorted { $0.bytes > $1.bytes }.prefix(100)),
                                     duplicateGroups: duplicates.sorted { $0.redundantLogicalBytes > $1.redundantLogicalBytes },
                                     omittedDuplicateGroups: omittedGroups, issues: issues, issueCount: issueCount,
                                     cancelled: cancelled, reachedEntryLimit: limited)
    }

    private func walk(_ descriptor: Int32, url: URL, root: AnalysisRoot, depth: Int) throws -> (UInt64, UInt64, Int) {
        try cancellation.check()
        guard depth <= 128 else { throw TransferFailure.tooDeep }
        let before = try TransferFS.info(descriptor)
        guard FilesystemIdentity(try TransferFS.filesystem(descriptor)) == root.filesystem else {
            throw StorageAnalysisFailure.crossedFilesystem
        }
        var folderBytes: UInt64 = 0, folderAllocated: UInt64 = 0
        var folderFiles = 0
        try TransferFS.eachName(descriptor) { name in
            try cancellation.check()
            if !options.includeHidden && name.hasPrefix(".") { return }
            guard examined < options.maximumEntries else { throw StorageAnalysisFailure.entryLimit }
            examined += 1
            let childURL = url.appendingPathComponent(name)
            emit("Measuring folders", path: childURL.path, force: false)
            do {
                guard let entry = try TransferFS.entry(descriptor, name) else { throw StorageAnalysisFailure.sourceChanged }
                guard entry.st_dev == before.st_dev else { throw StorageAnalysisFailure.crossedFilesystem }
                switch entry.st_mode & UInt16(S_IFMT) {
                case UInt16(S_IFLNK): symbolicLinks += 1
                case UInt16(S_IFDIR):
                    let child = openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { throw TransferFS.failure("open analysis folder") }
                    defer { close(child) }
                    guard StorageNode(try TransferFS.info(child)) == StorageNode(entry) else { throw StorageAnalysisFailure.sourceChanged }
                    let values = try walk(child, url: childURL, root: root, depth: depth + 1)
                    folderBytes = try sum(folderBytes, values.0)
                    folderAllocated = try sum(folderAllocated, values.1)
                    folderFiles += values.2
                case UInt16(S_IFREG):
                    let node = StorageNode(entry)
                    guard seen.insert(node).inserted else { hardLinks += 1; return }
                    let byteCount = UInt64(max(0, entry.st_size))
                    let allocatedCount = UInt64(max(0, entry.st_blocks)).multipliedReportingOverflow(by: 512)
                    guard !allocatedCount.overflow else { throw StorageAnalysisFailure.entryLimit }
                    files.append(StorageFile(url: childURL, bytes: byteCount, allocatedBytes: allocatedCount.partialValue,
                                             fingerprint: StorageFingerprint(entry), rootURL: root.url,
                                             rootNode: root.node, filesystem: root.filesystem))
                    total = try sum(total, byteCount)
                    allocated = try sum(allocated, allocatedCount.partialValue)
                    folderBytes = try sum(folderBytes, byteCount)
                    folderAllocated = try sum(folderAllocated, allocatedCount.partialValue)
                    folderFiles += 1
                default: issue(childURL.path, TransferFailure.unsupportedFileType)
                }
            } catch TransferFailure.cancelled { throw TransferFailure.cancelled }
            catch StorageAnalysisFailure.entryLimit { throw StorageAnalysisFailure.entryLimit }
            catch { issue(childURL.path, error) }
        }
        if !TransferFS.sameContentObservation(before, try TransferFS.info(descriptor)) {
            issue(url.path, StorageAnalysisFailure.sourceChanged)
        }
        folders.append(StorageFolder(url: url, bytes: folderBytes, allocatedBytes: folderAllocated, fileCount: folderFiles))
        return (folderBytes, folderAllocated, folderFiles)
    }

    private func findDuplicates() throws {
        let bySize = Dictionary(grouping: files, by: \.bytes)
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
                        emit("Comparing duplicate bytes", path: file.url.path, force: false)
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
        let descriptor = try openForReading(file)
        defer { close(descriptor) }
        var digest = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1_048_576)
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
        guard bytes == file.bytes, StorageFingerprint(try TransferFS.info(descriptor)) == file.fingerprint else {
            throw StorageAnalysisFailure.sourceChanged
        }
        let current = try openForReading(file)
        close(current)
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func equalBytes(_ first: StorageFile, _ second: StorageFile) throws -> Bool {
        let left = try openForReading(first)
        defer { close(left) }
        let right = try openForReading(second)
        defer { close(right) }
        var a = [UInt8](repeating: 0, count: 1_048_576), b = a
        var count: UInt64 = 0
        while true {
            try cancellation.check()
            let ac = try readChunk(left, buffer: &a), bc = try readChunk(right, buffer: &b)
            guard ac == bc else { return false }
            if ac == 0 { break }
            guard memcmp(&a, &b, ac) == 0 else { return false }
            count += UInt64(ac)
            guard count <= first.bytes else { throw StorageAnalysisFailure.sourceChanged }
        }
        guard count == first.bytes, StorageFingerprint(try TransferFS.info(left)) == first.fingerprint,
              StorageFingerprint(try TransferFS.info(right)) == second.fingerprint else { throw StorageAnalysisFailure.sourceChanged }
        return true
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
        let rootComponents = file.rootURL.pathComponents
        let fileComponents = file.url.pathComponents
        guard fileComponents.count > rootComponents.count,
              fileComponents.starts(with: rootComponents) else { throw TransferFailure.invalidPath }
        var parent = dup(root)
        guard parent >= 0 else { throw TransferFS.failure("duplicate analysis directory") }
        defer { close(parent) }
        for component in fileComponents.dropFirst(rootComponents.count).dropLast() {
            guard component != ".", component != "..", !component.contains("/") else { throw TransferFailure.invalidPath }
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
        let descriptor = openat(parent, file.url.lastPathComponent, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw TransferFS.failure("open analysis file") }
        do {
            guard StorageFingerprint(try TransferFS.info(descriptor)) == file.fingerprint,
                  file.fingerprint.kind == UInt16(S_IFREG),
                  FilesystemIdentity(try TransferFS.filesystem(descriptor)) == file.filesystem else {
                throw StorageAnalysisFailure.sourceChanged
            }
            return descriptor
        } catch { close(descriptor); throw error }
    }

    private func readChunk(_ descriptor: Int32, buffer: inout [UInt8]) throws -> Int {
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw TransferFS.failure("read analysis bytes") }
            return count
        }
    }

    private func sum(_ first: UInt64, _ second: UInt64) throws -> UInt64 {
        let result = first.addingReportingOverflow(second)
        guard !result.overflow else { throw StorageAnalysisFailure.entryLimit }
        return result.partialValue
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
                                         uniqueFiles: files.count, bytes: total, hashedFiles: hashed))
    }
}
