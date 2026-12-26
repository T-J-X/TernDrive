import Foundation
import Observation

@MainActor @Observable
final class RecoveryHistoryModel {
    static let fixtureNames = ["recoveryHistoryComplete", "recoveryHistoryPartial", "recoveryHistoryCancelled", "recoveryHistoryStub", "recoveryHistoryNoReceipt", "recoveryHistoryMissing"]
    private(set) var records: [RecoveryHistoryRecord] = []
    private(set) var issues: [RecoveryHistoryIssue] = []
    private(set) var writeIssue: RecoveryHistoryIssue?
    private(set) var observationIssue: RecoveryHistoryIssue?
    private(set) var unsaved: [UUID: RecoveryHistoryRecord] = [:]
    private(set) var focusedID: UUID?
    private(set) var isClosing = false
    @ObservationIgnored private let store: RecoveryHistoryStore?
    @ObservationIgnored private var pending: [UUID: RecoveryHistoryRecord] = [:]
    @ObservationIgnored private var requests: [UUID: RecoveryHistoryRecord] = [:]
    private var latest: [UUID: RecoveryHistoryRecord] = [:]
    @ObservationIgnored private var writingRecord: RecoveryHistoryRecord?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    private var hasLoaded: Bool
    private var closingRunID: UUID?

    init(isFixture: Bool, store: RecoveryHistoryStore? = nil) {
        self.store = isFixture ? nil : store ?? .standard
        hasLoaded = isFixture
    }

    var displayedRecords: [RecoveryHistoryRecord] {
        var combined = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        for record in unsaved.values { combined[record.id] = record }
        for record in latest.values { combined[record.id] = record }
        return combined.values.sorted { $0.requested.date > $1.requested.date }
    }

    var focusedRecord: RecoveryHistoryRecord? { focusedID.flatMap { id in displayedRecords.first { $0.id == id } } }

    func start() {
        guard !isClosing else { return }
        ensureLoaded()
    }

    private func ensureLoaded() {
        guard !hasLoaded, loadTask == nil, let store else { return }
        loadTask = Task { [weak self] in
            let snapshot = await store.load()
            guard let self else { return }
            if let snapshot { records = snapshot.records; issues = snapshot.issues }
            else { writeIssue = .unavailable }
            hasLoaded = true
            loadTask = nil
            drain()
        }
    }

    func observe(_ record: RecoveryHistoryRecord) {
        guard !isClosing || (record.id == closingRunID && record.phase != .requested) else { return }
        guard record.isValid else { observationIssue = .bounds; return }
        let existing = pending[record.id] ?? (writingRecord?.id == record.id ? writingRecord : nil) ??
            unsaved[record.id] ?? latest[record.id] ?? records.first { $0.id == record.id }
        guard existing == nil || (existing?.requested == record.requested &&
            existing?.isSimulation == record.isSimulation) else { observationIssue = .corrupt; return }
        if existing == record { return }
        if let existing, existing.phase != .requested, record.phase == .requested { return }
        guard latest[record.id] != nil || latest.count < 20 else { observationIssue = .capacity; return }
        latest[record.id] = record
        if unsaved[record.id] != nil { unsaved[record.id] = record }
        guard store != nil else {
            if let index = records.firstIndex(where: { $0.id == record.id }) { records[index] = record }
            else if records.count < 20 { records.append(record) }
            else {
                if unsaved[record.id] != nil || unsaved.count < 20 { unsaved[record.id] = record }
                writeIssue = .capacity
            }
            latest.removeValue(forKey: record.id)
            return
        }
        if record.phase == .requested { requests[record.id] = record }
        else { pending[record.id] = record }
        ensureLoaded()
        drain()
    }

    func focus(_ id: UUID?) {
        guard !isClosing else { return }
        focusedID = id
        start()
    }

    func retryUnsaved() {
        guard !isClosing, store != nil else { return }
        for record in unsaved.values where pending[record.id] == nil && requests[record.id] == nil && writingRecord?.id != record.id {
            if record.phase == .requested { requests[record.id] = record }
            else { pending[record.id] = record }
        }
        drain()
    }

    private func drain() {
        guard hasLoaded, writeTask == nil, let store, !requests.isEmpty || !pending.isEmpty else { return }
        writeTask = Task { [weak self] in
            guard let self else { return }
            while let next = requests.values.min(by: { $0.requested.date < $1.requested.date }) ??
                pending.values.min(by: { $0.requested.date < $1.requested.date }) {
                if next.phase == .requested { requests.removeValue(forKey: next.id) }
                else { pending.removeValue(forKey: next.id) }
                writingRecord = next
                let result = await store.save(next)
                if let snapshot = result.snapshot { records = snapshot.records; issues = snapshot.issues }
                if result.confirmed {
                    if unsaved[next.id] == next { unsaved.removeValue(forKey: next.id) }
                    if latest[next.id] == next { latest.removeValue(forKey: next.id) }
                } else {
                    let newest = latest[next.id] ?? next
                    if unsaved[next.id] != nil || unsaved.count < 20 { unsaved[next.id] = newest }
                }
                if let issue = result.issue { writeIssue = issue }
                else if unsaved.isEmpty { writeIssue = nil }
                writingRecord = nil
            }
            writeTask = nil
        }
    }

    func flush() async {
        await loadTask?.value
        await writeTask?.value
    }

    func stop() async {
        isClosing = true
        closingRunID = nil
        await flush()
    }

    func beginClosing(runID: UUID?) {
        guard !isClosing else { return }
        isClosing = true
        closingRunID = runID
    }
}
