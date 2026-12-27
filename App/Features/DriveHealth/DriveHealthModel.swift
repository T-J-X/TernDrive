import DiskDomain
import DriveHealth
import Foundation
import Observation

/// Bind one selected drive to a particular authenticated connection. The same
/// helper can accept a new session without changing its epoch or attachment IDs.
struct DriveHealthSession: Equatable, Sendable {
    let target: DiskIdentity
    private let selection: UUID
    private let connection: UUID

    init?(target: DiskIdentity?, selection: UUID, client: UUID?, handshake: UUID?, epoch: UUID?) {
        guard let target, let client, client == handshake, target.helperEpoch == epoch else { return nil }
        self.target = target
        self.selection = selection
        connection = client
    }

    /// The helper already checked the drive around its read. A new snapshot is
    /// required for a potential benchmark, never to retain a warning.
    @MainActor func checked(_ report: DriveHealthReport,
                            revalidate: () async throws -> Void) async throws -> DriveHealthReport {
        try Task.checkCancellation()
        guard report.target == target else { throw DriveHealthError.targetChanged }
        try report.validate()
        if report.permitsBenchmarkReview { try await revalidate() }
        try Task.checkCancellation()
        return report
    }
}

/// Controller inspection is read-only. Scratch sampling requires its own selection,
/// one-use approval and ordinary-user operation against a current mounted volume.
@MainActor @Observable
final class DriveHealthModel: Equatable {
    struct Approval: Identifiable, Equatable, Sendable {
        let id = UUID()
        let target: StorageBenchmarkTarget
    }
    typealias Snapshot = @MainActor @Sendable (DiskIdentity) async throws -> CatalogSnapshot
    typealias Benchmark = @Sendable (StorageBenchmarkTarget, @escaping @Sendable () async throws -> CatalogSnapshot,
                                     @escaping @Sendable (StorageBenchmarkProgress) -> Void) async throws -> StorageBenchmarkResult

    private(set) var report: DriveHealthReport?
    private(set) var isInspecting = false
    #if os(macOS)
    private(set) var message: LocalizedStringResource?
    #else
    private(set) var message: String?
    #endif

    private(set) var approvals = [Approval]()
    private(set) var benchmarkResult: StorageBenchmarkResult?
    private(set) var measuredTarget: StorageBenchmarkTarget?
    private(set) var isReviewingBenchmark = false
    private(set) var isBenchmarking = false
    private(set) var isCancellingBenchmark = false
    private(set) var benchmarkProgress: StorageBenchmarkProgress?
    private(set) var benchmarkMessage: String?
    var blocksDiskOperations: Bool { isBenchmarking || isReviewingBenchmark }
    @ObservationIgnored var benchmarkPermitted: @MainActor (DiskIdentity) -> Bool = { _ in false }
    @ObservationIgnored private let query: @Sendable (DiskIdentity) async throws -> DriveHealthReport
    @ObservationIgnored private let snapshot: Snapshot?
    @ObservationIgnored private let benchmark: Benchmark?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var benchmarkTask: Task<Void, Never>?
    @ObservationIgnored private var selection: DiskIdentity?
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var operationID: UUID?
    private var stopped = false

    init(query: @escaping @Sendable (DiskIdentity) async throws -> DriveHealthReport,
         snapshot: Snapshot? = nil, benchmark: Benchmark? = nil) {
        self.query = query
        self.snapshot = snapshot
        self.benchmark = benchmark
    }

    nonisolated static func == (lhs: DriveHealthModel, rhs: DriveHealthModel) -> Bool { lhs === rhs }

    func select(_ target: DiskIdentity?) {
        guard selection != target else { return }
        task?.cancel(); task = nil; requestID = UUID()
        cancelBenchmark()
        selection = target; report = nil; message = nil; isInspecting = false
        clearMeasurement()
    }

    func inspect(_ target: DiskIdentity) {
        guard !stopped, !blocksDiskOperations else { return }
        select(target)
        guard !isInspecting else { return }
        clearMeasurement()
        let request = UUID(); requestID = request; isInspecting = true; message = nil; report = nil
        task = Task { [weak self, query] in
            do {
                let result = try await query(target)
                try result.validate()
                guard !Task.isCancelled, let self, self.requestID == request, self.selection == target else { return }
                guard result.target == target else { throw DriveHealthError.targetChanged }
                self.report = result; self.isInspecting = false; self.task = nil
            } catch {
                guard !Task.isCancelled, let self, self.requestID == request else { return }
                self.isInspecting = false; self.task = nil
                self.message = "Health could not be confirmed. Refresh the device selection and try again."
            }
        }
    }

