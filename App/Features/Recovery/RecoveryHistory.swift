import Foundation
import RecoveryKit

enum RecoveryHistoryPhase: String, Codable, Sendable { case requested, receiptObserved, failureObserved }
enum RecoveryHistoryFailure: String, Error, Codable, Sendable, CaseIterable {
    case alreadyRunning, privilegedProcess, providerUnavailable, sourceUnsupported, sourceChanged
    case sameFilesystem, destinationChanged, readOnlyDestination, unsupportedDestination, insufficientSpace
    case invalidPath, io, workerRefused, outputLimit, cancelled, resultBindingMismatch, unknownDetailsOmitted

    static func observed(_ error: any Error) -> Self {
        if error is CancellationError { return .cancelled }
        if let failure = error as? Self { return failure }
        guard let failure = error as? RecoveryFailure else { return .unknownDetailsOmitted }
        return switch failure {
        case .alreadyRunning: .alreadyRunning
        case .privilegedProcess: .privilegedProcess
        case .providerUnavailable: .providerUnavailable
        case .sourceUnsupported: .sourceUnsupported
        case .sourceChanged: .sourceChanged
        case .sameFilesystem: .sameFilesystem
        case .destinationChanged: .destinationChanged
        case .readOnlyDestination: .readOnlyDestination
        case .unsupportedDestination: .unsupportedDestination
        case .insufficientSpace: .insufficientSpace
        case .invalidPath: .invalidPath
        case .io: .io
        case .workerRefused: .workerRefused
        case .outputLimit: .outputLimit
        case .cancelled: .cancelled
        }
    }

    #if os(macOS)
    var message: LocalizedStringResource {
        switch self {
        case .alreadyRunning: "Another recovery run was observed. Review its current owning surface; history cannot restart it."
        case .privilegedProcess: "Recovery refused a privileged process. Recovery is an ordinary-user image operation."
        case .providerUnavailable: "The qualified recovery provider was unavailable. Historical display does not enable a provider."
        case .sourceUnsupported: "The source was unsupported. Select a regular flat image for a future explicit scan."
        case .sourceChanged: "The source changed. Candidate integrity and complete recovery are not established."
        case .sameFilesystem: "Source and destination were on the same filesystem. A future explicit scan needs a separate filesystem."
        case .destinationChanged, .readOnlyDestination: "The destination changed or was not writable. Existing output and publication are unknown without a receipt."
        case .unsupportedDestination: "The destination was unsupported. A future explicit scan requires writable APFS or HFS+."
        case .insufficientSpace: "The destination lacked available space. Review existing candidates before any future explicit scan."
        case .invalidPath: "A path was refused. History retains no path or authority to reopen it."
        case .io: "An I/O failure was observed without a receipt. Candidate publication and totals remain unknown."
        case .workerRefused: "The recovery worker was refused. No complete scan or candidate integrity is established."
        case .outputLimit: "The bounded output limit was reached. Existing candidates may remain; their totals are unknown without a receipt."
        case .cancelled: "Cancellation was observed without a receipt. Existing or partial candidates may remain; totals are unknown."
        case .resultBindingMismatch: "A result did not match the original run. It was not adopted as this run's receipt."
        case .unknownDetailsOmitted: "An unclassified failure was observed. Free-form details were omitted; publication and totals remain unknown."
        }
    }
    #endif
}

struct RecoveryHistorySummary: Codable, Equatable, Sendable {
    var candidateFiles: Int
    var candidateBytes: UInt64
    var scanCompleted: Bool
    var cancelled: Bool
    var sourceObservationUnchanged: Bool
    var issueDetailsOmitted: Bool
    // Older summaries did not record successful or failed destination checks.
    var destinationObservationUnchanged: Bool? = nil

    var enumerationEstablished: Bool { scanCompleted || candidateFiles > 0 || candidateBytes > 0 }
    var isValid: Bool {
        candidateFiles >= 0 && candidateFiles <= RecoveryLimits.maximumCandidateFiles &&
            (candidateFiles != 0 || candidateBytes == 0) && (!scanCompleted || sourceObservationUnchanged) &&
            (destinationObservationUnchanged != false || (!scanCompleted && !cancelled && issueDetailsOmitted))
    }

    static func observed(_ receipt: RecoveryReceipt) -> Self {
        Self(candidateFiles: receipt.candidateFiles, candidateBytes: receipt.candidateBytes,
            scanCompleted: receipt.scanCompleted, cancelled: receipt.cancelled,
            sourceObservationUnchanged: receipt.sourceObservationUnchanged, issueDetailsOmitted: receipt.issue != nil,
            destinationObservationUnchanged: receipt.destinationObservationUnchanged)
    }
}

