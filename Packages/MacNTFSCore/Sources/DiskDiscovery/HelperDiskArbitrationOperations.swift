import Darwin
import DiskDomain

public enum HelperUnmountResult: Sendable, Equatable {
    case unmounted
    case identityChanged
    case refused(String)
    case outcomeUnknown
}

/// Normal unmount boundary for the authenticated helper's independently validated plan.
/// The caller must retain its independently validated whole-media descriptor pin before dispatch,
/// throughout the callback, and until post-unmount identity and mount-table checks complete.
/// This API grants no raw-device authority, force option, mount path, or safe-removal claim.
public actor HelperDiskArbitrationOperations {
    private let backend = DiskArbitrationEjectBackend()

    public init() {}

    public func unmountWhole(_ identity: DiskIdentity) async -> HelperUnmountResult {
        guard geteuid() == 0 else { return .refused("This boundary is reserved for the authenticated helper.") }
        switch await backend.unmountWhole(identity) {
        case .succeeded: return .unmounted
        case .identityChanged: return .identityChanged
        case .dissented(_, let message): return .refused(message)
        case .pending: return .outcomeUnknown
        }
    }

    public func hasPendingOSRequest() async -> Bool { await backend.hasPendingOSRequest() }
}
