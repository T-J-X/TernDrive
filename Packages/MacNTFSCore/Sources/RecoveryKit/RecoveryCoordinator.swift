import Darwin
import DiskDomain
import Foundation
import Synchronization
import TransferKit

private final class RecoveryCancellation: Sendable {
    private let value = Mutex(false)
    func cancel() { value.withLock { $0 = true } }
    var requested: Bool { value.withLock { $0 } }
}

/// Owns one ordinary-user carving process and retained image/output handles until the worker exits.
public actor RecoveryCoordinator {
    private static let queue = DispatchQueue(label: "TernDrive.RecoveryIO", qos: .utility)
    private let registry: TransferMountRegistry
    private let provider: RecoveryProvider
    private var jobs: [UUID: RecoveryCancellation] = [:]
    private var outputCapture: (value: RecoveryOutputFolder, descriptor: Int32)?
    private var capturing = false
    private var captureGeneration = UUID()
    private let outputEpoch = UUID()

    public init(mountRegistry: TransferMountRegistry) { registry = mountRegistry; provider = .production }
    init(mountRegistry: TransferMountRegistry, provider: RecoveryProvider) { registry = mountRegistry; self.provider = provider }
    deinit {
        if let descriptor = outputCapture?.descriptor { Self.queue.async { close(descriptor) } }
    }

    /// Captures a writable native folder, including the user's internal Mac volume, for ordinary file output only.
    public func captureOutputFolder(_ url: URL) async throws -> RecoveryOutputFolder {
        guard jobs.isEmpty, !capturing else { throw RecoveryFailure.alreadyRunning }
        capturing = true; let generation = UUID(); captureGeneration = generation
        defer { capturing = false }
        let epoch = outputEpoch
        let captured: (RecoveryOutputFolder, Int32) = try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(with: Result {
                    guard getuid() != 0, geteuid() == getuid() else { throw RecoveryFailure.privilegedProcess }
                    let descriptor = try RecoveryFS.directory(url)
                    do {
                        let fs = try RecoveryFS.filesystem(descriptor), token = UUID()
                        let disk = DiskIdentity(helperEpoch: epoch, attachmentID: token, generation: 1, bsdName: "recovery-output")
                        let mount = MountIdentity(mountID: token, generation: 1, disk: disk, filesystemID: RecoveryFS.filesystemID(fs),
                                                  mountPath: RecoveryFS.mountPath(fs), accessMode: .readWrite, ownerUserID: getuid())
                        _ = try RecoveryFS.validateDestination(descriptor, mount: mount)
                        return (RecoveryOutputFolder(id: token, directory: url, mount: mount), descriptor)
                    } catch { close(descriptor); throw error }
                })
            }
        }
        guard captureGeneration == generation else { await closeDescriptor(captured.1); throw RecoveryFailure.cancelled }
        let old = outputCapture?.descriptor
        outputCapture = (captured.0, captured.1)
        if let old { await closeDescriptor(old) }
        return captured.0
    }

    public func releaseOutputFolder() async {
        guard jobs.isEmpty else { return }
        captureGeneration = UUID()
        let old = outputCapture?.descriptor; outputCapture = nil
        if let old { await closeDescriptor(old) }
    }

    private func closeDescriptor(_ descriptor: Int32) async {
        await withCheckedContinuation { continuation in Self.queue.async { close(descriptor); continuation.resume() } }
    }

    /// Presence, protected ownership, exact hash and personal signature are all required.
    /// In-process native Swift recovery is always available.
    public func providerAvailable() async -> Bool {
        RecoveryProviderIdentity.qualifiedSHA256 != nil
    }

    public func run(_ request: RecoveryRequest, progress: @escaping @Sendable (RecoveryProgress) -> Void = { _ in }) async throws -> RecoveryReceipt {
        guard jobs.isEmpty, !capturing else { throw RecoveryFailure.alreadyRunning }
        let retainedOutput: Int32?
        if let token = request.outputCaptureID {
            guard let outputCapture, outputCapture.value.id == token,
                  outputCapture.value.directory == request.destinationDirectory, outputCapture.value.mount == request.destinationMount else {
                throw RecoveryFailure.destinationChanged
            }
            retainedOutput = outputCapture.descriptor
        } else { retainedOutput = nil }
        let cancellation = RecoveryCancellation(); jobs[request.id] = cancellation
        defer { jobs[request.id] = nil }
        let registry = registry, provider = provider
        do {
            let worker = RecoveryWorker(request: request, registry: registry, provider: provider, cancellation: cancellation,
                                       progress: progress, retainedOutput: retainedOutput)
            let result: RecoveryReceipt = try await withTaskCancellationHandler {
                try await worker.run()
            } onCancel: { cancellation.cancel() }
            await releaseUsedCapture(request.outputCaptureID)
            return result
        } catch {
            await releaseUsedCapture(request.outputCaptureID)
            throw error
        }
    }

    private func releaseUsedCapture(_ id: UUID?) async {
        guard let id, let outputCapture, outputCapture.value.id == id else { return }
        self.outputCapture = nil
        await closeDescriptor(outputCapture.descriptor)
    }

    public func cancel(jobID: UUID) { jobs[jobID]?.cancel() }

    /// Finder access requires the original current attachment, filesystem and output-directory inode.
    public func validatedDirectory(for receipt: RecoveryReceipt) async throws -> URL {
        let registry = registry
        return try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(with: Result {
                    guard !receipt.requiresDiscoveryRegistry || registry.contains(receipt.destinationMount) else { throw RecoveryFailure.destinationChanged }
                    let root = try RecoveryFS.directory(receipt.directory); defer { close(root) }
                    _ = try RecoveryFS.validateDestination(root, mount: receipt.destinationMount)
                    let metadata = try RecoveryFS.info(root)
                    guard UInt64(UInt32(bitPattern: metadata.st_dev)) == receipt.directoryDevice, metadata.st_ino == receipt.directoryInode,
                          !receipt.requiresDiscoveryRegistry || registry.contains(receipt.destinationMount) else { throw RecoveryFailure.destinationChanged }
                    return receipt.directory
                })
            }
        }
    }
}

