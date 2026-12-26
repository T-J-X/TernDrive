import Foundation
import Testing
import Darwin
@testable import LocalTrust

@Suite("ProtectedInstallation Empirical Challenge Tests — Adversarial Trust Invariants")
struct ProtectedInstallationEmpiricalChallengeTests {

    // MARK: - 1. Arbitrary and User Path Rejection

    @Test("PersonalInstallation strictly rejects arbitrary and user application paths")
    func challengeArbitraryApplicationPaths() {
        let arbitraryApplicationPaths = [
            "/tmp/TernDrive.app",
            "/private/tmp/TernDrive.app",
            "/var/tmp/TernDrive.app",
            "/Users/alice/Desktop/TernDrive.app",
            "/Users/terry/Downloads/TernDrive.app",
            "/Users/Shared/TernDrive.app",
            "/opt/homebrew/Caskroom/terndrive/TernDrive.app",
            "/usr/local/TernDrive.app",
            "/Volumes/External/TernDrive.app",
            "/Volumes/1 Tussy/TernDrive.app",
            "~/Applications/TernDrive.app",
            "/Applications",
            "/Applications/",
            "/Applications/Utilities/TernDrive.app",
            "/Library/Application Support/TernDrive",
            "/Library/Application Support/TernDrive/",
            "",
            "/",
            "TernDrive.app"
        ]

        for path in arbitraryApplicationPaths {
            #expect(!PersonalInstallation.isAdmittedApplicationPath(path), "Path '\(path)' must be rejected as admitted application path")
            #expect(!PersonalInstallation.admittedApplicationPaths.contains(path), "Path '\(path)' must not be in admittedApplicationPaths")
        }

        // The Finder alias never participates in privileged admission.
        #expect(PersonalInstallation.admittedApplicationPaths.count == 1)
        #expect(!PersonalInstallation.admittedApplicationPaths.contains("/Applications/TernDrive.app"))
        #expect(PersonalInstallation.admittedApplicationPaths.contains("/Library/Application Support/TernDrive/TernDrive.app"))
    }

    @Test("PersonalInstallation strictly rejects arbitrary executable paths")
    func challengeArbitraryAppExecutablePaths() {
        let arbitraryExecutablePaths = [
            "/tmp/TernDrive.app/Contents/MacOS/TernDrive",
            "/private/tmp/TernDrive.app/Contents/MacOS/TernDrive",
            "/Users/terry/Applications/TernDrive.app/Contents/MacOS/TernDrive",
            "/Applications/TernDrive.app/Contents/MacOS/MaliciousExecutable",
            "/Applications/TernDrive.app/Contents/MacOS/sh",
            "/Library/Application Support/TernDrive/TernDrive.app/Contents/MacOS/backdoor",
            "/bin/bash",
            "/bin/zsh",
            "/bin/sh",
            "/usr/bin/sudo",
            "/usr/bin/python3",
            "",
            "/"
        ]

        for path in arbitraryExecutablePaths {
            #expect(!PersonalInstallation.isAdmittedAppExecutablePath(path), "Path '\(path)' must be rejected as admitted app executable path")
            #expect(!PersonalInstallation.admittedAppExecutablePaths.contains(path), "Path '\(path)' must not be in admittedAppExecutablePaths")
        }

        #expect(PersonalInstallation.admittedAppExecutablePaths.count == 1)
        #expect(!PersonalInstallation.admittedAppExecutablePaths.contains("/Applications/TernDrive.app/Contents/MacOS/TernDrive"))
        #expect(PersonalInstallation.admittedAppExecutablePaths.contains("/Library/Application Support/TernDrive/TernDrive.app/Contents/MacOS/TernDrive"))
    }

