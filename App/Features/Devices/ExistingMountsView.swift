import DiskDomain
import SwiftUI

struct ExistingMountsView: View {
    @Bindable var model: ExistingMounts

    var body: some View {
        Form {
            Section("Mount Existing Contents") {
                Text(model.capabilitySummary)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("mounts.capability-readiness")
                HStack {
                    Button("Refresh Volumes", systemImage: "arrow.clockwise", action: model.refresh)
                        .disabled(model.isBusy || model.isRefreshing)
                        .accessibilityIdentifier("mounts.refresh")
                    if model.isBusy || model.isRefreshing { ProgressView().controlSize(.small) }
                }
                if model.targets.isEmpty {
                    Text(model.isConnected ? "No existing NTFS or Linux target is currently listed. Refresh after connecting a supported external volume." : "Connect to the matching signed helper to inspect mount capabilities.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.targets) { target in
                    ExistingMountTargetRow(target: target, model: model)
                }
            }
            Section("Automatic Mounting") {
                ExistingAutomaticMountSettings(model: model)
            }
            if let message = model.message {
                Section("Status") { Text(message).accessibilityIdentifier("mounts.message") }
            }
            if !model.receipts.isEmpty {
                Section("Recorded Mounts") {
                    ForEach(model.receipts) { receipt in
                        ExistingMountReceiptRow(receipt: receipt, model: model)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Existing Volumes")
        .accessibilityIdentifier("mounts.screen")
        .confirmationDialog("Eject the whole device?", isPresented: Binding(
            get: { model.ejectConfirmation != nil },
            set: { if !$0 { model.ejectConfirmation = nil } })) {
                Button("Eject Device") {
                    if let id = model.ejectConfirmation { model.finish(id, ejectWhole: true) }
                    model.ejectConfirmation = nil
                }
                Button("Cancel", role: .cancel) { model.ejectConfirmation = nil }
            } message: {
                Text("TernDrive will stop its file copies, normally unmount every volume on this device, and eject it. Open files in another app can prevent ejection.")
            }
    }
}

struct ExistingAutomaticMountSettings: View {
    let model: ExistingMounts

    var body: some View {
        Toggle("Automatically mount newly connected NTFS and Linux volumes", isOn: Binding(
            get: { model.automaticEnabled }, set: model.setAutomaticEnabled))
            .disabled(!model.canChangeAutomaticPolicy)
            .accessibilityIdentifier("settings.automatic-existing-mounts")
        Text(model.automaticSummary).foregroundStyle(.secondary)
            .accessibilityIdentifier("mounts.automatic-status")
        Text("Enabling this setting requests administrator authorization once for the current provider builds. New NTFS attachments are checked for writable access; Linux volumes stay read-only. Existing connections and uncertain requests are never retried automatically.")
            .foregroundStyle(.secondary)
    }
}

private struct ExistingMountTargetRow: View {
    let target: ExistingMountTarget
    let model: ExistingMounts

    var body: some View {
        let presentation = model.mountPresentation(for: target)
        HStack(spacing: 12) {
            FilesystemDriveIcon(filesystem: target.disk.volume?.filesystem)
            VStack(alignment: .leading, spacing: 4) {
                Text(target.disk.displayName).fontWeight(.medium)
                Text("\(target.disk.volume?.filesystem.rawValue ?? "") · \(target.disk.identity.bsdName)")
                    .font(.caption).foregroundStyle(.secondary)
                if let message = presentation.message {
                    Text(message)
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("mounts.target-readiness.\(target.disk.identity.bsdName)")
                }
            }
            Spacer()
            Button(target.disk.volume?.filesystem == .ntfs ? "Mount Writable…" : "Mount Read-Only…") { model.mount(target) }
                .disabled(!presentation.canMount)
                .accessibilityIdentifier("mounts.mount.\(target.disk.identity.bsdName)")
        }
    }
}

struct ExistingMountReceiptRow: View {
    let receipt: SavedExistingMount
    let model: ExistingMounts

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                FilesystemDriveIcon(filesystem: receipt.intent.filesystem)
                VStack(alignment: .leading, spacing: 3) {
                    Text(receipt.displayName).fontWeight(.medium)
                    Text(ExistingMounts.title(for: receipt)).foregroundStyle(.secondary)
                        .accessibilityIdentifier("mounts.receipt-status")
                }
            }
            if let failure = receipt.refused ?? receipt.status?.failure {
                Text(ExistingMounts.message(for: failure)).font(.callout).foregroundStyle(.secondary)
            }
            Text(model.copyAvailability(for: receipt)).font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("mounts.receipt-copy-readiness")
            HStack {
                if model.copyDestinations.contains(where: { $0.existingNTFS?.requestID == receipt.id }) {
                    Button("Copy Files…", systemImage: "doc.on.doc") { model.chooseSourcesForCopy(receipt.id) }
                        .disabled(!model.canCopy(receipt)).accessibilityIdentifier("mounts.copy")
                }
                Button("Open in Finder", systemImage: "folder") { model.openInFinder(receipt.id) }
                    .disabled(!model.canOpen(receipt))
                    .accessibilityIdentifier("mounts.finder")
                Button("Unmount") { model.finish(receipt.id, ejectWhole: false) }
                    .disabled(!model.canFinish(receipt))
                    .accessibilityIdentifier("mounts.unmount")
                Button("Eject…", systemImage: "eject") { model.ejectConfirmation = receipt.id }
                    .disabled(!model.canFinish(receipt, ejectWhole: true))
                    .accessibilityIdentifier("mounts.eject")
                Button("Reconcile", systemImage: "arrow.clockwise") { model.reconcile(receipt.id) }
                    .disabled(model.isBusy || model.isRefreshing || !model.isConnected)
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}
