import AppKit
import Darwin
import DiskDomain
import Foundation
import Observation
import RecoveryKit
import TransferKit

@MainActor @Observable
final class RecoveryModel: Equatable {
    private(set) var sourceImage: URL?
    private(set) var destinationDirectory: URL?
    private(set) var destinations: [TransferDestinationChoice] = []
    private(set) var providerAvailable = false
    private(set) var isCheckingProvider = false
    private(set) var progress: RecoveryProgress?
    private(set) var receipt: RecoveryReceipt? {
        didSet { gallery.bind(receipt) }
    }
    private(set) var isRunning = false
    private(set) var isCancelling = false
    private(set) var activeMount: MountIdentity?
    private(set) var activePhysicalDisk: DiskIdentity?
    private(set) var message: LocalizedStringResource?
    private(set) var isCapturingOutput = false
    let partitionReview: PartitionReviewModel
    let gallery: RecoveryGalleryModel
    var blocksDiskOperations: Bool { isRunning || isCapturingOutput || partitionReview.isBusy || gallery.isBusy }
    private var canReadResults: Bool {
        acceptingJobs && !isFixture && !isRunning && !partitionReview.isBusy && !diskOperationBlocksCopy &&
            !existingMountBlocksCopy() && !otherTransferBlocksRecovery() && outputMountIsCurrent && receipt != nil
    }
    var canRevealResults: Bool { canReadResults && !gallery.isBusy }
    private var selectedOutput: RecoveryOutputFolder?
    private var selectedExternal: TransferDestinationChoice?
    private var outputMountIsCurrent: Bool {
        guard let selectedExternal else { return true }
        return destinations.contains {
            $0.mount == selectedExternal.mount && $0.physicalDisk == selectedExternal.physicalDisk &&
            $0.filesystem == selectedExternal.filesystem
        }
    }
    @ObservationIgnored private var outputTask: Task<Void, Never>?
    @ObservationIgnored private var scopedOutput: URL?
    private(set) var isChoosingImage = false
    private(set) var isChoosingDirectory = false
    var blockedVolumes = Set<DiskIdentity>()
    var blockedPhysicalDisks = Set<DiskIdentity>()
    var diskOperationBlocksCopy = false
    @ObservationIgnored var existingMountBlocksCopy: @MainActor () -> Bool = { false }
    @ObservationIgnored var otherTransferBlocksRecovery: @MainActor () -> Bool = { false }
    @ObservationIgnored private let coordinator: RecoveryCoordinator
    @ObservationIgnored var activityObserver: @MainActor (ActivityRecord) -> Void = { _ in }
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var cancellationTask: Task<Void, Never>?
    @ObservationIgnored private var activeJobID: UUID?
    let recoveryHistory: RecoveryHistoryModel
    @ObservationIgnored private let fixtureSelection: (@MainActor @Sendable () async throws -> (URL, RecoveryOutputFolder))?
    @ObservationIgnored private let fixtureResult: (@MainActor @Sendable (UUID, @escaping @Sendable (RecoveryProgress) -> Void) async throws -> RecoveryReceipt)?
    @ObservationIgnored private let fixtureProgressHandled: (@MainActor @Sendable (Bool) -> Void)?
    private let isFixture: Bool
    private var acceptingJobs = true

    init(registry: TransferMountRegistry, isFixture: Bool = false, fixtureName: String? = nil,
         history: RecoveryHistoryModel? = nil,
         fixtureSelection: (@MainActor @Sendable () async throws -> (URL, RecoveryOutputFolder))? = nil,
         fixtureResult: (@MainActor @Sendable (UUID, @escaping @Sendable (RecoveryProgress) -> Void) async throws -> RecoveryReceipt)? = nil,
         fixtureProgressHandled: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        let coordinator = RecoveryCoordinator(mountRegistry: registry)
        self.coordinator = coordinator
        gallery = RecoveryGalleryModel(isFixture: isFixture) { try await coordinator.validatedDirectory(for: $0) }
        self.isFixture = isFixture
        partitionReview = PartitionReviewModel(isFixture: isFixture)
        let admitted = isFixture && fixtureName.map { RecoveryHistoryModel.fixtureNames.contains($0) } == true
        recoveryHistory = admitted ? history ?? RecoveryHistoryModel(isFixture: true) : RecoveryHistoryModel(isFixture: isFixture)
        self.fixtureSelection = admitted ? fixtureSelection : nil
        self.fixtureResult = admitted ? fixtureResult : nil
        self.fixtureProgressHandled = admitted ? fixtureProgressHandled : nil
        gallery.permitted = { [weak self] in self?.canReadResults == true }
        if admitted { providerAvailable = fixtureSelection != nil && fixtureResult != nil }
        if isFixture { message = "Fixture preview: recovery does not read images or start a provider." }
    }
    nonisolated static func == (lhs: RecoveryModel, rhs: RecoveryModel) -> Bool { lhs === rhs }

