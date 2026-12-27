import Foundation
import Testing
import TransferKit
@testable import TernDrive

/// A single admitted storage callback can be held while other callers enter.
@MainActor private final class JobPause {
    private var blocked: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?

    func hold() async {
        await withCheckedContinuation { continuation in
            blocked = continuation
            observer?.resume()
            observer = nil
        }
    }

    func waitUntilHeld() async {
        if blocked == nil { await withCheckedContinuation { observer = $0 } }
    }

    func release() { blocked?.resume(); blocked = nil }
}

@MainActor private final class MemoryJobs {
    enum Outcome { case success, refused, listChanged, uncertainVisible, uncertainMissing, uncertainConflict }
    enum Fault: Error { case unavailable }

    var stored: [BackupJob] = []
    var reads = 0
    var submissions: [[BackupJob]] = []
    var unavailable = false
    var outcome = Outcome.success
    var pauseRead: JobPause?
    var pauseWrite: JobPause?

    func makeState() -> BackupJobState {
        BackupJobState(load: {
            self.reads += 1
            if let pause = self.pauseRead { self.pauseRead = nil; await pause.hold() }
            if self.unavailable { throw Fault.unavailable }
            return self.stored
        }, save: { jobs in
            self.submissions.append(jobs)
            if let pause = self.pauseWrite { self.pauseWrite = nil; await pause.hold() }
            switch self.outcome {
            case .success: self.stored = jobs
            case .refused: throw Fault.unavailable
            case .listChanged: throw TransferFailure.identityChanged
            case .uncertainVisible:
                self.stored = jobs
                throw BackupJobStoreError.publicationUncertain
            case .uncertainMissing: throw BackupJobStoreError.publicationUncertain
            case .uncertainConflict:
                self.stored = jobs
                self.stored[jobs.count - 1].name = "Different job"
                throw BackupJobStoreError.publicationUncertain
            }
        })
    }
}

/// All paths are inert values. No picker, filesystem, worker or helper is opened.
@MainActor struct BackupJobStateChecks {
    private let first = URL(filePath: "/fixture-only/first", directoryHint: .isDirectory)
    private let second = URL(filePath: "/fixture-only/second", directoryHint: .isDirectory)

    @Test func startupBackupsAndRulesAwaitTheSameRead() async {
        let store = MemoryJobs(), pause = JobPause()
        store.stored = [BackupJob(name: "Prior", sources: [first])]
        store.pauseRead = pause
        let state = store.makeState()
        state.acceptSources([second])
        await state.save()
        let startup = Task { await state.load() }
        await pause.waitUntilHeld()
        let backups = Task { await state.load(); return state.jobs }
        let rules = Task { await state.load(); return state.jobs }
        await Task.yield()
        #expect(state.isLoading && !state.canSave && !state.ready)
        await state.save()
        #expect(store.submissions.isEmpty)
        startup.cancel()
        pause.release()
        await startup.value
        let shown = await backups.value
        let available = await rules.value
        #expect(shown == store.stored && available == store.stored && store.reads == 1)
        #expect(state.selectedJobID == store.stored.first?.id)
        #expect(state.canSave && state.draftSources == [second])
    }

    @Test func failedReadCannotOverwriteSavedJobsAndRetryPreservesDraft() async {
        let store = MemoryJobs()
        let prior = BackupJob(name: "Earlier", sources: [first])
        store.stored = [prior]
        store.unavailable = true
        let state = store.makeState()
        state.newJobName = "  Next  "
        state.acceptSources([second])
        await state.load()
        await state.save()
        #expect(state.notice == .loadFailed && state.canRetryLoad && !state.canSave)
        #expect(store.submissions.isEmpty && store.stored == [prior])
        store.unavailable = false
        await state.load()
        #expect(state.notice == nil && state.canSave)
        await state.save()
        #expect(store.reads == 2 && store.submissions.count == 1)
        #expect(state.jobs.first == prior && state.jobs.last?.name == "Next")
        #expect(state.draftSources.isEmpty && state.newJobName.isEmpty)
    }

