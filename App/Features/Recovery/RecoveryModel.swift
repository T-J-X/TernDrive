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
    private var inventory = RecoveryOutputInventory(catalog: nil, choices: [])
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
        guard acceptingJobs, !isFixture, !isRunning, !isCapturingOutput, !partitionReview.isBusy,
              receipt?.destinationObservationUnchanged == true, let selectedOutput,
              let route = currentRoute(for: selectedOutput) else { return false }
        return permitsOutput(route)
    }
    var canRevealResults: Bool { canReadResults && !gallery.isBusy }
    private var selectedOutput: RecoveryOutputFolder?
    private var selectedRoute: RecoveryOutputRoute?
    private var selectedRegistration: TransferMountRegistration?
    private let registry: TransferMountRegistry
    private var outputMountIsCurrent: Bool {
        guard let selectedOutput else { return false }
        return currentRoute(for: selectedOutput) != nil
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
    @ObservationIgnored private var progressJobID: UUID?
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
        self.registry = registry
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
    private func currentRoute(for output: RecoveryOutputFolder) -> RecoveryOutputRoute? {
        let current = isFixture ? inventory.fixtureRoute(for: output.mount) : inventory.route(for: output.mount)
        guard let selectedRoute, selectedRoute.matches(current) else { return nil }
        if !isFixture, let external = selectedRoute.externalChoice {
            guard let selectedRegistration, selectedRegistration.mount == external.mount,
                  selectedRegistration.isCurrent(in: registry) else { return nil }
        }
        return selectedRoute
    }

    private func permitsOutput(_ route: RecoveryOutputRoute) -> Bool {
        !diskOperationBlocksCopy && !existingMountBlocksCopy() && !otherTransferBlocksRecovery() &&
            !route.isBlocked(volumes: blockedVolumes, physicalDisks: blockedPhysicalDisks)
    }

    var reviewedScanSource: RecoveryImageSelection? {
        guard let sourceImage else { return nil }
        return partitionReview.scanSource(for: sourceImage)
    }

    var canStart: Bool {
        guard (!isFixture || fixtureResult != nil), acceptingJobs, !blocksDiskOperations, providerAvailable,
              !isChoosingImage, !isChoosingDirectory, !isCapturingOutput,
              let sourceImage, destinationDirectory != nil, let output = selectedOutput,
              let route = currentRoute(for: output), permitsOutput(route) else { return false }
        return isFixture ? Self.validFixtureSelection(sourceImage, output) : reviewedScanSource != nil
    }

    func refreshAvailability() async {
        guard !isFixture, acceptingJobs, !isRunning, !isCheckingProvider else { return }
        isCheckingProvider = true
        let available = await coordinator.providerAvailable()
        if acceptingJobs && !Task.isCancelled { providerAvailable = available }
        isCheckingProvider = false
    }

    func updateDestinations(_ choices: [TransferDestinationChoice], catalog: CatalogSnapshot? = nil) {
        inventory = RecoveryOutputInventory(catalog: catalog, choices: choices)
        // The callback fixture can publish its synthetic choice after its folder.
        if isFixture, let selectedOutput, selectedRoute == nil {
            selectedRoute = inventory.fixtureRoute(for: selectedOutput.mount)
        }
        if selectedOutput != nil && !outputMountIsCurrent {
            revokeDestination()
            if isRunning { cancel() }
        }
    }

    private func revokeDestination() {
        selectedRoute = nil
        selectedRegistration = nil
        selectedOutput = nil
        destinationDirectory = nil
        progress = nil
        // Revoke live access even after settlement. A later unplug does not
        // rewrite the observations already delivered to History and Activity.
        if let receipt, receipt.destinationObservationUnchanged {
            self.receipt = receipt.recordingDestinationChange()
        }
        if !isRunning { releaseOutputScope() }
        message = "The selected destination volume changed. Choose the destination again."
    }

    private func releaseOutputScope() {
        scopedOutput?.stopAccessingSecurityScopedResource()
        scopedOutput = nil
    }

    func acceptImage(_ result: Result<[URL], any Error>) {
        guard canChooseImage else { return }
        guard case .success(let values) = result else { message = "The disk image was not selected."; return }
        receipt = nil
        progress = nil
        guard values.count == 1, let url = values.first, RecoveryImageSelection.acceptsLocation(url) else {
            sourceImage = nil
            partitionReview.rejectSelection()
            message = "The disk image was not selected."
            return
        }
        sourceImage = url
        message = nil
        partitionReview.analyze(url)
    }

    var canReviewPartitionTable: Bool {
        guard canChooseImage, !isChoosingImage, let sourceImage, let reviewed = partitionReview.image else { return false }
        return RecoveryImageSelection.sameLocation(sourceImage, reviewed)
    }

    func analyzePartitionTable() {
        guard canReviewPartitionTable, let sourceImage else { return }
        message = nil
        partitionReview.analyze(sourceImage) { [weak self] in
            // Same name, different or unconfirmed file. Leave historical jobs intact.
            self?.receipt = nil
            self?.progress = nil
        }
    }

    func repairPartitionTable(_ approval: PartitionReviewModel.Confirmation) {
        guard canReviewPartitionTable, let sourceImage,
              RecoveryImageSelection.sameLocation(approval.image, sourceImage),
              partitionReview.repair(approval) else { return }
        // A receipt from an earlier scan cannot describe a modified image.
        receipt = nil
        progress = nil
        message = nil
    }

    func acceptDirectory(_ result: Result<[URL], any Error>) {
        guard canChooseOutput else { return }
        guard case .success(let values) = result else {
            message = "The destination folder was not selected."; return
        }
        releaseOutputScope()
        destinationDirectory = nil; selectedOutput = nil; selectedRoute = nil; receipt = nil; message = nil
        selectedRegistration = nil
        progress = nil
        guard values.count == 1, let url = values.first, RecoveryOutputFolder.acceptsLocation(url) else {
            message = "The destination folder was not selected."; return
        }
        let initialInventory = inventory
        let registrations = Set(initialInventory.choices.compactMap { registry.registration(for: $0.mount) })
        isCapturingOutput = true
        outputTask = Task { [weak self] in
            guard let self else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            do {
                let output = try await coordinator.captureOutputFolder(url)
                await coordinator.releaseOutputFolder()
                try Task.checkCancellation()
                guard acceptingJobs else { throw CancellationError() }
                guard let route = initialInventory.route(for: output.mount),
                      route.matches(inventory.route(for: output.mount)), permitsOutput(route) else {
                    throw RecoveryFailure.destinationChanged
                }
                if let choice = route.externalChoice {
                    guard let current = registry.registration(for: choice.mount), registrations.contains(current)
                    else { throw RecoveryFailure.destinationChanged }
                    selectedRegistration = current
                }
                destinationDirectory = url; selectedOutput = output
                selectedRoute = route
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
        sourceImage = nil; destinationDirectory = nil; selectedOutput = nil; selectedRoute = nil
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
                selectedRoute = inventory.fixtureRoute(for: selection.1.mount)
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
        let selectedSource = reviewedScanSource
        let jobID = UUID()
        let historyRequest = RecoveryHistoryRecord.request(runID: jobID, isSimulation: isFixture)
        activeJobID = jobID
        isRunning = true; isCancelling = false; progress = nil; receipt = nil; message = nil
        task = Task { [weak self] in
            guard let self else { return }
            var activityResult: ActivityRecord?
            var historyResult: RecoveryHistoryRecord?
            var sourceScope = false
            defer {
                if sourceScope { sourceImage.stopAccessingSecurityScopedResource() }
                if activeJobID == jobID {
                    activeJobID = nil; activeMount = nil; activePhysicalDisk = nil
                    if self.selectedOutput == nil { releaseOutputScope() }
                    isRunning = false; isCancelling = false; task = nil
                    if let activityResult { activityObserver(activityResult) }
                    if let historyResult { recoveryHistory.observe(historyResult) }
                }
            }
            let delivery: @Sendable (RecoveryProgress) -> Void = { [weak self] value in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let admitted = acceptingJobs && isRunning && !isCancelling && activeJobID == jobID &&
                        progressJobID == jobID && value.jobID == jobID && outputMountIsCurrent &&
                        value.follows(progress)
                    if admitted { progress = value }
                    fixtureProgressHandled?(admitted)
                }
            }
            let reply: Result<RecoveryReceipt, any Error>
            do {
                try Task.checkCancellation()
                guard acceptingJobs else { throw CancellationError() }
                let result: RecoveryReceipt
                let expectedMount: MountIdentity
                if isFixture {
                    guard let fixtureResult else { throw RecoveryFailure.destinationChanged }
                    try checkCompetingAdmission(selectedOutput)
                    expectedMount = selectedOutput.mount
                    progressJobID = jobID
                    result = try await fixtureResult(jobID, delivery)
                } else {
                    guard let selectedSource, selectedSource == reviewedScanSource,
                          RecoveryImageSelection.sameLocation(selectedSource.image, sourceImage) else {
                        throw RecoveryFailure.sourceChanged
                    }
                    sourceScope = sourceImage.startAccessingSecurityScopedResource()
                    let output: RecoveryOutputFolder
                    do {
                        output = try await coordinator.captureOutputFolder(destinationDirectory)
                    } catch RecoveryFailure.invalidPath {
                        // A previously selected path could no longer be walked safely.
                        throw RecoveryFailure.destinationChanged
                    }
                    try Task.checkCancellation()
                    guard acceptingJobs else { throw CancellationError() }
                    guard selectedSource == reviewedScanSource else { throw RecoveryFailure.sourceChanged }
                    guard outputMountIsCurrent, output.revalidates(selectedOutput) else {
                        throw RecoveryFailure.destinationChanged
                    }
                    try checkCompetingAdmission(output)
                    expectedMount = selectedRegistration?.mount ?? output.mount
                    let request = RecoveryRequest(id: jobID, selectedSource: selectedSource, output: output,
                                                  discoveryMount: selectedRegistration, allowedKinds: signatures)
                    progressJobID = jobID
                    result = try await coordinator.run(request, progress: delivery)
                }
                guard result.jobID == jobID, result.destinationMount == expectedMount
                else { throw RecoveryHistoryFailure.resultBindingMismatch }
                reply = .success(result)
            } catch {
                reply = .failure(error)
            }

            // No more progress can be adopted after the boundary returns. A
            // disconnection can still arrive while the retained handle drains.
            guard activeJobID == jobID, isRunning else { return }
            progressJobID = nil
            if !isFixture { await coordinator.releaseOutputFolder() }
            guard activeJobID == jobID, isRunning else { return }
            switch reply {
            case .success(let observed):
                if !observed.sourceObservationUnchanged, let selectedSource {
                    partitionReview.invalidateScanSource(selectedSource)
                }
                let result = outputMountIsCurrent ? observed : observed.recordingDestinationChange()
                if !result.destinationObservationUnchanged { revokeDestination() }
                receipt = result
                activityResult = ActivityAdapters.recovery(result)
                historyResult = historyRequest.returned(result)
            case .failure(let error):
                let failure = error as? RecoveryFailure
                if let selectedSource, failure == .sourceChanged || failure == .sourceUnsupported {
                    partitionReview.invalidateScanSource(selectedSource)
                }
                let lost = !outputMountIsCurrent
                if lost || failure == .destinationChanged || failure == .readOnlyDestination ||
                    failure == .unsupportedDestination { revokeDestination() }
                let reason: any Error = lost && (error is CancellationError || failure == .cancelled)
                    ? RecoveryFailure.destinationChanged : error
                message = Self.message(for: reason)
                activityResult = ActivityAdapters.failed(.recovery, runID: jobID, error: reason)
                historyResult = historyRequest.failed(reason)
            }
        }
        // Install the cancellable task before calling observers synchronously.
        recoveryHistory.observe(historyRequest)
        activityObserver(ActivityAdapters.requested(.recovery, runID: jobID,
            observed: ActivityObservation(sessionID: ActivityAdapters.observation.sessionID, date: historyRequest.requested.date)))
    }

    private func checkCompetingAdmission(_ output: RecoveryOutputFolder) throws {
        guard let route = currentRoute(for: output), permitsOutput(route) else {
            throw RecoveryFailure.destinationChanged
        }
        activeMount = route.externalChoice?.mount
        activePhysicalDisk = route.externalChoice?.physicalDisk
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
        releaseOutputScope()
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
            guard !Task.isCancelled, canRevealResults, self.receipt?.jobID == receipt.jobID else { return }
            guard directory.absoluteString.utf8.elementsEqual(receipt.directory.absoluteString.utf8) else {
                throw RecoveryFailure.destinationChanged
            }
            if !NSWorkspace.shared.open(directory) {
                message = "Finder could not open the recovery folder. Check that Finder is available and try again."
            }
        } catch {
            guard !Task.isCancelled, acceptingJobs, self.receipt?.jobID == receipt.jobID else { return }
            // Only validation of this output can throw here. Even a missing
            // ancestor or an unreadable filesystem invalidates Finder access.
            revokeDestination()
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
