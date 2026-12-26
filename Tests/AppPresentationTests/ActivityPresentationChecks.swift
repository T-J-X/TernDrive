import Foundation
@testable import TernDrive

enum ActivityPresentationCheckFailure: Error { case assertion(String) }

@MainActor
enum ActivityPresentationChecks {
    static let locale = Locale(identifier: "en_US")
    static let utc = TimeZone(secondsFromGMT: 0)!
    static let observation = ActivityObservation(sessionID: UUID(uuidString: "00000000-0000-0000-0003-000000000001")!,
        date: Date(timeIntervalSince1970: 1_700_000_120))
    static let resources: [ActivityResources] = [.unknown, .held, .released]
    static let provenance: [ActivityTimeProvenance] = [.planPrepared, .receiptCreated, .helperTransition, .appRequested,
        .resultObserved, .projectionFirstObserved, .projectionLastObserved]
    static let metrics: [ActivityMetricKind] = [.attemptedBytes, .confirmedBytesInRetainedItems, .verifiedBytesInRetainedItems,
        .retainedItemRecords, .totalItemRecords, .copiedFiles, .skippedItems, .failedItems, .verifiedUnchangedFiles,
        .examinedFiles, .issueCount, .warningCount, .candidateFiles, .candidateBytes, .logicalBytes, .allocatedBytes,
        .examinedEntries, .duplicateGroups, .omittedGroups, .processedBootBytes, .totalBootBytes, .omittedDetails, .fileSizeLimit, .systemErrorCode]
    static let codes: [ActivityCode] = [.invalidName, .fileTooLarge, .noSpace, .sourceChanged, .conflict, .verificationFailed,
        .publicationUncertain, .cancelled, .identityChanged, .readOnly, .unqualifiedProvider, .privilegeRefused, .invalidPath,
        .overlappingScope, .unsupportedItem, .ioFailure, .entryLimit, .busy, .receiptUnavailable, .authorizationRefused,
        .helperUnavailable, .invalidPlan, .incorrectCredential, .metadataOmitted, .linksSkipped, .hardwarePersistenceUnknown,
        .cleanupDeferred, .sourceObservationUnknown, .unknownDetailsOmitted]
    static let outcomes: [ActivityOutcome] = [.requested, .inProgress, .unknown, .refused, .failed, .cancelled, .partial,
        .formatted, .mountedReadOnly, .mountedWritable, .unmounted, .ejectedOwned, .externallyRemoved,
        .copyFinished, .backupFinished, .candidatesRecovered, .analysisFinished]

