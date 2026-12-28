import AppKit
import DiskDomain
import Foundation
import Observation
import TransferKit

@MainActor @Observable
final class BackupsModel: Equatable {
    let jobState: BackupJobState
    var jobs: [BackupJob] { jobState.jobs }
    private(set) var destinations: [TransferDestinationChoice] = []
    var draftSources: [URL] { jobState.draftSources }
    private(set) var progress: BackupProgress?
    private(set) var receipt: BackupReceipt?
    private(set) var isRunning = false
    private(set) var isCancelling = false
    private var active: TransferSelection?
    private var activeDestinationRevoked = false
    var isSaving: Bool { jobState.isSaving }
    var activeMount: MountIdentity? { active?.choice.mount }
    var activePhysicalDisk: DiskIdentity? { active?.choice.physicalDisk }
    private(set) var errorMessage: String?
    let backupHistory: BackupHistoryModel
    var selectedJobID: UUID? {
        get { jobState.selectedJobID }
        set { jobState.selectedJobID = newValue }
    }
    private var selected: TransferSelection?
    var selectedDestinationID: UUID? {
        get { selected?.choice.id }
        set { selected = selection(for: newValue) }
    }
    var newJobName: String {
        get { jobState.newJobName }
        set { jobState.newJobName = newValue }
    }
    private(set) var isChoosingSources = false
    var blockedVolumes: Set<DiskIdentity> = []
    var blockedPhysicalDisks: Set<DiskIdentity> = []
    var diskOperationBlocksCopy = false
    @ObservationIgnored var existingMountBlocksCopy: @MainActor () -> Bool = { false }
    @ObservationIgnored var otherTransferBlocksBackup: @MainActor () -> Bool = { false }
    @ObservationIgnored var resolveBackupVolumeIdentity: @MainActor (TransferDestinationChoice) async throws -> BackupVolumeIdentity? = { _ in nil }
    @ObservationIgnored var validateFreshNTFSDestination: @MainActor (TransferDestinationChoice) async throws -> Void = { _ in
        throw TransferFailure.identityChanged
    }
    @ObservationIgnored var validateExistingNTFSDestination: @MainActor (TransferDestinationChoice) async throws -> Void = { _ in
        throw TransferFailure.identityChanged
    }
    @ObservationIgnored private let coordinator: TransferCoordinator
    @ObservationIgnored var activityObserver: @MainActor (ActivityRecord) -> Void = { _ in }
    @ObservationIgnored private let backupCoordinator: BackupCoordinator
    @ObservationIgnored private var task: Task<Void, Never>?
    private var completedDestination: (selection: TransferSelection, captured: TransferDestination)?
    @ObservationIgnored private var activeRunID: UUID?
    @ObservationIgnored private var acceptingJobs = true
    @ObservationIgnored private let isFixture: Bool
    @ObservationIgnored private let fixtureResult: (@MainActor @Sendable (UUID, UUID, @escaping @Sendable (BackupProgress) -> Void) async throws -> BackupReceipt)?
    @ObservationIgnored private let fixtureProgressHandled: (@MainActor @Sendable (Bool) -> Void)?

    init(coordinator: TransferCoordinator, backupCoordinator: BackupCoordinator, isFixture: Bool = false,
         fixtureName: String? = nil, history: BackupHistoryModel? = nil,
         fixtureResult: (@MainActor @Sendable (UUID, UUID, @escaping @Sendable (BackupProgress) -> Void) async throws -> BackupReceipt)? = nil,
         fixtureProgressHandled: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        self.coordinator = coordinator
        self.backupCoordinator = backupCoordinator
        self.isFixture = isFixture
        jobState = isFixture ? .emptyFixture() : BackupJobState(
            load: { try await backupCoordinator.loadJobs() },
            save: { try await backupCoordinator.saveJobs($0) })
        let admittedFixture = isFixture && fixtureName.map { BackupHistoryModel.fixtureNames.contains($0) } == true
        backupHistory = admittedFixture ? history ?? BackupHistoryModel(isFixture: true) : BackupHistoryModel(isFixture: isFixture)
        self.fixtureResult = admittedFixture ? fixtureResult : nil
        self.fixtureProgressHandled = admittedFixture ? fixtureProgressHandled : nil
    }
    nonisolated static func == (lhs: BackupsModel, rhs: BackupsModel) -> Bool { lhs === rhs }

