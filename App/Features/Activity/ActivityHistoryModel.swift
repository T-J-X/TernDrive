import Foundation
import Observation

@MainActor @Observable
final class ActivityHistoryModel {
    private(set) var records: [ActivityRecord] = []
    private(set) var notices: [ActivityHistoryNotice] = []
    private(set) var writeIssue: ActivityHistoryIssue?
    private(set) var unsavedKey: ActivityRecordKey?
    private(set) var sessionID = UUID()
    private(set) var exportData: Data?
    private(set) var exportIssue = false
    var isExporting = false
    var focusedKey: ActivityRecordKey?
    let isFixture: Bool
    @ObservationIgnored private let store: ActivityHistoryStore?
    @ObservationIgnored private var pending: [ActivityRecordKey: ActivityRecord] = [:]
    @ObservationIgnored private var unsaved: [ActivityRecordKey: ActivityRecord] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    @ObservationIgnored private var writingRecord: ActivityRecord?
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    private var hasLoaded: Bool

    init(isFixture: Bool, store: ActivityHistoryStore? = nil) {
        self.isFixture = isFixture
        self.store = isFixture ? nil : store ?? .standard
        hasLoaded = isFixture
    }

    var observation: ActivityObservation { ActivityObservation(sessionID: sessionID, date: Date()) }

    func start() {
        guard !hasLoaded, loadTask == nil, let store else { return }
        loadTask = Task { [weak self] in
            let snapshot = await store.load()
            guard let self else { return }
            records = snapshot.records
            notices = snapshot.notices
            hasLoaded = true
            loadTask = nil
            drain()
        }
    }

    func observe(_ value: ActivityRecord) {
        var record = value
        record.observerSessionID = sessionID
        guard record.isValid else { limited(.oversized, key: record.key); return }
        let existing = pending[record.key] ?? (writingRecord?.key == record.key ? writingRecord : nil) ??
            unsaved[record.key] ?? records.first { $0.key == record.key }
        if record.sourceTime == nil { record.sourceTime = existing?.sourceTime }
        if let existing, existing.observerSessionID == sessionID,
           existing.outcome == record.outcome, existing.resources == record.resources,
           existing.sourceTime == record.sourceTime, existing.resultTime == record.resultTime,
           existing.failures == record.failures, existing.warnings == record.warnings, existing.metrics == record.metrics {
            if !isFixture, unsaved[record.key] != nil, pending[record.key] == nil, writingRecord?.key != record.key {
                guard pending.count < ActivityHistoryStore.maximumRows else { limited(.capacityLimited, key: record.key); return }
                pending[record.key] = record
                drain()
            }
            return
        }
        if isFixture {
            if let index = records.firstIndex(where: { $0.key == record.key }) {
                record.firstObservedAt = records[index].firstObservedAt
                records[index] = record
            } else if records.count < 256 { records.append(record) }
            else if let oldest = records.filter(\.canEvict).min(by: { $0.firstObservedAt < $1.firstObservedAt }),
                    let index = records.firstIndex(where: { $0.key == oldest.key }) { records[index] = record }
            else { limited(.capacityLimited, key: record.key) }
            records.sort { $0.lastObservedAt > $1.lastObservedAt }
            return
        }
        guard pending[record.key] != nil || pending.count < 256 else { limited(.capacityLimited, key: record.key); return }
        pending[record.key] = record
        drain()
    }

    private func limited(_ issue: ActivityHistoryIssue, key: ActivityRecordKey) {
        writeIssue = issue; unsavedKey = key
    }

    private func drain() {
        guard hasLoaded, writeTask == nil, !pending.isEmpty, let store else { return }
        writeTask = Task { [weak self] in
            guard let self else { return }
            while let next = pending.values.min(by: { $0.lastObservedAt < $1.lastObservedAt }) {
                pending.removeValue(forKey: next.key)
                writingRecord = next
                let result = await store.save(next)
                if let snapshot = result.snapshot {
                    records = snapshot.records
                    notices = snapshot.notices
                }
                if result.saved { unsaved.removeValue(forKey: next.key) }
                else if unsaved[next.key] != nil || unsaved.count < ActivityHistoryStore.maximumRows { unsaved[next.key] = next }
                for record in unsaved.values { preserveObserved(record) }
                if let issue = result.issue { limited(issue, key: next.key) }
                else if unsavedKey == next.key {
                    unsavedKey = unsaved.keys.first
                    writeIssue = unsaved.isEmpty ? nil : .storageUnavailable
                }
                writingRecord = nil
            }
            writeTask = nil
        }
    }

    private func preserveObserved(_ incoming: ActivityRecord) {
        var record = incoming
        if let index = records.firstIndex(where: { $0.key == record.key }) {
            record.firstObservedAt = records[index].firstObservedAt
            if record.sourceTime == nil { record.sourceTime = records[index].sourceTime }
            records[index] = record
        } else if records.count < ActivityHistoryStore.maximumRows { records.append(record) }
        records.sort { $0.lastObservedAt > $1.lastObservedAt }
    }

    func flush() async { await loadTask?.value; await writeTask?.value; await exportTask?.value }

    func prepareExport(openPanel: Bool) {
        guard exportTask == nil else { return }
        exportIssue = false
        let snapshot = records
        exportTask = Task { [weak self] in
            let data = await ActivityHistoryStore.redactedExport(snapshot)
            guard let self else { return }
            exportData = data
            exportIssue = data == nil
            if data != nil, openPanel, !isFixture { isExporting = true }
            exportTask = nil
        }
    }

    func exportFailed() { exportIssue = true }

    func simulateReopen() {
        guard isFixture else { return }
        sessionID = UUID()
        focusedKey = nil
    }

    func applyFixture(_ name: String) {
        guard isFixture, ["activityFamilies", "activityPartial", "activityLimited", "activityExport"].contains(name) else { return }
        if name == "activityLimited" {
            for index in 0..<256 {
                observe(observation.record(family: .format,
                    runID: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!, outcome: .unknown, resources: .unknown))
            }
            observe(observation.record(family: .copy, runID: UUID(), outcome: .copyFinished, resources: .released))
            return
        }
        for (index, family) in ActivityFamily.allCases.enumerated() {
            let runID = UUID(uuidString: String(format: "00000000-0000-0000-0001-%012d", index))!
            let outcomes: [ActivityOutcome] = [.formatted, .mountedReadOnly, .ejectedOwned, .mountedReadOnly,
                                             .copyFinished, .backupFinished, .candidatesRecovered, .analysisFinished]
            var record = observation.record(family: family, runID: runID,
                outcome: name == "activityPartial" ? (family == .format ? .unknown : .partial) : outcomes[index], resources: .unknown)
            record.warnings = [ActivityCodeCount(code: .unknownDetailsOmitted, count: 1)]
            observe(record)
            observe(record)
        }
        simulateReopen()
    }
}
