import Foundation
import Testing
@testable import InstallerCore

private let fixtureBinding = InstallerPayloadBinding(version: "1.0", build: "9", packageSHA256: String(repeating: "a", count: 64),
                                                    applicationSHA256: String(repeating: "b", count: 64), helperSHA256: String(repeating: "c", count: 64))
private let fixtureInstalled = InstalledApplication(applicationSHA256: String(repeating: "d", count: 64), helperSHA256: String(repeating: "e", count: 64))

private actor FixtureInstallerService: InstallerServicing {
    var events: [String] = []
    let failAt: String?
    let failure: InstallerFailure
    let existing: Bool
    let readiness: InstalledHelperReadiness
    init(failAt: String? = nil, failure: InstallerFailure = .systemFailure("fixture"), existing: Bool = true,
         readiness: InstalledHelperReadiness = .ready) {
        self.failAt = failAt; self.failure = failure; self.existing = existing; self.readiness = readiness
    }
    private func record(_ event: String) throws { events.append(event); if failAt == event { throw failure } }
    func stage(_ binding: InstallerPayloadBinding) throws -> StagedInstallerPackage {
        try record("stage")
        let directory = URL(fileURLWithPath: "/private/tmp/TernDriveInstall-00000000-0000-0000-0000-000000000000")
        return .init(directory: directory, package: directory.appending(path: "TernDrive.pkg"), log: directory.appending(path: "installer.log"))
    }
    func installedApplication() throws -> InstalledApplication? { try record("existing"); return existing ? fixtureInstalled : nil }
    func quitApplication(expected: InstalledApplication?) throws { try record("quit") }
    func unregister(expected: InstalledApplication, stage: StagedInstallerPackage) throws -> Bool { try record("unregister"); return true }
    func install(stage: StagedInstallerPackage, binding: InstallerPayloadBinding) throws { try record("install") }
    func verifyInstalled(_ binding: InstallerPayloadBinding) throws { try record("verify") }
    func registerAndCheck(stage: StagedInstallerPackage) throws -> InstalledHelperReadiness { try record("register"); return readiness }
    func restoreRegistration(expected: InstalledApplication, stage: StagedInstallerPackage) throws { try record("restore") }
    func launchApplication() throws { try record("launch") }
}