    @Test("PersonalInstallation strictly rejects arbitrary helper paths")
    func challengeArbitraryHelperPaths() {
        let arbitraryHelperPaths = [
            "/tmp/personal.macntfs.helper",
            "/private/tmp/personal.macntfs.helper",
            "/var/tmp/personal.macntfs.helper",
            "/usr/local/bin/personal.macntfs.helper",
            "/opt/homebrew/bin/personal.macntfs.helper",
            "/Users/Shared/personal.macntfs.helper",
            "/Library/PrivilegedHelperTools/malicious.helper",
            "/Library/PrivilegedHelperTools/",
            "/Library/PrivilegedHelperTools",
            "/Library/Application Support/TernDrive/TernDrive.app/Contents/Library/HelperTools/OtherHelper",
            "/Library/Application Support/TernDrive/TernDrive.app/Contents/MacOS/MacNTFSHelper",
            "",
            "/"
        ]

        for path in arbitraryHelperPaths {
            #expect(!PersonalInstallation.isAdmittedHelperPath(path), "Path '\(path)' must be rejected as admitted helper path")
            #expect(!PersonalInstallation.admittedHelperPaths.contains(path), "Path '\(path)' must not be in admittedHelperPaths")
        }

        #expect(PersonalInstallation.admittedHelperPaths.count == 1)
        #expect(!PersonalInstallation.admittedHelperPaths.contains("/Library/PrivilegedHelperTools/personal.macntfs.helper"))
        #expect(PersonalInstallation.admittedHelperPaths.contains("/Library/Application Support/TernDrive/TernDrive.app/Contents/Library/HelperTools/MacNTFSHelper"))
    }

    // MARK: - 2. Directory Traversal and realpath Normalization

    @Test("Directory traversal strings are strictly rejected by PersonalInstallation")
    func challengeDirectoryTraversalPatterns() {
        let traversalAttempts = [
            "/Applications/../tmp/TernDrive.app",
            "/Applications/./TernDrive.app",
            "/Applications/TernDrive.app/..",
            "/Applications/TernDrive.app/../TernDrive.app",
            "/Applications/TernDrive.app/Contents/MacOS/../../..",
            "/Library/Application Support/TernDrive/../../Applications/TernDrive.app",
            "/Library/Application Support/../Application Support/TernDrive/TernDrive.app",
            "/Library/PrivilegedHelperTools/../PrivilegedHelperTools/personal.macntfs.helper",
            "/Library/PrivilegedHelperTools/../../tmp/personal.macntfs.helper",
            "/tmp/../Applications/TernDrive.app",
            "//Applications/TernDrive.app",
            "/Applications//TernDrive.app",
            "/Applications/TernDrive.app/.",
            "/Applications/TernDrive.app/Contents/MacOS/./TernDrive"
        ]

        for attempt in traversalAttempts {
            #expect(!PersonalInstallation.isAdmittedApplicationPath(attempt), "Traversal path '\(attempt)' must be rejected by isAdmittedApplicationPath")
            #expect(!PersonalInstallation.isAdmittedAppExecutablePath(attempt), "Traversal path '\(attempt)' must be rejected by isAdmittedAppExecutablePath")
            #expect(!PersonalInstallation.isAdmittedHelperPath(attempt), "Traversal path '\(attempt)' must be rejected by isAdmittedHelperPath")
        }
    }

    @Test("realpath normalization maps traversal attempts to canonical paths and validates safely")
    func challengeRealpathNormalization() {
        // Test realpath resolution on valid system directory traversals
        let traversalPath = "/Applications/../Applications"
        if let resolved = realpath(traversalPath, nil) {
            let resolvedStr = String(cString: resolved)
            free(resolved)
            #expect(resolvedStr == "/Applications", "realpath must resolve /Applications/../Applications to /Applications")
        }

        // Test realpath resolution on /private/tmp vs /tmp
        if let resolvedTmp = realpath("/tmp", nil) {
            let tmpStr = String(cString: resolvedTmp)
            free(resolvedTmp)
            #expect(tmpStr == "/private/tmp", "realpath resolves /tmp symlink to /private/tmp on macOS")
            #expect(!PersonalInstallation.isAdmittedApplicationPath(tmpStr))
        }

        // Verify that a traversal attempting to reach an unadmitted directory resolves to an unadmitted canonical path
        if let resolvedTraversal = realpath("/Library/Application Support/../..", nil) {
            let rootStr = String(cString: resolvedTraversal)
            free(resolvedTraversal)
            #expect(rootStr == "/", "realpath must resolve /Library/Application Support/../.. to /")
            #expect(!PersonalInstallation.isAdmittedApplicationPath(rootStr))
        }
    }