    @Test(arguments: [false, true])
    func overlappingSaveAndLaterPickerOrNameEdit(_ delayedPicker: Bool) async {
        let store = MemoryJobs(), pause = JobPause()
        store.pauseWrite = pause
        let state = store.makeState()
        await state.load()
        state.acceptSources([first])
        state.newJobName = "Original"
        let saving = Task { await state.save() }
        await pause.waitUntilHeld()
        #expect(state.isSaving && !state.ready && !state.canSave)
        if delayedPicker { state.acceptSources([second]) } else { state.newJobName = "Later" }
        await state.save()
        #expect(store.submissions.count == 1)
        pause.release()
        await saving.value
        #expect(state.jobs.count == 1 && state.jobs.first?.name == "Original" && state.jobs.first?.sources == [first])
        #expect(state.draftSources == (delayedPicker ? [second] : [first]))
        #expect(state.newJobName == (delayedPicker ? "Original" : "Later"))
        #expect(state.canSave)
    }

    @Test func refusedSaveLeavesOriginalAndDraftReadyForExplicitRetry() async {
        let store = MemoryJobs()
        store.outcome = .refused
        let state = store.makeState()
        await state.load()
        state.acceptSources([first])
        await state.save()
        #expect(state.jobs.isEmpty && state.canSave && state.notice == .saveFailed)
        store.outcome = .success
        await state.save()
        #expect(store.submissions.count == 2 && state.jobs.count == 1 && state.notice == nil)
    }

    @Test func changedListRequiresReloadBeforeSavingOrBindingAnyJobToARule() async {
        let store = MemoryJobs(), state = store.makeState()
        let original = BackupJob(name: "Original", sources: [first])
        let other = BackupJob(name: "New in another window", sources: [second])
        store.stored = [original]
        #expect(state.permitsRule(jobID: nil))
        #expect(!state.permitsRule(jobID: original.id))
        await state.load()
        #expect(state.permitsRule(jobID: original.id))
        #expect(!state.permitsRule(jobID: other.id))
        state.acceptSources([second])
        state.newJobName = "Draft"
        store.stored = [other]
        store.outcome = .listChanged
        await state.save()
        #expect(state.canRetryLoad && !state.ready && state.notice == .listChanged)
        #expect(!state.permitsRule(jobID: original.id) && state.permitsRule(jobID: nil))
        #expect(state.newJobName == "Draft" && state.draftSources == [second])
        await state.save()
        #expect(store.submissions.count == 1)
        await state.load()
        #expect(state.jobs == [other] && !state.permitsRule(jobID: original.id))
        #expect(state.selectedJobID == nil)
        #expect(state.permitsRule(jobID: other.id) && state.canSave)
        store.outcome = .success
        await state.save()
        #expect(store.stored.count == 2 && store.stored.first == other && store.stored.last?.name == "Draft")
        state.beginClosing()
        #expect(!state.permitsRule(jobID: other.id))
    }

    @Test func reorderingTheListPreservesSelectionAndNeverSelectsAnotherJob() async {
        let store = MemoryJobs(), state = store.makeState()
        let left = BackupJob(name: "First", sources: [first])
        let right = BackupJob(name: "Second", sources: [second])
        store.stored = [left, right]
        await state.load()
        #expect(state.selectedJobID == left.id)
        store.stored = [right, BackupJob(id: left.id, name: "Renamed", sources: left.sources)]
        store.outcome = .listChanged
        state.acceptSources([second])
        await state.save()
        await state.load()
        #expect(state.jobs == store.stored && state.selectedJobID == left.id)
        #expect(state.permitsRule(jobID: left.id))
        state.selectedJobID = nil
        await state.save()
        await state.load()
        #expect(state.selectedJobID == nil)
    }

    @Test func aKnownJobIDCannotChangeSourceBytesOrOrderDuringReload() async {
        let composed = URL(filePath: "/fixture-only/Café", directoryHint: .isDirectory)
        let decomposed = URL(filePath: "/fixture-only/Cafe\u{301}", directoryHint: .isDirectory)
        for substitution in [[second, composed], [first, decomposed], [composed, first]] {
            let store = MemoryJobs(), state = store.makeState()
            let original = BackupJob(name: "Recorded", sources: [first, composed])
            store.stored = [original]
            await state.load()
            store.stored = [BackupJob(id: original.id, name: original.name, sources: substitution)]
            store.outcome = .listChanged
            state.acceptSources([second])
            await state.save()
            await state.load()
            #expect(!state.ready && state.canRetryLoad && !state.permitsRule(jobID: original.id))
            #expect(state.draftSources == [second] && state.jobs == [original])
            store.stored = [original]
            await state.load()
            #expect(state.ready && state.permitsRule(jobID: original.id))
        }
    }