@Suite("Installer admission and lifetime") @MainActor struct InstallerFlowTests {
    @Test func sourceBuildCannotInstall() async {
        let service = FixtureInstallerService()
        let flow = InstallerFlow(binding: nil, service: service)
        await flow.run()
        #expect(flow.phase == .failed(InstallerFailure.noPayload.message))
        #expect(await service.events.isEmpty)
    }
    @Test func invalidPackageStopsBeforeExistingAppActions() async {
        let service = FixtureInstallerService(failAt: "stage", failure: .invalidPayload)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(await service.events == ["stage"])
        #expect(flow.phase == .failed(InstallerFailure.invalidPayload.message))
    }
    @Test func busyHelperNeverReachesAdministratorDialog() async {
        let service = FixtureInstallerService(failAt: "unregister", failure: .needsEject)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(flow.phase == .needsEject)
        #expect(await service.events == ["stage", "existing", "quit", "unregister"])
    }
    @Test func untrustedInstalledAppNeverQuitsOrUnregisters() async {
        let service = FixtureInstallerService(failAt: "existing", failure: .untrustedInstallation)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(await service.events == ["stage", "existing"])
    }
    @Test func normalQuitTimeoutDoesNotTouchHelper() async {
        let service = FixtureInstallerService(failAt: "quit", failure: .applicationDidNotQuit)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(await service.events == ["stage", "existing", "quit"])
    }
    @Test func updateVerifiesBeforeRegistrationAndLaunch() async {
        let service = FixtureInstallerService()
        let checkedFlow = InstallerFlow(binding: fixtureBinding, service: service)
        await checkedFlow.run()
        #expect(await service.events == ["stage", "existing", "quit", "unregister", "install", "verify", "register", "launch"])
        #expect(checkedFlow.phase == .installed(.ready, nil))
        #expect(!checkedFlow.isBusy && !checkedFlow.canCancel)
    }
    @Test func freshInstallDoesNotInventAnUnregister() async {
        let service = FixtureInstallerService(existing: false)
        let checkedFlow = InstallerFlow(binding: fixtureBinding, service: service)
        await checkedFlow.run()
        #expect(await service.events == ["stage", "existing", "quit", "install", "verify", "register", "launch"])
    }
    @Test func nativeAdministratorCancellationRestoresOnlyUnchangedOldRegistration() async {
        let service = FixtureInstallerService(failAt: "install", failure: .administratorCancelled)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(await service.events == ["stage", "existing", "quit", "unregister", "install", "restore"])
        #expect(flow.phase == .cancelled(nil))
    }
    @Test func installationFailureNeverRegistersOrLaunchesUnknownBytes() async {
        let service = FixtureInstallerService(failAt: "install", failure: .installationFailed)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(await service.events == ["stage", "existing", "quit", "unregister", "install"])
        #expect(flow.phase == .failed(InstallerFailure.installationFailed.message))
    }
    @Test func wrongInstalledHashesNeverReachRegistration() async {
        let service = FixtureInstallerService(failAt: "verify", failure: .installedBytesMismatch)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(await service.events == ["stage", "existing", "quit", "unregister", "install", "verify"])
    }
    @Test func approvalIsNotReportedAsHelperReady() async {
        let service = FixtureInstallerService(readiness: .approvalRequired)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(flow.phase == .installed(.approvalRequired, nil))
    }
    @Test(arguments: [false, true])
    func cancellationDuringQuiescenceReportsRestorationFailure(_ restoreFails: Bool) async {
        let service = FixtureInstallerService(failAt: restoreFails ? "restore" : nil, failure: .setupFailed)
        let checkedFlow = InstallerFlow(binding: fixtureBinding, service: service)
        var cancelled = false
        checkedFlow.changed = {
            guard !cancelled, case .checking(let message) = checkedFlow.phase, message.hasPrefix("Checking that the helper") else { return }
            cancelled = true; checkedFlow.cancelBeforeInstallation()
        }
        await checkedFlow.run()
        #expect(await service.events == ["stage", "existing", "quit", "unregister", "restore"])
        if restoreFails {
            guard case .cancelled(let attention) = checkedFlow.phase else {
                Issue.record("A failed restoration must retain the cancellation outcome")
                return
            }
            #expect(attention?.contains("Open TernDrive") == true)
            #expect(attention?.contains("helper") == true)
        } else {
            #expect(checkedFlow.phase == .cancelled(nil))
        }
        #expect(!checkedFlow.isBusy && !checkedFlow.canCancel)
    }
    @Test func cancellationAfterInstallBoundaryCannotInterruptSystemInstaller() async {
        let service = FixtureInstallerService()
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        flow.changed = { if flow.phase == .installing { flow.cancelBeforeInstallation() } }
        await flow.run()
        #expect(flow.phase == .installed(.ready, nil))
    }
}

