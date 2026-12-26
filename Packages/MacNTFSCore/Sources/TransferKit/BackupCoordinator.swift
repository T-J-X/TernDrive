import Darwin
import Foundation

/// Runs ordinary-user backup work on a dedicated blocking queue.
public actor BackupCoordinator {
    private static let queue = DispatchQueue(label: "TernDrive.BackupIO", qos: .utility)
    private let receiptDirectory: URL
    private let registry: TransferMountRegistry
    private var running: [UUID: TransferCancellation] = [:]
    private let checkpoint: TransferCheckpointHandler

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
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.queue.async {
                    continuation.resume(with: Result {
                        try BackupWorker(plan: plan, receiptDirectory: directory, registry: registry,
                                         cancellation: cancellation, progress: progress, checkpoint: checkpoint).run()
                    })
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    public func cancel(runID: UUID) { running[runID]?.cancel() }

    /// Revalidates the current attachment and captured backup directory before Finder access.
    public func validatedDirectory(for receipt: BackupReceipt, destination: TransferDestination) async throws -> URL {
        let registry = registry
        return try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(with: Result {
                    guard registry.contains(destination.mount) else { throw TransferFailure.identityChanged }
                    let root = try TransferFS.directory(destination.directory)
                    defer { close(root) }
                    let backup = try TransferFS.directory(receipt.backupDirectory)
                    defer { close(backup) }
                    guard FileIdentity(try TransferFS.info(root)) == destination.identity,
                          FileIdentity(try TransferFS.info(backup)) == receipt.directoryIdentity,
                          FilesystemIdentity(try TransferFS.filesystem(backup)) == destination.filesystem,
                          registry.contains(destination.mount) else { throw TransferFailure.identityChanged }
                    return receipt.backupDirectory
                })
            }
        }
    }

    /// Loads only bounded saved job definitions; no backup starts automatically.
    public func loadJobs() async throws -> [BackupJob] {
        let directory = receiptDirectory
        return try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(with: Result {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let root = try TransferFS.directory(directory)
                    defer { close(root) }
                    let descriptor = openat(root, "backup-jobs.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    if descriptor < 0, errno == ENOENT { return [] }
                    guard descriptor >= 0 else { throw TransferFailure.receiptUnavailable }
                    defer { close(descriptor) }
                    let info = try TransferFS.info(descriptor)
                    guard info.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG), info.st_uid == getuid(),
                          info.st_size >= 0, info.st_size <= 1_048_576 else { throw BackupFailure.invalidJob }
                    var data = Data(count: Int(info.st_size))
                    let count = data.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
                    guard count == data.count else { throw TransferFailure.receiptUnavailable }
                    let jobs = try JSONDecoder().decode([BackupJob].self, from: data)
                    guard jobs.count <= 100, Set(jobs.map(\.id)).count == jobs.count,
                          jobs.allSatisfy({ !$0.sources.isEmpty && $0.sources.count <= 32 }) else { throw BackupFailure.invalidJob }
                    return jobs
                })
            }
        }
    }

    /// Atomically saves manual job definitions in the user's local receipt directory.
    public func saveJobs(_ jobs: [BackupJob]) async throws {
        guard jobs.count <= 100 else { throw BackupFailure.invalidJob }
        let directory = receiptDirectory
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            Self.queue.async {
                continuation.resume(with: Result {
                    let data = try JSONEncoder().encode(jobs)
                    guard data.count <= 1_048_576 else { throw BackupFailure.invalidJob }
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let root = try TransferFS.directory(directory)
                    defer { close(root) }
                    let temporary = ".backup-jobs-\(UUID().uuidString).partial"
                    let descriptor = openat(root, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                    guard descriptor >= 0 else { throw TransferFailure.receiptUnavailable }
                    defer { close(descriptor); unlinkat(root, temporary, 0) }
                    try data.withUnsafeBytes { raw in
                        var offset = 0
                        while offset < raw.count {
                            let count = write(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                            if count < 0, errno == EINTR { continue }
                            guard count > 0 else { throw TransferFailure.receiptUnavailable }
                            offset += count
                        }
                    }
                    guard fsync(descriptor) == 0,
                          renameat(root, temporary, root, "backup-jobs.json") == 0,
                          fsync(root) == 0 else { throw TransferFailure.receiptUnavailable }
                })
            }
        }
    }
}
