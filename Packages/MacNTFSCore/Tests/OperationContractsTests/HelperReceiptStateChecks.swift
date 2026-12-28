import Foundation
import OperationContracts
import Testing

struct HelperReceiptStateChecks {
    private let planID = UUID()

    private func state(_ phase: HelperOperationPhase?, confirmed: UUID? = nil,
                       refused: Bool = false) -> HelperOperationReceiptState {
        .init(phase: phase, rejectedBeforeAdmission: refused, planID: planID, safeToRemovePlanID: confirmed)
    }

    @Test(arguments: [
        HelperOperationPhase.accepted, .unmounting, .readyToMutate, .mutating, .verifying,
        .cancellationPending, .mountingWritable, .mountedWritable, .unmountingOwned,
        .unmountedOwned, .ejectedOwned, .reconcilingOwned, .externallyRemoved, .succeeded,
        .cancelledBeforeMutation, .failedBeforeMutation, .failedAfterMutation, .outcomeUnknown
    ])
    func onlyAMatchingCompletedEjectCanConfirmRemoval(_ phase: HelperOperationPhase) {
        let recorded = HelperOperationReceiptState.recorded(phase)
        #expect(state(phase) == recorded)
        #expect(state(phase, confirmed: UUID()) == recorded)
        let expected: HelperOperationReceiptState = phase == .ejectedOwned ? .safeToRemove : recorded
        #expect(state(phase, confirmed: planID) == expected)
        #expect(state(phase, confirmed: planID, refused: true) == .refused)
    }

    @Test func anUnansweredRequestCannotInheritAConfirmation() {
        #expect(state(nil, confirmed: planID) == .noReply)
        #expect(state(nil, confirmed: planID, refused: true) == .refused)
        #expect(state(nil) != state(.outcomeUnknown))
    }

    @Test func cancellationMutationAndRemovalBoundariesRemainDistinct() {
        #expect(state(.cancellationPending) != state(.cancelledBeforeMutation))
        #expect(state(.readyToMutate) != state(.mutating))
        #expect(state(.failedBeforeMutation) != state(.failedAfterMutation))
        #expect(state(.unmountedOwned) != state(.succeeded))
        #expect(state(.externallyRemoved) != state(.ejectedOwned))
    }
}
