import AppKit
import DiskDomain
import Foundation
import Observation
import TransferKit

@MainActor @Observable
final class BackupsModel: Equatable {
    private(set) var jobs: [BackupJob] = []
    private(set) var destinations: [TransferDestinationChoice] = []
    private(set) var draftSources: [URL] = []
    private(set) var progress: BackupProgress?
    private(set) var receipt: BackupReceipt?
    private(set) var isRunning = false
    private(set) var isCancelling = false
    private(set) var activeMount: MountIdentity?
    private(set) var activePhysicalDisk: DiskIdentity?
    private(set) var errorMessage: String?
    let backupHistory: BackupHistoryModel
    var selectedJobID: UUID?
    var selectedDestinationID: UUID?
    var newJobName = ""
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
    @ObservationIgnored private var completedDestination: TransferDestination?
    @ObservationIgnored private var activeRunID: UUID?
    @ObservationIgnored private var acceptingJobs = true
    @ObservationIgnored private var hasLoaded = false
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
        let admittedFixture = isFixture && fixtureName.map { BackupHistoryModel.fixtureNames.contains($0) } == true
        backupHistory = admittedFixture ? history ?? BackupHistoryModel(isFixture: true) : BackupHistoryModel(isFixture: isFixture)
        self.fixtureResult = admittedFixture ? fixtureResult : nil
        self.fixtureProgressHandled = admittedFixture ? fixtureProgressHandled : nil
    }
    nonisolated static func == (lhs: BackupsModel, rhs: BackupsModel) -> Bool { lhs === rhs }

    var canStart: Bool {
        (!isFixture || fixtureResult != nil) && acceptingJobs && !isRunning && !diskOperationBlocksCopy && !existingMountBlocksCopy()
            && !otherTransferBlocksBackup() && jobs.contains { $0.id == selectedJobID }
            && destinations.contains { $0.id == selectedDestinationID && !blockedVolumes.contains($0.mount.disk)
                && !blockedPhysicalDisks.contains($0.physicalDisk) }
    }

    func load() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        guard !isFixture else { return }
        do { jobs = try await backupCoordinator.loadJobs(); selectedJobID = jobs.first?.id }
        catch { errorMessage = "Saved backups could not be read: \(error)" }
    }

    var canChooseSources: Bool { !isFixture && acceptingJobs && !isRunning }

    func setSourcePickerPresented(_ presented: Bool) {
        guard !presented || canChooseSources else { return }
        isChoosingSources = presented
    }

    func acceptSources(_ result: Result<[URL], any Error>) {
        // Only the injected history harness can supply synthetic sources in fixture mode.
        guard acceptingJobs, !isRunning, !isFixture || fixtureResult != nil else { return }
        switch result {
        case .success(let sources):
            draftSources = Array(Set(sources)).sorted { $0.path < $1.path }
            errorMessage = nil
        case .failure(let error): errorMessage = "The folders could not be selected: \(error.localizedDescription)"
        }
    }

    func saveJob() async {
        guard !draftSources.isEmpty, !isRunning else { return }
        let name = newJobName.trimmingCharacters(in: .whitespacesAndNewlines)
        let job = BackupJob(name: name.isEmpty ? "Folder backup" : String(name.prefix(80)), sources: draftSources)
        let updated = jobs + [job]
        do {
            if !isFixture { try await backupCoordinator.saveJobs(updated) }
            jobs = updated
            selectedJobID = job.id
            draftSources = []
            newJobName = ""
            errorMessage = nil
        } catch { errorMessage = "The backup job could not be saved: \(error)" }
    }

    func updateDestinations(_ values: [TransferDestinationChoice]) {
        destinations = values
        if !values.contains(where: { $0.id == selectedDestinationID }) { selectedDestinationID = nil }
        if let activeMount, !values.contains(where: { $0.mount == activeMount }) { cancel() }
    }

    func startBackup() { beginBackup(allowReconnection: false) }
    func reconnectBackup() { beginBackup(allowReconnection: true) }

    private func beginBackup(allowReconnection: Bool) {
        guard canStart, let job = jobs.first(where: { $0.id == selectedJobID }),
              let choice = destinations.first(where: { $0.id == selectedDestinationID }) else { return }
        let runID = UUID()
        let request = BackupHistoryRecord.request(runID: runID, jobID: job.id, isSimulation: isFixture)
        activeRunID = runID
        activeMount = choice.mount
        activePhysicalDisk = choice.physicalDisk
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
                    let accepted = acceptingJobs && isRunning && !isCancelling && activeRunID == value.runID
                    if accepted { progress = value }
                    fixtureProgressHandled?(accepted)
                }
            }
            do {
                let result: BackupReceipt
                var capturedDestination: TransferDestination?
                if let fixtureResult {
                    try Task.checkCancellation()
                    result = try await fixtureResult(runID, job.id, reportProgress)
                } else {
                    let volumeIdentity = try await resolveBackupVolumeIdentity(choice)
                    try Task.checkCancellation()
                    let policy = TransferDestinationPolicy(
                        windowsCompatibleNames: [.fat32, .exfat, .ntfs].contains(choice.filesystem),
                        caseSensitiveNames: choice.filesystem == .apfsCaseSensitive || choice.filesystem == .hfsPlusCaseSensitive,
                        maximumFileBytes: choice.filesystem.maximumFileSize)
                    let destination: TransferDestination
                    if let binding = choice.freshNTFS {
                        try await validateFreshNTFSDestination(choice)
                        try Task.checkCancellation()
                        destination = try await coordinator.captureFreshNTFSDestination(
                            at: URL(fileURLWithPath: choice.mount.mountPath), mount: choice.mount,
                            providerBuild: binding.providerBuild, policy: policy)
                    } else if let binding = choice.existingNTFS {
                        try await validateExistingNTFSDestination(choice)
                        try Task.checkCancellation()
                        destination = try await coordinator.captureExistingNTFSDestination(
                            at: URL(fileURLWithPath: choice.mount.mountPath), mount: choice.mount,
                            providerBuild: binding.providerBuild, policy: policy)
                    } else {
                        destination = try await coordinator.captureDestination(at: URL(fileURLWithPath: choice.mount.mountPath),
                                                                              mount: choice.mount, policy: policy)
                    }
                    try Task.checkCancellation()
                    result = try await backupCoordinator.run(BackupPlan(runID: runID, job: job, destination: destination,
                        volumeIdentity: volumeIdentity, allowReconnection: allowReconnection), progress: reportProgress)
                    capturedDestination = destination
                }
                guard activeRunID == runID else { return }
                guard result.runID == runID, result.jobID == job.id else { throw BackupHistoryFailure.resultBindingMismatch }
                receipt = result
                completedDestination = capturedDestination
                activityResult = ActivityAdapters.backup(result, ownerFinished: true)
                historyResult = request.returned(result)
            } catch is CancellationError {
                guard activeRunID == runID else { return }
                errorMessage = "Backup cancelled without a returned receipt. Recorded totals and publication are unknown."
                activityResult = ActivityAdapters.failed(.backup, runID: runID, error: CancellationError())
                historyResult = request.failed(CancellationError())
            }
            catch {
                guard activeRunID == runID else { return }
                errorMessage = Self.message(error)
                activityResult = ActivityAdapters.failed(.backup, runID: runID, error: error)
                historyResult = request.failed(error)
            }
            guard activeRunID == runID else { return }
            activeRunID = nil
            activeMount = nil
            activePhysicalDisk = nil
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
        guard !isRunning, jobs.contains(where: { $0.id == jobID }),
              let choice = destinations.first(where: { $0.mount == mount }) else { return false }
        let previousJob = selectedJobID, previousDestination = selectedDestinationID
        selectedJobID = jobID
        selectedDestinationID = choice.id
        guard canStart else {
            selectedJobID = previousJob
            selectedDestinationID = previousDestination
            return false
        }
        beginBackup(allowReconnection: true)
        return isRunning
    }

    func cancel() { guard isRunning else { return }; isCancelling = true; task?.cancel() }
    func cancelAndWait() async { cancel(); await task?.value }
    func waitForCompletion() async { await task?.value }
    func stop() async {
        acceptingJobs = false
        isChoosingSources = false
        await cancelAndWait()
        await backupHistory.stop()
    }

    func showInFinder() async {
        guard let receipt, let completedDestination else { return }
        do {
            let url = try await backupCoordinator.validatedDirectory(for: receipt, destination: completedDestination)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { errorMessage = "The backup location changed or disconnected. Select its current volume again." }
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
        case TransferFailure.cancelled: "Backup cancelled. Verified completed files remain available for resume."
        default: "Backup could not continue: \(error)"
        }
    }
}
