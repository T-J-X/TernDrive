import Foundation
import Synchronization
import Testing
@testable import RecoveryKit

/// Only in-memory guard observations and the receipt publication callbacks run.
struct RecoveryFinalizationChecks {
    @Test func staleOrInconsistentProgressCannotReplaceANewerObservation() {
        let job = UUID()
        func value(_ consumed: UInt64, _ found: Int, image: UInt64 = 8192, id: UUID? = nil) -> RecoveryProgress {
            .init(jobID: id ?? job, imageBytes: image, bytesRead: consumed, phase: "Scan", candidatesFound: found)
        }
        let current = value(4096, 3)
        #expect(current.follows(nil) && value(8192, 3).follows(current))
        #expect(value(4096, 4).follows(current))
        for update in [value(4095, 3), value(4096, 2), value(4096, 3, id: UUID()), value(4096, 3, image: 8193)] {
            #expect(!update.follows(current))
        }
        for update in [value(0, 0, image: 0), value(8193, 3), value(0, -1),
                       value(0, RecoveryLimits.maximumCandidateFiles + 1)] {
            #expect(!update.follows(nil))
        }
        #expect(!value(8193, 3).follows(current))
    }

    private final class Signals: Sendable {
        private let value = Mutex<RecoveryFailure?>(nil)
        func set(_ reason: RecoveryFailure?) { value.withLock { $0 = reason } }
        private var current: RecoveryFailure? { value.withLock { $0 } }

        func makeGuard() -> RecoveryScanGuard {
            RecoveryScanGuard(sourceIsCurrent: { self.current != .sourceChanged },
                              outputIsCurrent: { self.current != .destinationChanged },
                              cancellationRequested: { self.current == .cancelled })
        }
    }

    enum Step: Int, CaseIterable, Sendable {
        case begin, prepare, install, confirm, afterConfirmation
    }

    /// The last step is outside the publisher's own final validation. The
    /// caller must still verify its observations after this callback returns.
    private func publish(_ validate: () throws -> Void, step: (Step) throws -> Void) throws {
        try step(.begin)
        try NativeRecoveryScan.publishReceipt(validateOutput: validate, prepare: {
            try step(.prepare)
            return 17
        }, install: { stamp in
            #expect(stamp == 17)
            try step(.install)
        }, confirm: { stamp in
            #expect(stamp == 17)
            try step(.confirm)
        })
        try step(.afterConfirmation)
    }

    private func expectPartial(_ outcome: RecoveryScanGuard.Outcome, source: Bool = true,
                               destination: Bool = true, cancelled: Bool = false) {
        #expect(!outcome.completed)
        #expect(outcome.cancelled == cancelled)
        #expect(outcome.sourceUnchanged == source)
        #expect(outcome.destinationUnchanged == destination)
        #expect(outcome.issue?.isEmpty == false)
    }

    @Test(arguments: [true, false])
    func completionRequiresVerificationAndConfirmedPublication(_ verified: Bool) {
        let gate = Signals().makeGuard()
        var steps: [Step] = []
        let result = gate.finish(scanError: nil, verified: verified) { draft, validate in
            #expect(draft.completed == verified)
            try publish(validate) { steps.append($0) }
        }
        #expect(steps == Step.allCases)
        #expect(!result.publicationUnconfirmed)
        if verified {
            #expect(result.completed && !result.cancelled && result.issue == nil)
            #expect(result.sourceUnchanged && result.destinationUnchanged)
        } else {
            expectPartial(result)
        }
    }

    @Test func workerSourceFailureSurvivesSuccessfulFinalObservations() async {
        let gate = Signals().makeGuard()
        let worker = Task.detached { () throws -> Void in throw RecoveryFailure.sourceChanged }
        guard case let .failure(error) = await worker.result else {
            Issue.record("The injected worker did not report its source failure.")
            return
        }
        var steps: [Step] = []
        let result = gate.finish(scanError: error, verified: false) { draft, validate in
            expectPartial(draft, source: false)
            try publish(validate) { steps.append($0) }
        }
        #expect(steps == Step.allCases)
        expectPartial(result, source: false)
        #expect(gate.observe().sourceChanged)
    }

    @Test func taskCancellationAndAnUnexplainedBooleanStopStayDistinct() {
        let stopped = Signals().makeGuard().finish(scanError: RecoveryFailure.cancelled, verified: false) { _, validate in
            try validate()
        }
        expectPartial(stopped)
        let cancelled = Signals().makeGuard().finish(scanError: CancellationError(), verified: false) { _, validate in
            try validate()
        }
        expectPartial(cancelled, cancelled: true)
    }