    static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw ActivityPresentationCheckFailure.assertion(message) }
    }

    static func text(_ resource: LocalizedStringResource, locale: Locale = locale) -> String {
        var localized = resource
        localized.locale = locale
        return String(localized: localized)
    }

    static func fixture(_ name: String) throws -> ActivityRecord {
        guard let value = ActivityPresentationFixture.record(name, observed: observation) else {
            throw ActivityPresentationCheckFailure.assertion("allowlisted fixture missing")
        }
        return value
    }

    static func allLabels() throws {
        let titles = ["Disk Operations", "Existing Volumes", "Bootable USB", "Unlock BitLocker", "Transfers", "Backups", "Recover Files", "Storage Analysis"]
        for (family, title) in zip(ActivityFamily.allCases, titles) {
            try require(text(family.title) == title && text(family.title) != family.rawValue, "human family title reused")
        }
        for outcome in outcomes { try require(!text(outcome.title).isEmpty && text(outcome.title) != outcome.rawValue, "human recorded outcome reused") }
        for value in resources {
            try require(!text(value.humanTitle).isEmpty && text(value.humanTitle) != value.rawValue && !text(value.recordedMeaning).isEmpty, "resource case presentation")
        }
        for value in provenance {
            try require(!text(value.humanTitle).isEmpty && text(value.humanTitle) != value.rawValue && !text(value.recordedMeaning).isEmpty, "timestamp provenance case presentation")
        }
        for value in metrics {
            try require(!text(value.humanTitle).isEmpty && text(value.humanTitle) != value.rawValue && !text(value.recordedMeaning).isEmpty, "metric case presentation")
        }
        for value in codes {
            try require(!text(value.humanTitle).isEmpty && text(value.humanTitle) != value.rawValue && !text(value.recordedMeaning).isEmpty, "failure/warning case presentation")
        }
        try require(resources.count == 3 && provenance.count == 7 && metrics.count == 24 && codes.count == 29 && outcomes.count == 17, "complete current typed presentation inventory")
        print("PASS all8families17outcomes3resources7provenance24metrics29codes human labels/recorded meanings")
    }

    static func truthfulMeanings() throws {
        try require(text(ActivityResources.unknown.recordedMeaning).contains("not release confirmation"), "unknown release never invented")
        try require(text(ActivityResources.held.recordedMeaning).contains("does not prove"), "retained history not current live mount")
        try require(text(ActivityResources.released.recordedMeaning).contains("not establish current whole-device eject"), "released history not safe removal")
        try require(text(ActivityOutcome.externallyRemoved.title).contains("not helper-confirmed clean eject"), "external removal never clean eject")
        try require(text(ActivityTimeProvenance.appRequested.recordedMeaning).contains("does not prove helper admission"), "request not provider start")
        try require(text(ActivityTimeProvenance.resultObserved.recordedMeaning).contains("not an independently recorded provider end"), "observation not provider end")
        try require(text(ActivityTimeProvenance.receiptCreated.recordedMeaning).contains("not evidence of provider start"), "receipt time not provider start")
        try require(text(ActivityMetricKind.attemptedBytes.recordedMeaning).contains("unpublished partial or failed"), "attempted bytes not confirmed aggregate")
        try require(text(ActivityMetricKind.verifiedBytesInRetainedItems.recordedMeaning).contains("Failed or uncertain publication is excluded"), "hash cannot cover failed publication")
        try require(text(ActivityMetricKind.verifiedBytesInRetainedItems.recordedMeaning).contains("No metadata verification or whole-job"), "no metadata/whole-job verification claim")
        try require(text(ActivityMetricKind.candidateBytes.recordedMeaning).contains("not a complete recovery"), "candidate bytes not full recovered files")
        try require(text(ActivityMetricKind.allocatedBytes.recordedMeaning).contains("differ from reclaimable space"), "analysis scope not reclaimable disk space")
        try require(text(ActivityCode.invalidName.recordedMeaning).contains("outside TernDrive"), "no root rename promise")
        try require(text(ActivityCode.publicationUncertain.recordedMeaning).contains("Do not resend or clean up"), "uncertainty not replay/cleanup authority")
        try require(text(ActivityCode.cleanupDeferred.recordedMeaning).contains("stale or replacement path"), "no stale cleanup")
        try require(text(ActivityCode.metadataOmitted.recordedMeaning).contains("does not verify ownership"), "bytes not metadata proof")
        print("PASS request/result/release/copy/recovery/analysis/code guidance preserves recorded scope and uncertainty")
    }

    static func conflictContract() throws {
        let guidance = text(ActivityCode.conflict.recordedMeaning)
        try require(guidance.contains("ask, skip or keep-both choices"), "conflict advertises only supported choices")
        try require(guidance.contains("replacement is not enabled"), "conflict does not promise replacement")
        try require(guidance.contains("deliberately rename the source outside TernDrive, then reselect"), "source-name change requires deliberate external repair and re-selection")
        try require(guidance.contains("no internal source-root or destination rename control"), "conflict explicitly disclaims unsupported internal rename controls")
        try require(!guidance.contains("rename choices") && !guidance.contains("keep-both or rename"), "no unsupported rename choice is advertised")
        let invalidName = text(ActivityCode.invalidName.recordedMeaning)
        try require(invalidName.contains("outside TernDrive, then reselect") && invalidName.contains("history cannot rename a selected source root"), "invalid-name source-root repair remains external and requires re-selection")
        print("PASS actual conflict ask/skip/keep-both contract, no replacement/internal rename; deliberate external source rename/reselect and invalid-name root guidance")
    }

    static func exactValuesAndLocales() throws {
        let byteKinds: Set<ActivityMetricKind> = [.attemptedBytes, .confirmedBytesInRetainedItems, .verifiedBytesInRetainedItems,
            .candidateBytes, .logicalBytes, .allocatedBytes, .processedBootBytes, .totalBootBytes, .fileSizeLimit]
        for identifier in ["en_US", "de_DE", "fr_FR", "ar_EG"] {
            let locale = Locale(identifier: identifier)
            let values = ActivityValueFormat(locale: locale, timeZone: utc)
            let exactMaximum = UInt64.max.formatted(.number.locale(locale))
            try require(values.count(.max) == exactMaximum, "exact unsigned count uses explicit locale")
            for kind in metrics {
                try require(kind.usesBytes == byteKinds.contains(kind), "native-byte vs count classification complete")
                for value in [UInt64(0), 1, 512, UInt64(Int64.max), UInt64(Int64.max) + 1, UInt64.max] {
                    let digits = values.count(value).compactMap(\.wholeNumberValue).map(String.init).joined()
                    try require(digits == String(value), "every explicit locale preserves every unsigned integer digit")
                    let display = text(values.metricValue(ActivityMetric(kind: kind, value: value)), locale: locale)
                    try require(display.contains(values.count(value)), "every recorded value retains exact locale digits")
                    if kind.usesBytes {
                        try require(display.contains("exact recorded bytes") || display.contains("Exact recorded bytes"), "exact recorded bytes labeled")
                        try require(display.contains("Approximate size") == (value <= UInt64(Int64.max)), "native approximation explicit only for exact signed-range conversion")
                    }
                }
            }
            let date = observation.date
            let expected = date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale,
                calendar: locale.calendar, timeZone: utc))
            try require(values.date(date) == expected, "date uses explicit locale, locale calendar and timezone")
            let shifted = ActivityValueFormat(locale: locale, timeZone: TimeZone(secondsFromGMT: 3600)!)
            try require(shifted.date(date) != values.date(date), "explicit timezone affects displayed date without changing stored date")
        }
        try require(ActivityValueFormat(locale: locale, timeZone: utc).count(.max) == "18,446,744,073,709,551,615", "unsigned maximum not rounded or clamped")
        try require(ActivityValueFormat(locale: Locale(identifier: "de_DE"), timeZone: utc).count(.max) == "18.446.744.073.709.551.615", "German numeric grouping native")
        print("PASS 24metrics x6values x4explicitlocales, UInt64max exact/range-safe bytes and explicit timezones")
    }

    static func copySuffixAndUncertainty() throws {
        let values = ActivityValueFormat(locale: locale, timeZone: utc)
        let copy = try fixture("activityReadableCopy")
        let scope = text(values.copyScope(copy))
        try require(scope.contains("1 of 300") && scope.contains("not the whole job") && scope.contains("does not verify metadata"), "retained suffix exact and whole-job unknown")
        let uncertain = try fixture("activityReadableUnknown")
        try require(uncertain.outcome == .unknown && uncertain.resources == .unknown && uncertain.sourceTime == nil && uncertain.resultTime == nil, "actual fake uncertainty/missing facts not zero complete")
        try require(uncertain.metric(.attemptedBytes) == 1024 && uncertain.metric(.confirmedBytesInRetainedItems) == 0 && uncertain.metric(.verifiedBytesInRetainedItems) == 0, "written attempts can be nonzero with no confirmed/verified publication")
        try require(text(values.copyScope(uncertain)).contains("scope was not recorded"), "missing suffix remains unknown")
        var inconsistent = copy
        inconsistent.metrics = [ActivityMetric(kind: .retainedItemRecords, value: 257), ActivityMetric(kind: .totalItemRecords, value: .max)]
        try require(text(values.copyScope(inconsistent)).contains("inconsistent"), "overbound suffix never silently clamped")
        inconsistent.metrics = [ActivityMetric(kind: .retainedItemRecords, value: 2), ActivityMetric(kind: .totalItemRecords, value: 1)]
        try require(text(values.copyScope(inconsistent)).contains("scope is unknown"), "reversed suffix/total not repaired")
        inconsistent.metrics = [ActivityMetric(kind: .retainedItemRecords, value: 0), ActivityMetric(kind: .totalItemRecords, value: 0)]
        try require(text(values.copyScope(inconsistent)).contains("0 of 0") && text(values.copyScope(inconsistent)).contains("not the whole job"), "zero recorded scope not inferred whole-job byte verification")
        print("PASS copied/verified suffix, attempts-only publication uncertainty, missing/inconsistent/zero scope")
    }

    static func unchangedCodableAndExport() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let values = ActivityValueFormat(locale: locale, timeZone: utc)
        for name in ActivityPresentationFixture.names.sorted() {
            let original = try fixture(name)
            let before = try encoder.encode(original)
            let exportBefore = try ActivityRedactedExport.encode([original])
            _ = text(original.key.family.title)
            _ = text(original.outcome.title)
            _ = text(original.resources.humanTitle)
            _ = text(original.resources.recordedMeaning)
            _ = original.metrics.map { text(values.metricValue($0)) }
            _ = (original.failures + original.warnings).map { text($0.code.humanTitle) + text($0.code.recordedMeaning) + values.count($0.count) }
            _ = text(values.copyScope(original))
            try require(try encoder.encode(original) == before, "presentation does not mutate Codable record")
            try require(try ActivityRedactedExport.encode([original]) == exportBefore, "presentation does not mutate redacted export")
            let decoded = try JSONDecoder().decode(ActivityRecord.self, from: before)
            try require(decoded == original && decoded.key == original.key, "Codable machine identity roundtrip unchanged")
        }
        for code in codes { try require(String(data: try encoder.encode(code), encoding: .utf8) == "\"\(code.rawValue)\"", "machine failure/warning code unchanged") }
        for kind in metrics { try require(String(data: try encoder.encode(kind), encoding: .utf8) == "\"\(kind.rawValue)\"", "machine metric code unchanged") }
        let original = try fixture("activityReadableUnknown")
        var seeded = try JSONSerialization.jsonObject(with: encoder.encode(original)) as! [String: Any]
        let fakeSecrets = ["FAKE_PASSWORD_NEVER_REAL", "/FAKE/private/source", "FAKE_USER_NAME", "FAKE_SERIAL_LABEL", "FAKE_ANSWER_FILE_CONTENTS", "FAKE_CONSOLE_ERROR"]
        seeded["unexpectedSensitiveFields"] = fakeSecrets
        let decoded = try JSONDecoder().decode(ActivityRecord.self, from: JSONSerialization.data(withJSONObject: seeded))
        let export = try ActivityRedactedExport.encode([decoded])
        let text = String(decoding: export, as: UTF8.self)
        for forbidden in fakeSecrets + ["runID", "requestID", "observerSessionID", "attachment", "unexpectedSensitiveFields", original.key.runID.uuidString] {
            try require(!text.contains(forbidden), "typed redacted export omits IDs and seeded fake sensitive fields")
        }
        let payload = try JSONSerialization.jsonObject(with: export) as! [String: Any]
        let rows = payload["records"] as! [[String: Any]]
        try require(Set(rows[0].keys) == ["family", "timestamps", "outcome", "failures", "warnings", "metrics"], "original export allowlist exact")
        try require(rows[0]["family"] as? String == "copy" && rows[0]["outcome"] as? String == "unknown", "export raw machine family/outcome unchanged")
        print("PASS unchanged Codable/raw identifiers/export allowlist; FAKE-only sensitive fields omitted")
    }

    static func actualFixtureOwnerNavigation() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try require(ActivityPresentationFixture.record("activityUnexpected", observed: observation) == nil, "fixture seed default closed")
        for name in ActivityPresentationFixture.names.sorted() {
            let session = AppSession(arguments: ["activity-presentation-private-checks", "--ui-testing-fixtures", "--fixture", name])
            try require(session.isFixture && session.selection == .activity && session.activity.records.count == 1, "explicit fixture-only owner seed")
            let record = session.activity.records[0]
            try require(record.observerSessionID != session.activity.sessionID, "fixture historical observation, not current job")
            let before = try encoder.encode(record)
            session.showActivityRecord(record.key)
            try require(session.selection == .transfers && session.activity.focusedKey == record.key, "owning link retains exact historical key and navigation")
            try require(!session.transfers.canCopy && !session.operations.canPrepare && !session.storageAnalysis.canAnalyze, "navigation never creates operation authority")
            try require(session.storageAnalysis.currentRunID == nil && session.transfers.receipt == nil, "historical projection does not become current report/receipt")
            try require(try encoder.encode(session.activity.records[0]) == before, "navigation leaves projection facts unchanged")
        }
        print("PASS actual AppSession fixture allowlist/historical navigation; no operation execution or restored authority")
    }
}

@main
enum ActivityPresentationCheckEntry {
    @MainActor static func main() throws {
        try ActivityPresentationChecks.allLabels()
        try ActivityPresentationChecks.truthfulMeanings()
        try ActivityPresentationChecks.conflictContract()
        try ActivityPresentationChecks.exactValuesAndLocales()
        try ActivityPresentationChecks.copySuffixAndUncertainty()
        try ActivityPresentationChecks.unchangedCodableAndExport()
        try ActivityPresentationChecks.actualFixtureOwnerNavigation()
        print("PASS 7 actual compiled-module in-memory Activity presentation groups; no feature/filesystem/helper/Finder/panel I/O")
    }
}
