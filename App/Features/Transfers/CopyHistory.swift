import Foundation
import TransferKit

enum CopyHistoryPhase: String, Codable, Sendable { case requested, receiptObserved, failureObserved }

enum CopyHistoryIssue: String, Codable, CaseIterable, Sendable {
    case unavailable, capacity, bounds, corrupt, futureSchema, unsafeEntry, publicationUnknown

    var message: LocalizedStringResource {
        switch self {
        case .unavailable: "Copy history is unavailable. The actual copy result is unchanged; the last known display remains available in this session."
        case .capacity: "Copy history has reached its 20-record limit or contains unknown entries. Existing records and unfinished request stubs were preserved; no new history slot was created."
        case .bounds: "This copy display exceeds the private history limits. Its actual result is unchanged; the prior saved record was preserved."
        case .corrupt: "Some copy history is invalid or incomplete. Original files were preserved, not repaired or imported."
        case .futureSchema: "Some copy history uses an unsupported version. Its original bytes were preserved."
        case .unsafeEntry: "Copy history identity or file protection changed. Unsafe evidence was refused and preserved."
        case .publicationUnknown: "Copy history was published, but its durability or reload could not be confirmed. No rollback is claimed; the actual copy outcome is unchanged."
        }
    }
}

struct CopyHistoryItem: Codable, Equatable, Sendable {
    let name: String
    let outcome: TransferItemOutcome
    let attemptedOrConfirmedItemBytes: UInt64
    let sha256: String?
    let failure: TransferFailure?
    let warnings: [ActivityCodeCount]
    let temporaryNames: [String]
    let omittedTemporaryNames: Int
    let omittedWarnings: Int
    let selectedRoot: Bool
}

struct CopyHistorySummary: Codable, Equatable, Sendable {
    let copiedFiles: Int
    let skippedItems: Int
    let failedItems: Int
    let attemptedBytes: UInt64
    let cancelled: Bool
    /// Older records carry only the worker's cancellation flag.
    let destinationChanged: Bool?
    let totalItemRecords: Int
    let items: [CopyHistoryItem]
    let cleanupNames: [String]
    let omittedCleanupNames: Int
    let omittedNamesOrContexts: Int
    let isSimulation: Bool

    init(_ summary: TransferResultSummary) {
        var omitted = 0
        copiedFiles = summary.copiedFiles; skippedItems = summary.skippedItems; failedItems = summary.failedItems
        attemptedBytes = summary.bytesCopied; cancelled = summary.cancelled
        destinationChanged = summary.destinationChanged ? true : nil
        totalItemRecords = summary.itemCount; isSimulation = summary.isSimulation
        items = summary.items.suffix(256).map { item in
            let name = Self.displayName(item.relativePath, omitted: &omitted)
            let names = item.remainingTemporaryPaths.prefix(8).map { Self.displayName($0, omitted: &omitted) }
            let warnings = item.warnings.prefix(8).map { Self.warning($0) }
            return CopyHistoryItem(name: name, outcome: item.outcome, attemptedOrConfirmedItemBytes: item.bytesCopied,
                sha256: item.sha256, failure: Self.displayFailure(item.failure, name: name, omitted: &omitted),
                warnings: warnings, temporaryNames: names, omittedTemporaryNames: max(0, item.remainingTemporaryPaths.count - names.count),
                omittedWarnings: max(0, item.warnings.count - warnings.count), selectedRoot: summary.sourceRoots.contains(item.relativePath))
        }
        cleanupNames = summary.cleanupDeferred.prefix(256).map { Self.displayName($0, omitted: &omitted) }
        omittedCleanupNames = max(0, summary.cleanupDeferred.count - cleanupNames.count)
        omittedNamesOrContexts = omitted
    }

    private static func displayName(_ name: String, omitted: inout Int) -> String {
        guard !name.hasPrefix("/"), !name.hasPrefix("~/"), !name.hasPrefix("file://") else {
            omitted += 1
            return "Recorded name omitted"
        }
        return name
    }

