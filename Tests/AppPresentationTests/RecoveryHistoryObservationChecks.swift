import Foundation
import Testing
@testable import TernDrive
@testable import RecoveryKit
import DiskDomain

/// Synthetic observations only. History retains counts and status, never a usable mount or path.
struct RecoveryHistoryObservationChecks {
    private let request = RecoveryHistoryRecord.request(
        runID: UUID(), date: Date(timeIntervalSinceReferenceDate: 12), isSimulation: true)
    private let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "fixture-disk")

    private func receipt(cancelled: Bool = false, sourceOK: Bool = true) -> RecoveryReceipt {
        let mount = MountIdentity(mountID: UUID(), generation: 2, disk: disk, filesystemID: "fixture-fsid",
                                  mountPath: "/fixture-volume", accessMode: .readWrite, ownerUserID: 501)
        let complete = sourceOK && !cancelled
        return RecoveryReceipt(jobID: request.id, destinationMount: mount,
            directory: URL(fileURLWithPath: "/fixture-volume/private-folder", isDirectory: true),
            candidateFiles: 3, candidateBytes: 8_589_934_595, scanCompleted: complete, cancelled: cancelled,
            sourceObservationUnchanged: sourceOK, issue: complete ? nil : "private-diagnostic",
            directoryDevice: 11, directoryInode: 22, requiresDiscoveryRegistry: true)
    }

    private func observed(_ receipt: RecoveryReceipt) throws -> RecoveryHistoryRecord {
        let record = request.returned(receipt, date: Date(timeIntervalSinceReferenceDate: 17))
        let data = try JSONEncoder().encode(record)
        let text = String(decoding: data, as: UTF8.self)
        for marker in ["private-folder", "fixture-volume", "fixture-disk", "fixture-fsid", "private-diagnostic",
                       "directoryInode", "directoryDevice", "candidateStamps", receipt.destinationMount.mountID.uuidString,
                       disk.attachmentID.uuidString, disk.helperEpoch.uuidString] {
            #expect(!text.contains(marker))
        }
        if let issue = receipt.issue { #expect(!text.contains(issue)) }
        let decoded = try JSONDecoder().decode(RecoveryHistoryRecord.self, from: data)
        #expect(decoded == record && decoded.isValid && decoded.phase == .receiptObserved)
        let summary = try #require(decoded.summary)
        #expect(summary == RecoveryHistorySummary.observed(receipt))
        #expect(summary.enumerationEstablished && summary.candidateFiles == 3 && summary.candidateBytes == 8_589_934_595)
        return decoded
    }

    @Test(arguments: [true, false])
    func destinationLossPreservesBothObservationsAndOverridesCancellation(sourceOK: Bool) throws {
        let original = receipt(cancelled: sourceOK, sourceOK: sourceOK)
        let before = try observed(original)
        #expect(before.outcome == (sourceOK ? .cancelled : .partial))
        #expect(before.summary?.destinationObservationUnchanged == true)
        let lost = try observed(original.recordingDestinationChange())
        let summary = try #require(lost.summary)
        #expect(lost.outcome == .partial && summary.destinationObservationUnchanged == false)
        #expect(summary.sourceObservationUnchanged == sourceOK && summary.issueDetailsOmitted)
        #expect(!summary.cancelled && !summary.scanCompleted)
    }

    @Test func destinationLossAfterSuccessCannotBeRecordedAsCompletion() throws {
        let completed = receipt()
        let good = try observed(completed)
        #expect(good.outcome == .candidatesRecovered && good.summary?.scanCompleted == true)
        let lost = try observed(completed.recordingDestinationChange())
        #expect(lost.outcome == .partial && lost.summary?.scanCompleted == false)
        let flags: [WritableKeyPath<RecoveryHistorySummary, Bool>] = [\.scanCompleted, \.cancelled, \.issueDetailsOmitted]
        for field in flags {
            var invalid = lost
            invalid.summary?[keyPath: field].toggle()
            let decoded = try JSONDecoder().decode(RecoveryHistoryRecord.self, from: JSONEncoder().encode(invalid))
            #expect(!decoded.isValid && decoded.outcome == .partial)
        }
        var changed = good
        changed.summary?.sourceObservationUnchanged = false
        #expect(!changed.isValid && changed.outcome == .partial)
    }

    @Test func aFailureWithoutAReceiptCannotEstablishZeroCandidates() {
        let loss = request.failed(RecoveryFailure.destinationChanged)
        let stop = request.failed(CancellationError())
        #expect(loss.isValid && loss.outcome == .failed && loss.failure == .destinationChanged)
        #expect(stop.isValid && stop.outcome == .cancelled && stop.failure == .cancelled)
        #expect(loss.summary == nil && stop.summary == nil)
    }

    @Test func schemaOneWithoutDestinationEvidenceStaysUnknownAfterEncoding() throws {
        let old = Data("""
        {"schemaVersion":1,"id":"\(request.id.uuidString)","isSimulation":true,"phase":"receiptObserved",
         "requested":{"date":12,"provenance":"appRequested"},"resultObserved":{"date":17,"provenance":"resultObserved"},
         "summary":{"candidateFiles":0,"candidateBytes":0,"scanCompleted":true,"cancelled":false,
                    "sourceObservationUnchanged":true,"issueDetailsOmitted":false}}
        """.utf8)
        let legacy = try JSONDecoder().decode(RecoveryHistoryRecord.self, from: old)
        #expect(legacy.isValid && legacy.outcome == .candidatesRecovered)
        #expect(legacy.summary?.destinationObservationUnchanged == nil && legacy.summary?.enumerationEstablished == true)
        let encoded = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("destinationObservationUnchanged"))
        #expect(try JSONDecoder().decode(RecoveryHistoryRecord.self, from: encoded) == legacy)
    }
}
