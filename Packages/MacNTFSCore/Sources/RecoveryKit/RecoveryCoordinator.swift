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
                                                  mountPath: fs.mountPath, accessMode: .readWrite, ownerUserID: fs.mountOwner ?? getuid())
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
            let binding = try RecoveryMountBinding(request, hasRetainedOutput: retainedOutput != nil, registry: registry)
            let worker = RecoveryWorker(request: request, binding: binding, registry: registry, storage: storage,
                                        cancellation: cancellation, progress: progress, retainedOutput: retainedOutput)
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
                    guard receipt.isCurrent(in: registry) else { throw RecoveryFailure.destinationChanged }
                    let root = try RecoveryFS.directory(receipt.directory); defer { close(root) }
                    _ = try storage.validateDestination(root, mount: receipt.destinationMount)
                    let metadata = try RecoveryFS.info(root)
                    guard RecoveryFS.deviceID(metadata.st_dev) == receipt.directoryDevice, UInt64(metadata.st_ino) == receipt.directoryInode,
                          receipt.isCurrent(in: registry) else { throw RecoveryFailure.destinationChanged }
                    return receipt.directory
                })
            }
        }
    }
}

extension RecoveryReceipt {
    func isCurrent(in registry: TransferMountRegistry) -> Bool {
        guard destinationObservationUnchanged else { return false }
        guard requiresDiscoveryRegistry else { return registration == nil }
        guard let registration else { return false }
        return registry.registration(for: destinationMount) == registration
    }
}

/// The same identity governs scan admission, ongoing checks and receipt review.
/// Only a standalone retained folder can proceed without a registry entry.
struct RecoveryMountBinding: Sendable {
    let mount: MountIdentity
    let registration: TransferMountRegistration?
    var requiresDiscoveryRegistry: Bool { registration != nil }

    init(_ request: RecoveryRequest, hasRetainedOutput: Bool, registry: TransferMountRegistry) throws {
        guard hasRetainedOutput == (request.outputCaptureID != nil) else { throw RecoveryFailure.destinationChanged }
        if let discovery = request.discoveryMount {
            guard hasRetainedOutput,
                  RecoveryOutputFolder.sameMountObservation(request.destinationMount, discovery.mount)
            else { throw RecoveryFailure.destinationChanged }
        }
        mount = request.discoveryMount?.mount ?? request.destinationMount
        if !hasRetainedOutput || request.discoveryMount != nil {
            guard let current = registry.registration(for: mount) else { throw RecoveryFailure.destinationChanged }
            if let selected = request.discoveryMount, selected != current { throw RecoveryFailure.destinationChanged }
            registration = current
        } else {
            registration = nil
        }
    }

    func isCurrent(in registry: TransferMountRegistry) -> Bool {
        guard let registration else { return true }
        return registration.isCurrent(in: registry)
    }
}

private struct RecoveryWorker: Sendable {
    let request: RecoveryRequest
    let binding: RecoveryMountBinding
    let registry: TransferMountRegistry
    let storage: RecoveryStorage
    let cancellation: RecoveryCancellation
    let progress: @Sendable (RecoveryProgress) -> Void
    let retainedOutput: Int32?
    private var registryCurrent: Bool { binding.isCurrent(in: registry) }