private final class CandidateWriter: Sendable {
    let outputFD: Int32
    private final class State {
        var dirIndex = 1
        var currentDirFD: Int32 = -1
        var filesInCurrentDir = 0
        var totalFiles = 0
        var totalBytes: UInt64 = 0
    }
    private let state = Mutex(State())

    init(outputFD: Int32) throws {
        self.outputFD = outputFD
        try openDirectory(index: 1)
    }

    deinit {
        let fd = state.withLock { s -> Int32 in
            let fd = s.currentDirFD
            s.currentDirFD = -1
            return fd
        }
        if fd >= 0 { close(fd) }
    }

    private func openDirectory(index: Int) throws {
        try state.withLock { s in
            if s.currentDirFD >= 0 {
                close(s.currentDirFD)
                s.currentDirFD = -1
            }
            let dirName = "recovered.\(index)"
            if mkdirat(outputFD, dirName, 0o700) != 0 && errno != EEXIST {
                throw RecoveryFailure.io(errno)
            }
            let fd = openat(outputFD, dirName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw RecoveryFailure.io(errno) }
            s.dirIndex = index
            s.currentDirFD = fd
            s.filesInCurrentDir = 0
        }
    }

    func writeCandidate(_ candidate: ParallelFileCarver.CarvedCandidate) throws {
        var targetFD: Int32 = -1
        try state.withLock { s in
            guard s.totalFiles < RecoveryLimits.maximumCandidateFiles else {
                throw RecoveryFailure.outputLimit
            }
            if s.filesInCurrentDir >= 1000 {
                s.dirIndex += 1
                guard s.dirIndex <= 1024 else { throw RecoveryFailure.outputLimit }
                if s.currentDirFD >= 0 { close(s.currentDirFD); s.currentDirFD = -1 }
                let dirName = "recovered.\(s.dirIndex)"
                if mkdirat(outputFD, dirName, 0o700) != 0 && errno != EEXIST {
                    throw RecoveryFailure.io(errno)
                }
                let fd = openat(outputFD, dirName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { throw RecoveryFailure.io(errno) }
                s.currentDirFD = fd
                s.filesInCurrentDir = 0
            }
            targetFD = s.currentDirFD
        }

        let hexOffset = String(format: "%08llx", candidate.offsetInSource)
        let fileName = "rec_\(hexOffset).\(candidate.kind.rawValue)"
        let fd = openat(targetFD, fileName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RecoveryFailure.io(errno) }
        defer { close(fd) }

        try candidate.data.withUnsafeBytes { raw in
            var written = 0
            let count = raw.count
            while written < count {
                let bytesWritten = write(fd, raw.baseAddress!.advanced(by: written), count - written)
                if bytesWritten < 0 {
                    if errno == EINTR { continue }
                    throw RecoveryFailure.io(errno)
                }
                guard bytesWritten > 0 else { throw RecoveryFailure.io(errno) }
                written += bytesWritten
            }
        }
        guard fsync(fd) == 0 else { throw RecoveryFailure.io(errno) }

        state.withLock { s in
            s.filesInCurrentDir += 1
            s.totalFiles += 1
            s.totalBytes += candidate.byteCount
        }
    }

    var totalFiles: Int {
        state.withLock { $0.totalFiles }
    }

    var totalBytes: UInt64 {
        state.withLock { $0.totalBytes }
    }
}

private struct RecoveryWorker {
    let request: RecoveryRequest
    let registry: TransferMountRegistry
    let provider: RecoveryProvider
    let cancellation: RecoveryCancellation
    let progress: @Sendable (RecoveryProgress) -> Void
    let retainedOutput: Int32?
    private var registryCurrent: Bool { retainedOutput != nil || registry.contains(request.destinationMount) }