    static func displayFailure(_ value: TransferFailure?, name: String = "Recorded item", omitted: inout Int) -> TransferFailure? {
        switch value {
        case .publicationUncertain:
            omitted += 1
            return .publicationUncertain(path: name)
        case .io(_, let code):
            omitted += 1
            return .io(operation: "recorded file operation", code: code)
        case .unqualifiedFilesystem:
            omitted += 1
            return .unqualifiedFilesystem("recorded filesystem")
        default: return value
        }
    }

    private static func warning(_ value: String) -> ActivityCodeCount {
        let code: ActivityCode
        if value.contains("hardware persistence") || value.contains("Directory flush") { code = .hardwarePersistenceUnknown }
        else if value.contains("staging name") { code = .cleanupDeferred }
        else if value.contains("attributes") || value.contains("resource forks") || value.contains("ACL") || value.contains("Ownership") { code = .metadataOmitted }
        else { code = .unknownDetailsOmitted }
        return ActivityCodeCount(code: code, count: 1)
    }

    var displaySummary: TransferResultSummary {
        var result = TransferResultSummary(copiedFiles: copiedFiles, skippedItems: skippedItems, failedItems: failedItems,
            bytesCopied: attemptedBytes, cancelled: cancelled,
            items: items.enumerated().map { index, item in
                TransferResultItem(id: index, relativePath: item.name, outcome: item.outcome,
                    bytesCopied: item.attemptedOrConfirmedItemBytes, sha256: item.sha256, failure: item.failure,
                    warnings: item.warnings.map { String(localized: $0.code.recordedMeaning) },
                    remainingTemporaryPaths: item.temporaryNames)
            }, itemCount: totalItemRecords, cleanupDeferred: cleanupNames, sourceRoots: items.filter(\.selectedRoot).map(\.name))
        result.isSimulation = isSimulation
        result.destinationChanged = destinationChanged == true
        return result
    }
}

struct CopyHistoryRecord: Codable, Equatable, Identifiable, Sendable {
    var schemaVersion = 1
    let id: UUID
    let requested: ActivityTimestamp
    var resultObserved: ActivityTimestamp?
    var phase: CopyHistoryPhase = .requested
    var summary: CopyHistorySummary?
    var observedFailure: TransferFailure?
    var failureContextOmitted = false
    var isSimulation = false

    static func requested(id: UUID, date: Date = Date(), isSimulation: Bool = false) -> CopyHistoryRecord {
        CopyHistoryRecord(id: id, requested: ActivityTimestamp(date: date, provenance: .appRequested), isSimulation: isSimulation)
    }

    func returned(_ result: TransferResultSummary, observedAt date: Date = Date()) -> CopyHistoryRecord {
        var record = self
        guard result.sourceRoots.count <= 256 else { record.schemaVersion = 0; return record }
        record.phase = .receiptObserved
        record.observedFailure = nil
        record.failureContextOmitted = false
        record.resultObserved = ActivityTimestamp(date: date, provenance: .resultObserved)
        record.summary = CopyHistorySummary(result)
        record.isSimulation = result.isSimulation
        return record
    }

    func failed(_ error: any Error, observedAt date: Date = Date()) -> CopyHistoryRecord {
        var record = self
        record.phase = .failureObserved
        record.summary = nil
        record.resultObserved = ActivityTimestamp(date: date, provenance: .resultObserved)
        var omitted = 0
        record.observedFailure = CopyHistorySummary.displayFailure(error is CancellationError ? .cancelled : error as? TransferFailure, omitted: &omitted)
        record.failureContextOmitted = omitted > 0 || record.observedFailure == nil
        return record
    }

