import AppKit
import SwiftUI

struct MenuBarPanel: View {
    let session: AppSession
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuBarHeader(session: session)
                .padding(16)
            MenuBarQuickActions(show: show)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !session.existingMounts.receipts.isEmpty {
                        Text("Recent Mounts").font(.caption).foregroundStyle(.secondary)
                        ForEach(session.existingMounts.receipts.prefix(3)) { receipt in
                            MenuBarExistingMountRow(receipt: receipt, model: session.existingMounts,
                                showDetails: { show(.existingMounts) }, showCopy: { show(.transfers) })
                        }
                        Divider()
                    }
                    if !session.bitlocker.receipts.isEmpty {
                        Text("BitLocker Volumes").font(.caption).foregroundStyle(.secondary)
                        ForEach(session.bitlocker.receipts.prefix(3)) { receipt in
                            MenuBarBitLockerRow(receipt: receipt, model: session.bitlocker) { show(.bitlocker) }
                        }
                        Divider()
                    }
                    if !session.bootMedia.receipts.isEmpty {
                        Button("USB Write Details", systemImage: "externaldrive.badge.plus") { show(.bootMedia) }
                        Divider()
                    }
                    if !session.operations.receipts.isEmpty {
                        Text("Recorded Operations").font(.caption).foregroundStyle(.secondary)
                        ForEach(session.operations.receipts.prefix(3)) { receipt in
                            MenuBarOperationRow(receipt: receipt, model: session.operations, showOperations: showOperations)
                        }
                        Divider()
                    }
                    if session.menuBarDevices.isEmpty {
                        MenuBarEmptyState(isLoading: session.isLoading, error: session.discoveryError)
                    } else {
                        Text("Connected Drives").font(.caption).foregroundStyle(.secondary)
                        ForEach(session.menuBarDevices) { device in
                            MenuBarDeviceRow(device: device, session: session, showWindow: showWindow)
                        }
                    }
                    if let message = session.finderMessage {
                        Text(message).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                            .accessibilityIdentifier("menubar.finder-error")
                    }
                    if session.isFixture {
                        Text("Fixture preview · No real devices are shown")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }
            .frame(maxHeight: 420)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Label { Text(session.existingMounts.automaticSummary) } icon: { Image(systemName: "bolt.circle") }
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("menubar.automatic-mount-status")
                MenuBarFooter(showWindow: showWindow, showSettings: showSettings)
            }
            .padding(14)
        }
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("menubar.panel")
    }

    private func showWindow() {
        dismiss()
        openWindow(id: "main")
        NSApplication.shared.activate()
    }

    private func show(_ destination: SidebarSelection) {
        session.selection = destination
        showWindow()
    }

    private func showOperations() { show(.operations) }

    private func showSettings() {
        dismiss()
        openSettings()
        NSApplication.shared.activate()
    }
}

private struct MenuBarBitLockerRow: View {
    let receipt: SavedBitLockerUnlock
    let model: BitLockerUnlockModel
    let showDetails: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(receipt.displayName, systemImage: "externaldrive.badge.lock")
                .font(.headline).lineLimit(2)
            Text(receipt.refusedBeforeAdmission ? "Request refused before admission" : BitLockerUnlockModel.title(receipt.status?.phase))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Open in Finder", systemImage: "folder") { model.openInFinder(receipt.id) }
                    .disabled(!model.canOpen(receipt))
                Spacer()
                Button("Details", action: showDetails)
            }
            .controlSize(.small)
        }
    }
}

private struct MenuBarHeader: View {
    let session: AppSession

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive")
                .font(.title2)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("TernDrive").font(.headline)
                if session.transfers.isRunning {
                    Text("Copy in progress").foregroundStyle(.secondary)
                } else if session.backups.isRunning {
                    Text("Backup in progress").foregroundStyle(.secondary)
                } else if session.recovery.isRunning {
                    Text("Recovery scan in progress").foregroundStyle(.secondary)
                } else if session.bootMedia.blocksDiskOperations {
                    Text("Review USB writer status").foregroundStyle(.secondary)
                } else if session.operations.isBusy || session.existingMounts.isBusy || session.bitlocker.isBusy {
                    Text("Disk operation in progress").foregroundStyle(.secondary)
                } else if (session.operations.hasUnresolvedOperation && session.operations.copyDestination == nil) || session.existingMounts.blocksCopy || session.bitlocker.blocksCopy {
                    Text("Review recorded disk status").foregroundStyle(.secondary)
                } else {
                    Text(session.isFixture ? "Fixture preview" : "Monitoring external drives").foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if session.transfers.isRunning || session.backups.isRunning || session.recovery.isRunning || session.operations.isBusy || session.existingMounts.isBusy || session.bitlocker.isBusy {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Operation in progress")
            }
        }
    }
}

