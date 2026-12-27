import Foundation
import Observation
import TransferKit

/// App startup, Backups and Drive Rules share one reader. A save owns the
/// same slot until any uncertain publication has been read back.
@MainActor @Observable
final class BackupJobState {
    enum Notice: Equatable {
        case loadFailed, listChanged, sourceConflict, saveFailed, invalidJob, needsVerification
        case visibleAfterUncertainSave, absentAfterUncertainSave
    }

    private struct Submission {
        let job: BackupJob
        let revision: UUID
        let previousSelection: UUID?
    }

    private(set) var jobs: [BackupJob] = []
    private(set) var draftSources: [URL] = []
    var newJobName = "" {
        didSet { if !newJobName.utf8.elementsEqual(oldValue.utf8) { revision = UUID() } }
    }
    var selectedJobID: UUID?
    private(set) var notice: Notice?
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var isClosing = false
    private(set) var hasLoaded = false
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var pending: Submission?
    @ObservationIgnored private var loadedOnce = false
    // A rule stores only a job UUID. Keep its observed source order and URL
    // bytes stable across retries, including disappearance and reappearance.
    @ObservationIgnored private var knownSources: [UUID: [URL]] = [:]
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private let read: @MainActor @Sendable () async throws -> [BackupJob]
    @ObservationIgnored private let write: @MainActor @Sendable ([BackupJob]) async throws -> Void

    init(load: @escaping @MainActor @Sendable () async throws -> [BackupJob],
         save: @escaping @MainActor @Sendable ([BackupJob]) async throws -> Void) {
        read = load
        write = save
    }

    /// Fixture sessions have a known empty list and no production storage callbacks.
    static func emptyFixture() -> BackupJobState {
        let fixture = BackupJobState(load: { [] }, save: { _ in })
        fixture.hasLoaded = true
        return fixture
    }

    var ready: Bool { hasLoaded && !isLoading && !isSaving && !isClosing }
    var canSave: Bool { ready && !draftSources.isEmpty }
    var canRetryLoad: Bool { !hasLoaded && !isLoading && !isSaving && !isClosing && notice != nil }

    /// Rules that do not request a backup need no access to the saved list.
    func permitsRule(jobID: UUID?) -> Bool {
        guard let jobID else { return true }
        return ready && jobs.contains(where: { $0.id == jobID })
    }

    func acceptSources(_ sources: [URL]) {
        guard !isClosing, !sources.isEmpty else { return }
        draftSources = Array(Set(sources)).sorted { $0.path < $1.path }
        // A picker can deliver its result after an earlier save has started.
        revision = UUID()
    }

    func load() async {
        if let operation { await operation.value; return }
        guard !isClosing, !hasLoaded else { return }
        isLoading = true
        let task = Task {
            await readCurrent()
            isLoading = false
            operation = nil
        }
        operation = task
        await task.value
    }

    func save() async {
        guard canSave else { return }
        let name = newJobName.trimmingCharacters(in: .whitespacesAndNewlines)
        let job = BackupJob(name: name.isEmpty ? "Folder backup" : String(name.prefix(80)), sources: draftSources)
        let submission = Submission(job: job, revision: revision, previousSelection: selectedJobID)
        let updated = jobs + [job]
        isSaving = true
        notice = nil
        let task = Task {
            defer { isSaving = false; operation = nil }
            do {
                try BackupJobList.validate(updated)
                try await write(updated)
                guard !isClosing else { return }
                jobs = updated
                knownSources[job.id] = job.sources
                acknowledge(submission)
            } catch BackupJobStoreError.publicationUncertain {
                // The rename succeeded. Never repeat the write based on a failed directory sync.
                hasLoaded = false
                pending = submission
                guard !isClosing else { return }
                isLoading = true
                await readCurrent()
                isLoading = false
            } catch TransferFailure.identityChanged {
                // The previous list changed before publication. Require an
                // explicit reread so a retry includes the other writer's jobs.
                hasLoaded = false
                notice = .listChanged
            } catch BackupFailure.invalidJob {
                notice = .invalidJob
            } catch {
                notice = .saveFailed
            }
        }
        operation = task
        await task.value
    }

    private func readCurrent() async {
        do {
            let current = try await read()
            guard !isClosing else { return }
            try BackupJobList.validate(current)
            for job in current {
                guard let sources = knownSources[job.id] else { continue }
                guard job.sources.count == sources.count, zip(job.sources, sources).allSatisfy({
                    $0.0.absoluteString.utf8.elementsEqual($0.1.absoluteString.utf8)
                }) else {
                    hasLoaded = false
                    notice = .sourceConflict
                    return
                }
            }
            if let pending {
                if let saved = current.first(where: { $0.id == pending.job.id }) {
                    guard saved == pending.job else { throw BackupFailure.invalidJob }
                    acknowledge(pending)
                    notice = .visibleAfterUncertainSave
                } else {
                    notice = .absentAfterUncertainSave
                }
                self.pending = nil
            } else {
                if !loadedOnce && selectedJobID == nil { selectedJobID = current.first?.id }
                notice = nil
            }
            for job in current { knownSources[job.id] = job.sources }
            jobs = current
            if let selectedJobID, !current.contains(where: { $0.id == selectedJobID }) { self.selectedJobID = nil }
            loadedOnce = true
            hasLoaded = true
        } catch {
            hasLoaded = false
            notice = pending == nil ? .loadFailed : .needsVerification
        }
    }

    private func acknowledge(_ submission: Submission) {
        if selectedJobID == submission.previousSelection { selectedJobID = submission.job.id }
        guard revision == submission.revision else { return }
        draftSources = []
        newJobName = ""
    }

    func beginClosing() { isClosing = true }

    func stop() async {
        beginClosing()
        await operation?.value
    }
}
