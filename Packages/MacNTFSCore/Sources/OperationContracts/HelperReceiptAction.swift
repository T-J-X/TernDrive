import DiskDomain
import Foundation

/// An in-memory observation at the beginning of a user action. It grants no
/// authority and never changes the helper protocol or the stored receipt.
public struct HelperReceiptAction: Sendable {
    private let plan: PreparedOperation
    private let requestID: UUID
    private let sessionID: UUID
    private let observation: UUID
    private let status: HelperOperationStatus

    /// A restored receipt can be verified by a new session in the same helper
    /// epoch. Bind the action to that live session, never the recorded one.
    public init?(plan: PreparedOperation, requestID: UUID, status: HelperOperationStatus?,
                 handshake: HelperHandshake?, sessionID: UUID?, observation: UUID) {
        guard let handshake, let sessionID, handshake.sessionID == sessionID,
              handshake.version == HelperProtocolIdentity.version, handshake.helperEpoch == plan.helperEpoch,
              let status, status.latestSequence > 0, !plan.digest.isEmpty, status.planDigest == plan.digest,
              status.mount.map({ $0.disk.helperEpoch == plan.helperEpoch }) ?? true else { return nil }
        self.plan = plan
        self.requestID = requestID
        self.sessionID = sessionID
        self.observation = observation
        self.status = status
    }

    public var canMount: Bool {
        status.phase == .succeeded && status.mutationMayHaveBegun && status.mount == nil
    }

    public var canEject: Bool {
        switch status.phase {
        case .succeeded:
            return canMount
        case .mountedWritable:
            guard status.mutationMayHaveBegun, let mount = status.mount else { return false }
            return mount.accessMode == .readWrite && mount.hasValidObservationSyntax() &&
                mount.disk.hasValidObservationSyntax
        case .failedAfterMutation:
            return status.mutationMayHaveBegun
        case .outcomeUnknown, .unmountedOwned:
            // Reconciliation may be needed even with no confirmed mount.
            return true
        default:
            return false
        }
    }

    private func sameRequest(_ current: Self) -> Bool {
        plan == current.plan && requestID == current.requestID && sessionID == current.sessionID &&
            observation == current.observation
    }

    /// Different event windows can describe exactly the same durable state.
    public func matches(_ current: Self?) -> Bool {
        guard let current, sameRequest(current) else { return false }
        return current.status.latestSequence == status.latestSequence && current.status.isConsistentUpdate(of: status)
    }

    /// A replay of an already completed eject is historical. Only an observed
    /// transition through this unmount and a later clean eject can confirm removal.
    public func confirmsEjection(after reply: HelperOperationStatus, current: Self?) -> Bool {
        guard canEject, let current, sameRequest(current),
              reply.phase == .unmountingOwned, reply.latestSequence > status.latestSequence,
              reply.mount == status.mount, reply.isConsistentUpdate(of: status) else { return false }
        let result = current.status
        return result.phase == .ejectedOwned && result.mount == nil &&
            result.latestSequence > reply.latestSequence && result.isConsistentUpdate(of: reply)
    }

    /// Only for a fresh, confirmed plan before the first submit. Never infer
    /// refusal from a timeout, a lost reply or a failed journal update.
    public static func refusalBeforeCommit(_ plan: PreparedOperation, handshake: HelperHandshake?,
                                           sessionID: UUID?, observationCurrent: Bool, permitsOperation: Bool,
                                           now: Date) -> HelperFailure? {
        guard let handshake, handshake.version == HelperProtocolIdentity.version,
              sessionID == plan.clientSessionID, handshake.sessionID == plan.clientSessionID,
              handshake.helperEpoch == plan.helperEpoch else { return .unauthorizedSession }
        guard plan.createdAt <= now, plan.expiresAt > now else { return .planExpired }
        guard observationCurrent else { return .targetChanged }
        guard permitsOperation, handshake.mutationAvailable else { return .operationBusy }
        return nil
    }
}
