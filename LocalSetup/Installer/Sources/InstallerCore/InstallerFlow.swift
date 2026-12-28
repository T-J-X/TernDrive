import Foundation

/// UI state describes only boundaries the installer has actually reached.
public enum InstallerPhase: Sendable, Equatable {
    case ready, checking(String), needsEject, installing, verifying
    case installed(InstalledHelperReadiness, String?), cancelled(String?), failed(String)
}

/// One installation attempt at a time. Cancellation is cooperative before the system installer begins.
@MainActor public final class InstallerFlow {
    public private(set) var phase: InstallerPhase = .ready
    public private(set) var isBusy = false
    public private(set) var canCancel = false
    public private(set) var logURL: URL?
    public var changed: (@MainActor () -> Void)?
    private let binding: InstallerPayloadBinding?
    private let service: any InstallerServicing
    private var cancellationRequested = false

    public init(binding: InstallerPayloadBinding?, service: any InstallerServicing) {
        self.binding = binding; self.service = service
    }

    public func cancelBeforeInstallation() {
        guard isBusy, canCancel else { return }
        cancellationRequested = true
        update(.checking("Finishing the current check before cancelling…"))
    }

    public func run() async {
        guard !isBusy else { return }
        isBusy = true; canCancel = true; cancellationRequested = false
        var previous: InstalledApplication?, stage: StagedInstallerPackage?, unregistered = false
        defer { isBusy = false; canCancel = false; changed?() }
        do {
            guard let binding else { throw InstallerFailure.noPayload }
            guard binding.isValid else { throw InstallerFailure.invalidPayload }
            update(.checking("Checking the signed installer and its complete package…"))
            try cancellationBoundary()
            let prepared = try await service.stage(binding)
            stage = prepared; logURL = prepared.log
            try cancellationBoundary()
            previous = try await service.installedApplication()
            try cancellationBoundary()
            update(.checking("Asking TernDrive to close normally…"))
            try cancellationBoundary()
            try await service.quitApplication(expected: previous)
            try cancellationBoundary()
            if let previous {
                update(.checking("Checking that the helper has no active operations or mounted filesystems…"))
                try cancellationBoundary()
                do {
                    unregistered = try await service.unregister(expected: previous, stage: prepared)
                } catch is CancellationError {
                    // The setup process may still be running. A lost result cannot
                    // authorize a second registration request or replacement.
                    update(.cancelled("The package was not installed. The helper registration status is unknown. Wait for setup to finish, then check TernDrive before retrying."))
                    return
                }
            }
            try cancellationBoundary()
            canCancel = false
            update(.installing)
            try await service.install(stage: prepared, binding: binding)
            update(.verifying)
            try await service.verifyInstalled(binding)
            let readiness: InstalledHelperReadiness
            var attention: String?
            do { readiness = try await service.registerAndCheck(stage: prepared) }
            catch {
                readiness = .unavailable
                attention = (error as? InstallerFailure)?.message ?? "TernDrive is installed. Its helper setup still needs attention."
            }
            do { try await service.launchApplication() }
            catch { attention = (error as? InstallerFailure)?.message ?? "TernDrive is installed but could not be opened. Open it from Applications." }
            update(.installed(readiness, attention))
        } catch {
            let failure = error as? InstallerFailure
            // Once the package request starts, only an explicit denial from the
            // administrator dialog establishes that replacement did not begin.
            if (canCancel && error is CancellationError) || (phase == .installing && failure == .administratorCancelled) {
                var restoration: String?
                if unregistered, let previous, let stage {
                    update(.checking("Restoring the previous app’s helper registration…"))
                    do { try await service.restoreRegistration(expected: previous, stage: stage) }
                    catch { restoration = "The previous helper registration could not be confirmed. Open TernDrive to review helper setup and approve it if requested." }
                }
                update(.cancelled(restoration))
            } else if error is CancellationError || failure == .administratorCancelled || (!canCancel && failure == .needsEject) {
                update(.failed("Installation could not be verified. Review the installer log before retrying."))
            } else if failure == .needsEject {
                update(.needsEject)
            } else {
                update(.failed(failure?.message ?? "The installer could not finish this step. Review the log before retrying."))
            }
        }
    }

    public func openInstalledApplication() async {
        guard !isBusy, let binding else { return }
        isBusy = true; changed?()
        defer { isBusy = false; changed?() }
        do { try await service.verifyInstalled(binding); try await service.launchApplication() }
        catch { update(.failed((error as? InstallerFailure)?.message ?? "TernDrive could not be opened.")) }
    }

    public func openCurrentApplicationForEject() async {
        guard !isBusy, phase == .needsEject else { return }
        isBusy = true; changed?()
        defer { isBusy = false; changed?() }
        do { try await service.launchApplication() }
        catch { update(.failed((error as? InstallerFailure)?.message ?? "TernDrive could not be opened.")) }
    }

    private func cancellationBoundary() throws {
        try Task.checkCancellation()
        if cancellationRequested { throw CancellationError() }
    }
    private func update(_ value: InstallerPhase) { phase = value; changed?() }
}
