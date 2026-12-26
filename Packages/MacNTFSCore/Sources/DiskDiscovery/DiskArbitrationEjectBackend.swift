import DiskArbitration
import DiskDomain
import Foundation
import IOKit

private final class EjectCallbackContext: Sendable {
    let complete: @Sendable (DiskEjectStepResult) -> Void
    init(complete: @escaping @Sendable (DiskEjectStepResult) -> Void) { self.complete = complete }
}

private let ejectCompletion: DADiskUnmountCallback = { _, dissenter, pointer in
    guard let pointer else { return }
    let context = Unmanaged<EjectCallbackContext>.fromOpaque(pointer).takeRetainedValue()
    if let dissenter {
        let status = DADissenterGetStatus(dissenter)
        let fallback = status == kDAReturnBusy
            ? "The disk is busy. Close files and applications using it, then try again."
            : "The operating system refused this disk request (status \(status))."
        let detail = (DADissenterGetStatusString(dissenter) as String?) ?? fallback
        context.complete(.dissented(status: status, message: String(detail.prefix(512))))
    } else { context.complete(.succeeded) }
}

/// The same native callback boundary is used by production policy and the separately owned-image test harness.
/// Raw DA/IOKit objects remain on this dedicated executor. There are no subprocesses, force flags, or raw writes.
actor DiskArbitrationEjectBackend: DiskEjectBackend, DiskMountBackend {
    nonisolated let executor = DiscoveryExecutor()
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    private struct Pending {
        let session: DASession
        let disk: DADisk
        var continuation: CheckedContinuation<DiskEjectStepResult, Never>?
        let timeout: Task<Void, Never>
    }
    private var pending: [UUID: Pending] = [:]

    private enum Request {
        case unmountWhole, ejectWhole, unmountVolume, mount(MountAccessMode)

        var requiresWholeMedia: Bool {
            switch self {
            case .unmountWhole, .ejectWhole: true
            case .unmountVolume, .mount: false
            }
        }
    }

    func unmountWhole(_ identity: DiskIdentity) async -> DiskEjectStepResult { await perform(identity, request: .unmountWhole) }
    func ejectWhole(_ identity: DiskIdentity) async -> DiskEjectStepResult { await perform(identity, request: .ejectWhole) }
    func unmountVolume(_ identity: DiskIdentity) async -> DiskEjectStepResult { await perform(identity, request: .unmountVolume) }
    func mountVolume(_ identity: DiskIdentity, access: MountAccessMode) async -> DiskEjectStepResult {
        await perform(identity, request: .mount(access))
    }
    func hasPendingOSRequest() -> Bool { !pending.isEmpty }

    private func perform(_ identity: DiskIdentity, request: Request) async -> DiskEjectStepResult {
        await withCheckedContinuation { continuation in
            begin(identity, request: request, continuation: continuation)
        }
    }

    private func begin(_ identity: DiskIdentity, request: Request, continuation: CheckedContinuation<DiskEjectStepResult, Never>) {
        guard pending.isEmpty else { continuation.resume(returning: .pending); return }
        guard DiscoveryParser.isBSDName(identity.bsdName), let expectedID = identity.registryEntryID, expectedID > 0,
              let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, identity.bsdName),
              let description = DADiskCopyDescription(disk) as? [String: Any],
              description[kDADiskDescriptionMediaWholeKey as String] as? Bool == request.requiresWholeMedia else {
            continuation.resume(returning: .identityChanged); return
        }
        let media = DADiskCopyIOMedia(disk)
        guard media != IO_OBJECT_NULL else { continuation.resume(returning: .identityChanged); return }
        var currentID: UInt64 = 0
        let registryStatus = IORegistryEntryGetRegistryEntryID(media, &currentID)
        IOObjectRelease(media)
        guard registryStatus == KERN_SUCCESS, currentID == expectedID else {
            continuation.resume(returning: .identityChanged); return
        }
        if request.requiresWholeMedia {
            guard let whole = DADiskCopyWholeDisk(disk), let wholeName = DADiskGetBSDName(whole),
                  String(cString: wholeName) == identity.bsdName else {
                continuation.resume(returning: .identityChanged); return
            }
        }
        DASessionSetDispatchQueue(session, executor.queue)
        let requestID = UUID()
        let timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            await self?.timedOut(requestID)
        }
        pending[requestID] = Pending(session: session, disk: disk, continuation: continuation, timeout: timeout)
        // Retained until the OS callback, including after timeout. Its closure keeps the owner/session alive.
        let context = EjectCallbackContext { result in
            Task { await self.completed(requestID, result: result) }
        }
        let pointer = Unmanaged.passRetained(context).toOpaque()
        switch request {
        case .ejectWhole:
            DADiskEject(disk, DADiskEjectOptions(kDADiskEjectOptionDefault), ejectCompletion, pointer)
        case .unmountWhole:
            DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionWhole), ejectCompletion, pointer)
        case .unmountVolume:
            DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionDefault), ejectCompletion, pointer)
        case .mount(let access):
            let accessOption = (access == .readOnly ? "rdonly" : "rw") as CFString
            var arguments: [Unmanaged<CFString>?] = [.passUnretained(accessOption), nil]
            withExtendedLifetime(accessOption) {
                arguments.withUnsafeMutableBufferPointer { options in
                    DADiskMountWithArguments(disk, nil, DADiskMountOptions(kDADiskMountOptionDefault),
                                            ejectCompletion, pointer, options.baseAddress)
                }
            }
        }
    }

    private func timedOut(_ requestID: UUID) {
        guard var request = pending[requestID], let continuation = request.continuation else { return }
        request.continuation = nil
        pending[requestID] = request
        continuation.resume(returning: .pending)
        // DA has no cancellation API for an accepted request. Retain ownership and reject another dispatch
        // until its callback arrives. Timeout does not release callback memory, force-unmount, or imply failure.
    }

    private func completed(_ requestID: UUID, result: DiskEjectStepResult) {
        guard let request = pending.removeValue(forKey: requestID) else { return }
        request.timeout.cancel()
        DASessionSetDispatchQueue(request.session, nil)
        request.continuation?.resume(returning: result)
    }
}
