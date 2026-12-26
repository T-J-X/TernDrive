import CryptoKit
import Darwin
import DiskDomain
import Foundation

private struct BackupNode: Codable, Equatable {
    let device: Int32
    let inode: UInt64
    let kind: UInt16
    init(_ value: stat) {
        device = value.st_dev
        inode = value.st_ino
        kind = value.st_mode & UInt16(S_IFMT)
    }
    func samePersistentNode(as other: BackupNode) -> Bool { inode == other.inode && kind == other.kind }
}

private struct BackupSourceRoot: Codable, Equatable {
    let path: String
    let node: BackupNode
}

private struct BackupHeader: Codable, Equatable {
    let jobID: UUID
    let destinationPath: String
    let destinationNode: BackupNode
    let filesystemID: String
    let backupNode: BackupNode
    let sources: [BackupSourceRoot]
    let mount: MountIdentity
    let volumeIdentity: BackupVolumeIdentity?
    let markerSHA256: String
    let markerNode: BackupNode

    func permitsReconnection(to other: BackupHeader) -> Bool {
        jobID == other.jobID && sources == other.sources && volumeIdentity != nil && volumeIdentity == other.volumeIdentity
            && markerSHA256 == other.markerSHA256 && markerNode.samePersistentNode(as: other.markerNode)
            && destinationNode.samePersistentNode(as: other.destinationNode) && backupNode.samePersistentNode(as: other.backupNode)
    }
}

private struct BackupEntry: Codable {
    let key: String
    let destination: String
    let destinationNode: BackupNode
    let sha256: String
    let bytes: UInt64
}

private struct BackupManifestLine: Codable {
    let schema: Int
    let header: BackupHeader?
    let entry: BackupEntry?
    var rebound: BackupHeader? = nil
}

/// All handles, hashing, enumeration and manifests live on BackupCoordinator's blocking queue.
final class BackupWorker {
    private let plan: BackupPlan
    private let receiptDirectory: URL
    private let registry: TransferMountRegistry
    private let cancellation: TransferCancellation
    private let progress: @Sendable (BackupProgress) -> Void
    private let checkpoint: TransferCheckpointHandler
    private var destination: Int32 = -1
    private var backupRoot: Int32 = -1
    private var manifest: Int32 = -1
    private var manifestBytes = 0
    private var latest: [String: BackupEntry] = [:]
    private var copied = 0
    private var unchanged = 0
    private var bytes: UInt64 = 0
    private var examined = 0
    private var issues: [BackupIssue] = []
    private var issueCount = 0
    private var warnings: Set<String> = []
    private var warningCount = 0
    private var cancelled = false
    private var receiptNode: BackupNode?
    private var excludedPrivateDirectories = 0
    private var lastProgress = ContinuousClock.now
    private var header: BackupHeader?
    private let markerName = ".terndrive-backup-identity"
    private let maximumItems = 100_000
    private let maximumManifestBytes = 32 * 1_024 * 1_024
    private let manifestEncoder = JSONEncoder()

    init(plan: BackupPlan, receiptDirectory: URL, registry: TransferMountRegistry,
         cancellation: TransferCancellation, progress: @escaping @Sendable (BackupProgress) -> Void,
         checkpoint: @escaping TransferCheckpointHandler) {
        self.plan = plan
        self.receiptDirectory = receiptDirectory
        self.registry = registry
        self.cancellation = cancellation
        self.progress = progress
        self.checkpoint = checkpoint
    }

    private var backupURL: URL {
        plan.destination.directory.appendingPathComponent("TernDrive Backups").appendingPathComponent(plan.job.id.uuidString)
    }
    private var manifestURL: URL { receiptDirectory.appendingPathComponent("backup-\(plan.job.id.uuidString).jsonl") }

