import Foundation
import Testing
@testable import InstallerCore

private let fixtureBinding = InstallerPayloadBinding(version: "1.0", build: "9", packageSHA256: String(repeating: "a", count: 64),
                                                    applicationSHA256: String(repeating: "b", count: 64), helperSHA256: String(repeating: "c", count: 64))
private let fixtureInstalled = InstalledApplication(applicationSHA256: String(repeating: "d", count: 64), helperSHA256: String(repeating: "e", count: 64))

private actor FixtureInstallerService: InstallerServicing {
    var events: [String] = []
    let interruptedAt: String?
    let failAt: String?
    let failure: InstallerFailure
    let existing: Bool
    let readiness: InstalledHelperReadiness
    init(failAt: String? = nil, failure: InstallerFailure = .systemFailure("fixture"), existing: Bool = true,
         readiness: InstalledHelperReadiness = .ready, interruptedAt: String? = nil) {
        self.interruptedAt = interruptedAt
        self.failAt = failAt; self.failure = failure; self.existing = existing; self.readiness = readiness
    }
    private func record(_ event: String) throws {
        events.append(event)
        if interruptedAt == event { throw CancellationError() }
        if failAt == event { throw failure }
    }
    func stage(_ binding: InstallerPayloadBinding) throws -> StagedInstallerPackage {
        try record("stage")
        let directory = URL(filePath: "/fixture-only/TernDriveInstall-00000000-0000-0000-0000-000000000000",
                            directoryHint: .isDirectory)
        return .init(directory: directory, package: directory.appending(path: "TernDrive.pkg", directoryHint: .notDirectory),
                     log: directory.appending(path: "installer.log", directoryHint: .notDirectory))
    }
    func installedApplication() throws -> InstalledApplication? { try record("existing"); return existing ? fixtureInstalled : nil }
    func quitApplication(expected: InstalledApplication?) throws { try record("quit") }
    private var onUnregister: (@MainActor @Sendable () -> Void)?
    func whenUnregistering(_ callback: @escaping @MainActor @Sendable () -> Void) { onUnregister = callback }
    func unregister(expected: InstalledApplication, stage: StagedInstallerPackage) async throws -> Bool {
        try record("unregister")
        await onUnregister?()
        return true
    }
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
        #expect(checkedFlow.phase == .installed(.ready, nil))
    }

    // This starts with a bound package. No alias is built or resolved, no
    // previous installation exists and the service records only event names.
    @Test func noPreviousAppAndDeniedAuthorizationCannotRestoreAHelper() async {
        let service = FixtureInstallerService(failAt: "install", failure: .administratorCancelled, existing: false)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(await service.events == ["stage", "existing", "quit", "install"])
        #expect(flow.phase == .cancelled(nil))
    }

    @Test func failedVerificationOnANewHostBlocksRegistrationAndLaunch() async {
        let service = FixtureInstallerService(failAt: "verify", failure: .installedBytesMismatch, existing: false)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(await service.events == ["stage", "existing", "quit", "install", "verify"])
        #expect(flow.phase == .failed(InstallerFailure.installedBytesMismatch.message))
    }

    @Test(arguments: ["register", "launch"])
    func newHostDistinguishesHelperReadinessFromOpeningTheApp(_ failure: String) async {
        let service = FixtureInstallerService(failAt: failure, failure: .setupFailed, existing: false)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(await service.events == ["stage", "existing", "quit", "install", "verify", "register", "launch"])
        let helper: InstalledHelperReadiness = failure == "register" ? .unavailable : .ready
        #expect(flow.phase == .installed(helper, InstallerFailure.setupFailed.message))
        #expect(!flow.isBusy && !flow.canCancel)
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
        await service.whenUnregistering { [weak checkedFlow] in checkedFlow?.cancelBeforeInstallation() }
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
    @Test func cancellationBeforeQuiescenceNeverStartsUnregistration() async {
        let service = FixtureInstallerService()
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        flow.changed = { [weak flow] in
            guard let flow, case .checking(let message) = flow.phase, message.hasPrefix("Checking that the helper") else { return }
            flow.cancelBeforeInstallation()
        }
        await flow.run()
        #expect(await service.events == ["stage", "existing", "quit"])
        #expect(flow.phase == .cancelled(nil))
    }

    @Test func interruptedUnregistrationDoesNotAssumeAnyHelperState() async {
        let service = FixtureInstallerService(interruptedAt: "unregister")
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(await service.events == ["stage", "existing", "quit", "unregister"])
        guard case .cancelled(let attention) = flow.phase else {
            Issue.record("The package request never started")
            return
        }
        #expect(attention?.contains("helper registration") == true)
        #expect(attention?.contains("unknown") == true)
        #expect(!flow.isBusy && !flow.canCancel)
    }

    @Test(arguments: ["verify", "launch"])
    func postInstallTrustFailureMakesNoReplacementClaim(_ step: String) async {
        let service = FixtureInstallerService(failAt: step, failure: .untrustedInstallation)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        let events = ["stage", "existing", "quit", "unregister", "install", "verify"]
        #expect(await service.events == events + (step == "launch" ? ["register", "launch"] : []))
        let message = InstallerFailure.untrustedInstallation.message
        #expect(!message.contains("Nothing was replaced"))
        #expect(flow.phase == (step == "verify" ? .failed(message) : .installed(.ready, message)))
    }

    @Test func cancellationAfterInstallBoundaryCannotInterruptSystemInstaller() async {
        let service = FixtureInstallerService()
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        flow.changed = { if flow.phase == .installing { flow.cancelBeforeInstallation() } }
        await flow.run()
        #expect(flow.phase == .installed(.ready, nil))
    }

    @Test(arguments: ["install", "verify"])
    func interruptedReplacementNeverRestoresOrLaunchesUnverifiedBytes(_ step: String) async {
        let service = FixtureInstallerService(interruptedAt: step)
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        let requested = ["stage", "existing", "quit", "unregister", "install"]
        #expect(await service.events == requested + (step == "verify" ? ["verify"] : []))
        guard case .failed(let message) = flow.phase else {
            Issue.record("An interrupted replacement cannot be confirmed as cancelled")
            return
        }
        #expect(message.contains("verified"))
        #expect(!flow.isBusy && !flow.canCancel)
    }

    @Test func cancelledBeforeQuitLeavesTheOldInstallationAlone() async {
        let service = FixtureInstallerService(interruptedAt: "existing")
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        await flow.run()
        #expect(await service.events == ["stage", "existing"])
        #expect(flow.phase == .cancelled(nil))
    }

    @Test func verificationFailureCannotOfferEjectOrRestoreTheOldHelper() async {
        for failure in [InstallerFailure.administratorCancelled, .needsEject] {
            let service = FixtureInstallerService(failAt: "verify", failure: failure)
            let flow = InstallerFlow(binding: fixtureBinding, service: service)
            await flow.run()
            await flow.openCurrentApplicationForEject()
            #expect(await service.events == ["stage", "existing", "quit", "unregister", "install", "verify"])
            guard case .failed = flow.phase else {
                Issue.record("Verification must fail closed after the installer has returned")
                return
            }
        }
    }

    @Test func cancelledRunNeverStartsStaging() async {
        let service = FixtureInstallerService()
        let flow = InstallerFlow(binding: fixtureBinding, service: service)
        let request = Task { @MainActor in await flow.run() }
        request.cancel()
        await request.value
        #expect(await service.events.isEmpty)
        #expect(flow.phase == .cancelled(nil))
    }

    private func diagnostic(_ mode: String, _ status: String, _ state: String,
                            failure: String? = nil, version: Int? = nil, count: Int? = nil,
                            includeMutation: Bool = true, domain: String? = nil, code: Int? = nil) throws -> HelperSetupReport {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var fields: [String: Any] = [
            "invocationID": UUID().uuidString, "observedAt": now.ISO8601Format(), "mode": mode,
            "status": status, "setupState": state
        ]
        fields["failure"] = failure
        fields["errorDomain"] = domain
        fields["errorCode"] = code
        if let version {
            fields["protocolVersion"] = version
            if includeMutation { fields["mutationAvailable"] = false }
        }
        if let count {
            fields["catalogRevision"] = 1
            fields["diskCount"] = count
            fields["protectionComplete"] = false
        }
        let bytes = try JSONSerialization.data(withJSONObject: fields)
        return try SetupReportValidation.decode(bytes, mode: mode, started: now, finished: now, seenIDs: [],
            output: Data("TernDrive helper diagnostic: /fixture/report.json\n".utf8), reportPath: "/fixture/report.json")
    }

    @Test func onlyConsistentRegistrationResultsEstablishApprovalOrRestoration() throws {
        let mode = "--helper-register-smoke", completed = "registration-request-completed"
        let pending = try diagnostic(mode, completed, "approvalRequired")
        #expect(pending.confirmsPendingApproval && !pending.confirmsEnabledRegistration)
        let enabled = try diagnostic(mode, completed, "enabled")
        #expect(enabled.confirmsEnabledRegistration && !enabled.confirmsCurrentHandshake)
        for state in ["enabled", "approvalRequired"] {
            for report in [
                try diagnostic(mode, "failed", state),
                try diagnostic(mode, completed, state, failure: "serviceUnavailable"),
                try diagnostic(mode, completed, state, version: 2),
                try diagnostic(mode, completed, state, count: 1),
                try diagnostic("--helper-smoke", completed, state)
            ] {
                #expect(!report.confirmsEnabledRegistration && !report.confirmsPendingApproval)
            }
        }
    }

    @Test func helperReadinessRequiresTheCurrentHandshakeAndCatalog() throws {
        let mode = "--helper-smoke", completed = "authenticated-root-handshake-and-catalog-passed"
        // Zero disks, incomplete protection and unavailable mutations are valid observations.
        #expect(try diagnostic(mode, completed, "enabled", version: 2, count: 0).confirmsCurrentHandshake)
        for report in [
            try diagnostic(mode, completed, "enabled", count: 0),
            try diagnostic(mode, completed, "enabled", version: 1, count: 0),
            try diagnostic(mode, completed, "enabled", version: 3, count: 0),
            try diagnostic(mode, completed, "enabled", version: 2),
            try diagnostic(mode, completed, "enabled", version: 2, count: -1),
            try diagnostic(mode, completed, "enabled", failure: "operationBusy", version: 2, count: 0),
            try diagnostic(mode, completed, "approvalRequired", version: 2, count: 0),
            try diagnostic(mode, "failed", "enabled", version: 2, count: 0),
            try diagnostic("--helper-register-smoke", completed, "enabled", version: 2, count: 0)
        ] {
            #expect(!report.confirmsCurrentHandshake)
        }
    }

    @Test func contradictoryDiagnosticsNeverEstablishSuccess() throws {
        let removal = "--helper-unregister-smoke", removed = "quiescent-unregistration-request-completed"
        for withDomain in [false, true] {
            let domain = withDomain ? "fixture" : nil, code = withDomain ? nil : 0
            let unregister = try diagnostic(removal, removed, "notRegistered", version: 2, domain: domain, code: code)
            #expect(throws: InstallerFailure.helperUnavailable) { try unregister.permitsReplacement() }
            for state in ["enabled", "approvalRequired"] {
                let setup = try diagnostic("--helper-register-smoke", "registration-request-completed", state, domain: domain, code: code)
                #expect(!setup.confirmsEnabledRegistration && !setup.confirmsPendingApproval)
            }
            let handshake = try diagnostic("--helper-smoke", "authenticated-root-handshake-and-catalog-passed", "enabled",
                                           version: 2, count: 1, domain: domain, code: code)
            #expect(!handshake.confirmsCurrentHandshake)
        }
        let absent = try diagnostic(removal, "failed", "notRegistered", failure: "serviceUnavailable", domain: "fixture", code: 1)
        #expect(try !absent.permitsReplacement())
        let incomplete = try diagnostic(removal, removed, "notRegistered", version: 2, includeMutation: false)
        #expect(throws: InstallerFailure.helperUnavailable) { try incomplete.permitsReplacement() }
        #expect(try diagnostic(removal, removed, "notRegistered", version: 1, includeMutation: false).permitsReplacement())
    }

    @Test func conflictingUnregistrationReportsNeverAdmitReplacement() throws {
        let mode = "--helper-unregister-smoke", completed = "quiescent-unregistration-request-completed"
        #expect(try diagnostic(mode, completed, "notRegistered").permitsReplacement())
        #expect(try diagnostic(mode, completed, "notRegistered", version: 1).permitsReplacement())
        #expect(try diagnostic(mode, completed, "notRegistered", version: 2).permitsReplacement())
        #expect(try !diagnostic(mode, "failed", "notRegistered", failure: "serviceUnavailable").permitsReplacement())
        for failure in ["operationBusy", "outcomeUnknown"] {
            let busy = try diagnostic(mode, completed, "notRegistered", failure: failure)
            #expect(throws: InstallerFailure.needsEject) { try busy.permitsReplacement() }
        }
        for report in [
            try diagnostic(mode, completed, "notRegistered", failure: "serviceUnavailable"),
            try diagnostic(mode, completed, "enabled"),
            try diagnostic(mode, completed, "notRegistered", version: 0),
            try diagnostic(mode, completed, "notRegistered", version: 3),
            try diagnostic(mode, completed, "notRegistered", count: 0),
            try diagnostic(mode, "failed", "notRegistered", failure: "serviceUnavailable", version: 2)
        ] {
            #expect(throws: InstallerFailure.helperUnavailable) { try report.permitsReplacement() }
        }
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
