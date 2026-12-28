import Darwin
import Foundation

/// Runs ordinary-user backup work on a dedicated blocking queue.
public actor BackupCoordinator {
    private static let queue = DispatchQueue(label: "TernDrive.BackupIO", qos: .utility)
    private let receiptDirectory: URL
    private let registry: TransferMountRegistry
    private var running: [UUID: TransferCancellation] = [:]
    private let checkpoint: TransferCheckpointHandler
    private var observedJobs: BackupJobStore.Observation?
    private var jobsBusy = false
    private var jobsNeedReload = false

    public init(receiptDirectory: URL, mountRegistry: TransferMountRegistry) {
        self.receiptDirectory = receiptDirectory
        registry = mountRegistry
        checkpoint = { _ in }
    }

    init(receiptDirectory: URL, mountRegistry: TransferMountRegistry,
         checkpoint: @escaping TransferCheckpointHandler) {
        self.receiptDirectory = receiptDirectory
        registry = mountRegistry
        self.checkpoint = checkpoint
    }

    /// Runs one job at a time. Cancellation preserves already verified files and their manifest entries.
    public func run(_ plan: BackupPlan,
                    progress: @escaping @Sendable (BackupProgress) -> Void = { _ in }) async throws -> BackupReceipt {
        guard running.isEmpty else { throw TransferFailure.alreadyRunning }
        let cancellation = TransferCancellation()
        running[plan.runID] = cancellation
        defer { running[plan.runID] = nil }
        let directory = receiptDirectory, registry = registry, checkpoint = checkpoint
        var receipt: BackupReceipt = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.queue.async {
                    continuation.resume(with: Result {
                        try BackupWorker(plan: plan, receiptDirectory: directory, registry: registry,
                                         cancellation: cancellation, progress: progress, checkpoint: checkpoint).run()
                    })
                }
            }
        } onCancel: { cancellation.cancel() }
        // Cancellation after completion cannot change an already synced result.
        receipt.checkCompletion(in: registry, expected: plan.destination.registration)
        return receipt
    }

    public func cancel(runID: UUID) { running[runID]?.cancel() }

    /// Revalidates the current attachment and captured backup directory before Finder access.
    public func validatedDirectory(for receipt: BackupReceipt, destination: TransferDestination) async throws -> URL {
        let registry = registry
        guard let registration = receipt.registration, registration == destination.registration else {
            throw TransferFailure.identityChanged
        }
        let directory: URL = try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(with: Result {
                    guard registration.isCurrent(in: registry) else { throw TransferFailure.identityChanged }
                    let root = try TransferFS.directory(destination.directory)
                    defer { close(root) }
                    let backup = try TransferFS.directory(receipt.backupDirectory)
                    defer { close(backup) }
                    guard FileIdentity(try TransferFS.info(root)) == destination.identity,
                          FileIdentity(try TransferFS.info(backup)) == receipt.directoryIdentity,
                          FilesystemIdentity(try TransferFS.filesystem(root)) == destination.filesystem,
                          FilesystemIdentity(try TransferFS.filesystem(backup)) == destination.filesystem,
                          registration.isCurrent(in: registry) else { throw TransferFailure.identityChanged }
                    return receipt.backupDirectory
                })
            }
        }
        guard registration.isCurrent(in: registry) else { throw TransferFailure.identityChanged }
        return directory
    }

    /// Loads only bounded saved job definitions; no backup starts automatically.
    public func loadJobs() async throws -> [BackupJob] {
        guard !jobsBusy else { throw TransferFailure.alreadyRunning }
        jobsBusy = true
        jobsNeedReload = true
        defer { jobsBusy = false }
        let store = BackupJobStore(directory: receiptDirectory, expected: observedJobs)
        let (jobs, observation) = try await Self.onQueue { try store.load() }
        observedJobs = observation
        jobsNeedReload = false
        return jobs
    }

    /// Without a prior observation only an exclusive first publication is permitted.
    public func saveJobs(_ jobs: [BackupJob]) async throws {
        guard !jobsBusy else { throw TransferFailure.alreadyRunning }
        guard !jobsNeedReload else { throw TransferFailure.identityChanged }
        jobsBusy = true
        defer { jobsBusy = false }
        let store = BackupJobStore(directory: receiptDirectory, expected: observedJobs)
        do {
            observedJobs = try await Self.onQueue { try store.save(BackupJobList.encode(jobs)) }
        } catch {
            if error is BackupJobStoreError || (error as? TransferFailure) == .identityChanged {
                jobsNeedReload = true
            }
            throw error
        }
    }

    private static func onQueue<Value: Sendable>(_ action: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: action)) }
        }
    }
}