    func run() throws -> BackupReceipt {
        guard getuid() != 0, geteuid() == getuid() else { throw TransferFailure.privilegedProcess }
        guard !plan.job.sources.isEmpty, plan.job.sources.count <= 32 else { throw BackupFailure.invalidJob }
        try cancellation.check()
        destination = try TransferFS.directory(plan.destination.directory)
        defer { close(destination) }
        try validateDestination()

        var roots: [Int32] = []
        defer { for root in roots { close(root) } }
        for url in plan.job.sources {
            let root = try TransferFS.directory(url)
            roots.append(root)
            guard try !TransferFS.isAncestor(root, of: destination),
                  try !TransferFS.isAncestor(destination, of: root) else { throw TransferFailure.nestedSourceAndDestination }
            for existing in roots.dropLast() {
                guard try !TransferFS.isAncestor(root, of: existing),
                      try !TransferFS.isAncestor(existing, of: root) else { throw BackupFailure.overlappingSources }
            }
        }
        let sourceIdentities = try zip(plan.job.sources, roots).map {
            BackupSourceRoot(path: $0.0.path, node: BackupNode(try TransferFS.info($0.1)))
        }
        try openManifest()
        defer { close(manifest) }
        guard !sourceIdentities.contains(where: { $0.node == receiptNode }) else { throw BackupFailure.unsupportedSource }
        let oldHeader = try readManifest()
        if let oldHeader {
            guard oldHeader.sources == sourceIdentities else { throw BackupFailure.changedSourceRoot }
            guard oldHeader.jobID == plan.job.id else { throw BackupFailure.invalidManifest }
        }
        if let identity = plan.volumeIdentity, !identity.hasDurableIdentity { throw BackupFailure.reconnectIdentityUnavailable }
        try validateDestination()
        let common = try childDirectory(destination, name: "TernDrive Backups", create: oldHeader == nil)
        defer { close(common) }
        if oldHeader == nil {
            guard try TransferFS.entry(common, plan.job.id.uuidString) == nil else { throw BackupFailure.changedBackupRoot }
        }
        backupRoot = try childDirectory(common, name: plan.job.id.uuidString, create: oldHeader == nil)
        defer { close(backupRoot) }
        let marker = try oldHeader == nil ? createMarker() : readMarker()
        let observed = BackupHeader(jobID: plan.job.id, destinationPath: plan.destination.directory.path,
                                    destinationNode: BackupNode(try TransferFS.info(destination)),
                                    filesystemID: plan.destination.filesystem.discoveryID,
                                    backupNode: BackupNode(try TransferFS.info(backupRoot)), sources: sourceIdentities,
                                    mount: plan.destination.mount, volumeIdentity: plan.volumeIdentity,
                                    markerSHA256: marker.digest, markerNode: marker.node)
        if let oldHeader {
            guard oldHeader.markerSHA256 == observed.markerSHA256 else { throw BackupFailure.invalidBackupMarker }
            if oldHeader != observed {
                guard plan.allowReconnection else { throw BackupFailure.reconnectionRequired }
                guard oldHeader.volumeIdentity != nil, observed.volumeIdentity != nil else {
                    throw BackupFailure.reconnectIdentityUnavailable
                }
                guard oldHeader.volumeIdentity == observed.volumeIdentity else { throw BackupFailure.reconnectIdentityMismatch }
                guard oldHeader.permitsReconnection(to: observed) else { throw BackupFailure.changedBackupRoot }
                try append(.init(schema: 2, header: nil, entry: nil, rebound: observed))
            }
        } else {
            for directory in [backupRoot, common, destination] where fsync(directory) != 0 {
                warn("Directory flush was unavailable; hardware persistence is not established.")
            }
            try append(.init(schema: 2, header: observed, entry: nil))
        }
        header = observed

        do {
            for (index, root) in roots.enumerated() {
                try walk(root, root: root, sourceURL: plan.job.sources[index], relative: "",
                         keyPrefix: "source-\(index + 1)", depth: 0)
            }
        } catch TransferFailure.cancelled {
            cancelled = true
        } catch {
            issue(path: "Backup", error: error)
        }
        try validateDestination(checkCancellation: false)
        guard fsync(manifest) == 0 else { throw TransferFailure.receiptUnavailable }
        emit("Finished", path: "", force: true)
        return BackupReceipt(runID: plan.runID, jobID: plan.job.id, copiedFiles: copied,
                             verifiedUnchangedFiles: unchanged, bytesCopied: bytes, examinedFiles: examined,
                             excludedPrivateDirectories: excludedPrivateDirectories,
                             issues: issues, issueCount: issueCount, warnings: warnings.sorted(), warningCount: warningCount,
                             cancelled: cancelled,
                             manifestURL: manifestURL, backupDirectory: backupURL,
                             directoryIdentity: FileIdentity(try TransferFS.info(backupRoot)))
    }

