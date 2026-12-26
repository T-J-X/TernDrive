import Foundation
import Testing
@testable import LocalTrust

@Suite("ProtectedInstallation and PersonalInstallation Trust Invariants")
struct ProtectedInstallationTests {

    @Test("Admitted application paths include both standard /Applications and protected /Library locations")
    func admittedApplicationPaths() {
        #expect(PersonalInstallation.isAdmittedApplicationPath("/Applications/TernDrive.app"))
        #expect(PersonalInstallation.isAdmittedApplicationPath("/Library/Application Support/TernDrive/TernDrive.app"))
        #expect(!PersonalInstallation.isAdmittedApplicationPath("/Users/alice/Desktop/TernDrive.app"))
        #expect(!PersonalInstallation.isAdmittedApplicationPath("/tmp/TernDrive.app"))
        #expect(!PersonalInstallation.isAdmittedApplicationPath(""))

        #expect(PersonalInstallation.admittedApplicationPaths.contains("/Applications/TernDrive.app"))
        #expect(PersonalInstallation.admittedApplicationPaths.contains("/Library/Application Support/TernDrive/TernDrive.app"))
    }

    @Test("Admitted helper paths include both /Library/PrivilegedHelperTools and embedded helper")
    func admittedHelperPaths() {
        #expect(PersonalInstallation.isAdmittedHelperPath("/Library/PrivilegedHelperTools/personal.macntfs.helper"))
        #expect(PersonalInstallation.isAdmittedHelperPath("/Library/Application Support/TernDrive/TernDrive.app/Contents/Library/HelperTools/MacNTFSHelper"))
        #expect(!PersonalInstallation.isAdmittedHelperPath("/usr/local/bin/personal.macntfs.helper"))
        #expect(!PersonalInstallation.isAdmittedHelperPath("/tmp/personal.macntfs.helper"))
        #expect(!PersonalInstallation.isAdmittedHelperPath(""))

        #expect(PersonalInstallation.admittedHelperPaths.contains("/Library/PrivilegedHelperTools/personal.macntfs.helper"))
        #expect(PersonalInstallation.admittedHelperPaths.contains("/Library/Application Support/TernDrive/TernDrive.app/Contents/Library/HelperTools/MacNTFSHelper"))
    }

    @Test("Admitted executable paths match application bundle structure")
    func admittedAppExecutablePaths() {
        #expect(PersonalInstallation.isAdmittedAppExecutablePath("/Applications/TernDrive.app/Contents/MacOS/TernDrive"))
        #expect(PersonalInstallation.isAdmittedAppExecutablePath("/Library/Application Support/TernDrive/TernDrive.app/Contents/MacOS/TernDrive"))
        #expect(!PersonalInstallation.isAdmittedAppExecutablePath("/Applications/OtherApp.app/Contents/MacOS/OtherApp"))
        #expect(!PersonalInstallation.isAdmittedAppExecutablePath("/usr/bin/python3"))
    }

    @Test("Validation rejects execution outside admitted protected installation coordinates")
    func validateRejectsArbitraryContext() async {
        let appRequirement = "identifier \"personal.macntfs.app\""
        let helperRequirement = "identifier \"personal.macntfs.helper\""

        // The test runner executable is not located at /Applications/TernDrive.app
        // nor /Library/Application Support/TernDrive/TernDrive.app, so validate must throw
        await #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try await ProtectedInstallation.shared.validate(
                role: .application,
                appRequirement: appRequirement,
                helperRequirement: helperRequirement
            )
        }

        await #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try await ProtectedInstallation.shared.validate(
                role: .helper,
                appRequirement: appRequirement,
                helperRequirement: helperRequirement
            )
        }
    }
}
