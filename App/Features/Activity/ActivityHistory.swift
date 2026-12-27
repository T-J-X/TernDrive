import Foundation

enum ActivityFamily: String, Codable, CaseIterable, Sendable {
    case format, existingMount, boot, bitlocker, copy, backup, recovery, analysis

    #if os(macOS)
    var title: LocalizedStringResource {
        switch self {
        case .format: "Disk Operations"
        case .existingMount: "Existing Volumes"
        case .boot: "Bootable USB"
        case .bitlocker: "Unlock BitLocker"
        case .copy: "Transfers"
        case .backup: "Backups"
        case .recovery: "Recover Files"
        case .analysis: "Storage Analysis"
        }
    }
    #endif
}

enum ActivityOutcome: String, Codable, Sendable {
    case requested, inProgress, unknown, refused, failed, cancelled, partial
    case formatted, mountedReadOnly, mountedWritable, unmounted, ejectedOwned, externallyRemoved
    case copyFinished, backupFinished, candidatesRecovered, analysisFinished

    var isSettled: Bool {
        switch self {
        case .requested, .inProgress, .unknown, .mountedReadOnly, .mountedWritable: false
        default: true
        }
    }

    #if os(macOS)
    var title: LocalizedStringResource {
        switch self {
        case .requested: "Recorded request — outcome not yet known"
        case .inProgress: "Recorded work in progress — not a completion result"
        case .unknown: "Outcome unknown — reconcile at the owning feature"
        case .refused: "Request refused"
        case .failed: "Recorded failure — not rollback"
        case .cancelled: "Cancelled — review partial results"
        case .partial: "Partial results — review issues"
        case .formatted: "Format verified — mount and eject are separate"
        case .mountedReadOnly: "Recorded read-only mount — not current mount authority"
        case .mountedWritable: "Recorded writable mount — not current mount authority"
        case .unmounted: "Recorded unmount — not whole-device eject"
        case .ejectedOwned: "Recorded confirmed whole-device eject — historical only"
        case .externallyRemoved: "Externally removed — not helper-confirmed clean eject"
        case .copyFinished: "Copy finished — review byte verification and metadata"
        case .backupFinished: "Backup run finished — not restored job ownership"
        case .candidatesRecovered: "Candidate scan finished — not complete recovery"
        case .analysisFinished: "Selected-folder analysis finished — not whole-disk usage"
        }
    }
    #endif
}

enum ActivityResources: String, Codable, Sendable { case unknown, held, released }
enum ActivityTimeProvenance: String, Codable, Sendable {
    case planPrepared, receiptCreated, helperTransition, appRequested, resultObserved
    case projectionFirstObserved, projectionLastObserved
}

struct ActivityTimestamp: Codable, Equatable, Sendable {
    let date: Date
    let provenance: ActivityTimeProvenance
}

enum ActivityCode: String, Codable, Sendable {
    case invalidName, fileTooLarge, noSpace, sourceChanged, conflict, verificationFailed, publicationUncertain
    case cancelled, identityChanged, readOnly, unqualifiedProvider, privilegeRefused, invalidPath, overlappingScope
    case unsupportedItem, ioFailure, entryLimit, busy, receiptUnavailable, authorizationRefused, helperUnavailable
    case invalidPlan, incorrectCredential, metadataOmitted, linksSkipped, hardwarePersistenceUnknown
    case cleanupDeferred, sourceObservationUnknown, unknownDetailsOmitted
}

struct ActivityCodeCount: Codable, Equatable, Sendable {
    let code: ActivityCode
    let count: UInt64
}

enum ActivityMetricKind: String, Codable, Sendable {
    case attemptedBytes, confirmedBytesInRetainedItems, verifiedBytesInRetainedItems, retainedItemRecords, totalItemRecords
    case copiedFiles, skippedItems, failedItems, verifiedUnchangedFiles, examinedFiles, issueCount, warningCount
    case candidateFiles, candidateBytes, logicalBytes, allocatedBytes, examinedEntries, duplicateGroups, omittedGroups
    case processedBootBytes, totalBootBytes, omittedDetails, fileSizeLimit, systemErrorCode
}

struct ActivityMetric: Codable, Equatable, Sendable {
    let kind: ActivityMetricKind
    let value: UInt64
}

struct ActivityRecordKey: Codable, Equatable, Hashable, Sendable {
    let family: ActivityFamily
    let runID: UUID
}

struct ActivityRecord: Codable, Equatable, Identifiable, Sendable {
    var schemaVersion = 1
    let key: ActivityRecordKey
    var outcome: ActivityOutcome
    var resources: ActivityResources
    var sourceTime: ActivityTimestamp?
    var resultTime: ActivityTimestamp?
    var firstObservedAt: Date
    var lastObservedAt: Date
    var observerSessionID: UUID
    var failures: [ActivityCodeCount] = []
    var warnings: [ActivityCodeCount] = []
    var metrics: [ActivityMetric] = []
    var id: ActivityRecordKey { key }