    private func validateDestination(checkCancellation: Bool = true) throws {
        if checkCancellation { try cancellation.check() }
        guard registry.contains(plan.destination.mount) else { throw TransferFailure.identityChanged }
        let fresh = try TransferFS.directory(plan.destination.directory)
        defer { close(fresh) }
        guard FileIdentity(try TransferFS.info(destination)) == plan.destination.identity,
              FileIdentity(try TransferFS.info(fresh)) == plan.destination.identity,
              FilesystemIdentity(try TransferFS.filesystem(destination)) == plan.destination.filesystem,
              FilesystemIdentity(try TransferFS.filesystem(fresh)) == plan.destination.filesystem,
              try TransferFS.filesystem(destination).f_flags & UInt32(MNT_RDONLY) == 0 else {
            throw TransferFailure.identityChanged
        }
        if let header {
            let current = try TransferFS.directory(backupURL)
            defer { close(current) }
            guard BackupNode(try TransferFS.info(current)) == header.backupNode,
                  BackupNode(try TransferFS.info(backupRoot)) == header.backupNode,
                  FilesystemIdentity(try TransferFS.filesystem(backupRoot)) == plan.destination.filesystem,
                  FilesystemIdentity(try TransferFS.filesystem(current)) == plan.destination.filesystem else {
                throw BackupFailure.changedBackupRoot
            }
            let marker = try readMarker()
            guard marker.node == header.markerNode, marker.digest == header.markerSHA256 else {
                throw BackupFailure.invalidBackupMarker
            }
        }
    }

