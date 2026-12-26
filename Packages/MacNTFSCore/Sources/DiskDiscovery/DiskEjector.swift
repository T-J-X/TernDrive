import DiskDomain
import Foundation

/// Safe removal is reported only after a successful OS eject callback.
public enum DiskEjectResult: Sendable, Equatable {
    case ejected
    case refused(String)
    case cancelledBeforeUnmount
    case cancelledAfterUnmount
    case failedUnmount(String)
    case failedEject(String)
    case outcomeUnknown(String)
}

enum DiskEjectStepResult: Sendable, Equatable {
    case succeeded
    case identityChanged
    case dissented(status: Int32, message: String)
    case pending
}

protocol DiskEjectBackend: Sendable {
    func unmountWhole(_ identity: DiskIdentity) async -> DiskEjectStepResult
    func ejectWhole(_ identity: DiskIdentity) async -> DiskEjectStepResult
    func hasPendingOSRequest() async -> Bool
}

extension DiskEjectBackend {
    func hasPendingOSRequest() async -> Bool { false }
}

/// Performs user-requested, ordinary-user Disk Arbitration ejection with independent fresh target checks.
/// The owner must stop new transfer admission and drain its descendant-volume transfers before calling.
/// Other applications' busy volumes remain an OS refusal; no force-unmount or privilege escalation exists here.
public actor DiskEjector {
    /// Current production qualification blocker. A successful image case does not prove attachment binding across reuse.
    public static let unavailableReason = "Native disk operations are unavailable while device identity binding across disconnect and replacement is being qualified. No disk request was sent."
    private let catalog: DiskCatalog
    private let backend: any DiskEjectBackend
    private let allowsDispatch: Bool
    private var active = false

    #if os(macOS)
    public init(catalog: DiskCatalog) {
        self.catalog = catalog
        backend = DiskArbitrationEjectBackend()
        allowsDispatch = false
    }
    #endif

    init(catalog: DiskCatalog, backend: any DiskEjectBackend) {
        self.catalog = catalog
        self.backend = backend
        allowsDispatch = true
    }

    /// Whether a previously timed-out OS request still owns callback/session resources.
    /// A false result establishes completion of that request, not safe removal.
    public func hasPendingOSRequest() async -> Bool { await backend.hasPendingOSRequest() }

    /// Ejects the exact whole physical attachment, normally unmounting every descendant first.
    /// Cancellation never kills an OS request already in flight and never converts a failure into safe removal.
    public func eject(_ target: DiskIdentity) async -> DiskEjectResult {
        guard allowsDispatch else { return .refused(Self.unavailableReason) }
        guard !active else { return .refused("Another eject request is still active.") }
        guard !Task.isCancelled else { return .cancelledBeforeUnmount }
        active = true
        defer { active = false }
        let before = await catalog.refresh()
        let admission = EligibilityPolicy.evaluateEject(target: target, in: before)
        guard admission.isEligible else {
            let diagnostics = await catalog.diagnostics()
            return .refused(reason(admission, diagnostics: diagnostics))
        }
        guard !Task.isCancelled else { return .cancelledBeforeUnmount }

        switch await backend.unmountWhole(target) {
        case .identityChanged: return .refused("The disk attachment changed before unmounting.")
        case .dissented(_, let message): return .failedUnmount(message)
        case .pending: return .outcomeUnknown("The OS unmount request is still pending. The disk is not confirmed safe to remove.")
        case .succeeded: break
        }
        guard !Task.isCancelled else { return .cancelledAfterUnmount }

        let after = await catalog.refresh()
        let revalidation = EligibilityPolicy.evaluateEject(target: target, in: after)
        guard revalidation.isEligible,
              Set(revalidation.affectedIdentities) == Set(admission.affectedIdentities) else {
            return .failedEject("Volumes were unmounted, but device identity, topology, or protection changed. Ejection was not attempted.")
        }
        guard revalidation.affectedIdentities.allSatisfy({ identity in
            after.disks.first { $0.identity == identity }?.volume?.mount == nil
        }) else {
            return .failedEject("A descendant volume mounted again. The disk is not confirmed safe to remove.")
        }
        guard !Task.isCancelled else { return .cancelledAfterUnmount }
        switch await backend.ejectWhole(target) {
        case .succeeded:
            _ = await catalog.refresh()
            return .ejected
        case .identityChanged: return .failedEject("The disk attachment changed before ejection.")
        case .dissented(_, let message): return .failedEject(message)
        case .pending: return .outcomeUnknown("The OS eject request is still pending. Safe removal has not been confirmed.")
        }
    }

    private func reason(_ decision: EligibilityDecision, diagnostics: [String]) -> String {
        if decision.reasons.contains(.incompleteProtection) {
            return diagnostics.first ?? "Disk protection checks are incomplete. Refresh discovery before trying to eject."
        }
        if decision.reasons.contains(.internalMedia) || decision.reasons.contains(.protectedStorage) {
            return "This disk contains internal, system, recovery, or protected backup storage."
        }
        if decision.reasons.contains(.targetChanged) || decision.reasons.contains(.targetMissing) {
            return "The selected disk attachment is no longer current."
        }
        return "This disk's physical identity or complete storage topology could not be verified for ejection."
    }
}
