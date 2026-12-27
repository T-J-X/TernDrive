import Synchronization

/// One guard per scan. The scanner's Boolean stop callback cannot say which
/// observation failed. Keep each reason independently through worker drain.
final class RecoveryScanGuard: Sendable {
    struct Snapshot: Sendable, Equatable {
        fileprivate(set) var sourceChanged = false
        fileprivate(set) var destinationChanged = false
        fileprivate(set) var cancelled = false

        var failure: RecoveryFailure? {
            if destinationChanged { return .destinationChanged }
            if sourceChanged { return .sourceChanged }
            return cancelled ? .cancelled : nil
        }
    }

    private let state = Mutex(Snapshot())
    private let sourceIsCurrent: @Sendable () -> Bool
    private let outputIsCurrent: @Sendable () -> Bool
    private let cancellationRequested: @Sendable () -> Bool

    init(sourceIsCurrent: @escaping @Sendable () -> Bool,
         outputIsCurrent: @escaping @Sendable () -> Bool,
         cancellationRequested: @escaping @Sendable () -> Bool) {
        self.sourceIsCurrent = sourceIsCurrent
        self.outputIsCurrent = outputIsCurrent
        self.cancellationRequested = cancellationRequested
    }

    /// No callbacks. A clean snapshot alone cannot authorize publication.
    var snapshot: Snapshot { state.withLock { $0 } }

    /// Run probes outside the lock. Publish each failure immediately, so a
    /// slower successful probe on another worker can never clear a stop.
    @discardableResult
    func observe() -> Snapshot {
        if !sourceIsCurrent() { state.withLock { $0.sourceChanged = true } }
        if !outputIsCurrent() { state.withLock { $0.destinationChanged = true } }
        if cancellationRequested() { state.withLock { $0.cancelled = true } }
        return snapshot
    }

    /// Use at scanner checkpoints. After a stop, only explicit observations
    /// (for example at completion) need to revisit the retained handles.
    func shouldStop() -> Bool {
        snapshot.failure != nil || observe().failure != nil
    }

    func check() throws {
        if let failure = observe().failure { throw failure }
    }

    /// The scanner or writer may observe a change between two successful probes.
    /// A Boolean stop is also reported as cancelled, so it cannot prove user intent.
    func record(_ error: any Error) {
        switch error as? RecoveryFailure {
        case .sourceChanged, .sourceUnsupported: state.withLock { $0.sourceChanged = true }
        case .destinationChanged, .readOnlyDestination, .unsupportedDestination:
            state.withLock { $0.destinationChanged = true }
        default: break
        }
    }

    /// Evidence already produced by the callback remains available to the
    /// caller, but an invalidated handoff cannot return a successful result.
    func checked<T>(_ body: () throws -> T) throws -> T {
        try check()
        let result: T
        do {
            result = try body()
        } catch {
            record(error)
            observe()
            throw error
        }
        try check()
        return result
    }

    struct Outcome: Sendable, Equatable {
        let completed: Bool
        let cancelled: Bool
        let sourceUnchanged: Bool
        let destinationUnchanged: Bool
        let publicationUnconfirmed: Bool
        let issue: String?

        static let destinationIssue = "The destination disconnected or changed. Existing output was left in place."
        static let publicationIssue = "The recovery receipt could not be confirmed. Check existing output before using it."

        init(_ state: Snapshot, error: (any Error)?, verified: Bool, publicationFailed: Bool) {
            sourceUnchanged = !state.sourceChanged
            destinationUnchanged = !state.destinationChanged
            publicationUnconfirmed = publicationFailed
            cancelled = sourceUnchanged && destinationUnchanged && (state.cancelled || error is CancellationError)
            var warnings: [String] = []
            if !destinationUnchanged { warnings.append(Self.destinationIssue) }
            if !sourceUnchanged { warnings.append("The source image changed or could no longer be confirmed. Treat recovered files as partial results.") }
            if cancelled { warnings.append("Recovery was cancelled. Completed candidates and any partial current file were preserved.") }
            if warnings.isEmpty {
                switch error as? RecoveryFailure {
                case .outputLimit:
                    warnings.append("Recovery reached the output limit for file count or size. Existing files were preserved.")
                case .io(let code):
                    warnings.append("Recovery stopped after an input or output error (code \(code)). Existing candidates were preserved.")
                default:
                    if error != nil || !verified {
                        warnings.append("The scan could not verify all candidates. Existing output was preserved.")
                    }
                }
            }
            if publicationFailed {
                warnings.append(Self.publicationIssue)
            }
            completed = warnings.isEmpty
            issue = completed ? nil : warnings.joined(separator: " ")
        }
    }

    /// Drain workers first. A partial result may still be recorded on the original
    /// destination. A new failure during publication invalidates the proposed receipt.
    func finish(scanError: (any Error)?, verified: Bool,
                publish: (_ outcome: Outcome, _ validate: () throws -> Void) throws -> Void) -> Outcome {
        if let scanError { record(scanError) }
        let initial = observe()
        let proposal = Outcome(initial, error: scanError, verified: verified, publicationFailed: false)
        guard !initial.destinationChanged else { return proposal }
        func validate() throws {
            let latest = observe()
            guard !latest.destinationChanged else { throw RecoveryFailure.destinationChanged }
            guard initial.sourceChanged || !latest.sourceChanged else { throw RecoveryFailure.sourceChanged }
            guard initial.cancelled || !latest.cancelled else { throw RecoveryFailure.cancelled }
        }
        do {
            try validate()
            try publish(proposal, validate)
            try validate()
            return proposal
        } catch {
            record(error)
            return Outcome(observe(), error: scanError, verified: verified, publicationFailed: true)
        }
    }
}
