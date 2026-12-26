import Foundation
import Testing
import OperationContracts
@testable import HelperClient
@testable import LocalTrust

@Suite("Protected installer trust and startup receipts")
struct InstallationPolicyTests {
    private let app = "/Library/Application Support/TernDrive/TernDrive.app"
    private let helper = "/Library/Application Support/TernDrive/TernDrive.app/Contents/Library/HelperTools/MacNTFSHelper"
    private let standalone = "/Library/PrivilegedHelperTools/personal.macntfs.helper"
    private let installed = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)
    private let epoch = UUID()

    @Test("Only the protected package pair can participate in registration or startup")
    func protectedPair() {
        #expect(PersonalInstallation.admittedApplicationPaths == [app])
        #expect(PersonalInstallation.admittedAppExecutablePaths == [app + "/Contents/MacOS/TernDrive"])
        #expect(PersonalInstallation.admittedHelperPaths == [helper])
        #expect(PersonalInstallation.isAdmittedApplicationPath(app))
        #expect(PersonalInstallation.isAdmittedAppExecutablePath(app + "/Contents/MacOS/TernDrive"))
        #expect(PersonalInstallation.isAdmittedHelperPath(helper))
        #expect(!PersonalInstallation.isAdmittedApplicationPath("/Applications/TernDrive.app"))
        #expect(!PersonalInstallation.isAdmittedAppExecutablePath("/Applications/TernDrive.app/Contents/MacOS/TernDrive"))
        for path in [standalone, helper + ".old", helper + "/..", app + "/Contents/MacOS/TernDrive", ""] {
            #expect(!PersonalInstallation.isAdmittedHelperPath(path))
        }
    }

    @Test("Version-one startup JSON is compatible and blocks pre-main recovery")
    func existingReceipt() throws {
        let json = """
        {"epoch":"\(epoch.uuidString)","helperSHA256":"\(installed)","schema":1}
        """
        let record = try JSONDecoder().decode(HelperStartupRecord.self, from: Data(json.utf8))
        try record.requireMatch(installedSHA256: installed, epoch: epoch)
        #expect(try !HelperStartupRecord.hasNoReceipt(record, expectedSHA256: installed, installedSHA256: installed))
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try record.requireMatch(installedSHA256: installed, epoch: UUID())
        }
    }

    @Test("Setup scopes cannot issue operational requests or inspect a different fixture")
    func restrictedRequests() {
        let jobID = UUID()
        let setup = HelperSessionScope.maintenance
        let fixture = HelperSessionScope.frozenFixture(expectedSHA256: installed)
        let hello = HelperRequestBody.handshake(versions: [HelperProtocolIdentity.version])
        let review = HelperRequestBody.ownedImageQualificationStatus(jobID: jobID)
        #expect(setup.permits(hello, frozenJobID: jobID))
        #expect(fixture.permits(hello, frozenJobID: jobID))
        #expect(setup.permits(.beginMaintenance, frozenJobID: jobID))
        #expect(!fixture.permits(.beginMaintenance, frozenJobID: jobID))
        #expect(fixture.permits(review, frozenJobID: jobID))
        #expect(!setup.permits(review, frozenJobID: jobID))
        #expect(!fixture.permits(review, frozenJobID: UUID()))
        for body in [HelperRequestBody.catalog, .bootFlashAvailability, .cancel(operationID: UUID()),
                     .commitBootFlash(planID: UUID(), digest: installed, authorization: Data())] {
            #expect(!setup.permits(body, frozenJobID: jobID))
            #expect(!fixture.permits(body, frozenJobID: jobID))
            #expect(HelperSessionScope.normal.permits(body, frozenJobID: jobID))
        }
    }

    @Test("An ordinary session requires both the active epoch and the installed digest")
    func activeSession() throws {
        let record = HelperStartupRecord(schema: 1, helperSHA256: installed, epoch: epoch)
        try HelperStartupRecord.requireHandshake(record, installedSHA256: installed, epoch: epoch, scope: .normal)
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.requireHandshake(nil, installedSHA256: installed, epoch: epoch, scope: .normal)
        }
        for scope in [HelperSessionScope.normal, .maintenance] {
            #expect(throws: InstallationTrustError.protectedInstallationRequired) {
                try HelperStartupRecord.requireHandshake(record, installedSHA256: other, epoch: epoch, scope: scope)
            }
            #expect(throws: InstallationTrustError.protectedInstallationRequired) {
                try HelperStartupRecord.requireHandshake(record, installedSHA256: installed, epoch: UUID(), scope: scope)
            }
        }
    }

    @Test("Maintenance-only retry can reach a daemon that already retired its own receipt")
    func retiredSession() throws {
        try HelperStartupRecord.requireHandshake(nil, installedSHA256: installed, epoch: epoch, scope: .maintenance)
        let bad = HelperStartupRecord(schema: 2, helperSHA256: installed, epoch: epoch)
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.requireHandshake(bad, installedSHA256: installed, epoch: epoch, scope: .maintenance)
        }
    }

    @Test("The pre-receipt fixture requires the pinned helper and no conflicting evidence")
    func fixtureSession() throws {
        let scope = HelperSessionScope.frozenFixture(expectedSHA256: installed)
        try HelperStartupRecord.requireHandshake(nil, installedSHA256: installed, epoch: epoch, scope: scope)
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.requireHandshake(nil, installedSHA256: other, epoch: epoch, scope: scope)
        }
        let record = HelperStartupRecord(schema: 1, helperSHA256: installed, epoch: epoch)
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.requireHandshake(record, installedSHA256: installed, epoch: epoch, scope: scope)
        }
    }

    @Test("Repeated maintenance requires a completed removal by this exact helper epoch")
    func quiescence() throws {
        let current = HelperStartupRecord(schema: 1, helperSHA256: installed, epoch: epoch)
        #expect(try HelperStartupRecord.receiptToRetire(
            current: current, completed: nil, installedSHA256: installed, epoch: epoch
        )?.epoch == epoch)
        #expect(try HelperStartupRecord.receiptToRetire(
            current: nil, completed: current, installedSHA256: installed, epoch: epoch
        ) == nil)
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.receiptToRetire(current: nil, completed: nil, installedSHA256: installed, epoch: epoch)
        }
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.receiptToRetire(current: nil, completed: current, installedSHA256: installed, epoch: UUID())
        }
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.receiptToRetire(current: nil, completed: current, installedSHA256: other, epoch: epoch)
        }
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.receiptToRetire(current: current, completed: current, installedSHA256: installed, epoch: epoch)
        }
    }

    @Test("An admitted new daemon publishes a fresh epoch after an independently settled upgrade")
    func freshStartup() throws {
        let stale = HelperStartupRecord(schema: 1, helperSHA256: other, epoch: UUID())
        let current = try HelperStartupRecord.forStartup(previous: stale, installedSHA256: installed, epoch: epoch)
        try current.requireMatch(installedSHA256: installed, epoch: epoch)
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try current.requireMatch(installedSHA256: other, epoch: stale.epoch)
        }
    }

    @Test("A different helper's receipt cannot be retired or interpreted as absent")
    func conflictingReceipt() {
        let stale = HelperStartupRecord(schema: 1, helperSHA256: other, epoch: epoch)
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try stale.requireMatch(installedSHA256: installed, epoch: epoch)
        }
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.hasNoReceipt(stale, expectedSHA256: installed, installedSHA256: installed)
        }
    }

    @Test("Only unchanged installed bytes satisfy the absence prerequisite")
    func recoveryDigest() throws {
        #expect(try HelperStartupRecord.hasNoReceipt(nil, expectedSHA256: installed, installedSHA256: installed))
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.hasNoReceipt(nil, expectedSHA256: installed, installedSHA256: other)
        }
    }

    @Test("Unknown schemas, malformed digests and undecodable records fail closed")
    func malformed() {
        for invalid in ["", String(installed.dropFirst()), installed + "0", String(repeating: "g", count: 64),
                        installed.uppercased(), String(repeating: "é", count: 32)] {
            let bad = HelperStartupRecord(schema: 1, helperSHA256: invalid, epoch: epoch)
            #expect(throws: InstallationTrustError.protectedInstallationRequired) {
                try bad.requireMatch(installedSHA256: invalid, epoch: epoch)
            }
            #expect(throws: InstallationTrustError.protectedInstallationRequired) {
                try HelperStartupRecord.hasNoReceipt(nil, expectedSHA256: invalid, installedSHA256: invalid)
            }
        }
        let unknown = HelperStartupRecord(schema: 2, helperSHA256: installed, epoch: epoch)
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.hasNoReceipt(unknown, expectedSHA256: installed, installedSHA256: installed)
        }
        #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try HelperStartupRecord.forStartup(previous: unknown, installedSHA256: installed, epoch: epoch)
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(HelperStartupRecord.self, from: Data("{}".utf8))
        }
    }

    @Test("A pre-main observation must name exactly the protected helper and no active worker")
    func matchingJob() {
        let job = """
        system/personal.macntfs.helper = {
            active count = 0
            state = not running
            program = \(helper)
            last exit code = 78: EX_CONFIG
        }
        """
        #expect(UnstartedHelperObservation.matches(job: job, processes: "/sbin/launchd"))
        for conflict in [
            job.replacingOccurrences(of: helper, with: standalone),
            job.replacingOccurrences(of: helper, with: helper + ".old"),
            job.replacingOccurrences(of: "program =", with: "path ="),
            job + "\nprogram = " + standalone,
            job + "\nactive count = 1",
            job + "\nstate = running",
            job + "\npid = 123",
            job.replacingOccurrences(of: "78: EX_CONFIG", with: "0"),
        ] {
            #expect(!UnstartedHelperObservation.matches(job: conflict, processes: "/sbin/launchd"))
        }
        #expect(!UnstartedHelperObservation.matches(job: job, processes: ""))
        for worker in [helper, standalone, "/test/ntfs-3g", "/test/ntfs-worker-launcher"] {
            #expect(!UnstartedHelperObservation.matches(job: job, processes: "/sbin/launchd\n" + worker))
        }
    }
}