/// Only the coordinator's blocking queue uses these descriptor-relative operations.
private struct BackupJobStore: Sendable {
    let directory: URL
    let expected: Observation?
    private static let name = "backup-jobs.json"

    struct Observation: Sendable {
        let root: FileIdentity
        let file: Stamp?
    }

    struct Stamp: Equatable, Sendable {
        let identity: FileIdentity
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ info: stat) {
            identity = FileIdentity(info)
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private func openDirectory(create: Bool) throws -> Int32 {
        guard getuid() != 0, geteuid() == getuid() else { throw TransferFailure.privilegedProcess }
        let parts = try TransferPath.directoryComponents(directory)
        guard !parts.isEmpty else { throw TransferFailure.invalidPath }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var descriptor = open("/", flags)
        guard descriptor >= 0 else { throw TransferFailure.receiptUnavailable }
        do {
            for part in parts {
                var next = openat(descriptor, part, flags)
                if next < 0, errno == ENOENT, create, expected == nil {
                    if mkdirat(descriptor, part, 0o700) == 0 {
                        guard fsync(descriptor) == 0 else { throw TransferFailure.receiptUnavailable }
                    } else if errno != EEXIST { throw TransferFailure.receiptUnavailable }
                    next = openat(descriptor, part, flags)
                }
                guard next >= 0 else { throw TransferFailure.identityChanged }
                close(descriptor)
                descriptor = next
            }
            let info = try TransferFS.info(descriptor)
            // Older Backups directories can be 0755. No other user may write one.
            guard info.st_uid == getuid(), info.st_mode & 0o022 == 0,
                  expected == nil || expected?.root == FileIdentity(info) else { throw TransferFailure.identityChanged }
            return descriptor
        } catch { close(descriptor); throw error }
    }

    private func validateRoot(_ root: Int32) throws {
        let current = try openDirectory(create: false)
        defer { close(current) }
        guard FileIdentity(try TransferFS.info(root)) == FileIdentity(try TransferFS.info(current)) else {
            throw TransferFailure.identityChanged
        }
    }

    private static func safe(_ info: stat) -> Bool {
        info.st_uid == getuid() && info.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG) &&
            info.st_mode & 0o7777 == 0o600 && info.st_nlink == 1 &&
            info.st_size >= 0 && info.st_size <= BackupJobList.maximumBytes
    }

    private func checkedFile(_ descriptor: Int32, named name: String, in root: Int32) throws -> Stamp {
        let opened = try TransferFS.info(descriptor)
        guard Self.safe(opened), let named = try TransferFS.entry(root, name), Self.safe(named),
              TransferFS.sameContentObservation(opened, named) else { throw TransferFailure.identityChanged }
        return Stamp(opened)
    }

