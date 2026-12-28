import XCTest

@MainActor
final class MacNTFSUITests: XCTestCase {
    func testActivityPreviewCollapseAndKeyboardReexpandPreserveRedaction() {
        let app = launch("activityExport")
        let previewButton = app.buttons["activity.preview-export"]
        XCTAssertTrue(previewButton.waitForExistence(timeout: 10))
        previewButton.click()
        let preview = activityElement("activity.export-preview", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 15))
        let original = textValue(preview)
        let disclosure = app.disclosureTriangles["activity.export-disclosure"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        disclosure.click()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))
        disclosure.typeKey(.space, modifierFlags: [])
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(textValue(preview), original)
        XCTAssertFalse(original.contains("runID") || original.contains("observerSessionID"))
        XCTAssertFalse(app.buttons["activity.save-export"].isEnabled)
        XCTAssertEqual(app.dialogs.count, 0)
    }

    func testUnavailableRecoveryHistoryCanGoBackAndOpenExactOtherRecord() {
        let app = launchHistoryUX("recoveryHistoryMissing")
        XCTAssertTrue(app.staticTexts["recovery-history.missing"].waitForExistence(timeout: 5))
        app.buttons["recovery-history.close"].click()
        XCTAssertFalse(app.staticTexts["recovery-history.missing"].exists)
        let exactID = "11111111-2222-3333-4444-000000000001"
        let button = app.buttons["recovery-history.open-\(exactID)"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        for _ in 0..<12 where !button.isHittable {
            app.scrollViews["recovery.view"].scroll(byDeltaX: 0, deltaY: -250)
        }
        button.click()
        let focus = activityElement("recovery-history.focus-id", in: app)
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        XCTAssertEqual(textValue(focus), exactID)
        XCTAssertFalse(app.buttons["recovery.start"].isEnabled)
        XCTAssertFalse(app.buttons["recovery.open-results"].exists)
        XCTAssertEqual(app.dialogs.count, 0)
    }

    func testSameTimeOutcomeHistoryRowsHaveDistinctExactRunNamesAndFocus() {
        let runIDs = ["11111111-2222-3333-4444-000000000001", "11111111-2222-3333-4444-000000000002"]
        for family in ["copy", "backup", "recovery"] {
            let app = launchHistoryUX("\(family)HistoryMissing")
            app.buttons["\(family)-history.close"].click()
            if family != "recovery" {
                let list = app.disclosureTriangles["\(family)-history.list"]
                XCTAssertTrue(list.waitForExistence(timeout: 5))
                list.click()
            }
            let first = app.buttons["\(family)-history.open-\(runIDs[0])"]
            let second = app.buttons["\(family)-history.open-\(runIDs[1])"]
            XCTAssertTrue(first.waitForExistence(timeout: 5) && second.exists)
            XCTAssertTrue(first.label.contains(runIDs[0]) && second.label.contains(runIDs[1]))
            XCTAssertNotEqual(first.label, second.label)
            for runID in runIDs {
                let rowButton = app.buttons["\(family)-history.open-\(runID)"]
                XCTAssertTrue(rowButton.waitForExistence(timeout: 5))
                if family == "recovery" {
                    for _ in 0..<12 where !rowButton.isHittable {
                        app.scrollViews["recovery.view"].scroll(byDeltaX: 0, deltaY: -250)
                    }
                }
                rowButton.click()
                let rowFocus = activityElement("\(family)-history.focus-id", in: app)
                XCTAssertTrue(rowFocus.waitForExistence(timeout: 5))
                XCTAssertEqual(textValue(rowFocus), runID)
                if family == "recovery" {
                    let closeButton = app.buttons["recovery-history.close"]
                    for _ in 0..<12 where !closeButton.isHittable {
                        app.scrollViews["recovery.view"].scroll(byDeltaX: 0, deltaY: 250)
                    }
                    closeButton.click()
                }
            }
            let actionID = family == "copy" ? "transfer.copy" : family == "backup" ? "Run Backup" : "recovery.start"
            XCTAssertFalse(app.buttons[actionID].isEnabled)
            XCTAssertEqual(app.dialogs.count, 0)
            app.terminate()
        }
    }

    private func launchHistoryUX(_ fixture: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-fixtures", "--fixture", fixture, "--polish-history-ux-fixture", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        openMainWindowIfNeeded(app)
        return app
    }

    func testOptInFixtureLaunchObservation() throws {
        guard ProcessInfo.processInfo.arguments.contains("--polish-fixture-launch-probe") else {
            throw XCTSkip("Dedicated fixture-launch probe requires explicit runner opt-in.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-fixtures", "--fixture", "selectionHappy", "--polish-fixture-launch-diagnostic", "--show-fixture-controls",
                               "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let marker = app.staticTexts["fixture.launch-observation"]
        XCTAssertTrue(marker.waitForExistence(timeout: 10))
        let value = textValue(marker)
        let pattern = #"^stage=seedPublished;startEntered=(true|false);selected=(empty|selectionHappy|selectionDelayed|backupUncertainCopy);occurrences=(empty|selectionHappy|selectionDelayed|backupUncertainCopy|unknown|missing)(,(empty|selectionHappy|selectionDelayed|backupUncertainCopy|unknown|missing)){0,7};total=[0-9]+;omitted=[0-9]+;unknown=[0-9]+;missing=[0-9]+;devices=[0-9]+;disk90=(true|false);disk91=(true|false)$"#
        guard value.range(of: pattern, options: .regularExpression) != nil else {
            XCTFail("Fixture launch marker is unavailable or outside its typed allowlist.")
            return
        }
        print("FIXTURE_LAUNCH_OBSERVATION \(value)")
    }

    func testRecoveryHistoryCompletedScanIsNotCandidateVerification() {
        let app = launch("recoveryHistoryComplete")
        XCTAssertTrue(app.staticTexts["recovery-history.scan-observation"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["recovery-history.candidate-bytes"]).contains("512"))
        XCTAssertFalse(app.buttons["recovery.start"].isEnabled)
        XCTAssertFalse(app.buttons["recovery.open-results"].exists)
    }

    func testRecoveryHistoryCancellationPreservesRecordedCompletionAndIssue() {
        let app = launch("recoveryHistoryCancelled")
        XCTAssertTrue(app.staticTexts["recovery-history.outcome"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["recovery-history.outcome"]).contains("Cancelled"))
        XCTAssertTrue(app.staticTexts["recovery-history.scan-observation"].exists)
        XCTAssertFalse(app.buttons["recovery.open-results"].exists)
    }

    func testRecoveryHistoryPartialZeroAndMissingReceiptKeepUnknownScope() {
        for fixture in ["recoveryHistoryPartial", "recoveryHistoryStub", "recoveryHistoryNoReceipt"] {
            let app = launch(fixture)
            let identifier = fixture == "recoveryHistoryPartial" ? "recovery-history.unknown-counts" : "recovery-history.no-receipt"
            XCTAssertTrue(app.staticTexts[identifier].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["recovery-history.candidate-bytes"].exists)
            XCTAssertFalse(app.dialogs.firstMatch.exists)
            app.terminate()
        }
    }

    func testRecoveryHistoryMissingFocusCannotStartOrOpenCurrentOutput() {
        let app = launch("recoveryHistoryMissing")
        XCTAssertTrue(app.staticTexts["recovery-history.missing"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["recovery.start"].isEnabled)
        XCTAssertFalse(app.buttons["recovery.open-results"].exists)
    }

    func testBackupHistoryReportsNewVersionBytesNotWholeJobVerification() {
        let app = launch("backupHistoryVerified")
        let bytes = app.staticTexts["backup-history.new-version-bytes"]
        XCTAssertTrue(bytes.waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(bytes).contains("512"))
        XCTAssertTrue(textValue(bytes).contains("not a whole-job verified-byte total"))
        XCTAssertFalse(app.buttons["Run Backup"].isEnabled)
        XCTAssertFalse(app.dialogs.firstMatch.exists)
    }

    func testBackupHistoryCancellationAndOmittedIssuesRemainVisible() {
        let app = launch("backupHistoryPartial")
        XCTAssertTrue(app.staticTexts["backup-history.issues"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["backup-history.issues"]).contains("3"))
        XCTAssertTrue(textValue(app.staticTexts["backup-history.outcome"]).contains("Cancelled"))
        XCTAssertFalse(app.buttons["Reconnect Backup"].isEnabled)
    }

    func testBackupHistoryStubAndMissingReceiptKeepPublicationUnknown() {
        for fixture in ["backupHistoryStub", "backupHistoryNoReceipt"] {
            let app = launch(fixture)
            XCTAssertTrue(app.staticTexts["backup-history.unknown"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["backup-history.new-version-bytes"].exists)
            XCTAssertFalse(app.dialogs.firstMatch.exists)
            app.terminate()
        }
    }

    func testBackupHistoryExactMissingFocusCannotStartOrSubstituteJob() {
        let app = launch("backupHistoryMissing")
        XCTAssertTrue(app.staticTexts["backup-history.missing"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["backup-history.outcome"].exists)
        XCTAssertFalse(app.buttons["Run Backup"].isEnabled)
        XCTAssertFalse(app.buttons["Reconnect Backup"].isEnabled)
    }

    func testCopyHistoryVerifiedIsSeparateFromCurrentCopiedOnly() {
        let app = launch("copyHistoryVerified")
        XCTAssertTrue(app.staticTexts["copy-history.verified-bytes"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["copy-history.verified-bytes"]).contains("512"))
        XCTAssertTrue(textValue(app.staticTexts["transfer.verified-bytes"]).contains("0"))
        assertButtonAbsentOrDisabled("transfer.copy", in: app)
        app.buttons["copy-history.close"].click()
        XCTAssertFalse(app.staticTexts["copy-history.result-title"].exists)
        XCTAssertTrue(app.staticTexts["transfer.result-title"].exists)
        XCTAssertFalse(app.dialogs.firstMatch.exists)
    }

    func testCopyHistoryUncertainAttemptedBytesAreNotVerified() {
        let app = launch("copyHistoryPartial")
        XCTAssertTrue(app.staticTexts["copy-history.result-title"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["copy-history.result-title"]).contains("Uncertain"))
        XCTAssertTrue(textValue(app.staticTexts["copy-history.verified-bytes"]).contains("0"))
        XCTAssertTrue(app.staticTexts["copy-history.cleanup"].exists)
        XCTAssertFalse(app.buttons["transfer.copy"].isEnabled)
    }

    func testCopyHistoryRequestStubHasUnknownTerminalOutcome() {
        let app = launch("copyHistoryStub")
        XCTAssertTrue(app.staticTexts["copy-history.missing-terminal"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["copy-history.verified-bytes"].exists)
        XCTAssertTrue(app.staticTexts["transfer.result-title"].exists)
        XCTAssertFalse(app.buttons["transfer.copy"].isEnabled)
    }

    func testCopyHistoryReceiptUnavailableNeverClaimsRollback() {
        let app = launch("copyHistoryNoReceipt")
        XCTAssertTrue(app.staticTexts["copy-history.no-receipt"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["copy-history.no-receipt"]).contains("may already have been published"))
        XCTAssertFalse(app.staticTexts["copy-history.confirmed-bytes"].exists)
        XCTAssertFalse(app.buttons["transfer.copy"].isEnabled)
    }

    func testCopyHistoryExactMissingFocusNeverSubstitutesCurrentReceipt() {
        let app = launch("copyHistoryMissing")
        XCTAssertTrue(app.staticTexts["copy-history.missing"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["copy-history.result-title"].exists)
        XCTAssertTrue(app.staticTexts["transfer.result-title"].exists)
        XCTAssertFalse(app.buttons["transfer.copy"].isEnabled)
        XCTAssertFalse(app.dialogs.firstMatch.exists)
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }
    private func launch(_ fixture: String, locale: String? = nil, windowSize: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing-fixtures", "--fixture", fixture, "-ApplePersistenceIgnoreState", "YES"]
        if ["journey", "readiness", "finder", "analysis"].contains(where: { fixture.hasPrefix($0) }) {
            app.launchArguments.append("--show-fixture-controls")
        }
        if let locale { app.launchArguments += ["-AppleLocale", locale, "-AppleLanguages", "(en)"] }
        if let windowSize { app.launchArguments.append("--fixture-window-size=" + windowSize) }
        app.launch()
        openMainWindowIfNeeded(app)
        return app
    }

    private func openMainWindowIfNeeded(_ app: XCUIApplication) {
        // The Window scene's accessible title can follow the selected destination.
        // Match the window itself instead of requiring its initial title.
        let mainWindow = app.windows.firstMatch
        if !mainWindow.waitForExistence(timeout: 15) {
            app.activate()
            app.typeKey("o", modifierFlags: .command)
            XCTAssertTrue(mainWindow.waitForExistence(timeout: 20))
        }
    }

    private func textValue(_ element: XCUIElement) -> String {
        element.value as? String ?? element.label
    }

    private func activityElement(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func assertButtonAbsentOrDisabled(_ identifier: String, in app: XCUIApplication,
                                              file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[identifier]
        if button.exists {
            XCTAssertFalse(button.isEnabled, "Unexpected enabled button: \(identifier)", file: file, line: line)
        }
    }

    private func showTransferResults(_ fixture: String) -> XCUIApplication {
        let app = launch(fixture)
        let copy = app.buttons["transfer.copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        for _ in 0..<12 where !copy.isHittable {
            app.scrollViews["transfer.screen"].scroll(byDeltaX: 0, deltaY: -300)
        }
        XCTAssertTrue(copy.isEnabled)
        copy.click()
        XCTAssertTrue(app.staticTexts["transfer.result-title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["transfer.simulated-receipt"].exists)
        XCTAssertFalse(app.dialogs.firstMatch.exists)
        return app
    }

    func testTransferConfirmedAndVerifiedBytesStayScopedToRetainedItemsWithoutIO() {
        for (fixture, verified, count) in [("resultsVerified", "512", "1 of 1"),
                                           ("resultsCopiedOnly", "0", "1 of 1"),
                                           ("resultsTruncated", "512", "1 of 300")] {
            let app = showTransferResults(fixture)
            XCTAssertTrue(textValue(app.staticTexts["transfer.confirmed-bytes"]).contains("512"), fixture)
            let verification = textValue(app.staticTexts["transfer.verified-bytes"])
            XCTAssertTrue(verification.contains("confirmed items: \(verified)."), fixture)
            XCTAssertTrue(verification.contains(count), fixture)
            XCTAssertTrue(verification.contains("No whole-job verified-byte total"), fixture)
            XCTAssertTrue(textValue(app.staticTexts["transfer.copied-bytes"]).contains("unpublished partial or failed attempts"), fixture)
            XCTAssertTrue(textValue(app.staticTexts["transfer.item-0-reason"]).contains(fixture == "resultsCopiedOnly" ? "not verified" : "bytes matched"), fixture)
            XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
            app.terminate()
        }
    }

    func testTransferWindowsNameResultsIncludeSelectedRootAndExplicitRepairWithoutIO() {
        let app = showTransferResults("resultsNames")
        XCTAssertTrue(textValue(app.staticTexts["transfer.item-0-reason"]).contains("ends in a space"))
        XCTAssertTrue(textValue(app.staticTexts["transfer.item-1-reason"]).contains("ends in a period"))
        for index in 2..<5 {
            let reason = textValue(app.staticTexts["transfer.item-\(index)-reason"])
            XCTAssertTrue(reason.contains("Windows reserves"))
            XCTAssertTrue(reason.contains("outside TernDrive"))
            XCTAssertTrue(reason.contains("selected root folder"))
        }
        XCTAssertTrue(app.staticTexts["Selected source root — its name is checked too."].firstMatch.exists)
        XCTAssertTrue(textValue(app.staticTexts["transfer.rename-guidance"]).contains("not supported"))
        XCTAssertTrue(textValue(app.staticTexts["transfer.result-title"]).contains("Issues"))
    }

    func testTransferTypedFailuresMetadataAndTemporaryNamesAreActionableWithoutIO() {
        let app = showTransferResults("resultsFailures")
        let reasons = ["4,294,967,295", "ran out of space", "source changed", "not replaced",
                       "verification did not match", "Publication is uncertain", "changed or disconnected",
                       "read-only", "not qualified", "not root", "path could not be safely opened",
                       "overlap", "type is not supported", "system code 5", "traversal depth",
                       "Another copy", "receipt could not be written"]
        for (index, reason) in reasons.enumerated() {
            XCTAssertTrue(textValue(app.staticTexts["transfer.item-\(index)-reason"]).localizedCaseInsensitiveContains(reason), "item \(index)")
        }
        XCTAssertTrue(textValue(app.staticTexts["transfer.result-title"]).contains("Uncertain"))
        XCTAssertTrue(textValue(app.staticTexts["transfer.verified-bytes"]).contains("confirmed items: 0."))
        XCTAssertTrue(textValue(app.staticTexts["transfer.deferred-cleanup"]).contains("replacement attachment"))
        XCTAssertTrue(textValue(app.staticTexts["transfer.item-17-warnings"]).contains("resource forks are not preserved"))
        XCTAssertFalse(app.staticTexts["Copy Complete"].exists)
    }

    func testTransferPartialAndUncertainAttemptsNeverAdvertiseCompletedBytesWithoutIO() {
        for fixture in ["resultsCancelled", "resultsUncertain"] {
            let app = showTransferResults(fixture)
            let title = textValue(app.staticTexts["transfer.result-title"])
            XCTAssertTrue(title.contains(fixture == "resultsCancelled" ? "Partial Results" : "Uncertain"))
            let copiedDigits = textValue(app.staticTexts["transfer.copied-bytes"]).filter(\.isNumber)
            XCTAssertTrue(copiedDigits.contains("1024"))
            if fixture == "resultsUncertain" {
                XCTAssertTrue(textValue(app.staticTexts["transfer.confirmed-bytes"]).contains("items: 0."))
                XCTAssertTrue(textValue(app.staticTexts["transfer.verified-bytes"]).contains("items: 0."))
                XCTAssertTrue(textValue(app.staticTexts["transfer.item-0-reason"]).contains("no successful copy or verification"))
            }
            XCTAssertTrue(app.staticTexts["transfer.deferred-cleanup"].exists)
            XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
            app.terminate()
        }
    }

    func testTransferConflictChoicesRemainExplicitAndDoNotReplaceOrRenameSourcesWithoutIO() {
        let app = launch("resultsFailures")
        let picker = app.popUpButtons["transfer.conflict-policy"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.click()
        XCTAssertTrue(app.menuItems["Report conflict without replacing"].exists)
        XCTAssertTrue(app.menuItems["Skip"].exists)
        XCTAssertTrue(app.menuItems["Keep both"].exists)
        XCTAssertFalse(app.menuItems["Replace"].exists)
        app.menuItems["Skip"].click()
        let copy = app.buttons["transfer.copy"]
        for _ in 0..<12 where !copy.isHittable { app.scrollViews["transfer.screen"].scroll(byDeltaX: 0, deltaY: -300) }
        copy.click()
        XCTAssertTrue(app.staticTexts["transfer.item-3-reason"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["transfer.item-3-reason"]).contains("not replaced"))
        XCTAssertTrue(textValue(app.staticTexts["transfer.rename-guidance"]).contains("outside TernDrive"))
        XCTAssertFalse(app.dialogs.firstMatch.exists)
    }

    func testFinderFailureAndStaleMountErrorsAppearInInitiatingWindowAndMenuWithoutIO() {
        for fixture in ["finderFailed", "finderReplaced", "finderUnavailable"] {
            let app = launch(fixture)
            let finder = app.buttons["device.open-finder"]
            XCTAssertTrue(finder.waitForExistence(timeout: 10))
            XCTAssertTrue(finder.isEnabled)
            finder.click()
            let error = app.staticTexts["workspace.finder-error"]
            XCTAssertTrue(error.waitForExistence(timeout: 5))
            let expected = fixture == "finderFailed" ? "Finder could not open" : "changed or is no longer mounted"
            XCTAssertTrue(textValue(error).contains(expected))
            XCTAssertEqual(textValue(app.staticTexts["device.finder-error"]), textValue(error))
            XCTAssertTrue(textValue(app.staticTexts["fixture.finder-opens"]).contains(fixture == "finderFailed" ? "opens: 1" : "opens: 0"))
            openMenuBar(app)
            XCTAssertTrue(app.staticTexts["menubar.finder-error"].waitForExistence(timeout: 5))
            XCTAssertEqual(textValue(app.staticTexts["menubar.finder-error"]), textValue(error))
            app.typeKey(.escape, modifierFlags: [])
            app.terminate()
        }
    }

    func testFinderReadOnlyNTFSCanOpenWithoutEnablingDestinationCopies() {
        let app = launch("finderReadOnlyNTFS")
        assertCopyReadiness(app, enabled: false, containing: "copy readable files from it in Finder")
        let finder = app.buttons["device.open-finder"]
        XCTAssertTrue(finder.isEnabled)
        finder.click()
        let count = app.staticTexts["fixture.finder-opens"]
        let opened = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "opens: 1"), object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [opened], timeout: 5), .completed)
        XCTAssertFalse(app.staticTexts["workspace.finder-error"].exists)
        XCTAssertFalse(app.buttons["device.copy-to-volume"].isEnabled)
        let preview = app.staticTexts["device.ntfs-preview"]
        for _ in 0..<5 where !preview.exists {
            app.scrollViews["device.details"].scroll(byDeltaX: 0, deltaY: -350)
        }
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(preview).contains("never opens a device"))
        XCTAssertFalse(app.descendants(matching: .any)["device.ntfs-inspect"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["device.ntfs-geometry"].exists)
    }

    func testFinderFreshSuccessAndBusyLateReplacementUseExactRecheckWithoutIO() {
        let success = launch("finderSuccess")
        XCTAssertTrue(success.buttons["device.open-finder"].waitForExistence(timeout: 10))
        success.buttons["device.open-finder"].click()
        let count = success.staticTexts["fixture.finder-opens"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "opens: 1"), object: count)], timeout: 5), .completed)
        XCTAssertFalse(success.staticTexts["workspace.finder-error"].exists)
        success.terminate()
        for replacement in [false, true] {
            let app = launch("finderPending")
            XCTAssertTrue(app.buttons["device.open-finder"].waitForExistence(timeout: 10))
            app.buttons["device.open-finder"].click()
            let pending = app.staticTexts["fixture.finder-verification"]
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "pending"), object: pending)], timeout: 5), .completed)
            XCTAssertFalse(app.buttons["device.open-finder"].isEnabled)
            app.buttons["fixture.repeat-finder"].click()
            XCTAssertTrue(textValue(app.staticTexts["fixture.finder-opens"]).contains("opens: 0"))
            app.buttons[replacement ? "fixture.replace-before-finder" : "fixture.finish-finder"].click()
            let expectedCount = replacement ? "opens: 0" : "opens: 1"
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", expectedCount), object: app.staticTexts["fixture.finder-opens"])], timeout: 5), .completed)
            XCTAssertEqual(app.staticTexts["workspace.finder-error"].waitForExistence(timeout: 1), replacement)
            app.terminate()
        }
    }

    func testFinderCommandReportsFailureInMainWindowWithoutIO() {
        let app = launch("finderFailed")
        app.menuBars.menuBarItems["Drives"].click()
        XCTAssertTrue(app.menuItems["Open Selected Volume in Finder"].isEnabled)
        app.menuItems["Open Selected Volume in Finder"].click()
        XCTAssertTrue(app.staticTexts["workspace.finder-error"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["workspace.finder-error"]).contains("Finder could not open"))
        XCTAssertTrue(textValue(app.staticTexts["fixture.finder-opens"]).contains("opens: 1"))
        XCTAssertFalse(app.dialogs.firstMatch.exists)
    }

    private func attachReadiness(_ app: XCUIApplication, name: String) {
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "P0-READY — \(name)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func assertCopyReadiness(_ app: XCUIApplication, enabled: Bool, containing text: String) {
        app.activate()
        let detail = app.staticTexts["device.copy-readiness"]
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertTrue(textValue(detail).contains(text), textValue(detail))
        let detailMessage = textValue(detail)
        XCTAssertEqual(app.buttons["device.copy-to-volume"].isEnabled, enabled)
        app.menuBars.menuBarItems["Drives"].click()
        XCTAssertEqual(app.menuItems["Copy Files to Selected Volume…"].isEnabled, enabled)
        app.typeKey(.escape, modifierFlags: [])
        openMenuBar(app)
        let panel = app.descendants(matching: .any).matching(identifier: "menubar.panel").firstMatch
        let copy = panel.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "menubar.copy.")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertEqual(copy.isEnabled, enabled)
        let message = panel.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "menubar.copy-readiness.")).firstMatch
        XCTAssertEqual(textValue(message), detailMessage)
        let screenshot = XCTAttachment(screenshot: app.descendants(matching: .any).matching(identifier: "menubar.panel").firstMatch.screenshot())
        screenshot.name = "P0-READY — menu parity — \(text)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.typeKey(.escape, modifierFlags: [])
        app.activate()
    }

    func testJourneySelectedHelperPlanToSimulatedVerifiedCopyAndFullEjectWithoutIO() {
        let app = launch("journeyHappy")
        selectPolishDrive(app, locator: "disk90")
        app.buttons["device.review-format"].click()
        XCTAssertTrue(app.staticTexts["disk90"].waitForExistence(timeout: 5))
        app.buttons["helper-operations.prepare"].click()
        let confirmation = app.textFields["helper-operations.confirm-name"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        app.scrollViews["helper-operations.review-contents"].scroll(byDeltaX: 0, deltaY: -180)
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-affected-locators"]), "disk90, disk90s1, disk90s2")
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-affected-identities"]), "Reviewed scope matches exact helper identities")
        XCTAssertFalse(app.buttons["helper-operations.commit"].isEnabled)
        app.checkBoxes["helper-operations.auto-mount"].click()
        confirmation.click()
        confirmation.typeText("Portable SSD")
        XCTAssertTrue(app.buttons["helper-operations.commit"].isEnabled)
        app.buttons["helper-operations.commit"].click()
        XCTAssertTrue(app.staticTexts["Formatted and Verified"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Mounted Writable"].exists)
        XCTAssertFalse(app.buttons["helper-operations.copy"].isEnabled)
        XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("committed 1, mounted 0"))
        app.buttons["helper-operations.mount"].click()
        XCTAssertTrue(app.staticTexts["Mounted Writable"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["helper-operations.mount"].isEnabled)
        XCTAssertFalse(app.buttons["helper-operations.finder"].isEnabled)
        app.buttons["helper-operations.copy"].click()
        XCTAssertTrue(app.staticTexts["transfer.readiness"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["transfer.readiness"]).contains("freshly formatted NTFS"))
        XCTAssertTrue(app.buttons["transfer.copy"].isEnabled)
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-deliveries"]), "Simulated source deliveries: 1")
        app.scrollViews["transfer.screen"].scroll(byDeltaX: 0, deltaY: -350)
        app.buttons["transfer.copy"].click()
        XCTAssertTrue(app.staticTexts["fixture.journey-verified"].waitForExistence(timeout: 5))
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-copied"]), "Simulated copied files: 1")
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-verified"]), "Simulated verification: passed")
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-identity"]), "Fixture plan/mount/copy identities agree")
        app.buttons["sidebar.operations"].click()
        XCTAssertTrue(app.buttons["helper-operations.eject"].waitForExistence(timeout: 5))
        app.buttons["helper-operations.eject"].click()
        app.sheets.buttons["helper-operations.confirm-eject"].click()
        XCTAssertTrue(app.staticTexts["Safe to remove"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["helper-operations.eject"].isEnabled)
        XCTAssertFalse(app.buttons["helper-operations.copy"].isEnabled)
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-requests"]),
            "Prepared 1, committed 1, mounted 1, captured 1, copied 1, unmounted 1, worker exited 1, ejected 1")
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-identity"]), "Fixture plan/mount/copy identities agree")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.buttons["transfer.copy"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["transfer.copy"].isEnabled)
        XCTAssertFalse(app.dialogs.firstMatch.exists)
    }

    func testJourneyReviewedAutomaticMountIsConsumedOnceWithoutIO() {
        let app = launch("journeyHappy")
        selectPolishDrive(app, locator: "disk90")
        app.buttons["device.review-format"].click()
        XCTAssertTrue(app.buttons["helper-operations.prepare"].waitForExistence(timeout: 5))
        app.buttons["helper-operations.prepare"].click()
        let confirmation = app.textFields["helper-operations.confirm-name"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.click()
        confirmation.typeText("Portable SSD")
        app.buttons["helper-operations.commit"].click()
        XCTAssertTrue(app.staticTexts["Mounted Writable"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["helper-operations.commit"].exists)
        XCTAssertFalse(app.buttons["helper-operations.mount"].isEnabled)
        XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("Prepared 1, committed 1, mounted 1"))
        XCTAssertFalse(app.buttons["helper-operations.finder"].isEnabled)
        app.buttons["helper-operations.copy"].click()
        XCTAssertTrue(app.checkBoxes["Verify copied bytes"].waitForExistence(timeout: 5))
        app.checkBoxes["Verify copied bytes"].click()
        app.scrollViews["transfer.screen"].scroll(byDeltaX: 0, deltaY: -350)
        app.buttons["transfer.copy"].click()
        XCTAssertTrue(app.staticTexts["fixture.journey-verified"].waitForExistence(timeout: 5))
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-verified"]), "Simulated verification: not requested")
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-deliveries"]), "Simulated source deliveries: 1")
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-identity"]), "Fixture plan/mount/copy identities agree")
        XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("committed 1, mounted 1, captured 1, copied 1"))
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testJourneyOpenConfirmationRefusesCompetingOperationWithoutIO() {
        let app = launch("journeyHappy")
        selectPolishDrive(app, locator: "disk90")
        app.buttons["device.review-format"].click()
        XCTAssertTrue(app.buttons["helper-operations.prepare"].waitForExistence(timeout: 5))
        app.buttons["helper-operations.prepare"].click()
        let confirmation = app.textFields["helper-operations.confirm-name"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.click()
        confirmation.typeText("Portable SSD")
        XCTAssertTrue(app.buttons["helper-operations.commit"].isEnabled)
        app.buttons["fixture.journey-competing-operation"].click()
        XCTAssertFalse(app.buttons["helper-operations.commit"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("committed 0, mounted 0, captured 0, copied 0"))
        XCTAssertFalse(app.staticTexts["Formatted and Verified"].exists)
        XCTAssertFalse(app.buttons["helper-operations.prepare"].isEnabled)
    }

    func testJourneyOpenConfirmationExpiresWithoutCommitOrReplay() {
        let app = launch("journeyHappy")
        selectPolishDrive(app, locator: "disk90")
        app.buttons["device.review-format"].click()
        XCTAssertTrue(app.buttons["helper-operations.prepare"].waitForExistence(timeout: 5))
        app.buttons["helper-operations.prepare"].click()
        let confirmation = app.textFields["helper-operations.confirm-name"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.click()
        confirmation.typeText("Portable SSD")
        XCTAssertTrue(app.buttons["helper-operations.commit"].isEnabled)
        app.buttons["fixture.journey-expire-plan"].click()
        XCTAssertTrue(app.staticTexts["This plan expired. Refresh the device list and review a new plan before erasing."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["helper-operations.commit"].exists)
        XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("committed 0, mounted 0, captured 0, copied 0"))
        XCTAssertFalse(app.staticTexts["Formatted and Verified"].exists)
        app.buttons["helper-operations.prepare"].click()
        XCTAssertTrue(app.textFields["helper-operations.confirm-name"].waitForExistence(timeout: 5))
        XCTAssertEqual(textValue(app.textFields["helper-operations.confirm-name"]), "")
        XCTAssertFalse(app.buttons["helper-operations.commit"].isEnabled)
    }

    func testJourneyFormattedButMountFailedDoesNotOfferCopyOrSafeRemoval() {
        let app = launch("journeyMountFailed")
        selectPolishDrive(app, locator: "disk90")
        app.buttons["device.review-format"].click()
        XCTAssertTrue(app.buttons["helper-operations.prepare"].waitForExistence(timeout: 5))
        app.buttons["helper-operations.prepare"].click()
        let confirmation = app.textFields["helper-operations.confirm-name"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        confirmation.click()
        confirmation.typeText("Portable SSD")
        app.buttons["helper-operations.commit"].click()
        XCTAssertTrue(app.staticTexts["helper-operations.message"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["helper-operations.message"]).contains("writable mount failed"))
        XCTAssertTrue(app.staticTexts["Formatted and Verified"].exists)
        XCTAssertFalse(app.staticTexts["Mounted Writable"].exists)
        XCTAssertFalse(app.buttons["helper-operations.copy"].isEnabled)
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
        XCTAssertFalse(app.buttons["helper-operations.commit"].exists)
        XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("committed 1, mounted 1, captured 0, copied 0"))
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.buttons["transfer.copy"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["transfer.copy"].isEnabled)
        XCTAssertFalse(app.staticTexts["fixture.journey-receipt"].exists)
    }

    private func confirmJourneyDevice(_ app: XCUIApplication) {
        selectPolishDrive(app, locator: "disk90")
        app.buttons["device.review-format"].click()
        XCTAssertTrue(app.buttons["helper-operations.prepare"].waitForExistence(timeout: 5))
        app.buttons["helper-operations.prepare"].click()
        let confirmation = app.textFields["helper-operations.confirm-name"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        app.scrollViews["helper-operations.review-contents"].scroll(byDeltaX: 0, deltaY: -180)
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-affected-locators"]), "disk90, disk90s1, disk90s2")
        XCTAssertEqual(textValue(app.staticTexts["fixture.journey-affected-identities"]), "Reviewed scope matches exact helper identities")
        confirmation.click()
        confirmation.typeText("Portable SSD")
        app.buttons["helper-operations.commit"].click()
    }

    private func waitForFixtureText(_ app: XCUIApplication, identifier: String, containing text: String) {
        let element = app.staticTexts.matching(identifier: identifier)
            .matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text)).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5), "\(identifier) expected \(text)")
    }

    private func captureJourneyDestination(_ app: XCUIApplication) {
        confirmJourneyDevice(app)
        XCTAssertTrue(app.staticTexts["Mounted Writable"].waitForExistence(timeout: 5))
        app.buttons["helper-operations.copy"].click()
        XCTAssertTrue(app.buttons["transfer.copy"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["transfer.copy"].isEnabled)
        app.scrollViews["transfer.screen"].scroll(byDeltaX: 0, deltaY: -350)
        app.buttons["transfer.copy"].click()
    }

    func testJourneyLostFirstReplyLookupAndRestartPreserveIntentWithoutResendOrAutomount() {
        for (fixture, result) in [
            ("journeyLookupJournaled", "Formatted and Verified"),
            ("journeyLookupInFlight", "Operation Outcome Unknown"),
            ("journeyLookupUnknown", "Operation Outcome Unknown"),
            ("journeyLookupRejected", "Erase Request Refused"),
            ("journeyLookupForeign", "Operation Outcome Unknown")
        ] {
            let app = launch(fixture)
            confirmJourneyDevice(app)
            XCTAssertTrue(app.staticTexts["Operation Outcome Unknown"].waitForExistence(timeout: 5))
            waitForFixtureText(app, identifier: "helper-operations.message", containing: "saved intent")
            XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("committed 1, mounted 0"))
            XCTAssertFalse(app.buttons["helper-operations.commit"].exists)
            app.buttons["helper-operations.refresh-status"].click()
            waitForFixtureText(app, identifier: "fixture.journey-recovery-requests", containing: "Read-only lookups 1, restarts 0")
            waitForFixtureText(app, identifier: "fixture.journey-admission", containing: "released")
            XCTAssertTrue(app.staticTexts[result].waitForExistence(timeout: 5))
            XCTAssertEqual(textValue(app.staticTexts["fixture.journey-recovery-binding"]), "Original request/plan/digest/owner bindings intact")
            XCTAssertFalse(app.staticTexts["Mounted Writable"].exists)
            XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
            if fixture == "journeyLookupRejected" {
                XCTAssertTrue(app.buttons["helper-operations.prepare"].isEnabled)
            }
            app.buttons["fixture.journey-restart"].click()
            waitForFixtureText(app, identifier: "fixture.journey-recovery-requests", containing: "Read-only lookups 2, restarts 1")
            waitForFixtureText(app, identifier: "fixture.journey-admission", containing: "released")
            let restartedResult = fixture == "journeyLookupJournaled" ? "Formatted and Verified" : "Operation Outcome Unknown"
            XCTAssertTrue(app.staticTexts[restartedResult].waitForExistence(timeout: 5))
            XCTAssertEqual(textValue(app.staticTexts["fixture.journey-recovery-binding"]), "Original request/plan/digest/owner bindings intact")
            XCTAssertEqual(textValue(app.staticTexts["fixture.journey-recovery-epoch"]), "Current helper epoch changed; stored plan unchanged")
            XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("committed 1, mounted 0, captured 0, copied 0"))
            XCTAssertFalse(app.buttons["helper-operations.commit"].exists)
            XCTAssertFalse(app.staticTexts["Mounted Writable"].exists)
            XCTAssertFalse(app.buttons["helper-operations.prepare"].exists)
            app.buttons["helper-operations.refresh-status"].click()
            waitForFixtureText(app, identifier: "fixture.journey-recovery-requests", containing: "Read-only lookups 3, restarts 1")
            waitForFixtureText(app, identifier: "fixture.journey-admission", containing: "released")
            XCTAssertEqual(textValue(app.staticTexts["fixture.journey-recovery-epoch"]), "Current helper epoch changed; stored plan unchanged")
            XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("committed 1, mounted 0"))
            app.terminate()
        }
    }

    func testJourneyCapturedCopyReplacementAndPublicationUncertaintyNeverClaimSuccessOrCleanup() {
        for fixture in ["journeyCopyReplaced", "journeyPublicationUnknown"] {
            let app = launch(fixture)
            captureJourneyDestination(app)
            waitForFixtureText(app, identifier: "fixture.journey-copy-boundary", containing: "pending")
            let action = fixture == "journeyCopyReplaced" ? "fixture.journey-replace-destination" : "fixture.journey-finish-publication"
            app.buttons[action].click()
            app.scrollViews["transfer.screen"].scroll(byDeltaX: 0, deltaY: -300)
            XCTAssertTrue(app.staticTexts["fixture.journey-publication"].waitForExistence(timeout: 5))
            XCTAssertEqual(textValue(app.staticTexts["fixture.journey-copied"]), "Simulated copied files: 0")
            XCTAssertEqual(textValue(app.staticTexts["fixture.journey-verified"]), "Simulated verification: not completed")
            XCTAssertTrue(textValue(app.staticTexts["fixture.journey-cleanup"]).contains("Cleanup deferred; no cleanup I/O attempted"))
            XCTAssertFalse(app.buttons["transfer.copy"].isEnabled)
            XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
            XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("captured 1, copied 1"))
            XCTAssertEqual(textValue(app.staticTexts["fixture.journey-deliveries"]), "Simulated source deliveries: 1")
            if fixture == "journeyCopyReplaced" {
                XCTAssertTrue(app.staticTexts["fixture.journey-replacement"].exists)
                app.buttons["sidebar.operations"].click()
                XCTAssertTrue(app.staticTexts["Operation Outcome Unknown"].exists)
                XCTAssertFalse(app.buttons["helper-operations.copy"].isEnabled)
            }
            app.terminate()
        }
    }

    func testJourneyUnmountThenInterruptedOrCompletedFullEjectHasTruthfulRemovalResult() {
        for complete in [false, true] {
            let app = launch("journeyEjectInterrupted")
            captureJourneyDestination(app)
            XCTAssertTrue(app.staticTexts["fixture.journey-verified"].waitForExistence(timeout: 5))
            app.buttons["sidebar.operations"].click()
            app.buttons["helper-operations.eject"].click()
            app.sheets.buttons["helper-operations.confirm-eject"].click()
            XCTAssertTrue(app.staticTexts["Owned Mount Unmounted"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
            XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("unmounted 1, worker exited 0, ejected 0"))
            XCTAssertTrue(app.buttons["fixture.journey-cancel-eject"].isEnabled)
            app.buttons[complete ? "fixture.journey-finish-eject" : "fixture.journey-cancel-eject"].click()
            XCTAssertTrue(app.staticTexts[complete ? "Safe to remove" : "Operation Outcome Unknown"].waitForExistence(timeout: 5))
            XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains(complete
                ? "unmounted 1, worker exited 1, ejected 1" : "unmounted 1, worker exited 0, ejected 0"))
            XCTAssertTrue(textValue(app.staticTexts["fixture.journey-recovery-requests"]).contains("eject requests 1"))
            XCTAssertFalse(app.buttons["helper-operations.copy"].isEnabled)
            if !complete { XCTAssertFalse(app.staticTexts["Safe to remove"].exists) }
            app.terminate()
        }
    }

    func testJourneyBusyAndExternalRemovalNeverClaimConfirmedCleanEject() {
        for fixture in ["journeyEjectBusy", "journeyExternalRemoval"] {
            let app = launch(fixture)
            confirmJourneyDevice(app)
            XCTAssertTrue(app.staticTexts["Mounted Writable"].waitForExistence(timeout: 5))
            app.buttons["helper-operations.eject"].click()
            app.sheets.buttons["helper-operations.confirm-eject"].click()
            waitForFixtureText(app, identifier: "helper-operations.message", containing: fixture == "journeyEjectBusy" ? "busy" : "uncertain")
            XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
            XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("unmounted 0, worker exited 0, ejected 0"))
            if fixture == "journeyExternalRemoval" {
                XCTAssertTrue(app.staticTexts["Operation Outcome Unknown"].exists)
                app.buttons["helper-operations.reconcile"].click()
                XCTAssertTrue(app.staticTexts["Removed Externally"].waitForExistence(timeout: 5))
                XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("unmounted 0, worker exited 1, ejected 0"))
                XCTAssertFalse(app.buttons["helper-operations.eject"].isEnabled)
                XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
            } else {
                XCTAssertTrue(app.staticTexts["Mounted Writable"].exists)
            }
            app.terminate()
        }
    }

    func testJourneyCancellingEjectConfirmationSendsNoRequest() {
        let app = launch("journeyHappy")
        confirmJourneyDevice(app)
        XCTAssertTrue(app.staticTexts["Mounted Writable"].waitForExistence(timeout: 5))
        app.buttons["helper-operations.eject"].click()
        app.sheets.buttons["helper-operations.cancel-eject"].click()
        XCTAssertTrue(app.staticTexts["Mounted Writable"].exists)
        XCTAssertTrue(textValue(app.staticTexts["fixture.journey-recovery-requests"]).contains("eject requests 0"))
        XCTAssertTrue(textValue(app.staticTexts["fixture.journey-requests"]).contains("unmounted 0, worker exited 0, ejected 0"))
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testReadinessNativeAndFreshNTFSCopyHavePositiveSurfaceParityWithoutIO() {
        for (fixture, phrase) in [("readinessNative", "current writable native"), ("readinessFreshNTFS", "freshly formatted NTFS")] {
            let app = launch(fixture)
            assertCopyReadiness(app, enabled: true, containing: phrase)
            app.buttons["device.copy-to-volume"].click()
            XCTAssertTrue(app.buttons["transfer.copy"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["transfer.copy"].isEnabled)
            XCTAssertTrue(textValue(app.staticTexts["transfer.readiness"]).contains(phrase))
            app.scrollViews["transfer.screen"].scroll(byDeltaX: 0, deltaY: -400)
            app.buttons["transfer.copy"].click()
            XCTAssertTrue(app.staticTexts["Fixture preview: no files were opened or copied and no helper request was sent."].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["Copy complete"].exists)
            attachReadiness(app, name: fixture)
            app.terminate()
        }
    }

    func testReadinessRefusalsMatchDeviceCommandMenuBarAndTransfers() {
        for (fixture, phrase) in [
            ("readinessNTFSReadOnly", "read-only"), ("readinessLinuxRO", "read-only"),
            ("readinessProtected", "protected or ambiguous"), ("readinessStale", "no longer current"),
            ("readinessBusy", "paused"), ("readinessUnknown", "uncertain"),
            ("readinessExistingGated", "separate health, provider and transfer qualification")
        ] {
            XCTContext.runActivity(named: fixture) { _ in
                let app = launch(fixture)
                assertCopyReadiness(app, enabled: false, containing: phrase)
                let reason = textValue(app.staticTexts["device.copy-readiness"])
                if fixture == "readinessStale" {
                    XCTAssertTrue(app.staticTexts["Status unknown"].firstMatch.waitForExistence(timeout: 5))
                    XCTAssertTrue(app.staticTexts["device.mount-unknown"].waitForExistence(timeout: 5))
                    XCTAssertFalse(app.staticTexts["/Volumes/Fixture Readiness"].exists)
                    XCTAssertFalse(app.staticTexts["Writable mount observed"].exists)
                    XCTAssertFalse(app.staticTexts["Not mounted"].exists)
                }
                if fixture == "readinessNTFSReadOnly" {
                    XCTAssertTrue(reason.contains("copy readable files from it in Finder"))
                    XCTAssertTrue(reason.contains("Existing Volumes"))
                }
                app.typeKey("3", modifierFlags: .command)
                XCTAssertTrue(app.buttons["transfer.copy"].waitForExistence(timeout: 5))
                XCTAssertFalse(app.buttons["transfer.copy"].isEnabled)
                let unavailable = app.staticTexts["transfer.unavailable-reason"]
                let transferReason = unavailable.exists ? unavailable : app.staticTexts["transfer.readiness"]
                XCTAssertEqual(textValue(transferReason), reason)
                XCTAssertFalse(app.staticTexts["NTFS copying is not qualified."].exists)
                attachReadiness(app, name: fixture)
                app.terminate()
            }
        }
    }

    func testReadinessFreshCaptureHandsOffAfterBusyVerificationExactlyOnceWithoutIO() {
        let app = launch("readinessFreshHandoff")
        let copy = app.buttons["helper-operations.copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertTrue(copy.isEnabled)
        XCTAssertFalse(app.buttons["helper-operations.finder"].isEnabled)
        XCTAssertFalse(app.buttons["helper-operations.eject"].isEnabled)
        XCTAssertEqual(textValue(app.staticTexts["fixture.copy-deliveries"]), "Simulated source deliveries: 0")
        copy.click()
        let finish = app.buttons["fixture.finish-copy-verification"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        XCTAssertTrue(finish.isEnabled)
        XCTAssertEqual(textValue(app.staticTexts["fixture.copy-admission"]), "Verification owns admission")
        XCTAssertFalse(copy.isEnabled)
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["transfer.readiness"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["transfer.readiness"]).contains("paused"))
        XCTAssertFalse(app.buttons["transfer.copy"].isEnabled)
        app.buttons["sidebar.operations"].click()
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        finish.click()
        XCTAssertTrue(app.staticTexts["transfer.readiness"].waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(app.staticTexts["transfer.readiness"]).contains("freshly formatted NTFS"))
        XCTAssertTrue(textValue(app.popUpButtons["transfer.destination"]).contains("Verified Handoff Fixture"))
        XCTAssertEqual(textValue(app.staticTexts["fixture.copy-selection"]), "Selected verified helper destination")
        XCTAssertEqual(textValue(app.staticTexts["fixture.copy-admission"]), "Verification released admission")
        XCTAssertEqual(textValue(app.staticTexts["fixture.copy-deliveries"]), "Simulated source deliveries: 1")
        XCTAssertFalse(finish.isEnabled)
        XCTAssertTrue(app.staticTexts["handoff-source.txt"].exists)
        XCTAssertTrue(app.buttons["transfer.copy"].isEnabled)
        app.scrollViews["transfer.screen"].scroll(byDeltaX: 0, deltaY: -400)
        app.buttons["transfer.copy"].click()
        XCTAssertTrue(app.staticTexts["Fixture preview: no files were opened or copied and no helper request was sent."].waitForExistence(timeout: 5))
        XCTAssertEqual(textValue(app.staticTexts["fixture.copy-deliveries"]), "Simulated source deliveries: 1")
        XCTAssertFalse(app.dialogs.firstMatch.exists)
        attachReadiness(app, name: "actual verified fresh callback — one delivery, no I/O")
    }

    func testReadinessFreshCaptureRevocationAndCompetingAdmissionDeliverNoSources() {
        for action in ["fixture.revoke-copy-destination", "fixture.block-copy-destination"] {
            XCTContext.runActivity(named: action) { _ in
                let app = launch("readinessFreshHandoff")
                let copy = app.buttons["helper-operations.copy"]
                XCTAssertTrue(copy.waitForExistence(timeout: 5))
                copy.click()
                let finish = app.buttons["fixture.finish-copy-verification"]
                XCTAssertTrue(finish.waitForExistence(timeout: 5))
                XCTAssertTrue(finish.isEnabled)
                app.buttons[action].click()
                finish.click()
                let released = app.staticTexts["fixture.copy-admission"]
                XCTAssertTrue(released.waitForExistence(timeout: 5))
                let releasedPredicate = NSPredicate(format: "value == %@", "Verification released admission")
                expectation(for: releasedPredicate, evaluatedWith: released)
                waitForExpectations(timeout: 5)
                XCTAssertEqual(textValue(app.staticTexts["fixture.copy-deliveries"]), "Simulated source deliveries: 0")
                XCTAssertEqual(textValue(app.staticTexts["fixture.copy-selection"]), "No verified helper destination selected")
                XCTAssertFalse(app.staticTexts["transfer.readiness"].exists)
                XCTAssertFalse(finish.isEnabled)
                XCTAssertTrue(copy.exists)
                attachReadiness(app, name: "suspended handoff refused — \(action)")
                app.terminate()
            }
        }
    }

    func testReadinessFreshFixtureStopBeforeAndDuringVerificationFinishesWithoutDelivery() {
        for beforeRegistration in [true, false] {
            XCTContext.runActivity(named: beforeRegistration ? "stop before registration" : "stop while suspended") { _ in
                let app = launch("readinessFreshHandoff")
                let copy = app.buttons["helper-operations.copy"]
                XCTAssertTrue(copy.waitForExistence(timeout: 5))
                XCTAssertTrue(copy.isEnabled)
                if !beforeRegistration {
                    copy.click()
                    XCTAssertTrue(app.buttons["fixture.finish-copy-verification"].waitForExistence(timeout: 5))
                    XCTAssertTrue(app.buttons["fixture.finish-copy-verification"].isEnabled)
                }
                app.buttons[beforeRegistration ? "fixture.stop-before-verification" : "fixture.stop-pending-verification"].click()
                let observation = app.staticTexts["fixture.copy-observation"]
                expectation(for: NSPredicate(format: "value == %@", "Fixture observation stopped"), evaluatedWith: observation)
                waitForExpectations(timeout: 5)
                XCTAssertEqual(textValue(app.staticTexts["fixture.copy-admission"]), "Verification released admission")
                XCTAssertEqual(textValue(app.staticTexts["fixture.copy-deliveries"]), "Simulated source deliveries: 0")
                XCTAssertFalse(app.staticTexts["transfer.readiness"].exists)
                XCTAssertFalse(copy.isEnabled)
                XCTAssertFalse(app.buttons["fixture.finish-copy-verification"].isEnabled)
                attachReadiness(app, name: beforeRegistration ? "cancel before fake verifier registration" : "cancel suspended fake verifier")
                app.terminate()
            }
        }
    }

    func testReadinessIncompleteProtectionRefusesDiskChangesButNotCurrentNativeCopy() {
        let app = launch("readinessIncomplete")
        assertCopyReadiness(app, enabled: true, containing: "current writable native")
        XCTAssertFalse(app.buttons["device.review-format"].isEnabled)
        app.menuBars.menuBarItems["Drives"].click()
        XCTAssertFalse(app.menuItems["Review Format…"].isEnabled)
        XCTAssertFalse(app.menuItems["Mount Writable"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        attachReadiness(app, name: "incomplete protection preserves native copy admission")
    }

    func testReadinessMissingMismatchAndUnqualifiedProvidersExplainNextAction() {
        for (fixture, phrase) in [("readinessMissing", "helper is not installed"), ("readinessMismatch", "does not match"),
                                  ("readinessUnqualified", "No qualified existing-volume provider")] {
            let app = launch(fixture)
            assertCopyReadiness(app, enabled: false, containing: "No current verified NTFS")
            app.scrollViews["device.details"].scroll(byDeltaX: 0, deltaY: -350)
            app.buttons["device.check-existing-volumes"].click()
            XCTAssertTrue(app.staticTexts["mounts.capability-readiness"].waitForExistence(timeout: 5))
            let summary = textValue(app.staticTexts["mounts.capability-readiness"])
            if fixture == "readinessUnqualified" {
                XCTAssertTrue(summary.contains(phrase))
                XCTAssertFalse(app.buttons["mounts.mount.disk80s1"].isEnabled)
            } else {
                XCTAssertTrue(textValue(app.staticTexts["mounts.message"]).contains(phrase))
                XCTAssertTrue(summary.contains("Matching authenticated helper unavailable"))
            }
            app.buttons["sidebar.providers"].click()
            XCTAssertTrue(app.staticTexts["providers.existing-readiness"].waitForExistence(timeout: 5))
            XCTAssertEqual(textValue(app.staticTexts["providers.existing-readiness"]), summary)
            let access = app.staticTexts["providers.ntfs-access"]
            XCTAssertTrue(access.waitForExistence(timeout: 5))
            XCTAssertTrue(textValue(access).contains("free to use, including its NTFS features"))
            XCTAssertTrue(textValue(access).contains("without formatting"))
            let format = textValue(app.staticTexts["providers.format-readiness"])
            XCTAssertTrue(format.contains(fixture == "readinessUnqualified" ? "No qualified format provider" : "Matching authenticated helper unavailable"))
            attachReadiness(app, name: fixture)
            app.terminate()
        }
    }

    func testReadinessExistingMountProtectionAndLinuxReadOnlyStayRefused() {
        for (fixture, phrase) in [("readinessNTFSIncomplete", "protection checks are incomplete"),
                                  ("readinessNTFSProtected", "protection checks refuse"),
                                  ("readinessLinuxRO", "already mounted")] {
            let app = launch(fixture)
            app.activate()
            app.scrollViews["device.details"].scroll(byDeltaX: 0, deltaY: -350)
            app.buttons["device.check-existing-volumes"].click()
            let reason = app.staticTexts["mounts.target-readiness.disk80s1"]
            XCTAssertTrue(reason.waitForExistence(timeout: 5))
            XCTAssertTrue(textValue(reason).contains(phrase), textValue(reason))
            XCTAssertFalse(app.buttons["mounts.mount.disk80s1"].isEnabled)
            if fixture == "readinessLinuxRO" {
                XCTAssertTrue(app.staticTexts["Mounted read-only"].exists)
                XCTAssertFalse(app.buttons["mounts.copy"].exists)
            }
            attachReadiness(app, name: fixture)
            app.terminate()
        }
    }

    func testReadinessReplacedMountRevokesFreshDestinationAndOldTransferSelection() {
        let app = launch("readinessFreshNTFS")
        XCTAssertTrue(app.buttons["device.copy-to-volume"].waitForExistence(timeout: 10))
        app.activate()
        app.buttons["device.copy-to-volume"].click()
        XCTAssertTrue(app.buttons["transfer.copy"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["transfer.copy"].isEnabled)
        app.buttons["fixture.replace-mount"].click()
        assertCopyReadiness(app, enabled: false, containing: "No current verified NTFS")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.buttons["transfer.copy"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["transfer.copy"].isEnabled)
        XCTAssertTrue(textValue(app.staticTexts["transfer.readiness"]).contains("mount changed"))
        XCTAssertTrue(app.staticTexts["transfer.no-destinations"].exists)
        attachReadiness(app, name: "replacement revokes exact fresh helper destination")
    }

    func testOrdinaryFixtureReceiverRefusesBeforeAnyHelperConnection() {
        let app = launch("readinessNative")
        app.activate()
        app.buttons["fixture.selection-receiver"].click()
        XCTAssertTrue(app.staticTexts["Fixture preview: selected-device reception is disabled. No helper connection or request was made."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["helper-operations.prepare"].isEnabled)
        XCTAssertFalse(app.buttons["helper-operations.commit"].exists)
        attachReadiness(app, name: "ordinary fixture receiver no-XPC boundary")
    }

    func testEmptyCatalogExplainsNextStep() {
        let app = launch("empty")
        XCTAssertTrue(app.staticTexts["No External Devices"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Fixture preview · No real devices are shown"].exists)
    }

    func testMinimumFixtureWindowLayout() {
        checkFixtureLayout(width: 880, height: 600)
    }

    func testStandardFixtureWindowLayout() {
        checkFixtureLayout(width: 1100, height: 740)
    }

    /// Check the window and control widths. Vertical scrolling is intentional.
    /// Review the window-only attachments for truncation and toolbar overlap.
    private func checkFixtureLayout(width: Int, height: Int) {
        let size = "\(width)x\(height)"
        let app = launch("empty", windowSize: size)
        let window = app.windows.firstMatch
        @MainActor func check(_ element: XCUIElement, area: String) {
            XCTAssertTrue(element.waitForExistence(timeout: 10), area)
            let bounds = window.frame
            let control = element.frame
            XCTAssertEqual(bounds.width, CGFloat(width), accuracy: 3, area)
            // The accessible NSWindow frame can include the title bar and unified toolbar.
            XCTAssertGreaterThanOrEqual(bounds.height, CGFloat(height) - 2, area)
            XCTAssertLessThanOrEqual(bounds.height, CGFloat(height) + 100, area)
            XCTAssertGreaterThan(control.width, 0, area)
            XCTAssertGreaterThan(control.height, 0, area)
            XCTAssertGreaterThanOrEqual(control.minX, bounds.minX - 1, area)
            XCTAssertLessThanOrEqual(control.maxX, bounds.maxX + 1, area)
            let screenshot = XCTAttachment(screenshot: window.screenshot())
            screenshot.name = "Fixture \(size) — \(area)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        check(app.staticTexts["No External Devices"], area: "Devices")
        app.typeKey("6", modifierFlags: .command)
        check(app.buttons["drive-health.inspect"], area: "Drive Health")
        XCTAssertFalse(app.buttons["drive-health.inspect"].isEnabled)
        app.typeKey("7", modifierFlags: .command)
        check(app.buttons["Run Backup"], area: "Backups")
        XCTAssertFalse(app.buttons["Run Backup"].isEnabled)
        XCTAssertTrue(app.buttons["backups.choose-sources"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["backups.choose-sources"].isEnabled)
        app.typeKey("8", modifierFlags: .command)
        check(app.buttons["Choose Folders…"], area: "Storage Analysis")
        app.typeKey("r", modifierFlags: [.command, .shift])
        check(app.buttons["recovery.choose-image"], area: "Recovery")
        XCTAssertTrue(app.buttons["recovery.start"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["recovery.start"].isEnabled)
        app.typeKey("b", modifierFlags: [.command, .shift])
        check(app.buttons["boot-media.inspect"], area: "Bootable USB")
        XCTAssertTrue(app.buttons["boot-media.choose-image"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["boot-media.choose-image"].isEnabled)
        XCTAssertTrue(app.buttons["boot-media.prepare"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["boot-media.prepare"].isEnabled)
        XCTAssertFalse(app.buttons["boot-media.commit"].exists)
    }

    func testToolMenusNavigateWithoutContactingDevicesInFixtureMode() {
        let app = launch("empty")
        app.typeKey("6", modifierFlags: .command)
        XCTAssertTrue(app.buttons["drive-health.inspect"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["drive-health.inspect"].isEnabled)
        XCTAssertTrue(app.staticTexts["Fixture preview: drive inspection does not contact the helper."].exists)
        app.typeKey("7", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Run Backup"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Run Backup"].isEnabled)
        app.typeKey("8", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Choose Folders…"].waitForExistence(timeout: 5))
    }

    func testNativeDriveCommandsRespectMissingSelection() {
        let app = launch("empty")
        app.menuBars.menuBarItems["Drives"].click()
        XCTAssertFalse(app.menuItems["Eject Device…"].isEnabled)
        XCTAssertFalse(app.menuItems["Review Format…"].isEnabled)
        XCTAssertFalse(app.menuItems["Mount Writable"].isEnabled)
        XCTAssertFalse(app.menuItems["Open Selected Volume in Finder"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testBitLockerAndDriveRulesRemainUnavailableWithoutHelperTargets() {
        let app = launch("empty")
        app.typeKey("9", modifierFlags: .command)
        XCTAssertTrue(app.buttons["bitlocker.unlock"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["bitlocker.unlock"].isEnabled)
        XCTAssertFalse(app.secureTextFields["bitlocker.credential"].isEnabled)
        XCTAssertTrue(app.staticTexts["Fixture preview: BitLocker unlocking does not contact the helper."].exists)
        app.buttons["sidebar.drive-rules"].click()
        XCTAssertTrue(app.buttons["driveRules.save"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["driveRules.save"].isEnabled)
        XCTAssertTrue(app.staticTexts["No drive rules saved."].exists)
    }

    func testRecoveryFixtureShowsReadOnlyImageScopeWithoutStartingAWorker() {
        let app = launch("empty")
        app.typeKey("r", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["recovery.start"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["recovery.start"].isEnabled)
        XCTAssertFalse(app.buttons["recovery.choose-destination"].isEnabled)
        XCTAssertTrue(app.staticTexts["Fixture preview: recovery does not read images or start a provider."].exists)
        XCTAssertTrue(app.staticTexts["The built-in scanner is unavailable in this session."].exists)
        XCTAssertFalse(app.buttons["recovery.open-results"].exists)
        XCTAssertFalse(app.buttons["recovery.quicklook-button"].exists)
        XCTAssertFalse(app.buttons["recovery.partition-repair"].exists)
    }

    func testBootMediaFixtureRequiresQualifiedToolsAndFreshEraseReview() {
        let app = launch("empty")
        app.typeKey("b", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["boot-media.inspect"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["boot-media.inspect"].isEnabled)
        XCTAssertFalse(app.buttons["boot-media.prepare"].isEnabled)
        XCTAssertFalse(app.buttons["boot-media.commit"].exists)
        XCTAssertFalse(app.textFields["boot-media.confirmation"].exists)
        XCTAssertTrue(app.staticTexts["Qualified image preparation tools unavailable"].exists)
        XCTAssertTrue(app.staticTexts["USB writer unavailable"].exists)
        XCTAssertTrue(app.staticTexts["Fixture preview: installer images are not read and no USB write is sent."].exists)
        app.typeKey("r", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["recovery.start"].waitForExistence(timeout: 5))
    }

    func testFinderSelectionShowsWholeDriveScopeWithoutStartingAnErase() {
        let app = launch("helperFinderSelection")
        XCTAssertTrue(app.staticTexts["Selected in Finder: Selected Volume"].waitForExistence(timeout: 10))
        let scopeWarning = app.staticTexts["finder-format.whole-drive-warning"]
        XCTAssertTrue(scopeWarning.exists)
        XCTAssertTrue((scopeWarning.value as? String ?? scopeWarning.label).contains("entire drive and every volume on it"))
        XCTAssertTrue(app.buttons["helper-operations.prepare"].exists)
        XCTAssertFalse(app.buttons["helper-operations.prepare"].isEnabled)
        XCTAssertFalse(app.buttons["helper-operations.commit"].exists)
    }

    func testInitialDiscoveryRemainsLoadingInWindowAndMenuBar() {
        let app = launch("discovering")
        XCTAssertTrue(app.staticTexts["Discovering devices…"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["No External Devices"].exists)
        openMenuBar(app)
        let panel = app.descendants(matching: .any).matching(identifier: "menubar.panel").firstMatch
        XCTAssertTrue(panel.staticTexts["Discovering devices…"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["No external devices"].exists)
    }

    private func openMenuBar(_ app: XCUIApplication) {
        let panel = app.descendants(matching: .any).matching(identifier: "menubar.panel").firstMatch
        if !panel.exists {
            let item = app.descendants(matching: .statusItem)["menubar.status-item"]
            XCTAssertTrue(item.waitForExistence(timeout: 10))
            item.click()
        }
        XCTAssertTrue(panel.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["menubar.open-app"].waitForExistence(timeout: 15))
    }

    func testMenuBarOpensDeviceInExistingWindowAndKeepsFixtureActionsDisabled() {
        let app = launch("multiple")
        openMenuBar(app)
        XCTAssertFalse(app.buttons["menubar.finder.fixture-volume-1"].isEnabled)
        XCTAssertFalse(app.buttons["menubar.eject.fixture-attachment-1-generation-1"].isEnabled)
        let panel = app.descendants(matching: .any).matching(identifier: "menubar.panel").firstMatch
        let screenshot = XCTAttachment(screenshot: panel.screenshot())
        screenshot.name = "TernDrive menu bar — fixture volumes"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["menubar.device.fixture-attachment-2-generation-1"].click()
        XCTAssertTrue(app.staticTexts["Fixture B"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.matching(identifier: "TernDrive").count, 1)
    }

    func testMenuBarRemainsAfterClosingMainWindowAndCanReopenIt() {
        let app = launch("empty")
        XCTAssertTrue(app.staticTexts["No External Devices"].waitForExistence(timeout: 10))
        app.typeKey("w", modifierFlags: .command)
        openMenuBar(app)
        app.typeKey("o", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["No External Devices"].waitForExistence(timeout: 5))
    }

    func testEscapeDismissesMenuBarPanel() {
        let app = launch("empty")
        openMenuBar(app)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["menubar.open-app"].waitForNonExistence(timeout: 5))
    }

    func testMenuBarReportsUncertainOperationWithoutEnablingDiskActions() {
        let app = launch("helperIntentLost")
        openMenuBar(app)
        XCTAssertFalse(app.buttons["menubar.helper-copy"].isEnabled)
        XCTAssertFalse(app.buttons["menubar.helper-finder"].isEnabled)
        XCTAssertFalse(app.buttons["menubar.helper-eject"].isEnabled)
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
        app.buttons["menubar.operation-details"].click()
        XCTAssertTrue(app.staticTexts["Operation Outcome Unknown"].waitForExistence(timeout: 5))
    }

    func testMenuBarSettingsExplainsAutomaticMountScope() {
        let app = launch("empty")
        openMenuBar(app)
        app.buttons["menubar.settings"].click()
        XCTAssertTrue(app.switches["settings.mount-after-format"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Managed by macOS"].exists)
        XCTAssertTrue(app.staticTexts["Automatic mounting · Helper unavailable"].exists)
    }

    func testExistingLinuxFixtureStaysReadOnlyWithoutCopyActions() {
        let app = launch("existingMountReadOnly")
        XCTAssertTrue(app.staticTexts["Mounted read-only"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Copy Files…"].exists)
        XCTAssertFalse(app.buttons["mounts.finder"].isEnabled)
        XCTAssertFalse(app.buttons["mounts.eject"].isEnabled)
        XCTAssertTrue(app.staticTexts["Automatic mounting · On for new attachments"].exists)
        XCTAssertFalse(app.staticTexts["Mounted writable"].exists)
        let reason = textValue(app.staticTexts["mounts.receipt-copy-readiness"])
        openMenuBar(app)
        XCTAssertEqual(textValue(app.staticTexts["menubar.mount-copy-readiness"]), reason)
    }

    func testExistingNTFSFixtureExplainsSeparateCopyQualification() {
        let app = launch("existingMountWritable")
        XCTAssertTrue(app.staticTexts["Mounted writable"].waitForExistence(timeout: 10))
        let reason = textValue(app.staticTexts["mounts.receipt-copy-readiness"])
        XCTAssertTrue(reason.contains("separate transfer qualification"))
        XCTAssertFalse(app.buttons["mounts.copy"].exists)
        openMenuBar(app)
        XCTAssertEqual(textValue(app.staticTexts["menubar.mount-copy-readiness"]), reason)
    }

    func testExistingMountLostReplyShowsUncertaintyWithoutRetry() {
        let app = launch("existingMountUncertain")
        XCTAssertTrue(app.staticTexts["Request outcome unknown — reconcile before retrying"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["mounts.finder"].isEnabled)
        XCTAssertFalse(app.buttons["mounts.unmount"].isEnabled)
        XCTAssertFalse(app.buttons["mounts.eject"].isEnabled)
        XCTAssertFalse(app.buttons["Mount Writable…"].exists)
    }

    func testExistingMountUnavailableHelperDoesNotPromiseReadiness() {
        let app = launch("existingMountUnavailable")
        XCTAssertTrue(app.staticTexts["Automatic mounting · Helper unavailable"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Connect to the matching signed helper to inspect mount capabilities."].exists)
        XCTAssertFalse(app.buttons["Mount Writable…"].exists)
        XCTAssertFalse(app.buttons["Mount Read-Only…"].exists)
    }

    func testChangingReviewedAutoMountChoiceRequiresNewConfirmation() {
        let app = launch("helperInteractiveReview")
        let name = app.textFields["helper-operations.confirm-name"]
        let commit = app.buttons["helper-operations.commit"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.click()
        name.typeText("Fixture USB Drive")
        XCTAssertTrue(commit.isEnabled)
        let choice = app.checkBoxes["helper-operations.auto-mount"]
        XCTAssertTrue(choice.exists)
        choice.click()
        XCTAssertFalse(commit.isEnabled)
    }

    func testSidebarOpensDiskOperationsWithoutSelectingADevice() {
        let app = launch("multiple")
        let operations = app.buttons["sidebar.operations"]
        XCTAssertTrue(operations.waitForExistence(timeout: 10))
        operations.click()
        XCTAssertTrue(app.buttons["helper-operations.prepare"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["helper-operations.prepare"].isEnabled)
    }

    func testSelectionAToBUsesFreshHelperTargetAndRequiresNewConfirmation() {
        let app = launch("selectionHappy")
        selectPolishDrive(app, locator: "disk90")
        app.buttons["device.review-format"].click()
        XCTAssertTrue(app.staticTexts["disk90"].waitForExistence(timeout: 5))
        app.buttons["helper-operations.prepare"].click()
        let confirmation = app.textFields["helper-operations.confirm-name"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        app.activate()
        confirmation.click()
        confirmation.typeText("Portable SSD")
        XCTAssertTrue(app.buttons["helper-operations.commit"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        selectPolishDrive(app, locator: "disk91")
        app.typeKey("f", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.staticTexts["disk91"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["disk90"].exists)
        XCTAssertFalse(app.buttons["helper-operations.commit"].exists)
        app.buttons["helper-operations.prepare"].click()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertEqual(confirmation.value as? String, "")
        XCTAssertFalse(app.buttons["helper-operations.commit"].isEnabled)
        XCTAssertTrue(app.staticTexts["disk91"].exists)
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "P0-SELECT — B helper plan requires explicit confirmation"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.activate()
        confirmation.click()
        confirmation.typeText("Portable SSD")
        XCTAssertTrue(app.buttons["helper-operations.commit"].isEnabled)
        app.buttons["helper-operations.commit"].click()
        XCTAssertTrue(app.staticTexts["Fixture confirmation completed. No disk request was sent."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Formatted and Verified"].exists)
    }

    func testSelectionRefusalsClearPreviousTarget() {
        for fixture in ["selectionReplaced", "selectionStale", "selectionProtectedHelper", "selectionAmbiguous"] {
            let app = launch(fixture)
            selectPolishDrive(app, locator: "disk91")
            app.buttons["device.review-format"].click()
            XCTAssertTrue(app.staticTexts["helper-operations.message"].waitForExistence(timeout: 5), fixture)
            XCTAssertFalse(app.staticTexts["helper-operations.locator"].exists, fixture)
            XCTAssertFalse(app.buttons["helper-operations.prepare"].isEnabled, fixture)
            XCTAssertFalse(app.buttons["helper-operations.commit"].exists, fixture)
            app.terminate()
        }
    }

    func testSelectionUnavailableHelperClearsPreviousTarget() {
        let app = launch("selectionUnavailable")
        selectPolishDrive(app, locator: "disk91")
        app.buttons["device.review-format"].click()
        XCTAssertTrue(app.staticTexts["helper-operations.message"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["helper-operations.locator"].exists)
        XCTAssertFalse(app.buttons["helper-operations.prepare"].isEnabled)
        XCTAssertFalse(app.buttons["helper-operations.commit"].exists)
    }

    func testSelectionBusyCopyDrainAndUnresolvedGuardMatchesCommand() {
        for fixture in ["selectionBusy", "selectionCopyDraining", "selectionUnresolved"] {
            let app = launch(fixture)
            selectPolishDrive(app, locator: "disk91")
            XCTAssertFalse(app.buttons["device.review-format"].isEnabled, fixture)
            assertPolishReviewCommandDisabled(app)
            app.typeKey("4", modifierFlags: .command)
            if fixture == "selectionUnresolved" {
                XCTAssertFalse(app.buttons["helper-operations.prepare"].exists)
            } else {
                XCTAssertTrue(app.buttons["helper-operations.prepare"].waitForExistence(timeout: 5))
                XCTAssertFalse(app.buttons["helper-operations.prepare"].isEnabled, fixture)
            }
            XCTAssertFalse(app.staticTexts["helper-operations.locator"].exists, fixture)
            app.terminate()
        }
    }

    func testSelectionProtectedSidebarGuardMatchesCommand() {
        let app = launch("selectionProtectedSidebar")
        selectPolishDrive(app, locator: "disk91")
        XCTAssertFalse(app.buttons["device.review-format"].isEnabled)
        assertPolishReviewCommandDisabled(app)
        app.typeKey("4", modifierFlags: .command)
        XCTAssertFalse(app.buttons["helper-operations.prepare"].isEnabled)
        XCTAssertFalse(app.staticTexts["helper-operations.locator"].exists)
    }

    func testSelectionLateCatalogCannotRestorePreviousTarget() {
        let app = launch("selectionDelayed")
        selectPolishDrive(app, locator: "disk90")
        app.buttons["device.review-format"].click()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "helper-operations.progress")
            .firstMatch.waitForExistence(timeout: 3))
        selectPolishDrive(app, locator: "disk91")
        XCTAssertTrue(app.buttons["device.review-format"].waitForExistence(timeout: 5))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"),
            object: app.buttons["device.review-format"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        app.typeKey("4", modifierFlags: .command)
        XCTAssertFalse(app.staticTexts["helper-operations.locator"].exists)
        XCTAssertFalse(app.buttons["helper-operations.prepare"].isEnabled)
        selectPolishDrive(app, locator: "disk91")
        app.buttons["device.review-format"].click()
        XCTAssertTrue(app.staticTexts["disk91"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["helper-operations.prepare"].isEnabled)
    }

    private func selectPolishDrive(_ app: XCUIApplication, locator: String) {
        app.activate()
        let device = app.buttons["Portable SSD, \(locator)"]
        XCTAssertTrue(device.waitForExistence(timeout: 5))
        device.click()
        XCTAssertTrue(app.buttons["device.review-format"].waitForExistence(timeout: 5))
    }

    private func assertPolishReviewCommandDisabled(_ app: XCUIApplication) {
        app.menuBars.menuBarItems["Drives"].click()
        XCTAssertFalse(app.menuItems["Review Format…"].isEnabled)
        app.typeKey(.escape, modifierFlags: [])
    }

    func testVerifiedFormatDoesNotClaimWritableMountOrSafeRemoval() {
        let app = launch("helperFormatted")
        XCTAssertTrue(app.staticTexts["Formatted and Verified"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Mounted Writable"].exists)
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
        XCTAssertFalse(app.buttons["helper-operations.finder"].isEnabled)
        XCTAssertFalse(app.buttons["helper-operations.eject"].isEnabled)
    }

    func testMountedFixtureShowsObservedPathWithoutSafeRemoval() {
        let app = launch("helperMounted")
        XCTAssertTrue(app.staticTexts["Mounted Writable"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["/Volumes/Fixture Media"].exists)
        XCTAssertFalse(app.buttons["helper-operations.copy"].isEnabled)
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testLostCommitReplyCannotPrepareAnotherErase() {
        let app = launch("helperIntentLost")
        XCTAssertTrue(app.staticTexts["Operation Outcome Unknown"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["helper-operations.prepare"].exists)
        XCTAssertFalse(app.buttons["helper-operations.mount"].isEnabled)
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testConfirmedPreAdmissionRefusalAllowsFreshReviewWithoutReplay() {
        let app = launch("helperCommitRefused")
        XCTAssertTrue(app.staticTexts["Erase Request Refused"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["helper-operations.prepare"].exists)
        XCTAssertFalse(app.staticTexts["Operation Outcome Unknown"].exists)
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testHistoricalEjectDoesNotClaimCurrentSafeRemoval() {
        let app = launch("helperHistoricalEject")
        XCTAssertTrue(app.staticTexts["Previously Ejected"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
        XCTAssertFalse(app.buttons["helper-operations.eject"].isEnabled)
    }

    func testExpiredPlanCannotCommitEvenWithMatchingHardwareName() {
        let app = launch("helperExpiredReview")
        let commit = app.buttons["helper-operations.commit"]
        XCTAssertTrue(commit.waitForExistence(timeout: 10))
        XCTAssertFalse(commit.isEnabled)
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testHardwareConfirmationRequiresExactNameAndFixtureCommitSendsNoRequest() {
        let app = launch("helperInteractiveReview")
        let name = app.textFields["helper-operations.confirm-name"]
        let commit = app.buttons["helper-operations.commit"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertFalse(commit.isEnabled)
        name.click()
        name.typeText("Fixture USB")
        XCTAssertFalse(commit.isEnabled)
        name.typeText(" Drive")
        XCTAssertTrue(commit.isEnabled)
        commit.click()
        XCTAssertTrue(app.staticTexts["Fixture confirmation completed. No disk request was sent."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Formatted and Verified"].exists)
    }

    func testReviewExpiresWhileOpenAndCannotBeSubmitted() {
        let app = launch("helperExpiringReview")
        let commit = app.buttons["helper-operations.commit"]
        XCTAssertTrue(commit.waitForExistence(timeout: 15))
        XCTAssertTrue(commit.isEnabled)
        XCTAssertTrue(app.staticTexts["This plan expired. Refresh the device list and review a new plan before erasing."].waitForExistence(timeout: 35))
        XCTAssertFalse(commit.exists)
    }

    func testDeviceChangeDismissesReviewedPlan() {
        let app = launch("helperInteractiveReview")
        let change = app.buttons["helper-operations.simulate-change"]
        XCTAssertTrue(change.waitForExistence(timeout: 10))
        change.click()
        XCTAssertTrue(app.staticTexts["Device information changed. Request a new plan and review the affected contents again."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["helper-operations.commit"].exists)
    }

    func testEscapeDismissesFormatReview() {
        let app = launch("helperInteractiveReview")
        XCTAssertTrue(app.buttons["helper-operations.commit"].waitForExistence(timeout: 10))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["helper-operations.prepare"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["helper-operations.commit"].exists)
    }

    func testLostCommitReplyRecoversJournaledOperationWithoutAnotherErase() {
        let app = launch("helperLookupFound")
        XCTAssertTrue(app.staticTexts["Operation Outcome Unknown"].waitForExistence(timeout: 10))
        app.buttons["helper-operations.refresh-status"].click()
        XCTAssertTrue(app.staticTexts["Formatted and Verified"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["helper-operations.prepare"].exists)
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testCommitLookupUnknownContinuesToBlockErase() {
        let app = launch("helperLookupUnknown")
        let refresh = app.buttons["helper-operations.refresh-status"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 10))
        refresh.click()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value == %@", "The helper could not establish the outcome of the original erase request. Its saved intent remains unresolved; do not erase again.")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Operation Outcome Unknown"].exists)
        XCTAssertFalse(app.buttons["helper-operations.prepare"].exists)
    }

    func testCommitLookupInFlightContinuesToBlockErase() {
        let app = launch("helperLookupInFlight")
        let refresh = app.buttons["helper-operations.refresh-status"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 10))
        refresh.click()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value == %@", "The helper is still admitting the original erase request. Refresh status again; no duplicate request will be sent.")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["helper-operations.prepare"].exists)
    }

    func testCommitLookupConfirmedRefusalAllowsNewReview() {
        let app = launch("helperLookupRefused")
        let refresh = app.buttons["helper-operations.refresh-status"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 10))
        refresh.click()
        XCTAssertTrue(app.staticTexts["Erase Request Refused"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["helper-operations.prepare"].exists)
        XCTAssertFalse(app.staticTexts["Operation Outcome Unknown"].exists)
    }

    private func reachActivityElement(_ element: XCUIElement, in app: XCUIApplication,
                                      requiresHitTesting: Bool = false) {
        let activityScrollView = app.scrollViews["activity.screen"]
        XCTAssertTrue(activityScrollView.waitForExistence(timeout: 10))
        for _ in 0..<24 {
            // Activity rows are lazy. A link below the current viewport may not
            // have an accessibility frame yet, so advance until it is materialized.
            guard element.exists else {
                activityScrollView.scroll(byDeltaX: 0, deltaY: -300)
                continue
            }
            var visibleBounds = activityScrollView.frame.insetBy(dx: 4, dy: 24)
            visibleBounds.size.height = max(0, visibleBounds.size.height - 48)
            let elementFrame = element.frame
            let frameIsVisible = visibleBounds.contains(elementFrame)
            if frameIsVisible && (!requiresHitTesting || element.isHittable) {
                return
            }
            let isAboveViewport = elementFrame.maxY <= visibleBounds.minY
            activityScrollView.scroll(byDeltaX: 0, deltaY: isAboveViewport ? 300 : -300)
        }
        XCTAssertTrue(element.exists, "Expected Activity element to exist: \(element.identifier)")
        XCTAssertTrue(visibleBoundsForActivity(activityScrollView).contains(element.frame),
                      "Expected Activity element to become visible: \(element.identifier)")
        if requiresHitTesting {
            XCTAssertTrue(element.isHittable, "Expected Activity element to become hittable: \(element.identifier)")
        }
    }

    private func visibleBoundsForActivity(_ scrollView: XCUIElement) -> CGRect {
        var bounds = scrollView.frame.insetBy(dx: 4, dy: 24)
        bounds.size.height = max(0, bounds.size.height - 48)
        return bounds
    }

    private func waitForAnalysisSuspension(_ app: XCUIApplication) {
        let finish = app.buttons["fixture.analysis-finish"]
        expectation(for: NSPredicate(format: "enabled == YES"), evaluatedWith: finish)
        waitForExpectations(timeout: 5)
    }

    func testAnalysisNavigationRetainsSessionOwnerAndRunWithoutIO() {
        let app = launch("analysisNavigation")
        let start = app.buttons["storageAnalysis.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["storageAnalysis.choose"].isEnabled)
        start.click()
        waitForAnalysisSuspension(app)
        XCTAssertTrue(app.staticTexts["storageAnalysis.current-run"].waitForExistence(timeout: 5))
        let run = textValue(app.staticTexts["storageAnalysis.current-run"])
        XCTAssertTrue(app.staticTexts["fixture.analysis-suspended"].waitForExistence(timeout: 5))
        app.buttons["sidebar.activity"].click()
        app.buttons["sidebar.storage-analysis"].click()
        XCTAssertEqual(textValue(app.staticTexts["storageAnalysis.current-run"]), run)
        XCTAssertFalse(start.isEnabled)
        app.buttons["fixture.analysis-repeat"].click()
        XCTAssertTrue(textValue(app.staticTexts["fixture.analysis-starts"]).contains("starts: 1."))
        XCTAssertEqual(app.dialogs.count, 0)
        app.buttons["storageAnalysis.cancel"].click()
        app.buttons["fixture.analysis-finish"].click()
        XCTAssertTrue(app.staticTexts["storageAnalysis.error"].waitForExistence(timeout: 5))
    }

    func testAnalysisCancellationWaitsAndDoesNotClaimCompleteReportWithoutIO() {
        let app = launch("analysisCancellation")
        app.buttons["storageAnalysis.start"].click()
        waitForAnalysisSuspension(app)
        let finish = app.buttons["fixture.analysis-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        XCTAssertTrue(finish.isEnabled)
        app.buttons["storageAnalysis.cancel"].click()
        XCTAssertFalse(app.buttons["storageAnalysis.start"].isEnabled)
        XCTAssertFalse(app.buttons["storageAnalysis.cancel"].isEnabled)
        XCTAssertFalse(app.staticTexts["Scan complete"].exists)
        finish.click()
        let error = app.staticTexts["storageAnalysis.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(error).contains("No complete scan"))
        XCTAssertTrue(app.buttons["storageAnalysis.start"].isEnabled)
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testAnalysisQuitDrainsOwnerBeforeHistoryAndRefusesRestartWithoutIO() {
        let app = launch("analysisQuit")
        app.buttons["storageAnalysis.start"].click()
        waitForAnalysisSuspension(app)
        let finish = app.buttons["fixture.analysis-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        XCTAssertTrue(finish.isEnabled)
        app.buttons["fixture.analysis-quit"].click()
        XCTAssertFalse(app.buttons["storageAnalysis.start"].isEnabled)
        XCTAssertTrue(textValue(app.staticTexts["fixture.analysis-quit-result"]).contains("not finished"))
        finish.click()
        let drained = app.staticTexts["fixture.analysis-quit-result"]
        let predicate = NSPredicate(format: "label CONTAINS %@", "drained before history flush")
        expectation(for: predicate, evaluatedWith: drained)
        waitForExpectations(timeout: 10)
        app.buttons["fixture.analysis-repeat"].click()
        XCTAssertTrue(textValue(app.staticTexts["fixture.analysis-starts"]).contains("starts: 1."))
        XCTAssertFalse(app.buttons["storageAnalysis.start"].isEnabled)
        XCTAssertEqual(app.dialogs.count, 0)
    }

    func testAnalysisHistoricalFocusCannotBecomeCurrentSessionReport() {
        let app = launch("activityFamilies")
        let link = app.buttons["activity.open-analysis"]
        reachActivityElement(link, in: app, requiresHitTesting: true)
        link.click()
        XCTAssertTrue(app.staticTexts["storageAnalysis.historical-focus"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["storageAnalysis.current-run"].exists)
        XCTAssertFalse(app.buttons["storageAnalysis.start"].isEnabled)
        XCTAssertFalse(app.buttons["storageAnalysis.choose"].isEnabled)
        XCTAssertFalse(app.staticTexts["Scan complete"].exists)
        XCTAssertEqual(app.dialogs.count, 0)
    }

    func testActivityEightFamiliesDeduplicateAndReopenHistorical() {
        let app = launch("activityFamilies")
        XCTAssertTrue(app.buttons["activity.reopen"].waitForExistence(timeout: 10))
        app.buttons["activity.reopen"].click()
        // Activity displays newest summaries first; navigate in visible order so the scroll helper only advances.
        for family in ["analysis", "recovery", "backup", "copy", "bitlocker", "boot", "existingMount", "format"] {
            let observation = app.descendants(matching: .any)
                .matching(identifier: "activity.observation-\(family)").firstMatch
            reachActivityElement(observation, in: app)
            XCTAssertTrue(textValue(observation).contains("Historical summary"))
            XCTAssertEqual(app.buttons.matching(identifier: "activity.open-\(family)").count, 1)
        }
        let count = activityElement("activity.loaded-count", in: app)
        reachActivityElement(count, in: app)
        XCTAssertTrue(textValue(count).hasPrefix("8 summaries"))
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testActivityLinksEightOwningSurfacesWithExactRecordAndNoExecution() {
        let owners: [(family: String, title: String, recordIndex: Int)] = [
            ("analysis", "Storage Analysis", 7), ("recovery", "Recover Files", 6),
            ("backup", "Backups", 5), ("copy", "Transfers", 4),
            ("bitlocker", "Unlock BitLocker", 3), ("boot", "Bootable USB", 2),
            ("existingMount", "Existing Volumes", 1), ("format", "Disk Operations", 0)
        ]
        let app = launch("activityFamilies")
        for (ownerIndex, owner) in owners.enumerated() {
            if ownerIndex > 0 {
                app.buttons["sidebar.activity"].click()
                XCTAssertTrue(app.scrollViews["activity.screen"].waitForExistence(timeout: 5))
            }
            let family = owner.family
            let link = app.buttons["activity.open-\(family)"]
            reachActivityElement(link, in: app, requiresHitTesting: true)
            link.click()
            if family == "recovery" {
                let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
                screenshot.name = "Activity recovery owner route fixture"
                screenshot.lifetime = .keepAlways
                add(screenshot)
            }
            let focusIdentifier: String
            switch family {
            case "copy": focusIdentifier = "copy-history.focus-id"
            case "backup": focusIdentifier = "backup-history.focus-id"
            case "recovery": focusIdentifier = "recovery-history.focus-id"
            default: focusIdentifier = "activity.owner-focus"
            }
            let focus = activityElement(focusIdentifier, in: app)
            let ownerScrollIdentifier: String?
            switch family {
            case "copy": ownerScrollIdentifier = "transfer.screen"
            case "backup": ownerScrollIdentifier = "backups.view"
            case "recovery": ownerScrollIdentifier = "recovery.view"
            default: ownerScrollIdentifier = nil
            }
            if let ownerScrollIdentifier {
                let ownerScroll = app.scrollViews[ownerScrollIdentifier]
                XCTAssertTrue(ownerScroll.waitForExistence(timeout: 5))
                for _ in 0..<12 where !focus.exists || !focus.isHittable {
                    ownerScroll.scroll(byDeltaX: 0, deltaY: -300)
                }
            }
            XCTAssertTrue(focus.waitForExistence(timeout: 5))
            let expectedID = String(format: "00000000-0000-0000-0001-%012d", owner.recordIndex)
            if family == "copy" || family == "backup" || family == "recovery" {
                XCTAssertEqual(textValue(focus), UUID(uuidString: expectedID)?.uuidString)
            } else {
                XCTAssertTrue(textValue(focus).contains(owner.title))
                XCTAssertTrue(textValue(activityElement("activity.owner-record-id", in: app)).contains(expectedID))
            }
            assertButtonAbsentOrDisabled("helper-operations.prepare", in: app)
            assertButtonAbsentOrDisabled("boot-media.commit", in: app)
            assertButtonAbsentOrDisabled("bitlocker.unlock", in: app)
            assertButtonAbsentOrDisabled("transfer.copy", in: app)
            assertButtonAbsentOrDisabled("recovery.start", in: app)
            XCTAssertEqual(app.sheets.count, 0)
        }
        app.terminate()
    }

    func testActivityReadableCopyExplainsAttemptedAndRetainedVerifiedBytes() {
        let app = launch("activityReadableCopy", locale: "en_US")
        let attempts = activityElement("activity.metric-title-attemptedBytes", in: app)
        reachActivityElement(attempts, in: app)
        XCTAssertTrue(textValue(attempts).contains("Bytes written during copy attempts"))
        let meaning = activityElement("activity.metric-meaning-attemptedBytes", in: app)
        reachActivityElement(meaning, in: app)
        XCTAssertTrue(textValue(meaning).contains("unpublished partial or failed attempts"))
        let scope = activityElement("activity.copy-scope", in: app)
        reachActivityElement(scope, in: app)
        XCTAssertTrue(textValue(scope).contains("1 of 300"))
        XCTAssertTrue(textValue(scope).contains("not the whole job"))
        XCTAssertTrue(textValue(scope).contains("does not verify metadata"))
        let verified = activityElement("activity.metric-value-verifiedBytesInRetainedItems", in: app)
        reachActivityElement(verified, in: app)
        XCTAssertTrue(textValue(verified).contains("exact recorded bytes: 512"))
        let timing = activityElement("activity.time-title-source", in: app)
        reachActivityElement(timing, in: app)
        XCTAssertTrue(textValue(timing).contains("App request recorded"))
        XCTAssertFalse(app.buttons["activity.save-export"].isEnabled)
        XCTAssertEqual(app.dialogs.count, 0)
    }

    func testActivityReadablePublicationUncertaintyKeepsUnknownTimingAndCleanup() {
        let app = launch("activityReadableUnknown", locale: "en_US")
        let source = activityElement("activity.source-time-unknown", in: app)
        reachActivityElement(source, in: app)
        XCTAssertTrue(textValue(source).contains("not an inferred start"))
        XCTAssertTrue(activityElement("activity.result-time-unknown", in: app).exists)
        let resource = activityElement("activity.resources-title", in: app)
        reachActivityElement(resource, in: app)
        XCTAssertTrue(textValue(resource).contains("not confirmed"))
        let publication = activityElement("activity.failure-meaning-publicationUncertain", in: app)
        reachActivityElement(publication, in: app)
        XCTAssertTrue(textValue(publication).contains("Do not resend or clean up"))
        let cleanup = activityElement("activity.warning-meaning-cleanupDeferred", in: app)
        reachActivityElement(cleanup, in: app)
        XCTAssertTrue(textValue(cleanup).contains("stale or replacement path"))
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
        assertButtonAbsentOrDisabled("transfer.copy", in: app)
        XCTAssertEqual(app.dialogs.count, 0)
    }

    func testActivityReadableUInt64MaximumKeepsExactLocaleDigits() {
        for (locale, expected) in [("en_US", "18,446,744,073,709,551,615"), ("de_DE", "18.446.744.073.709.551.615")] {
            let app = launch("activityReadableLarge", locale: locale)
            let value = activityElement("activity.metric-value-attemptedBytes", in: app)
            reachActivityElement(value, in: app)
            XCTAssertTrue(textValue(value).contains(expected))
            XCTAssertTrue(textValue(value).contains("Exact recorded bytes"))
            XCTAssertFalse(textValue(value).contains("Approximate size"))
            let count = activityElement("activity.metric-value-failedItems", in: app)
            reachActivityElement(count, in: app)
            XCTAssertTrue(textValue(count).contains(expected))
            XCTAssertEqual(app.dialogs.count, 0)
            app.terminate()
        }
    }

    func testActivityReadableFailureWarningAndHumanOwnerLinkStayHistorical() {
        let app = launch("activityReadableCodes", locale: "en_US")
        let name = activityElement("activity.failure-title-invalidName", in: app)
        reachActivityElement(name, in: app)
        XCTAssertTrue(textValue(name).contains("Destination-incompatible source name"))
        let repair = activityElement("activity.failure-meaning-invalidName", in: app)
        reachActivityElement(repair, in: app)
        XCTAssertTrue(textValue(repair).contains("outside TernDrive"))
        let metadata = activityElement("activity.warning-meaning-metadataOmitted", in: app)
        reachActivityElement(metadata, in: app)
        XCTAssertTrue(textValue(metadata).contains("does not verify ownership"))
        let open = app.buttons["activity.open-copy"]
        reachActivityElement(open, in: app, requiresHitTesting: true)
        open.click()
        let focus = activityElement("activity.owner-focus", in: app)
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
        XCTAssertTrue(textValue(focus).contains("Transfers"))
        XCTAssertFalse(textValue(focus).contains("copy"))
        XCTAssertTrue(textValue(activityElement("activity.owner-record-id", in: app)).contains("00000000-0000-0000-0002-000000000001"))
        assertButtonAbsentOrDisabled("transfer.copy", in: app)
        XCTAssertEqual(app.dialogs.count, 0)
    }

    func testActivityIncompleteAndUnknownResultsNeverReadCleanOrSafe() {
        let app = launch("activityPartial")
        for family in ["analysis", "recovery", "backup", "copy", "bitlocker", "boot", "existingMount", "format"] {
            let outcome = activityElement("activity.outcome-\(family)", in: app)
            reachActivityElement(outcome, in: app)
            XCTAssertTrue(textValue(outcome).contains(family == "format" ? "Outcome unknown" : "Partial results"))
        }
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
        XCTAssertFalse(app.buttons["activity.save-export"].isEnabled)
    }

    func testActivityCapacityWarningPreservesUnresolvedHistory() {
        let app = launch("activityLimited")
        let warning = activityElement("activity.history-limited", in: app)
        XCTAssertTrue(warning.waitForExistence(timeout: 10))
        XCTAssertTrue(textValue(warning).contains("full of unresolved or protected"))
        XCTAssertEqual(app.buttons.matching(identifier: "activity.open-copy").count, 0)
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testActivityRedactedPreviewOmitsIdentifiersAndCannotOpenPanel() {
        let app = launch("activityExport")
        let preview = app.buttons["activity.preview-export"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["activity.save-export"].isEnabled)
        preview.click()
        let export = activityElement("activity.export-preview", in: app)
        XCTAssertTrue(export.waitForExistence(timeout: 15))
        let text = textValue(export)
        XCTAssertTrue(text.contains("schemaVersion") && text.contains("timestamps"))
        XCTAssertFalse(text.contains("runID") || text.contains("observerSessionID") || text.contains("00000000-0000-0000-0001"))
        XCTAssertEqual(app.dialogs.count, 0)
        XCTAssertEqual(app.sheets.count, 0)
    }

    func testHelperOperationRecoveryAndErrorsRemainVisible() {
        let app = launch("helperLookupUnknown")
        app.typeKey("4", modifierFlags: .command)
        let refresh = app.buttons["helper-operations.refresh-status"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 10))
        refresh.click()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value == %@", "The helper could not establish the outcome of the original erase request. Its saved intent remains unresolved; do not erase again.")).firstMatch.waitForExistence(timeout: 5))
    }

    func testExternalRemovalReleasesOperationWithoutClaimingSafeEject() {
        let app = launch("helperExternallyRemoved")
        XCTAssertTrue(app.staticTexts["Removed Externally"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["helper-operations.prepare"].exists)
        XCTAssertFalse(app.buttons["helper-operations.finder"].isEnabled)
        XCTAssertFalse(app.buttons["helper-operations.eject"].isEnabled)
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testInvalidVolumeLabelExplainsWhyPreparationIsUnavailable() {
        let app = launch("multiple")
        app.typeKey("4", modifierFlags: .command)
        let label = app.textFields["helper-operations.label"]
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        label.click()
        label.typeKey("a", modifierFlags: .command)
        label.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Enter a volume label."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["helper-operations.prepare"].isEnabled)
    }

    func testDuplicateDeviceNamesSelectTheirOwnVolumes() {
        let app = launch("multiple")
        let second = app.buttons["Portable SSD, Fixture B"]
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        second.click()
        let volume = app.buttons["Select volume Travel"]
        XCTAssertTrue(volume.waitForExistence(timeout: 5))
        app.scrollViews["device.details"].scroll(byDeltaX: 0, deltaY: -350)
        volume.click()
        XCTAssertTrue(app.staticTexts["exFAT"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["/Volumes/Fixture Archive"].exists)
    }

    func testDiscoveryErrorIsVisible() {
        let app = launch("error")
        XCTAssertTrue(app.staticTexts["Device Discovery Unavailable"].waitForExistence(timeout: 10))
    }

    func testNTFSReadOnlyDoesNotEnableMutation() {
        let app = launch("readOnly")
        XCTAssertTrue(app.buttons["device.mount-writable"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["device.mount-writable"].isEnabled)
        XCTAssertFalse(app.buttons["device.eject"].isEnabled)
        app.buttons["device.review-format"].click()
        XCTAssertTrue(app.buttons["format.erase"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["format.erase"].isEnabled)
        app.buttons["format.close"].click()
    }

    func testRemovalInvalidatesSelection() {
        let app = launch("readOnly")
        let remove = app.buttons["fixture.remove-device"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        app.scrollViews["device.details"].scroll(byDeltaX: 0, deltaY: -350)
        remove.click()
        XCTAssertTrue(app.staticTexts["No External Devices"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["device.review-format"].exists)
    }

    func testKeyboardNavigationOpensTransfersAndActivity() {
        let app = launch("multiple")
        XCTAssertTrue(app.staticTexts["Select a Device"].waitForExistence(timeout: 10))
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.buttons["transfer.copy"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["transfer.copy"].isEnabled)
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["No Operations Yet"].waitForExistence(timeout: 5))
    }

    func testEjectSuccessIsReportedOnlyAfterConfirmation() {
        let app = launch("ejectSuccess")
        XCTAssertTrue(app.buttons["eject.confirm"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
        app.buttons["eject.confirm"].click()
        XCTAssertTrue(app.staticTexts["Safe to remove"].waitForExistence(timeout: 5))
    }

    func testBusyEjectDoesNotClaimSafeRemoval() {
        let app = launch("ejectBusy")
        XCTAssertTrue(app.buttons["eject.confirm"].waitForExistence(timeout: 10))
        app.buttons["eject.confirm"].click()
        XCTAssertTrue(app.staticTexts["Could Not Unmount"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testUnknownEjectDoesNotClaimSafeRemoval() {
        let app = launch("ejectUnknown")
        XCTAssertTrue(app.buttons["eject.confirm"].waitForExistence(timeout: 10))
        app.buttons["eject.confirm"].click()
        XCTAssertTrue(app.staticTexts["Eject Outcome Unknown"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testMountReportsObservedReadOnlyAccess() {
        let app = launch("mountReadOnlySuccess")
        XCTAssertTrue(app.buttons["volume-operation.confirm"].waitForExistence(timeout: 10))
        app.buttons["volume-operation.confirm"].click()
        XCTAssertTrue(app.staticTexts["Mounted Read-only"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Mounted Writable"].exists)
    }

    func testMountAccessMismatchDoesNotClaimSuccess() {
        let app = launch("mountAccessMismatch")
        XCTAssertTrue(app.buttons["volume-operation.confirm"].waitForExistence(timeout: 10))
        app.buttons["volume-operation.confirm"].click()
        XCTAssertTrue(app.staticTexts["Request Failed"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Mounted Read-only"].exists)
        XCTAssertFalse(app.staticTexts["Mounted Writable"].exists)
    }

    func testUnmountDoesNotClaimSafeRemoval() {
        let app = launch("unmountSuccess")
        XCTAssertTrue(app.buttons["volume-operation.confirm"].waitForExistence(timeout: 10))
        app.buttons["volume-operation.confirm"].click()
        XCTAssertTrue(app.staticTexts["Volume Unmounted"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Safe to remove"].exists)
    }

    func testUnrelatedBackupUncertaintyDoesNotHideCurrentCopyDestination() {
        let app = launch("backupUncertainCopy")
        let destinations = app.popUpButtons["transfer.destination"]
        XCTAssertTrue(destinations.waitForExistence(timeout: 10))
        destinations.click()
        XCTAssertTrue(app.menuItems["Travel — disk80s1"].waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.buttons["transfer.choose-sources"].isEnabled)
    }
}
