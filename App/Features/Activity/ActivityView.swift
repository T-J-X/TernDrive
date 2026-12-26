import SwiftUI
import UniformTypeIdentifiers

struct ActivityView: View {
    @Environment(\.locale) private var locale
    @State private var exportPreviewExpanded = true
    @Bindable var model: ActivityHistoryModel
    let openOwner: (ActivityRecordKey) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Activity").font(.largeTitle).fontWeight(.semibold)
                if model.isFixture {
                    Text("Simulated Activity summaries. These fixture values do not establish actual operations, file bytes or resource release.")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("activity.simulated-history")
                }
                Text("Historical summaries only. They never authorize a mount, copy, eject, cleanup or replay. Open the owning feature to inspect its original receipt and current independent admission.")
                    .foregroundStyle(.secondary)
                Text("Provider start/end times and unavailable totals stay unknown. App-requested, receipt-created, helper-transition and result-observed times are different facts.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(model.notices, id: \.issue) { notice in
                    Text(notice.issue.message).foregroundStyle(.orange)
                }
                HStack {
                    Button("Preview Redacted Export") { model.prepareExport(openPanel: false) }
                        .accessibilityIdentifier("activity.preview-export")
                    Button("Save Redacted Export…") { model.prepareExport(openPanel: true) }
                        .disabled(model.isFixture)
                        .accessibilityIdentifier("activity.save-export")
                    if model.isFixture {
                        Button("Simulate Reopen", action: model.simulateReopen)
                            .accessibilityIdentifier("activity.reopen")
                    }
                }
                if model.exportIssue {
                    Text("The bounded redacted export could not be prepared. No operation result changed.")
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("activity.export-issue")
                }
                if let data = model.exportData, let text = String(data: data, encoding: .utf8) {
                    DisclosureGroup(isExpanded: $exportPreviewExpanded) {
                        Text(text)
                            .accessibilityIdentifier("activity.export-preview")
                            .font(.caption.monospaced())
                    } label: {
                        Text("Redacted Summary Preview")
                            .accessibilityIdentifier("activity.export-disclosure")
                            .contentShape(Rectangle())
                            .onTapGesture { exportPreviewExpanded.toggle() }
                    }
                    .focusable()
                    .onKeyPress(.space) {
                        exportPreviewExpanded.toggle()
                        return .handled
                    }
                }
                if model.records.isEmpty {
                ContentUnavailableView {
                    Label("No Operations Yet", systemImage: "clock")
                } description: {
                    Text("Bounded summaries from disk operations, mounts, boot, BitLocker, copies, backups, recovery and analysis appear here. Original receipts remain with their owning feature.")
                }
                .accessibilityIdentifier("activity.empty")
                }
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(model.records) { record in
                        ActivityHistoryRow(record: record, isCurrentSession: record.observerSessionID == model.sessionID,
                            openOwner: { openOwner(record.key) })
                    }
                }
                Text("\(UInt64(model.records.count).formatted(.number.locale(locale))) summaries loaded · schema 1 · at most 256 rows / 64 KiB each. No age pruning. Only settled, explicitly resource-released summaries can be evicted; original authoritative receipts are never pruned here.")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("activity.loaded-count")
                    .padding(.bottom, 48)
            }
            .padding(28)
            .frame(maxWidth: 880, alignment: .leading)
        }
        .navigationTitle("Activity")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fileExporter(isPresented: $model.isExporting, document: ActivityExportDocument(data: model.exportData ?? Data()),
            contentType: .json, defaultFilename: "TernDrive-Redacted-Activity") { result in
                if case .failure = result { model.exportFailed() }
            }
        .accessibilityIdentifier("activity.screen")
    }
}

private extension ActivityOutcome {
    var statusBadgeStyle: StatusBadgeStyle {
        switch self {
        case .formatted, .copyFinished, .backupFinished, .candidatesRecovered, .analysisFinished, .ejectedOwned, .unmounted:
            return .emerald
        case .mountedWritable, .mountedReadOnly, .inProgress, .requested:
            return .blue
        case .unknown, .cancelled, .partial:
            return .amber
        case .refused, .failed, .externallyRemoved:
            return .red
        }
    }
}

private struct ActivityHistoryRow: View {
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    let record: ActivityRecord
    let isCurrentSession: Bool
    let openOwner: () -> Void