    var canReviewBenchmark: Bool {
        guard !stopped, !isInspecting, !blocksDiskOperations, let report, report.target == selection,
              report.permitsBenchmarkReview,
              snapshot != nil, benchmark != nil else { return false }
        return benchmarkPermitted(report.target)
    }

    func reviewBenchmark(for target: DiskIdentity) {
        guard canReviewBenchmark, target == selection else { return }
        clearMeasurement()
        isReviewingBenchmark = true
        let id = UUID()
        operationID = id
        benchmarkTask = Task { [weak self] in
            defer { self?.finish(id) }
            do {
                try Task.checkCancellation()
                guard let catalog = try await self?.currentCatalog(for: target, operation: id) else { return }
                let choices = try StorageBenchmarkTarget.choices(for: target, in: catalog, userID: getuid())
                guard !Task.isCancelled, let self, self.selection == target, self.operationID == id else { return }
                guard self.benchmarkPermitted(target) else { throw StorageBenchmarkError.targetChanged }
                self.approvals = choices.map { Approval(target: $0) }
                if choices.isEmpty {
                    self.benchmarkMessage = "Choose a writable APFS or journaled HFS+ volume mounted by your account with 64 MiB available. TernDrive must confirm it is unencrypted."
                }
            } catch {
                guard !Task.isCancelled, let self, self.operationID == id else { return }
                self.benchmarkMessage = "No current volume could be confirmed. Refresh the drive and try again."
            }
        }
    }

    func startBenchmark(_ approval: Approval) {
        let target = approval.target
        // A late tap from an older review must leave the current choices alone.
        guard approvals.contains(approval) else { return }
        guard canReviewBenchmark, selection == target.physical, let benchmark else {
            // All choices in this review share the selected physical drive's permission.
            approvals.removeAll()
            return
        }
        clearMeasurement()
        isBenchmarking = true
        let id = UUID()
        operationID = id
        benchmarkProgress = .init(phase: .preparing, currentSpeedMBs: 0, fraction: 0, bytesProcessed: 0,
                                  totalBytes: 2 * StorageBenchmarkTarget.sampleBytes)
        benchmarkTask = Task { [weak self] in
            defer { self?.finish(id) }
            do {
                try Task.checkCancellation()
                let result = try await benchmark(target, { [weak self] in
                    guard let self else { throw CancellationError() }
                    return try await self.currentCatalog(for: target.physical, operation: id)
                }, { [weak self] update in
                    Task { @MainActor [weak self] in
                        guard let self, self.operationID == id, self.selection == target.physical, self.isBenchmarking,
                              !self.isCancellingBenchmark, update.bytesProcessed >= (self.benchmarkProgress?.bytesProcessed ?? 0)
                        else { return }
                        self.benchmarkProgress = update
                    }
                })
                guard !Task.isCancelled, let self, self.operationID == id, self.selection == target.physical else { return }
                guard self.benchmarkPermitted(target.physical) else { throw StorageBenchmarkError.targetChanged }
                self.measuredTarget = target
                self.benchmarkResult = result
            } catch {
                guard !Task.isCancelled, let self, self.operationID == id else { return }
                self.benchmarkMessage = (error as? StorageBenchmarkError)?.errorDescription
                    ?? "The selected drive could not be rechecked. Refresh the drive and try again."
            }
        }
    }

    private func currentCatalog(for target: DiskIdentity, operation: UUID) async throws -> CatalogSnapshot {
        func validate() throws {
            try Task.checkCancellation()
            // A retained refresh can be called from an uncancelled task during shutdown.
            guard !stopped, blocksDiskOperations, !isCancellingBenchmark,
                  operationID == operation, selection == target, benchmarkPermitted(target) else {
                throw StorageBenchmarkError.targetChanged
            }
        }
        guard let snapshot else { throw StorageBenchmarkError.targetChanged }
        try validate()
        let current = try await snapshot(target)
        try validate()
        return current
    }

    private func clearMeasurement() {
        approvals.removeAll()
        measuredTarget = nil
        benchmarkResult = nil
        benchmarkProgress = nil
        benchmarkMessage = nil
    }

    func cancelBenchmark() {
        approvals.removeAll()
        guard let benchmarkTask else { return }
        isCancellingBenchmark = true
        benchmarkTask.cancel()
        // Do not release operation admission until the worker's descriptors drain.
    }

    private func finish(_ id: UUID) {
        guard operationID == id else { return }
        operationID = nil
        isBenchmarking = false
        isReviewingBenchmark = false
        isCancellingBenchmark = false
        benchmarkTask = nil
        benchmarkProgress = nil
    }

    func stop() {
        stopped = true
        task?.cancel(); requestID = UUID(); isInspecting = false
        cancelBenchmark()
    }

    func waitForCompletion() async {
        await task?.value
        await benchmarkTask?.value
    }
}
