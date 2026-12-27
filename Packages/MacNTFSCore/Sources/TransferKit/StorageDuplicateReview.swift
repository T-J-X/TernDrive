/// Duplicate evidence for one scan. Display limits omit paths or groups after verification.
public struct StorageDuplicateReview: Sendable, Equatable {
    public enum Status: Sendable, Equatable { case notRequested, incomplete, complete }

    public let status: Status
    /// Includes verified groups omitted from the bounded list. Only a complete check can report zero.
    public let confirmedGroups: Int?

    init(requested: Bool, partial: Bool, retainedGroups: Int, omittedGroups: Int) {
        guard requested else {
            status = .notRequested
            confirmedGroups = nil
            return
        }
        status = partial ? .incomplete : .complete
        let total = retainedGroups + omittedGroups
        confirmedGroups = partial && total == 0 ? nil : total
    }
}