    var body: some View {
        let values = ActivityValueFormat(locale: locale, timeZone: timeZone)
        BentoCard(
            title: String(localized: record.key.family.title),
            subtitle: isCurrentSession ? "Observed this app session" : "Historical summary record",
            systemImage: "clock.arrow.circlepath",
            badge: record.outcome.rawValue.capitalized,
            badgeStyle: record.outcome.statusBadgeStyle
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    StatusBadgePill(title: String(localized: record.outcome.title), style: record.outcome.statusBadgeStyle)
                    Spacer()
                }

                Text(record.outcome.title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .accessibilityIdentifier("activity.outcome-\(record.key.family.rawValue)")

                Text(isCurrentSession ? "Summary observed this app session — still not execution authority" : "Historical summary — current operation state is not observed")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("activity.observation-\(record.key.family.rawValue)")

                if let source = record.sourceTime {
                    ActivityTimestampRow(timestamp: source, values: values, role: "source")
                } else {
                    Text("Source timestamp not recorded — not an inferred start time.")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("activity.source-time-unknown")
                }

                if let result = record.resultTime {
                    ActivityTimestampRow(timestamp: result, values: values, role: "result")
                } else {
                    Text("Result timestamp not recorded — not an inferred completion time.")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("activity.result-time-unknown")
                }

                ActivityTimestampRow(timestamp: ActivityTimestamp(date: record.firstObservedAt, provenance: .projectionFirstObserved),
                    values: values, role: "first-observed")
                ActivityTimestampRow(timestamp: ActivityTimestamp(date: record.lastObservedAt, provenance: .projectionLastObserved),
                    values: values, role: "last-observed")

                Text(record.resources.humanTitle)
                    .font(.caption.weight(.medium))
                    .accessibilityIdentifier("activity.resources-title")
                Text(record.resources.recordedMeaning)
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("activity.resources-meaning")

                if record.key.family == .copy {
                    Text("Copy attempt bytes are not a published-byte total. Confirmed and verified bytes cover only retained successful items (at most 256), not the whole job. Byte verification does not verify metadata.")
                        .font(.caption)
                    Text(values.copyScope(record))
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("activity.copy-scope")
                }

                if !record.metrics.isEmpty {
                    ForEach(record.metrics, id: \.kind) { metric in
                        ActivityMetricRow(metric: metric, values: values)
                    }
                } else {
                    Text("No numeric metrics were recorded. Missing totals are unknown, not zero or proof of completion.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if !record.failures.isEmpty {
                    ActivityCodeRows(title: "Recorded Failures", codes: record.failures, values: values, role: "failure")
                }
                if !record.warnings.isEmpty {
                    ActivityCodeRows(title: "Recorded Warnings", codes: record.warnings, values: values, role: "warning")
                }

                Text("Open the owning feature to inspect its retained original result and current readiness. This historical summary cannot retry, resume, mount, eject or clean up.")
                    .font(.caption).foregroundStyle(.secondary)

                ActivityDiagnosticDetails(record: record, values: values)

                HStack {
                    Button("Open Owning Feature", action: openOwner)
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("activity.open-\(record.key.family.rawValue)")
                        .accessibilityHint("Navigates to the owning feature only; does not execute the recorded request.")
                    Spacer()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(record.key.family.title)
    }
}

private struct ActivityTimestampRow: View {
    let timestamp: ActivityTimestamp
    let values: ActivityValueFormat
    let role: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(timestamp.provenance.humanTitle).font(.caption).fontWeight(.medium)
                .accessibilityIdentifier("activity.time-title-\(role)")
            Text(values.date(timestamp.date)).monospacedDigit()
                .accessibilityIdentifier("activity.time-value-\(role)")
            Text(timestamp.provenance.recordedMeaning).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(timestamp.provenance.humanTitle)
    }
}

private struct ActivityMetricRow: View {
    let metric: ActivityMetric
    let values: ActivityValueFormat
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(metric.kind.humanTitle).font(.caption).fontWeight(.medium)
                .accessibilityIdentifier("activity.metric-title-\(metric.kind.rawValue)")
            Text(values.metricValue(metric)).monospacedDigit().textSelection(.enabled)
                .accessibilityIdentifier("activity.metric-value-\(metric.kind.rawValue)")
            Text(metric.kind.recordedMeaning).font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("activity.metric-meaning-\(metric.kind.rawValue)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(metric.kind.humanTitle)
    }
}

private struct ActivityCodeRows: View {
    let title: LocalizedStringResource
    let codes: [ActivityCodeCount]
    let values: ActivityValueFormat
    let role: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption).fontWeight(.medium)
            ForEach(codes, id: \.code) { detail in
                VStack(alignment: .leading, spacing: 3) {
                    Text(detail.code.humanTitle)
                        .accessibilityIdentifier("activity.\(role)-title-\(detail.code.rawValue)")
                    Text("Recorded occurrences: \(values.count(detail.count))")
                        .font(.caption).monospacedDigit()
                        .accessibilityIdentifier("activity.\(role)-count-\(detail.code.rawValue)")
                    Text(detail.code.recordedMeaning).font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("activity.\(role)-meaning-\(detail.code.rawValue)")
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(detail.code.humanTitle)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

private struct ActivityDiagnosticDetails: View {
    let record: ActivityRecord
    let values: ActivityValueFormat
    var body: some View {
        DisclosureGroup("Diagnostic Codes") {
            Text("Machine codes below identify the stored schema only. They are not instructions or current operation authority.")
                .font(.caption).foregroundStyle(.secondary)
            Text(verbatim: record.key.family.rawValue + " / " + record.outcome.rawValue + " / " + record.resources.rawValue)
                .font(.caption.monospaced())
            ForEach(record.metrics, id: \.kind) { metric in
                Text(verbatim: metric.kind.rawValue + ": " + values.count(metric.value)).font(.caption.monospaced())
            }
            Text(verbatim: (record.failures + record.warnings).map { $0.code.rawValue }.joined(separator: " / "))
                .font(.caption.monospaced())
        }
        .accessibilityIdentifier("activity.diagnostics")
    }
}

struct ActivityOwnerFocus: View {
    let key: ActivityRecordKey
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(key.family.title).font(.headline)
                .accessibilityIdentifier("activity.owner-focus")
            Text("Historical record — navigation only, not restored job ownership.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Record identifier: \(key.runID.uuidString)")
                .font(.caption.monospaced()).textSelection(.enabled)
                .accessibilityIdentifier("activity.owner-record-id")
            Text("The original receipt, if retained, stays with this feature. History does not restore a job, select a device, or authorize an action. Use the feature’s current independent review.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(8)
    }
}

private struct ActivityExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