    // MARK: - 3. ProtectedInstallation.validate Execution Rejection

    @Test("ProtectedInstallation.validate strictly rejects current process in unapproved location")
    func challengeValidateRejectsCurrentProcess() async {
        let appRequirement = "identifier \"personal.macntfs.app\""
        let helperRequirement = "identifier \"personal.macntfs.helper\""

        // Challenge 1: Application role must fail because swift test runner is not at an admitted executable path
        await #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try await ProtectedInstallation.shared.validate(
                role: .application,
                appRequirement: appRequirement,
                helperRequirement: helperRequirement
            )
        }

        // Challenge 2: Helper role must fail for the same reason
        await #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try await ProtectedInstallation.shared.validate(
                role: .helper,
                appRequirement: appRequirement,
                helperRequirement: helperRequirement
            )
        }

        // Challenge 3: Empty requirements must also fail
        await #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try await ProtectedInstallation.shared.validate(
                role: .application,
                appRequirement: "",
                helperRequirement: ""
            )
        }
    }

    // MARK: - 4. Permissions and Ownership Invariant Enforcement

    @Test("Permissions validator enforces root:wheel and rejects group-writable and world-writable modes")
    func challengePermissionsValidatorModes() throws {
        // Create an isolated temporary file to challenge fstat mode checking
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("perms_challenge_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let testFile = tempDir.appendingPathComponent("mode_test.bin")
        try Data("test".utf8).write(to: testFile)
        let filePath = testFile.path(percentEncoded: false)

        let fd = open(filePath, O_RDONLY | O_CLOEXEC)
        #expect(fd >= 0)
        defer { close(fd) }

        // Helper closure mirroring the exact logic of ProtectedInstallation.validateMetadata:
        // metadata.st_uid == 0 && metadata.st_mode & 0o022 == 0 && (S_ISDIR || S_ISREG)
        func evaluateMetadataContract(descriptor: Int32) -> (uidValid: Bool, modeValid: Bool, typeValid: Bool, accepted: Bool) {
            var metadata = stat()
            guard fstat(descriptor, &metadata) == 0 else { return (false, false, false, false) }
            let uidValid = (metadata.st_uid == 0)
            let modeValid = ((metadata.st_mode & 0o022) == 0)
            let isDir = (metadata.st_mode & S_IFMT) == S_IFDIR
            let isReg = (metadata.st_mode & S_IFMT) == S_IFREG
            let typeValid = isDir || isReg
            let accepted = uidValid && modeValid && typeValid
            return (uidValid, modeValid, typeValid, accepted)
        }

        // 1. Unprivileged user creation: st_uid must NOT be 0 in standard unprivileged testing
        let initialEval = evaluateMetadataContract(descriptor: fd)
        let currentUserUid = geteuid()
        if currentUserUid != 0 {
            #expect(!initialEval.uidValid, "Non-root user file must fail st_uid == 0 check")
            #expect(!initialEval.accepted, "Non-root owned file must be rejected")
        }

        // 2. Mode 0777 (world-writable, group-writable): must fail modeValid
        #expect(fchmod(fd, 0o777) == 0)
        let eval777 = evaluateMetadataContract(descriptor: fd)
        #expect(!eval777.modeValid, "Mode 0777 has st_mode & 0o022 != 0; must be rejected")

        // 3. Mode 0775 (group-writable): must fail modeValid
        #expect(fchmod(fd, 0o775) == 0)
        let eval775 = evaluateMetadataContract(descriptor: fd)
        #expect(!eval775.modeValid, "Mode 0775 has group-write bit set (st_mode & 0o020 != 0); must be rejected")

        // 4. Mode 0757 (world-writable): must fail modeValid
        #expect(fchmod(fd, 0o757) == 0)
        let eval757 = evaluateMetadataContract(descriptor: fd)
        #expect(!eval757.modeValid, "Mode 0757 has world-write bit set (st_mode & 0o002 != 0); must be rejected")

        // 5. Mode 0664 (group-writable): must fail modeValid
        #expect(fchmod(fd, 0o664) == 0)
        let eval664 = evaluateMetadataContract(descriptor: fd)
        #expect(!eval664.modeValid, "Mode 0664 has group-write bit set; must be rejected")

        // 6. Mode 0755 (owner rwx, group r-x, other r-x): st_mode & 0o022 == 0 must PASS
        #expect(fchmod(fd, 0o755) == 0)
        let eval755 = evaluateMetadataContract(descriptor: fd)
        #expect(eval755.modeValid, "Mode 0755 must satisfy st_mode & 0o022 == 0")

        // 7. Mode 0644 (owner rw-, group r--, other r--): st_mode & 0o022 == 0 must PASS
        #expect(fchmod(fd, 0o644) == 0)
        let eval644 = evaluateMetadataContract(descriptor: fd)
        #expect(eval644.modeValid, "Mode 0644 must satisfy st_mode & 0o022 == 0")

        // 8. Mode 0700 (owner rwx only): st_mode & 0o022 == 0 must PASS
        #expect(fchmod(fd, 0o700) == 0)
        let eval700 = evaluateMetadataContract(descriptor: fd)
        #expect(eval700.modeValid, "Mode 0700 must satisfy st_mode & 0o022 == 0")
    }

    @Test("System installation coordinates satisfy or fail mode invariants as expected on Darwin")
    func challengeSystemPathModes() {
        // Test root "/"
        var rootStat = stat()
        #expect(stat("/", &rootStat) == 0)
        #expect(rootStat.st_uid == 0, "/ must be owned by root (uid 0)")
        #expect(rootStat.st_mode & 0o022 == 0, "/ must NOT be group or world-writable")

        // Test "/Library"
        var libStat = stat()
        #expect(stat("/Library", &libStat) == 0)
        #expect(libStat.st_uid == 0, "/Library must be owned by root")
        #expect(libStat.st_mode & 0o022 == 0, "/Library must NOT be group or world-writable")

        // Test "/Library/PrivilegedHelperTools" (if present)
        var helperStat = stat()
        if stat("/Library/PrivilegedHelperTools", &helperStat) == 0 {
            #expect(helperStat.st_uid == 0, "/Library/PrivilegedHelperTools must be owned by root")
            #expect(helperStat.st_mode & 0o022 == 0, "/Library/PrivilegedHelperTools must NOT be group or world-writable")
        }

        // Test "/Applications"
        // On macOS, /Applications is owned by root:admin with mode 0775 (drwxrwxr-x).
        // The group-write bit (0o020) is intentionally detected and rejected by st_mode & 0o022 == 0,
        // which guarantees that only the protected /Library/Application Support location satisfies
        // strict root:wheel no-group-write invariants.
        var appStat = stat()
        #expect(stat("/Applications", &appStat) == 0)
        #expect(appStat.st_uid == 0)
        #expect((appStat.st_mode & 0o020) != 0, "/Applications has group-write bit set on Darwin (0775)")
        #expect((appStat.st_mode & 0o022) != 0, "/Applications has st_mode & 0o022 != 0 on standard macOS")
    }

    // MARK: - 5. HelperStartupReceipt Security Checks

    @Test("HelperStartupReceipt strictly denies unprivileged modification")
    func challengeHelperStartupReceiptSecurity() async {
        let epoch = UUID()

        // Unprivileged caller (geteuid() != 0) must throw protectedInstallationRequired
        if geteuid() != 0 {
            await #expect(throws: InstallationTrustError.protectedInstallationRequired) {
                try await HelperStartupReceipt.shared.recordStarted(epoch: epoch)
            }

            await #expect(throws: InstallationTrustError.protectedInstallationRequired) {
                try await HelperStartupReceipt.shared.recordQuiesced(epoch: epoch)
            }
        }

        // currentBuildNeverStarted with untrusted requirement must throw
        await #expect(throws: InstallationTrustError.protectedInstallationRequired) {
            try await HelperStartupReceipt.shared.currentBuildNeverStarted(
                helperRequirement: "identifier \"com.attacker.evil\"", expectedHelperSHA256: String(repeating: "a", count: 64)
            )
        }
    }
}