struct RecoveryHistoryRecord: Codable, Equatable, Sendable, Identifiable {
    var schemaVersion: Int
    let id: UUID
    let requested: ActivityTimestamp
    var resultObserved: ActivityTimestamp?
    var phase: RecoveryHistoryPhase
    var summary: RecoveryHistorySummary?
    var failure: RecoveryHistoryFailure?
    let isSimulation: Bool

    static func request(runID: UUID, date: Date = .now, isSimulation: Bool) -> Self {
        Self(schemaVersion: 1, id: runID, requested: ActivityTimestamp(date: date, provenance: .appRequested),
            resultObserved: nil, phase: .requested, summary: nil, failure: nil, isSimulation: isSimulation)
    }

    func returned(_ receipt: RecoveryReceipt, date: Date = .now) -> Self {
        guard receipt.jobID == id else { return failed(RecoveryHistoryFailure.resultBindingMismatch, date: date) }
        return Self(schemaVersion: schemaVersion, id: id, requested: requested,
            resultObserved: ActivityTimestamp(date: date, provenance: .resultObserved), phase: .receiptObserved,
            summary: .observed(receipt), failure: nil, isSimulation: isSimulation)
    }

    func failed(_ error: any Error, date: Date = .now) -> Self {
        Self(schemaVersion: schemaVersion, id: id, requested: requested,
            resultObserved: ActivityTimestamp(date: date, provenance: .resultObserved), phase: .failureObserved,
            summary: nil, failure: .observed(error), isSimulation: isSimulation)
    }

    var outcome: ActivityOutcome {
        switch phase {
        case .requested: .unknown
        case .failureObserved: failure == .cancelled ? .cancelled : .failed
        case .receiptObserved:
            if let summary, summary.sourceObservationUnchanged, summary.destinationObservationUnchanged != false {
                summary.cancelled ? .cancelled : summary.scanCompleted && !summary.issueDetailsOmitted ? .candidatesRecovered : .partial
            } else { .partial }
        }
    }

    var isValid: Bool {
        guard schemaVersion == 1, requested.provenance == .appRequested,
              requested.date.timeIntervalSinceReferenceDate.isFinite,
              resultObserved == nil || (resultObserved?.provenance == .resultObserved &&
                resultObserved?.date.timeIntervalSinceReferenceDate.isFinite == true) else { return false }
        let validPhase: Bool
        switch phase {
        case .requested: validPhase = resultObserved == nil && summary == nil && failure == nil
        case .receiptObserved: validPhase = resultObserved != nil && summary?.isValid == true && failure == nil
        case .failureObserved: validPhase = resultObserved != nil && summary == nil && failure != nil
        }
        let strings = [id.uuidString, phase.rawValue, requested.provenance.rawValue,
            resultObserved?.provenance.rawValue ?? "", failure?.rawValue ?? ""]
        return validPhase && strings.reduce(0) { $0 + 2 + $1.utf8.count * 6 } <= 65_536
    }
}

enum RecoveryHistoryIssue: String, Codable, Sendable, CaseIterable {
    case unavailable, unsafeEntry, corrupt, futureSchema, capacity, bounds, publicationUnknown
    #if os(macOS)
    var message: LocalizedStringResource {
        switch self {
        case .unavailable: "Recovery history could not be read or saved. The recovery result is unchanged. Retry saving history only."
        case .unsafeEntry: "Recovery history contains an unsafe or replaced entry. Original evidence is preserved."
        case .corrupt: "Some recovery history is unreadable or has inconsistent facts. Original evidence is preserved."
        case .futureSchema: "Some recovery history uses a newer schema. Original evidence is preserved."
        case .capacity: "Recovery history is limited to 20 runs. No history was evicted; some observations could not be saved."
        case .bounds: "This recovery history exceeds its bounded display contract. Existing evidence is preserved."
        case .publicationUnknown: "Recovery history was published, but durability or read-back is uncertain. The recovery outcome is unchanged."
        }
    }
    #endif
}

struct RecoveryHistorySnapshot: Sendable { var records: [RecoveryHistoryRecord]; var issues: [RecoveryHistoryIssue]; var occupiedSlots: Int }
enum RecoveryHistoryPublication: String, Codable, Sendable { case notPublished, publishedDurable, publishedDurabilityUnknown }
struct RecoveryHistoryWrite: Sendable {
    let snapshot: RecoveryHistorySnapshot?
    let publication: RecoveryHistoryPublication
    let issue: RecoveryHistoryIssue?
    var confirmed: Bool { publication == .publishedDurable && issue == nil }
}