    private func selection(for id: UUID?) -> TransferSelection? {
        guard !isFixture || fixtureResult != nil else { return nil }
        return TransferSelection.resolve(id, in: destinations, simulated: isFixture,
                                         registration: coordinator.registration(for:))
    }

    private func isCurrent(_ target: TransferSelection) -> Bool {
        target.matches(selection(for: target.choice.id))
    }

    private func destinationIsCurrent(for target: TransferSelection) -> Bool {
        !activeDestinationRevoked && target.matches(selected) && isCurrent(target)
    }

    private func permits(_ target: TransferSelection, jobID: UUID) -> Bool {
        acceptingJobs && selectedJobID == jobID && target.matches(selected) && isCurrent(target) &&
            !diskOperationBlocksCopy && !existingMountBlocksCopy() && !otherTransferBlocksBackup() &&
            !blockedVolumes.contains(target.choice.mount.disk) && !blockedPhysicalDisks.contains(target.choice.physicalDisk)
    }

    private func requireCurrent(_ target: TransferSelection, jobID: UUID) throws {
        try Task.checkCancellation()
        guard permits(target, jobID: jobID) else { throw TransferFailure.identityChanged }
    }

    var canStart: Bool {
        guard !isRunning, !isChoosingSources, jobState.ready, let selected, let selectedJobID,
              jobs.contains(where: { $0.id == selectedJobID }) else { return false }
        return permits(selected, jobID: selectedJobID)
    }

    func load() async { await jobState.load() }

    var canSaveJob: Bool {
        acceptingJobs && !isRunning && !isChoosingSources && (!isFixture || fixtureResult != nil) && jobState.canSave
    }

    var canChooseSources: Bool { !isFixture && acceptingJobs && !isRunning && !isSaving }

    func setSourcePickerPresented(_ presented: Bool) {
        guard !presented || canChooseSources else { return }
        isChoosingSources = presented
    }

    func acceptSources(_ result: Result<[URL], any Error>) {
        // Only the injected history harness can supply synthetic sources in fixture mode.
        guard acceptingJobs, !isRunning, !isFixture || fixtureResult != nil else { return }
        switch result {
        case .success(let sources):
            jobState.acceptSources(sources)
            errorMessage = nil
        case .failure(let error): errorMessage = "The folders could not be selected: \(error.localizedDescription)"
        }
    }

    func saveJob() async {
        guard canSaveJob else { return }
        await jobState.save()
    }

    func updateDestinations(_ values: [TransferDestinationChoice]) {
        destinations = values
        if let selected, !isCurrent(selected) { self.selected = nil }
        if let active, !isCurrent(active) {
            activeDestinationRevoked = true
            cancel()
        }
        if let completedDestination, !isCurrent(completedDestination.selection) { self.completedDestination = nil }
    }

    func startBackup() { beginBackup(allowReconnection: false) }
    func reconnectBackup() { beginBackup(allowReconnection: true) }

