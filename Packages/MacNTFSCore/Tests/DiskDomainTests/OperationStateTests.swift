import Foundation
import Testing
@testable import DiskDomain

@Suite("Irreversible operation lifecycle")
struct OperationStateTests {
    let precommitEvents: [OperationEvent] = [.authorizationGranted, .beginAcquiring, .ownershipAcquired,
                                           .normalUnmountCompleted, .identityRevalidated]

    func ready() throws -> OperationState {
        try precommitEvents.reduce(OperationState()) { try $0.applying($1) }
    }

    @Test func `Every precommit phase cancels only after cleanup finishes`() throws {
        var state = OperationState()
        for event in precommitEvents {
            #expect(state.cancellationDecision() == .cleanupBeforeCancellation)
            let pending = try state.applying(.cancelRequested)
            #expect(pending.phase == .cancellingBeforeMutation)
            #expect(pending.cancellationDecision() == .pendingCleanup)
            #expect(try pending.applying(.cleanupCompleted).phase == .cancelledBeforeMutation)
            state = try state.applying(event)
        }
        #expect(try state.applying(.cancelRequested).applying(.cleanupCompleted).phase == .cancelledBeforeMutation)
    }

    @Test func `Provider mutation cannot precede durable boundary evidence`() throws {
        let prepared = OperationState()
        #expect(throws: OperationTransitionError.self) { try prepared.applying(.mutationBoundaryPersisted) }
        let before = try ready()
        #expect(!before.mutationBoundaryPersisted)
        #expect(throws: OperationTransitionError.self) { try before.applying(.providerCompleted) }
        let committed = try before.applying(.mutationBoundaryPersisted)
        #expect(committed.mutationBoundaryPersisted)
        #expect(committed.cancellationDecision() == .unavailableAfterMutation)
        #expect(committed.cancellationDecision(provider: .documentedSafeCheckpoint) == .deferredToProviderSafePoint)
        #expect(throws: OperationTransitionError.self) { try committed.applying(.cancelRequested) }
    }

    @Test func `Committed disconnect or restart is uncertain and never replayable`() throws {
        let committed = try ready().applying(.mutationBoundaryPersisted)
        for event in [OperationEvent.deviceDisconnected, .helperRestarted] {
            let interrupted = try committed.applying(event)
            #expect(interrupted.phase == .outcomeUnknown)
            #expect(interrupted.mutationBoundaryPersisted)
            #expect(throws: OperationTransitionError.self) { try interrupted.applying(.beginAcquiring) }
        }
    }

    @Test func `Formatter exit is not verified success and mount failure remains distinct`() throws {
        let verifying = try ready().applying(.mutationBoundaryPersisted).applying(.providerCompleted)
        #expect(verifying.phase == .verifying)
        #expect(!verifying.phase.isTerminal)
        #expect(throws: OperationTransitionError.self) { try verifying.applying(.mountVerified) }
        let mounting = try verifying.applying(.formatVerified)
        #expect(try mounting.applying(.mountFailed).phase == .formattedMountFailed)
        #expect(try mounting.applying(.leaveUnmounted).phase == .formattedUnmounted)
        let finished = try mounting.applying(.mountVerified)
        #expect(finished.phase == .succeeded)
        #expect(finished.cancellationDecision() == .alreadyTerminal)
    }

    @Test(arguments: [VolumeHealth.dirty, .hibernated, .unsupported, .unknown])
    func `Unsafe or unknown NTFS state refuses writing`(health: VolumeHealth) {
        #expect(!NTFSWritePolicy.permitsExistingVolume(VolumeSnapshot(filesystem: .ntfs, health: health, encryption: .none)))
        #expect(!NTFSWritePolicy.permitsExistingVolume(VolumeSnapshot(filesystem: .ntfs, health: .clean, encryption: .unknown)))
        #expect(NTFSWritePolicy.permitsExistingVolume(VolumeSnapshot(filesystem: .ntfs, health: .clean, encryption: .none)))
    }

    @Test func `Persisted phase cannot omit its destructive boundary`() throws {
        let contradictory = Data(#"{"phase":"committing","mutationBoundaryPersisted":false}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(OperationState.self, from: contradictory) }
        let committed = try ready().applying(.mutationBoundaryPersisted)
        #expect(try JSONDecoder().decode(OperationState.self, from: JSONEncoder().encode(committed)) == committed)
    }
}
