import Darwin
import Foundation
@testable import TernDrive
@testable import TransferKit

enum AnalysisCheckFailure: Error { case assertion(String) }

@MainActor
final class AnalysisBoundaryProbe {
    var scanStarts = 0
    var revealStarts = 0
    var finderCalls = 0
    var finderAvailable = true
    var options: StorageAnalysisOptions?
    var validatedFile: StorageFile?
    var scanCancelled = false
    var revealCancelled = false
    var progressDecisions: [Bool] = []
    var callbacks: [@Sendable (StorageAnalysisProgress) -> Void] = []
    private var scanReply: CheckedContinuation<StorageAnalysisReport, any Error>?
    private var revealReply: CheckedContinuation<URL, any Error>?
    private var scanArrival: CheckedContinuation<Void, Never>?
    private var revealArrival: CheckedContinuation<Void, Never>?
    private var cancellationArrival: CheckedContinuation<Void, Never>?
    private var progressArrival: CheckedContinuation<Void, Never>?

    var boundary: StorageAnalysisBoundary {
        StorageAnalysisBoundary(analyze: { [self] options, progress in try await analyze(options, progress: progress) },
            validatedURL: { [self] file in try await validate(file) },
            openFinder: { [self] _ in finderCalls += 1; return finderAvailable })
    }

    private func analyze(_ options: StorageAnalysisOptions,
                         progress: @escaping @Sendable (StorageAnalysisProgress) -> Void) async throws -> StorageAnalysisReport {
        try Task.checkCancellation()
        scanStarts += 1
        self.options = options
        callbacks.append(progress)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                scanReply = continuation
                let pending = scanArrival
                scanArrival = nil
                pending?.resume()
            }
        } onCancel: { Task { @MainActor [self] in noteCancellation(reveal: false) } }
    }

    private func validate(_ file: StorageFile) async throws -> URL {
        try Task.checkCancellation()
        revealStarts += 1
        validatedFile = file
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                revealReply = continuation
                let pending = revealArrival
                revealArrival = nil
                pending?.resume()
            }
        } onCancel: { Task { @MainActor [self] in noteCancellation(reveal: true) } }
    }

    private func noteCancellation(reveal: Bool) {
        if reveal { revealCancelled = true } else { scanCancelled = true }
        let pending = cancellationArrival
        cancellationArrival = nil
        pending?.resume()
    }

    func waitForScan() async {
        if scanReply != nil { return }
        await withCheckedContinuation { scanArrival = $0 }
    }
    func waitForReveal() async {
        if revealReply != nil { return }
        await withCheckedContinuation { revealArrival = $0 }
    }
    func waitForCancellation(reveal: Bool = false) async {
        if reveal ? revealCancelled : scanCancelled { return }
        await withCheckedContinuation { cancellationArrival = $0 }
    }
    func progressHandled(_ accepted: Bool) {
        progressDecisions.append(accepted)
        let pending = progressArrival
        progressArrival = nil
        pending?.resume()
    }
    func sendProgress(_ value: StorageAnalysisProgress, callback: Int = 0) async {
        await withCheckedContinuation { continuation in
            progressArrival = continuation
            callbacks[callback](value)
        }
    }
    func finishScan(_ result: Result<StorageAnalysisReport, any Error>) {
        let pending = scanReply
        scanReply = nil
        pending?.resume(with: result)
    }
    func finishReveal(_ result: Result<URL, any Error>) {
        let pending = revealReply
        revealReply = nil
        pending?.resume(with: result)
    }
}

