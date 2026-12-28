import BitLockerAccess
import Foundation
import OperationContracts
import RecoveryKit
import TransferKit

enum ActivityAdapters {
    static var observation: ActivityObservation {
        ActivityObservation(sessionID: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!, date: Date())
    }

    static func requested(_ family: ActivityFamily, runID: UUID, observed: ActivityObservation = observation) -> ActivityRecord {
        var record = observed.record(family: family, runID: runID, outcome: .requested, resources: .held)
        record.sourceTime = ActivityTimestamp(date: observed.date, provenance: .appRequested)
        return record
    }

    static func format(_ receipt: SavedHelperOperation, observed: ActivityObservation) -> ActivityRecord {
        var record = observed.record(family: .format, runID: receipt.commitRequestID, outcome: .unknown, resources: .unknown)
        record.sourceTime = ActivityTimestamp(date: receipt.plan.createdAt, provenance: .planPrepared)
        if let failure = receipt.rejectedBeforeAdmission {
            record.outcome = .refused; record.resources = .released; record.failures = counts([helperCode(failure)])
        } else if let status = receipt.status, status.planDigest == receipt.plan.digest {
            switch status.phase {
            case .succeeded: record.outcome = .formatted
            case .mountedWritable: record.outcome = .mountedWritable; record.resources = .held
            case .unmountedOwned: record.outcome = .unmounted
            case .ejectedOwned: record.outcome = .ejectedOwned; record.resources = .released
            case .externallyRemoved: record.outcome = .externallyRemoved; record.resources = .released
            case .cancelledBeforeMutation: record.outcome = .cancelled
            case .failedBeforeMutation, .failedAfterMutation: record.outcome = .failed
            case .outcomeUnknown: break
            default: record.outcome = .inProgress
            }
            if let event = status.events.last(where: { $0.phase == status.phase }) {
                record.resultTime = ActivityTimestamp(date: event.date, provenance: .helperTransition)
            }
        }
        return record
    }

    static func existingMount(_ receipt: SavedExistingMount, observed: ActivityObservation) -> ActivityRecord {
        var record = observed.record(family: .existingMount, runID: receipt.requestID, outcome: .unknown, resources: .unknown)
        record.sourceTime = ActivityTimestamp(date: receipt.createdAt, provenance: .receiptCreated)
        if let refusal = receipt.refused {
            record.outcome = .refused; record.resources = .released; record.failures = counts([helperCode(refusal)])
        } else if let status = receipt.status, status.requestID == receipt.requestID, status.intent == receipt.intent {
            record.resources = status.phase.hasReleasedResources ? .released : status.phase == .mounted ? .held : .unknown
            switch status.phase {
            case .mounted: record.outcome = status.intent.access == .readOnly ? .mountedReadOnly : .mountedWritable
            case .unmounted: record.outcome = .unmounted
            case .ejected: record.outcome = .ejectedOwned
            case .externallyRemoved: record.outcome = .externallyRemoved
            case .failedBeforeMount: record.outcome = .failed
            case .outcomeUnknown: break
            default: record.outcome = .inProgress
            }
            if let failure = status.failure { record.failures = counts([helperCode(failure)]) }
        }
        return record
    }

    static func boot(_ receipt: SavedBootFlash, observed: ActivityObservation) -> ActivityRecord {
        var record = observed.record(family: .boot, runID: receipt.requestID, outcome: .unknown, resources: .unknown)
        record.sourceTime = ActivityTimestamp(date: receipt.createdAt, provenance: .receiptCreated)
        if let refusal = receipt.refused {
            record.outcome = .refused; record.resources = .released; record.failures = counts([helperCode(refusal)])
        } else if let status = receipt.status, status.requestID == receipt.requestID, status.planID == receipt.planID,
                  status.planDigest == receipt.digest, status.target == receipt.target {
            record.resources = status.resourcesReleased ? .released : .unknown
            switch status.phase {
            case .ejected: record.outcome = .ejectedOwned
            case .cancelledBeforeWrite: record.outcome = .cancelled
            case .failedBeforeWrite, .failedAfterWrite: record.outcome = .failed
            case .outcomeUnknown: break
            default: record.outcome = .inProgress
            }
            if let failure = status.failure { record.failures = counts([helperCode(failure)]) }
            record.metrics = [metric(.processedBootBytes, status.completedBytes), metric(.totalBootBytes, status.totalBytes)]
        }
        return record
    }