    private func readBytes(_ descriptor: Int32, count: Int) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { raw in
            var offset = 0
            while offset < raw.count {
                let length = pread(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset, off_t(offset))
                if length < 0, errno == EINTR { continue }
                guard length > 0 else { throw TransferFailure.receiptUnavailable }
                offset += length
            }
        }
        return data
    }

    private func verify(_ bytes: Data, descriptor: Int32, identity: FileIdentity,
                        named name: String, in root: Int32) throws -> Stamp {
        let stamp = try checkedFile(descriptor, named: name, in: root)
        guard stamp.identity == identity, stamp.size == bytes.count,
              try readBytes(descriptor, count: bytes.count) == bytes else { throw TransferFailure.identityChanged }
        try validateRoot(root)
        guard try checkedFile(descriptor, named: name, in: root) == stamp else { throw TransferFailure.identityChanged }
        return stamp
    }

    func load() throws -> ([BackupJob], Observation) {
        let root = try openDirectory(create: true)
        defer { close(root) }
        let identity = FileIdentity(try TransferFS.info(root))
        guard let named = try TransferFS.entry(root, Self.name) else {
            try validateRoot(root)
            guard try TransferFS.entry(root, Self.name) == nil else { throw TransferFailure.identityChanged }
            return ([], Observation(root: identity, file: nil))
        }
        guard Self.safe(named) else { throw BackupFailure.invalidJob }
        let descriptor = openat(root, Self.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw TransferFailure.identityChanged }
        defer { close(descriptor) }
        let original = try checkedFile(descriptor, named: Self.name, in: root)
        guard original == Stamp(named) else { throw TransferFailure.identityChanged }
        let data = try readBytes(descriptor, count: Int(original.size))
        let jobs = try BackupJobList.decode(data)
        try validateRoot(root)
        guard try checkedFile(descriptor, named: Self.name, in: root) == original else {
            throw TransferFailure.identityChanged
        }
        return (jobs, Observation(root: identity, file: original))
    }

    func save(_ bytes: Data) throws -> Observation {
        let root = try openDirectory(create: true)
        defer { close(root) }
        let identity = FileIdentity(try TransferFS.info(root))
        // Hold the previous inode across replacement to serialize cooperating writers.
        let prior = expected?.file
        var locked: Int32 = -1
        defer { if locked >= 0 { close(locked) } }
        if let prior {
            guard let current = try TransferFS.entry(root, Self.name), Self.safe(current), Stamp(current) == prior else {
                throw TransferFailure.identityChanged
            }
            locked = openat(root, Self.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard locked >= 0, flock(locked, LOCK_EX | LOCK_NB) == 0,
                  try checkedFile(locked, named: Self.name, in: root) == prior else { throw TransferFailure.identityChanged }
        } else if try TransferFS.entry(root, Self.name) != nil {
            throw TransferFailure.identityChanged
        }

        let temporary = ".backup-jobs-\(UUID().uuidString).partial"
        let descriptor = openat(root, temporary, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw TransferFailure.receiptUnavailable }
        var published = false
        defer {
            if !published, let opened = try? TransferFS.info(descriptor), Self.safe(opened),
               let named = try? TransferFS.entry(root, temporary), Self.safe(named),
               FileIdentity(opened) == FileIdentity(named) { unlinkat(root, temporary, 0) }
            close(descriptor)
        }
        let created = try checkedFile(descriptor, named: temporary, in: root)
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw TransferFailure.receiptUnavailable }
        try bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = write(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw TransferFailure.receiptUnavailable }
                offset += count
            }
        }
        guard fsync(descriptor) == 0 else { throw TransferFailure.receiptUnavailable }
        let staged = try verify(bytes, descriptor: descriptor, identity: created.identity, named: temporary, in: root)
        if let prior {
            guard try checkedFile(locked, named: Self.name, in: root) == prior else { throw TransferFailure.identityChanged }
            guard renameat(root, temporary, root, Self.name) == 0 else { throw TransferFailure.receiptUnavailable }
        } else if renameatx_np(root, temporary, root, Self.name, UInt32(RENAME_EXCL)) != 0 {
            throw errno == EEXIST ? TransferFailure.identityChanged : TransferFailure.receiptUnavailable
        }
        published = true
        do {
            guard fsync(root) == 0 else { throw BackupJobStoreError.publicationUncertain }
            // A rename can change ctime. Compare the published name to the still-open
            // staged file and verify the bytes before returning a new observation.
            let final = try verify(bytes, descriptor: descriptor, identity: staged.identity, named: Self.name, in: root)
            return Observation(root: identity, file: final)
        } catch { throw BackupJobStoreError.publicationUncertain }
    }
}
