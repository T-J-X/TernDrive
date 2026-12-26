import DiskDomain
import Foundation

/// Ephemeral, one-use consent captured by the live format confirmation flow.
/// Deliberately not Codable: recovered receipts never restore automatic writable-mount consent.
public struct FreshFormatAutomountIntent: Sendable {
    private let operationID: UUID
    private let planDigest: String
    private let sessionID: UUID
    private let helperEpoch: UUID
    private let enabled: Bool
    private var consumed = false

    public init(plan: PreparedOperation, acceptedOperationID: UUID, enabled: Bool) {
        operationID = acceptedOperationID
        planDigest = plan.digest
        sessionID = plan.clientSessionID
        helperEpoch = plan.helperEpoch
        self.enabled = enabled && plan.draft.filesystem == .ntfs && plan.draft.scope == .wholeDisk
    }

    /// Consume before the mount request awaits its first reply. A refusal or lost reply is never retried.
    /// The helper independently checks retained formatting evidence, authorization and device ownership.
    public mutating func consume(status: HelperOperationStatus, sessionID currentSession: UUID?,
                                 helperEpoch currentEpoch: UUID?, permitsOperation: Bool) -> Bool {
        guard !consumed else { return false }
        consumed = true
        return enabled && permitsOperation && currentSession == sessionID && currentEpoch == helperEpoch &&
            status.operationID == operationID && status.phase == .succeeded && status.mutationMayHaveBegun &&
            !planDigest.isEmpty && status.planDigest == planDigest && status.mount == nil
    }
}