    func run() async throws -> RecoveryReceipt {
        guard getuid() != 0, getuid() == geteuid() else { throw RecoveryFailure.privilegedProcess }
        guard !cancellation.requested else { throw RecoveryFailure.cancelled }
        guard RecoveryProviderIdentity.qualifiedSHA256 != nil else { throw RecoveryFailure.providerUnavailable }
        let source = try RecoveryFS.source(request.sourceImage); defer { close(source) }
        let sourceStamp = RecoveryFileStamp(try RecoveryFS.info(source))
        let sourceFS = try RecoveryFS.filesystem(source)
        guard registryCurrent else { throw RecoveryFailure.destinationChanged }
        let destination: Int32
        if let retainedOutput {
            destination = dup(retainedOutput)
            guard destination >= 0 else { throw RecoveryFailure.destinationChanged }
        } else { destination = try RecoveryFS.directory(request.destinationDirectory) }
        defer { close(destination) }
        guard parentStillNamed(destination) else { throw RecoveryFailure.destinationChanged }
        let destinationFS = try RecoveryFS.validateDestination(destination, mount: request.destinationMount)
        guard RecoveryFS.filesystemID(sourceFS) != RecoveryFS.filesystemID(destinationFS) else { throw RecoveryFailure.sameFilesystem }
        let (available, overflow) = UInt64(destinationFS.f_bavail).multipliedReportingOverflow(by: UInt64(destinationFS.f_bsize))
        guard !overflow, available >= UInt64(sourceStamp.size) else { throw RecoveryFailure.insufficientSpace }
        guard !cancellation.requested, registryCurrent else { throw RecoveryFailure.cancelled }
        let name = "TernDrive Recovery " + request.id.uuidString
        guard mkdirat(destination, name, 0o700) == 0 else { throw RecoveryFailure.io(errno) }
        let output = openat(destination, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard output >= 0 else { throw RecoveryFailure.io(errno) }; defer { close(output) }
        let outputInfo = try RecoveryFS.info(output)
        guard outputInfo.st_uid == getuid(), outputInfo.st_mode & 0o077 == 0 else { throw RecoveryFailure.destinationChanged }
        _ = try RecoveryFS.validateDestination(output, mount: request.destinationMount)

        let imageBytes = UInt64(sourceStamp.size)
        var scanError: (any Error)?
        var candidateWriter: CandidateWriter?
        do {
            let writer = try CandidateWriter(outputFD: output)
            candidateWriter = writer
            _ = try await ParallelFileCarver.carveStream(
                fromDescriptor: source,
                totalBytes: imageBytes,
                allowedKinds: request.allowedKinds,
                jobID: request.id,
                cancellation: { [cancellation] in cancellation.requested || !self.registryCurrent || !self.parentStillNamed(destination) },
                progress: progress,
                bufferResults: false,
                onCandidate: { candidate in
                    guard self.registryCurrent, self.parentStillNamed(destination) else {
                        throw RecoveryFailure.destinationChanged
                    }
                    guard !cancellation.requested else {
                        throw RecoveryFailure.cancelled
                    }
                    try writer.writeCandidate(candidate)
                }
            )
        } catch {
            scanError = error
        }

        let sourceUnchanged = (try? RecoveryFileStamp(RecoveryFS.info(source))) == sourceStamp
        var namedOutput = stat()
        let directoryStillNamed = fstatat(destination, name, &namedOutput, AT_SYMLINK_NOFOLLOW) == 0
            && namedOutput.st_dev == outputInfo.st_dev && namedOutput.st_ino == outputInfo.st_ino && namedOutput.st_mode & S_IFMT == S_IFDIR
        let current = directoryStillNamed && parentStillNamed(destination) && registryCurrent && (try? RecoveryFS.validateDestination(output, mount: request.destinationMount)) != nil
        let counts = current ? try? RecoveryFS.countCandidates(output) : nil
        let wasCancelled = cancellation.requested || (scanError is CancellationError) || (scanError as? RecoveryFailure == .cancelled)
        let complete = current && sourceUnchanged && scanError == nil && counts != nil && !wasCancelled

        let issue: String?
        if !current { issue = "The destination disconnected or changed. Existing output was preserved; no cleanup ran on a replacement mount." }
        else if !sourceUnchanged { issue = "The source image changed while it was being scanned. These candidates are a partial result." }
        else if wasCancelled { issue = "Recovery was cancelled. Completed candidates and any partial current file were preserved." }
        else if let err = scanError { issue = "Recovery encountered an error: \(err.localizedDescription). Existing candidates were preserved." }
        else if !complete { issue = "The worker did not complete a verified scan. Existing candidates were preserved; no scan was resumed automatically." }
        else { issue = nil }

        let receipt = RecoveryReceipt(jobID: request.id, destinationMount: request.destinationMount,
                                      directory: request.destinationDirectory.appending(path: name, directoryHint: .isDirectory),
                                      candidateFiles: counts?.files ?? candidateWriter?.totalFiles ?? 0,
                                      candidateBytes: counts?.bytes ?? candidateWriter?.totalBytes ?? 0,
                                      scanCompleted: complete, cancelled: wasCancelled, sourceObservationUnchanged: sourceUnchanged,
                                      issue: issue, directoryDevice: UInt64(UInt32(bitPattern: outputInfo.st_dev)), directoryInode: outputInfo.st_ino,
                                      requiresDiscoveryRegistry: retainedOutput == nil)
        if current { try? writeReceipt(receipt, at: output) }
        return receipt
    }

    private func writeReceipt(_ receipt: RecoveryReceipt, at directory: Int32) throws {
        guard registryCurrent else { throw RecoveryFailure.destinationChanged }
        _ = try RecoveryFS.validateDestination(directory, mount: request.destinationMount)
        let object: [String: Any] = ["schema": 1, "jobID": receipt.jobID.uuidString, "scanCompleted": receipt.scanCompleted,
                                     "candidateFiles": receipt.candidateFiles, "candidateBytes": receipt.candidateBytes,
                                     "cancelled": receipt.cancelled, "sourceObservationUnchanged": receipt.sourceObservationUnchanged,
                                     "issue": receipt.issue ?? "", "providerSHA256": provider.sha256 ?? RecoveryProviderIdentity.qualifiedSHA256 ?? ""]
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let fd = openat(directory, "TernDrive-recovery-receipt.json", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RecoveryFailure.io(errno) }; defer { close(fd) }
        try bytes.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw RecoveryFailure.io(errno) }; offset += count
            }
        }
        guard fsync(fd) == 0 else { throw RecoveryFailure.io(errno) }
    }

    private func parentStillNamed(_ descriptor: Int32) -> Bool {
        guard let named = try? RecoveryFS.directory(request.destinationDirectory) else { return false }
        defer { close(named) }
        guard let retained = try? RecoveryFS.info(descriptor), let current = try? RecoveryFS.info(named),
              retained.st_dev == current.st_dev, retained.st_ino == current.st_ino,
              (try? RecoveryFS.validateDestination(descriptor, mount: request.destinationMount)) != nil else { return false }
        return true
    }
}