    private func createMarker() throws -> (digest: String, node: BackupNode) {
        let bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let descriptor = openat(backupRoot, markerName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw BackupFailure.invalidBackupMarker }
        defer { close(descriptor) }
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = write(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0 { if errno == EINTR { continue }; throw TransferFS.failure("write backup identity") }
                guard count > 0 else { throw TransferFailure.receiptUnavailable }
                offset += count
            }
        }
        guard fsync(descriptor) == 0 else { throw TransferFailure.receiptUnavailable }
        return try readMarker()
    }

    /// The external marker is a random secret whose SHA256 is anchored in the private local manifest.
    /// Neither its filename nor any untrusted drive metadata establishes a job's identity.
    private func readMarker() throws -> (digest: String, node: BackupNode) {
        let descriptor = openat(backupRoot, markerName, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw BackupFailure.invalidBackupMarker }
        defer { close(descriptor) }
        let before = try TransferFS.info(descriptor)
        guard before.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG), before.st_nlink == 1, before.st_size == 32,
              FilesystemIdentity(try TransferFS.filesystem(descriptor)) == plan.destination.filesystem else {
            throw BackupFailure.invalidBackupMarker
        }
        var bytes = Data(count: 32)
        let count = bytes.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, 0) }
        guard count == 32, TransferFS.sameContentObservation(before, try TransferFS.info(descriptor)),
              let named = try TransferFS.entry(backupRoot, markerName),
              TransferFS.sameContentObservation(before, named) else { throw BackupFailure.invalidBackupMarker }
        return (SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), BackupNode(before))
    }

    private func childDirectory(_ parent: Int32, name: String, create: Bool) throws -> Int32 {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw BackupFailure.invalidManifest
        }
        if create, mkdirat(parent, name, 0o700) != 0, errno != EEXIST { throw TransferFS.failure("create backup directory") }
        let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { throw TransferFS.failure("open backup directory") }
        do {
            guard FilesystemIdentity(try TransferFS.filesystem(child)) == plan.destination.filesystem else {
                throw TransferFailure.identityChanged
            }
            return child
        } catch { close(child); throw error }
    }

    private func directory(_ relative: String, create: Bool) throws -> Int32 {
        try validateDestination()
        var current = dup(backupRoot)
        guard current >= 0 else { throw TransferFS.failure("duplicate backup root") }
        do {
            for component in relative.split(separator: "/", omittingEmptySubsequences: false) {
                let name = String(component)
                try plan.destination.policy.validate(name: name, relativePath: relative, byteCount: nil)
                let next = try childDirectory(current, name: name, create: create)
                close(current)
                current = next
            }
            return current
        } catch { close(current); throw error }
    }

    private func walk(_ parent: Int32, root: Int32, sourceURL: URL, relative: String,
                      keyPrefix: String, depth: Int) throws {
        try cancellation.check()
        guard depth <= 128 else { throw TransferFailure.tooDeep }
        let before = try TransferFS.info(parent)
        guard before.st_dev == (try TransferFS.info(root)).st_dev else { throw TransferFailure.identityChanged }
        let folderPath = plan.runID.uuidString + "/" + keyPrefix + (relative.isEmpty ? "" : "/" + relative)
        let folder = try directory(folderPath, create: true)
        close(folder)
        emit("Examining files", path: relative, force: false)
        try TransferFS.eachName(parent) { name in
            try cancellation.check()
            guard examined < maximumItems else { throw BackupFailure.tooManyItems }
            examined += 1
            let path = relative.isEmpty ? name : relative + "/" + name
            do {
                guard let entry = try TransferFS.entry(parent, name) else { throw TransferFailure.sourceChanged }
                guard entry.st_dev == before.st_dev else { throw TransferFailure.identityChanged }
                switch entry.st_mode & UInt16(S_IFMT) {
                case UInt16(S_IFDIR):
                    if BackupNode(entry) == receiptNode {
                        excludedPrivateDirectories += 1
                        return
                    }
                    let child = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else { throw TransferFS.failure("open source folder") }
                    defer { close(child) }
                    guard FileIdentity(try TransferFS.info(child)) == FileIdentity(entry) else { throw TransferFailure.sourceChanged }
                    try walk(child, root: root, sourceURL: sourceURL, relative: path, keyPrefix: keyPrefix, depth: depth + 1)
                case UInt16(S_IFREG):
                    guard entry.st_nlink == 1 else { throw BackupFailure.unsupportedSource }
                    try file(parent, name: name, observation: entry, sourceURL: sourceURL.appendingPathComponent(path),
                             key: keyPrefix + "/" + path)
                default:
                    throw BackupFailure.unsupportedSource
                }
            } catch TransferFailure.cancelled { throw TransferFailure.cancelled }
            catch TransferFailure.identityChanged { throw TransferFailure.identityChanged }
            catch BackupFailure.changedBackupRoot { throw BackupFailure.changedBackupRoot }
            catch BackupFailure.invalidBackupMarker { throw BackupFailure.invalidBackupMarker }
            catch BackupFailure.tooManyItems { throw BackupFailure.tooManyItems }
            catch BackupFailure.manifestTooLarge { throw BackupFailure.manifestTooLarge }
            catch TransferFailure.receiptUnavailable { throw TransferFailure.receiptUnavailable }
            catch { issue(path: path, error: error) }
        }
        guard TransferFS.sameContentObservation(before, try TransferFS.info(parent)) else { throw TransferFailure.sourceChanged }
    }

    private func file(_ parent: Int32, name: String, observation: stat, sourceURL: URL, key: String) throws {
        try validateDestination()
        try validateSources()
        try plan.destination.policy.validate(name: name, relativePath: key, byteCount: UInt64(observation.st_size))
        emit("Checking source checksum", path: key, force: true)
        let digest = try hash(parent: parent, name: name, expected: observation)
        if let previous = latest[key], previous.sha256 == digest {
            let components = previous.destination.split(separator: "/")
            let relativeParent = components.dropLast().joined(separator: "/")
            let previousName = String(components.last ?? "")
            do {
                let oldParent = try directory(relativeParent, create: false)
                defer { close(oldParent) }
                guard let oldInfo = try TransferFS.entry(oldParent, previousName),
                      BackupNode(oldInfo).samePersistentNode(as: previous.destinationNode) else { throw TransferFailure.identityChanged }
                emit("Verifying previous backup", path: key, force: true)
                if try hash(parent: oldParent, name: previousName, expected: oldInfo) == digest {
                    try validateSources()
                    guard let sourceNow = try TransferFS.entry(parent, name),
                          TransferFS.sameContentObservation(observation, sourceNow) else { throw TransferFailure.sourceChanged }
                    unchanged += 1
                    return
                }
            } catch TransferFailure.cancelled { throw TransferFailure.cancelled }
            catch {
                // A missing, changed or unreadable old version is never removed or trusted.
                try validateDestination()
            }
        }
        try validateSources()
        let relative = plan.runID.uuidString + "/" + key
        let parentPath = relative.split(separator: "/").dropLast().joined(separator: "/")
        let target = try directory(parentPath, create: true)
        defer { close(target) }
        let targetURL = backupURL.appendingPathComponent(parentPath)
        let captured = TransferDestination(directory: targetURL, mount: plan.destination.mount,
                                           policy: plan.destination.policy, identity: FileIdentity(try TransferFS.info(target)),
                                           filesystem: plan.destination.filesystem,
                                           usesNativeCollisionLookup: plan.destination.usesNativeCollisionLookup,
                                           publication: plan.destination.publication)
        let copy = TransferPlan(sources: [sourceURL], destination: captured, conflicts: .ask, verifyBytes: true)
        let receipt = try TransferWorker(plan: copy, registry: registry,
                                         receiptDirectory: receiptDirectory.appendingPathComponent("backup-items"),
                                         cancellation: cancellation,
                                         progress: { [progress, runID = plan.runID, copied, unchanged, bytes] value in
            progress(BackupProgress(runID: runID, phase: value.phase.rawValue.capitalized, path: key,
                                    copiedFiles: copied, verifiedUnchangedFiles: unchanged,
                                    bytesCopied: bytes + value.bytesCopied))
        }, checkpoint: checkpoint).run()
        guard !receipt.cancelled else { throw TransferFailure.cancelled }
        guard receipt.copiedFiles == 1, receipt.failedItems == 0,
              receipt.recentItems.last(where: { $0.outcome == .copied })?.sha256 == digest else {
            throw receipt.recentItems.last?.failure ?? TransferFailure.verificationFailed
        }
        for warning in receipt.recentItems.flatMap(\.warnings) { warn(warning) }
        try validateDestination()
        try validateSources()
        guard let final = try TransferFS.entry(target, name),
              try hash(parent: target, name: name, expected: final) == digest,
              let sourceNow = try TransferFS.entry(parent, name),
              TransferFS.sameContentObservation(observation, sourceNow) else { throw TransferFailure.sourceChanged }
        let entry = BackupEntry(key: key, destination: relative, destinationNode: BackupNode(final),
                                sha256: digest, bytes: UInt64(observation.st_size))
        try append(.init(schema: 2, header: nil, entry: entry))
        latest[key] = entry
        copied += 1
        bytes += entry.bytes
    }

    private func validateSources() throws {
        guard let header else { throw BackupFailure.invalidManifest }
        for source in header.sources {
            let descriptor = try TransferFS.directory(URL(fileURLWithPath: source.path))
            defer { close(descriptor) }
            guard BackupNode(try TransferFS.info(descriptor)) == source.node else { throw BackupFailure.changedSourceRoot }
        }
    }

    private func hash(parent: Int32, name: String, expected: stat) throws -> String {
        let descriptor = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw TransferFS.failure("open checksum file") }
        defer { close(descriptor) }
        let before = try TransferFS.info(descriptor)
        guard before.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG),
              TransferFS.sameContentObservation(expected, before), !TransferFS.isFinderAlias(descriptor) else {
            throw TransferFailure.sourceChanged
        }
        var checksum = SHA256()
        var buffer = [UInt8](repeating: 0, count: 1_048_576)
        var countRead: Int64 = 0
        while true {
            try validateDestination()
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0 { if errno == EINTR { continue }; throw TransferFS.failure("read checksum") }
            if count == 0 { break }
            countRead += Int64(count)
            guard countRead <= before.st_size else { throw TransferFailure.sourceChanged }
            buffer.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    checksum.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                }
            }
        }
        guard countRead == before.st_size,
              TransferFS.sameContentObservation(before, try TransferFS.info(descriptor)),
              let current = try TransferFS.entry(parent, name),
              TransferFS.sameContentObservation(before, current) else { throw TransferFailure.sourceChanged }
        return checksum.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func openManifest() throws {
        try FileManager.default.createDirectory(at: receiptDirectory, withIntermediateDirectories: true)
        let root = try TransferFS.directory(receiptDirectory)
        defer { close(root) }
        receiptNode = BackupNode(try TransferFS.info(root))
        manifest = openat(root, manifestURL.lastPathComponent, O_RDWR | O_CREAT | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard manifest >= 0 else { throw TransferFailure.receiptUnavailable }
        do {
            let info = try TransferFS.info(manifest)
            guard info.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG), info.st_uid == getuid(), info.st_nlink == 1,
                  info.st_mode & 0o777 == 0o600, flock(manifest, LOCK_EX | LOCK_NB) == 0 else {
                throw TransferFailure.receiptUnavailable
            }
            guard fsync(root) == 0 else { throw TransferFailure.receiptUnavailable }
        } catch {
            close(manifest)
            manifest = -1
            throw error
        }
    }

    private func readManifest() throws -> BackupHeader? {
        let size = try TransferFS.info(manifest).st_size
        guard size >= 0, size <= maximumManifestBytes else { throw BackupFailure.manifestTooLarge }
        var data = Data(count: Int(size))
        let readCount = data.withUnsafeMutableBytes { pread(manifest, $0.baseAddress, $0.count, 0) }
        guard readCount == size else { throw TransferFailure.receiptUnavailable }
        // Only newline-terminated records are committed. Discard a torn last record in this locked local journal.
        let validCount = data.lastIndex(of: 10).map { $0 + 1 } ?? 0
        if validCount < data.count {
            guard ftruncate(manifest, off_t(validCount)) == 0, fsync(manifest) == 0 else { throw TransferFailure.receiptUnavailable }
            data = data.prefix(validCount)
        }
        manifestBytes = validCount
        var result: BackupHeader?
        for line in data.split(separator: 10) {
            let record = try JSONDecoder().decode(BackupManifestLine.self, from: Data(line))
            guard record.schema == 2 else { throw BackupFailure.invalidManifest }
            if let value = record.header {
                guard result == nil, latest.isEmpty, record.entry == nil, record.rebound == nil else { throw BackupFailure.invalidManifest }
                result = value
            } else if let value = record.rebound {
                guard let previous = result, record.entry == nil, previous.permitsReconnection(to: value) else {
                    throw BackupFailure.invalidManifest
                }
                result = value
            } else if let value = record.entry {
                guard result != nil, value.key.utf8.count <= 1_023, value.destination.utf8.count <= 1_023,
                      !value.destination.hasPrefix("/"), !value.destination.split(separator: "/").contains(".."),
                      value.sha256.count == 64,
                      latest.count < maximumItems || latest[value.key] != nil else { throw BackupFailure.invalidManifest }
                latest[value.key] = value
            } else { throw BackupFailure.invalidManifest }
        }
        return result
    }

    private func append(_ line: BackupManifestLine) throws {
        var data = try manifestEncoder.encode(line)
        data.append(10)
        guard manifestBytes + data.count <= maximumManifestBytes else { throw BackupFailure.manifestTooLarge }
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = write(manifest, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0 { if errno == EINTR { continue }; throw TransferFailure.receiptUnavailable }
                guard count > 0 else { throw TransferFailure.receiptUnavailable }
                offset += count
            }
        }
        guard fsync(manifest) == 0 else { throw TransferFailure.receiptUnavailable }
        manifestBytes += data.count
    }

    private func issue(path: String, error: any Error) {
        issue(path: path, message: String(describing: error))
    }

    private func issue(path: String, message: String) {
        issueCount += 1
        if issues.count < 200 { issues.append(BackupIssue(path: path, message: message)) }
    }

    private func warn(_ message: String) {
        warningCount += 1
        if warnings.count < 200 { warnings.insert(message) }
    }

    private func emit(_ phase: String, path: String, force: Bool) {
        let now = ContinuousClock.now
        guard force || now - lastProgress > .milliseconds(150) else { return }
        lastProgress = now
        progress(BackupProgress(runID: plan.runID, phase: phase, path: path, copiedFiles: copied,
                                verifiedUnchangedFiles: unchanged, bytesCopied: bytes))
    }
}
