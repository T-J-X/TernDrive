import Foundation

/// A narrowly scoped validation failure. This module never installs or changes ownership.
public enum InstallationTrustError: Error, Sendable {
    case protectedInstallationRequired
}

/// Only the package's protected app and its embedded daemon participate in privileged setup.
/// The Finder alias is a launch convenience. A standalone helper is a separate installation.
public enum PersonalInstallation: Sendable {
    static let supportDirectory = "/Library/Application Support/TernDrive"
    public static let applicationPath = supportDirectory + "/TernDrive.app"
    public static let helperPath = applicationPath + "/Contents/Library/HelperTools/MacNTFSHelper"
    public static let appExecutablePath = applicationPath + "/Contents/MacOS/TernDrive"

    public static let admittedApplicationPaths = [applicationPath]
    public static let admittedAppExecutablePaths = [appExecutablePath]
    public static let admittedHelperPaths = [helperPath]

    public static func isAdmittedApplicationPath(_ path: String) -> Bool {
        admittedApplicationPaths.contains(path)
    }

    public static func isAdmittedHelperPath(_ path: String) -> Bool {
        admittedHelperPaths.contains(path)
    }

    public static func isAdmittedAppExecutablePath(_ path: String) -> Bool {
        admittedAppExecutablePaths.contains(path)
    }
}

/// The two setup clients can send only their dedicated, non-operational requests.
package enum HelperSessionScope: Sendable {
    case normal
    case maintenance
    case frozenFixture(expectedSHA256: String)
}

/// The existing root-owned JSON format. A different build's receipt cannot establish
/// that the installed helper never ran, even when its signature is valid.
struct HelperStartupRecord: Codable, Sendable {
    let schema: Int
    let helperSHA256: String
    let epoch: UUID

    /// Only a freshly admitted root daemon publishes a new epoch. A prior valid build's
    /// receipt may survive an independently settled upgrade. It cannot authorize recovery.
    static func forStartup(previous: Self?, installedSHA256: String, epoch: UUID) throws -> Self {
        try previous?.requireValidFormat()
        let record = Self(schema: 1, helperSHA256: installedSHA256, epoch: epoch)
        try record.requireValidFormat()
        return record
    }

    private func requireValidFormat() throws {
        guard schema == 1, Self.isDigest(helperSHA256) else {
            throw InstallationTrustError.protectedInstallationRequired
        }
    }

    func requireMatch(installedSHA256: String, epoch expectedEpoch: UUID) throws {
        try requireValidFormat()
        guard helperSHA256 == installedSHA256, expectedEpoch == epoch else {
            throw InstallationTrustError.protectedInstallationRequired
        }
    }

    /// A client must correlate the authenticated daemon's epoch with the installed helper.
    /// A cancelled unregister may be retried after the daemon removed its own receipt.
    /// The frozen fixture predates receipts and is pinned independently to its exact bytes.
    static func requireHandshake(_ current: Self?, installedSHA256: String, epoch: UUID,
                                 scope: HelperSessionScope) throws {
        guard isDigest(installedSHA256) else { throw InstallationTrustError.protectedInstallationRequired }
        switch scope {
        case .normal:
            guard let current else { throw InstallationTrustError.protectedInstallationRequired }
            try current.requireMatch(installedSHA256: installedSHA256, epoch: epoch)
        case .maintenance:
            try current?.requireMatch(installedSHA256: installedSHA256, epoch: epoch)
        case .frozenFixture(let expectedSHA256):
            guard current == nil, installedSHA256 == expectedSHA256 else {
                throw InstallationTrustError.protectedInstallationRequired
            }
        }
    }

    /// Only an already completed removal by this same daemon can explain a missing receipt.
    /// The caller sets completed only after unlink and directory synchronization both succeed.
    static func receiptToRetire(current: Self?, completed: Self?, installedSHA256: String, epoch: UUID) throws -> Self? {
        guard current == nil || completed == nil, let record = current ?? completed else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        try record.requireMatch(installedSHA256: installedSHA256, epoch: epoch)
        return current
    }

    /// Absence is only one prerequisite. The caller must also verify the signed receipt
    /// contract or an exact legacy build, its failure state, and lack of active workers.
    static func hasNoReceipt(_ record: Self?, expectedSHA256: String, installedSHA256: String) throws -> Bool {
        guard isDigest(expectedSHA256), expectedSHA256 == installedSHA256 else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        guard let record else { return true }
        try record.requireValidFormat()
        guard record.helperSHA256 == installedSHA256 else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        return false
    }

    private static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// A service label alone cannot distinguish the embedded daemon from an older standalone job.
/// Unexpected or conflicting descriptions require manual review, never automatic unregistration.
package enum UnstartedHelperObservation {
    package static func matches(job: String, processes: String) -> Bool {
        let fields = job.split(separator: "\n").compactMap { line -> (String, String)? in
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { return nil }
            return (pair[0].trimmingCharacters(in: .whitespaces), pair[1].trimmingCharacters(in: .whitespaces))
        }
        func values(_ name: String) -> [String] {
            fields.compactMap { key, value in key == name ? value : nil }
        }
        guard values("program") == [PersonalInstallation.helperPath],
              values("last exit code") == ["78: EX_CONFIG"], values("active count") == ["0"],
              values("pid").isEmpty, !values("state").contains(where: { $0.hasPrefix("running") }) else {
            return false
        }
        guard !processes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !processes.split(separator: "\n").contains { line in
            let path = line.trimmingCharacters(in: .whitespaces)
            return path.hasSuffix("/MacNTFSHelper") || path.hasSuffix("/personal.macntfs.helper") ||
                path.hasSuffix("/ntfs-3g") || path.hasSuffix("/ntfs-worker-launcher")
        }
    }
}
