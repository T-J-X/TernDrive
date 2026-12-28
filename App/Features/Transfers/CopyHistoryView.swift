import SwiftUI

struct CopyHistoryView: View {
    @Bindable var model: CopyHistoryModel
    let historicalKey: ActivityRecordKey?
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @State private var isListExpanded = false

    var body: some View {
        GroupBox("Recorded Copy History — Display Only") {
            VStack(alignment: .leading, spacing: 12) {
                Text("At most 20 saved runs and 256 retained item records per run. History never resumes a copy, selects a destination, opens Finder or reads a device.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(model.issues, id: \.self) { Text($0.message).foregroundStyle(.orange) }
                if let issue = model.observationIssue {
                    Text(issue.message).foregroundStyle(.orange).accessibilityIdentifier("copy-history.refused-observation")
                    Text("One or more history observations were refused. Actual copy results are unchanged; no saved record or unfinished request was evicted.")
                        .font(.caption)
                }
                if let issue = model.writeIssue {
                    Text(issue.message).foregroundStyle(.orange).accessibilityIdentifier("copy-history.storage-warning")
                }
                if !model.unsaved.isEmpty {
                    Text("Some observed copy results remain unsaved in this session. Saving history is separate from the actual copy outcome.")
                    Button("Retry Saving History Only", action: model.retryUnsaved)
                        .disabled(model.isClosing).accessibilityIdentifier("copy-history.retry")
                }
                if let id = model.focusedID {
                    if let record = model.focusedRecord { recorded(record) }
                    else {
                        Text("The exact requested historical copy snapshot is unavailable. No current job or another receipt was substituted; no operation will be replayed.")
                            .accessibilityIdentifier("copy-history.missing")
                    }
                    Text(id.uuidString).font(.caption).textSelection(.enabled).accessibilityIdentifier("copy-history.focus-id")
                    Button("Close Recorded Snapshot") { model.focus(nil) }
                        .disabled(model.isClosing).accessibilityIdentifier("copy-history.close")
                }
                DisclosureGroup(isExpanded: $isListExpanded) {
                    ForEach(model.displayedRecords) { record in
                        let identity = HistoryRunPresentation(family: .copy, runID: record.id)
                        Button { model.focus(record.id) } label: {
                            VStack(alignment: .leading) {
                                Text(title(record))
                                Text(date(record.requested.date)).font(.caption)
                                Text("Run \(identity.visibleRunID)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(model.isClosing).accessibilityIdentifier(identity.buttonIdentifier)
                        .accessibilityLabel(identity.accessibleName(title: title(record), date: date(record.requested.date), locale: locale))
                        .help("Recorded run \(record.id.uuidString)")
                    }
                } label: {
                    Text("Saved and Unsaved Copy Snapshots")
                        .accessibilityIdentifier("copy-history.list")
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
        .accessibilityIdentifier("copy-history.screen")
        .onChange(of: historicalKey, initial: true) { _, key in
            if let key, key.family == .copy { model.focus(key.runID) }
        }
    }

    private func title(_ record: CopyHistoryRecord) -> LocalizedStringResource {
        switch record.phase {
        case .requested: "Recorded Copy Request — Terminal Outcome Unknown"
        case .failureObserved: "Recorded Failure Without Returned Receipt — Publication and Totals Unknown"
        case .receiptObserved: record.summary?.displaySummary.title ?? "Recorded copy result unavailable"
        }
    }

    private func date(_ value: Date) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .standard).locale(locale)
        style.timeZone = timeZone
        return value.formatted(style)
    }

    @ViewBuilder private func recorded(_ record: CopyHistoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recorded Snapshot — Separate From the Current Copy").font(.headline)
            Text(title(record)).accessibilityIdentifier("copy-history.result-title")
            Text("App request observed: \(date(record.requested.date))")
            if let result = record.resultObserved { Text("App result observed: \(date(result.date))") }
            Text("These are app-observed dates, not provider start or end times. No current attachment or safe-removal authority is retained.")
                .font(.caption).foregroundStyle(.secondary)
            if record.isSimulation { Text("Simulated Receipt — No File I/O or Actual Byte Verification") }
            if let saved = record.summary {
                let summary = saved.displaySummary
                if summary.destinationChanged {
                    Text(TransferResultSummary.message(for: .identityChanged)).font(.callout)
                }
                Text("\(summary.copiedFiles) files copied · \(summary.skippedItems) skipped · \(summary.failedItems) failed or conflicted")
                Text("Bytes written during copy attempts: \(summary.bytesCopied). This may include unpublished partial or failed attempts; it is not a completed-byte total.")
                    .accessibilityIdentifier("copy-history.attempted-bytes")
                Text("Confirmed copied bytes in shown items: \(summary.copiedBytesInShownItems). This is the retained item suffix, not a whole-job copied-byte total.")
                    .accessibilityIdentifier("copy-history.confirmed-bytes")
                Text("Verified bytes in shown confirmed items: \(summary.verifiedBytesInShownItems). Showing \(summary.items.count) of \(summary.itemCount) item records (at most 256 retained). No whole-job verified-byte total is available.")
                    .accessibilityIdentifier("copy-history.verified-bytes")
                Text("Item records are not unique file or folder counts. A directory’s children have separate results; byte verification never proves metadata or safe removal.").font(.caption)
                ForEach(Array(saved.items.enumerated()), id: \.offset) { index, item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).textSelection(.enabled)
                        if item.selectedRoot { Text("Selected source root — its name is checked too.").font(.caption) }
                        Text(summary.items[index].message).font(.callout)
                        ForEach(Array(item.warnings.enumerated()), id: \.offset) { _, warning in
                            Text(warning.code.recordedMeaning).font(.caption).foregroundStyle(.orange)
                        }
                        if item.omittedWarnings > 0 { Text("Additional recorded warnings omitted: \(item.omittedWarnings). Their absence here is not proof of no limitations.").font(.caption) }
                        if !item.temporaryNames.isEmpty || item.omittedTemporaryNames > 0 {
                            Text("Cumulative cleanup snapshot: \(item.temporaryNames.formatted(.list(type: .and))) · additional names omitted: \(item.omittedTemporaryNames). Snapshots can repeat; they are not a unique temporary-file count or permission to delete.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                if !saved.cleanupNames.isEmpty || saved.omittedCleanupNames > 0 {
                    Text("Deferred cleanup recorded: \(saved.cleanupNames.formatted(.list(type: .and))) · additional names omitted: \(saved.omittedCleanupNames). No destination access or cleanup is authorized from history.")
                        .foregroundStyle(.orange).accessibilityIdentifier("copy-history.cleanup")
                }
                if saved.omittedNamesOrContexts > 0 {
                    Text("Unsafe names or free-form contexts omitted: \(saved.omittedNamesOrContexts). Typed failures and uncertainty remain recorded.").font(.caption)
                }
            } else if record.phase == .failureObserved {
                if let failure = record.observedFailure { Text(TransferResultSummary.withoutReceipt(failure)) }
                Text("No terminal receipt was returned. Work may already have been published; copied, verified and attempted totals are unknown. This is not rollback or permission to retry automatically.")
                    .foregroundStyle(.orange).accessibilityIdentifier("copy-history.no-receipt")
                if record.failureContextOmitted { Text("Free-form failure details were omitted; no unsafe path or error text was saved.").font(.caption) }
            } else {
                Text("The request was saved, but no terminal receipt or failure observation was saved. The outcome is unknown, not completed or cancelled; history cannot resume or reconcile it.")
                    .foregroundStyle(.orange).accessibilityIdentifier("copy-history.missing-terminal")
            }
        }.accessibilityElement(children: .contain)
    }
}