    @Test(arguments: [RecoveryFailure.sourceUnsupported, .readOnlyDestination, .unsupportedDestination])
    func lateWorkerRefusalsRetainTheirIdentityBoundary(_ failure: RecoveryFailure) {
        let gate = Signals().makeGuard()
        gate.record(failure)
        var published = 0
        let result = gate.finish(scanError: CancellationError(), verified: false) { _, validate in
            try validate()
            published += 1
        }
        let sourceLost = failure == .sourceUnsupported
        #expect(published == (sourceLost ? 1 : 0))
        expectPartial(result, source: !sourceLost, destination: sourceLost)
    }

    @Test(arguments: [RecoveryFailure.cancelled, .sourceChanged])
    func knownPartialScanCanPublishOnceOnCurrentOutput(_ reason: RecoveryFailure) {
        let signals = Signals()
        let gate = signals.makeGuard()
        signals.set(reason)
        #expect(gate.shouldStop())
        var steps: [Step] = []
        let result = gate.finish(scanError: RecoveryFailure.cancelled, verified: false) { draft, validate in
            expectPartial(draft, source: reason != .sourceChanged, cancelled: reason == .cancelled)
            try publish(validate) { steps.append($0) }
        }
        #expect(steps == Step.allCases)
        expectPartial(result, source: reason != .sourceChanged, cancelled: reason == .cancelled)
    }

    @Test(arguments: [false, true])
    func transientReplacementBlocksPublicationEvenIfCancellationFollows(_ explicit: Bool) {
        let signals = Signals()
        let gate = signals.makeGuard()
        signals.set(.destinationChanged)
        #expect(gate.shouldStop())
        signals.set(explicit ? .cancelled : nil)
        let result = gate.finish(scanError: RecoveryFailure.cancelled, verified: false) { _, _ in
            Issue.record("A previously invalidated destination received a receipt.")
        }
        expectPartial(result, destination: false)
        #expect(gate.snapshot.cancelled == explicit)
        #expect(gate.snapshot.failure == .destinationChanged)
    }

    @Test(arguments: Step.allCases, [RecoveryFailure.sourceChanged, .destinationChanged, .cancelled])
    func lateFailureStopsFurtherPublication(_ step: Step, _ reason: RecoveryFailure) {
        let signals = Signals()
        let gate = signals.makeGuard()
        var steps: [Step] = []
        let result = gate.finish(scanError: nil, verified: true) { draft, validate in
            #expect(draft.completed && draft.issue == nil)
            try publish(validate) { event in
                steps.append(event)
                if step == event { signals.set(reason) }
            }
        }
        #expect(steps == Array(Step.allCases.prefix(step.rawValue + 1)))
        #expect(result.publicationUnconfirmed)
        expectPartial(result, source: reason != .sourceChanged, destination: reason != .destinationChanged,
                      cancelled: reason == .cancelled)
        signals.set(nil)
        #expect(gate.observe().failure == reason)
    }

    @Test(arguments: [RecoveryFailure.sourceChanged, .destinationChanged, .io(5)])
    func publisherErrorsAreRetainedEvenWhenAllProbesSucceed(_ error: RecoveryFailure) {
        let gate = Signals().makeGuard()
        var steps: [Step] = []
        let result = gate.finish(scanError: nil, verified: true) { _, validate in
            try publish(validate) { event in
                steps.append(event)
                if event == .install { throw error }
            }
        }
        #expect(steps == [.begin, .prepare, .install])
        #expect(result.publicationUnconfirmed)
        expectPartial(result, source: error != .sourceChanged, destination: error != .destinationChanged)
    }

    @Test func lossDuringPartialPublicationPreservesBothIdentityFailures() {
        let signals = Signals()
        let gate = signals.makeGuard()
        gate.record(RecoveryFailure.sourceChanged)
        var steps: [Step] = []
        let result = gate.finish(scanError: RecoveryFailure.cancelled, verified: false) { draft, validate in
            expectPartial(draft, source: false)
            try publish(validate) { event in
                steps.append(event)
                if event == .prepare {
                    signals.set(.cancelled)
                    gate.observe()
                    signals.set(.destinationChanged)
                }
            }
        }
        #expect(steps == [.begin, .prepare])
        expectPartial(result, source: false, destination: false)
        let state = gate.snapshot
        #expect(state.sourceChanged && state.destinationChanged && state.cancelled)
        #expect(state.failure == .destinationChanged)
    }
}