    private var canSelectFiles: Bool {
        !isFixture && acceptingJobs && !blocksDiskOperations && !diskOperationBlocksCopy &&
            !existingMountBlocksCopy() && !otherTransferBlocksRecovery()
    }
    var canChooseImage: Bool { canSelectFiles && !isChoosingDirectory }
    var canChooseOutput: Bool { canSelectFiles && !isChoosingImage }

    func requestImagePicker() { setImagePickerPresented(true) }

    func setImagePickerPresented(_ presented: Bool) {
        guard !presented || canChooseImage else { return }
        isChoosingImage = presented
    }

    func setDirectoryPickerPresented(_ presented: Bool) {
        guard !presented || canChooseOutput else { return }
        isChoosingDirectory = presented
    }
    private func externalChoice(for mount: MountIdentity) -> TransferDestinationChoice? {
        destinations.first { $0.mount.filesystemID == mount.filesystemID &&
            $0.mount.mountPath == mount.mountPath && $0.mount.ownerUserID == mount.ownerUserID &&
            $0.mount.accessMode == mount.accessMode }
    }
    var canStart: Bool {
        guard (!isFixture || fixtureResult != nil), acceptingJobs, !blocksDiskOperations, providerAvailable,
              !diskOperationBlocksCopy, !existingMountBlocksCopy(), !otherTransferBlocksRecovery(),
              !isChoosingImage, !isChoosingDirectory, !isCapturingOutput,
              let sourceImage, destinationDirectory != nil, let output = selectedOutput else { return false }
        guard outputMountIsCurrent, isFixture ? Self.validFixtureSelection(sourceImage, output) :
                partitionReview.selectedSource?.image == sourceImage else { return false }
        guard let choice = externalChoice(for: output.mount) else { return true }
        return !blockedVolumes.contains(choice.mount.disk) && !blockedPhysicalDisks.contains(choice.physicalDisk)
    }

    func refreshAvailability() async {
        guard !isFixture, acceptingJobs, !isRunning, !isCheckingProvider else { return }
        isCheckingProvider = true
        let available = await coordinator.providerAvailable()
        if acceptingJobs && !Task.isCancelled { providerAvailable = available }
        isCheckingProvider = false
    }

    func updateDestinations(_ choices: [TransferDestinationChoice]) {
        destinations = choices.filter {
            $0.freshNTFS == nil && $0.mount.accessMode == .readWrite &&
            [.apfs, .apfsCaseSensitive, .hfsPlusJournaled, .hfsPlusCaseSensitive].contains($0.filesystem)
        }
        if let activeMount, !destinations.contains(where: { $0.mount == activeMount }) { cancel() }
        if !outputMountIsCurrent {
            if let receipt { gallery.hide(jobID: receipt.jobID) }
            if isRunning { cancel() }
            message = "The selected destination volume changed. Choose the destination again."
        }
    }

    func acceptImage(_ result: Result<[URL], any Error>) {
        guard canChooseImage else { return }
        if case .success(let values) = result, values.count == 1, let url = values.first, url.isFileURL {
            sourceImage = url
            receipt = nil
            message = nil
            partitionReview.analyze(url)
        } else { message = "The disk image was not selected." }
    }

    var canReviewPartitionTable: Bool {
        canChooseImage && !isChoosingImage && sourceImage != nil && sourceImage == partitionReview.image
    }

    func analyzePartitionTable() {
        guard canReviewPartitionTable, let sourceImage else { return }
        partitionReview.analyze(sourceImage)
    }

    func repairPartitionTable(_ approval: PartitionReviewModel.Confirmation) {
        guard canReviewPartitionTable, approval.image == sourceImage,
              partitionReview.repair(approval) else { return }
        // A receipt from an earlier scan cannot describe a modified image.
        receipt = nil
        progress = nil
        message = nil
    }

