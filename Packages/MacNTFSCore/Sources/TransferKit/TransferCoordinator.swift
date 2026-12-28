import Darwin
import DiskDomain
import Foundation
import Synchronization

final class TransferCancellation: Sendable {
    private let flag = Mutex(false)
    func cancel() { flag.withLock { $0 = true } }
    func check() throws {
        if flag.withLock({ $0 }) { throw TransferFailure.cancelled }
    }
}

private enum NTFSCopyQualification: Sendable {
    case freshlyFormatted(ProviderBuildIdentity)
    case existingVolume(ProviderBuildIdentity)

    func validate() throws {
        switch self {
        case .freshlyFormatted(let provider): try TransferNTFSQualification.validate(providerBuild: provider)
        case .existingVolume(let provider): try TransferExistingNTFSQualification.validate(providerBuild: provider)
        }
    }
}

/// Schedules user-context transfers on one bounded blocking-I/O queue, separate from actor executors.
public actor TransferCoordinator {
    static let ioQueue = DispatchQueue(label: "MacNTFS.TransferIO", qos: .utility)
    private let receiptDirectory: URL
    private let mountRegistry: TransferMountRegistry
    private var jobs: [UUID: TransferCancellation] = [:]
    private var mountsInUse: Set<MountIdentity> = []
    private let checkpoint: TransferCheckpointHandler

    public init(receiptDirectory: URL, mountRegistry: TransferMountRegistry) {
        self.receiptDirectory = receiptDirectory
        self.mountRegistry = mountRegistry
        checkpoint = { _ in }
    }

    init(receiptDirectory: URL, mountRegistry: TransferMountRegistry,
         checkpoint: @escaping TransferCheckpointHandler) {
        self.receiptDirectory = receiptDirectory
        self.mountRegistry = mountRegistry
        self.checkpoint = checkpoint
    }

    /// Pin the selection before any asynchronous helper checks.
    public nonisolated func registration(for mount: MountIdentity) -> TransferMountRegistration? {
        mountRegistry.registration(for: mount)
    }

    /// Captures both selected directory and actual filesystem identity without following symlinks.
    public func captureDestination(at directory: URL, mount: MountIdentity,
                                   policy: TransferDestinationPolicy = .native) async throws -> TransferDestination {
        try await capture(at: directory, registration: registration(for: mount), policy: policy, ntfsQualification: nil)
    }

    /// Captures a current helper-owned fresh NTFS mount on the exact qualified local installation.
    /// The caller must obtain mountedWritable status from the authenticated helper in the current
    /// epoch, bind it to its verified prepared plan, and register that helper-issued mount directly.
    /// Historical receipts, advisory discovery identities and arbitrary existing NTFS are insufficient.
    public func captureFreshNTFSDestination(at directory: URL, mount: MountIdentity,
                                          providerBuild: ProviderBuildIdentity,
                                          policy: TransferDestinationPolicy = .native) async throws -> TransferDestination {
        try await capture(at: directory, registration: registration(for: mount), policy: policy,
                          ntfsQualification: .freshlyFormatted(providerBuild))
    }

    /// Pure presentation gate for the separately qualified existing-volume copy implementation.
    /// A true result is not mount authority; capture still checks the live host and protected bytes.
    public nonisolated static func supportsExistingNTFS(providerBuild: ProviderBuildIdentity) -> Bool {
        TransferExistingNTFSQualification.supports(providerBuild: providerBuild)
    }

    /// Captures an authenticated helper's current writable existing NTFS mount.
    /// The caller must freshly validate its operation/request/session/epoch, provider build and OS mount,
    /// then register that exact helper-issued identity. A receipt or an advisory discovery UUID is insufficient.
    public func captureExistingNTFSDestination(at directory: URL, mount: MountIdentity,
                                             providerBuild: ProviderBuildIdentity,
                                             policy: TransferDestinationPolicy = .native) async throws -> TransferDestination {
        guard Self.supportsExistingNTFS(providerBuild: providerBuild) else {
            throw TransferFailure.unqualifiedFilesystem("existing NTFS copy qualification")
        }
        return try await capture(at: directory, registration: registration(for: mount), policy: policy,
                                 ntfsQualification: .existingVolume(providerBuild))
    }

    private func capture(at directory: URL, registration: TransferMountRegistration?, policy: TransferDestinationPolicy,
                         ntfsQualification: NTFSCopyQualification?) async throws -> TransferDestination {
        guard let registration else { throw TransferFailure.identityChanged }
        let mount = registration.mount
        let registry = mountRegistry
        let result: TransferDestination = try await withCheckedThrowingContinuation { continuation in
            Self.ioQueue.async {
                continuation.resume(with: Result {
                    guard getuid() != 0, geteuid() == getuid() else { throw TransferFailure.privilegedProcess }
                    guard registration.isCurrent(in: registry) else { throw TransferFailure.identityChanged }
                    guard mount.accessMode == .readWrite else { throw TransferFailure.readOnlyDestination }
                    let mountDirectory = try TransferPath.mountDirectory(mount.mountPath)
                    let root = try TransferFS.directory(directory)
                    defer { close(root) }
                    let mountRoot = try TransferFS.directory(mountDirectory)
                    defer { close(mountRoot) }
                    let filesystem = try TransferFS.filesystem(root)
                    let identity = FilesystemIdentity(filesystem)
                    let observedMount = try TransferFS.filesystem(mountRoot)
                    guard identity == FilesystemIdentity(observedMount),
                          identity.discoveryID == mount.filesystemID,
                          TransferFS.mountPath(observedMount).utf8.elementsEqual(mount.mountPath.utf8),
                          TransferFS.mountPath(filesystem).utf8.elementsEqual(mount.mountPath.utf8),
                          registration.isCurrent(in: registry) else {
                        throw TransferFailure.identityChanged
                    }
                    guard filesystem.f_flags & UInt32(MNT_RDONLY) == 0 else { throw TransferFailure.readOnlyDestination }
                    let publication: TransferPublication
                    if let ntfsQualification {
                        guard identity.type == "macfuse", mount.ownerUserID == getuid(),
                              observedMount.f_owner == getuid(), filesystem.f_owner == getuid(),
                              TransferDestinationPolicy.isManagedNTFSMountPath(mount.mountPath) else {
                            throw TransferFailure.unqualifiedFilesystem(identity.type)
                        }
                        try ntfsQualification.validate()
                        guard TransferFS.nativeExtendedAttributes(root) == true else {
                            throw TransferFailure.unqualifiedFilesystem("NTFS native extended attributes")
                        }
                        publication = .exclusiveHardLink
                    } else {
                        guard ["apfs", "hfs", "msdos", "exfat"].contains(identity.type) else {
                            throw TransferFailure.unqualifiedFilesystem(identity.type)
                        }
                        publication = .exclusiveRename
                    }
                    let portable = identity.type == "msdos" || identity.type == "exfat" || publication == .exclusiveHardLink
                    let sizeLimit = identity.type == "msdos" ? min(policy.maximumFileBytes ?? .max, 4_294_967_295) : policy.maximumFileBytes
                    let effective = TransferDestinationPolicy(
                        windowsCompatibleNames: portable || policy.windowsCompatibleNames,
                        caseSensitiveNames: policy.caseSensitiveNames && !portable,
                        maximumFileBytes: sizeLimit, maximumRelativePathBytes: policy.maximumRelativePathBytes)
                    return TransferDestination(directory: directory, registration: registration, policy: effective,
                                               identity: FileIdentity(try TransferFS.info(root)), filesystem: identity,
                                               usesNativeCollisionLookup: publication == .exclusiveRename && (TransferFS.caseSensitiveNames(root) == false || effective.caseSensitiveNames),
                                               publication: publication)
                })
            }
        }
        guard registration.isCurrent(in: registry) else { throw TransferFailure.identityChanged }
        return result
    }

    /// Runs a job and returns partial receipts on item failures or cancellation; admission errors throw.
    public func copy(_ plan: TransferPlan,
                     progress: @escaping @Sendable (TransferProgress) -> Void = { _ in }) async throws -> TransferReceipt {
        guard jobs[plan.id] == nil, !mountsInUse.contains(plan.destination.mount) else { throw TransferFailure.alreadyRunning }
        guard plan.destination.registration.isCurrent(in: mountRegistry) else { throw TransferFailure.identityChanged }
        let cancellation = TransferCancellation()
        jobs[plan.id] = cancellation
        mountsInUse.insert(plan.destination.mount)
        defer {
            jobs[plan.id] = nil
            mountsInUse.remove(plan.destination.mount)
        }
        let registry = mountRegistry
        let receipts = receiptDirectory
        let checkpoint = checkpoint
        let receipt: TransferReceipt = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.ioQueue.async {
                    continuation.resume(with: Result {
                        try TransferWorker(plan: plan, registry: registry, receiptDirectory: receipts,
                                           cancellation: cancellation, progress: progress, checkpoint: checkpoint).run()
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
        return try receipt.received(jobID: plan.id, destination: plan.destination.mount,
                                    selectionCurrent: plan.destination.registration.isCurrent(in: registry))
    }

    /// Stops new items and abandons the current temporary file at a safe boundary.
    public func cancel(jobID: UUID) { jobs[jobID]?.cancel() }

    /// Ejection admission can drain/cancel active transfers before requesting normal unmount.
    public func hasActiveTransfers(for mount: MountIdentity) -> Bool { mountsInUse.contains(mount) }
}

struct TransferCheckpoint: Sendable {
    enum Kind: Sendable {
        case beforeRead, afterWrite, beforePublication, beforePublicationSystemCall
        // Simulate a competing writer in the unavoidable gap between observation
        // and the exclusive syscall. Only tests install a checkpoint handler.
        case afterPublicationChecks
        case afterLink, afterRename, beforeTemporaryCleanup, afterPublication
    }
    let kind: Kind
    let relativePath: String
    let bytesCopied: UInt64
}

typealias TransferCheckpointHandler = @Sendable (TransferCheckpoint) throws -> Void
