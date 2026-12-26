import AppKit
import DiskDomain
import HelperClient
import SwiftUI

struct WorkspaceView: View {
    @Bindable var session: AppSession
    @State private var isDiagnosticsExpanded = false
    @State private var isHelperDiagnosticsPresented = false

    private var detailTitle: String {
        switch session.selection {
        case .activity: "Activity"
        case .driveHealth: "Drive Health"
        case .driveRules: "Drive Rules"
        case .bitlocker: "Unlock BitLocker"
        case .bootMedia: "Bootable USB"
        case .recovery: "Recover Files"
        case .backups: "Backups"
        case .storageAnalysis: "Storage Analysis"
        case .existingMounts: "Existing Volumes"
        case .operations: "Disk Operations"
        case .transfers: "Transfers"
        case .providers: "Providers"
        case .device(let deviceID):
            session.externalDevices.first(where: { $0.id == deviceID })?.name ?? "Device Details"
        case .volume:
            session.selectedVolume?.name ?? "Volume Details"
        case nil:
            "TernDrive"
        }
    }

    var body: some View {
        NavigationSplitView {
            DeviceSidebar(session: session)
                .navigationTitle("TernDrive")
                .navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 340)
        } detail: {
            WorkspaceDetail(session: session)
                .navigationTitle(detailTitle)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if session.canOpenSelectedVolumeInFinder {
                    Button {
                        if let volume = session.selectedVolume { session.openVolumeInFinder(volume.id) }
                    } label: {
                        Label("Open in Finder", systemImage: "folder")
                    }
                    .help("Open selected volume in Finder")
                    .accessibilityIdentifier("toolbar.open-finder")
                }
                if session.canCopyToSelectedVolume {
                    Button {
                        session.chooseSourcesForSelectedVolume()
                    } label: {
                        Label("Copy Files…", systemImage: "doc.on.doc")
                    }
                    .help("Copy files to selected volume")
                    .accessibilityIdentifier("toolbar.copy-files")
                }
                if session.canEjectSelectedDevice {
                    Button {
                        session.reviewEject()
                    } label: {
                        Label("Eject", systemImage: "eject")
                    }
                    .help("Eject selected device safely")
                    .accessibilityIdentifier("toolbar.eject")
                }
                Button {
                    session.existingMounts.refresh()
                    session.bitlocker.refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Refresh devices and mount status")
                .accessibilityIdentifier("toolbar.refresh")
            }
        }
        .modifier(HelperOperationPresentation(model: session.operations))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if session.isFixture {
                    if isDiagnosticsExpanded {
                        ScrollView(.vertical) {
                            DiagnosticsFixtureControls(session: session)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                        }
                        .frame(maxHeight: 140)
                        .background(.ultraThinMaterial)
                        Divider()
                    } else {
                        DiagnosticsFixtureControls(session: session)
                            .frame(height: 0)
                            .clipped()
                            .allowsHitTesting(true)
                    }
                } else {
                    if let issue = session.activity.writeIssue {
                        Text(issue.message).foregroundStyle(.orange).padding(6)
                            .font(.caption)
                            .accessibilityIdentifier("activity.history-limited")
                    }
                    if let key = session.activity.focusedKey, session.selection == key.family.owningSelection {
                        ActivityOwnerFocus(key: key)
                    }
                    if let message = session.finderMessage {
                        Text(message).foregroundStyle(.red).textSelection(.enabled)
                            .padding(6)
                            .font(.caption)
                            .accessibilityIdentifier("workspace.finder-error")
                    }
                }
                WorkspaceStatus(
                    session: session,
                    isDiagnosticsExpanded: $isDiagnosticsExpanded,
                    isHelperDiagnosticsPresented: $isHelperDiagnosticsPresented
                )
            }
        }
        .sheet(item: $session.formatReview) { model in
            FormatReviewView(model: model)
        }
        .sheet(item: $session.ejectReview) { model in
            EjectReviewView(model: model)
        }
        .sheet(item: $session.volumeOperation) { model in
            VolumeOperationView(model: model)
        }
        .sheet(isPresented: $isHelperDiagnosticsPresented) {
            HelperDiagnosticsSheet(session: session)
        }
    }
}

private struct DeviceSidebar: View {
    @Bindable var session: AppSession