    static func bitlocker(_ receipt: SavedBitLockerUnlock, observed: ActivityObservation) -> ActivityRecord {
        var record = observed.record(family: .bitlocker, runID: receipt.requestID, outcome: .unknown, resources: .unknown)
        record.sourceTime = ActivityTimestamp(date: receipt.createdAt, provenance: .receiptCreated)
        if receipt.refusedBeforeAdmission { record.outcome = .refused; record.resources = .released }
        else if let status = receipt.status, status.requestID == receipt.requestID, status.target == receipt.target {
            switch status.phase {
            case .mounted: record.outcome = .mountedReadOnly; record.resources = .held
            case .unmounted: record.outcome = .unmounted
            case .ejected: record.outcome = .ejectedOwned; record.resources = .released
            case .externallyRemoved: record.outcome = .externallyRemoved; record.resources = .released
            case .failedBeforeMount: record.outcome = .failed
            case .outcomeUnknown: break
            default: record.outcome = .inProgress
            }
            if let failure = status.failure {
                record.failures = counts([failure == .incorrectCredential || failure == .invalidPassword || failure == .invalidRecoveryPassword ? .incorrectCredential : .unknownDetailsOmitted])
            }
        }
        return record
    }

    static func copy(_ receipt: TransferReceipt, ownerFinished: Bool, observed: ActivityObservation = observation) -> ActivityRecord {
        let uncertain = receipt.recentItems.contains { if case .publicationUncertain = $0.failure { return true }; return false }
        let incomplete = receipt.failedItems > 0 || receipt.skippedItems > 0 || receipt.recentItems.contains {
            ![.copied, .directoryCreated].contains($0.outcome) || $0.failure != nil
        }
        let cleanupUncertain = !receipt.cleanupDeferred.isEmpty || receipt.recentItems.contains { !($0.remainingTemporaryPaths ?? []).isEmpty }
        let destinationChanged = receipt.destinationChanged || receipt.recentItems.contains { $0.failure == .identityChanged }
        let outcome: ActivityOutcome = uncertain ? .unknown : destinationChanged ? .partial :
            receipt.cancelled ? .cancelled : incomplete ? .partial : .copyFinished
        var record = observed.record(family: .copy, runID: receipt.jobID, outcome: outcome,
            resources: ownerFinished && !uncertain && !cleanupUncertain && !destinationChanged ? .released : .unknown)
        record.resultTime = ActivityTimestamp(date: observed.date, provenance: .resultObserved)
        let confirmed = receipt.recentItems.filter { $0.outcome == .copied && $0.failure == nil }
        record.metrics = [metric(.attemptedBytes, receipt.bytesCopied), metric(.copiedFiles, receipt.copiedFiles),
            metric(.skippedItems, receipt.skippedItems), metric(.failedItems, receipt.failedItems),
            metric(.confirmedBytesInRetainedItems, confirmed.reduce(0) { $0 + $1.bytesCopied }),
            metric(.verifiedBytesInRetainedItems, confirmed.filter { $0.sha256 != nil }.reduce(0) { $0 + $1.bytesCopied }),
            metric(.retainedItemRecords, receipt.recentItems.count), metric(.totalItemRecords, receipt.itemCount)]
        var failures = receipt.recentItems.compactMap(\.failure).map(transferCode)
        if receipt.destinationChanged && !failures.contains(.identityChanged) { failures.append(.identityChanged) }
        record.failures = counts(failures)
        record.warnings = counts(receipt.recentItems.flatMap(\.warnings).map(warningCode) +
            (cleanupUncertain ? [.cleanupDeferred] : []))
        return record
    }

    static func backup(_ receipt: BackupReceipt, ownerFinished: Bool, observed: ActivityObservation = observation) -> ActivityRecord {
        let outcome: ActivityOutcome
        if receipt.destinationChanged { outcome = .partial }
        else if receipt.cancelled { outcome = .cancelled }
        else { outcome = receipt.complete ? .backupFinished : .partial }
        var record = observed.record(family: .backup, runID: receipt.runID, outcome: outcome,
            resources: ownerFinished && !receipt.destinationChanged ? .released : .unknown)
        record.resultTime = ActivityTimestamp(date: observed.date, provenance: .resultObserved)
        record.metrics = [metric(.copiedFiles, receipt.copiedFiles), metric(.verifiedUnchangedFiles, receipt.verifiedUnchangedFiles),
            metric(.attemptedBytes, receipt.bytesCopied), metric(.examinedFiles, receipt.examinedFiles),
            metric(.issueCount, receipt.issueCount), metric(.warningCount, receipt.warningCount)]
        if receipt.destinationChanged {
            record.failures.append(ActivityCodeCount(code: .identityChanged, count: 1))
            if receipt.cancelled { record.failures.append(ActivityCodeCount(code: .cancelled, count: 1)) }
        }
        if receipt.workerIssueCount > 0 {
            record.failures.append(ActivityCodeCount(code: .unknownDetailsOmitted, count: UInt64(receipt.workerIssueCount)))
        }
        record.warnings = counts(receipt.warnings.map(warningCode))
        return record
    }