private struct MenuBarQuickActions: View {
    let show: (SidebarSelection) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button("Volumes", systemImage: "externaldrive.badge.plus") { show(.existingMounts) }
                .help("Mount existing contents and manage current mounts")
                .accessibilityIdentifier("menubar.volumes")
            Button("Transfers", systemImage: "doc.on.doc") { show(.transfers) }
                .help("View copying and transfer receipts")
                .accessibilityIdentifier("menubar.transfers")
            Spacer(minLength: 0)
            Menu("Tools", systemImage: "wrench.and.screwdriver") {
                Button("Bootable USB", systemImage: "externaldrive.badge.plus") { show(.bootMedia) }
                Button("Drive Rules", systemImage: "slider.horizontal.3") { show(.driveRules) }
                Button("Drive Health", systemImage: "heart.text.square") { show(.driveHealth) }
                Button("Backups", systemImage: "externaldrive.badge.timemachine") { show(.backups) }
                Button("Analyze Storage", systemImage: "chart.pie") { show(.storageAnalysis) }
                Button("Unlock BitLocker", systemImage: "lock.open") { show(.bitlocker) }
                Button("Recover Files", systemImage: "arrow.counterclockwise.circle") { show(.recovery) }
                Divider()
                Button("Disk Operations", systemImage: "externaldrive.badge.gearshape") { show(.operations) }
                Button("Activity", systemImage: "clock") { show(.activity) }
                Button("Providers", systemImage: "externaldrive.badge.checkmark") { show(.providers) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityIdentifier("menubar.tools")
        }
        .controlSize(.small)
    }
}