@Suite("Installer fixed command and diagnostic evidence") struct InstallerBoundaryTests {
    private let package = URL(fileURLWithPath: "/private/tmp/TernDriveInstall-00000000-0000-0000-0000-000000000000/TernDrive.pkg")
    @Test func rootHashesProtectedCopyBeforeInstaller() throws {
        let script = try InstallerShell.privilegedCommand(package: package, digest: fixtureBinding.packageSHA256)
        let copy = try #require(script.range(of: "/bin/cp "))
        let hash = try #require(script.range(of: "/usr/bin/shasum -a 256 \"$root_stage/TernDrive.pkg\""))
        let install = try #require(script.range(of: "/usr/sbin/installer -pkg \"$root_stage/TernDrive.pkg\" -target /"))
        #expect(copy.lowerBound < hash.lowerBound && hash.lowerBound < install.lowerBound)
        #expect(script.contains("umask 077"))
        #expect(!script.contains("installer -pkg '\(package.path)'"))
    }
    @Test(arguments: ["/tmp/payload.pkg", "/private/tmp/TernDriveInstall-../../etc/TernDrive.pkg", "/private/tmp/TernDriveInstall-00000000-0000-0000-0000-000000000000/other.pkg"])
    func arbitraryPathsRefused(_ path: String) {
        #expect(throws: InstallerFailure.invalidPayload) {
            try InstallerShell.privilegedCommand(package: URL(fileURLWithPath: path), digest: fixtureBinding.packageSHA256)
        }
    }
    @Test func digestAndAppleScriptCannotInjectCommands() {
        #expect(throws: InstallerFailure.invalidPayload) { try InstallerShell.privilegedCommand(package: package, digest: "$(touch /tmp/x)") }
        #expect(InstallerShell.appleScript(command: "\"\\\n") == "do shell script \"\\\"\\\\\\n\" with administrator privileges")
    }
    @Test func onlyAnEnabledRegistrationReportConfirmsRestoration() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func confirms(_ state: String?, mode: String = "--helper-register-smoke",
                      status: String = "registration-request-completed", failure: String? = nil) throws -> Bool {
            let data = report(id: UUID(), date: now, mode: mode, status: status, state: state, failure: failure)
            let decoded = try SetupReportValidation.decode(data, mode: mode, started: now, finished: now, seenIDs: [],
                output: Data("TernDrive helper diagnostic: /fixture/report.json\n".utf8), reportPath: "/fixture/report.json")
            return decoded.confirmsEnabledRegistration
        }
        #expect(try confirms("enabled"))
        for state in ["approvalRequired", "notRegistered", "notFound", "unknown", nil] {
            #expect(try !confirms(state))
        }
        #expect(try !confirms("enabled", status: "failed"))
        #expect(try !confirms("enabled", mode: "--helper-unregister-smoke"))
        #expect(try !confirms("enabled", failure: "serviceUnavailable"))
    }
    @Test func oldWrongModeAndReplayedReportsAreRejected() throws {
        let identifier = UUID(), now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = report(id: identifier, date: now, mode: "--helper-unregister-smoke", status: "quiescent-unregistration-request-completed", state: "notRegistered")
        let decoded = try SetupReportValidation.decode(data, mode: "--helper-unregister-smoke", started: now, finished: now, seenIDs: [], output: Data("TernDrive helper diagnostic: /fixture/report.json\n".utf8), reportPath: "/fixture/report.json")
        #expect(try decoded.permitsReplacement())
        #expect(throws: InstallerFailure.staleReport) { try SetupReportValidation.decode(data, mode: "--helper-register-smoke", started: now, finished: now, seenIDs: [], output: Data("TernDrive helper diagnostic: /fixture/report.json\n".utf8), reportPath: "/fixture/report.json") }
        #expect(throws: InstallerFailure.staleReport) { try SetupReportValidation.decode(data, mode: "--helper-unregister-smoke", started: now.addingTimeInterval(60), finished: now.addingTimeInterval(60), seenIDs: [], output: Data("TernDrive helper diagnostic: /fixture/report.json\n".utf8), reportPath: "/fixture/report.json") }
        #expect(throws: InstallerFailure.staleReport) { try SetupReportValidation.decode(data, mode: "--helper-unregister-smoke", started: now, finished: now, seenIDs: [identifier], output: Data("TernDrive helper diagnostic: /fixture/report.json\n".utf8), reportPath: "/fixture/report.json") }
    }
    @Test func noPIDOrFailedHandshakeDoesNotPermitUnregister() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = report(id: UUID(), date: now, mode: "--helper-unregister-smoke", status: "failed", state: "enabled", failure: "serviceUnavailable")
        let decoded = try SetupReportValidation.decode(data, mode: "--helper-unregister-smoke", started: now, finished: now, seenIDs: [], output: Data("TernDrive helper diagnostic: /fixture/report.json\n".utf8), reportPath: "/fixture/report.json")
        #expect(throws: InstallerFailure.helperUnavailable) { try decoded.permitsReplacement() }
    }
    @Test func reportWithoutThisChildsWriteMarkerIsRefused() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = report(id: UUID(), date: now, mode: "--helper-unregister-smoke", status: "quiescent-unregistration-request-completed", state: "notRegistered")
        #expect(throws: InstallerFailure.staleReport) {
            try SetupReportValidation.decode(data, mode: "--helper-unregister-smoke", started: now, finished: now, seenIDs: [],
                                             output: Data("TernDrive helper diagnostic could not write its local report.\n".utf8), reportPath: "/fixture/report.json")
        }
    }
    @Test func positivelyUnregisteredServiceCanProceedWithoutClaimingQuiescence() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = report(id: UUID(), date: now, mode: "--helper-unregister-smoke", status: "failed", state: "notRegistered", failure: "serviceUnavailable")
        let decoded = try SetupReportValidation.decode(data, mode: "--helper-unregister-smoke", started: now, finished: now, seenIDs: [], output: Data("TernDrive helper diagnostic: /fixture/report.json\n".utf8), reportPath: "/fixture/report.json")
        #expect(try !decoded.permitsReplacement())
    }
    private func report(id: UUID, date: Date, mode: String, status: String, state: String?, failure: String? = nil) -> Data {
        var values = ["invocationID": id.uuidString, "observedAt": date.ISO8601Format(), "mode": mode, "status": status]
        values["setupState"] = state
        values["failure"] = failure
        return try! JSONSerialization.data(withJSONObject: values)
    }
}