    private func beginBackup(allowReconnection: Bool) {
        guard canStart, let target = selected, let job = jobs.first(where: { $0.id == selectedJobID }) else { return }
        let runID = UUID()
        let request = BackupHistoryRecord.request(runID: runID, jobID: job.id, isSimulation: isFixture)
        activeRunID = runID
        active = target
        activeDestinationRevoked = false
        isRunning = true
        isCancelling = false
        progress = nil
        receipt = nil
        completedDestination = nil
        errorMessage = nil
        task = Task { [weak self] in
            guard let self else { return }
            var activityResult: ActivityRecord?
            var historyResult: BackupHistoryRecord?
            let reportProgress: @Sendable (BackupProgress) -> Void = { [weak self] value in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let accepted = isRunning && !isCancelling && activeRunID == runID && value.runID == runID &&
                        permits(target, jobID: job.id)
                    if accepted { progress = value }
                    fixtureProgressHandled?(accepted)
                }
            }
            do {
                var result: BackupReceipt
                var capturedDestination: TransferDestination?
                try requireCurrent(target, jobID: job.id)
                if let fixtureResult {
                    result = try await fixtureResult(runID, job.id, reportProgress)
                } else {
                    let volumeIdentity = try await resolveBackupVolumeIdentity(target.choice)
                    try requireCurrent(target, jobID: job.id)
                    guard let choice = destinations.first(where: { $0.hasSameBinding(as: target.choice) }) else {
                        throw TransferFailure.identityChanged
                    }
                    let policy = TransferDestinationPolicy(
                        windowsCompatibleNames: [.fat32, .exfat, .ntfs].contains(choice.filesystem),
                        caseSensitiveNames: choice.filesystem == .apfsCaseSensitive || choice.filesystem == .hfsPlusCaseSensitive,
                        maximumFileBytes: choice.filesystem.maximumFileSize)
                    let destination: TransferDestination
                    if let binding = choice.freshNTFS {
                        try await validateFreshNTFSDestination(choice)
                        try requireCurrent(target, jobID: job.id)
                        destination = try await coordinator.captureFreshNTFSDestination(
                            at: URL(fileURLWithPath: choice.mount.mountPath), mount: choice.mount,
                            providerBuild: binding.providerBuild, policy: policy)
                    } else if let binding = choice.existingNTFS {
                        try await validateExistingNTFSDestination(choice)
                        try requireCurrent(target, jobID: job.id)
                        destination = try await coordinator.captureExistingNTFSDestination(
                            at: URL(fileURLWithPath: choice.mount.mountPath), mount: choice.mount,
                            providerBuild: binding.providerBuild, policy: policy)
                    } else {
                        destination = try await coordinator.captureDestination(at: URL(fileURLWithPath: choice.mount.mountPath),
                                                                              mount: choice.mount, policy: policy)
                    }
                    try requireCurrent(target, jobID: job.id)
                    guard destination.registration == target.registration else { throw TransferFailure.identityChanged }
                    result = try await backupCoordinator.run(BackupPlan(runID: runID, job: job, destination: destination,
                        volumeIdentity: volumeIdentity, allowReconnection: allowReconnection), progress: reportProgress)
                    capturedDestination = destination
                }
                guard activeRunID == runID else { return }
                guard result.runID == runID, result.jobID == job.id else { throw BackupHistoryFailure.resultBindingMismatch }
                // Preserve actual partial and cancelled totals even when the volume has gone.
                // A complete result needs the original selection through delivery.
                let current = destinationIsCurrent(for: target)
                if !current { result.invalidateDestination() }
                receipt = result
                if let capturedDestination, current, result.registration == capturedDestination.registration {
                    completedDestination = (target, capturedDestination)
                }
                activityResult = ActivityAdapters.backup(result, ownerFinished: true)
                historyResult = request.returned(result)
            } catch {
                guard activeRunID == runID else { return }
                // Withdrawal also cancels the task. Keep the original failure
                // unless cancellation was the only signal from the worker.
                let reason: any Error = TransferFailure.observed(error, destinationCurrent: destinationIsCurrent(for: target)) ?? error
                errorMessage = Self.message(reason)
                activityResult = ActivityAdapters.failed(.backup, runID: runID, error: reason)
                historyResult = request.failed(reason)
            }
            guard activeRunID == runID else { return }
            activeRunID = nil
            active = nil
            isRunning = false
            isCancelling = false
            task = nil
            if let activityResult { activityObserver(activityResult) }
            if let historyResult { backupHistory.observe(historyResult) }
        }
        activityObserver(ActivityAdapters.requested(.backup, runID: runID))
        backupHistory.observe(request)
    }

    /// An explicitly enabled drive rule may start a named job on its newly verified mount.
    /// Busy or missing jobs are refused immediately; this does not enqueue or replay work.
    @discardableResult
    func startBackup(jobID: UUID, on mount: MountIdentity) -> Bool {
        guard !isRunning, jobState.permitsRule(jobID: jobID),
              let target = selection(for: mount.mountID), target.choice.mount == mount else { return false }
        let previousJob = selectedJobID, previousDestination = selected
        selectedJobID = jobID
        selected = target
        guard canStart else {
            selectedJobID = previousJob
            selected = previousDestination
            return false
        }
        beginBackup(allowReconnection: true)
        return isRunning
    }

    func cancel() { guard isRunning else { return }; isCancelling = true; task?.cancel() }
    func cancelAndWait() async { cancel(); await task?.value }
    func waitForCompletion() async { await task?.value }
    func beginClosing() {
        guard acceptingJobs else { return }
        acceptingJobs = false
        jobState.beginClosing()
        isChoosingSources = false
        cancel()
    }
    func stop() async {
        beginClosing()
        await waitForCompletion()
        await jobState.stop()
        await backupHistory.stop()
    }

    var canShowInFinder: Bool {
        guard !isFixture, !isRunning, let receipt, let completedDestination else { return false }
        return permits(completedDestination.selection, jobID: receipt.jobID)
    }

    func showInFinder() async {
        guard !Task.isCancelled, acceptingJobs, !isFixture, !isRunning, let receipt else { return }
        do {
            guard canShowInFinder, let completedDestination else { throw TransferFailure.identityChanged }
            let url = try await backupCoordinator.validatedDirectory(for: receipt, destination: completedDestination.captured)
            guard !Task.isCancelled, self.receipt?.runID == receipt.runID, canShowInFinder else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            guard !Task.isCancelled, acceptingJobs, self.receipt?.runID == receipt.runID else { return }
            errorMessage = "The backup location changed or disconnected. Select its current volume again."
        }
    }

    private static func message(_ error: any Error) -> String {
        switch error {
        case BackupHistoryFailure.resultBindingMismatch: "The backup result could not be matched to this run. Its recorded outcome is unknown."
        case BackupFailure.overlappingSources: "Choose separate source folders; a folder and its descendant cannot be backed up in the same job."
        case BackupFailure.changedSourceRoot: "A saved source folder was replaced or moved. Create a new job for its current identity. Existing backup versions were preserved."
        case BackupFailure.changedBackupRoot: "This job belongs to a different backup folder or volume identity. Choose its original destination or create a new job."
        case BackupFailure.reconnectionRequired: "This backup has a new attachment. Select its current volume and use Reconnect Backup to verify the saved drive and backup identity."
        case BackupFailure.reconnectIdentityUnavailable: "This volume has no unique saved drive identity for reconnection. Its earlier backup versions are preserved; choose the original live mount or create a new job."
        case BackupFailure.reconnectIdentityMismatch: "The selected drive does not match this backup job. No backup files were changed."
        case BackupFailure.invalidBackupMarker: "This job's backup identity file is missing or changed. Reconnection was refused and earlier versions were preserved."
        case TransferFailure.identityChanged: "The destination changed or disconnected. Backup stopped; files on a replacement attachment were not cleaned up."
        case TransferFailure.nestedSourceAndDestination: "The backup destination and source folders must be separate. Neither may contain the other."
        case TransferFailure.cancelled: "Backup cancelled without a returned receipt. Recorded totals and publication are unknown."
        case TransferFailure.receiptUnavailable: "No backup receipt was returned. Publication and totals are unknown. Check the backup history and available storage before retrying."
        case TransferFailure.sourceChanged: "The source changed during the backup. Check the source and any completed versions before retrying."
        default: "Backup could not continue: \(error)"
        }
    }
}
