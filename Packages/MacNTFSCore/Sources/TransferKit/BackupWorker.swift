import CryptoKit
import Darwin
import DiskDomain
import Foundation

private extension BackupNode {
    init(_ value: stat) {
        self.init(device: value.st_dev, inode: value.st_ino, kind: value.st_mode & UInt16(S_IFMT))
    }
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
    private var manifestObservation: stat?
    private var journal = BackupManifest()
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
        try validateRegistration()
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
        try validateRegistration()
        try openManifest()
        defer { close(manifest) }
        guard !sourceIdentities.contains(where: { $0.node == receiptNode }) else { throw BackupFailure.unsupportedSource }
        let oldHeader = try readManifest(expectedSources: sourceIdentities)
        if let identity = plan.volumeIdentity, !identity.hasDurableIdentity { throw BackupFailure.reconnectIdentityUnavailable }
        try validateSources(sourceIdentities)
        try validateDestination()
        let common = try childDirectory(destination, name: "TernDrive Backups", create: oldHeader == nil)
        defer { close(common) }
        if oldHeader == nil {
            guard try TransferFS.entry(common, plan.job.id.uuidString) == nil else { throw BackupFailure.changedBackupRoot }
            try cancellation.check()
        }
        backupRoot = try childDirectory(common, name: plan.job.id.uuidString, create: oldHeader == nil)
        defer { close(backupRoot) }
        let directoryIdentity = FileIdentity(try TransferFS.info(backupRoot))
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
            }
        }
        // Bind the live root and marker before repairing a torn tail or committing a rebind.
        header = observed
        try validateSources()
        // Once a new private marker exists, finish its initial binding even
        // on late cancellation. A later run must never adopt an unbound root.
        try validateDestination(checkCancellation: oldHeader != nil)
        try repairManifestTail()
        if let oldHeader {
            if oldHeader != observed {
                try append(.init(schema: 2, header: nil, entry: nil, rebound: observed))
            }
        } else {
            for directory in [backupRoot, common, destination] {
                try validateRegistration()
                if fsync(directory) != 0 {
                    warn("Directory flush was unavailable; hardware persistence is not established.")
                }
            }
            try append(.init(schema: 2, header: observed, entry: nil))
        }

        var journalAvailable = true
        do {
            for (index, root) in roots.enumerated() {
                try walk(root, root: root, sourceURL: plan.job.sources[index], relative: "",
                         keyPrefix: "source-\(index + 1)", depth: 0)
            }
            try cancellation.check()
        } catch TransferFailure.cancelled {
            cancelled = true
        } catch TransferFailure.identityChanged where !plan.destination.registration.isCurrent(in: registry) {
            // The final destination check will record this loss exactly once.
        } catch TransferFailure.receiptUnavailable {
            journalAvailable = false
            issue(path: "Backup", error: TransferFailure.receiptUnavailable)
        } catch {
            issue(path: "Backup", error: error)
        }
        if journalAvailable {
            do {
                try journal.finish(validate: {
                    try validateSources()
                    try validateDestination(checkCancellation: false)
                    try validateManifest()
                }, flush: {
                    guard fsync(manifest) == 0 else { throw TransferFailure.receiptUnavailable }
                }, notify: { emit("Finished", path: "", force: true) })
            } catch {
                // Keep previously verified counts and cancellation evidence
                // even when the final sync or handoff observation fails.
                issue(path: "Backup", error: error)
                journalAvailable = false
            }
        }
        var receipt = BackupReceipt(runID: plan.runID, jobID: plan.job.id, copiedFiles: copied,
                                    verifiedUnchangedFiles: unchanged, bytesCopied: bytes, examinedFiles: examined,
                                    excludedPrivateDirectories: excludedPrivateDirectories,
                                    issues: issues, issueCount: issueCount, warnings: warnings.sorted(), warningCount: warningCount,
                                    cancelled: cancelled, manifestURL: manifestURL, backupDirectory: backupURL,
                                    directoryIdentity: directoryIdentity,
                                    registration: journalAvailable ? plan.destination.registration : nil)
        receipt.checkCompletion(in: registry, expected: plan.destination.registration)
        return receipt
    }

    private func validateRegistration() throws {
        guard plan.destination.registration.isCurrent(in: registry) else { throw TransferFailure.identityChanged }
    }

    private func validateDestination(checkCancellation: Bool = true) throws {
        if checkCancellation { try cancellation.check() }
        try validateRegistration()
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
        try validateRegistration()
    }

    private func createMarker() throws -> (digest: String, node: BackupNode) {
        let bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try validateRegistration()
        let descriptor = openat(backupRoot, markerName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw BackupFailure.invalidBackupMarker }
        defer { close(descriptor) }
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                try validateRegistration()
                let count = write(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0 { if errno == EINTR { continue }; throw TransferFS.failure("write backup identity") }
                guard count > 0 else { throw TransferFailure.receiptUnavailable }
                offset += count
            }
        }
        try validateRegistration()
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
        guard TransferPath.isComponent(name) else { throw BackupFailure.invalidManifest }
        try validateRegistration()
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

    private func directory(_ relative: String, create: Bool, checkCancellation: Bool = true) throws -> Int32 {
        try validateDestination(checkCancellation: checkCancellation)
        var current = dup(backupRoot)
        guard current >= 0 else { throw TransferFS.failure("duplicate backup root") }
        do {
            for name in try plan.destination.policy.validatedComponents(of: relative) {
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
            try validateRegistration()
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
        guard let byteCount = UInt64(exactly: observation.st_size) else { throw TransferFailure.sourceChanged }
        let (relative, parentPath) = try plan.destination.policy.backupPath(
            runID: plan.runID, key: key, leaf: name, byteCount: byteCount)
        emit("Checking source checksum", path: key, force: true)
        let digest = try hash(parent: parent, name: name, expected: observation)
        var reusable = false
        if let previous = journal.previous(for: key, sha256: digest, bytes: byteCount),
           let components = TransferPath.relativeComponents(previous.destination), let previousName = components.last {
            let relativeParent = components.dropLast().joined(separator: "/")
            do {
                let oldParent = try directory(relativeParent, create: false)
                defer { close(oldParent) }
                guard let oldInfo = try TransferFS.entry(oldParent, previousName), oldInfo.st_nlink == 1,
                      previous.matchesFile(BackupNode(oldInfo), size: UInt64(exactly: oldInfo.st_size)) else {
                    throw TransferFailure.identityChanged
                }
                emit("Verifying previous backup", path: key, force: true)
                if try hash(parent: oldParent, name: previousName, expected: oldInfo) == digest {
                    try validateVersion(relativeParent, parent: oldParent, name: previousName, expected: oldInfo)
                    reusable = true
                }
            } catch TransferFailure.cancelled { throw TransferFailure.cancelled }
            catch TransferFailure.receiptUnavailable { throw TransferFailure.receiptUnavailable }
            catch {
                // A missing, changed or unreadable old version is never removed or trusted.
                try validateDestination()
            }
        }
        // Only an unavailable previous copy may trigger a fresh version.
        // Replacement of the selected source must fail before dispatch.
        try cancellation.check()
        try validateSources()
        try validateManifest()
        guard let sourceNow = try TransferFS.entry(parent, name), sourceNow.st_nlink == 1,
              TransferFS.sameContentObservation(observation, sourceNow) else { throw TransferFailure.sourceChanged }
        if reusable {
            unchanged += 1
            return
        }
        try journal.checkCapacity(key: key, destination: relative, sha256: digest, bytes: byteCount)
        let target = try directory(parentPath, create: true)
        defer { close(target) }
        let targetURL = backupURL.appendingPathComponent(parentPath)
        let captured = TransferDestination(directory: targetURL, registration: plan.destination.registration,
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
        }, checkpoint: checkpoint, backupSource: .init(parent: FileIdentity(try TransferFS.info(parent)),
                                                      file: observation, sha256: digest)).run()
        guard !receipt.cancelled else { throw TransferFailure.cancelled }
        guard receipt.copiedFiles == 1, receipt.failedItems == 0,
              receipt.recentItems.last(where: { $0.outcome == .copied })?.sha256 == digest else {
            throw receipt.recentItems.last?.failure ?? TransferFailure.verificationFailed
        }
        for warning in receipt.recentItems.flatMap(\.warnings) { warn(warning) }
        let final: stat
        do {
            try validateDestination()
            try validateSources()
            guard let observed = try TransferFS.entry(target, name), observed.st_nlink == 1,
                  UInt64(exactly: observed.st_size) == byteCount,
                  try hash(parent: target, name: name, expected: observed) == digest,
                  let sourceNow = try TransferFS.entry(parent, name),
                  TransferFS.sameContentObservation(observation, sourceNow) else { throw TransferFailure.sourceChanged }
            final = observed
        } catch TransferFailure.cancelled {
            // The transfer has already published the file. Do not force a
            // potentially long second read after cancellation or count a
            // version for which no durable manifest entry exists.
            issue(path: relative, message: "The file was copied before cancellation but was not verified in the backup manifest. The copy was kept.")
            throw TransferFailure.cancelled
        }
        try validateVersion(parentPath, parent: target, name: name, expected: final)
        let entry = BackupEntry(key: key, destination: relative, destinationNode: BackupNode(final),
                                sha256: digest, bytes: byteCount)
        try append(.init(schema: 2, header: nil, entry: entry))
        try validateVersion(parentPath, parent: target, name: name, expected: final)
        copied += 1
        bytes += entry.bytes
        try cancellation.check()
    }

    /// An open parent can still reach a version after its path was moved out of the backup.
    private func validateVersion(_ path: String, parent: Int32, name: String, expected: stat) throws {
        // Finish observing an already verified publication even on late cancellation.
        let current = try directory(path, create: false, checkCancellation: false)
        defer { close(current) }
        guard FileIdentity(try TransferFS.info(current)) == FileIdentity(try TransferFS.info(parent)),
              let named = try TransferFS.entry(current, name), named.st_nlink == 1,
              TransferFS.sameContentObservation(expected, named) else { throw TransferFailure.identityChanged }
    }

    private func validateSources() throws {
        guard let header else { throw BackupFailure.invalidManifest }
        try validateSources(header.sources)
    }

    private func validateSources(_ sources: [BackupSourceRoot]) throws {
        for source in sources {
            let descriptor = try TransferFS.directory(URL(fileURLWithPath: source.path))
            defer { close(descriptor) }
            guard BackupNode(try TransferFS.info(descriptor)) == source.node else { throw BackupFailure.changedSourceRoot }
        }
    }

    private func hash(parent: Int32, name: String, expected: stat) throws -> String {
        try validateRegistration()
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
            guard isPrivateManifest(info), flock(manifest, LOCK_EX | LOCK_NB) == 0 else {
                throw TransferFailure.receiptUnavailable
            }
            manifestObservation = info
            guard fsync(root) == 0 else { throw TransferFailure.receiptUnavailable }
        } catch {
            close(manifest)
            manifest = -1
            throw error
        }
    }

    private func isPrivateManifest(_ info: stat) -> Bool {
        info.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG) && info.st_uid == getuid() &&
            info.st_nlink == 1 && info.st_mode & 0o777 == 0o600
    }

    /// The advisory lock stays with the descriptor across renames. Resolve the name
    /// afresh and advance the saved stamp only after our own writes or truncation.
    @discardableResult
    private func validateManifest(afterMutationTo size: off_t? = nil) throws -> stat {
        do {
            let root = try TransferFS.directory(receiptDirectory)
            defer { close(root) }
            let current = try TransferFS.info(manifest)
            guard let prior = manifestObservation, FileIdentity(prior) == FileIdentity(current),
                  BackupNode(try TransferFS.info(root)) == receiptNode,
                  let named = try TransferFS.entry(root, manifestURL.lastPathComponent),
                  isPrivateManifest(current), isPrivateManifest(named),
                  TransferFS.sameContentObservation(current, named) else { throw TransferFailure.receiptUnavailable }
            if let size {
                guard current.st_size == size else { throw TransferFailure.receiptUnavailable }
                manifestObservation = current
            } else {
                guard TransferFS.sameContentObservation(prior, current) else { throw TransferFailure.receiptUnavailable }
            }
            return current
        } catch {
            // Stop the whole scan on journal loss, including errors while resolving its parent.
            throw TransferFailure.receiptUnavailable
        }
    }

    private func readManifest(expectedSources: [BackupSourceRoot]) throws -> BackupHeader? {
        let before = try validateManifest()
        guard let size = Int(exactly: before.st_size), size >= 0, size <= BackupManifest.maximumBytes else {
            throw BackupFailure.manifestTooLarge
        }
        var bytes = Data(count: size)
        let readCount = bytes.withUnsafeMutableBytes { pread(manifest, $0.baseAddress, $0.count, 0) }
        guard readCount == size else { throw TransferFailure.receiptUnavailable }
        let parsed = try BackupManifest.decode(bytes)
        if let header = parsed.header {
            guard header.sources == expectedSources else { throw BackupFailure.changedSourceRoot }
            guard header.jobID == plan.job.id else { throw BackupFailure.invalidManifest }
        }
        try cancellation.check()
        try validateRegistration()
        try validateManifest()
        journal = parsed
        return parsed.header
    }

    private func repairManifestTail() throws {
        let end = off_t(journal.committedBytes)
        let current = try validateManifest()
        guard current.st_size > end else { return }
        try validateRegistration()
        guard ftruncate(manifest, end) == 0 else { throw TransferFailure.receiptUnavailable }
        try validateManifest(afterMutationTo: end)
        guard fsync(manifest) == 0 else { throw TransferFailure.receiptUnavailable }
        try validateManifest()
    }

    private func append(_ line: BackupManifestLine) throws {
        let descriptor = manifest
        let start = journal.committedBytes
        try journal.append(line) { data in
            try validateDestination(checkCancellation: false)
            try data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    try validateRegistration()
                    guard try validateManifest().st_size == off_t(start + offset) else {
                        throw TransferFailure.receiptUnavailable
                    }
                    let count = write(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                    if count < 0 { if errno == EINTR { continue }; throw TransferFailure.receiptUnavailable }
                    guard count > 0 else { throw TransferFailure.receiptUnavailable }
                    offset += count
                    try validateManifest(afterMutationTo: off_t(start + offset))
                }
            }
            guard fsync(descriptor) == 0 else { throw TransferFailure.receiptUnavailable }
            try validateManifest()
        }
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
