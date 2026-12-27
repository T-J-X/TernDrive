import Foundation
import Testing
@testable import TernDrive
@testable import TransferKit

/// The real owner receives only in-memory observations. Every boundary is injected.
@MainActor
struct StorageAnalysisModelChecks {
    @MainActor
    private final class Probe {
        typealias Progress = @Sendable (StorageAnalysisProgress) -> Void
        let root = URL(fileURLWithPath: "/fixture-only/analysis", isDirectory: true)
        weak var owner: StorageAnalysisModel?
        var events: [StorageAnalysisEvent] = []
        var callbacks: [Progress] = []
        var validations: [StorageFile] = []
        var opened: [URL] = []
        var cancelOnRequest = false
        var beforeDelivery: (@MainActor (Probe, StorageAnalysisModel) async throws -> Void)?
        var validate: @MainActor (StorageAnalysisModel, StorageFile) -> URL = { _, file in file.url }
        private var progressReply: CheckedContinuation<Bool, Never>?

        func file(changed: Int = 7) -> StorageFile {
            let fingerprint = StorageFingerprint(node: .init(device: 3, inode: 11), size: 512,
                modifiedSeconds: 1, modifiedNanoseconds: 2, changedSeconds: 3, changedNanoseconds: changed, kind: 0o100000)
            return StorageFile(url: URL(fileURLWithPath: "/fixture-only/analysis/Café", isDirectory: false),
                bytes: 512, allocatedBytes: 4096, fingerprint: fingerprint, rootURL: root,
                rootNode: .init(device: 3, inode: 5), filesystem: .init(first: 3, second: 1, type: "apfs"))
        }

        func makeModel() -> StorageAnalysisModel {
            let boundary = StorageAnalysisBoundary(
                analyze: { [self] options, progress in try await scan(options, progress: progress) },
                validatedURL: { [self] file in try await validateReply(file) },
                openFinder: { [self] url in opened.append(url); return true })
            let model = StorageAnalysisModel(isFixture: true, boundary: boundary, fixtureProgressHandled: { [self] accepted in
                let reply = progressReply
                progressReply = nil
                reply?.resume(returning: accepted)
            }, activityObserver: { [self] event in
                events.append(event)
                if case .requested = event, cancelOnRequest { owner?.cancel() }
            })
            owner = model
            model.acceptFolders(.success([root]))
            return model
        }

        private func scan(_ options: StorageAnalysisOptions, progress: @escaping Progress) async throws -> StorageAnalysisReport {
            let model = try #require(owner)
            callbacks.append(progress)
            let result = StorageAnalysisReport(roots: options.roots, totalBytes: 512, allocatedBytes: 4096,
                fileCount: 1, examinedEntries: 2, skippedSymbolicLinks: 0, skippedHardLinks: 0, overlappingRoots: 0,
                largestFiles: [file()], largestFolders: [], duplicateGroups: [], omittedDuplicateGroups: 0, issues: [],
                issueCount: 0, cancelled: false, reachedEntryLimit: false,
                duplicateCheckRequested: options.findDuplicates, duplicatePathLimitReached: false)
            try await beforeDelivery?(self, model)
            return result
        }

        private func validateReply(_ file: StorageFile) throws -> URL {
            let model = try #require(owner)
            validations.append(file)
            return validate(model, file)
        }

        // The owner acknowledges accepted and rejected callbacks on the main actor.
        func send(_ entries: Int, via callback: Progress) async -> Bool {
            await withCheckedContinuation { reply in
                progressReply = reply
                callback(.init(phase: "Inspecting", path: "", examinedEntries: entries,
                               uniqueFiles: 1, bytes: 512, hashedFiles: 0))
            }
        }

        func finish(_ model: StorageAnalysisModel) async throws -> (UUID, StorageAnalysisReport) {
            let start = events.count
            model.start()
            let id = try #require(model.currentRunID)
            await model.waitForAnalysis()
            try #require(events.count == start + 2)
            guard case .requested(let requested) = events[start],
                  case .finished(let finished, let report) = events[start + 1] else {
                throw UnexpectedEvent()
            }
            #expect(requested == id && finished == id && model.reportRunID == id)
            #expect(!model.isRunning && !model.isCancelling)
            #expect(model.report?.cancelled == report.cancelled)
            return (id, report)
        }
    }

    private struct UnexpectedEvent: Error {}