    static func recovery(_ receipt: RecoveryReceipt, observed: ActivityObservation = observation) -> ActivityRecord {
        let current = receipt.destinationObservationUnchanged && receipt.sourceObservationUnchanged
        let outcome: ActivityOutcome = !current ? .partial : receipt.cancelled ? .cancelled :
            receipt.scanCompleted && receipt.issue == nil ? .candidatesRecovered : .partial
        var record = observed.record(family: .recovery, runID: receipt.jobID,
            outcome: outcome, resources: .unknown)
        record.resultTime = ActivityTimestamp(date: observed.date, provenance: .resultObserved)
        record.metrics = [metric(.candidateFiles, receipt.candidateFiles), metric(.candidateBytes, receipt.candidateBytes)]
        var failures: [ActivityCode] = []
        if !receipt.sourceObservationUnchanged { failures.append(.sourceChanged) }
        if !receipt.destinationObservationUnchanged { failures.append(.identityChanged) }
        if receipt.issue != nil { failures.append(.unknownDetailsOmitted) }
        record.failures = counts(failures)
        return record
    }

    static func analysis(_ event: StorageAnalysisEvent) -> ActivityRecord {
        switch event {
        case .requested(let token): requested(.analysis, runID: token)
        case .finished(let token, let report): analysis(report, runID: token, ownerFinished: true)
        case .failed(let token, let error): failed(.analysis, runID: token, error: error)
        }
    }

    static func analysis(_ report: StorageAnalysisReport, runID: UUID, ownerFinished: Bool,
                         observed: ActivityObservation = observation) -> ActivityRecord {
        var record = observed.record(family: .analysis, runID: runID,
            outcome: report.cancelled ? .cancelled : report.partial ? .partial : .analysisFinished,
            resources: ownerFinished ? .released : .unknown)
        record.resultTime = ActivityTimestamp(date: observed.date, provenance: .resultObserved)
        record.metrics = [metric(.logicalBytes, report.totalBytes), metric(.allocatedBytes, report.allocatedBytes),
            metric(.examinedFiles, report.fileCount), metric(.examinedEntries, report.examinedEntries),
            metric(.issueCount, report.issueCount)]
        if report.duplicateReview.confirmedGroups != nil {
            // History stores retained and omitted groups separately.
            record.metrics.append(metric(.duplicateGroups, report.duplicateGroups.count))
            record.metrics.append(metric(.omittedGroups, report.omittedDuplicateGroups))
        }
        record.failures = report.issueCount > 0 ? [ActivityCodeCount(code: .unknownDetailsOmitted, count: UInt64(report.issueCount))] : []
        let bounded = report.reachedEntryLimit || report.duplicatePathLimitReached
        record.warnings = counts((bounded ? [.entryLimit] : []) + (report.skippedSymbolicLinks > 0 ? [.linksSkipped] : []))
        return record
    }

