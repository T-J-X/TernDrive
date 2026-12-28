import Foundation
import TransferKit

enum BackupHistoryPhase: String, Codable, Sendable { case requested, receiptObserved, failureObserved }

enum BackupHistoryIssue: String, Codable, CaseIterable, Sendable {
    case unavailable, capacity, bounds, corrupt, futureSchema, unsafeEntry, publicationUnknown

    var message: LocalizedStringResource {
        switch self {
        case .unavailable: "Backup history is unavailable. The actual backup result and last known display are unchanged."
        case .capacity: "Backup history has reached its 20-record limit or contains unknown entries. No history or unfinished request was evicted."
        case .bounds: "This backup display exceeds private history limits. Its actual result and prior saved record are unchanged."
        case .corrupt: "Some backup history is invalid or incomplete. Original files were preserved, not repaired or imported."
        case .futureSchema: "Some backup history uses an unsupported version. Original bytes were preserved."
        case .unsafeEntry: "Backup history identity or file protection changed. Unsafe evidence was refused and preserved."
        case .publicationUnknown: "Backup history was published, but durability or reload is unknown. No rollback is claimed; the actual backup outcome is unchanged."
        }
    }
}

enum BackupHistoryFailure: String, Error, Codable, Sendable {
    case cancelled, receiptUnavailable, identityChanged, backupBindingRefused, invalidPlan, unsupportedSource
    case resultBindingMismatch, invalidBackupEvidence, entryLimit, unknownDetailsOmitted

    static func observed(_ error: any Error) -> Self {
        if let error = error as? Self { return error }
        if error is CancellationError { return .cancelled }
        switch error {
        case TransferFailure.cancelled: return .cancelled
        case TransferFailure.receiptUnavailable: return .receiptUnavailable
        case TransferFailure.identityChanged: return .identityChanged
        case BackupFailure.overlappingSources, BackupFailure.invalidJob: return .invalidPlan
        case BackupFailure.unsupportedSource: return .unsupportedSource
        case BackupFailure.invalidManifest, BackupFailure.manifestTooLarge: return .invalidBackupEvidence
        case BackupFailure.tooManyItems: return .entryLimit
        case TransferFailure.sourceChanged, BackupFailure.changedSourceRoot, BackupFailure.changedBackupRoot, BackupFailure.reconnectionRequired,
             BackupFailure.reconnectIdentityUnavailable, BackupFailure.reconnectIdentityMismatch, BackupFailure.invalidBackupMarker:
            return .backupBindingRefused
        default: return .unknownDetailsOmitted
        }
    }
}

struct BackupHistoryDetail: Codable, Equatable, Sendable {
    let name: String?
    let meaning: ActivityCode
}

struct BackupHistorySummary: Codable, Equatable, Sendable {
    let copiedFiles: Int
    let verifiedUnchangedFiles: Int
    let newVersionBytes: UInt64
    let examinedEntries: Int
    let excludedPrivateDirectories: Int
    let issueCount: Int
    let warningObservationCount: Int
    let providedIssueCount: Int
    let providedDistinctWarningCount: Int
    let issues: [BackupHistoryDetail]
    let omittedIssueDetails: Int
    let omittedIssueNames: Int
    let warningMeaning: ActivityCode
    let cancelled: Bool
    /// A missing field in a schema-one record carries no withdrawal observation.
    let destinationChanged: Bool?

    static func observed(_ receipt: BackupReceipt) -> Self {
        var omittedNames = 0
        let issues = receipt.issues.prefix(256).map { issue in
            let absolute = issue.path.hasPrefix("/") || issue.path.contains(":") || issue.path.contains("\\")
            let name = absolute ? nil : issue.path.split(separator: "/").last.map(String.init)
            if name == nil { omittedNames += 1 }
            return BackupHistoryDetail(name: name, meaning: .unknownDetailsOmitted)
        }
        return Self(copiedFiles: receipt.copiedFiles, verifiedUnchangedFiles: receipt.verifiedUnchangedFiles,
            newVersionBytes: receipt.bytesCopied, examinedEntries: receipt.examinedFiles,
            excludedPrivateDirectories: receipt.excludedPrivateDirectories, issueCount: receipt.issueCount,
            warningObservationCount: receipt.warningCount, providedIssueCount: receipt.issues.count,
            providedDistinctWarningCount: receipt.warnings.count, issues: issues,
            omittedIssueDetails: receipt.issueCount >= issues.count ? receipt.issueCount - issues.count : 0,
            omittedIssueNames: omittedNames, warningMeaning: .unknownDetailsOmitted, cancelled: receipt.cancelled,
            destinationChanged: receipt.destinationChanged ? true : nil)
    }

    static func simulated(partial: Bool) -> Self {
        Self(copiedFiles: 1, verifiedUnchangedFiles: 2, newVersionBytes: 512, examinedEntries: 6,
            excludedPrivateDirectories: 1, issueCount: partial ? 3 : 0, warningObservationCount: partial ? 5 : 0,
            providedIssueCount: partial ? 1 : 0, providedDistinctWarningCount: partial ? 1 : 0,
            issues: partial ? [BackupHistoryDetail(name: "FAKE child", meaning: .unknownDetailsOmitted)] : [],
            omittedIssueDetails: partial ? 2 : 0, omittedIssueNames: 0, warningMeaning: .unknownDetailsOmitted,
            cancelled: partial, destinationChanged: nil)
    }

    var outcome: ActivityOutcome {
        if destinationChanged == true { return .partial }
        return cancelled ? .cancelled : issueCount == 0 ? .backupFinished : .partial
    }
}

