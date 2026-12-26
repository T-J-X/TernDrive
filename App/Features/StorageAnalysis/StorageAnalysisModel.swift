import AppKit
import Foundation
import Observation
import TransferKit

struct StorageAnalysisBoundary: Sendable {
    let analyze: @Sendable (StorageAnalysisOptions, @escaping @Sendable (StorageAnalysisProgress) -> Void) async throws -> StorageAnalysisReport
    let validatedURL: @Sendable (StorageFile) async throws -> URL
    let openFinder: @MainActor @Sendable (URL) -> Bool

    static func live() -> StorageAnalysisBoundary {
        let service = StorageAnalysisService()
        return StorageAnalysisBoundary(analyze: { options, progress in
            try await service.analyze(options, progress: progress)
        }, validatedURL: { file in
            try await service.validatedURL(for: file)
        }, openFinder: { url in NSWorkspace.shared.activateFileViewerSelecting([url]); return true })
    }
}

@MainActor @Observable
final class StorageAnalysisModel: Equatable {
    private(set) var roots: [URL] = []
    private(set) var progress: StorageAnalysisProgress?
    private(set) var report: StorageAnalysisReport?
    private(set) var isRunning = false
    private(set) var isCancelling = false
    private(set) var errorMessage: LocalizedStringResource?
    private(set) var isClosing = false
    private(set) var isRevealing = false
    private(set) var currentRunID: UUID?
    private(set) var reportRunID: UUID?
    var isChoosingFolders = false
    var includeHidden = false
    var findDuplicates = true
    @ObservationIgnored private let boundary: StorageAnalysisBoundary?
    @ObservationIgnored var activityObserver: @MainActor (ActivityRecord) -> Void
    @ObservationIgnored private let isFixture: Bool
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation: UUID?
    @ObservationIgnored private var revealTask: Task<Void, Never>?
    @ObservationIgnored private var revealGeneration: UUID?
    @ObservationIgnored private let fixtureProgressHandled: (@MainActor @Sendable (Bool) -> Void)?

    init(isFixture: Bool = false, boundary: StorageAnalysisBoundary? = nil,
         fixtureProgressHandled: (@MainActor @Sendable (Bool) -> Void)? = nil,
         activityObserver: @escaping @MainActor (ActivityRecord) -> Void = { _ in }) {
        self.isFixture = isFixture
        self.boundary = boundary ?? (isFixture ? nil : .live())
        self.fixtureProgressHandled = isFixture ? fixtureProgressHandled : nil
        self.activityObserver = activityObserver
    }
    nonisolated static func == (lhs: StorageAnalysisModel, rhs: StorageAnalysisModel) -> Bool { lhs === rhs }
    var canAnalyze: Bool { boundary != nil && !roots.isEmpty && !isRunning && !isRevealing && !isClosing }
    var canChooseFolders: Bool { !isFixture && !isRunning && !isRevealing && !isClosing }
    var canReveal: Bool { report != nil && reportRunID == currentRunID && !isRunning && !isRevealing && !isClosing }

    func acceptFolders(_ result: Result<[URL], any Error>) {
        guard !isRunning, !isRevealing, !isClosing else { return }
        switch result {
        case .success(let values):
            roots = Array(Set(values)).sorted { $0.path < $1.path }
            report = nil
            reportRunID = nil
            currentRunID = nil
            progress = nil
            errorMessage = nil
        case .failure: errorMessage = "The folders could not be selected. Choose them again to analyze their contents."
        }
    }