    func acceptDirectory(_ result: Result<[URL], any Error>) {
        guard canChooseOutput else { return }
        guard case .success(let values) = result, values.count == 1, let url = values.first, url.isFileURL else {
            message = "The destination folder was not selected."; return
        }
        if let scopedOutput { scopedOutput.stopAccessingSecurityScopedResource(); self.scopedOutput = nil }
        destinationDirectory = nil; selectedOutput = nil; selectedExternal = nil; receipt = nil; message = nil
        isCapturingOutput = true
        outputTask = Task { [weak self] in
            guard let self else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            do {
                let output = try await coordinator.captureOutputFolder(url)
                await coordinator.releaseOutputFolder()
                try Task.checkCancellation()
                guard acceptingJobs else { throw CancellationError() }
                try checkCompetingAdmission(output, markActive: false)
                destinationDirectory = url; selectedOutput = output
                selectedExternal = externalChoice(for: output.mount)
                if scoped { scopedOutput = url }
            } catch {
                await coordinator.releaseOutputFolder()
                if scoped { url.stopAccessingSecurityScopedResource() }
                message = Self.message(for: error)
            }
            isCapturingOutput = false; outputTask = nil
        }
    }

    func prepareFixtureSelection() async {
        guard isFixture, acceptingJobs, !isRunning, !isCapturingOutput, let fixtureSelection else { return }
        isCapturingOutput = true
        sourceImage = nil; destinationDirectory = nil; selectedOutput = nil
        outputTask = Task { [weak self] in
            guard let self else { return }
            defer { isCapturingOutput = false; outputTask = nil }
            do {
                try Task.checkCancellation()
                let selection = try await fixtureSelection()
                try Task.checkCancellation()
                guard acceptingJobs else { return }
                guard Self.validFixtureSelection(selection.0, selection.1) else { throw RecoveryFailure.destinationChanged }
                sourceImage = selection.0
                destinationDirectory = selection.1.directory
                selectedOutput = selection.1
            } catch {
                if acceptingJobs { message = Self.message(for: error) }
            }
        }
        await outputTask?.value
    }

    private static func validFixtureSelection(_ source: URL, _ output: RecoveryOutputFolder) -> Bool {
        source.isFileURL && output.directory.isFileURL && output.mount.accessMode == .readWrite &&
            output.mount.ownerUserID == getuid()
    }

