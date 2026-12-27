import SwiftUI

struct RecoveryHistoryView: View {
    @Bindable var model: RecoveryHistoryModel
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        GroupBox("Historical Recovery Display") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Display snapshots only. History cannot resume a scan, open an output folder, or grant device access.")
                    .foregroundStyle(.secondary)
                if let issue = model.observationIssue ?? model.writeIssue { Text(issue.message).foregroundStyle(.secondary) }
                ForEach(model.issues, id: \.self) { Text($0.message).foregroundStyle(.secondary) }
                if !model.unsaved.isEmpty {
                    Button("Retry Saving Recovery History", action: model.retryUnsaved).disabled(model.isClosing)
                        .accessibilityIdentifier("recovery-history.retry")
                }
                if let id = model.focusedID {
                    if let record = model.focusedRecord { recordContent(record) }
                    else {
                        Text("The exact historical recovery run is unavailable. No current scan or other record was substituted.")
                            .accessibilityIdentifier("recovery-history.missing")
                    }
                    Text(id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                        .accessibilityIdentifier("recovery-history.focus-id")
                    Button("Close Historical Recovery Display") { model.focus(nil) }
                        .disabled(model.isClosing).accessibilityIdentifier("recovery-history.close")
                } else {
                    ForEach(model.displayedRecords) { record in
                        let identity = HistoryRunPresentation(family: .recovery, runID: record.id)
                        let date = record.requested.date.formatted(Date.FormatStyle(date: .numeric, time: .standard, locale: locale, timeZone: timeZone))
                        Button { model.focus(record.id) } label: {
                            VStack(alignment: .leading) {
                                Text(record.outcome.title)
                                Text(date)
                                Text("Run \(identity.visibleRunID)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(model.isClosing).accessibilityIdentifier(identity.buttonIdentifier)
                        .accessibilityLabel(identity.accessibleName(title: record.outcome.title, date: date, locale: locale))
                        .help("Recorded run \(record.id.uuidString)")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("recovery-history.view")
    }

    @ViewBuilder private func recordContent(_ record: RecoveryHistoryRecord) -> some View {
        Text(record.outcome.title).font(.headline).accessibilityIdentifier("recovery-history.outcome")
        if record.isSimulation { Text("Simulated recovery display; no image was read or candidate bytes verified.") }
        Text("App request observed: \(record.requested.date.formatted(Date.FormatStyle(date: .numeric, time: .standard, locale: locale, timeZone: timeZone)))")
        if let observed = record.resultObserved {
            Text("App result observed: \(observed.date.formatted(Date.FormatStyle(date: .numeric, time: .standard, locale: locale, timeZone: timeZone)))")
        }
        Text("Provider start and end times are unavailable.")
        if let summary = record.summary {
            if summary.cancelled { Text("Cancellation was observed. Existing candidates may include a partial file; this is not a clean or full recovery.") }
            if summary.scanCompleted {
                Text("A completed scan was recorded. This does not establish intact originals or verified candidate bytes.")
                    .accessibilityIdentifier("recovery-history.scan-observation")
            } else { Text("The scan did not establish completion. Candidate observations are not complete totals.") }
            if summary.enumerationEstablished {
                Text("Recorded candidate files: \(UInt64(summary.candidateFiles).formatted(.number.locale(locale)))")
                Text("Recorded candidate bytes: \(summary.candidateBytes.formatted(.number.locale(locale)))")
                    .accessibilityIdentifier("recovery-history.candidate-bytes")
            } else {
                Text("Candidate counts and bytes are unavailable or zero; an empty result was not established.")
                    .accessibilityIdentifier("recovery-history.unknown-counts")
            }
            if !summary.sourceObservationUnchanged { Text("The source metadata observation did not match. Treat the candidates as incomplete.") }
            if summary.destinationObservationUnchanged == false {
                Text("The recovery destination changed or disconnected. Recorded counts do not confirm which files are still available.")
                    .accessibilityIdentifier("recovery-history.destination-changed")
            }
            if summary.issueDetailsOmitted { Text("An issue was recorded. Its free-form details were omitted; uncertainty remains.") }
            Text("Candidate names, types, digests and verification details are unavailable. Source observations are not an image checksum.")
        } else {
            Text("No terminal receipt is available. Publication, candidate counts and bytes are unknown; history cannot resume the scan.")
                .accessibilityIdentifier("recovery-history.no-receipt")
            if let failure = record.failure {
                Text(failure.message)
                Text(failure.rawValue).font(.caption).foregroundStyle(.secondary)
            }
        }
        Text("Resource release and safe removal are not established by this historical display.")
    }
}

struct HistoryRunPresentation: Equatable {
    let family: ActivityFamily
    let runID: UUID

    var visibleRunID: String { runID.uuidString }
    var buttonIdentifier: String { "\(family.rawValue)-history.open-\(runID.uuidString)" }

    func accessibleName(title: LocalizedStringResource, date: String, locale: Locale) -> String {
        var localizedTitle = title
        localizedTitle.locale = locale
        var localizedFamily = family.title
        localizedFamily.locale = locale
        return String(localized: "\(String(localized: localizedFamily)), \(String(localized: localizedTitle)), \(date), recorded run \(runID.uuidString)", locale: locale,
            comment: "Historical display button: localized owning family, outcome, app-observed date and full original run UUID. Display navigation only, never execution authority.")
    }
}