    func run() async throws -> RecoveryReceipt {
        guard NativeRecoveryScan.permitsUser(real: getuid(), effective: geteuid()) else {
            throw RecoveryFailure.privilegedProcess
        }
        guard !cancellation.requested else { throw RecoveryFailure.cancelled }
        let scan = try NativeRecoveryScan(request)
        guard registryCurrent else { throw RecoveryFailure.destinationChanged }
        let (source, sourceStamp) = try request.openSource()
        defer { close(source) }
        let sourceFS = try storage.observe(source)
        guard registryCurrent else { throw RecoveryFailure.destinationChanged }
        let destination: Int32
        if let retainedOutput {
            destination = fcntl(retainedOutput, F_DUPFD_CLOEXEC, 0)
            guard destination >= 0 else { throw RecoveryFailure.destinationChanged }
        } else { destination = try RecoveryFS.directory(request.destinationDirectory) }
        defer { close(destination) }
        guard parentStillNamed(destination) else { throw RecoveryFailure.destinationChanged }
        let destinationFS = try storage.validateDestination(destination, mount: binding.mount)
        try destinationFS.admitOutput(source: sourceFS, bytes: UInt64(sourceStamp.size))
        guard !cancellation.requested else { throw RecoveryFailure.cancelled }
        guard registryCurrent, parentStillNamed(destination) else { throw RecoveryFailure.destinationChanged }
        guard RecoveryFS.sourceMatches(request.sourceImage, descriptor: source, stamp: sourceStamp)
        else { throw RecoveryFailure.sourceChanged }
        let name = "TernDrive Recovery " + request.id.uuidString
        guard !cancellation.requested else { throw RecoveryFailure.cancelled }
        guard registryCurrent else { throw RecoveryFailure.destinationChanged }
        guard mkdirat(destination, name, 0o700) == 0 else { throw RecoveryFailure.io(errno) }
        let output = openat(destination, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard output >= 0 else { throw RecoveryFailure.io(errno) }; defer { close(output) }
        let outputInfo = try RecoveryFS.info(output)
        let outputIsCurrent: @Sendable () -> Bool = {
            self.registryCurrent && self.parentStillNamed(destination) &&
            RecoveryFS.privateDirectoryMatches(output, named: name, at: destination) && self.registryCurrent
        }
        guard outputIsCurrent() else { throw RecoveryFailure.destinationChanged }
        _ = try storage.validateDestination(output, mount: binding.mount)

        let gate = RecoveryScanGuard(
            sourceIsCurrent: {
                RecoveryFS.sourceMatches(self.request.sourceImage, descriptor: source, stamp: sourceStamp)
            },
            outputIsCurrent: {
                guard outputIsCurrent(),
                      (try? self.storage.validateDestination(output, mount: self.binding.mount)) != nil
                else { return false }
                return self.registryCurrent
            },
            cancellationRequested: { [cancellation] in cancellation.requested }
        )

        let imageBytes = UInt64(sourceStamp.size)
        var scanError: (any Error)?
        var candidateWriter: CandidateWriter?
        var counts: (files: Int, bytes: UInt64, stamps: [String: RecoveryFileStamp])?
        do {
            let writer = try CandidateWriter(outputFD: output, byteBudget: imageBytes) { try gate.check() }
            candidateWriter = writer
            try await scan.run(
                descriptor: source, imageBytes: imageBytes,
                cancellation: { gate.shouldStop() },
                fastCancellation: { [cancellation] in cancellation.requested || gate.snapshot.failure != nil },
                progress: { value in
                    guard !gate.shouldStop() else { return }
                    self.progress(value)
                    gate.observe()
                },
                onCandidate: { candidate in
                    try gate.checked { try writer.writeCandidate(candidate) }
                }
            )
            // Keep callback failures typed even if subsequent path probes succeed.
            counts = try gate.checked { try writer.verifiedCounts() }
        } catch {
            gate.record(error)
            scanError = error
        }

        func result(_ outcome: RecoveryScanGuard.Outcome) -> RecoveryReceipt {
            RecoveryReceipt(jobID: request.id, destinationMount: binding.mount,
                            directory: request.destinationDirectory.appending(path: name, directoryHint: .isDirectory),
                            candidateFiles: counts?.files ?? candidateWriter?.totalFiles ?? 0,
                            candidateBytes: counts?.bytes ?? candidateWriter?.totalBytes ?? 0,
                            scanCompleted: outcome.completed, cancelled: outcome.cancelled,
                            sourceObservationUnchanged: outcome.sourceUnchanged,
                            issue: outcome.issue, directoryDevice: RecoveryFS.deviceID(outputInfo.st_dev),
                            directoryInode: UInt64(outputInfo.st_ino), requiresDiscoveryRegistry: binding.requiresDiscoveryRegistry,
                            registration: binding.registration,
                            candidateStamps: outcome.completed ? counts?.stamps : nil,
                            destinationObservationUnchanged: outcome.destinationUnchanged,
                            publicationUnconfirmed: outcome.publicationUnconfirmed)
        }
        let outcome = gate.finish(scanError: scanError, verified: counts != nil) { proposal, validate in
            try scan.writeReceipt(result(proposal), at: output, validateOutput: validate)
        }
        return result(outcome)
    }

    private func parentStillNamed(_ descriptor: Int32) -> Bool {
        guard let named = try? RecoveryFS.directory(request.destinationDirectory) else { return false }
        defer { close(named) }
        guard let retained = try? RecoveryFS.info(descriptor), let current = try? RecoveryFS.info(named),
              retained.st_dev == current.st_dev, retained.st_ino == current.st_ino,
              (try? storage.validateDestination(descriptor, mount: binding.mount)) != nil else { return false }
        return true
    }
}
