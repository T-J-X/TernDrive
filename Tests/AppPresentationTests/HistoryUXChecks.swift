import Foundation
@testable import TernDrive

enum HistoryUXCheckFailure: Error { case assertion(String) }

@MainActor
enum HistoryUXChecks {
    static let first = UUID(uuidString: "11111111-2222-3333-4444-000000000001")!
    static let second = UUID(uuidString: "11111111-2222-3333-4444-000000000002")!
    static let missing = UUID(uuidString: "11111111-2222-3333-4444-000000000099")!
    static let date = Date(timeIntervalSince1970: 1_700_000_000)
    static let utc = TimeZone(secondsFromGMT: 0)!

    static func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try value() else { throw HistoryUXCheckFailure.assertion(message) }
    }

    static func bytes<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    static func labels() throws {
        for family in [ActivityFamily.copy, .backup, .recovery] {
            for localeID in ["en_US", "en_GB", "fr_FR"] {
                let locale = Locale(identifier: localeID)
                let timestamp = date.formatted(Date.FormatStyle(date: .numeric, time: .standard, locale: locale, timeZone: utc))
                let firstLabel = HistoryRunPresentation(family: family, runID: first)
                let secondLabel = HistoryRunPresentation(family: family, runID: second)
                let firstName = firstLabel.accessibleName(title: ActivityOutcome.unknown.title, date: timestamp, locale: locale)
                let secondName = secondLabel.accessibleName(title: ActivityOutcome.unknown.title, date: timestamp, locale: locale)
                try require(firstLabel.visibleRunID == first.uuidString && secondLabel.visibleRunID == second.uuidString &&
                    firstLabel.visibleRunID != secondLabel.visibleRunID, "full visible UUID distinguishes shared prefix")
                try require(firstLabel.buttonIdentifier != secondLabel.buttonIdentifier && firstName != secondName, "same date/outcome/shared prefix exact distinction")
                try require(firstName.contains(first.uuidString) && secondName.contains(second.uuidString), "accessible names retain full original IDs")
                try require(firstName.contains(timestamp) && secondName.contains(timestamp), "explicit locale timestamp preserved")
                var localizedFamily = family.title
                localizedFamily.locale = locale
                var localizedOutcome = ActivityOutcome.unknown.title
                localizedOutcome.locale = locale
                try require(firstName.contains(String(localized: localizedFamily)) && secondName.contains(String(localized: localizedFamily)) &&
                    firstName.contains(String(localized: localizedOutcome)) && secondName.contains(String(localized: localizedOutcome)),
                    "spoken localized family and outcome accompany date and full ID for every family")
                try require(firstLabel.buttonIdentifier == "\(family.rawValue)-history.open-\(first.uuidString)", "exact family-bound identifier")
            }
        }
        print("PASS exact history labels across three families and three explicit locales; no rendered AX claim")
    }

    static func suffixCollision() throws {
        let collision = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-000000000001")!
        for family in [ActivityFamily.copy, .backup, .recovery] {
            let firstLabel = HistoryRunPresentation(family: family, runID: first)
            let collisionLabel = HistoryRunPresentation(family: family, runID: collision)
            try require(first.uuidString.suffix(8) == collision.uuidString.suffix(8), "deliberate shared-suffix challenge")
            try require(firstLabel.visibleRunID == first.uuidString && collisionLabel.visibleRunID == collision.uuidString &&
                firstLabel.visibleRunID != collisionLabel.visibleRunID, "full visible UUID distinguishes shared suffix")
            try require(firstLabel.buttonIdentifier != collisionLabel.buttonIdentifier, "full exact automation identity")
            try require(firstLabel.accessibleName(title: .init("Recorded"), date: "FAKE DATE", locale: .init(identifier: "en_US")) !=
                collisionLabel.accessibleName(title: .init("Recorded"), date: "FAKE DATE", locale: .init(identifier: "en_US")), "exact accessible name distinguishes suffix collision")
        }
        print("PASS shared-suffix challenge keeps distinct full visible and accessible identities in all three families")
    }

    static func session(_ name: String, enabled: Bool = true) -> AppSession {
        var arguments = ["history-ux-checks", "--ui-testing-fixtures", "--fixture", name]
        if enabled { arguments.append("--polish-history-ux-fixture") }
        return AppSession(arguments: arguments)
    }

    static func fixtureAdmission() throws {
        let ordinary = session("copyHistoryMissing", enabled: false)
        try require(ordinary.transfers.copyHistory.displayedRecords.isEmpty, "ordinary missing copy history fixture unchanged")
        let incomplete = AppSession(arguments: ["history-ux-checks", "--polish-history-ux-fixture"])
        try require(incomplete.isFixture && incomplete.fixture == "empty" && incomplete.transfers.copyHistory.displayedRecords.isEmpty &&
            incomplete.backups.backupHistory.displayedRecords.isEmpty && incomplete.recovery.recoveryHistory.displayedRecords.isEmpty,
            "history flag alone keeps the session offline without seeding any records")
        let other = session("empty")
        try require(other.transfers.copyHistory.displayedRecords.isEmpty && other.recovery.recoveryHistory.displayedRecords.isEmpty, "unlisted fixture remains closed")
        try require(!other.bootMedia.canEditInputs && !other.backups.canChooseSources, "fixture pickers remain disabled")
        other.bootMedia.setSourcePickerPresented(true)
        other.backups.setSourcePickerPresented(true)
        try require(!other.bootMedia.isChoosingSource && !other.backups.isChoosingSources, "no file panel in fixture mode")
        let selection = [URL(fileURLWithPath: "/fixture-only/ignored")]
        other.bootMedia.selectSource(.success(selection))
        other.backups.acceptSources(.success(selection))
        try require(other.bootMedia.source == nil && other.backups.draftSources.isEmpty, "late file panel callbacks are ignored")
        print("PASS fixture seed defaults off and requires exact existing fixture admission")
    }

    static func copyFocus() throws {
        let owner = session("copyHistoryMissing")
        let model = owner.transfers.copyHistory
        try require(model.displayedRecords.count == 2 && model.focusedRecord == nil, "missing copy focus with other records")
        let before = try bytes(model.displayedRecords)
        let currentCopiedFiles = owner.transfers.resultSummary?.copiedFiles
        let currentAttemptBytes = owner.transfers.resultSummary?.bytesCopied
        let currentSourceRoots = owner.transfers.resultSummary?.sourceRoots
        model.focus(nil)
        for runID in [first, second] {
            model.focus(runID)
            try require(model.focusedRecord?.id == runID && model.focusedRecord?.requested.date == date &&
                model.focusedRecord?.phase == .requested, "exact unknown copy stub focus")
        }
        model.focus(missing)
        try require(model.focusedRecord == nil, "no substitution for missing copy")
        try require(try bytes(model.displayedRecords) == before && owner.transfers.receipt == nil && !owner.transfers.canCopy, "copy focus leaves archive/current outcome/admission unchanged")
        try require(owner.transfers.resultSummary?.copiedFiles == currentCopiedFiles &&
            owner.transfers.resultSummary?.bytesCopied == currentAttemptBytes && owner.transfers.resultSummary?.sourceRoots == currentSourceRoots,
            "historical focus does not replace the fixture's separate current summary")
        print("PASS exact copy focus and missing/back preserve Codable facts and current job")
    }

    static func backupFocus() throws {
        let owner = session("backupHistoryMissing")
        let model = owner.backups.backupHistory
        try require(model.displayedRecords.count == 3 && model.focusedRecord == nil, "missing backup focus with other records")
        let before = try bytes(model.displayedRecords)
        model.focus(nil)
        for runID in [first, second] {
            model.focus(runID)
            try require(model.focusedRecord?.id == runID && model.focusedRecord?.jobID == runID &&
                model.focusedRecord?.requested.date == date && model.focusedRecord?.phase == .requested, "exact backup run and saved-job binding")
        }
        model.focus(missing)
        try require(model.focusedRecord == nil && owner.backups.receipt == nil && !owner.backups.canStart, "no historical backup execution or substitution")
        try require(try bytes(model.displayedRecords) == before, "backup Codable unchanged")
        print("PASS exact backup focus preserves run/job bindings and current result")
    }

    static func recoveryBackAndClosing() async throws {
        let owner = session("recoveryHistoryMissing")
        let model = owner.recovery.recoveryHistory
        try require(model.displayedRecords.count == 3 && model.focusedID != nil && model.focusedRecord == nil, "unavailable focus still has other recovery rows")
        let before = try bytes(model.displayedRecords)
        model.focus(nil)
        try require(model.focusedID == nil, "back clears unavailable focus")
        for runID in [first, second] {
            model.focus(runID)
            try require(model.focusedRecord?.id == runID && model.focusedRecord?.requested.date == date &&
                model.focusedRecord?.phase == .requested, "exact original recovery stub")
        }
        try require(!owner.recovery.isRunning && owner.recovery.receipt == nil && owner.recovery.progress == nil && !owner.recovery.canStart,
            "historical navigation never starts a scan or sets current facts")
        await owner.prepareToQuit()
        model.focus(nil)
        try require(model.isClosing && model.focusedID == second && !owner.recovery.canStart, "closing focus guard unchanged")
        try require(try bytes(model.displayedRecords) == before, "recovery back and closing leave encoded facts unchanged")
        print("PASS actual recovery unavailable/back/exact focus/closing leaves current scan and encoded history unchanged")
    }

    static func exportPreservation() async throws {
        let owner = session("activityExport")
        let original = try bytes(owner.activity.records)
        let expected = try ActivityRedactedExport.encode(owner.activity.records)
        owner.activity.prepareExport(openPanel: false)
        await owner.activity.flush()
        try require(owner.activity.exportData == expected && !owner.activity.isExporting, "preview uses unchanged typed redacted export without panel")
        let key = owner.activity.records.first!.key
        owner.showActivityRecord(key)
        try require(try bytes(owner.activity.records) == original && owner.activity.exportData == expected, "navigation does not mutate export or projection")
        let text = String(decoding: expected, as: UTF8.self)
        try require(!text.contains("runID") && !text.contains("observerSessionID") && !text.contains(key.runID.uuidString), "exact display ID never enters redacted export")
        print("PASS actual export preview data and six-field redaction unchanged; collapse rendering compiled only")
    }
}

@main
enum HistoryUXCheckEntry {
    @MainActor static func main() async throws {
        try HistoryUXChecks.labels()
        try HistoryUXChecks.suffixCollision()
        try HistoryUXChecks.fixtureAdmission()
        try HistoryUXChecks.copyFocus()
        try HistoryUXChecks.backupFocus()
        try await HistoryUXChecks.recoveryBackAndClosing()
        try await HistoryUXChecks.exportPreservation()
        print("SUMMARY 7 actual compiled-module history presentation/owner groups; no feature/GUI/filesystem operations")
    }
}
