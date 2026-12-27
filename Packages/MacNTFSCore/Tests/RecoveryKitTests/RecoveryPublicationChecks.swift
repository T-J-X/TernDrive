#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Testing
@testable import RecoveryKit

/// Only the in-memory write loop runs. No descriptor or destination is opened.
@Suite
struct RecoveryPublicationChecks {
    @Test(arguments: [1, 1_048_575, 1_048_576, 1_048_577, 2_097_152, 2_097_191])
    func writesContiguousChunksWithOneSync(_ size: Int) throws {
        var checks = 0, writes = 0, bytes = 0, syncs = 0
        try RecoveryFS.writeChunks(byteCount: size, validateOutput: { checks += 1 }, writeChunk: { offset, count in
            #expect(checks == writes + 1)
            #expect(offset == bytes)
            #expect(count == min(1_048_576, size - bytes))
            writes += 1
            bytes += count
            return count
        }, sync: {
            #expect(bytes == size)
            #expect(checks == writes + 1)
            syncs += 1
        })
        #expect(writes == (size + 1_048_575) / 1_048_576)
        #expect(checks == writes + 2)
        #expect(syncs == 1)
    }

    @Test func interruptedShortWriteRechecksAndResumesAtTheFirstUnwrittenByte() throws {
        var offsets = [Int](), lengths = [Int]()
        var checks = 0, syncs = 0
        try RecoveryFS.writeChunks(byteCount: 13, validateOutput: { checks += 1 }, writeChunk: { offset, count in
            offsets.append(offset)
            lengths.append(count)
            #expect(checks == offsets.count)
            switch offsets.count {
            case 1: return 4
            case 2: throw RecoveryFailure.io(EINTR)
            default: return count
            }
        }, sync: { syncs += 1 })
        #expect(offsets == [0, 4, 4])
        #expect(lengths == [13, 9, 9])
        #expect(checks == 5)
        #expect(syncs == 1)
    }

    @Test(arguments: [0, -1, Int.min])
    func invalidSizeDoesNoWork(_ size: Int) {
        var events = 0
        #expect(throws: RecoveryFailure.outputLimit) {
            try RecoveryFS.writeChunks(byteCount: size, validateOutput: { events += 1 },
                writeChunk: { _, count in events += 1; return count }, sync: { events += 1 })
        }
        #expect(events == 0)
    }

    @Test(arguments: [-1, 0, 1_048_577, Int.max])
    func invalidWriteCountCannotAdvanceOrSync(_ returned: Int) {
        var writes = 0, syncs = 0
        #expect(throws: RecoveryFailure.io(EIO)) {
            try RecoveryFS.writeChunks(byteCount: 2_097_152, validateOutput: {}, writeChunk: { _, _ in
                writes += 1
                guard writes == 1 else { throw RecoveryFailure.workerRefused }
                return returned
            }, sync: { syncs += 1 })
        }
        #expect(writes == 1)
        #expect(syncs == 0)
    }

    enum Revocation: CaseIterable, Sendable {
        case beforeWrite, duringWrite, duringInterruptedWrite, beforeSync, duringSync
    }

    @Test(arguments: Revocation.allCases)
    func revokedOutputCannotFinish(_ point: Revocation) {
        var revoked = point == .beforeWrite
        var writes = 0, syncs = 0
        let size = point == .duringWrite ? 1_048_577 : 8
        #expect(throws: RecoveryFailure.destinationChanged) {
            try RecoveryFS.writeChunks(byteCount: size, validateOutput: {
                if revoked { throw RecoveryFailure.destinationChanged }
            }, writeChunk: { _, count in
                writes += 1
                guard writes == 1 else { throw RecoveryFailure.workerRefused }
                revoked = point != .duringSync
                if point == .duringInterruptedWrite { throw RecoveryFailure.io(EINTR) }
                return count
            }, sync: {
                syncs += 1
                revoked = true
            })
        }
        #expect(writes == (point == .beforeWrite ? 0 : 1))
        #expect(syncs == (point == .duringSync ? 1 : 0))
    }

    @Test func cancellationAndIOErrorsKeepTheirOriginalReason() {
        var writes = 0, syncs = 0
        #expect(throws: RecoveryFailure.cancelled) {
            try RecoveryFS.writeChunks(byteCount: 2, validateOutput: {
                if writes > 0 { throw RecoveryFailure.cancelled }
            }, writeChunk: { _, _ in writes += 1; return 1 }, sync: { syncs += 1 })
        }
        #expect(writes == 1)
        #expect(throws: RecoveryFailure.io(ENOSPC)) {
            try RecoveryFS.writeChunks(byteCount: 2, validateOutput: {}, writeChunk: { _, _ in
                throw RecoveryFailure.io(ENOSPC)
            }, sync: { syncs += 1 })
        }
        #expect(syncs == 0)
        #expect(throws: RecoveryFailure.io(EINTR)) {
            try RecoveryFS.writeChunks(byteCount: 2, validateOutput: {}, writeChunk: { _, count in count }, sync: {
                syncs += 1
                guard syncs == 1 else { throw RecoveryFailure.workerRefused }
                throw RecoveryFailure.io(EINTR)
            })
        }
        #expect(syncs == 1)
    }

    enum ReceiptEvent: CaseIterable, Sendable {
        case ready, initialRevocation, syncFailure, cancellationAfterSync, collision
        case revocationDuringInstall, changedName, revocationDuringConfirmation
    }

    @Test(arguments: ReceiptEvent.allCases)
    func onlyConfirmedReceiptsFinish(_ event: ReceiptEvent) {
        var current = event != .initialRevocation
        var prepared = false, installed = false, confirmed = false
        var failure: RecoveryFailure?
        do {
            try NativeRecoveryScan.publishReceipt(validateOutput: {
                guard current else { throw RecoveryFailure.destinationChanged }
                if event == .cancellationAfterSync && prepared { throw RecoveryFailure.cancelled }
            }, prepare: {
                #expect(!prepared)
                if event == .syncFailure { throw RecoveryFailure.io(EIO) }
                prepared = true
                return 37
            }, install: { stamp in
                #expect(prepared && !installed)
                #expect(stamp == 37)
                if event == .collision { throw RecoveryFailure.io(EEXIST) }
                installed = true
                if event == .revocationDuringInstall { current = false }
            }, confirm: { stamp in
                #expect(installed && !confirmed)
                #expect(stamp == 37)
                if event == .changedName { throw RecoveryFailure.destinationChanged }
                confirmed = true
                if event == .revocationDuringConfirmation { current = false }
            })
        } catch { failure = error as? RecoveryFailure }
        #expect(prepared == ![.initialRevocation, .syncFailure].contains(event))
        #expect(installed == [.ready, .revocationDuringInstall, .changedName, .revocationDuringConfirmation].contains(event))
        #expect(confirmed == [.ready, .revocationDuringConfirmation].contains(event))
        switch event {
        case .ready: #expect(failure == nil)
        case .syncFailure: #expect(failure == .io(EIO))
        case .cancellationAfterSync: #expect(failure == .cancelled)
        case .collision: #expect(failure == .io(EEXIST))
        default: #expect(failure == .destinationChanged)
        }
    }
}
