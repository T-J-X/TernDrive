import DiskDomain
import OperationContracts
import SwiftUI

struct DriveRulesView: View {
    @Bindable var model: DriveRulesModel
    let backups: BackupsModel

    var body: some View {
        Form {
            Section("When a drive connects") {
                Text("Choose how TernDrive opens an existing volume on its next connection. Rules run only while automatic mounting is enabled; already connected drives and recovered requests are not repeated.")
                    .foregroundStyle(.secondary)
                Text(model.status.automaticMountingEnabled ? "Automatic mounting is on." : "Automatic mounting is off. Enable it in Existing Volumes to run these rules.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Refresh Volumes", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                        .disabled(model.isBusy)
                    if model.isBusy { ProgressView().controlSize(.small) }
                }
            }
            DriveRuleEditor(model: model, backups: backups)
            if let message = model.message {
                Section("Status") { Text(message).accessibilityIdentifier("driveRules.message") }
            }
            Section("Saved Rules") {
                if model.status.rules.isEmpty { Text("No drive rules saved.").foregroundStyle(.secondary) }
                ForEach(model.status.rules) { rule in
                    DriveRuleRow(rule: rule, inactive: model.status.inactiveRuleIDs.contains(rule.id), model: model)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Drive Rules")
        .task { await backups.load(); await model.refresh() }
        .accessibilityIdentifier("driveRules.screen")
    }
}

private struct DriveRuleEditor: View {
    @Bindable var model: DriveRulesModel
    let backups: BackupsModel

    var body: some View {
        Section("Edit a Rule") {
            Picker("Connected volume", selection: Binding(get: { model.selectedTarget }, set: model.select)) {
                Text("Choose a volume").tag(DiskIdentity?.none)
                ForEach(model.targets) { disk in
                    Text("\(disk.displayName) · \(disk.volume?.filesystem.rawValue ?? "")").tag(Optional(disk.identity))
                }
            }
            .disabled(model.isBusy)
            Picker("Mount access", selection: $model.mountPreference) {
                Text("Automatic").tag(DriveMountPreference.automatic)
                Text("Writable when qualified").tag(DriveMountPreference.readWriteIfQualified)
                Text("Read-only").tag(DriveMountPreference.readOnly)
                Text("Never mount automatically").tag(DriveMountPreference.never)
            }
            Toggle("Open Finder after mounting", isOn: $model.openFinderAfterMount)
            Picker("Start backup after mounting", selection: $model.backupJobID) {
                Text("No backup").tag(UUID?.none)
                if backups.jobState.ready {
                    ForEach(backups.jobs) { job in Text(job.name).tag(Optional(job.id)) }
                }
                if let id = model.backupJobID, !backups.jobState.permitsRule(jobID: id) {
                    Text("Unavailable job").tag(Optional(id)).disabled(true)
                }
            }
            .disabled(model.isBusy || (model.mountPreference == .never && model.backupJobID == nil))
            if !backups.jobState.permitsRule(jobID: model.backupJobID) {
                Text("The saved backup job is unavailable. Choose a current job or No backup.").foregroundStyle(.secondary)
            }
            if backups.jobState.canRetryLoad {
                Button("Reload Saved Jobs") { Task { await backups.load() } }
                    .disabled(model.isBusy)
            }
            Text("Writable access still requires a qualified provider and a healthy volume. Linux volumes stay read-only. Backups start only when this exact mounted volume is an eligible writable destination; unavailable or busy jobs are skipped.")
                .font(.caption).foregroundStyle(.secondary)
            Button(model.selectedRule == nil ? "Save Rule…" : "Update Rule…") {
                Task { await model.save(jobs: backups.jobState) }
            }
                .disabled(!model.canSave || !backups.jobState.permitsRule(jobID: model.backupJobID))
                .accessibilityIdentifier("driveRules.save")
            if model.targets.isEmpty {
                Text("Connect a supported NTFS or Linux volume with a unique filesystem or partition identity to save a rule.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct DriveRuleRow: View {
    let rule: DriveRule
    let inactive: Bool
    let model: DriveRulesModel

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(rule.displayName).fontWeight(.medium)
                Text(Self.title(rule.mountPreference)).foregroundStyle(.secondary)
                if inactive {
                    Text("Provider or app trust changed. Reconnect this volume and save its rule again to enable it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if rule.openFinderAfterMount { Label("Open Finder", systemImage: "folder").font(.caption) }
                if rule.backupJobID != nil { Label("Start saved backup", systemImage: "arrow.triangle.2.circlepath").font(.caption) }
            }
            Spacer()
            Button("Remove…", role: .destructive) { Task { await model.remove(rule.id) } }
                .disabled(model.isBusy || !model.isConnected)
        }
    }

    private static func title(_ preference: DriveMountPreference) -> LocalizedStringResource {
        switch preference {
        case .automatic: "Automatic access"
        case .readWriteIfQualified: "Writable when qualified"
        case .readOnly: "Read-only"
        case .never: "Never mount automatically"
        }
    }
}
