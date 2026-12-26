import Foundation

/// Observable lifecycle phases, including the distinction between formatting and subsequent mounting.
public enum OperationPhase: String, Sendable, Codable, CaseIterable {
    case prepared, authorized, acquiring, quiescing, revalidating, readyToMutate
    case committing, verifying, mounting, cancellingBeforeMutation
    case succeeded, formattedUnmounted, formattedMountFailed, cancelledBeforeMutation
    case failedBeforeMutation, failedAfterMutation, outcomeUnknown

    public var isTerminal: Bool {
        switch self {
        case .succeeded, .formattedUnmounted, .formattedMountFailed, .cancelledBeforeMutation,
             .failedBeforeMutation, .failedAfterMutation, .outcomeUnknown: true
        default: false
        }
    }
}

/// Evidence-bearing transitions supplied by the coordinator after the corresponding work completes.
public enum OperationEvent: String, Sendable, Codable, CaseIterable {
    case authorizationGranted, beginAcquiring, ownershipAcquired, normalUnmountCompleted, identityRevalidated
    case mutationBoundaryPersisted, providerCompleted, formatVerified, mountVerified, leaveUnmounted, mountFailed
    case failure, deviceDisconnected, helperRestarted, cancelRequested, cleanupCompleted
}

/// Qualified provider interruption contracts; a generic process timeout never grants cancellation authority.
public enum ProviderInterruptionPolicy: String, Sendable, Codable { case cannotInterrupt, documentedSafeCheckpoint }

/// Cancellation acknowledgement says whether cleanup is pending or committed provider work must continue.
public enum CancellationDecision: String, Sendable, Codable {
    case cleanupBeforeCancellation, pendingCleanup, deferredToProviderSafePoint, unavailableAfterMutation, alreadyTerminal
}

/// A rejected transition cannot fabricate success, rewind a write boundary, or revive a terminal operation.
public struct OperationTransitionError: Error, Sendable, Equatable {
    public let phase: OperationPhase
    public let event: OperationEvent
}

/// Pure lifecycle state. Only successful journal persistence may supply mutationBoundaryPersisted.
public struct OperationState: Sendable, Codable, Equatable {
    public let phase: OperationPhase
    public let mutationBoundaryPersisted: Bool

    /// Begins before authorization, with no permission to perform a provider mutation.
    public init() { phase = .prepared; mutationBoundaryPersisted = false }

    private init(phase: OperationPhase, mutationBoundaryPersisted: Bool) {
        self.phase = phase
        self.mutationBoundaryPersisted = mutationBoundaryPersisted
    }

    private enum CodingKeys: String, CodingKey { case phase, mutationBoundaryPersisted }

    /// Persisted lifecycle data cannot rewind or omit the irreversible boundary.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        phase = try container.decode(OperationPhase.self, forKey: .phase)
        mutationBoundaryPersisted = try container.decode(Bool.self, forKey: .mutationBoundaryPersisted)
        let requiresBoundary: Bool
        switch phase {
        case .committing, .verifying, .mounting, .succeeded, .formattedUnmounted, .formattedMountFailed,
             .failedAfterMutation, .outcomeUnknown: requiresBoundary = true
        default: requiresBoundary = false
        }
        guard mutationBoundaryPersisted == requiresBoundary else {
            throw DecodingError.dataCorruptedError(forKey: .mutationBoundaryPersisted, in: container,
                                                   debugDescription: "Lifecycle phase disagrees with durable mutation boundary")
        }
    }

    /// The provider must continue independently of GUI disconnect/task cancellation after this boundary.
    public func cancellationDecision(provider: ProviderInterruptionPolicy = .cannotInterrupt) -> CancellationDecision {
        if phase.isTerminal { return .alreadyTerminal }
        if phase == .cancellingBeforeMutation { return .pendingCleanup }
        if !mutationBoundaryPersisted { return .cleanupBeforeCancellation }
        return provider == .documentedSafeCheckpoint ? .deferredToProviderSafePoint : .unavailableAfterMutation
    }

    /// Applies a completed coordinator event without any I/O or implicit retry.
    public func applying(_ event: OperationEvent) throws -> OperationState {
        guard !phase.isTerminal else { throw OperationTransitionError(phase: phase, event: event) }
        let next: OperationPhase
        switch event {
        case .cancelRequested:
            guard !mutationBoundaryPersisted else { throw OperationTransitionError(phase: phase, event: event) }
            next = .cancellingBeforeMutation
        case .failure:
            next = mutationBoundaryPersisted ? .failedAfterMutation : .failedBeforeMutation
        case .deviceDisconnected, .helperRestarted:
            next = mutationBoundaryPersisted ? .outcomeUnknown : .failedBeforeMutation
        default:
            switch (phase, event) {
            case (.prepared, .authorizationGranted): next = .authorized
            case (.authorized, .beginAcquiring): next = .acquiring
            case (.acquiring, .ownershipAcquired): next = .quiescing
            case (.quiescing, .normalUnmountCompleted): next = .revalidating
            case (.revalidating, .identityRevalidated): next = .readyToMutate
            case (.readyToMutate, .mutationBoundaryPersisted): next = .committing
            case (.committing, .providerCompleted): next = .verifying
            case (.verifying, .formatVerified): next = .mounting
            case (.mounting, .mountVerified): next = .succeeded
            case (.mounting, .leaveUnmounted): next = .formattedUnmounted
            case (.mounting, .mountFailed): next = .formattedMountFailed
            case (.cancellingBeforeMutation, .cleanupCompleted): next = .cancelledBeforeMutation
            default: throw OperationTransitionError(phase: phase, event: event)
            }
        }
        return OperationState(phase: next, mutationBoundaryPersisted: mutationBoundaryPersisted || event == .mutationBoundaryPersisted)
    }
}

/// A clean NTFS probe is necessary for write admission; provider qualification is checked separately.
public enum NTFSWritePolicy {
    public static func permitsExistingVolume(_ volume: VolumeSnapshot) -> Bool {
        volume.filesystem == .ntfs && volume.health == .clean && volume.encryption == .none
    }
}