    var canEvict: Bool { outcome.isSettled && resources == .released }

    var isValid: Bool {
        let dates = [firstObservedAt, lastObservedAt] + [sourceTime?.date, resultTime?.date].compactMap { $0 }
        return schemaVersion == 1 && failures.count <= 16 && warnings.count <= 16 && metrics.count <= 32 &&
            Set(failures.map(\.code)).count == failures.count && Set(warnings.map(\.code)).count == warnings.count &&
            Set(metrics.map(\.kind)).count == metrics.count && dates.allSatisfy {
                $0.timeIntervalSince1970.isFinite && (-62_135_596_800...253_402_300_799).contains($0.timeIntervalSince1970)
            }
    }

    func metric(_ kind: ActivityMetricKind) -> UInt64? { metrics.first { $0.kind == kind }?.value }
}

struct ActivityObservation: Sendable {
    let sessionID: UUID
    let date: Date

    func record(family: ActivityFamily, runID: UUID, outcome: ActivityOutcome, resources: ActivityResources) -> ActivityRecord {
        ActivityRecord(key: ActivityRecordKey(family: family, runID: runID), outcome: outcome, resources: resources,
            firstObservedAt: date, lastObservedAt: date, observerSessionID: sessionID)
    }
}

enum ActivityHistoryIssue: String, Codable, Sendable {
    case capacityLimited, oversized, corruptRow, futureSchema, unreadableRow, overfullDirectory, storageUnavailable, publicationUnconfirmed

    #if os(macOS)
    var message: LocalizedStringResource {
        switch self {
        case .capacityLimited: "Activity history is full of unresolved or protected records. The owning feature retains its result; no old recovery data was deleted."
        case .oversized: "This Activity summary exceeds the bounded schema or 64 KiB limit. The previous summary and owning feature result were preserved."
        case .corruptRow: "Some Activity summaries are damaged. Their original files are preserved and their slots cannot be evicted."
        case .futureSchema: "Some Activity summaries use a newer schema. They are preserved unchanged and cannot be overwritten or evicted."
        case .unreadableRow: "Some Activity entries could not be safely read. They remain protected; no cleanup was attempted."
        case .overfullDirectory: "Activity has more than 256 entries. Loading is bounded and new entries are blocked; no automatic cleanup occurred."
        case .storageUnavailable: "Activity could not safely save or read history. This is a history-storage problem, not an operation failure or rollback. The owning feature retains its result."
        case .publicationUnconfirmed: "The Activity summary was published, but durable storage or the refreshed inventory could not be confirmed. No rollback or old-byte preservation is claimed. The operation result is unchanged."
        }
    }
    #endif
}

struct ActivityHistoryNotice: Equatable, Sendable {
    let issue: ActivityHistoryIssue
    let count: Int
}

struct ActivityHistorySnapshot: Sendable {
    var records: [ActivityRecord] = []
    var notices: [ActivityHistoryNotice] = []
    var occupiedSlots = 0
    var overfull = false
}

enum ActivityHistoryPublication: Sendable { case notPublished, publishedDurable, publishedDurabilityUnknown }

struct ActivityHistoryWrite: Sendable {
    let snapshot: ActivityHistorySnapshot?
    let publication: ActivityHistoryPublication
    let issue: ActivityHistoryIssue?
    var saved: Bool { publication == .publishedDurable && snapshot != nil }
}

enum ActivityRedactedExport {
    enum Failure: Error { case invalidSnapshot }
    private struct Row: Codable {
        let family: ActivityFamily
        let timestamps: [ActivityTimestamp]
        let outcome: ActivityOutcome
        let failures: [ActivityCodeCount]
        let warnings: [ActivityCodeCount]
        let metrics: [ActivityMetric]
    }

    private struct Payload: Codable { let schemaVersion: Int; let records: [Row] }

    static func encode(_ records: [ActivityRecord]) throws -> Data {
        guard records.count <= 256, records.allSatisfy(\.isValid) else { throw Failure.invalidSnapshot }
        let rows = records.map { record in
            Row(family: record.key.family, timestamps: [record.sourceTime, record.resultTime].compactMap { $0 } + [
                ActivityTimestamp(date: record.firstObservedAt, provenance: .projectionFirstObserved),
                ActivityTimestamp(date: record.lastObservedAt, provenance: .projectionLastObserved)],
                outcome: record.outcome, failures: record.failures, warnings: record.warnings, metrics: record.metrics)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Payload(schemaVersion: 1, records: rows))
    }
}