    var body: some View {
        List(selection: $session.selection) {
            Section("External Devices") {
                if session.externalDevices.isEmpty {
                    Text(session.isLoading ? "Discovering devices…" : "No external devices")
                        .foregroundStyle(.secondary)
                }
                ForEach(session.externalDevices) { device in
                    SidebarDeviceRows(device: device, selection: $session.selection)
                }
            }
            if !session.protectedDevices.isEmpty {
                Section("Protected Storage") {
                    ForEach(session.protectedDevices) { device in
                        SidebarDeviceRows(device: device, selection: $session.selection)
                    }
                }
            }
            Section("Tools") {
                Button { session.selection = .bootMedia } label: { Label("Bootable USB", systemImage: "externaldrive.badge.plus") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.bootMedia)
                    .accessibilityIdentifier("sidebar.boot-media")
                Button { session.selection = .driveRules } label: { Label("Drive Rules", systemImage: "slider.horizontal.3") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.driveRules)
                    .accessibilityIdentifier("sidebar.drive-rules")
                Button { session.selection = .driveHealth } label: { Label("Drive Health", systemImage: "heart.text.square") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.driveHealth)
                    .accessibilityIdentifier("sidebar.drive-health")
                Button { session.selection = .backups } label: { Label("Backups", systemImage: "externaldrive.badge.timemachine") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.backups)
                    .accessibilityIdentifier("sidebar.backups")
                Button { session.selection = .storageAnalysis } label: { Label("Analyze Storage", systemImage: "chart.pie") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.storageAnalysis)
                    .accessibilityIdentifier("sidebar.storage-analysis")
                Button { session.selection = .bitlocker } label: { Label("Unlock BitLocker", systemImage: "lock.open") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.bitlocker)
                    .accessibilityIdentifier("sidebar.bitlocker")
                Button { session.selection = .recovery } label: { Label("Recover Files", systemImage: "arrow.counterclockwise.circle") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.recovery)
                    .accessibilityIdentifier("sidebar.recovery")
            }
            Section("Workspace") {
                Button { session.selection = .existingMounts } label: { Label("Existing Volumes", systemImage: "externaldrive.badge.plus") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.existingMounts)
                    .accessibilityIdentifier("sidebar.existing-mounts")
                Button { session.selection = .operations } label: { Label("Disk Operations", systemImage: "externaldrive.badge.gearshape") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.operations)
                    .accessibilityIdentifier("sidebar.operations")
                Button { session.selection = .transfers } label: { Label("Transfers", systemImage: "doc.on.doc") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.transfers)
                    .accessibilityIdentifier("sidebar.transfers")
                Button { session.selection = .activity } label: { Label("Activity", systemImage: "clock") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.activity)
                    .accessibilityIdentifier("sidebar.activity")
                Button { session.selection = .providers } label: { Label("Providers", systemImage: "externaldrive.badge.checkmark") }
                    .buttonStyle(.plain)
                    .tag(SidebarSelection.providers)
                    .accessibilityIdentifier("sidebar.providers")
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier("device.sidebar")
    }
}

private struct SidebarDeviceRows: View {
    let device: DevicePresentation
    @Binding var selection: SidebarSelection?

    var body: some View {
        DisclosureGroup {
            ForEach(device.volumes) { volume in
                Button { selection = .volume(device.id, volume.id) } label: {
                    HStack(spacing: 8) {
                        FilesystemDriveIcon(filesystem: volume.filesystemKind, size: 16)
                        Text(volume.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        FilesystemBadgeView(kind: volume.filesystemKind)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .tag(SidebarSelection.volume(device.id, volume.id))
                .accessibilityLabel(Text(volume.name))
                .accessibilityValue(Text(volume.filesystem))
                .accessibilityIdentifier("volume.\(volume.id)")
            }
        } label: {
            Button { selection = .device(device.id) } label: {
                DeviceRow(name: device.name, locator: device.locator, isProtected: device.isProtected,
                          filesystem: device.volumes.count == 1 ? device.volumes.first?.filesystemKind : nil,
                          sizeBytes: device.sizeBytes)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(device.name), \(device.locator)")
        }
        .tag(SidebarSelection.device(device.id))
        .accessibilityIdentifier("device.\(device.id)")
    }
}

private struct DeviceRow: View {
    let name: String
    let locator: String
    let isProtected: Bool
    let filesystem: FilesystemKind?
    var sizeBytes: Int64? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                FilesystemDriveIcon(filesystem: filesystem, isProtected: isProtected, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(locator)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if isProtected {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Protected")
                } else if let filesystem {
                    FilesystemBadgeView(kind: filesystem)
                }
            }
            if let size = sizeBytes, size > 0 {
                SegmentedCapacityBar(usedBytes: size, totalBytes: size, barHeight: 4, showLegend: false)
                    .padding(.top, 1)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct WorkspaceDetail: View {
    let session: AppSession

    var body: some View {
        VStack(spacing: 0) {
            switch session.selection {
            case .activity:
                ActivityView(model: session.activity, openOwner: session.showActivityRecord)
            case .driveHealth:
                DriveHealthWorkspace(catalog: session.toolDevices, model: session.driveHealth)
            case .driveRules:
                DriveRulesView(model: session.driveRules, backups: session.backups)
            case .bitlocker:
                BitLockerUnlockView(model: session.bitlocker)
            case .bootMedia:
                BootMediaView(model: session.bootMedia)
            case .recovery:
                RecoveryView(model: session.recovery, historicalKey: session.activity.focusedKey)
            case .backups:
                BackupsView(model: session.backups, historicalKey: session.activity.focusedKey)
            case .storageAnalysis:
                StorageAnalysisView(model: session.storageAnalysis, historicalKey: session.activity.focusedKey)
            case .existingMounts:
                ExistingMountsView(model: session.existingMounts)
            case .operations:
                HelperOperationsView(model: session.operations)
            case .transfers:
                TransferView(model: session.transfers, unavailableDestinationReason: session.transferUnavailableReason,
                    historicalKey: session.activity.focusedKey)
            case .providers:
                ProviderSettingsView(isFixture: session.isFixture, operations: session.operations, existingMounts: session.existingMounts,
                    nativeOperationUnavailableReason: session.nativeOperationUnavailableReason, updater: session.updater)
            case .device, .volume:
                if let device = session.selectedDevice {
                    let existingTarget = session.selectedVolume.flatMap { session.existingMountTarget(for: $0.id) }
                    let canMountExisting = existingTarget.map { session.existingMounts.canMount($0) } ?? false
                    DeviceDetailView(device: device, volume: session.selectedVolume, isFixture: session.isFixture,
                                     inspection: session.selectedFATInspection, readHeader: session.inspectFAT,
                                     openRecovery: { session.selection = .recovery },
                                     canEject: session.canEjectSelectedDevice, canReviewFormat: session.canReviewSelectedDevice,
                                     reviewFormat: session.reviewSelectedDevice,
                                     reviewEject: session.reviewEject, removeFixture: session.removeFixtureDevice,
                                     canMountReadOnly: session.canMountSelectedVolume(access: .readOnly),
                                     canMountWritable: session.canMountSelectedVolume(access: .readWrite),
                                     canUnmount: session.canUnmountSelectedVolume,
                                     nativeOperationUnavailableReason: session.nativeOperationUnavailableReason,
                                     reviewVolumeOperation: session.reviewVolumeOperation,
                                     copyReadiness: session.selectedCopyReadiness,
                                     existingMountAvailability: session.existingMounts.mountAvailability(for: session.selectedVolume?.filesystemKind),
                                     formatAvailability: session.operations.formatAvailability,
                                     checkExistingVolumes: { session.selection = .existingMounts },
                                     canMountExisting: canMountExisting,
                                     mountExisting: { if let existingTarget { session.existingMounts.mount(existingTarget) } },
                                     chooseSources: session.chooseSourcesForSelectedVolume,
                                     canOpenFinder: session.canOpenSelectedVolumeInFinder,
                                     openFinder: { if let volume = session.selectedVolume { session.openVolumeInFinder(volume.id) } },
                                     finderMessage: session.finderMessage,
                                     selectVolume: { session.selection = .volume(device.id, $0) })
                }
            case nil:
                if let error = session.discoveryError {
                    ContentUnavailableView {
                        Label("Device Discovery Unavailable", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    }
                    .accessibilityIdentifier("discovery.error")
                } else if session.isLoading {
                    ProgressView("Discovering devices…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label(session.externalDevices.isEmpty ? "No External Devices" : "Select a Device", systemImage: "externaldrive")
                    } description: {
                        Text(session.externalDevices.isEmpty ? "Connect an external drive to inspect its volumes and available capabilities." : "Choose a device or volume in the sidebar to see its details.")
                    }
                    .accessibilityIdentifier("devices.empty-or-selection")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WorkspaceStatus: View {
    @Bindable var session: AppSession
    @Binding var isDiagnosticsExpanded: Bool
    @Binding var isHelperDiagnosticsPresented: Bool

    private var helperReady: Bool {
        if session.isFixture { return true }
        return session.existingMounts.isConnected
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(helperReady ? Color(red: 0.13, green: 0.77, blue: 0.36) : Color.orange)
                .frame(width: 8, height: 8)

            Text(session.isFixture
                 ? "Fixture preview · No real devices are shown"
                 : (helperReady
                    ? "Helper Ready · Hardware Telemetry · Native File Transfer"
                    : "Helper Attention Needed · Direct Disk Operations Limited"))
                .font(.caption)
                .foregroundStyle(helperReady ? Color.secondary : Color.orange)
                .lineLimit(1)

            Spacer()

            if session.isFixture {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isDiagnosticsExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "ladybug.fill")
                            .font(.system(size: 9))
                        Text(isDiagnosticsExpanded ? "Hide Fixtures" : "Fixtures")
                            .font(.caption2.weight(.medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .accessibilityIdentifier("workspace.fixture.toggle")
            } else {
                Button {
                    isHelperDiagnosticsPresented = true
                } label: {
                    HStack(spacing: 4) {
                        if helperReady {
                            Image(systemName: "shield.checkered")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                            Text("Helper Diagnostics")
                                .font(.caption2.weight(.medium))
                        } else {
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Color.orange)
                            Text("Setup Helper…")
                                .font(.caption2.weight(.medium))
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .accessibilityIdentifier(helperReady ? "workspace.helper.diagnostics-button" : "workspace.helper.setup-button")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 30)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
        .accessibilityIdentifier("workspace.status")
    }
}

private struct HelperDiagnosticsSheet: View {
    @Bindable var session: AppSession
    @Environment(\.dismiss) private var dismiss
    @State private var copiedSetupCommand = false
    @State private var copiedScriptCommand = false
    @State private var helperState: HelperSetupState = .unknown
    private let helperSetup = HelperSetup()

    private let setupCommand = "./Install-TernDrive.command --dry-run"
    private let scriptCommand = "./Install-TernDrive.command"

    private var isConnected: Bool {
        !session.isFixture && (session.existingMounts.isConnected || session.operations.isAuthenticated)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "shield.checkered")
                    .font(.system(size: 24))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Privileged Helper Diagnostics")
                        .font(.headline)
                    Text("Hardware access, telemetry, and authenticated storage operations")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusBadgePill(
                    title: isConnected ? "Connected" : "Needs Setup",
                    style: isConnected ? .emerald : .amber,
                    icon: isConnected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            Divider()

            // Scrollable Content
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    // Registration & Connection Status Card
                    BentoCard(title: "Service Status", systemImage: "antenna.radiowaves.left.and.right") {
                        VStack(spacing: 8) {
                            HStack {
                                Text("Mach Service:")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("personal.macntfs.helper")
                                    .font(.caption.monospaced())
                            }
                            HStack {
                                Text("XPC Connection:")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(isConnected ? "Active & Authenticated" : "Disconnected")
                                    .font(.caption)
                                    .foregroundStyle(isConnected ? Color(red: 0.13, green: 0.77, blue: 0.36) : Color.orange)
                            }
                            HStack {
                                Text("ServiceManagement:")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(stateDescription)
                                    .font(.caption)
                                    .foregroundStyle(helperState == .enabled ? Color(red: 0.13, green: 0.77, blue: 0.36) : Color.primary)
                            }
                            HStack {
                                Text("Bundled helper")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("Contents/Library/HelperTools/MacNTFSHelper")
                                    .font(.caption2.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            HStack {
                                Text("Bundled service")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("Contents/Library/LaunchDaemons/personal.macntfs.helper.plist")
                                    .font(.caption2.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }

                    // 1-Click Setup Command Card
                    BentoCard(title: "Preview Local Setup", subtitle: "No build, installation, or administrator prompt", systemImage: "terminal.fill") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Run this in the project folder to review the setup plan. For an installed app, register the helper in Providers.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            HStack {
                                Text(setupCommand)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))

                                Button {
                                    copyToClipboard(setupCommand)
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        copiedSetupCommand = true
                                    }
                                    Task {
                                        try? await Task.sleep(for: .seconds(2))
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            copiedSetupCommand = false
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: copiedSetupCommand ? "checkmark.circle.fill" : "doc.on.doc")
                                            .foregroundStyle(copiedSetupCommand ? Color.green : Color.primary)
                                        Text(copiedSetupCommand ? "Copied!" : "Copy Preview Command")
                                            .font(.caption.weight(.medium))
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .accessibilityIdentifier("workspace.helper.copy-command")
                            }

                            if helperState == .approvalRequired {
                                Button {
                                    helperSetup.openApprovalSettings()
                                } label: {
                                    Label("Open Login Items & Extensions Settings…", systemImage: "arrow.up.forward.app")
                                        .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }

                    // 1-Click Terminal Setup Script Card
                    BentoCard(title: "Complete Local Setup", subtitle: "Review the signed installer before authorizing changes", systemImage: "wrench.and.screwdriver.fill") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("With personal signing configured, double-click Install-TernDrive.command in the project folder or run it in Terminal.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            HStack {
                                Text(scriptCommand)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))

                                Button {
                                    copyToClipboard(scriptCommand)
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        copiedScriptCommand = true
                                    }
                                    Task {
                                        try? await Task.sleep(for: .seconds(2))
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            copiedScriptCommand = false
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: copiedScriptCommand ? "checkmark.circle.fill" : "doc.on.doc")
                                            .foregroundStyle(copiedScriptCommand ? Color.green : Color.primary)
                                        Text(copiedScriptCommand ? "Copied!" : "Copy Script Path")
                                            .font(.caption.weight(.medium))
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityIdentifier("workspace.helper.copy-script")
                            }
                        }
                    }
                }
                .padding(20)
            }

            Divider()

            // Pinned Footer (Zero-Clipping Mandate)
            HStack {
                Button {
                    refreshState()
                    session.existingMounts.refresh()
                } label: {
                    Label("Check Status", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .accessibilityIdentifier("workspace.helper.refresh-button")

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .accessibilityIdentifier("workspace.helper.done-button")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .frame(minWidth: 540, idealWidth: 600, minHeight: 460, idealHeight: 520)
        .task {
            refreshState()
        }
    }

    private var stateDescription: String {
        switch helperState {
        case .enabled: "Enabled & Registered"
        case .notRegistered: "Not Registered"
        case .approvalRequired: "Requires System Approval (Login Items)"
        case .protectedInstallationRequired: "Protected Installation Required"
        case .signingNotConfigured: "Code Signing Not Configured"
        case .notFound: "Helper Binary Not Found"
        case .unknown: "Unknown Registration Status"
        }
    }

    private func refreshState() {
        helperState = session.isFixture ? .unknown : helperSetup.state
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private struct DiagnosticsFixtureControls: View {
    @Bindable var session: AppSession

    var body: some View {
        VStack(spacing: 4) {
            if let observation = session.fixtureLaunchObservation {
                Text(verbatim: observation.marker)
                    .font(.caption)
                    .accessibilityIdentifier("fixture.launch-observation")
            }
            if let issue = session.activity.writeIssue {
                Text(issue.message).foregroundStyle(.orange).padding(8)
                    .accessibilityIdentifier("activity.history-limited")
            }
            if let key = session.activity.focusedKey, session.selection == key.family.owningSelection {
                ActivityOwnerFocus(key: key)
            }
            if let message = session.finderMessage {
                Text(message).foregroundStyle(.red).textSelection(.enabled)
                    .padding(8)
                    .accessibilityIdentifier("workspace.finder-error")
            }
            if let fixture = session.storageAnalysisFixture {
                HStack {
                    Text("Simulated scan starts: \(fixture.starts). No files or Finder were accessed.")
                        .accessibilityIdentifier("fixture.analysis-starts")
                    Text(fixture.isSuspended ? "Simulated scan suspended" : "Simulated scan not suspended")
                        .accessibilityIdentifier("fixture.analysis-suspended")
                    Button("Finish Simulated Cancellation", action: fixture.finishCancelled)
                        .disabled(!fixture.isSuspended)
                        .accessibilityIdentifier("fixture.analysis-finish")
                    Button("Repeat Scan Request", action: session.storageAnalysis.start)
                        .accessibilityIdentifier("fixture.analysis-repeat")
                    Button("Simulate App Quit") { Task { await session.simulateFixtureAnalysisQuit() } }
                        .disabled(session.storageAnalysis.isClosing)
                        .accessibilityIdentifier("fixture.analysis-quit")
                    Text(session.fixtureAnalysisQuitFinished ? "Owned analysis drained before history flush" : "Fixture app quit not finished")
                        .accessibilityIdentifier("fixture.analysis-quit-result")
                }
                .controlSize(.small)
            }
            if session.isFinderFixture {
                Text("Simulated Finder opens: \(session.fixtureFinderOpenCount). No Finder, helper or filesystem I/O occurred.")
                    .font(.caption)
                    .accessibilityIdentifier("fixture.finder-opens")
                if session.fixture == "finderPending" {
                    Text(session.fixtureFinderVerificationPending ? "Fixture Finder verification pending" : "Fixture Finder verification released")
                        .accessibilityIdentifier("fixture.finder-verification")
                    HStack {
                        Button("Finish Finder Verification") { session.finishFixtureFinderVerification() }
                            .accessibilityIdentifier("fixture.finish-finder")
                        Button("Replace Mount Before Finder") { session.finishFixtureFinderVerification(replacingMount: true) }
                            .accessibilityIdentifier("fixture.replace-before-finder")
                        Button("Repeat Pending Finder Request") {
                            if let volume = session.selectedVolume { session.openVolumeInFinder(volume.id) }
                        }
                        .accessibilityIdentifier("fixture.repeat-finder")
                    }
                    .controlSize(.small)
                }
            }
            if session.fixture?.hasPrefix("readiness") == true {
                HStack {
                    if !session.operations.isCopyHandoffFixture {
                        Button("Simulate Selection Receiver", action: session.simulateFixtureSelectionReception)
                            .accessibilityIdentifier("fixture.selection-receiver")
                    }
                    if session.fixture == "readinessFreshNTFS" {
                        Button("Simulate Mount Replacement", action: session.simulateFixtureMountReplacement)
                            .accessibilityIdentifier("fixture.replace-mount")
                    }
                    if session.operations.isCopyHandoffFixture {
                        Button("Finish Verification", action: session.operations.finishFixtureCopyVerification)
                            .disabled(!session.operations.fixtureCopyVerificationPending)
                            .accessibilityIdentifier("fixture.finish-copy-verification")
                        Button("Revoke Destination", action: session.simulateFixtureCopyRevocation)
                            .accessibilityIdentifier("fixture.revoke-copy-destination")
                        Button("Block Destination", action: session.simulateFixtureCopyCompetition)
                            .accessibilityIdentifier("fixture.block-copy-destination")
                        Button("Stop Before Verification") {
                            session.operations.stopFixtureCopyVerification(beforeRegistration: true)
                        }
                        .accessibilityIdentifier("fixture.stop-before-verification")
                        Button("Stop Pending Verification") {
                            session.operations.stopFixtureCopyVerification(beforeRegistration: false)
                        }
                        .accessibilityIdentifier("fixture.stop-pending-verification")
                    }
                }
                .controlSize(.small)
                if session.operations.isCopyHandoffFixture {
                    HStack {
                        Text(session.operations.isBusy ? "Verification owns admission" : "Verification released admission")
                            .accessibilityIdentifier("fixture.copy-admission")
                        Text("Simulated source deliveries: \(session.transfers.fixtureSourceDeliveryCount)")
                            .accessibilityIdentifier("fixture.copy-deliveries")
                        Text(session.operations.copyDestination != nil &&
                             session.transfers.selectedDestinationID == session.operations.copyDestination?.id
                            ? "Selected verified helper destination" : "No verified helper destination selected")
                            .accessibilityIdentifier("fixture.copy-selection")
                        Text(session.operations.fixtureCopyStopped ? "Fixture observation stopped" : "Fixture observation active")
                            .accessibilityIdentifier("fixture.copy-observation")
                    }
                    .controlSize(.small)
                }
            }
            if session.operations.isJourneyFixture {
                Text("Prepared \(session.operations.journeyPreparedCount), committed \(session.operations.journeyCommitCount), mounted \(session.operations.journeyMountCount), captured \(session.operations.journeyCaptureCount), copied \(session.transfers.fixtureCopyRequestCount), unmounted \(session.operations.journeyUnmountCount), worker exited \(session.operations.journeyWorkerExitCount), ejected \(session.operations.journeyEjectCount)")
                    .font(.caption)
                    .accessibilityIdentifier("fixture.journey-requests")
                Text(session.operations.journeyIdentityChainIsConsistent ? "Fixture plan/mount/copy identities agree" : "Fixture identity chain incomplete")
                    .font(.caption)
                    .accessibilityIdentifier("fixture.journey-identity")
                Text("Simulated source deliveries: \(session.transfers.fixtureSourceDeliveryCount)")
                    .font(.caption)
                    .accessibilityIdentifier("fixture.journey-deliveries")
                Text("Read-only lookups \(session.operations.journeyLookupCount), restarts \(session.operations.journeyRestartCount), eject requests \(session.operations.journeyEjectRequestCount)")
                    .font(.caption)
                    .accessibilityIdentifier("fixture.journey-recovery-requests")
                Text(session.operations.isBusy ? "Fixture helper admission pending" : "Fixture helper admission released")
                    .font(.caption)
                    .accessibilityIdentifier("fixture.journey-admission")
                if session.operations.journeyFixture?.losesFirstReply == true {
                    Button("Simulate Helper and Receipt Restart", action: session.operations.restartJourneyObservation)
                        .disabled(!session.operations.canRefreshStatus)
                        .accessibilityIdentifier("fixture.journey-restart")
                    Text(session.operations.journeyRecoveryBindingsIntact ? "Original request/plan/digest/owner bindings intact" : "Original recovery binding unavailable")
                        .font(.caption)
                        .accessibilityIdentifier("fixture.journey-recovery-binding")
                    Text(session.operations.journeyRecoveryEpochChanged ? "Current helper epoch changed; stored plan unchanged" : "Original helper epoch observed")
                        .font(.caption)
                        .accessibilityIdentifier("fixture.journey-recovery-epoch")
                }
                if session.operations.journeyFixture?.suspendsCopy == true {
                    HStack {
                        Text(session.transfers.fixtureCopyBoundaryPending ? "Publication boundary pending" : "Publication boundary released")
                            .accessibilityIdentifier("fixture.journey-copy-boundary")
                        if session.operations.journeyFixture == .copyReplaced {
                            Button("Replace Captured Destination", action: session.operations.simulateJourneyDestinationReplacement)
                                .disabled(!session.transfers.fixtureCopyBoundaryPending)
                                .accessibilityIdentifier("fixture.journey-replace-destination")
                        } else {
                            Button("Finish Uncertain Publication", action: session.transfers.finishFixtureCopyBoundary)
                                .disabled(!session.transfers.fixtureCopyBoundaryPending)
                                .accessibilityIdentifier("fixture.journey-finish-publication")
                        }
                    }
                    .controlSize(.small)
                    if session.operations.journeyReplacementMount != nil {
                        Text("Same visible locator/path; changed mount generation, attachment, registry and filesystem identity")
                            .font(.caption)
                            .accessibilityIdentifier("fixture.journey-replacement")
                    }
                }
                if session.operations.journeyFixture == .ejectInterrupted {
                    HStack {
                        Button("Cancel Fixture Eject", action: session.operations.cancelJourneyEject)
                            .disabled(!session.operations.journeyEjectPending)
                            .accessibilityIdentifier("fixture.journey-cancel-eject")
                        Button("Complete Fixture Eject", action: session.operations.finishJourneyEject)
                            .disabled(!session.operations.journeyEjectPending)
                            .accessibilityIdentifier("fixture.journey-finish-eject")
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}
