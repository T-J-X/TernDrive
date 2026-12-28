import SwiftUI

struct BackupHistoryView: View {
    @Bindable var model: BackupHistoryModel
    let historicalKey: ActivityRecordKey?
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @State private var isListExpanded = false

    var body: some View {
        GroupBox("Recorded Backup History — Display Only") {
            VStack(alignment: .leading, spacing: 12) {
                Text("At most 20 saved runs and 256 provided details per run. History cannot run, resume, reconnect, select a destination, open Finder or read a device.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(model.issues, id: \.self) { Text($0.message).foregroundStyle(.orange) }
                if let issue = model.observationIssue { Text(issue.message).foregroundStyle(.orange) }
                if let issue = model.writeIssue { Text(issue.message).foregroundStyle(.orange) }
                if !model.unsaved.isEmpty {
                    Text("Some backup observations remain unsaved. Saving history never changes the actual backup outcome.")
                    Button("Retry Saving History Only", action: model.retryUnsaved).disabled(model.isClosing)
                }
                if let id = model.focusedID {
                    if let record = model.focusedRecord { recorded(record) }
                    else {
                        Text("The exact historical backup run is unavailable. No saved job, current result or other receipt was substituted.")
                            .accessibilityIdentifier("backup-history.missing")
                    }
                    Text(id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                        .accessibilityIdentifier("backup-history.focus-id")
                    Button("Close Recorded Snapshot") { model.focus(nil) }.disabled(model.isClosing)
                        .accessibilityIdentifier("backup-history.close")
                }
                DisclosureGroup(isExpanded: $isListExpanded) {
                    ForEach(model.displayedRecords) { record in
                        let identity = HistoryRunPresentation(family: .backup, runID: record.id)
                        Button { model.focus(record.id) } label: {
                            VStack(alignment: .leading) {
                                Text(record.outcome.title)
                                Text(date(record.requested.date)).font(.caption)
                                Text("Run \(identity.visibleRunID)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }.disabled(model.isClosing)
                            .accessibilityIdentifier(identity.buttonIdentifier)
                            .accessibilityLabel(identity.accessibleName(title: record.outcome.title, date: date(record.requested.date), locale: locale))
                            .help("Recorded run \(record.id.uuidString)")
                    }
                } label: {
                    Text("Saved and Unsaved Backup Snapshots")
                        .accessibilityIdentifier("backup-history.list")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { isListExpanded.toggle() }
                        .focusable()
                        .onKeyPress(.space) {
                            isListExpanded.toggle()
                            return .handled
                        }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
        .accessibilityIdentifier("backup-history.screen")
        .onChange(of: historicalKey, initial: true) { _, key in
            if let key, key.family == .backup { model.focus(key.runID) }
        }
    }

    private func date(_ value: Date) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .standard).locale(locale)
        style.timeZone = timeZone
        return value.formatted(style)
    }

    @ViewBuilder private func recorded(_ record: BackupHistoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recorded Snapshot — Separate From the Current Backup").font(.headline)
            Text(record.outcome.title).accessibilityIdentifier("backup-history.outcome")
            Text("App request observed: \(date(record.requested.date))")
            if let result = record.resultObserved { Text("App result observed: \(date(result.date))") }
            Text("App-observed times are not provider start or end times. Historical identifiers grant no job, attachment or safe-removal authority.")
                .font(.caption).foregroundStyle(.secondary)
            if record.isSimulation { Text("Simulated Backup Receipt — No Backup I/O or Actual Byte Verification") }
            if let summary = record.summary {
                if summary.destinationChanged == true {
                    Text("The destination changed or disconnected during this run or before the result arrived.")
                        .foregroundStyle(.orange)
                    if summary.cancelled { Text("The backup also reported cancellation.") }
                }
                Text("New files copied and checked: \(UInt64(summary.copiedFiles).formatted(.number.locale(locale)))")
                Text("Previously backed-up files checked unchanged: \(UInt64(summary.verifiedUnchangedFiles).formatted(.number.locale(locale)))")
                Text("Receipt-reported new-version file bytes: \(summary.newVersionBytes.formatted(.number.locale(locale))). Excludes unchanged-file bytes and is not a whole-job verified-byte total.")
                    .accessibilityIdentifier("backup-history.new-version-bytes")
                Text("Entries examined, including directories: \(UInt64(summary.examinedEntries).formatted(.number.locale(locale)))")
                Text("Private working directories excluded: \(UInt64(summary.excludedPrivateDirectories).formatted(.number.locale(locale)))")
                Text("Issue observations: \(UInt64(summary.issueCount).formatted(.number.locale(locale))). These are not unique failed-file counts.")
                    .accessibilityIdentifier("backup-history.issues")
                Text("Warning observations: \(UInt64(summary.warningObservationCount).formatted(.number.locale(locale))); provided distinct notes: \(UInt64(summary.providedDistinctWarningCount).formatted(.number.locale(locale))). Free-form meanings are omitted, not treated as none.")
                Text("Provided issue sample, not a whole-job suffix: \(summary.issues.count) retained of \(summary.providedIssueCount) provided; \(summary.omittedIssueDetails) observation details and \(summary.omittedIssueNames) names omitted. Issue meanings are unavailable.")
                ForEach(Array(summary.issues.enumerated()), id: \.offset) { _, detail in
                    if let name = detail.name { Text(name).textSelection(.enabled) }
                }
                Text("Per-file checksums, unchanged byte totals, skipped totals, remaining temporary files and nested-copy identities are unavailable in this receipt. No cleanup or complete metadata proof is claimed.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                if record.sourceChanged == true {
                    Text("The source changed during the backup.")
                } else if record.failure == .identityChanged {
                    Text("The destination changed or disconnected during this run or before the result arrived.")
                } else if record.failure == .receiptUnavailable {
                    Text("The backup receipt was unavailable.")
                }
                Text("No returned backup receipt. Publication, copied counts and byte totals are unknown; this does not mean nothing was copied or rolled back.")
                    .accessibilityIdentifier("backup-history.unknown")
            }
        }
        .accessibilityElement(children: .contain)
    }
}