    func start() {
        guard canAnalyze, let boundary else { return }
        let options = StorageAnalysisOptions(roots: roots, includeHidden: includeHidden, findDuplicates: findDuplicates)
        let token = UUID()
        generation = token
        currentRunID = token
        isRunning = true
        isCancelling = false
        progress = nil
        report = nil
        reportRunID = nil
        errorMessage = nil
        activityObserver(ActivityAdapters.requested(.analysis, runID: token))
        task = Task { [weak self, boundary] in
            var activityResult: ActivityRecord?
            do {
                try Task.checkCancellation()
                let result = try await boundary.analyze(options) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        let accepted = generation == token && isRunning && !isClosing && !isCancelling
                        defer { fixtureProgressHandled?(accepted) }
                        guard accepted else { return }
                        self.progress = progress
                    }
                }
                guard let self, generation == token, currentRunID == token else { return }
                self.report = result
                reportRunID = token
                activityResult = ActivityAdapters.analysis(result, runID: token, ownerFinished: true)
            } catch {
                guard let self, generation == token, currentRunID == token else { return }
                if error is CancellationError {
                    errorMessage = "Analysis was cancelled before a report was returned. No complete scan is available."
                } else {
                    errorMessage = "Analysis could not continue. Recheck the selected folders and try again."
                }
                activityResult = ActivityAdapters.failed(.analysis, runID: token, error: error)
            }
            guard let self, generation == token, currentRunID == token else { return }
            generation = nil
            isRunning = false
            isCancelling = false
            task = nil
            if let activityResult { activityObserver(activityResult) }
        }
    }

    func cancel() { guard isRunning else { return }; isCancelling = true; task?.cancel() }

    func reveal(_ file: StorageFile) {
        guard canReveal, let report, let runID = reportRunID, let boundary else { return }
        let matches: (StorageFile) -> Bool = { $0.id == file.id && $0.url == file.url }
        guard let observed = report.largestFiles.first(where: matches) ??
                report.duplicateGroups.lazy.flatMap(\.files).first(where: matches) else {
            errorMessage = "This file changed, moved or became unavailable after the scan. Analyze its folder again before revealing it."
            return
        }
        let token = UUID()
        revealGeneration = token
        isRevealing = true
        errorMessage = nil
        revealTask = Task { [weak self, boundary] in
            defer {
                if let self, revealGeneration == token {
                    revealGeneration = nil
                    isRevealing = false
                    revealTask = nil
                }
            }
            do {
                try Task.checkCancellation()
                let url = try await boundary.validatedURL(observed)
                guard let self, !Task.isCancelled, !isClosing, revealGeneration == token,
                      currentRunID == runID, reportRunID == runID else { return }
                guard url == observed.url else {
                    errorMessage = "This file changed, moved or became unavailable after the scan. Analyze its folder again before revealing it."
                    return
                }
                if !boundary.openFinder(url) { errorMessage = "Finder could not show this file. Try again after checking Finder is available." }
            } catch {
                guard let self, !Task.isCancelled, !isClosing, revealGeneration == token,
                      currentRunID == runID, reportRunID == runID else { return }
                errorMessage = "This file changed, moved or became unavailable after the scan. Analyze its folder again before revealing it."
            }
        }
    }

    func beginClosing() {
        isClosing = true
        isChoosingFolders = false
        cancel()
        revealTask?.cancel()
    }

    func stop() async {
        beginClosing()
        await task?.value
        await revealTask?.value
    }

    func waitForAnalysis() async { await task?.value }
    func waitForReveal() async { await revealTask?.value }
}

@MainActor @Observable
final class StorageAnalysisFixture {
    static let names: Set<String> = ["analysisNavigation", "analysisCancellation", "analysisQuit"]
    private(set) var starts = 0
    private(set) var isSuspended = false
    @ObservationIgnored private var continuation: CheckedContinuation<StorageAnalysisReport, any Error>?

    var boundary: StorageAnalysisBoundary {
        StorageAnalysisBoundary(analyze: { [self] _, _ in try await suspend() },
            validatedURL: { _ in throw StorageAnalysisFailure.sourceChanged }, openFinder: { _ in false })
    }

    private func suspend() async throws -> StorageAnalysisReport {
        try Task.checkCancellation()
        starts += 1
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            isSuspended = true
        }
    }

    func finishCancelled() {
        let pending = continuation
        continuation = nil
        isSuspended = false
        pending?.resume(throwing: CancellationError())
    }
}