    @Test func tooManyFoldersPreserveTheDraftAndDoNotReachPersistence() async {
        let store = MemoryJobs(), state = store.makeState()
        let original = BackupJob(name: "Saved", sources: [first])
        store.stored = [original]
        await state.load()
        let sources = (0...BackupJobList.maximumSources).map {
            URL(filePath: "/fixture-only/source-\($0)", directoryHint: .isDirectory)
        }
        state.acceptSources(sources)
        await state.save()
        #expect(state.notice == .invalidJob && state.draftSources.count == sources.count)
        #expect(store.submissions.isEmpty && state.jobs == [original])
        state.acceptSources([second])
        await state.save()
        #expect(store.stored.count == 2 && store.stored.first == original && state.notice == nil)
    }

    @Test func uncertainPublicationChecksTheOriginalIDBeforeAnotherWrite() async {
        let store = MemoryJobs(), pause = JobPause()
        let state = store.makeState()
        await state.load()
        state.acceptSources([first])
        store.outcome = .uncertainVisible
        store.pauseRead = pause
        let saving = Task { await state.save() }
        await pause.waitUntilHeld()
        #expect(!state.canSave && !state.ready && state.isSaving && state.isLoading)
        await state.save()
        pause.release()
        await saving.value
        await state.save()
        #expect(state.notice == .visibleAfterUncertainSave && state.ready)
        #expect(store.reads == 2 && store.submissions.count == 1 && store.stored.count == 1)
        #expect(state.jobs == store.stored && state.selectedJobID == store.stored.first?.id)
        #expect(state.draftSources.isEmpty && !state.canSave)
    }

    @Test(arguments: [false, true])
    func failedOrContradictoryReadbackOnlyAllowsReload(_ conflicting: Bool) async throws {
        let store = MemoryJobs()
        let state = store.makeState()
        await state.load()
        state.acceptSources([first])
        store.outcome = conflicting ? .uncertainConflict : .uncertainVisible
        store.unavailable = !conflicting
        await state.save()
        let original = try #require(store.submissions.first)
        #expect(state.canRetryLoad && !state.canSave && state.notice == .needsVerification)
        #expect(state.draftSources == [first] && state.jobs.isEmpty)
        await state.save()
        #expect(store.submissions.count == 1)
        state.acceptSources([second])
        store.unavailable = false
        store.stored = original
        await state.load()
        #expect(state.ready && state.jobs == original && state.draftSources == [second])
        #expect(store.submissions.count == 1 && state.notice == .visibleAfterUncertainSave)
    }

    @Test func missingAfterUncertainPublicationDoesNotRetryAutomatically() async {
        let store = MemoryJobs()
        let state = store.makeState()
        await state.load()
        state.acceptSources([second])
        let other = BackupJob(name: "Another job", sources: [first])
        store.stored = [other]
        store.outcome = .uncertainMissing
        await state.save()
        #expect(store.submissions.count == 1 && state.notice == .absentAfterUncertainSave)
        #expect(state.canSave && state.jobs == [other] && state.draftSources == [second])
        store.outcome = .success
        await state.save()
        #expect(store.submissions.count == 2 && store.stored.count == 2 && store.stored.first == other)
    }

    @Test(arguments: [false, true])
    func closingWaitsForTheAdmittedReadOrSave(_ writing: Bool) async {
        let store = MemoryJobs(), pause = JobPause()
        let state = store.makeState()
        if writing {
            await state.load()
            store.pauseWrite = pause
        } else { store.pauseRead = pause }
        state.acceptSources([first])
        let admitted = Task {
            if writing { await state.save() } else { await state.load() }
        }
        await pause.waitUntilHeld()
        state.beginClosing()
        let closing = Task { await state.stop(); return !state.isLoading && !state.isSaving }
        await Task.yield()
        state.acceptSources([second])
        await state.save()
        #expect(state.isClosing && !state.ready && !state.canSave && state.draftSources == [first])
        pause.release()
        await admitted.value
        let drained = await closing.value
        await state.load()
        #expect(drained && store.reads == 1 && store.submissions.count == (writing ? 1 : 0))
        #expect(state.jobs.isEmpty)
    }
}
