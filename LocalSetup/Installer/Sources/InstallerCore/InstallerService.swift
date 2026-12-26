import AppKit
import Foundation
import Darwin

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

/// Owns blocking filesystem, signature, process and AppleScript work on a dedicated dispatch executor.
public actor NativeInstallerService: InstallerServicing {
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.installer.work", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let bundleURL: URL
    private var activeProcess: Process?
    private var setupRequestInProgress = false
    private var reportIDs: Set<UUID> = []
    private var verifiedNewApplication: InstalledApplication?
    public init(bundleURL: URL) { self.bundleURL = bundleURL }

    public func stage(_ binding: InstallerPayloadBinding) throws -> StagedInstallerPackage {
        try ensureNoProcess()
        verifiedNewApplication = nil
        guard getuid() != 0, geteuid() == getuid(), binding.isValid else { throw InstallerFailure.invalidPayload }
        try InstallerTrust.signature(path: bundleURL.path, identifier: "personal.macntfs.installer")
        let source = bundleURL.appending(path: "Contents/Resources/TernDrive.pkg")
        guard try InstallerTrust.digest(path: source.path, limit: InstallerContract.maximumPackageBytes) == binding.packageSHA256 else {
            throw InstallerFailure.invalidPayload
        }
        let directory = URL(fileURLWithPath: "/private/tmp/TernDriveInstall-" + UUID().uuidString, isDirectory: true)
        try InstallerTrust.privateDirectory(directory.path)
        let stage = StagedInstallerPackage(directory: directory, package: directory.appending(path: "TernDrive.pkg"), log: directory.appending(path: "installer.log"))
        try FileManager.default.copyItem(at: source, to: stage.package)
        guard chmod(stage.package.path, 0o600) == 0,
              try InstallerTrust.digest(path: stage.package.path, limit: InstallerContract.maximumPackageBytes) == binding.packageSHA256 else {
            throw InstallerFailure.invalidPayload
        }
        try append("TernDrive installer \(binding.version) (\(binding.build))\nPackage SHA256: \(binding.packageSHA256)\n", to: stage.log)
        return stage
    }

    public func installedApplication() throws -> InstalledApplication? { try InstallerTrust.installedApplication() }

    public func quitApplication(expected: InstalledApplication?) async throws {
        guard try InstallerTrust.installedApplication() == expected else { throw InstallerFailure.untrustedInstallation }
        let running = await InstalledGUI.running()
        guard running.isEmpty || expected != nil else { throw InstallerFailure.otherApplicationCopy }
        for application in running {
            guard application.bundlePath == InstallerContract.applicationPath,
                  application.executablePath == InstallerContract.executablePath else { throw InstallerFailure.otherApplicationCopy }
            try InstallerTrust.runningApplication(pid: application.pid)
            try await InstalledGUI.requestTermination(application)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        while !(await InstalledGUI.running()).isEmpty {
            guard ContinuousClock.now < deadline else { throw InstallerFailure.applicationDidNotQuit }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    public func unregister(expected: InstalledApplication, stage: StagedInstallerPackage) async throws -> Bool {
        guard try InstallerTrust.installedApplication() == expected else { throw InstallerFailure.untrustedInstallation }
        return try await runSetup(.unregister, stage: stage).permitsReplacement()
    }

    public func install(stage: StagedInstallerPackage, binding: InstallerPayloadBinding) throws {
        try ensureNoProcess()
        guard try InstallerTrust.digest(path: stage.package.path, limit: InstallerContract.maximumPackageBytes) == binding.packageSHA256 else {
            throw InstallerFailure.invalidPayload
        }
        let command = try InstallerShell.privilegedCommand(package: stage.package, digest: binding.packageSHA256)
        guard let script = NSAppleScript(source: InstallerShell.appleScript(command: command)) else { throw InstallerFailure.installationFailed }
        try append("Opening the native macOS administrator dialog. The protected package copy is checked again before Installer runs.\n", to: stage.log)
        var details: NSDictionary?
        let result = script.executeAndReturnError(&details)
        if let details {
            let number = details[NSAppleScript.errorNumber] as? Int
            let message = details[NSAppleScript.errorMessage] as? String ?? "macOS installer request failed."
            try append("macOS result \(number ?? 0): \(message.prefix(32_768))\n", to: stage.log)
            if number == -128 { throw InstallerFailure.administratorCancelled }
            throw InstallerFailure.installationFailed
        }
        try append("\(result.stringValue?.prefix(65_536) ?? "")\nPackage installation completed.\n", to: stage.log)
    }

    public func verifyInstalled(_ binding: InstallerPayloadBinding) throws {
        guard let installed = try InstallerTrust.installedApplication(),
              installed.applicationSHA256 == binding.applicationSHA256,
              installed.helperSHA256 == binding.helperSHA256 else { throw InstallerFailure.installedBytesMismatch }
        verifiedNewApplication = installed
    }

    public func registerAndCheck(stage: StagedInstallerPackage) async throws -> InstalledHelperReadiness {
        let registration = try await runSetup(.register, stage: stage)
        if registration.setupState == "approvalRequired" { return .approvalRequired }
        guard registration.status == "registration-request-completed", registration.setupState == "enabled" else { return .unavailable }
        let handshake = try await runSetup(.handshake, stage: stage)
        return handshake.status == "authenticated-root-handshake-and-catalog-passed" ? .ready : .unavailable
    }

    public func restoreRegistration(expected: InstalledApplication, stage: StagedInstallerPackage) async throws {
        guard try InstallerTrust.installedApplication() == expected else { throw InstallerFailure.untrustedInstallation }
        let report = try await runSetup(.register, stage: stage)
        guard report.status == "registration-request-completed" else { throw InstallerFailure.setupFailed }
    }

    public func launchApplication() async throws {
        try ensureNoProcess()
        guard let installed = try InstallerTrust.installedApplication() else { throw InstallerFailure.untrustedInstallation }
        guard verifiedNewApplication == nil || verifiedNewApplication == installed else { throw InstallerFailure.installedBytesMismatch }
        try await InstalledGUI.open()
    }

    private enum SetupCommand: String {
        case unregister = "--helper-unregister-smoke"
        case register = "--helper-register-smoke"
        case handshake = "--helper-smoke"
    }

    private func ensureNoProcess() throws {
        guard !setupRequestInProgress else { throw InstallerFailure.commandStillRunning }
        if let activeProcess, activeProcess.isRunning { throw InstallerFailure.commandStillRunning }
        activeProcess = nil
    }

    private func runSetup(_ command: SetupCommand, stage: StagedInstallerPackage) async throws -> HelperSetupReport {
        try ensureNoProcess()
        guard await InstalledGUI.running().isEmpty else { throw InstallerFailure.applicationDidNotQuit }
        try ensureNoProcess()
        setupRequestInProgress = true
        defer { setupRequestInProgress = false }
        guard let installed = try InstallerTrust.installedApplication() else { throw InstallerFailure.untrustedInstallation }
        guard verifiedNewApplication == nil || verifiedNewApplication == installed else { throw InstallerFailure.installedBytesMismatch }
        let diagnostic = stage.directory.appending(path: "Setup-" + UUID().uuidString, directoryHint: .isDirectory)
        try InstallerTrust.privateDirectory(diagnostic.path)
        let outputURL = diagnostic.appending(path: "setup-output.log")
        let log = try logHandle(outputURL)
        defer { try? log.close() }
        // Darwin Foundation uses the per-user temporary directory even when TMPDIR is supplied.
        // Older installed apps expose no report-path/nonce input. Preserve their previous report,
        // then require a new ID, bounded timestamp and this child's success marker.
        let reportURL = FileManager.default.temporaryDirectory.appending(path: "TernDrive-helper-smoke.json")
        var previousMetadata = stat()
        if lstat(reportURL.path, &previousMetadata) == 0 {
            let previous = try InstallerTrust.boundedPrivateRead(reportURL, maximum: 262_144)
            let preserved = diagnostic.appending(path: "previous-report.json")
            try previous.write(to: preserved, options: .withoutOverwriting)
            guard chmod(preserved.path, 0o600) == 0 else { throw InstallerFailure.staleReport }
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            if let previous = try? decoder.decode(HelperSetupReport.self, from: previous) { reportIDs.insert(previous.invocationID) }
        } else if errno != ENOENT { throw InstallerFailure.staleReport }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: InstallerContract.executablePath)
        process.arguments = [command.rawValue]
        process.currentDirectoryURL = diagnostic
        guard let user = getpwuid(getuid()), let home = user.pointee.pw_dir, let name = user.pointee.pw_name else {
            throw InstallerFailure.setupFailed
        }
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8",
                               "HOME": String(cString: home), "USER": String(cString: name), "LOGNAME": String(cString: name),
                               "TMPDIR": diagnostic.path + "/"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = log; process.standardError = log
        let started = Date()
        try append("\(command.rawValue) started \(started.ISO8601Format()).\n", to: stage.log)
        try process.run()
        activeProcess = process
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        // A timed-out child remains owned by this service and is never terminated by the installer.
        while process.isRunning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        guard !process.isRunning else { throw InstallerFailure.commandStillRunning }
        activeProcess = nil
        let output = try InstallerTrust.boundedPrivateRead(outputURL, maximum: 1_048_576)
        try append(String(decoding: output.prefix(65_536), as: UTF8.self) + "\n", to: stage.log)
        let bytes = try InstallerTrust.boundedPrivateRead(reportURL, maximum: 262_144)
        let report = try SetupReportValidation.decode(bytes, mode: command.rawValue, started: started, finished: Date(), seenIDs: reportIDs,
                                                     output: output, reportPath: reportURL.path)
        reportIDs.insert(report.invocationID)
        let preserved = diagnostic.appending(path: "result-report.json")
        try bytes.write(to: preserved, options: .withoutOverwriting)
        guard chmod(preserved.path, 0o600) == 0 else { throw InstallerFailure.staleReport }
        try append("Setup result: \(report.status); ServiceManagement: \(report.setupState ?? "unknown"); failure: \(report.failure ?? "none").\n", to: stage.log)
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw InstallerFailure.setupFailed }
        return report
    }

    private func append(_ message: String, to url: URL) throws {
        let handle = try logHandle(url)
        defer { try? handle.close() }
        try handle.write(contentsOf: Data(message.utf8))
    }

    private func logHandle(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw InstallerFailure.systemFailure("The private installer log could not be opened.") }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG, metadata.st_uid == getuid(),
              metadata.st_nlink == 1, metadata.st_mode & 0o077 == 0 else { close(fd); throw InstallerFailure.invalidPayload }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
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

private struct InstalledGUIIdentity: Sendable {
    let pid: Int32
    let launched: Date?
    let bundlePath: String?
    let executablePath: String?
}

@MainActor private enum InstalledGUI {
    static func running() -> [InstalledGUIIdentity] {
        NSRunningApplication.runningApplications(withBundleIdentifier: "personal.macntfs.app").map {
            InstalledGUIIdentity(pid: $0.processIdentifier, launched: $0.launchDate,
                                 bundlePath: $0.bundleURL?.path, executablePath: $0.executableURL?.path)
        }
    }
    static func requestTermination(_ identity: InstalledGUIIdentity) throws {
        guard let application = NSRunningApplication(processIdentifier: identity.pid) else { return }
        guard !application.isTerminated, application.launchDate == identity.launched,
              application.bundleURL?.path == InstallerContract.applicationPath,
              application.executableURL?.path == InstallerContract.executablePath else { throw InstallerFailure.otherApplicationCopy }
        guard application.terminate() else { throw InstallerFailure.applicationDidNotQuit }
    }
    static func open() async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: InstallerContract.applicationPath), configuration: configuration)
    }
}
