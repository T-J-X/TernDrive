import SwiftUI
import FilesystemProviders
import Observation
import HelperClient

@MainActor
@Observable
final class ProviderReadinessModel: Equatable {
    private(set) var engineStatus: LocalizedStringResource = "Checking installation…"
    private(set) var bridgeStatus: LocalizedStringResource = "Checking installation…"
    private(set) var hasCompetingProvider = false
    private(set) var helperState = HelperSetupState.signingNotConfigured
    private(set) var setupError: String?
    private(set) var isRegistering = false
    @ObservationIgnored private let helperSetup = HelperSetup()
    @ObservationIgnored private var registrationTask: Task<Void, Never>?

    nonisolated static func == (lhs: ProviderReadinessModel, rhs: ProviderReadinessModel) -> Bool { lhs === rhs }

    func inspect() async {
        refreshHelper()
        let result = await NTFSInstallationInspector.inspect()
        guard !Task.isCancelled else { return }
        if result.hasTernDriveEngineCandidate {
            engineStatus = "Found in a TernDrive location. Helper verification required."
        } else {
            engineStatus = result.engineCandidatePaths.isEmpty ? "No known path found" : "Only an external NTFS-3G path was found"
        }
        if result.hasMacFUSECandidate {
            bridgeStatus = "macFUSE path found. System approval checked separately."
        } else {
            bridgeStatus = result.bridgeCandidatePaths.isEmpty ? "No known path found" : "Only a legacy OSXFUSE path was found"
        }
        hasCompetingProvider = !result.competingProviderPaths.isEmpty
    }

    func refreshHelper() { helperState = helperSetup.state }

    var helperStatus: LocalizedStringResource {
        switch helperState {
        case .signingNotConfigured: "Signing not configured"
        case .protectedInstallationRequired: "Protected installation required"
        case .notRegistered: "Not registered"
        case .approvalRequired: "System approval required"
        case .enabled: "Registered; check operation readiness"
        case .notFound: "Bundled helper not found"
        case .unknown: "Unknown registration state"
        }
    }

    func registerHelper() {
        guard helperState == .notRegistered, !isRegistering else { return }
        isRegistering = true
        registrationTask = Task {
            do {
                try await helperSetup.register()
                setupError = nil
            } catch {
                setupError = error.localizedDescription
            }
            refreshHelper()
            isRegistering = false
            registrationTask = nil
        }
    }

    func openApprovalSettings() { helperSetup.openApprovalSettings() }
}

struct ProviderSettingsView: View {
    let isFixture: Bool
    @Bindable var operations: HelperOperations
    let existingMounts: ExistingMounts
    let nativeOperationUnavailableReason: String?
    var updater: UpdateManager?
    @State private var readiness = ProviderReadinessModel()
    @Environment(\.scenePhase) private var scenePhase

    private var connectionStatus: LocalizedStringResource {
        let connected = operations.isAuthenticated || existingMounts.isConnected
        if isFixture { return connected ? "Fixture connection (simulated)" : "Fixture helper unavailable" }
        return connected ? "Authenticated connection observed" : "Matching helper unavailable"
    }