struct BackupHistoryRecord: Codable, Equatable, Identifiable, Sendable {
    let schemaVersion: Int
    let id: UUID
    let jobID: UUID
    let requested: ActivityTimestamp
    let resultObserved: ActivityTimestamp?
    let phase: BackupHistoryPhase
    let summary: BackupHistorySummary?
    let failure: BackupHistoryFailure?
    let isSimulation: Bool
    // Older readers still recognize the original binding refusal.
    var sourceChanged: Bool? = nil

    static func request(runID: UUID, jobID: UUID, date: Date = .now, isSimulation: Bool) -> Self {
        Self(schemaVersion: 1, id: runID, jobID: jobID,
            requested: ActivityTimestamp(date: date, provenance: .appRequested), resultObserved: nil,
            phase: .requested, summary: nil, failure: nil, isSimulation: isSimulation)
    }

    func returned(_ receipt: BackupReceipt, date: Date = .now) -> Self {
        guard receipt.runID == id, receipt.jobID == jobID else { return failed(BackupHistoryFailure.resultBindingMismatch, date: date) }
        return Self(schemaVersion: schemaVersion, id: id, jobID: jobID, requested: requested,
            resultObserved: ActivityTimestamp(date: date, provenance: .resultObserved), phase: .receiptObserved,
            summary: .observed(receipt), failure: nil, isSimulation: isSimulation)
    }

    func failed(_ error: any Error, date: Date = .now) -> Self {
        Self(schemaVersion: schemaVersion, id: id, jobID: jobID, requested: requested,
            resultObserved: ActivityTimestamp(date: date, provenance: .resultObserved), phase: .failureObserved,
            summary: nil, failure: .observed(error), isSimulation: isSimulation,
            sourceChanged: (error as? TransferFailure == .sourceChanged || error as? BackupFailure == .changedSourceRoot) ? true : nil)
    }

    var outcome: ActivityOutcome {
        switch phase {
        case .requested: .unknown
        case .receiptObserved: summary?.outcome ?? .unknown
        case .failureObserved: failure == .cancelled ? .cancelled : .unknown
        }
    }

    var isValid: Bool {
        guard schemaVersion == 1, requested.provenance == .appRequested,
              requested.date.timeIntervalSince1970.isFinite else { return false }
        if sourceChanged == true && (phase != .failureObserved || failure != .backupBindingRefused) { return false }
        if phase == .requested { return resultObserved == nil && summary == nil && failure == nil }
        guard let resultObserved, resultObserved.provenance == .resultObserved,
              resultObserved.date.timeIntervalSince1970.isFinite else { return false }
        if phase == .failureObserved { return summary == nil && failure != nil }
        guard failure == nil, let summary,
              summary.destinationChanged != true || summary.cancelled || summary.issueCount > 0,
              summary.copiedFiles >= 0, summary.verifiedUnchangedFiles >= 0, summary.examinedEntries >= 0,
              summary.excludedPrivateDirectories >= 0, summary.issueCount >= 0, summary.warningObservationCount >= 0,
              summary.providedIssueCount >= summary.issues.count, summary.providedIssueCount <= 200,
              summary.providedIssueCount <= summary.issueCount,
              summary.providedDistinctWarningCount >= 0, summary.providedDistinctWarningCount <= 200,
              summary.providedDistinctWarningCount <= summary.warningObservationCount,
              summary.issues.count <= 256, summary.omittedIssueNames >= 0,
              summary.omittedIssueNames == summary.issues.filter({ $0.name == nil }).count,
              summary.omittedIssueDetails == summary.issueCount - summary.issues.count,
              summary.warningMeaning == .unknownDetailsOmitted,
              summary.copiedFiles != 0 || summary.newVersionBytes == 0 else { return false }
        let files = summary.copiedFiles.addingReportingOverflow(summary.verifiedUnchangedFiles)
        guard !files.overflow else { return false }
        let accounted = files.partialValue.addingReportingOverflow(summary.excludedPrivateDirectories)
        guard !accounted.overflow, accounted.partialValue <= summary.examinedEntries else { return false }
        var encodedStrings = 0
        for detail in summary.issues {
            guard detail.meaning == .unknownDetailsOmitted else { return false }
            if let name = detail.name {
                guard !name.isEmpty, !name.contains("/"), !name.contains("\\"), !name.contains(":"),
                      name != ".", name != "..", name.utf8.count <= 1024 else { return false }
                encodedStrings += Self.encodedStringBudget(name)
                guard encodedStrings <= 65_536 else { return false }
            }
            encodedStrings += Self.encodedStringBudget(detail.meaning.rawValue)
        }
        encodedStrings += [id.uuidString, jobID.uuidString, phase.rawValue, requested.provenance.rawValue,
            resultObserved.provenance.rawValue, summary.warningMeaning.rawValue].reduce(0) { $0 + Self.encodedStringBudget($1) }
        return encodedStrings <= 65_536
    }

    private static func encodedStringBudget(_ string: String) -> Int {
        string.utf8.reduce(2) { count, byte in
            count + (byte < 0x20 || byte >= 0x80 ? 6 : byte == 0x22 || byte == 0x5c || byte == 0x2f ? 2 : 1)
        }
    }
}

struct BackupHistorySnapshot: Sendable {
    var records: [BackupHistoryRecord] = []
    var issues: [BackupHistoryIssue] = []
    var occupiedSlots = 0
}

enum BackupHistoryPublication: String, Sendable { case notPublished, publishedDurable, publishedDurabilityUnknown }

struct BackupHistoryWrite: Sendable {
    let snapshot: BackupHistorySnapshot?
    let publication: BackupHistoryPublication
    let issue: BackupHistoryIssue?
    var confirmed: Bool { publication == .publishedDurable && snapshot != nil && issue == nil }
}
