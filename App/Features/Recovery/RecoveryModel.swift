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
    private(set) var receipt: RecoveryReceipt?
    private(set) var isRunning = false
    private(set) var isCancelling = false
    private(set) var activeMount: MountIdentity?
    private(set) var activePhysicalDisk: DiskIdentity?
    private(set) var message: LocalizedStringResource?
    private(set) var isCapturingOutput = false
    private(set) var partitionAnalysis: PartitionDoctor.GPTAnalysis?
    private(set) var isAnalyzingPartition = false
    private(set) var isRepairingPartition = false
    private(set) var partitionRepairMessage: String?
    private var selectedOutput: RecoveryOutputFolder?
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
        coordinator = RecoveryCoordinator(mountRegistry: registry)
        self.isFixture = isFixture
        let admitted = isFixture && fixtureName.map { RecoveryHistoryModel.fixtureNames.contains($0) } == true
        recoveryHistory = admitted ? history ?? RecoveryHistoryModel(isFixture: true) : RecoveryHistoryModel(isFixture: isFixture)
        self.fixtureSelection = admitted ? fixtureSelection : nil
        self.fixtureResult = admitted ? fixtureResult : nil
        self.fixtureProgressHandled = admitted ? fixtureProgressHandled : nil
        if admitted { providerAvailable = fixtureSelection != nil && fixtureResult != nil }
        if isFixture { message = "Fixture preview: recovery does not read images or start a provider." }
    }
    nonisolated static func == (lhs: RecoveryModel, rhs: RecoveryModel) -> Bool { lhs === rhs }

    var canChooseImage: Bool { !isFixture && acceptingJobs && !isRunning && !isCapturingOutput }
    var canChooseOutput: Bool { !isFixture && acceptingJobs && !isRunning && !isCapturingOutput }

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
        guard (!isFixture || fixtureResult != nil), acceptingJobs, !isRunning, providerAvailable,
              !diskOperationBlocksCopy, !existingMountBlocksCopy(), !otherTransferBlocksRecovery(),
              !isCapturingOutput, let sourceImage, destinationDirectory != nil, let output = selectedOutput else { return false }
        guard !isFixture || Self.validFixtureSelection(sourceImage, output) else { return false }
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
    }

    func acceptImage(_ result: Result<[URL], any Error>) {
        guard acceptingJobs, !isFixture, !isRunning else { return }
        if case .success(let values) = result, values.count == 1, let url = values.first, url.isFileURL {
            sourceImage = url
            receipt = nil
            message = nil
            Task { [weak self] in
                await self?.analyzePartitionTable()
            }
        } else { message = "The disk image was not selected." }
    }

    func analyzePartitionTable() async {
        guard let sourceImage else {
            partitionAnalysis = nil
            return
        }
        isAnalyzingPartition = true
        partitionRepairMessage = nil
        do {
            let analysis = try PartitionDoctor.analyze(fileURL: sourceImage)
            partitionAnalysis = analysis
        } catch {
            partitionAnalysis = nil
            partitionRepairMessage = "Partition analysis: \(error.localizedDescription)"
        }
        isAnalyzingPartition = false
    }

    func repairPartitionTable() async {
        guard let sourceImage, let analysis = partitionAnalysis, analysis.isRepairable else { return }
        isRepairingPartition = true
        partitionRepairMessage = nil
        do {
            let updated = try PartitionDoctor.repair(fileURL: sourceImage)
            partitionAnalysis = updated
            partitionRepairMessage = "Partition table successfully repaired in-place and verified (CRC32 OK)."
        } catch {
            partitionRepairMessage = "Partition repair failed: \(error.localizedDescription)"
        }
        isRepairingPartition = false
    }

    func acceptDirectory(_ result: Result<[URL], any Error>) {
        guard canChooseOutput else { return }
        guard case .success(let values) = result, values.count == 1, let url = values.first, url.isFileURL else {
            message = "The destination folder was not selected."; return
        }
        if let scopedOutput { scopedOutput.stopAccessingSecurityScopedResource(); self.scopedOutput = nil }
        destinationDirectory = nil; selectedOutput = nil; receipt = nil; message = nil
        isCapturingOutput = true
        outputTask = Task { [weak self] in
            guard let self else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            do {
                let output = try await coordinator.captureOutputFolder(url)
                await coordinator.releaseOutputFolder()
                try Task.checkCancellation()
                guard acceptingJobs else { throw CancellationError() }
                destinationDirectory = url; selectedOutput = output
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
                await analyzePartitionTable()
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

    func start(signatures: Set<String>? = nil) {
        guard canStart, let sourceImage, let destinationDirectory else { return }
        let jobID = UUID()
        let historyRequest = RecoveryHistoryRecord.request(runID: jobID, isSimulation: isFixture)
        activeJobID = jobID
        isRunning = true; isCancelling = false; progress = nil; receipt = nil; message = nil
        activityObserver(ActivityAdapters.requested(.recovery, runID: jobID,
            observed: ActivityObservation(sessionID: ActivityAdapters.observation.sessionID, date: historyRequest.requested.date)))
        recoveryHistory.observe(historyRequest)
        let allowedKinds = Self.mapSignatures(signatures)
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
                    guard let fixtureResult, let output = selectedOutput else { throw RecoveryFailure.destinationChanged }
                    try checkCompetingAdmission(output)
                    result = try await fixtureResult(jobID, delivery)
                } else {
                    sourceScope = sourceImage.startAccessingSecurityScopedResource()
                    let output = try await coordinator.captureOutputFolder(destinationDirectory)
                    try Task.checkCancellation()
                    try checkCompetingAdmission(output)
                    let request = RecoveryRequest(id: jobID, sourceImage: sourceImage, output: output, allowedKinds: allowedKinds)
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

    private func checkCompetingAdmission(_ output: RecoveryOutputFolder) throws {
        guard !diskOperationBlocksCopy, !existingMountBlocksCopy(), !otherTransferBlocksRecovery() else {
            throw RecoveryFailure.destinationChanged
        }
        if let choice = externalChoice(for: output.mount) {
            guard !blockedVolumes.contains(choice.mount.disk), !blockedPhysicalDisks.contains(choice.physicalDisk) else {
                throw RecoveryFailure.destinationChanged
            }
            activeMount = choice.mount; activePhysicalDisk = choice.physicalDisk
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
        if let scopedOutput { scopedOutput.stopAccessingSecurityScopedResource(); self.scopedOutput = nil }
        await recoveryHistory.stop()
    }

    func beginClosing() {
        isChoosingImage = false
        isChoosingDirectory = false
        guard acceptingJobs else { return }
        acceptingJobs = false
        recoveryHistory.beginClosing(runID: activeJobID)
    }

    func revealResults() async {
        guard acceptingJobs, !isFixture, !isRunning, let receipt else { return }
        do {
            let directory = try await coordinator.validatedDirectory(for: receipt)
            guard NSWorkspace.shared.open(directory) else { throw RecoveryFailure.destinationChanged }
        } catch { message = "The recovery directory changed or is no longer on the recorded mount. Reconnect and inspect the destination before opening it." }
    }

    private static func message(for error: any Error) -> LocalizedStringResource {
        if error is CancellationError { return "Recovery cancelled. Any completed candidates remain in its output directory." }
        return switch error as? RecoveryFailure {
        case .providerUnavailable: "The qualified recovery provider is not installed. Install the matching complete TernDrive build before scanning."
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

    private static func mapSignatures(_ strings: Set<String>?) -> Set<ParallelFileCarver.CarvedFileKind>? {
        guard let strings, !strings.isEmpty else { return nil }
        var kinds = Set<ParallelFileCarver.CarvedFileKind>()
        for s in strings {
            switch s.uppercased() {
            case "JPEG", "JPG": kinds.insert(.jpeg)
            case "PNG": kinds.insert(.png)
            case "PDF": kinds.insert(.pdf)
            case "ZIP", "DOCX", "XLSX", "PPTX": kinds.insert(.zip)
            case "SQLITE", "SQLITE3", "DB": kinds.insert(.sqlite)
            case "MP4", "MOV": kinds.insert(.mp4)
            default: break
            }
        }
        return kinds.isEmpty ? nil : kinds
    }
}
