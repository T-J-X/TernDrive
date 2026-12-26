import DiskDomain
import DriveHealth
import Foundation
import Observation

/// Presentation owns a request task; the helper independently owns controller I/O and its device pin.
@MainActor @Observable
final class DriveHealthModel: Equatable {
    private(set) var report: DriveHealthReport?
    private(set) var isInspecting = false
    private(set) var message: LocalizedStringResource?

    // Benchmark state
    private(set) var benchmarkResult: StorageBenchmarkResult?
    private(set) var isBenchmarking = false
    private(set) var benchmarkProgress: StorageBenchmarkProgress?

    @ObservationIgnored private let query: @Sendable (DiskIdentity) async throws -> DriveHealthReport
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var benchmarkTask: Task<Void, Never>?
    @ObservationIgnored private var selection: DiskIdentity?
    @ObservationIgnored private var requestID = UUID()

    init(query: @escaping @Sendable (DiskIdentity) async throws -> DriveHealthReport) { self.query = query }
    nonisolated static func == (lhs: DriveHealthModel, rhs: DriveHealthModel) -> Bool { lhs === rhs }

    func select(_ target: DiskIdentity?) {
        guard selection != target else { return }
        task?.cancel(); task = nil; requestID = UUID()
        cancelBenchmark()
        selection = target; report = nil; message = nil; isInspecting = false
        benchmarkResult = nil
        benchmarkProgress = nil
    }

    func inspect(_ target: DiskIdentity) {
        select(target)
        guard !isInspecting else { return }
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

    func runBenchmark(mountURL: URL? = nil, fileURL: URL? = nil) {
        cancelBenchmark()
        isBenchmarking = true
        message = nil
        benchmarkProgress = StorageBenchmarkProgress(
            phase: .preparing,
            currentSpeedMBs: 0.0,
            fraction: 0.0,
            bytesProcessed: 0,
            totalBytes: StorageBenchmarkEngine.defaultSampleBytes
        )

        benchmarkTask = Task { [weak self] in
            do {
                let targetMountURL = mountURL ?? (fileURL == nil ? FileManager.default.temporaryDirectory : nil)
                let result = try await StorageBenchmarkEngine.run(
                    mountURL: targetMountURL,
                    fileURL: fileURL,
                    sampleBytes: StorageBenchmarkEngine.defaultSampleBytes,
                    progress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.isBenchmarking else { return }
                            self.benchmarkProgress = progress
                        }
                    }
                )
                guard !Task.isCancelled, let self else { return }
                self.benchmarkResult = result
                self.isBenchmarking = false
                self.benchmarkTask = nil
            } catch is CancellationError {
                guard let self else { return }
                self.isBenchmarking = false
                self.benchmarkTask = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.isBenchmarking = false
                self.benchmarkTask = nil
                self.message = "Storage benchmark failed: \(error.localizedDescription)"
            }
        }
    }

    func cancelBenchmark() {
        benchmarkTask?.cancel()
        benchmarkTask = nil
        isBenchmarking = false
    }

    func stop() {
        task?.cancel(); task = nil; requestID = UUID(); isInspecting = false
        cancelBenchmark()
    }
}