    static func failed(_ family: ActivityFamily, runID: UUID, error: any Error,
                       observed: ActivityObservation = observation) -> ActivityRecord {
        let code: ActivityCode
        if error is CancellationError { code = .cancelled }
        else if let failure = error as? TransferFailure { code = transferCode(failure) }
        else if let failure = error as? RecoveryFailure {
            switch failure {
            case .cancelled: code = .cancelled
            case .alreadyRunning: code = .busy
            case .providerUnavailable: code = .unqualifiedProvider
            case .sourceChanged: code = .sourceChanged
            case .destinationChanged: code = .identityChanged
            case .readOnlyDestination: code = .readOnly
            case .insufficientSpace: code = .noSpace
            case .privilegedProcess: code = .privilegeRefused
            case .invalidPath: code = .invalidPath
            case .io: code = .ioFailure
            case .outputLimit: code = .entryLimit
            default: code = .unsupportedItem
            }
        } else if let failure = error as? BackupFailure {
            switch failure {
            case .overlappingSources: code = .overlappingScope
            case .changedSourceRoot: code = .sourceChanged
            case .changedBackupRoot, .reconnectIdentityMismatch: code = .identityChanged
            case .tooManyItems, .manifestTooLarge: code = .entryLimit
            case .unsupportedSource: code = .unsupportedItem
            default: code = .unknownDetailsOmitted
            }
        } else if let failure = error as? StorageAnalysisFailure {
            switch failure {
            case .sourceChanged: code = .sourceChanged
            case .entryLimit, .tooManyRoots: code = .entryLimit
            default: code = .unsupportedItem
            }
        } else { code = .unknownDetailsOmitted }
        var record = observed.record(family: family, runID: runID, outcome: code == .cancelled ? .cancelled : .failed, resources: .unknown)
        record.resultTime = ActivityTimestamp(date: observed.date, provenance: .resultObserved)
        record.failures = counts([code])
        return record
    }

    private static func metric(_ kind: ActivityMetricKind, _ value: Int) -> ActivityMetric {
        ActivityMetric(kind: kind, value: UInt64(max(0, value)))
    }
    private static func metric(_ kind: ActivityMetricKind, _ value: UInt64) -> ActivityMetric { ActivityMetric(kind: kind, value: value) }

    private static func counts(_ codes: [ActivityCode]) -> [ActivityCodeCount] {
        let grouped = Dictionary(grouping: codes, by: { $0 }).mapValues { UInt64($0.count) }
        let sorted = grouped.sorted { $0.key.rawValue < $1.key.rawValue }
        if sorted.count <= 16 { return sorted.map { ActivityCodeCount(code: $0.key, count: $0.value) } }
        let retained = sorted.filter { $0.key != .unknownDetailsOmitted }.prefix(15)
        let omitted = sorted.filter { candidate in !retained.contains(where: { $0.key == candidate.key }) }
        return retained.map { ActivityCodeCount(code: $0.key, count: $0.value) } +
            [ActivityCodeCount(code: .unknownDetailsOmitted, count: omitted.reduce(0) { $0 + $1.value })]
    }

    private static func warningCode(_ message: String) -> ActivityCode {
        switch message {
        case "Ownership, ACLs and filesystem flags are not preserved.", "Extended attributes and resource forks are not preserved by NTFS hard-link publication.",
             "File mode could not be preserved.", "Timestamps could not be preserved.": .metadataOmitted
        case "Symbolic and hard links are not followed or preserved.", "Finder aliases are not followed or copied.": .linksSkipped
        case "Directory flush was unavailable; hardware persistence is not established.": .hardwarePersistenceUnknown
        default: .unknownDetailsOmitted
        }
    }

    private static func transferCode(_ failure: TransferFailure) -> ActivityCode {
        switch failure {
        case .cancelled: .cancelled
        case .identityChanged: .identityChanged
        case .readOnlyDestination: .readOnly
        case .unqualifiedFilesystem: .unqualifiedProvider
        case .privilegedProcess: .privilegeRefused
        case .invalidName: .invalidName
        case .invalidPath: .invalidPath
        case .nestedSourceAndDestination: .overlappingScope
        case .fileTooLarge: .fileTooLarge
        case .conflict: .conflict
        case .sourceChanged: .sourceChanged
        case .unsupportedFileType: .unsupportedItem
        case .noSpace: .noSpace
        case .verificationFailed: .verificationFailed
        case .io: .ioFailure
        case .tooDeep: .entryLimit
        case .alreadyRunning: .busy
        case .receiptUnavailable: .receiptUnavailable
        case .publicationUncertain: .publicationUncertain
        }
    }

    private static func helperCode(_ failure: HelperFailure) -> ActivityCode {
        switch failure {
        case .authorizationDenied, .authenticationUnavailable, .unauthorizedSession: .authorizationRefused
        case .serviceUnavailable, .signingNotConfigured, .incompatibleProtocol: .helperUnavailable
        case .providerUnqualified: .unqualifiedProvider
        case .targetChanged: .identityChanged
        case .operationBusy, .maintenanceMode: .busy
        case .persistenceFailure: .receiptUnavailable
        case .outcomeUnknown, .cannotSafelyCancel: .unknownDetailsOmitted
        default: .invalidPlan
        }
    }
}
