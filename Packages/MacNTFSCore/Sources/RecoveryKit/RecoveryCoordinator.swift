#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation
import Synchronization
import TransferKit

private final class RecoveryCancellation: Sendable {
    private let value = Mutex(false)
    func cancel() { value.withLock { $0 = true } }
    var requested: Bool { value.withLock { $0 } }
}

/// Owns one ordinary-user in-process scan and its retained image/output handles until the scan drains.
public actor RecoveryCoordinator {
    private static let queue = DispatchQueue(label: "TernDrive.RecoveryIO", qos: .utility)
    private let registry: TransferMountRegistry
    private let storage: RecoveryStorage
    private var jobs: [UUID: RecoveryCancellation] = [:]
    private var outputCapture: (value: RecoveryOutputFolder, descriptor: Int32)?
    private var capturing = false
    private var captureGeneration = UUID()
    private let outputEpoch = UUID()

    #if os(macOS)
    public init(mountRegistry: TransferMountRegistry) {
        registry = mountRegistry
        storage = .live
    }
    #endif

    init(mountRegistry: TransferMountRegistry, storage: RecoveryStorage) {
        registry = mountRegistry
        self.storage = storage
    }

    deinit {
        if let descriptor = outputCapture?.descriptor { Self.queue.async { close(descriptor) } }
    }

    /// Captures a writable native folder, including the user's internal Mac volume, for ordinary file output only.
    public func captureOutputFolder(_ url: URL) async throws -> RecoveryOutputFolder {
        guard jobs.isEmpty, !capturing else { throw RecoveryFailure.alreadyRunning }
        capturing = true; let generation = UUID(); captureGeneration = generation
        defer { capturing = false }
        let epoch = outputEpoch, storage = storage
        let captured: (RecoveryOutputFolder, Int32) = try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(with: Result {
                    guard NativeRecoveryScan.permitsUser(real: getuid(), effective: geteuid()) else { throw RecoveryFailure.privilegedProcess }
                    let descriptor = try RecoveryFS.directory(url)
                    do {
                        let fs = try storage.observe(descriptor), token = UUID()
                        let disk = DiskIdentity(helperEpoch: epoch, attachmentID: token, generation: 1, bsdName: "recovery-output")
                        let mount = MountIdentity(mountID: token, generation: 1, disk: disk, filesystemID: fs.filesystemID,
                                                  mountPath: fs.mountPath, accessMode: .readWrite, ownerUserID: getuid())
                        _ = try storage.validateDestination(descriptor, mount: mount)
                        let info = try RecoveryFS.info(descriptor)
                        return (RecoveryOutputFolder(id: token, directory: url, mount: mount,
                            observation: RecoveryDirectoryIdentity(info)), descriptor)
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

    /// Runtime availability of the built-in scanner only. Source, destination
    /// and output limits are always checked separately at use.
    public func providerAvailable() async -> Bool {
        NativeRecoveryScan.permitsUser(real: getuid(), effective: geteuid())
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
        do {
            let worker = RecoveryWorker(request: request, registry: registry, storage: storage, cancellation: cancellation,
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
        let registry = registry, storage = storage
        return try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(with: Result {
                    guard !receipt.requiresDiscoveryRegistry || registry.contains(receipt.destinationMount) else { throw RecoveryFailure.destinationChanged }
                    let root = try RecoveryFS.directory(receipt.directory); defer { close(root) }
                    _ = try storage.validateDestination(root, mount: receipt.destinationMount)
                    let metadata = try RecoveryFS.info(root)
                    guard RecoveryFS.deviceID(metadata.st_dev) == receipt.directoryDevice, UInt64(metadata.st_ino) == receipt.directoryInode,
                          !receipt.requiresDiscoveryRegistry || registry.contains(receipt.destinationMount) else { throw RecoveryFailure.destinationChanged }
                    return receipt.directory
                })
            }
        }
    }
}

private struct RecoveryWorker: Sendable {
    let request: RecoveryRequest
    let registry: TransferMountRegistry
    let storage: RecoveryStorage
    let cancellation: RecoveryCancellation
    let progress: @Sendable (RecoveryProgress) -> Void
    let retainedOutput: Int32?
    private var registryCurrent: Bool { retainedOutput != nil || registry.contains(request.destinationMount) }

    func run() async throws -> RecoveryReceipt {
        guard NativeRecoveryScan.permitsUser(real: getuid(), effective: geteuid()) else {
            throw RecoveryFailure.privilegedProcess
        }
        guard !cancellation.requested else { throw RecoveryFailure.cancelled }
        let scan = try NativeRecoveryScan(request)
        let (source, sourceStamp) = try request.openSource()
        defer { close(source) }
        let sourceFS = try storage.observe(source)
        guard registryCurrent else { throw RecoveryFailure.destinationChanged }
        let destination: Int32
        if let retainedOutput {
            destination = dup(retainedOutput)
            guard destination >= 0 else { throw RecoveryFailure.destinationChanged }
        } else { destination = try RecoveryFS.directory(request.destinationDirectory) }
        defer { close(destination) }
        guard parentStillNamed(destination) else { throw RecoveryFailure.destinationChanged }
        let destinationFS = try storage.validateDestination(destination, mount: request.destinationMount)
        try destinationFS.admitOutput(source: sourceFS, bytes: UInt64(sourceStamp.size))
        guard !cancellation.requested else { throw RecoveryFailure.cancelled }
        guard registryCurrent, parentStillNamed(destination) else { throw RecoveryFailure.destinationChanged }
        guard RecoveryFS.sourceMatches(request.sourceImage, descriptor: source, stamp: sourceStamp)
        else { throw RecoveryFailure.sourceChanged }
        let name = "TernDrive Recovery " + request.id.uuidString
        guard mkdirat(destination, name, 0o700) == 0 else { throw RecoveryFailure.io(errno) }
        let output = openat(destination, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard output >= 0 else { throw RecoveryFailure.io(errno) }; defer { close(output) }
        let outputInfo = try RecoveryFS.info(output)
        let outputIsCurrent: @Sendable () -> Bool = {
            self.registryCurrent && self.parentStillNamed(destination) &&
            RecoveryFS.privateDirectoryMatches(output, named: name, at: destination)
        }
        guard outputIsCurrent() else { throw RecoveryFailure.destinationChanged }
        _ = try storage.validateDestination(output, mount: request.destinationMount)

        let imageBytes = UInt64(sourceStamp.size)
        var scanError: (any Error)?
        var candidateWriter: CandidateWriter?
        do {
            let writer = try CandidateWriter(outputFD: output, byteBudget: imageBytes)
            candidateWriter = writer
            try await scan.run(
                descriptor: source, imageBytes: imageBytes,
                cancellation: { [cancellation] in cancellation.requested || !outputIsCurrent() },
                progress: progress,
                onCandidate: { [cancellation] candidate in
                    guard outputIsCurrent() else { throw RecoveryFailure.destinationChanged }
                    guard !cancellation.requested else { throw RecoveryFailure.cancelled }
                    try writer.writeCandidate(candidate)
                }
            )
        } catch {
            scanError = error
        }

        let verify = scanError == nil && !cancellation.requested && outputIsCurrent()
        let counts = verify ? try? candidateWriter?.verifiedCounts() : nil
        let sourceUnchanged = RecoveryFS.sourceMatches(request.sourceImage, descriptor: source, stamp: sourceStamp)
        let current = outputIsCurrent() && (try? storage.validateDestination(output, mount: request.destinationMount)) != nil
        let wasCancelled = cancellation.requested || (scanError is CancellationError) || (scanError as? RecoveryFailure == .cancelled)
        let complete = current && sourceUnchanged && scanError == nil && counts != nil && !wasCancelled

        let issue: String?
        if !current { issue = "The destination disconnected or changed. Existing output was preserved; no cleanup ran on a replacement mount." }
        else if !sourceUnchanged { issue = "The source image changed while it was being scanned. These candidates are a partial result." }
        else if wasCancelled { issue = "Recovery was cancelled. Completed candidates and any partial current file were preserved." }
        else if scanError as? RecoveryFailure == .outputLimit {
            issue = "Recovery stopped at the output limit. Candidate bytes cannot exceed the image size. Existing files were preserved."
        }
        else if let err = scanError { issue = "Recovery encountered an error: \(err.localizedDescription). Existing candidates were preserved." }
        else if !complete { issue = "The candidate files could not be matched to the scan. Existing output was preserved." }
        else { issue = nil }

        func result(completed: Bool, issue: String?) -> RecoveryReceipt {
            RecoveryReceipt(jobID: request.id, destinationMount: request.destinationMount,
                            directory: request.destinationDirectory.appending(path: name, directoryHint: .isDirectory),
                            candidateFiles: counts?.files ?? candidateWriter?.totalFiles ?? 0,
                            candidateBytes: counts?.bytes ?? candidateWriter?.totalBytes ?? 0,
                            scanCompleted: completed, cancelled: wasCancelled, sourceObservationUnchanged: sourceUnchanged,
                            issue: issue, directoryDevice: RecoveryFS.deviceID(outputInfo.st_dev),
                            directoryInode: UInt64(outputInfo.st_ino), requiresDiscoveryRegistry: retainedOutput == nil,
                            candidateStamps: completed ? counts?.stamps : nil)
        }
        let receipt = result(completed: complete, issue: issue)
        guard current else { return receipt }
        do {
            guard outputIsCurrent() else { throw RecoveryFailure.destinationChanged }
            _ = try storage.validateDestination(output, mount: request.destinationMount)
            try scan.writeReceipt(receipt, at: output)
            return receipt
        } catch {
            let warning = "The recovery receipt could not be saved. Existing output was preserved."
            return result(completed: false, issue: [issue, warning].compactMap { $0 }.joined(separator: " "))
        }
    }

    private func parentStillNamed(_ descriptor: Int32) -> Bool {
        guard let named = try? RecoveryFS.directory(request.destinationDirectory) else { return false }
        defer { close(named) }
        guard let retained = try? RecoveryFS.info(descriptor), let current = try? RecoveryFS.info(named),
              retained.st_dev == current.st_dev, retained.st_ino == current.st_ino,
              (try? storage.validateDestination(descriptor, mount: request.destinationMount)) != nil else { return false }
        return true
    }
}