@MainActor
enum StorageAnalysisChecks {
    static let root = URL(fileURLWithPath: "/fixture-only/analysis-root", isDirectory: true)

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw AnalysisCheckFailure.assertion(message) }
    }

    static func file(inode: UInt64 = 41, bytes: Int64 = 512) -> StorageFile {
        var info = stat()
        info.st_dev = 17
        info.st_ino = inode
        info.st_size = bytes
        info.st_mode = UInt16(S_IFREG)
        var rootInfo = stat()
        rootInfo.st_dev = 17
        rootInfo.st_ino = 11
        return StorageFile(url: root.appendingPathComponent("observed-file", isDirectory: false), bytes: UInt64(bytes), allocatedBytes: 4096,
            fingerprint: StorageFingerprint(info), rootURL: root, rootNode: StorageNode(rootInfo), filesystem: FilesystemIdentity(statfs()))
    }

    static func report(cancelled: Bool = false, file: StorageFile? = file()) -> StorageAnalysisReport {
        StorageAnalysisReport(roots: [root], totalBytes: file?.bytes ?? 0, allocatedBytes: file?.allocatedBytes ?? 0,
            fileCount: file == nil ? 0 : 1, examinedEntries: 1, skippedSymbolicLinks: 0, skippedHardLinks: 0,
            overlappingRoots: 0, largestFiles: file.map { [$0] } ?? [], largestFolders: [], duplicateGroups: [],
            omittedDuplicateGroups: 0, issues: [], issueCount: 0, cancelled: cancelled, reachedEntryLimit: false,
            duplicateCheckRequested: true, duplicatePathLimitReached: false)
    }

    static func owner(_ probe: AnalysisBoundaryProbe) -> AppSession {
        AppSession(arguments: ["analysis-private-checks", "--ui-testing-fixtures", "--fixture", "analysisNavigation"],
            analysisBoundary: probe.boundary, analysisProgressHandled: probe.progressHandled)
    }

    static func completedOwner(_ probe: AnalysisBoundaryProbe) async -> AppSession {
        let session = owner(probe)
        session.storageAnalysis.start()
        await probe.waitForScan()
        probe.finishScan(.success(report()))
        await session.storageAnalysis.waitForAnalysis()
        return session
    }

    static func navigationAndCallbacks() async throws {
        let probe = AnalysisBoundaryProbe()
        let session = owner(probe)
        let model = session.storageAnalysis
        var observed: [ActivityRecord] = []
        model.activityObserver = { [weak history = session.activity] record in
            observed.append(record)
            history?.observe(record)
        }
        model.start()
        await probe.waitForScan()
        let token = model.currentRunID
        try require(token != nil && model.reportRunID == nil, "run and retained report IDs initially distinct")
        let progress = StorageAnalysisProgress(phase: "FAKE read", path: "FAKE path", examinedEntries: 1, uniqueFiles: 1, bytes: 512, hashedFiles: 0)
        await probe.sendProgress(progress)
        await probe.sendProgress(.init(phase: "Delayed", path: "", examinedEntries: 0,
                                       uniqueFiles: 0, bytes: 0, hashedFiles: 0))
        try require(probe.progressDecisions == [true, false] && model.progress?.bytes == 512,
                    "same-run progress cannot move cumulative counts backward")
        session.selection = .activity
        session.selection = .storageAnalysis
        try require(session.storageAnalysis === model && model.currentRunID == token && model.isRunning, "navigation preserves owner and exact token")
        try require(model.roots == [root] && model.progress?.bytes == 512, "navigation preserves scope and observed progress")
        model.start()
        model.acceptFolders(.success([URL(fileURLWithPath: "/fixture-only/replacement", isDirectory: true)]))
        try require(probe.scanStarts == 1 && model.roots == [root], "busy start and folder callback refused")
        probe.finishScan(.success(report()))
        await model.waitForAnalysis()
        probe.finishScan(.success(report(cancelled: true)))
        try require(observed.count == 2 && observed.allSatisfy { $0.key.runID == token }, "exactly one requested/result callback with same UUID")
        try require(observed.map(\.outcome) == [.requested, .analysisFinished], "real typed success observed")
        try require(model.reportRunID == token && model.report?.totalBytes == 512 && !model.isRunning, "report bound to original run")
        try require(session.activity.records.count == 1 && session.activity.records.first?.key.runID == token, "same-key owner upsert deduplicates Activity")
        session.showActivityRecord(ActivityRecordKey(family: .analysis, runID: token!))
        try require(session.selection == .storageAnalysis && probe.scanStarts == 1, "current Activity navigation does not execute")
        await probe.sendProgress(StorageAnalysisProgress(phase: "FAKE late", path: "FAKE old", examinedEntries: 9, uniqueFiles: 9, bytes: 999, hashedFiles: 9))
        try require(probe.progressDecisions == [true, false, false] && model.progress?.bytes == 512, "late completed-run progress refused")
        let historicalID = UUID()
        session.activity.observe(ActivityAdapters.requested(.analysis, runID: historicalID))
        session.showActivityRecord(ActivityRecordKey(family: .analysis, runID: historicalID))
        try require(model.currentRunID == token && model.reportRunID == token && probe.scanStarts == 1, "historical focus never rebinds current report")
        await session.prepareToQuit()
        print("PASS actual session navigation, roots/progress, callback UUID/exactly-once, dedup, historical focus")
    }

    static func replacedRunProgress() async throws {
        let probe = AnalysisBoundaryProbe()
        let session = await completedOwner(probe)
        let model = session.storageAnalysis
        let oldID = model.currentRunID
        model.start()
        await probe.waitForScan()
        try require(model.currentRunID != oldID && model.report == nil && model.reportRunID == nil, "new explicit run invalidates retained report")
        await probe.sendProgress(StorageAnalysisProgress(phase: "FAKE old", path: "FAKE old", examinedEntries: 8, uniqueFiles: 8, bytes: 888, hashedFiles: 0), callback: 0)
        try require(model.progress == nil && probe.progressDecisions.last == false, "prior generation cannot update replacement scan")
        probe.finishScan(.success(report()))
        await model.waitForAnalysis()
        try require(session.activity.records.count == 2 && model.reportRunID == model.currentRunID, "explicit second run retains distinct history")
        model.reveal(file(), from: oldID)
        try require(!model.isRevealing && probe.revealStarts == 0 && probe.finderCalls == 0 && model.errorMessage == nil,
                    "an older row cannot target a replacement scan with identical file observations")
        await session.prepareToQuit()
        print("PASS replacement run/report IDs and old-generation progress refusal")
    }

    static func cancellation() async throws {
        let probe = AnalysisBoundaryProbe()
        let session = owner(probe)
        let model = session.storageAnalysis
        model.start()
        await probe.waitForScan()
        model.cancel()
        await probe.waitForCancellation()
        try require(model.isRunning && model.isCancelling && !model.canAnalyze, "cancel waits for actual scan acknowledgement")
        // A completed worker value may already be crossing the actor boundary when the user cancels.
        probe.finishScan(.success(report()))
        await model.waitForAnalysis()
        try require(model.report?.partial == true && model.report?.cancelled == true && model.report?.fileCount == 1, "partial typed report preserves inspected results")
        try require(session.activity.records.first?.outcome == .cancelled, "cancelled never becomes clean analysis success")
        try require(model.canAnalyze && !model.isCancelling, "admission released only after service returns")
        await session.prepareToQuit()
        print("PASS suspended cancellation acknowledgement and truthful partial report")
    }

    static func closingScan() async throws {
        let probe = AnalysisBoundaryProbe()
        let session = owner(probe)
        let model = session.storageAnalysis
        model.start()
        await probe.waitForScan()
        var finished = false
        let quit = Task { await session.prepareToQuit(); finished = true }
        await probe.waitForCancellation()
        try require(model.isClosing && model.isRunning && !finished, "app quit awaits suspended analysis")
        model.start()
        model.acceptFolders(.success([URL(fileURLWithPath: "/fixture-only/quit-replacement", isDirectory: true)]))
        model.reveal(file(), from: model.reportRunID)
        try require(probe.scanStarts == 1 && probe.revealStarts == 0 && model.roots == [root], "closing start/folder/reveal admission refused")
        probe.finishScan(.success(report(cancelled: true)))
        await quit.value
        try require(finished && !model.isRunning && session.activity.records.first?.outcome == .cancelled, "final result retained before quit history flush")
        await probe.sendProgress(StorageAnalysisProgress(phase: "FAKE late quit", path: "FAKE old", examinedEntries: 8, uniqueFiles: 8, bytes: 888, hashedFiles: 0))
        try require(probe.progressDecisions.last == false, "closed owner refuses late progress")
        print("PASS actual AppSession quit awaits scan, closes admission, then retains result/history")
    }

    static func closingBeforeRegistration() async throws {
        let probe = AnalysisBoundaryProbe()
        let session = owner(probe)
        session.storageAnalysis.start()
        session.storageAnalysis.beginClosing()
        await session.prepareToQuit()
        try require(probe.scanStarts == 0 && !session.storageAnalysis.isRunning && session.storageAnalysis.report == nil, "stop before queued registration does not suspend or execute service")
        try require(session.activity.records.count == 1 && session.activity.records.first?.outcome == .cancelled, "prestart cancellation same history key settled without full report")
        let fixture = StorageAnalysisFixture()
        let model = StorageAnalysisModel(isFixture: true, boundary: fixture.boundary)
        model.acceptFolders(.success([root]))
        model.start()
        await model.stop()
        try require(fixture.starts == 0 && !fixture.isSuspended, "UI fake also refuses cancelled pre-registration")
        print("PASS closing before scan/fixture continuation registration, zero service deliveries")
    }

    static func revealSuccess() async throws {
        let probe = AnalysisBoundaryProbe()
        let session = await completedOwner(probe)
        let model = session.storageAnalysis
        model.reveal(file(bytes: 513), from: model.reportRunID)
        try require(!model.isRevealing && probe.revealStarts == 0 && probe.finderCalls == 0,
                    "a reused inode and path with a different file observation cannot reach validation")
        model.reveal(file(), from: model.reportRunID)
        await probe.waitForReveal()
        model.reveal(file(), from: model.reportRunID)
        model.start()
        model.acceptFolders(.success([URL(fileURLWithPath: "/fixture-only/other", isDirectory: true)]))
        try require(model.isRevealing && probe.revealStarts == 1 && probe.scanStarts == 1 && model.roots == [root], "owned Finder validation excludes competing reveal/start/folder replacement")
        probe.finishReveal(.success(file().url))
        await model.waitForReveal()
        try require(probe.finderCalls == 1 && !model.isRevealing && model.errorMessage == nil, "validated current file exactly one simulated Finder action")
        let foreign = file(inode: 99)
        model.reveal(foreign, from: model.reportRunID)
        try require(!model.isRevealing && probe.revealStarts == 1, "unretained file identity never reaches validation")
        await session.prepareToQuit()
        print("PASS current retained file validation, exactly-once fake Finder and identity/busy refusal")
    }

    static func revealFailures() async throws {
        for mode in 0..<3 {
            let probe = AnalysisBoundaryProbe()
            let session = await completedOwner(probe)
            let model = session.storageAnalysis
            probe.finderAvailable = mode != 2
            model.reveal(file(), from: model.reportRunID)
            await probe.waitForReveal()
            if mode == 0 { probe.finishReveal(.failure(StorageAnalysisFailure.sourceChanged)) }
            else if mode == 1 { probe.finishReveal(.success(URL(fileURLWithPath: "/fixture-only/wrong-file", isDirectory: false))) }
            else { probe.finishReveal(.success(file().url)) }
            await model.waitForReveal()
            try require(probe.finderCalls == (mode == 2 ? 1 : 0), "changed/substituted file never reaches Finder")
            try require(model.errorMessage != nil, "changed, unavailable or mismatched validated URL visible on owner")
            try require(model.report?.totalBytes == 512 && model.reportRunID == model.currentRunID, "Finder refusal never relabels scan result")
            await session.prepareToQuit()
        }
        print("PASS changed validation, mismatched URL, unavailable Finder; report outcome preserved")
    }

    static func closingReveal() async throws {
        let probe = AnalysisBoundaryProbe()
        let session = await completedOwner(probe)
        let model = session.storageAnalysis
        model.reveal(file(), from: model.reportRunID)
        await probe.waitForReveal()
        var finished = false
        let quit = Task { await session.prepareToQuit(); finished = true }
        await probe.waitForCancellation(reveal: true)
        try require(!finished && model.isClosing && model.isRevealing, "quit awaits pending file identity validation")
        probe.finishReveal(.success(file().url))
        await quit.value
        try require(finished && probe.finderCalls == 0 && !model.isRevealing, "cancelled/late validation cannot open Finder during quit")
        let secondProbe = AnalysisBoundaryProbe()
        let second = await completedOwner(secondProbe)
        second.storageAnalysis.reveal(file(), from: second.storageAnalysis.reportRunID)
        second.storageAnalysis.beginClosing()
        await second.prepareToQuit()
        try require(secondProbe.revealStarts == 0 && secondProbe.finderCalls == 0, "quit before reveal registration does not execute boundary")
        print("PASS actual owner quit awaits reveal, late completion refusal, pre-registration zero delivery")
    }

    static func unavailableBoundary() async throws {
        let model = StorageAnalysisModel(isFixture: true)
        model.acceptFolders(.success([root]))
        model.start()
        model.reveal(file(), from: model.reportRunID)
        try require(!model.canAnalyze && model.currentRunID == nil && !model.isRunning && !model.isRevealing, "ordinary fixtures cannot reach real analysis/Finder boundary")
        await model.stop()
        print("PASS non-analysis fixture boundary closed without I/O")
    }

    static func failedScan() async throws {
        let probe = AnalysisBoundaryProbe()
        let session = owner(probe)
        let model = session.storageAnalysis
        var observed: [ActivityRecord] = []
        model.activityObserver = { [weak history = session.activity] record in
            observed.append(record)
            history?.observe(record)
        }
        model.start()
        await probe.waitForScan()
        let token = model.currentRunID
        probe.finishScan(.failure(StorageAnalysisFailure.sourceChanged))
        await model.waitForAnalysis()
        try require(model.report == nil && model.reportRunID == nil && model.errorMessage != nil, "service failure never becomes complete/empty report")
        try require(observed.count == 2 && observed.allSatisfy { $0.key.runID == token } && observed.last?.outcome == .failed,
                    "failed completion uses same requested UUID once")
        try require(model.canAnalyze && !model.isRunning && session.activity.records.count == 1, "failed scan releases admission but keeps history outcome")
        await session.prepareToQuit()
        print("PASS typed service failure, no manufactured empty/complete report, same UUID exactly once")
    }
}

@main
enum AnalysisCheckEntry {
    @MainActor static func main() async throws {
        try await StorageAnalysisChecks.navigationAndCallbacks()
        try await StorageAnalysisChecks.replacedRunProgress()
        try await StorageAnalysisChecks.cancellation()
        try await StorageAnalysisChecks.closingScan()
        try await StorageAnalysisChecks.closingBeforeRegistration()
        try await StorageAnalysisChecks.revealSuccess()
        try await StorageAnalysisChecks.revealFailures()
        try await StorageAnalysisChecks.closingReveal()
        try await StorageAnalysisChecks.unavailableBoundary()
        try await StorageAnalysisChecks.failedScan()
        print("PASS 10 focused actual-owner/model no-I/O groups; no scan, Finder, helper, panel or feature-store I/O")
    }
}
