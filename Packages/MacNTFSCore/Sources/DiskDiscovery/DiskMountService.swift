import DiskDomain
import Foundation

/// A mount is successful only when the OS observation matches the requested access and original attachment.
public enum DiskMountResult: Sendable, Equatable {
    case mounted(MountIdentity)
    case refused(String)
    case failed(String)
    case cancelledBeforeRequest
    case outcomeUnknown(String)
}

/// Unmounted is distinct from safe removal of the physical device.
public enum DiskUnmountResult: Sendable, Equatable {
    case unmounted
    case refused(String)
    case failed(String)
    case cancelledBeforeRequest
    case outcomeUnknown(String)
}

protocol DiskMountBackend: Sendable {
    func mountVolume(_ identity: DiskIdentity, access: MountAccessMode) async -> DiskEjectStepResult
    func unmountVolume(_ identity: DiskIdentity) async -> DiskEjectStepResult
    func hasPendingOSRequest() async -> Bool
}

/// Ordinary-user native mount/unmount operations with fixed OS options and OS-chosen mount paths.
/// The app owner serializes this service with eject and stops/drains affected transfers before unmounting.
/// A denied OS request never falls back to root, force flags, repair tools, or a different provider.
public actor DiskMountService {
    /// Current production qualification blocker shared with whole-device ejection.
    public static let unavailableReason = DiskEjector.unavailableReason
    private let catalog: DiskCatalog
    private let backend: any DiskMountBackend
    private let allowsDispatch: Bool
    private var active = false

    #if os(macOS)
    public init(catalog: DiskCatalog) {
        self.catalog = catalog
        backend = DiskArbitrationEjectBackend()
        allowsDispatch = false
    }
    #endif

    init(catalog: DiskCatalog, backend: any DiskMountBackend) {
        self.catalog = catalog
        self.backend = backend
        allowsDispatch = true
    }

    /// Whether an accepted OS request remains unresolved after its UI deadline.
    public func hasPendingOSRequest() async -> Bool { await backend.hasPendingOSRequest() }

    /// Mounts a recognized eligible native volume with the requested access. Existing mounts are never silently switched.
    public func mount(_ target: DiskIdentity, access: MountAccessMode) async -> DiskMountResult {
        guard allowsDispatch else { return .refused(Self.unavailableReason) }
        guard !active else { return .refused("Another mount or unmount request is active.") }
        guard !Task.isCancelled else { return .cancelledBeforeRequest }
        active = true
        defer { active = false }
        let before = await catalog.refresh()
        let policy = EligibilityPolicy.evaluateMount(target: target, access: access, in: before)
        guard policy.isEligible else { return .refused(await refusal(policy)) }
        guard let selected = before.disk(id: target.attachmentID), let volume = selected.volume else {
            return .refused("A recognized volume must be selected.")
        }
        if volume.filesystem == .ntfs {
            return .refused(access == .readWrite
                ? "NTFS writing requires a qualified provider. No writable NTFS mount was requested."
                : "A native read-only NTFS provider cannot yet be selected and verified independently of competing drivers. No mount was requested.")
        }
        guard [.fat12, .fat16, .fat32, .exfat, .apfs, .apfsCaseSensitive, .hfsPlusJournaled, .hfsPlusCaseSensitive].contains(volume.filesystem),
              volume.encryption != .encrypted else {
            return .refused("This filesystem or encrypted volume is not supported by the native mount service.")
        }
        if [.apfs, .apfsCaseSensitive].contains(volume.filesystem), volume.encryption != .none {
            return .refused("APFS encryption state is unknown. Native mounting remains unavailable until it is verified unencrypted.")
        }
        if let mount = volume.mount {
            return .refused("The volume is already mounted \(mount.accessMode == .readOnly ? "read-only" : "read-write"). Unmount it before changing access.")
        }
        guard !Task.isCancelled else { return .cancelledBeforeRequest }
        switch await backend.mountVolume(target, access: access) {
        case .identityChanged: return .refused("The volume attachment changed before mounting.")
        case .dissented(_, let message): return .failed(message)
        case .pending: return .outcomeUnknown("The OS mount request is still pending. Mount access has not been confirmed.")
        case .succeeded: break
        }
        // Cancellation cannot retract an accepted DA request. Observe and report what actually completed.
        let after = await catalog.refresh()
        let revalidation = EligibilityPolicy.evaluateMount(target: target, access: access, in: after)
        guard let current = after.disk(id: target.attachmentID), current.identity == target,
              current.volume?.filesystem == volume.filesystem,
              let mount = current.volume?.mount, mount.disk == target,
              revalidation.isEligible, Set(revalidation.affectedIdentities) == Set(policy.affectedIdentities) else {
            return .outcomeUnknown("The OS completed the mount request, but its current attachment, filesystem, or mount could not be verified.")
        }
        guard mount.accessMode == access else {
            if access == .readOnly {
                let cleanup = await backend.unmountVolume(target)
                if cleanup == .succeeded {
                    let reconciled = await catalog.refresh()
                    if reconciled.disk(id: target.attachmentID)?.identity == target,
                       reconciled.disk(id: target.attachmentID)?.volume?.mount == nil {
                        return .failed("The OS did not honor read-only access. The unexpected mount was normally unmounted.")
                    }
                }
                return .outcomeUnknown("Read-only access was not honored and the unexpected mount could not be confirmed unmounted. Do not treat this volume as read-only.")
            }
            return .failed("The OS mounted the volume read-only. Writable access was not established.")
        }
        return .mounted(mount)
    }

    /// Normally unmounts only the selected volume. Success does not mean that its physical drive can be removed.
    public func unmount(_ target: DiskIdentity) async -> DiskUnmountResult {
        guard allowsDispatch else { return .refused(Self.unavailableReason) }
        guard !active else { return .refused("Another mount or unmount request is active.") }
        guard !Task.isCancelled else { return .cancelledBeforeRequest }
        active = true
        defer { active = false }
        let before = await catalog.refresh()
        let policy = EligibilityPolicy.evaluateUnmount(target: target, in: before)
        guard policy.isEligible else { return .refused(await refusal(policy)) }
        guard !Task.isCancelled else { return .cancelledBeforeRequest }
        switch await backend.unmountVolume(target) {
        case .identityChanged: return .refused("The volume attachment changed before unmounting.")
        case .dissented(_, let message): return .failed(message)
        case .pending: return .outcomeUnknown("The OS unmount request is still pending. Unmounting has not been confirmed.")
        case .succeeded: break
        }
        let after = await catalog.refresh()
        guard let current = after.disk(id: target.attachmentID), current.identity == target else {
            return .outcomeUnknown("The original volume attachment is no longer observable after the unmount request.")
        }
        guard current.volume?.mount == nil else { return .failed("The volume is currently mounted again. Unmounting is not complete.") }
        return .unmounted
    }

    private func refusal(_ policy: EligibilityDecision) async -> String {
        if policy.reasons.contains(.incompleteProtection) {
            return await catalog.diagnostics().first ?? "Disk protection discovery is incomplete."
        }
        if policy.reasons.contains(.protectedStorage) || policy.reasons.contains(.internalMedia) {
            return "This volume shares internal, system, recovery, or protected backup storage."
        }
        if policy.reasons.contains(.readOnlyMedia) { return "The physical media does not permit writing." }
        return "The current volume identity, physical topology, or operation scope is not eligible."
    }
}