private struct MenuBarExistingMountRow: View {
    let receipt: SavedExistingMount
    let model: ExistingMounts
    let showDetails: () -> Void
    let showCopy: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            FilesystemDriveIcon(filesystem: receipt.intent.filesystem)
            VStack(alignment: .leading, spacing: 6) {
                Text(receipt.displayName).fontWeight(.medium).lineLimit(2)
                Text("Last recorded: \(String(localized: ExistingMounts.title(for: receipt)))")
                    .font(.caption).foregroundStyle(.secondary)
                Text(model.copyAvailability(for: receipt)).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("menubar.mount-copy-readiness")
                HStack {
                    Button("Open in Finder", systemImage: "folder") { model.openInFinder(receipt.id) }
                        .disabled(!model.canOpen(receipt))
                    if model.copyDestinations.contains(where: { $0.existingNTFS?.requestID == receipt.id }) {
                        Button("Copy Files…") { model.chooseSourcesForCopy(receipt.id); showCopy() }
                            .disabled(!model.canCopy(receipt))
                    }
                    Button("Details…", action: showDetails)
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct MenuBarEmptyState: View {
    let isLoading: Bool
    let error: LocalizedStringResource?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(error == nil ? (isLoading ? "Discovering devices…" : "No external devices") : "Device discovery unavailable",
                  systemImage: error == nil ? "externaldrive" : "exclamationmark.triangle")
                .fontWeight(.medium)
            if let error { Text(error).foregroundStyle(.secondary) }
            else { Text("Connect a drive to see its volumes here.").foregroundStyle(.secondary) }
        }
        .padding(.vertical, 8)
    }
}

private struct MenuBarDeviceRow: View {
    let device: DevicePresentation
    let session: AppSession
    let showWindow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button {
                session.selection = .device(device.id)
                showWindow()
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(device.name).fontWeight(.semibold)
                    Spacer()
                    if let bytes = device.sizeBytes {
                        Text(bytes, format: .byteCount(style: .file)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("menubar.device.\(device.id)")
            if device.isProtected {
                Label("Protected storage", systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(device.locator).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Eject…", systemImage: "eject") {
                    session.selection = .device(device.id)
                    showWindow()
                    session.reviewEject()
                }
                .controlSize(.small)
                .disabled(!session.canEjectDevice(device.id))
                .help(session.nativeOperationUnavailableReason ?? String(localized: "Review eject for this whole device"))
                .accessibilityIdentifier("menubar.eject.\(device.id)")
            }
            ForEach(device.volumes) { volume in
                MenuBarVolumeRow(volume: volume, session: session, canOpen: session.canOpenVolumeInFinder(volume.id),
                    copyReadiness: session.copyReadiness(for: volume.id),
                    openFinder: { session.openVolumeInFinder(volume.id) }, chooseSources: {
                        showWindow()
                        session.chooseSourcesForVolume(volume.id)
                    })
            }
            if device.volumes.isEmpty { Text("No recognized volumes").font(.callout).foregroundStyle(.secondary) }
        }
    }
}

private struct MenuBarVolumeRow: View {
    let volume: VolumePresentation
    let session: AppSession
    let canOpen: Bool
    let copyReadiness: CopyReadiness
    let openFinder: () -> Void
    let chooseSources: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                FilesystemDriveIcon(filesystem: volume.filesystemKind)
                VStack(alignment: .leading, spacing: 2) {
                    Text(volume.name).lineLimit(2)
                    Text(volume.mountPath == nil ? "\(volume.filesystem) · Not mounted" :
                            volume.isReadOnly ? "\(volume.filesystem) · Read-only" : "\(volume.filesystem) · Writable mount observed")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                if let target = session.existingMountTarget(for: volume.id), session.existingMounts.canMount(target) {
                    Button(target.disk.volume?.filesystem == .ntfs ? "Mount Writable" : "Mount Read-Only") {
                        session.existingMounts.mount(target)
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("menubar.mount-existing.\(volume.id)")
                }
                Button("Copy Files…", systemImage: "doc.on.doc", action: chooseSources)
                    .labelStyle(.iconOnly)
                    .disabled(!copyReadiness.canChooseSources)
                    .help(String(localized: copyReadiness.message))
                    .accessibilityLabel("Copy files to \(volume.name)")
                    .accessibilityIdentifier("menubar.copy.\(volume.id)")
                Button("Open in Finder", systemImage: "folder", action: openFinder)
                    .labelStyle(.iconOnly)
                    .disabled(!canOpen)
                    .help("Open this mounted volume in Finder")
                    .accessibilityLabel("Open \(volume.name) in Finder")
                    .accessibilityIdentifier("menubar.finder.\(volume.id)")
            }
            Text(copyReadiness.message).font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("menubar.copy-readiness.\(volume.id)")
        }
    }
}

private struct MenuBarOperationRow: View {
    let receipt: SavedHelperOperation
    let model: HelperOperations
    let showOperations: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                FilesystemDriveIcon(filesystem: receipt.plan.draft.filesystem)
                VStack(alignment: .leading, spacing: 3) {
                    Text(receipt.plan.draft.label).fontWeight(.semibold)
                    Text("Last recorded: \(String(localized: receipt.rejectedBeforeAdmission == nil ? HelperOperationReceiptView.title(for: receipt.status?.phase) : "Erase Request Refused"))")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("menubar.operation-status")
                }
                Spacer(minLength: 0)
                Button("View Details", systemImage: "arrow.up.forward", action: showOperations)
                    .labelStyle(.iconOnly)
                    .help("View this disk operation in TernDrive")
                    .accessibilityIdentifier("menubar.operation-details")
            }
            HStack {
                Button("Copy Files…", systemImage: "doc.on.doc") {
                    showOperations()
                    model.chooseSourcesForCopy(receipt.id)
                }
                .disabled(!model.canCopy(receipt))
                .accessibilityIdentifier("menubar.helper-copy")
                Button("Open in Finder", systemImage: "folder") { model.openInFinder(receipt.id) }
                    .disabled(!model.canOpenFinder(receipt))
                    .accessibilityIdentifier("menubar.helper-finder")
                Button("Eject…", systemImage: "eject") {
                    showOperations()
                    model.ejectConfirmation = receipt.id
                }
                .disabled(!model.canEject(receipt))
                .accessibilityIdentifier("menubar.helper-eject")
            }
            .controlSize(.small)
        }
    }
}

private struct MenuBarFooter: View {
    let showWindow: () -> Void
    let showSettings: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: showWindow) {
                Label("Open TernDrive", systemImage: "macwindow")
                    .frame(maxWidth: .infinity)
            }
                .buttonStyle(.bordered)
                .keyboardShortcut("o")
                .accessibilityIdentifier("menubar.open-app")
            HStack {
                Button("Settings…", systemImage: "gearshape", action: showSettings)
                    .keyboardShortcut(",")
                    .accessibilityIdentifier("menubar.settings")
                Spacer()
                Button("Quit TernDrive", systemImage: "power") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
                    .accessibilityIdentifier("menubar.quit")
            }
        }
        .buttonStyle(.borderless)
    }
}
