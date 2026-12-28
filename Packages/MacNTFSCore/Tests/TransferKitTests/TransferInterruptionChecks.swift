import DiskDomain
import Foundation
import Testing
@testable import TransferKit

/// No filesystem access. A registration and synchronous probes stand in for
/// the live destination, source observation and cancellation boundary.
struct TransferInterruptionChecks {
    private let destination = MountIdentity(mountID: UUID(), generation: 3,
        disk: DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 2, bsdName: "fixture"),
        filesystemID: "8:4", mountPath: "/Volumes/Fixture", accessMode: .readWrite, ownerUserID: 501)

    @Test func cancellationRequiresAnUninterruptedSelection() {
        for signal in [CancellationError(), TransferFailure.cancelled] as [any Error] {
            #expect(TransferFailure.observed(signal, destinationCurrent: true) == .cancelled)
            #expect(TransferFailure.observed(signal, destinationCurrent: false) == .identityChanged)
        }
    }

    @Test func destinationWithdrawalDoesNotHideOtherFailures() {
        for failure in [TransferFailure.sourceChanged, .publicationUncertain(path: "file"), .receiptUnavailable,
                        .noSpace, .verificationFailed, .io(operation: "read", code: 5)] {
            #expect(TransferFailure.observed(failure, destinationCurrent: false) == failure)
        }
        struct Unrecognized: Error {}
        #expect(TransferFailure.observed(Unrecognized(), destinationCurrent: false) == nil)
    }

    @Test func aRetryMustObserveTheSourceAgain() throws {
        let registry = TransferMountRegistry()
        registry.update([destination])
        let selected = try #require(registry.registration(for: destination))
        var probes = 0
        func current() -> Bool { probes += 1; return probes == 1 }
        try selected.checkPublication(in: registry, sourceIsCurrent: current, validateDestination: {}, checkCancellation: {})
        #expect(throws: TransferFailure.sourceChanged) {
            try selected.checkPublication(in: registry, sourceIsCurrent: current, validateDestination: {}, checkCancellation: {})
        }
        #expect(probes == 2)
    }

    @Test func aRevokedSelectionDoesNotProbeTheSourceOrPublish() throws {
        let registry = TransferMountRegistry()
        registry.update([destination])
        let selected = try #require(registry.registration(for: destination))
        registry.update([])
        registry.update([destination])
        var probed = false
        #expect(throws: TransferFailure.identityChanged) {
            try selected.checkPublication(in: registry, sourceIsCurrent: { probed = true; return true },
                                          validateDestination: {}, checkCancellation: { throw TransferFailure.cancelled })
        }
        #expect(!probed)
    }

    @Test func destinationLossDuringFinalObservationSurvivesReappearance() throws {
        let registry = TransferMountRegistry()
        registry.update([destination])
        for cancel in [false, true] {
            let selected = try #require(registry.registration(for: destination))
            #expect(throws: TransferFailure.identityChanged) {
                try selected.checkPublication(in: registry, sourceIsCurrent: {
                    registry.update([])
                    registry.update([destination])
                    return true
                }, validateDestination: {}, checkCancellation: { if cancel { throw CancellationError() } })
            }
        }
    }

    @Test func aCurrentSelectionHonorsCancellationBeforePublication() throws {
        let registry = TransferMountRegistry()
        registry.update([destination])
        let selected = try #require(registry.registration(for: destination))
        #expect(throws: TransferFailure.cancelled) {
            try selected.checkPublication(in: registry, sourceIsCurrent: { true },
                                          validateDestination: {}, checkCancellation: { throw CancellationError() })
        }
    }

    @Test func destinationRevalidationFollowsEverySourceObservation() throws {
        let registry = TransferMountRegistry()
        registry.update([destination])
        let selected = try #require(registry.registration(for: destination))
        var order: [String] = []
        func observe() throws {
            try selected.checkPublication(in: registry, sourceIsCurrent: {
                order.append("source")
                return true
            }, validateDestination: {
                order.append("staging")
                if order.count > 3 { throw TransferFailure.identityChanged }
            }, checkCancellation: { order.append("cancel") })
        }
        try observe()
        #expect(throws: TransferFailure.identityChanged) { try observe() }
        #expect(order == ["source", "staging", "cancel", "source", "staging"])
    }

    @Test func withdrawalDuringDestinationProbeCannotReachFinalCallback() throws {
        let registry = TransferMountRegistry()
        registry.update([destination])
        for interrupted in [false, true] {
            let selected = try #require(registry.registration(for: destination))
            var reached = false
            #expect(throws: TransferFailure.identityChanged) {
                try selected.checkPublication(in: registry, sourceIsCurrent: { true }, validateDestination: {
                    registry.update([])
                    registry.update([destination])
                    if interrupted { throw CancellationError() }
                }, checkCancellation: { reached = true })
            }
            #expect(!reached)
        }
    }

    @Test func sourceChangeStopsBeforeTheDestinationProbeEvenWhenTheSelectionExpires() throws {
        let registry = TransferMountRegistry()
        registry.update([destination])
        let selected = try #require(registry.registration(for: destination))
        var reached = false
        #expect(throws: TransferFailure.sourceChanged) {
            try selected.checkPublication(in: registry, sourceIsCurrent: {
                registry.update([])
                return false
            }, validateDestination: { reached = true }, checkCancellation: { throw CancellationError() })
        }
        #expect(!reached)
    }

    @Test func attemptedBytesIncludeSuccessfulShortWritesBeforeAnInterruption() throws {
        for error in [TransferFailure.cancelled, .identityChanged, .noSpace, .io(operation: "write", code: 5)] {
            var attempted: UInt64 = 17
            var offsets: [Int] = []
            #expect(throws: error) {
                try TransferWriteLoop.run(count: 8, attempted: &attempted) { offset, remaining in
                    offsets.append(offset)
                    #expect(remaining == 8 - offset)
                    if offset >= 4 { throw error }
                    return 2
                }
            }
            #expect(attempted == 21)
            #expect(offsets == [0, 2, 4])
            try TransferWriteLoop.run(count: 3, attempted: &attempted) { _, remaining in remaining }
            #expect(attempted == 24)
        }
    }

    @Test func invalidWriteCountsCannotWrapOrInventProgress() throws {
        var attempted = UInt64.max - 1
        var called = false
        #expect(throws: TransferFailure.io(operation: "write count overflow", code: EOVERFLOW)) {
            try TransferWriteLoop.run(count: 2, attempted: &attempted) { _, _ in called = true; return 1 }
        }
        try TransferWriteLoop.run(count: 0, attempted: &attempted) { _, _ in called = true; return 1 }
        #expect(!called)
        for invalid in [-1, 0, 2] {
            #expect(throws: TransferFailure.io(operation: "invalid write count", code: EIO)) {
                try TransferWriteLoop.run(count: 1, attempted: &attempted) { _, _ in invalid }
            }
        }
        #expect(attempted == UInt64.max - 1)
    }

    @Test func savedTotalsMustFitAllRetainedAndOmittedItemOutcomes() {
        let rows: [(TransferItemOutcome, TransferFailure?)] = [
            (.copied, nil), (.directoryCreated, nil), (.directoryCreated, nil), (.cancelled, .cancelled),
            (.skipped, .conflict), (.conflict, .conflict), (.copied, .publicationUncertain(path: "file"))
        ]
        func valid(_ copied: Int, _ skipped: Int, _ failed: Int, total: Int = 7) -> Bool {
            TransferReceipt.acceptsTotals(copied: copied, skipped: skipped, failed: failed, total: total, retained: rows)
        }
        #expect(valid(1, 1, 2))
        #expect(valid(2, 1, 3, total: 9))
        #expect(!valid(2, 1, 3, total: 8))
        #expect(!valid(0, 1, 2))
        #expect(!valid(1, 0, 2))
        #expect(!valid(1, 1, 1))
        #expect(!valid(2, 1, 2))
        #expect(!valid(1, 2, 2))
        #expect(!valid(1, 1, 3))
        #expect(!valid(1, 1, 2, total: 6))
        #expect(!valid(-1, 1, 2))
        #expect(!valid(Int.max, Int.max, 2, total: Int.max))
    }

    private func receipt(stopped: Bool, failure: TransferFailure? = nil) -> TransferReceipt {
        let verified = TransferItemReceipt(relativePath: "complete", outcome: .copied,
            bytesCopied: 11, sha256: String(repeating: "a", count: 64), failure: nil,
            warnings: [], remainingTemporaryPaths: nil)
        var items = [verified]
        if let failure {
            items.append(TransferItemReceipt(relativePath: "next", outcome: .failed, bytesCopied: 0,
                sha256: nil, failure: failure, warnings: [], remainingTemporaryPaths: ["staged"]))
        }
        return TransferReceipt(jobID: UUID(), destination: destination, copiedFiles: 1,
            skippedItems: 0, failedItems: failure == nil ? 0 : 1, bytesCopied: stopped || failure != nil ? 17 : 11,
            cancelled: stopped, recentItems: items, itemCount: items.count,
            journalURL: URL(filePath: "/fixture/unused", directoryHint: .notDirectory),
            cleanupDeferred: failure == nil ? [] : ["staged"])
    }

    @Test func lateLossKeepsPartialEvidenceAndNeverRewritesTheWorkerReceipt() throws {
        for worker in [receipt(stopped: true), receipt(stopped: false, failure: .sourceChanged),
                       receipt(stopped: false, failure: .publicationUncertain(path: "next"))] {
            let delivered = try worker.received(jobID: worker.jobID, destination: destination, selectionCurrent: false)
            #expect(!worker.destinationChanged)
            #expect(delivered.destinationChanged)
            #expect(delivered.cancelled == worker.cancelled)
            #expect(delivered.recentItems.last?.failure == worker.recentItems.last?.failure)
            #expect(delivered.recentItems.first?.sha256 == worker.recentItems.first?.sha256)
            #expect(delivered.bytesCopied == 17 && delivered.recentItems.first?.bytesCopied == 11)
            #expect(delivered.copiedFiles == 1 && delivered.failedItems == worker.failedItems)
            #expect(delivered.itemCount == worker.itemCount && delivered.cleanupDeferred == worker.cleanupDeferred)
            let repeated = try delivered.received(jobID: worker.jobID, destination: destination, selectionCurrent: true)
            #expect(repeated.destinationChanged)
        }
    }

    @Test func deliveryRejectsStaleSuccessAndMismatchedPartialReceipts() throws {
        let clean = receipt(stopped: false)
        let accepted = try clean.received(jobID: clean.jobID, destination: destination, selectionCurrent: true)
        #expect(!accepted.destinationChanged)
        #expect(throws: TransferFailure.identityChanged) {
            _ = try clean.received(jobID: clean.jobID, destination: destination, selectionCurrent: false)
        }
        let partial = receipt(stopped: true)
        #expect(throws: TransferFailure.identityChanged) {
            _ = try partial.received(jobID: UUID(), destination: destination, selectionCurrent: false)
        }
        let other = TransferInterruptionChecks().destination
        #expect(throws: TransferFailure.identityChanged) {
            _ = try partial.received(jobID: partial.jobID, destination: other, selectionCurrent: true)
        }
    }
}