    func start(signatures: Set<ParallelFileCarver.CarvedFileKind>? = nil) {
        guard signatures?.isEmpty != true, canStart, let sourceImage, let destinationDirectory,
              let selectedOutput else { return }
        let selectedSource = partitionReview.selectedSource
        let jobID = UUID()
        let historyRequest = RecoveryHistoryRecord.request(runID: jobID, isSimulation: isFixture)
        activeJobID = jobID
        isRunning = true; isCancelling = false; progress = nil; receipt = nil; message = nil
        activityObserver(ActivityAdapters.requested(.recovery, runID: jobID,
            observed: ActivityObservation(sessionID: ActivityAdapters.observation.sessionID, date: historyRequest.requested.date)))
        recoveryHistory.observe(historyRequest)
        task = Task { [weak self] in
            guard let self else { return }
            var activityResult: ActivityRecord?
            var historyResult: RecoveryHistoryRecord?
            var sourceScope = false
            defer {
                if sourceScope { sourceImage.stopAccessingSecurityScopedResource() }
                if activeJobID == jobID {
                    activeJobID = nil; activeMount = nil; activePhysicalDisk = nil
                    isRunning = false; isCancelling = false; task = nil
                    if let activityResult { activityObserver(activityResult) }
                    if let historyResult { recoveryHistory.observe(historyResult) }
                }
            }
            let delivery: @Sendable (RecoveryProgress) -> Void = { [weak self] value in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let admitted = acceptingJobs && isRunning && !isCancelling && activeJobID == jobID && value.jobID == jobID
                    if admitted { progress = value }
                    fixtureProgressHandled?(admitted)
                }
            }
            do {
                try Task.checkCancellation()
                let result: RecoveryReceipt
                if isFixture {
                    guard let fixtureResult else { throw RecoveryFailure.destinationChanged }
                    try checkCompetingAdmission(selectedOutput)
                    result = try await fixtureResult(jobID, delivery)
                } else {
                    guard let selectedSource, selectedSource.image == sourceImage else { throw RecoveryFailure.sourceChanged }
                    sourceScope = sourceImage.startAccessingSecurityScopedResource()
                    let output = try await coordinator.captureOutputFolder(destinationDirectory)
                    try Task.checkCancellation()
                    guard outputMountIsCurrent, output.revalidates(selectedOutput) else {
                        throw RecoveryFailure.destinationChanged
                    }
                    try checkCompetingAdmission(output)
                    let request = RecoveryRequest(id: jobID, selectedSource: selectedSource, output: output, allowedKinds: signatures)
                    result = try await coordinator.run(request, progress: delivery)
                }
                guard activeJobID == jobID, isRunning else { return }
                guard result.jobID == jobID else { throw RecoveryHistoryFailure.resultBindingMismatch }
                receipt = result
                activityResult = ActivityAdapters.recovery(result)
                historyResult = historyRequest.returned(result)
            } catch {
                guard activeJobID == jobID, isRunning else { return }
                message = Self.message(for: error)
                activityResult = ActivityAdapters.failed(.recovery, runID: jobID, error: error)
                historyResult = historyRequest.failed(error)
            }
            if !isFixture { await coordinator.releaseOutputFolder() }
        }
    }

    private func checkCompetingAdmission(_ output: RecoveryOutputFolder, markActive: Bool = true) throws {
        guard !diskOperationBlocksCopy, !existingMountBlocksCopy(), !otherTransferBlocksRecovery() else {
            throw RecoveryFailure.destinationChanged
        }
        if let choice = externalChoice(for: output.mount) {
            guard !blockedVolumes.contains(choice.mount.disk), !blockedPhysicalDisks.contains(choice.physicalDisk) else {
                throw RecoveryFailure.destinationChanged
            }
            if markActive {
                activeMount = choice.mount
                activePhysicalDisk = choice.physicalDisk
            }
        }
    }

    func cancel() {
        guard isRunning, let activeJobID, !isCancelling else { return }
        isCancelling = true
        task?.cancel()
        if !isFixture { cancellationTask = Task { [coordinator] in await coordinator.cancel(jobID: activeJobID) } }
    }
    func cancelAndWait() async { cancel(); await task?.value; await cancellationTask?.value; cancellationTask = nil; if !isFixture { await coordinator.releaseOutputFolder() } }
    func waitForCompletion() async { await task?.value; await cancellationTask?.value }
    func stop() async {
        beginClosing(); outputTask?.cancel(); await outputTask?.value
        await cancelAndWait()
        await partitionReview.waitForCompletion()
        await gallery.waitForCompletion()
        if let scopedOutput { scopedOutput.stopAccessingSecurityScopedResource(); self.scopedOutput = nil }
        await recoveryHistory.stop()
    }

    func beginClosing() {
        isChoosingImage = false
        isChoosingDirectory = false
        guard acceptingJobs else { return }
        acceptingJobs = false
        partitionReview.beginClosing()
        gallery.beginClosing()
        recoveryHistory.beginClosing(runID: activeJobID)
    }

    func revealResults(jobID: UUID) async {
        guard canRevealResults, let receipt, receipt.jobID == jobID else { return }
        do {
            let directory = try await coordinator.validatedDirectory(for: receipt)
            guard !Task.isCancelled, canRevealResults, self.receipt?.jobID == receipt.jobID,
                  directory == receipt.directory else { return }
            guard NSWorkspace.shared.open(directory) else { throw RecoveryFailure.destinationChanged }
        } catch {
            guard !Task.isCancelled, acceptingJobs, self.receipt?.jobID == receipt.jobID else { return }
            message = "The recovery folder changed or is no longer on the recorded volume. Reconnect it and check the destination."
        }
    }

    private static func message(for error: any Error) -> LocalizedStringResource {
        if error is CancellationError { return "Recovery cancelled. Any completed candidates remain in its output directory." }
        return switch error as? RecoveryFailure {
        case .providerUnavailable, .privilegedProcess: "The built-in scanner requires the ordinary signed-in user. Reopen TernDrive without elevated privileges."
        case .sourceUnsupported: "Choose a regular flat disk image (.img, .dd, or .raw). Physical devices and compressed or encrypted DMG images are not supported here."
        case .sourceChanged: "The source image changed. Recovery stopped without modifying it."
        case .sameFilesystem: "Choose a destination on a different filesystem from the source image."
        case .destinationChanged, .readOnlyDestination: "The destination changed or is no longer writable. Reconnect it and select its current folder."
        case .unsupportedDestination: "Choose a writable APFS or HFS+ destination. Other filesystems are not qualified for recovery output."
        case .insufficientSpace: "The destination needs more free space for recovery candidates."
        case .alreadyRunning: "Another recovery job is running."
        case .cancelled: "Recovery cancelled. Completed candidates remain in the output directory."
        case .outputLimit: "Recovery reached its bounded output limit. Review the candidates already written."
        default: "Recovery could not finish. Review any partial results. Recovery only opens source images read-only."
        }
    }
}
