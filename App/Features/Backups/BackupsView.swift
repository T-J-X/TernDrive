import SwiftUI
import TransferKit
import UniformTypeIdentifiers

struct BackupsView: View {
    @Bindable var model: BackupsModel
    var historicalKey: ActivityRecordKey?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BackupIntroduction()
                BackupHistoryView(model: model.backupHistory, historicalKey: historicalKey)
                BackupJobEditor(model: model)
                BackupRunControls(model: model)
                if model.isRunning { BackupProgressPanel(progress: model.progress, cancelling: model.isCancelling, cancel: model.cancel) }
                if let receipt = model.receipt {
                    BackupResultPanel(receipt: receipt, showInFinder: { Task { await model.showInFinder() } })
                }
                if let error = model.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .navigationTitle("Backups")
        .task { await model.load() }
        .fileImporter(isPresented: Binding(get: { model.isChoosingSources }, set: model.setSourcePickerPresented),
                      allowedContentTypes: [.folder], allowsMultipleSelection: true,
                      onCompletion: model.acceptSources)
        .accessibilityIdentifier("backups.view")
    }
}

private struct BackupIntroduction: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Verified incremental backups", systemImage: "externaldrive.badge.timemachine").font(.largeTitle)
            Text("Save a folder job, choose a writable volume, then run it manually. Every source and previous backup is checksummed before a file is skipped. Changed files are saved as new versions.")
                .foregroundStyle(.secondary)
            Text("Source files and earlier versions are preserved. Links and unsupported names are reported. Active TernDrive backup receipts are excluded. Ownership, ACLs and some filesystem metadata are not preserved; this is a file backup, not a bootable system backup.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct BackupJobEditor: View {
    @Bindable var model: BackupsModel
    var body: some View {
        GroupBox("New backup job") {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Job name", text: $model.newJobName)
                ForEach(model.draftSources, id: \.absoluteString) { source in
                    Label(source.path, systemImage: "folder").lineLimit(2).textSelection(.enabled)
                }
                HStack {
                    Button("Choose Source Folders…") { model.setSourcePickerPresented(true) }
                        .disabled(!model.canChooseSources)
                        .accessibilityIdentifier("backups.choose-sources")
                    Button("Save Job") { Task { await model.saveJob() } }.disabled(model.draftSources.isEmpty)
                }
                Text("Saved jobs run manually, or through a per-drive rule you explicitly enable.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(8)
        }
        .disabled(model.isRunning)
    }
}

private struct BackupRunControls: View {
    @Bindable var model: BackupsModel
    var body: some View {
        GroupBox("Run or resume") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Saved job", selection: $model.selectedJobID) {
                    Text("Choose a job").tag(UUID?.none)
                    ForEach(model.jobs) { job in Text(job.name).tag(Optional(job.id)) }
                }
                Picker("Destination", selection: $model.selectedDestinationID) {
                    Text("Choose a writable volume").tag(UUID?.none)
                    ForEach(model.destinations) { choice in Text(choice.label).tag(Optional(choice.id)) }
                }
                Text("Reconnect an attached drive by verifying its saved drive identity and backup marker. Existing versions are rechecked and preserved. A different drive or replaced backup folder requires a new job.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Run Backup", action: model.startBackup).buttonStyle(.borderedProminent)
                    Button("Reconnect Backup", action: model.reconnectBackup)
                }.disabled(!model.canStart)
                if model.diskOperationBlocksCopy || model.existingMountBlocksCopy() || model.otherTransferBlocksBackup() {
                    Text("Wait for the current disk operation or copy to finish before starting a backup.").foregroundStyle(.secondary)
                }
            }
            .padding(8)
        }
        .disabled(model.isRunning)
    }
}

private struct BackupProgressPanel: View {
    let progress: BackupProgress?
    let cancelling: Bool
    let cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(cancelling ? "Stopping at a safe boundary…" : "Backup in progress…")
            if let progress {
                Text(progress.phase).font(.headline)
                Text(progress.path).lineLimit(2).textSelection(.enabled)
                Text("\(progress.copiedFiles) copied · \(progress.verifiedUnchangedFiles) verified unchanged · \(Int64(clamping: progress.bytesCopied), format: .byteCount(style: .file)) copied")
                    .foregroundStyle(.secondary)
            }
            Button("Cancel Backup", action: cancel).disabled(cancelling)
        }
    }
}

private struct BackupResultPanel: View {
    let receipt: BackupReceipt
    let showInFinder: () -> Void
    var body: some View {
        GroupBox(receipt.complete ? "Backup verified" : "Partial backup") {
            VStack(alignment: .leading, spacing: 10) {
                Text("\(receipt.copiedFiles) files copied and verified · \(receipt.verifiedUnchangedFiles) verified unchanged")
                Text("\(Int64(clamping: receipt.bytesCopied), format: .byteCount(style: .file)) copied").foregroundStyle(.secondary)
                if receipt.cancelled { Text("Cancelled. Completed files remain; run this job again to resume.") }
                if receipt.excludedPrivateDirectories > 0 { Text("Active TernDrive backup receipts were excluded to avoid copying this job's working files.").font(.caption).foregroundStyle(.secondary) }
                if receipt.issueCount > 0 {
                    Text("\(receipt.issueCount) items need attention. Showing up to 200 issues.").foregroundStyle(.orange)
                    ForEach(receipt.issues) { issue in
                        VStack(alignment: .leading) { Text(issue.path); Text(issue.message).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if !receipt.warnings.isEmpty {
                    DisclosureGroup("Copy notes (\(receipt.warningCount) observations)") {
                        ForEach(receipt.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Button("Show Backup Versions in Finder", action: showInFinder)
                Text("Copy completion is separate from safe removal. Eject the volume before disconnecting it.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(8)
        }
    }
}
