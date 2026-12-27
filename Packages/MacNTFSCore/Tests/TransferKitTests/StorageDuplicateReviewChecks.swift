import Testing
@testable import TransferKit

struct StorageDuplicateReviewChecks {
    @Test(arguments: [false, true])
    func disabledChecksNeverReportZero(partial: Bool) {
        let review = StorageDuplicateReview(requested: false, partial: partial, retainedGroups: 0, omittedGroups: 0)
        #expect(review.status == .notRequested)
        #expect(review.confirmedGroups == nil)
    }

    @Test func onlyACompletedCheckCanReportNoMatches() {
        let incomplete = StorageDuplicateReview(requested: true, partial: true, retainedGroups: 0, omittedGroups: 0)
        #expect(incomplete.status == .incomplete)
        #expect(incomplete.confirmedGroups == nil)

        let complete = StorageDuplicateReview(requested: true, partial: false, retainedGroups: 0, omittedGroups: 0)
        #expect(complete.status == .complete)
        #expect(complete.confirmedGroups == 0)
    }

    @Test(arguments: [false, true])
    func confirmedGroupsSurviveInterruptionAndDisplayLimits(partial: Bool) {
        let review = StorageDuplicateReview(requested: true, partial: partial, retainedGroups: 1_000, omittedGroups: 3)
        #expect(review.status == (partial ? .incomplete : .complete))
        #expect(review.confirmedGroups == 1_003)
    }
}