    @Test func cancellationBeforeDeliveryRetainsEvidenceAndUpdatesTheObserver() async throws {
        let probe = Probe(), model = probe.makeModel()
        probe.beforeDelivery = { _, owner in
            owner.cancel()
            #expect(owner.isRunning && owner.isCancelling && !owner.canAnalyze)
            owner.start()
        }
        let (_, observed) = try await probe.finish(model)
        #expect(observed.cancelled && observed.partial && observed.largestFiles == [probe.file()])
        #expect(observed.duplicateReview.status == .incomplete && observed.duplicateReview.confirmedGroups == nil)
        #expect(model.report?.totalBytes == 512 && model.canAnalyze && probe.callbacks.count == 1)
    }

    @Test func disabledDuplicateCheckStaysBoundToTheOriginalRun() async throws {
        let probe = Probe(), model = probe.makeModel()
        model.findDuplicates = false
        probe.beforeDelivery = { _, owner in owner.findDuplicates = true }
        let (first, disabled) = try await probe.finish(model)
        #expect(disabled.duplicateReview.status == .notRequested && disabled.duplicateReview.confirmedGroups == nil)
        #expect(model.report?.duplicateCheckRequested == false)
        let (second, enabled) = try await probe.finish(model)
        #expect(second != first && enabled.duplicateReview.status == .complete && enabled.duplicateReview.confirmedGroups == 0)
    }

    @Test func delayedProgressCannotRewindOrCrossRuns() async throws {
        let probe = Probe(), model = probe.makeModel()
        probe.beforeDelivery = { probe, owner in
            let current = try #require(probe.callbacks.last)
            if probe.callbacks.count == 2 {
                let accepted = await probe.send(9, via: probe.callbacks[0])
                #expect(!accepted && owner.progress == nil)
            }
            let fresh = await probe.send(2, via: current)
            let delayed = await probe.send(1, via: current)
            #expect(fresh && !delayed && owner.progress?.examinedEntries == 2)
        }
        _ = try await probe.finish(model)
        let completed = try #require(probe.callbacks.first)
        let late = await probe.send(9, via: completed)
        #expect(!late && model.progress?.examinedEntries == 2)
        _ = try await probe.finish(model)
    }

    @Test func onlyTheCurrentRunAndExactFileCanReachValidation() async throws {
        let probe = Probe(), model = probe.makeModel()
        let (old, _) = try await probe.finish(model)
        let (current, _) = try await probe.finish(model)
        model.reveal(probe.file(), from: old)
        await model.waitForReveal()
        #expect(model.errorMessage == nil && probe.validations.isEmpty && probe.opened.isEmpty)
        model.reveal(probe.file(changed: 8), from: current)
        await model.waitForReveal()
        #expect(model.errorMessage != nil && probe.validations.isEmpty && probe.opened.isEmpty)
        model.reveal(probe.file(), from: current)
        model.reveal(probe.file(), from: current)
        await model.waitForReveal()
        #expect(probe.validations == [probe.file()] && probe.opened == [probe.file().url])
    }

    @Test func substitutedPathAndClosingDuringValidationBothRefuseDelivery() async throws {
        let probe = Probe(), model = probe.makeModel()
        let (run, _) = try await probe.finish(model)
        probe.validate = { _, _ in URL(fileURLWithPath: "/fixture-only/analysis/Cafe\u{301}", isDirectory: false) }
        model.reveal(probe.file(), from: run)
        await model.waitForReveal()
        #expect(model.errorMessage != nil && probe.opened.isEmpty)
        probe.validate = { owner, file in owner.beginClosing(); return file.url }
        model.reveal(probe.file(), from: run)
        await model.waitForReveal()
        #expect(model.isClosing && !model.isRevealing && !model.canReveal)
        #expect(probe.validations.count == 2 && probe.opened.isEmpty && probe.events.count == 2)
    }

    @Test func synchronousCancellationAndScanErrorsSettleExactlyOnce() async throws {
        for cancel in [true, false] {
            let probe = Probe(), model = probe.makeModel()
            probe.cancelOnRequest = cancel
            probe.beforeDelivery = { _, _ in throw StorageAnalysisFailure.sourceChanged }
            model.start()
            await model.waitForAnalysis()
            try #require(probe.events.count == 2)
            guard case .requested(let requested) = probe.events[0],
                  case .failed(let failed, let error) = probe.events[1] else { throw UnexpectedEvent() }
            #expect(requested == failed && failed == model.currentRunID)
            #expect(model.report == nil && model.reportRunID == nil && model.errorMessage != nil && model.canAnalyze)
            #expect(probe.callbacks.count == (cancel ? 0 : 1))
            if cancel { #expect(error is CancellationError) }
            else { #expect(error as? StorageAnalysisFailure == .sourceChanged) }
        }
    }
}
