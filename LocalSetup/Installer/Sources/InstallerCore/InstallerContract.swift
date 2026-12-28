import Foundation

public struct InstallerPayloadBinding: Sendable, Equatable {
    public let version: String
    public let build: String
    public let packageSHA256: String
    public let applicationSHA256: String
    public let helperSHA256: String

    public init(version: String, build: String, packageSHA256: String, applicationSHA256: String, helperSHA256: String) {
        self.version = version; self.build = build; self.packageSHA256 = packageSHA256
        self.applicationSHA256 = applicationSHA256; self.helperSHA256 = helperSHA256
    }

    public var isValid: Bool {
        version.range(of: #"\A[0-9]+(?:\.[0-9]+)*\z"#, options: .regularExpression) != nil &&
        build.range(of: #"\A[0-9]+\z"#, options: .regularExpression) != nil &&
        [packageSHA256, applicationSHA256, helperSHA256].allSatisfy(InstallerContract.isDigest)
    }
}

public enum InstallerContract {
    // The standalone installer is staged without MacNTFSCore. Keep this in sync with
    // HelperProtocolIdentity.version for the new app, independently of the previous app.
    static let helperProtocolVersion = 2
    public static let signingCertificate = "7294EFC385DC50FEABBD01A0253D99339B167F76"
    public static let applicationPath = "/Library/Application Support/TernDrive/TernDrive.app"
    public static let executablePath = applicationPath + "/Contents/MacOS/TernDrive"
    public static let helperPath = applicationPath + "/Contents/Library/HelperTools/MacNTFSHelper"
    public static let maximumPackageBytes: Int64 = 536_870_912

    public static func requirement(identifier: String) -> String {
        "identifier \"\(identifier)\" and certificate leaf = H\"\(signingCertificate)\""
    }
    public static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

public struct InstalledApplication: Sendable, Equatable {
    public let applicationSHA256: String
    public let helperSHA256: String
    public init(applicationSHA256: String, helperSHA256: String) {
        self.applicationSHA256 = applicationSHA256; self.helperSHA256 = helperSHA256
    }
}

public struct StagedInstallerPackage: Sendable {
    public let directory: URL
    public let package: URL
    public let log: URL
    public init(directory: URL, package: URL, log: URL) { self.directory = directory; self.package = package; self.log = log }
}

public enum InstallerFailure: Error, Sendable, Equatable {
    case noPayload, invalidPayload, untrustedInstallation, otherApplicationCopy, applicationDidNotQuit
    case needsEject, helperUnavailable, staleReport, commandStillRunning, setupFailed, administratorCancelled
    case installationFailed, installedBytesMismatch, systemFailure(String)

    public var message: String {
        switch self {
        case .noPayload: "This source-check build has no installation package. Use the complete signed installer app."
        case .invalidPayload: "The embedded installation package does not match this installer. Nothing was installed."
        case .untrustedInstallation: "The protected location or signing identity of the installed app could not be verified. Review the installer log before proceeding."
        case .otherApplicationCopy: "Close the other copy of TernDrive, then try again. Only the protected installed app can be closed by this installer."
        case .applicationDidNotQuit: "TernDrive is still closing. Finish its file transfers, close it normally, then try again."
        case .needsEject: "Open TernDrive and eject its mounted drives, then try again. The helper is still responsible for an operation or filesystem."
        case .helperUnavailable: "The installed helper could not confirm that it is safe to update. Open TernDrive to review its helper status, then try again."
        case .staleReport: "The installed app did not return a fresh, verified setup result. Review the installer log before trying again."
        case .commandStillRunning: "The setup request is still running. Wait for it to finish before trying again. No process was stopped."
        case .setupFailed: "The supported helper setup request did not complete. Review the installer log."
        case .administratorCancelled: "Installation was cancelled in the macOS administrator dialog."
        case .installationFailed: "macOS did not finish installing TernDrive. Keep its drives ejected and review the log before retrying."
        case .installedBytesMismatch: "The installed app or helper did not match the package. TernDrive was not launched. Review the log."
        case .systemFailure(let detail): detail
        }
    }
}

public struct HelperSetupReport: Decodable, Sendable {
    public let invocationID: UUID
    public let observedAt: Date
    public let mode: String
    public let status: String
    public let setupState: String?
    public let protocolVersion: Int?
    public let failure: String?
    private let errorDomain: String?
    private let errorCode: Int?
    private let mutationAvailable: Bool?
    private let catalogRevision: UInt64?
    private let diskCount: Int?
    private let protectionComplete: Bool?

    private var hasCatalogFields: Bool {
        catalogRevision != nil || diskCount != nil || protectionComplete != nil
    }

    private var hasNoFailure: Bool {
        failure == nil && errorDomain == nil && errorCode == nil
    }

    private var completedRegistration: Bool {
        mode == "--helper-register-smoke" && status == "registration-request-completed" &&
            hasNoFailure && protocolVersion == nil && mutationAvailable == nil && !hasCatalogFields
    }

    /// A completed request can still be waiting for approval in System Settings.
    /// An enabled registration alone does not establish an authenticated handshake.
    var confirmsEnabledRegistration: Bool {
        completedRegistration && setupState == "enabled"
    }

    var confirmsPendingApproval: Bool {
        completedRegistration && setupState == "approvalRequired"
    }

    /// The helper may be reachable even when mutation is unavailable or protection is incomplete.
    var confirmsCurrentHandshake: Bool {
        mode == "--helper-smoke" && status == "authenticated-root-handshake-and-catalog-passed" &&
            setupState == "enabled" && hasNoFailure && protocolVersion == InstallerContract.helperProtocolVersion &&
            mutationAvailable != nil && catalogRevision != nil && (diskCount ?? -1) >= 0 && protectionComplete != nil
    }

    /// A positive ServiceManagement observation is required even when no registration exists.
    public func permitsReplacement() throws -> Bool {
        guard mode == "--helper-unregister-smoke" else { throw InstallerFailure.staleReport }
        if failure == "operationBusy" || failure == "outcomeUnknown" { throw InstallerFailure.needsEject }
        guard setupState == "notRegistered", !hasCatalogFields else { throw InstallerFailure.helperUnavailable }
        // Legacy apps may omit their negotiated version. A connection that completed
        // before failure is never evidence that the service was absent.
        if let protocolVersion {
            guard (1...InstallerContract.helperProtocolVersion).contains(protocolVersion),
                  protocolVersion < 2 || mutationAvailable != nil else {
                throw InstallerFailure.helperUnavailable
            }
        } else if mutationAvailable != nil { throw InstallerFailure.helperUnavailable }
        if status == "quiescent-unregistration-request-completed", hasNoFailure { return true }
        if status == "failed", failure == "serviceUnavailable", protocolVersion == nil,
           mutationAvailable == nil { return false }
        throw InstallerFailure.helperUnavailable
    }
}

public enum InstalledHelperReadiness: Sendable, Equatable {
    case ready, approvalRequired, unavailable
}

/// Builds one fixed privileged installation command. Every path and digest is validated before interpolation.
public enum InstallerShell {
    public static func privilegedCommand(package: URL, digest: String) throws -> String {
        let directory = package.deletingLastPathComponent()
        let prefix = "TernDriveInstall-"
        guard InstallerContract.isDigest(digest), package.isFileURL,
              package.lastPathComponent == "TernDrive.pkg", directory.deletingLastPathComponent().path == "/private/tmp",
              directory.lastPathComponent.hasPrefix(prefix),
              let token = UUID(uuidString: String(directory.lastPathComponent.dropFirst(prefix.count))),
              directory.lastPathComponent == prefix + token.uuidString else { throw InstallerFailure.invalidPayload }
        let source = shellQuote(package.path)
        return """
        set -eu
        umask 077
        root_stage=$(/usr/bin/mktemp -d /private/tmp/TernDriveInstallRoot.XXXXXXXX)
        trap '/bin/rm -f "$root_stage/TernDrive.pkg"; /bin/rmdir "$root_stage"' EXIT
        /bin/chmod 700 "$root_stage"
        /bin/cp \(source) "$root_stage/TernDrive.pkg"
        /bin/chmod 600 "$root_stage/TernDrive.pkg"
        actual=$(/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C /usr/bin/shasum -a 256 "$root_stage/TernDrive.pkg")
        [ "${actual%% *}" = '\(digest)' ] || { echo 'The protected package hash did not match.' >&2; exit 65; }
        /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C /usr/sbin/installer -pkg "$root_stage/TernDrive.pkg" -target /
        """
    }

    public static func appleScript(command: String) -> String {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\n", with: "\\n")
        return "do shell script \"\(escaped)\" with administrator privileges"
    }

    public static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

/// The OS boundary used by the installer flow; fixture services never launch system actions.
public protocol InstallerServicing: Sendable {
    func stage(_ binding: InstallerPayloadBinding) async throws -> StagedInstallerPackage
    func installedApplication() async throws -> InstalledApplication?
    func quitApplication(expected: InstalledApplication?) async throws
    func unregister(expected: InstalledApplication, stage: StagedInstallerPackage) async throws -> Bool
    func install(stage: StagedInstallerPackage, binding: InstallerPayloadBinding) async throws
    func verifyInstalled(_ binding: InstallerPayloadBinding) async throws
    func registerAndCheck(stage: StagedInstallerPackage) async throws -> InstalledHelperReadiness
    func restoreRegistration(expected: InstalledApplication, stage: StagedInstallerPackage) async throws
    func launchApplication() async throws
}

/// Legacy reports require a new ID/time and the exact report-path marker in this invocation's private output.
public enum SetupReportValidation {
    public static func decode(_ data: Data, mode: String, started: Date, finished: Date, seenIDs: Set<UUID>, output: Data, reportPath: String) throws -> HelperSetupReport {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let marker = "TernDrive helper diagnostic: " + reportPath
        let markers = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).filter { $0 == marker }
        guard let report = try? decoder.decode(HelperSetupReport.self, from: data),
              report.mode == mode, !seenIDs.contains(report.invocationID), markers.count == 1,
              report.observedAt >= started.addingTimeInterval(-1), report.observedAt <= finished.addingTimeInterval(1) else {
            throw InstallerFailure.staleReport
        }
        return report
    }
}