    var isValid: Bool {
        guard schemaVersion == 1, requested.provenance == .appRequested, requested.date.timeIntervalSince1970.isFinite,
              resultObserved == nil || (resultObserved?.provenance == .resultObserved && resultObserved!.date.timeIntervalSince1970.isFinite),
              (phase == .requested) == (resultObserved == nil),
              (phase == .receiptObserved) == (summary != nil),
              phase == .failureObserved || (observedFailure == nil && !failureContextOmitted),
              phase != .failureObserved || observedFailure != nil || failureContextOmitted,
              Self.safeFailure(observedFailure) else { return false }
        guard let summary else { return true }
        guard summary.items.count <= 256, summary.cleanupNames.count <= 256,
              summary.copiedFiles >= 0, summary.skippedItems >= 0, summary.failedItems >= 0,
              summary.totalItemRecords >= summary.items.count, summary.omittedCleanupNames >= 0,
              summary.omittedNamesOrContexts >= 0, summary.isSimulation == isSimulation else { return false }
        guard TransferReceipt.acceptsTotals(copied: summary.copiedFiles, skipped: summary.skippedItems,
                                              failed: summary.failedItems, total: summary.totalItemRecords,
                                              retained: summary.items.map { ($0.outcome, $0.failure) }) else { return false }
        var strings = summary.cleanupNames + [id.uuidString, phase.rawValue, requested.provenance.rawValue]
        if let resultObserved { strings.append(resultObserved.provenance.rawValue) }
        var warnings = 0
        var temporaryNames = summary.cleanupNames.count
        var copied: UInt64 = 0
        var verified: UInt64 = 0
        for item in summary.items {
            guard item.warnings.count <= 8, item.temporaryNames.count <= 8,
                  item.omittedTemporaryNames >= 0, item.omittedWarnings >= 0,
                  Self.safeFailure(item.failure),
                  item.sha256 == nil || (item.sha256!.utf8.count == 64 && item.sha256!.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }),
                  item.warnings.allSatisfy({ [.metadataOmitted, .hardwarePersistenceUnknown, .cleanupDeferred, .unknownDetailsOmitted].contains($0.code) && $0.count == 1 }) else { return false }
            strings.append(item.name); strings.append(item.outcome.rawValue); strings += item.temporaryNames
            if let digest = item.sha256 { strings.append(digest) }
            strings += item.warnings.map { $0.code.rawValue }
            warnings += item.warnings.count
            temporaryNames += item.temporaryNames.count
            if item.outcome == .copied && item.failure == nil {
                let addition = copied.addingReportingOverflow(item.attemptedOrConfirmedItemBytes)
                guard !addition.overflow else { return false }
                copied = addition.partialValue
                if item.sha256 != nil {
                    let addition = verified.addingReportingOverflow(item.attemptedOrConfirmedItemBytes)
                    guard !addition.overflow else { return false }
                    verified = addition.partialValue
                }
            }
            switch item.failure {
            case .publicationUncertain(let name): strings.append(name)
            case .io(let name, _), .unqualifiedFilesystem(let name): strings.append(name)
            default: break
            }
        }
        guard strings.allSatisfy(Self.safeName) else { return false }
        let bytes = strings.reduce(0) { $0 + $1.utf8.count }
        let encodedBytes = strings.reduce(0) { total, string in
            total + 2 + string.utf8.reduce(0) { count, byte in
                count + (byte < 32 || byte >= 128 ? 6 : [34, 47, 92].contains(byte) ? 2 : 1)
            }
        }
        return encodedBytes <= 65_536 && copied <= summary.attemptedBytes &&
            16_384 + bytes * 6 + summary.items.count * 512 + warnings * 128 + temporaryNames * 16 <= 1_048_576
    }

    private static func safeName(_ value: String) -> Bool {
        !value.hasPrefix("/") && !value.hasPrefix("~/") && !value.hasPrefix("file://") &&
            !value.contains("\0") && value.utf8.count <= 1_024
    }

    private static func safeFailure(_ value: TransferFailure?) -> Bool {
        switch value {
        case .publicationUncertain(let name): safeName(name)
        case .io(let operation, _): operation == "recorded file operation"
        case .unqualifiedFilesystem(let name): name == "recorded filesystem"
        default: true
        }
    }
}

struct CopyHistorySnapshot: Sendable {
    var records: [CopyHistoryRecord] = []
    var issues: [CopyHistoryIssue] = []
    var occupiedSlots = 0
}

enum CopyHistoryPublication: String, Sendable { case notPublished, publishedDurable, publishedDurabilityUnknown }

struct CopyHistoryWrite: Sendable {
    let snapshot: CopyHistorySnapshot?
    let publication: CopyHistoryPublication
    let issue: CopyHistoryIssue?
    var confirmed: Bool { publication == .publishedDurable && snapshot != nil && issue == nil }
}
