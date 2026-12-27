import Synchronization
import Testing
@testable import RecoveryKit

/// Every observation, handoff and publication step is an in-memory callback.
struct RecoveryScanGuardChecks {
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

    @Test(arguments: [RecoveryFailure.sourceChanged, .destinationChanged, .cancelled])
    func transientFailureBeforeHandoffCannotRestart(_ reason: RecoveryFailure) {
        let signals = Signals()
        let gate = signals.makeGuard()
        var actions = 0
        signals.set(reason)
        #expect(gate.shouldStop())
        signals.set(nil)
        #expect(throws: reason) { try gate.checked { actions += 1 } }
        #expect(actions == 0)
        let state = gate.snapshot
        #expect(state.sourceChanged == (reason == .sourceChanged))
        #expect(state.destinationChanged == (reason == .destinationChanged))
        #expect(state.cancelled == (reason == .cancelled))
    }

    @Test(arguments: [RecoveryFailure.sourceChanged, .destinationChanged, .cancelled])
    func observationAfterCallbackRejectsSuccessButPreservesEarlierWork(_ reason: RecoveryFailure) throws {
        let signals = Signals()
        let gate = signals.makeGuard()
        let first = try gate.checked { 13 }
        #expect(first == 13)
        var handedOff = [first]
        #expect(throws: reason) {
            try gate.checked {
                handedOff.append(17)
                signals.set(reason)
            }
        }
        signals.set(nil)
        #expect(throws: reason) { try gate.checked { handedOff.append(23) } }
        #expect(handedOff == [13, 17])
        #expect(gate.shouldStop())
    }

    @Test func failingCallbackPreservesItsErrorAndBothIdentityFailures() {
        let signals = Signals()
        let gate = signals.makeGuard()
        #expect(throws: RecoveryFailure.sourceChanged) {
            try gate.checked {
                signals.set(.destinationChanged)
                throw RecoveryFailure.sourceChanged
            }
        }
        signals.set(nil)
        let state = gate.observe()
        #expect(state.destinationChanged && state.sourceChanged && !state.cancelled)
        #expect(state.failure == .destinationChanged)
        #expect(throws: RecoveryFailure.destinationChanged) { try gate.check() }
    }

    @Test func booleanWorkerStopDoesNotInventCancellation() {
        let signals = Signals()
        let gate = signals.makeGuard()
        #expect(throws: RecoveryFailure.cancelled) {
            try gate.checked {
                signals.set(.destinationChanged)
                let stop = gate.shouldStop()
                signals.set(nil)
                if stop { throw RecoveryFailure.cancelled }
            }
        }
        #expect(gate.snapshot.failure == .destinationChanged)
        #expect(!gate.snapshot.cancelled)
    }

    @Test func sourceChangeStopsAdditionalChunksAndReceiptInstallation() {
        let signals = Signals()
        let writing = signals.makeGuard()
        var accepted = 0, syncs = 0
        #expect(throws: RecoveryFailure.sourceChanged) {
            try RecoveryFS.writeChunks(byteCount: 1_048_577, validateOutput: writing.check,
                writeChunk: { _, count in
                    accepted += count
                    signals.set(.sourceChanged)
                    return count
                }, sync: { syncs += 1 })
        }
        #expect(accepted == 1_048_576 && syncs == 0)
        signals.set(nil)
        #expect(writing.shouldStop())

        let publishing = signals.makeGuard()
        var installs = 0, confirmations = 0
        #expect(throws: RecoveryFailure.sourceChanged) {
            try NativeRecoveryScan.publishReceipt(validateOutput: publishing.check, prepare: {
                signals.set(.sourceChanged)
                return 1
            }, install: { _ in installs += 1 }, confirm: { _ in confirmations += 1 })
        }
        #expect(installs == 0 && confirmations == 0)
        #expect(publishing.snapshot.sourceChanged && !publishing.snapshot.cancelled)
    }

    private final class Pulse: Sendable {
        private let calls = Mutex(0)
        func fires(on index: Int) -> Bool {
            calls.withLock { counter in
                counter += 1
                return counter == index
            }
        }
    }

    @Test func concurrentSamplesRetainEachOneTimeFailure() async {
        let source = Pulse(), output = Pulse(), cancellation = Pulse()
        let gate = RecoveryScanGuard(sourceIsCurrent: { !source.fires(on: 3) },
                                     outputIsCurrent: { !output.fires(on: 5) },
                                     cancellationRequested: { cancellation.fires(on: 7) })
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 { group.addTask { _ = gate.observe() } }
        }
        let state = gate.observe()
        #expect(state.sourceChanged && state.destinationChanged && state.cancelled)
        #expect(state.failure == .destinationChanged)
    }
}