    var body: some View {
        Form {
            AppIconSettingsView(isFixture: isFixture)
            Section("Automatic Mounting") {
                Toggle("Mount writable after formatting", isOn: $operations.automaticallyMountAfterFormatting)
                    .accessibilityIdentifier("settings.mount-after-format")
                Text("Use this choice by default when reviewing a new NTFS format. TernDrive mounts only the volume created by that confirmed operation, after verification. You can change the choice in each review.")
                    .foregroundStyle(.secondary)
                LabeledContent("Connected native drives", value: String(localized: "Managed by macOS"))
                Text("macOS mounts supported connected drives automatically. TernDrive keeps their status available in the menu bar while the main window is closed.")
                    .foregroundStyle(.secondary)
                ExistingAutomaticMountSettings(model: existingMounts)
            }
            Section("Finder Integration") {
                Text("Select a mounted drive in Finder, then choose Services → Format as NTFS… from its right-click menu.")
                Text("TernDrive identifies the selected volume and opens a whole-drive format review. Nothing is erased until you review the affected contents and confirm in TernDrive.")
                    .foregroundStyle(.secondary)
                Text("Filesystem names on drive icons identify the format; they do not promise writable access. Qualified Linux ext2, ext3, ext4 and Btrfs providers mount read-only; use Existing Volumes to check readiness.")
                    .foregroundStyle(.secondary)
            }
            Section("Local Setup") {
                ProviderStatusRow(title: "Privileged Helper", status: connectionStatus, symbol: "lock.shield", explanation: "The operation models report their current authenticated connections and capabilities separately below. Registration alone does not establish authenticated communication or qualify a provider.")
                if !isFixture {
                    LabeledContent("Service registration") { Text(readiness.helperStatus) }
                    HelperSetupActions(model: readiness)
                }
                ProviderStatusRow(title: "Native Filesystems", status: "Current writable mounts only", symbol: "internaldrive", explanation: "Copying to an eligible current native mount does not require a filesystem helper provider. Read-only, protected, ambiguous and stale mounts remain refused. Native mount changes and eject have separate admission; use Finder when these controls are unavailable.")
                if let nativeOperationUnavailableReason {
                    Text(nativeOperationUnavailableReason).foregroundStyle(.secondary)
                        .accessibilityIdentifier("providers.native-readiness")
                }
                Text(operations.formatAvailability).foregroundStyle(.secondary)
                    .accessibilityIdentifier("providers.format-readiness")
                Text(existingMounts.capabilitySummary).foregroundStyle(.secondary)
                    .accessibilityIdentifier("providers.existing-readiness")
                Text("TernDrive is free to use, including its NTFS features. If macOS mounts an NTFS drive read-only, you can use Finder to copy readable files from it without formatting.")
                    .accessibilityIdentifier("providers.ntfs-access")
                ProviderStatusRow(title: "Copying to NTFS", status: "Requires verification", symbol: "externaldrive", explanation: "Use Existing Volumes for drives that already contain files. Disk Operations manages newly formatted drives. Writing requires an authenticated helper, compatible NTFS-3G and macFUSE versions, and drive checks. TernDrive checks copying separately.")
                if !isFixture {
                    LabeledContent("NTFS-3G engine") { Text(readiness.engineStatus) }
                    LabeledContent("macFUSE bridge") { Text(readiness.bridgeStatus) }
                    if readiness.hasCompetingProvider {
                        Text("Another NTFS provider may be installed. Check which provider manages this volume before requesting write access.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("Updates") {
                LabeledContent("Update checks", value: "Release announcements only")
                if let updater {
                    if !updater.hasConfiguredUpdates {
                        Text("Update checks are unavailable in this build. A configured release feed and public key are required.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if updater.isHomebrewManaged {
                        LabeledContent("Installation Mode", value: "Managed by Homebrew Cask")
                    }
                    HStack {
                        Button(updater.isCheckingForUpdates ? "Checking…" : "Check for Updates…") {
                            updater.checkForUpdates(userInitiated: true, presentAlert: false)
                        }
                        .disabled(!updater.hasConfiguredUpdates || updater.isCheckingForUpdates)
                        if updater.isCheckingForUpdates {
                            ProgressView().controlSize(.small)
                        } else if updater.homebrewCommand != nil {
                            Button("Copy Command") { updater.copyHomebrewCommand() }
                        } else if updater.releasePage != nil {
                            Button("View Releases") { updater.openReleaseOrDownload() }
                        }
                    }
                    if let status = updater.statusMessage {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("About This Build") {
                LabeledContent("Version", value: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"))")
                    .accessibilityIdentifier("providers.build-version")
                LabeledContent("Mode", value: String(localized: isFixture ? "Fixture preview" : "Helper-owned disk operations and native file copying"))
                Text("NTFS-3G is open source. macFUSE has separate terms. Finding an installed tool never enables writing on its own.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Providers")
        .accessibilityIdentifier("providers.screen")
        .task(id: scenePhase) {
            if scenePhase == .active && !isFixture { await readiness.inspect() }
        }
    }
}

private struct HelperSetupActions: View {
    let model: ProviderReadinessModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.helperState == .signingNotConfigured {
                Text("Helper registration is unavailable because this build has no configured peer signing requirement.")
                    .foregroundStyle(.secondary)
            }
            if model.helperState == .protectedInstallationRequired {
                Text("The signed app must be installed in its protected system location before its privileged helper can be registered.")
                    .foregroundStyle(.secondary)
            }
            Button(model.isRegistering ? "Registering…" : "Register Helper", action: model.registerHelper)
                .disabled(model.helperState != .notRegistered || model.isRegistering)
                .accessibilityIdentifier("helper.register")
            if model.helperState == .approvalRequired {
                Button("Open Login Items Settings…", action: model.openApprovalSettings)
            }
            if let error = model.setupError { Text(error).foregroundStyle(.red) }
        }
    }
}

private struct ProviderStatusRow: View {
    let title: LocalizedStringResource
    let status: LocalizedStringResource
    let symbol: String
    let explanation: LocalizedStringResource

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label { Text(title) } icon: { Image(systemName: symbol) }
                    .font(.headline)
                Spacer()
                Text(status).foregroundStyle(.secondary)
            }
            Text(explanation).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }
}
