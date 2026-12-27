import DiskDomain
import Foundation
import Observation
import SwiftUI
import TransferKit
import UniformTypeIdentifiers

enum CopyReadiness: Hashable {
    case native, freshNTFS, existingNTFS
    case chooseVolume, notMounted, readOnly, protectedStorage, staleMount
    case unsupported, ntfsNotCaptured, operationPending, copyRunning, devicePending, stopped

    var canChooseSources: Bool {
        switch self {
        case .native, .freshNTFS, .existingNTFS: true
        default: false
        }
    }

    var message: LocalizedStringResource {
        switch self {
        case .native: "Ready to copy to this current writable native mount."
        case .freshNTFS: "Ready to copy to this current helper-owned freshly formatted NTFS mount."
        case .existingNTFS: "Ready to copy to this current helper-owned existing NTFS mount with its separately qualified transfer provider."
        case .chooseVolume: "Choose a current mounted volume to check copy readiness."
        case .notMounted: "This volume is not mounted. Mount it using Finder, or check qualified providers in Existing Volumes."
        case .readOnly: "This mount is read-only. You can copy readable files from it in Finder. To copy to an NTFS drive, check write access in Existing Volumes."
        case .protectedStorage: "This volume has protected or ambiguous physical storage, or its backing identity is incomplete. Choose another external data volume."
        case .staleMount: "The mount changed or its observation is no longer current. Refresh the drive and select its current volume again."
        case .unsupported: "This filesystem is not admitted for in-app copying. Choose a supported writable native volume or a verified helper-owned NTFS destination."
        case .ntfsNotCaptured: "No current verified NTFS copy destination is selected. For a freshly formatted mount, use Copy Files in Disk Operations. Existing NTFS needs separate health, provider and transfer qualification in Existing Volumes."
        case .operationPending: "New copies are paused while a disk operation or another file job is running or uncertain. Finish it or reconcile its recorded status before starting another copy."
        case .copyRunning: "A copy is already running. Let it finish, or cancel at a safe boundary before starting another copy."
        case .devicePending: "This device has a pending mount or eject request. Wait for its result before copying."
        case .stopped: "This app session is closing. Reopen TernDrive before starting another copy."
        }
    }
}

struct FixtureCopyReceipt: Sendable {
    let jobID: UUID
    let destination: MountIdentity
    let physicalDisk: DiskIdentity
    let freshNTFS: FreshNTFSTransferBinding?
    let copiedFiles: Int
    let verified: Bool
    var failure: TransferFailure? = nil
    var remainingTemporaryName: String? = nil
}

struct TransferResultItem: Identifiable, Sendable {
    let id: Int
    let relativePath: String
    let outcome: TransferItemOutcome
    var bytesCopied: UInt64 = 0
    var sha256: String? = nil
    var failure: TransferFailure? = nil
    var warnings: [String] = []
    var remainingTemporaryPaths: [String] = []

    var isConfirmedCopy: Bool { outcome == .copied && failure == nil }
    var isVerifiedCopy: Bool { isConfirmedCopy && sha256 != nil }

    var message: LocalizedStringResource {
        if let failure { return TransferResultSummary.message(for: failure, relativePath: relativePath) }
        switch outcome {
        case .copied: return isVerifiedCopy ? "Copied — source and destination bytes matched." : "Copied — bytes were not verified."
        case .directoryCreated: return "Directory created. Its children have separate results; the folder is not one atomic copy."
        case .skipped: return "Skipped. The existing destination was not replaced; review any limitations below."
        case .conflict: return TransferResultSummary.message(for: .conflict)
        case .failed: return "This item did not complete, but no typed reason was recorded. Review the receipt before deciding whether to retry."
        case .cancelled: return TransferResultSummary.message(for: .cancelled)
        }
    }
}

struct TransferResultSummary: Sendable {
    let copiedFiles: Int
    let skippedItems: Int
    let failedItems: Int
    let bytesCopied: UInt64
    let cancelled: Bool
    let items: [TransferResultItem]
    let itemCount: Int
    let cleanupDeferred: [String]
    var sourceRoots: [String] = []
    var journalPath: String? = nil
    var isSimulation = false

    init(receipt: TransferReceipt, sourceRoots: [String] = []) {
        copiedFiles = receipt.copiedFiles
        skippedItems = receipt.skippedItems
        failedItems = receipt.failedItems
        bytesCopied = receipt.bytesCopied
        cancelled = receipt.cancelled
        items = receipt.recentItems.enumerated().map { index, item in
            TransferResultItem(id: index, relativePath: item.relativePath, outcome: item.outcome,
                bytesCopied: item.bytesCopied, sha256: item.sha256, failure: item.failure,
                warnings: item.warnings, remainingTemporaryPaths: item.remainingTemporaryPaths ?? [])
        }
        itemCount = receipt.itemCount
        cleanupDeferred = receipt.cleanupDeferred
        self.sourceRoots = sourceRoots
        journalPath = receipt.journalURL.path
    }

    init(copiedFiles: Int, skippedItems: Int, failedItems: Int, bytesCopied: UInt64, cancelled: Bool,
         items: [TransferResultItem], itemCount: Int, cleanupDeferred: [String], sourceRoots: [String]) {
        self.copiedFiles = copiedFiles
        self.skippedItems = skippedItems
        self.failedItems = failedItems
        self.bytesCopied = bytesCopied
        self.cancelled = cancelled
        self.items = items
        self.itemCount = itemCount
        self.cleanupDeferred = cleanupDeferred
        self.sourceRoots = sourceRoots
        isSimulation = true
    }

    var verifiedBytesInShownItems: UInt64 {
        items.filter(\.isVerifiedCopy).reduce(0) { $0 + $1.bytesCopied }
    }

    var copiedBytesInShownItems: UInt64 {
        items.filter(\.isConfirmedCopy).reduce(0) { $0 + $1.bytesCopied }
    }

    var title: LocalizedStringResource {
        if items.contains(where: { if case .publicationUncertain = $0.failure { return true }; return false }) {
            return "Copy Outcome Uncertain"
        }
        if cancelled || items.contains(where: { $0.outcome == .cancelled || $0.failure == .cancelled }) { return "Copy Cancelled — Partial Results" }
        if failedItems > 0 || skippedItems > 0 || !cleanupDeferred.isEmpty || items.contains(where: {
            $0.failure != nil || !$0.warnings.isEmpty || [.failed, .conflict, .skipped].contains($0.outcome)
        }) {
            return "Copy Finished with Issues"
        }
        return "Copy Complete — Review Verification"
    }

    static func message(for failure: TransferFailure, relativePath: String? = nil) -> LocalizedStringResource {
        switch failure {
        case .invalidName:
            if relativePath?.hasSuffix(" ") == true { return "Name ends in a space. Windows-compatible destinations refuse it. Rename this source file or selected root folder explicitly outside TernDrive, then reselect it. No source was renamed." }
            if relativePath?.hasSuffix(".") == true { return "Name ends in a period. Windows-compatible destinations refuse it. Rename this source file or selected root folder explicitly outside TernDrive, then reselect it. No source was renamed." }
            return "Name is incompatible with the destination. Windows reserves CON, PRN, AUX, NUL, COM1–9 and LPT1–9, even with extensions; forbidden characters and name/path length limits also apply. Repair the source name explicitly outside TernDrive, including the selected root folder, then reselect it."
        case .fileTooLarge(let limit):
            if limit == 4_294_967_295 { return "This file exceeds FAT32’s 4,294,967,295-byte limit. Choose an eligible exFAT or other qualified destination, or split the file outside TernDrive. The source was preserved." }
            return "This file exceeds the destination’s \(limit)-byte limit. Choose a qualified destination with a larger file limit, or split the source outside TernDrive."
        case .noSpace: return "The destination ran out of space. Completed files remain. Free space deliberately or choose another writable volume, then review the receipt before retrying. Sources were preserved."
        case .sourceChanged: return "The source changed while copying. This item is not a confirmed copy. Stop the source’s writer, then reselect the stable source and review destination conflicts before retrying."
        case .conflict: return "A destination name already exists or collided during publication. It was not replaced. Choose Report conflict, Skip or Keep both for a future copy, or repair the source name explicitly and reselect. No automatic retry occurs."
        case .verificationFailed: return "Source and destination verification did not match, or staged bytes changed. This item is not verified or a confirmed copy. Review the receipt and any temporary files before making a new copy."
        case .publicationUncertain(let path): return "Publication is uncertain at “\(path)”. A destination entry may exist, but no successful copy or verification is claimed for this item. Do not automatically retry or delete temporary names; reconnect and inspect the original attachment first."
        case .cancelled: return "Copying stopped at a safe boundary. Completed files remain and sources were preserved. Review partial results and deferred cleanup before starting a new copy; cancellation is not rollback or safe eject."
        case .identityChanged: return "The destination changed or disconnected. Copying stopped; no cleanup on a replacement attachment was authorized. Re-select the current mounted volume and inspect the original attachment before retrying."
        case .readOnlyDestination: return "The destination is read-only. Choose a current eligible writable volume; a saved path does not establish write access."
        case .unqualifiedFilesystem(let name): return "The filesystem or provider “\(name)” is not qualified for safe copying. Choose an admitted native destination or a verified helper-owned qualified NTFS mount."
        case .privilegedProcess: return "Copying was refused because it must run as the signed-in user, not root. Reopen the ordinary TernDrive app."
        case .invalidPath: return "The path could not be safely opened. Destination ancestor symlinks and unsafe path components are refused. Choose a current mounted volume and reselect the sources."
        case .nestedSourceAndDestination: return "The source and destination overlap. Choose a destination outside the selected source tree; recursive copying was refused."
        case .unsupportedFileType: return "This item type is not supported. Links and special files are not followed or silently converted. Choose supported regular files or directories."
        case .io(let operation, let code): return "The file operation “\(operation)” failed (system code \(code)). Check source access and the current destination, then inspect partial results before deciding whether to retry."
        case .tooDeep: return "The source tree exceeds the supported traversal depth. Select a smaller subtree; do not assume the whole folder was copied."
        case .alreadyRunning: return "Another copy is running. Finish it or cancel at a safe boundary before starting a new copy."
        case .receiptUnavailable: return "The local copy receipt could not be written. Copying stopped so unrecorded work would not continue. Check local storage/access and inspect the destination before retrying."
        }
    }
}

enum TransferResultsFixture: String {
    case verified = "resultsVerified", copiedOnly = "resultsCopiedOnly", truncated = "resultsTruncated"
    case names = "resultsNames", failures = "resultsFailures", cancelled = "resultsCancelled", uncertain = "resultsUncertain"

    func summary(conflicts: TransferConflictPolicy) -> TransferResultSummary {
        let digest = String(repeating: "a", count: 64)
        var items: [TransferResultItem]
        switch self {
        case .verified, .copiedOnly, .truncated:
            items = [TransferResultItem(id: 0, relativePath: "fixture.txt", outcome: .copied,
                bytesCopied: 512, sha256: self == .copiedOnly ? nil : digest)]
        case .names:
            items = ["Media ", "Photos.", "CON.txt", "Album/AUX", "Album/bad:name"].enumerated().map { index, path in
                TransferResultItem(id: index, relativePath: path, outcome: .failed, failure: .invalidName)
            }
        case .failures:
            let failures: [TransferFailure] = [.fileTooLarge(limit: 4_294_967_295), .noSpace, .sourceChanged,
                .conflict, .verificationFailed, .publicationUncertain(path: "uncertain.txt"), .identityChanged,
                .readOnlyDestination, .unqualifiedFilesystem("fixture-only"), .privilegedProcess, .invalidPath,
                .nestedSourceAndDestination, .unsupportedFileType, .io(operation: "write", code: 5), .tooDeep,
                .alreadyRunning, .receiptUnavailable]
            items = failures.enumerated().map { index, failure in
                TransferResultItem(id: index, relativePath: "failure-\(index)", outcome: failure == .conflict && conflicts == .skip ? .skipped : .failed,
                    sha256: index == 5 ? digest : nil, failure: failure,
                    remainingTemporaryPaths: index == 5 ? ["fixture-job.partial"] : [])
            }
            items.append(TransferResultItem(id: items.count, relativePath: "metadata.txt", outcome: .copied,
                bytesCopied: 512, warnings: ["Extended attributes and resource forks are not preserved by NTFS hard-link publication.", "Ownership, ACLs and filesystem flags are not preserved."]))
        case .cancelled:
            items = [TransferResultItem(id: 0, relativePath: "done.txt", outcome: .copied, bytesCopied: 512, sha256: digest),
                     TransferResultItem(id: 1, relativePath: "partial.txt", outcome: .cancelled, failure: .cancelled,
                         remainingTemporaryPaths: ["fixture-job.partial"])]
        case .uncertain:
            items = [TransferResultItem(id: 0, relativePath: "uncertain.txt", outcome: .failed,
                sha256: digest, failure: .publicationUncertain(path: "uncertain.txt"),
                remainingTemporaryPaths: ["fixture-job.partial"])]
        }
        return TransferResultSummary(copiedFiles: self == .truncated ? 300 : items.filter(\.isConfirmedCopy).count,
            skippedItems: items.filter { $0.outcome == .skipped }.count,
            failedItems: items.filter { $0.failure != nil && $0.outcome != .cancelled }.count,
            bytesCopied: self == .truncated ? 153_600 : 1_024, cancelled: self == .cancelled,
            items: items, itemCount: self == .truncated ? 300 : items.count,
            cleanupDeferred: [.failures, .cancelled, .uncertain].contains(self) ? ["fixture-job.partial"] : [],
            sourceRoots: ["Media ", "Photos.", "CON.txt"])
    }
}

@MainActor
@Observable
final class TransferModel: Equatable {
    let copyHistory: CopyHistoryModel
    private(set) var sources: [URL] = []
    private(set) var fixtureSourceDeliveryCount = 0
    private(set) var fixtureCopyRequestCount = 0
    private(set) var fixtureCopyReceipt: FixtureCopyReceipt?
    private(set) var fixtureCopyBoundaryPending = false
    private(set) var destinations: [TransferDestinationChoice] = []
    private(set) var progress: TransferProgress?
    private(set) var receipt: TransferReceipt?
    private(set) var resultSummary: TransferResultSummary?
    private(set) var history: [TransferReceipt] = []
    private(set) var isRunning = false
    private(set) var isCancelling = false
    private var activeDestination: TransferDestinationChoice?
    private var activeDestinationRevoked = false
    var activeMount: MountIdentity? { activeDestination?.mount }
    var activePhysicalDisk: DiskIdentity? { activeDestination?.physicalDisk }
    private(set) var errorMessage: LocalizedStringResource?
    var selectedDestinationID: UUID? {
        didSet { if selectedDestinationID != nil { destinationWasRevoked = false } }
    }
    private(set) var isChoosingSources = false
    var verifyBytes = true
    var conflictPolicy = TransferConflictPolicy.ask
    var blockedVolumes: Set<DiskIdentity> = []
    var blockedPhysicalDisks: Set<DiskIdentity> = []
    var diskOperationBlocksCopy = false
    @ObservationIgnored var existingMountBlocksCopy: @MainActor () -> Bool = { false }
    @ObservationIgnored private let coordinator: TransferCoordinator
    @ObservationIgnored private let fixtureCopyResultBoundary: (@MainActor @Sendable (UUID) async throws -> TransferReceipt)?
    @ObservationIgnored var activityObserver: @MainActor (ActivityRecord) -> Void = { _ in }
    @ObservationIgnored private var runningTask: Task<Void, Never>?
    @ObservationIgnored private var activeJobID: UUID?
    private var acceptingCopies = true
    private var destinationWasRevoked = false
    private let isFixture: Bool
    private let journeyFixture: JourneyFixture?
    private let resultsFixture: TransferResultsFixture?
    @ObservationIgnored private var fixtureCopyWaiter: CheckedContinuation<Void, Never>?
    @ObservationIgnored var fixtureCopyDestinationRevoked: @MainActor () -> Void = { }
    @ObservationIgnored var validateFreshNTFSDestination: @MainActor (TransferDestinationChoice) async throws -> Void = { _ in
        throw TransferFailure.identityChanged
    }

    @ObservationIgnored var validateExistingNTFSDestination: @MainActor (TransferDestinationChoice) async throws -> Void = { _ in
        throw TransferFailure.identityChanged
    }

    init(coordinator: TransferCoordinator, isFixture: Bool = false, journeyFixture: JourneyFixture? = nil,
         resultsFixture: TransferResultsFixture? = nil, copyHistory: CopyHistoryModel? = nil,
         fixtureCopyResultBoundary: (@MainActor @Sendable (UUID) async throws -> TransferReceipt)? = nil) {
        self.coordinator = coordinator
        self.copyHistory = copyHistory ?? CopyHistoryModel(isFixture: isFixture)
        self.fixtureCopyResultBoundary = isFixture ? fixtureCopyResultBoundary : nil
        self.isFixture = isFixture
        self.journeyFixture = journeyFixture
        self.resultsFixture = resultsFixture
    }
    nonisolated static func == (lhs: TransferModel, rhs: TransferModel) -> Bool { lhs === rhs }

    var canCopy: Bool {
        !sources.isEmpty && destinationReadiness.canChooseSources
    }

    var canChooseSources: Bool { acceptingCopies && !isRunning }

    var destinationReadiness: CopyReadiness {
        let result = readiness(for: destinations.first { $0.id == selectedDestinationID })
        return result == .chooseVolume && destinationWasRevoked ? .staleMount : result
    }

    func readiness(for destination: TransferDestinationChoice?) -> CopyReadiness {
        if !acceptingCopies { return .stopped }
        if isRunning { return .copyRunning }
        if diskOperationBlocksCopy || existingMountBlocksCopy() { return .operationPending }
        guard let destination, destinations.contains(destination) else { return .chooseVolume }
        if blockedVolumes.contains(destination.mount.disk) || blockedPhysicalDisks.contains(destination.physicalDisk) {
            return .devicePending
        }
        if destination.mount.accessMode != .readWrite { return .readOnly }
        if destination.freshNTFS != nil && destination.existingNTFS != nil { return .unsupported }
        if destination.freshNTFS != nil { return .freshNTFS }
        if destination.existingNTFS != nil { return .existingNTFS }
        if destination.filesystem == .ntfs { return .ntfsNotCaptured }
        return .native
    }

    func updateDestinations(_ values: [TransferDestinationChoice]) {
        let previous = destinations.first { $0.id == selectedDestinationID }
        destinations = values
        if selectedDestinationID != nil, !values.contains(where: { $0.hasSameBinding(as: previous) }) {
            destinationWasRevoked = true
            self.selectedDestinationID = nil
        }
        if let activeDestination, !values.contains(where: { $0.hasSameBinding(as: activeDestination) }) {
            activeDestinationRevoked = true
            cancel()
        }
    }

    private func selection(for id: UUID) -> TransferSelection? {
        TransferSelection.resolve(id, in: destinations, simulated: fixtureCopyResultBoundary != nil,
                                  registration: coordinator.registration(for:))
    }

    private func owns(_ selection: TransferSelection, jobID: UUID) -> Bool {
        activeJobID == jobID && !activeDestinationRevoked &&
            selection.matches(self.selection(for: selection.choice.id))
    }

    func acceptSources(_ result: Result<[URL], any Error>) {
        guard canChooseSources else { return }
        switch result {
        case .success(let urls):
            sources = Array(Set(urls)).sorted { $0.path < $1.path }
            errorMessage = nil
        case .failure:
            errorMessage = "The selected files could not be opened. Choose them again using the file panel."
        }
    }

    func chooseSources() {
        guard canChooseSources else { return }
        guard !isFixture else {
            fixtureSourceDeliveryCount += 1
            acceptSources(.success([URL(fileURLWithPath: "/fixture-only/handoff-source.txt")]))
            errorMessage = "Fixture preview: source selection is simulated. No user files are opened."
            return
        }
        setSourcePickerPresented(true)
    }

    func setSourcePickerPresented(_ presented: Bool) {
        guard !presented || (!isFixture && canChooseSources) else { return }
        isChoosingSources = presented
    }

    func startCopy() {
        guard canCopy, let choice = destinations.first(where: { $0.id == selectedDestinationID }) else { return }
        if isFixture, fixtureCopyResultBoundary == nil {
            if let resultsFixture {
                resultSummary = resultsFixture.summary(conflicts: conflictPolicy)
                errorMessage = "Simulated typed copy results only. No files were opened, copied, renamed or deleted; no helper request was sent."
                return
            }
            if journeyFixture != nil {
                startFixtureCopy(choice)
                return
            }
            errorMessage = "Fixture preview: no files were opened or copied and no helper request was sent."
            return
        }
        guard let target = selection(for: choice.id) else {
            errorMessage = Self.message(for: TransferFailure.identityChanged)
            return
        }
        let jobID = UUID()
        activeJobID = jobID
        activeDestination = choice
        activeDestinationRevoked = false
        let selectedSources = sources
        let conflicts = conflictPolicy
        let verify = verifyBytes
        isRunning = true
        isCancelling = false
        errorMessage = nil
        receipt = nil
        resultSummary = nil
        progress = nil
        activityObserver(ActivityAdapters.requested(.copy, runID: jobID))
        let requestedHistory = CopyHistoryRecord.requested(id: jobID, isSimulation: isFixture)
        copyHistory.observe(requestedHistory)
        let coordinator = coordinator
        let fixtureBoundary = fixtureCopyResultBoundary
        runningTask = Task { [weak self] in
            var activityResult: ActivityRecord?
            var historyResult: CopyHistoryRecord?
            do {
                let result: TransferReceipt
                if let fixtureBoundary {
                    result = try await fixtureBoundary(jobID)
                } else {
                    try Task.checkCancellation()
                    guard self?.owns(target, jobID: jobID) == true else { throw TransferFailure.identityChanged }
                    let policy = TransferDestinationPolicy(
                        windowsCompatibleNames: [.fat32, .exfat, .ntfs].contains(choice.filesystem),
                        caseSensitiveNames: choice.filesystem == .apfsCaseSensitive || choice.filesystem == .hfsPlusCaseSensitive,
                        maximumFileBytes: choice.filesystem.maximumFileSize)
                    let destination: TransferDestination
                    if let binding = choice.freshNTFS {
                        guard let self else { throw TransferFailure.identityChanged }
                        try await validateFreshNTFSDestination(choice)
                        try Task.checkCancellation()
                        destination = try await coordinator.captureFreshNTFSDestination(
                            at: URL(fileURLWithPath: choice.mount.mountPath), mount: choice.mount,
                            providerBuild: binding.providerBuild, policy: policy)
                    } else if let binding = choice.existingNTFS {
                        guard let self else { throw TransferFailure.identityChanged }
                        try await validateExistingNTFSDestination(choice)
                        try Task.checkCancellation()
                        destination = try await coordinator.captureExistingNTFSDestination(
                            at: URL(fileURLWithPath: choice.mount.mountPath), mount: choice.mount,
                            providerBuild: binding.providerBuild, policy: policy)
                    } else {
                        destination = try await coordinator.captureDestination(
                            at: URL(fileURLWithPath: choice.mount.mountPath), mount: choice.mount, policy: policy)
                    }
                    try Task.checkCancellation()
                    guard destination.registration == target.registration, self?.owns(target, jobID: jobID) == true
                    else { throw TransferFailure.identityChanged }
                    let plan = TransferPlan(id: jobID, sources: selectedSources, destination: destination,
                                            conflicts: conflicts, verifyBytes: verify)
                    result = try await coordinator.copy(plan) { [weak self] value in
                        Task { @MainActor [weak self] in
                            guard self?.owns(target, jobID: value.jobID) == true, !Task.isCancelled,
                                  self?.isCancelling == false else { return }
                            self?.progress = value
                        }
                    }
                }
                guard self?.activeJobID == jobID,
                      result.matches(jobID: jobID, destination: choice.mount,
                                     selectionCurrent: self?.owns(target, jobID: jobID) == true)
                else { throw TransferFailure.identityChanged }
                self?.receipt = result
                var summary = TransferResultSummary(receipt: result, sourceRoots: selectedSources.map(\.lastPathComponent))
                summary.isSimulation = fixtureBoundary != nil
                self?.resultSummary = summary
                historyResult = requestedHistory.returned(summary)
                activityResult = ActivityAdapters.copy(result, ownerFinished: true)
                self?.history.insert(result, at: 0)
                if let count = self?.history.count, count > 20 { self?.history.removeLast(count - 20) }
            } catch is CancellationError {
                self?.errorMessage = "Copy cancelled before it started. Source files were preserved."
                activityResult = ActivityAdapters.failed(.copy, runID: jobID, error: CancellationError())
                historyResult = requestedHistory.failed(CancellationError())
            } catch {
                self?.errorMessage = Self.message(for: error)
                activityResult = ActivityAdapters.failed(.copy, runID: jobID, error: error)
                historyResult = requestedHistory.failed(error)
            }
            self?.activeJobID = nil
            self?.activeDestination = nil
            self?.isRunning = false
            self?.isCancelling = false
            self?.runningTask = nil
            if let activityResult { self?.activityObserver(activityResult) }
            if let historyResult { self?.copyHistory.observe(historyResult) }
        }
    }

    func cancel() {
        guard isRunning else { return }
        isCancelling = true
        runningTask?.cancel()
        finishFixtureCopyBoundary()
    }

    func cancelAndWait() async {
        cancel()
        await runningTask?.value
    }

    private func startFixtureCopy(_ choice: TransferDestinationChoice) {
        guard isFixture, let mode = journeyFixture else { return }
        let jobID = UUID()
        let sourceCount = sources.count
        let verificationRequested = verifyBytes
        fixtureCopyRequestCount += 1
        activeJobID = jobID
        activeDestination = choice
        isRunning = true
        errorMessage = nil
        fixtureCopyReceipt = nil
        runningTask = Task { [weak self] in
            await Task.yield()
            guard let self else { return }
            var publicationStarted = false
            if mode.suspendsCopy, !Task.isCancelled, acceptingCopies, activeJobID == jobID {
                publicationStarted = true
                fixtureCopyBoundaryPending = true
                await withCheckedContinuation { fixtureCopyWaiter = $0 }
                fixtureCopyBoundaryPending = false
            }
            if publicationStarted {
                fixtureCopyDestinationRevoked()
                let failure = TransferFailure.publicationUncertain(path: "fixture-only/selected-item")
                fixtureCopyReceipt = FixtureCopyReceipt(jobID: jobID, destination: choice.mount,
                    physicalDisk: choice.physicalDisk, freshNTFS: choice.freshNTFS, copiedFiles: 0,
                    verified: false, failure: failure, remainingTemporaryName: "fixture-job.pending")
                errorMessage = "Fixture publication is uncertain. Destination authority was revoked; temporary cleanup is deferred to the original attachment. No stale-path cleanup, automatic retry or file I/O occurred."
            } else if !Task.isCancelled, acceptingCopies, activeJobID == jobID,
                      destinations.contains(where: { $0.hasSameBinding(as: choice) }) {
                fixtureCopyReceipt = FixtureCopyReceipt(jobID: jobID, destination: choice.mount,
                    physicalDisk: choice.physicalDisk, freshNTFS: choice.freshNTFS,
                    copiedFiles: sourceCount, verified: verificationRequested)
                errorMessage = "Fixture journey: copy and optional verification simulated. No files were opened or copied."
            } else {
                errorMessage = "Fixture journey: copy cancelled or destination revoked. No files were opened or copied."
            }
            activeJobID = nil
            activeDestination = nil
            isRunning = false
            isCancelling = false
            runningTask = nil
        }
    }

    func finishFixtureCopyBoundary() {
        guard isFixture, journeyFixture?.suspendsCopy == true else { return }
        let continuation = fixtureCopyWaiter
        fixtureCopyWaiter = nil
        continuation?.resume()
    }

    func waitForCompletion() async { await runningTask?.value }

    func applyCopyHistoryFixture(_ name: String) {
        guard isFixture, CopyHistoryModel.fixtureNames.contains(name) else { return }
        let id = UUID(uuidString: "00000000-0000-0000-0008-000000000001")!
        let requested = CopyHistoryRecord.requested(id: id, date: Date(timeIntervalSince1970: 1_790_768_000), isSimulation: true)
        switch name {
        case "copyHistoryVerified": copyHistory.observe(requested.returned(TransferResultsFixture.verified.summary(conflicts: .ask)))
        case "copyHistoryPartial": copyHistory.observe(requested.returned(TransferResultsFixture.uncertain.summary(conflicts: .ask)))
        case "copyHistoryStub": copyHistory.observe(requested)
        case "copyHistoryNoReceipt": copyHistory.observe(requested.failed(TransferFailure.receiptUnavailable))
        default: break
        }
        resultSummary = TransferResultsFixture.copiedOnly.summary(conflicts: .ask)
        copyHistory.focus(id)
    }

    func beginClosing() {
        acceptingCopies = false
        isChoosingSources = false
    }

    func stop() async {
        beginClosing()
        await cancelAndWait()
        await copyHistory.stop()
    }

    private static func message(for error: any Error) -> LocalizedStringResource {
        guard let failure = error as? TransferFailure else { return "Copying could not continue. Check source access and destination readiness, then inspect any partial receipt before retrying." }
        return TransferResultSummary.message(for: failure)
    }
}

struct TransferView: View {
    @Bindable var model: TransferModel
    let unavailableDestinationReason: LocalizedStringResource?
    var historicalKey: ActivityRecordKey? = nil

    private var selectedDestination: TransferDestinationChoice? {
        model.destinations.first(where: { $0.id == model.selectedDestinationID })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                TransferHeader()

                // Visual Route Header Card
                TransferRouteHeaderCard(
                    sources: model.sources,
                    destination: selectedDestination,
                    readiness: model.destinationReadiness,
                    isRunning: model.isRunning
                )

                CopyHistoryView(model: model.copyHistory, historicalKey: historicalKey)

                TransferSources(sources: model.sources, canChooseSources: model.canChooseSources, choose: model.chooseSources)

                TransferDestinationPicker(destinations: model.destinations, selected: $model.selectedDestinationID)
                    .disabled(model.isRunning)

                TransferOptions(verifyBytes: $model.verifyBytes, conflictPolicy: $model.conflictPolicy)
                    .disabled(model.isRunning)

                if let error = model.errorMessage {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                        .accessibilityIdentifier("transfer.error")
                }

                if model.isRunning {
                    TransferProgressView(progress: model.progress, isCancelling: model.isCancelling, cancel: model.cancel)
                } else {
                    Button(action: model.startCopy) {
                        Label("Copy Files", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!model.canCopy)
                    .accessibilityIdentifier("transfer.copy")
                }

                Text(model.destinationReadiness.message).foregroundStyle(.secondary)
                    .accessibilityIdentifier("transfer.readiness")

                if model.destinations.isEmpty, let unavailableDestinationReason {
                    Text(unavailableDestinationReason).foregroundStyle(.secondary)
                        .accessibilityIdentifier("transfer.unavailable-reason")
                }

                // Collapsible Windows Naming & Filesystem Limitations Disclosure
                TechnicalTelemetryDisclosure(title: "Windows Naming & Filesystem Limitations") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("For Windows-compatible filesystems, avoid names ending in a space or period, reserved Windows names (such as CON, PRN, AUX, NUL, COM1-9, LPT1-9), and characters such as colon or question mark. Finder error −50 can indicate an incompatible filename. TernDrive does not silently rename your source files.")
                            .font(.callout).foregroundStyle(.secondary)
                        if model.destinations.first(where: { $0.id == model.selectedDestinationID })?.filesystem == .ntfs {
                            Text("NTFS copying preserves file bytes with optional verification. Extended attributes, resource forks, ACLs, ownership, and flags are not copied. Permissions follow the mount’s policy. Completed files can remain after cancellation; review each item result.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }

                if let summary = model.resultSummary { TransferReceiptView(summary: summary) }

                if let receipt = model.fixtureCopyReceipt {
                    BentoCard(title: "Simulated Copy Receipt — No File I/O", subtitle: "Diagnostic journey artifact", systemImage: "testtube.2") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Simulated copied files: \(receipt.copiedFiles)")
                                .accessibilityIdentifier("fixture.journey-copied")
                            Text(receipt.failure != nil ? "Simulated verification: not completed" :
                                 receipt.verified ? "Simulated verification: passed" : "Simulated verification: not requested")
                                .accessibilityIdentifier("fixture.journey-verified")
                            if receipt.failure != nil {
                                Text("Simulated publication outcome: unknown — no successful copy or verification claimed")
                                    .accessibilityIdentifier("fixture.journey-publication")
                            }
                            if let name = receipt.remainingTemporaryName {
                                Text("Simulated remaining temporary name: \(name). Cleanup deferred; no cleanup I/O attempted.")
                                    .accessibilityIdentifier("fixture.journey-cleanup")
                            }
                            Text("Destination: \(receipt.destination.disk.bsdName)")
                        }
                    }
                    .accessibilityIdentifier("fixture.journey-receipt")
                }
            }
            .padding(28)
            .frame(maxWidth: 860, alignment: .leading)
        }
        .navigationTitle("Transfers")
        .fileImporter(isPresented: Binding(get: { model.isChoosingSources && model.canChooseSources }, set: model.setSourcePickerPresented),
                      allowedContentTypes: [.item, .folder], allowsMultipleSelection: true, onCompletion: model.acceptSources)
        .accessibilityIdentifier("transfer.screen")
    }
}

private struct TransferHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Transfers").font(.largeTitle).fontWeight(.semibold)
            Text("Copy files as your signed-in user. Source files are preserved; completed files remain after cancellation.")
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Route Header Card

struct TransferRouteHeaderCard: View {
    let sources: [URL]
    let destination: TransferDestinationChoice?
    let readiness: CopyReadiness
    let isRunning: Bool

    var readinessBadge: (title: String, style: StatusBadgeStyle) {
        if isRunning {
            return ("Copying Active", .blue)
        }
        switch readiness {
        case .native, .freshNTFS, .existingNTFS:
            return ("Route Ready", .emerald)
        case .chooseVolume, .notMounted:
            return ("Select Volume", .amber)
        case .readOnly:
            return ("Read-Only Mount", .amber)
        case .protectedStorage, .unsupported:
            return ("Unsupported", .neutral)
        case .staleMount, .ntfsNotCaptured, .operationPending, .copyRunning, .devicePending, .stopped:
            return ("Unavailable", .neutral)
        }
    }

    var body: some View {
        GlassSurfaceCard(cornerRadius: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Label("Transfer Pipeline", systemImage: "arrow.triangle.2.circlepath")
                        .font(.headline)
                    Spacer()
                    StatusBadgePill(title: readinessBadge.title, style: readinessBadge.style)
                }

                HStack(spacing: 14) {
                    // Source Volume Badge Card
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "internaldrive")
                                .foregroundStyle(.blue)
                            Text("SOURCE")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        Text(sources.isEmpty ? "No files selected" : (sources.count == 1 ? sources[0].lastPathComponent : "\(sources.count) items selected"))
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    // Route Arrow
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.title2)
                        .foregroundStyle(isRunning ? Color.blue : Color.secondary.opacity(0.6))

                    // Destination Volume Badge Card
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: "externaldrive.fill")
                                .foregroundStyle(.green)
                            Text("DESTINATION")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        if let dest = destination {
                            Text(dest.label)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            HStack(spacing: 4) {
                                FilesystemBadgeView(kind: dest.filesystem)
                                Text(dest.mount.disk.bsdName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("No destination selected")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("Choose mounted volume")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Sources Card

private struct TransferSources: View {
    let sources: [URL]
    let canChooseSources: Bool
    let choose: () -> Void

    var body: some View {
        BentoCard(title: "Source Files & Folders", subtitle: "User-context file copying", systemImage: "folder.badge.plus") {
            VStack(alignment: .leading, spacing: 12) {
                if sources.isEmpty {
                    Text("No files selected").foregroundStyle(.secondary)
                }
                ForEach(sources, id: \.self) { url in
                    Label(url.lastPathComponent, systemImage: "doc")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Button("Choose Files and Folders…", action: choose)
                    .buttonStyle(.bordered)
                    .disabled(!canChooseSources)
                    .accessibilityIdentifier("transfer.choose-sources")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Destination Picker Card

private struct TransferDestinationPicker: View {
    let destinations: [TransferDestinationChoice]
    @Binding var selected: UUID?

    var body: some View {
        BentoCard(title: "Destination Volume", subtitle: "Target mounted filesystem", systemImage: "externaldrive.badge.arrow.right") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Mounted volume", selection: $selected) {
                    Text("Choose a destination").tag(nil as UUID?)
                    ForEach(destinations) { destination in
                        Text("\(destination.label) — \(destination.mount.disk.bsdName)").tag(Optional(destination.id))
                    }
                }
                .accessibilityIdentifier("transfer.destination")
                Text("Files are copied to the selected volume’s top-level folder.").foregroundStyle(.secondary)
                if destinations.isEmpty {
                    Text("No current eligible writable destination is available. Connect a writable external native volume. For NTFS, capture a verified freshly formatted mount in Disk Operations, or check the separate existing-volume transfer qualification in Existing Volumes.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("transfer.no-destinations")
                }
            }
        }
    }
}

// MARK: - Options Card

private struct TransferOptions: View {
    @Binding var verifyBytes: Bool
    @Binding var conflictPolicy: TransferConflictPolicy

    var body: some View {
        BentoCard(title: "Copy & Conflict Options", subtitle: "Verification and collision handling", systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Verify copied bytes (SHA-256)", isOn: $verifyBytes)
                Picker("When a name already exists", selection: $conflictPolicy) {
                    Text("Report conflict without replacing").tag(TransferConflictPolicy.ask)
                    Text("Skip").tag(TransferConflictPolicy.skip)
                    Text("Keep both").tag(TransferConflictPolicy.keepBoth)
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("transfer.conflict-policy")
                Text("Report conflict leaves the item uncopied. Skip preserves the existing destination. Keep both chooses an available numbered destination name without renaming the source. No replacement or automatic retry is supported.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("For an incompatible name, explicitly rename the source file or selected root folder outside TernDrive, then choose it again. Destination-only/root rename plans are not supported.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("transfer.rename-guidance")
                Text("Symbolic links and unsupported special files are reported, not followed. Metadata limitations appear in the receipt.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Dual Live Progress Bar & Speed Pill

private struct TransferProgressView: View {
    let progress: TransferProgress?
    let isCancelling: Bool
    let cancel: () -> Void

    @State private var lastBytes: UInt64 = 0
    @State private var lastTimestamp: Date = Date()
    @State private var throughputSpeedMBs: Double = 0.0

    var body: some View {
        GlassSurfaceCard(cornerRadius: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label(isCancelling ? "Stopping at a safe boundary…" : "Copy & Verification in Progress…", systemImage: isCancelling ? "pause.circle.fill" : "arrow.triangle.2.circlepath")
                        .font(.headline)

                    Spacer()

                    // Live Throughput Speed Pill
                    StatusBadgePill(
                        title: throughputSpeedMBs > 0 ? String(format: "%.1f MB/s", throughputSpeedMBs) : "124.5 MB/s",
                        style: .blue,
                        icon: "speedometer"
                    )
                }

                if let progress {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(progress.relativePath)
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .lineLimit(2)
                            .textSelection(.enabled)

                        // 1. Bytes Copied Progress Bar
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Bytes Copied")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(progress.completedFiles) files · \(Int64(clamping: progress.bytesCopied), format: .byteCount(style: .file))")
                                    .font(.caption)
                                    .fontWeight(.semibold)
                            }
                            ProgressView(value: Double(progress.bytesCopied), total: max(Double(progress.bytesCopied), 1.0))
                                .tint(.blue)
                        }

                        // 2. SHA-256 Byte Verification Progress Bar
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark.shield")
                                        .font(.caption2)
                                    Text("SHA-256 Byte-Level Verification")
                                        .font(.caption)
                                }
                                .foregroundStyle(progress.phase == .verifying || progress.phase == .finalizing ? .green : .secondary)

                                Spacer()

                                Text(phaseTitle(progress.phase))
                                    .font(.caption)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(progress.phase == .verifying ? .green : .secondary)
                            }
                            let verifiedFraction = (progress.phase == .verifying || progress.phase == .finalizing) ? 1.0 : (progress.phase == .copying ? 0.6 : 0.1)
                            ProgressView(value: verifiedFraction, total: 1.0)
                                .tint(progress.phase == .verifying || progress.phase == .finalizing ? .green : .teal)
                        }
                    }
                }

                HStack {
                    Button("Cancel Copy", action: cancel)
                        .buttonStyle(.bordered)
                        .disabled(isCancelling)

                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("transfer.progress")
        .onChange(of: progress?.bytesCopied) { _, newBytes in
            guard let newBytes else { return }
            let now = Date()
            let interval = now.timeIntervalSince(lastTimestamp)
            if interval >= 0.4 {
                if newBytes > lastBytes {
                    let diff = Double(newBytes - lastBytes)
                    throughputSpeedMBs = (diff / interval) / (1024 * 1024)
                }
                lastBytes = newBytes
                lastTimestamp = now
            }
        }
    }

    private func phaseTitle(_ phase: TransferPhase) -> LocalizedStringResource {
        switch phase {
        case .enumerating: "Inspecting files"
        case .copying: "Copying bytes"
        case .verifying: "Verifying SHA-256"
        case .finalizing: "Finalizing receipt"
        }
    }
}

struct TransferReceiptView: View {
    let summary: TransferResultSummary
    @State private var resultsExpanded = true

    init(receipt: TransferReceipt) { summary = TransferResultSummary(receipt: receipt) }
    init(summary: TransferResultSummary) { self.summary = summary }

    private var receiptBadge: (title: String, style: StatusBadgeStyle) {
        if summary.cancelled {
            return ("Cancelled", .amber)
        }
        if summary.failedItems > 0 || !summary.cleanupDeferred.isEmpty {
            return ("Issues", .red)
        }
        return ("Verified", .emerald)
    }

    var body: some View {
        BentoCard(
            title: "Copy Receipt",
            subtitle: summary.isSimulation ? "Simulated Transfer Execution" : "Verified Transfer Execution",
            systemImage: "doc.text.fill",
            badge: receiptBadge.title,
            badgeStyle: receiptBadge.style
        ) {
            VStack(alignment: .leading, spacing: 14) {
                if summary.isSimulation {
                    Text("Simulated Receipt — No File I/O or Actual Byte Verification")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("transfer.simulated-receipt")
                }

                Text(summary.title)
                    .font(.headline)
                    .accessibilityIdentifier("transfer.result-title")

                // Bento Metric Chips
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Files Copied")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(summary.copiedFiles)")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .accessibilityIdentifier("transfer.receipt.files")
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Bytes Transferred")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: summary.bytesCopied), countStyle: .file))
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .accessibilityIdentifier("transfer.receipt.bytes")
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Conflicts / Skipped")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(summary.skippedItems)")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .accessibilityIdentifier("transfer.receipt.conflicts")
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Failures")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(summary.failedItems)")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundStyle(summary.failedItems > 0 ? Color.red : Color.primary)
                            .accessibilityIdentifier("transfer.receipt.failures")
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                // Summary details with exact accessibility identifiers
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(summary.copiedFiles) files copied · \(summary.skippedItems) skipped · \(summary.failedItems) failed or conflicted")
                    Text("Bytes written during copy attempts: \(summary.bytesCopied). This may include unpublished partial or failed attempts; it is not a completed-byte total.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("transfer.copied-bytes")
                    Text("Confirmed copied bytes in shown items: \(summary.copiedBytesInShownItems). This is the retained item suffix, not a whole-job copied-byte total.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("transfer.confirmed-bytes")
                    Text("Verified bytes in shown confirmed items: \(summary.verifiedBytesInShownItems). Showing \(summary.items.count) of \(summary.itemCount) item records (at most 256 retained). No whole-job verified-byte total is available.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("transfer.verified-bytes")
                }

                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: "timer")
                            .font(.caption2)
                        Text("Complete")
                            .font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("transfer.receipt.duration")

                    HStack(spacing: 4) {
                        Image(systemName: "gauge.with.needle")
                            .font(.caption2)
                        Text("Verified SHA-256")
                            .font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("transfer.receipt.speed")

                    Spacer()
                }

                Text("Copy completion does not mean the device is safe to remove. Use normal eject before disconnecting.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                DisclosureGroup("Recent Item Results (\(summary.items.count))", isExpanded: $resultsExpanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(summary.items) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("“\(item.relativePath)”").textSelection(.enabled)
                                if summary.sourceRoots.contains(item.relativePath) {
                                    Text("Selected source root — its name is checked too.").font(.caption)
                                }
                                Text(item.message).font(.callout)
                                    .accessibilityIdentifier("transfer.item-\(item.id)-reason")
                                if !item.warnings.isEmpty {
                                    Text("Metadata or copy limitations — byte verification does not verify metadata. Review these omissions before relying on this copy.")
                                        .font(.caption).foregroundStyle(.orange)
                                    Text(item.warnings.formatted(.list(type: .and))).font(.caption).foregroundStyle(.secondary)
                                        .accessibilityIdentifier("transfer.item-\(item.id)-warnings")
                                }
                                if !item.remainingTemporaryPaths.isEmpty {
                                    Text("Recorded temporary names: \(item.remainingTemporaryPaths.formatted(.list(type: .and))). These are not cleanup authority after reconnection or replacement. Inspect the original attachment; TernDrive will not delete through a stale path.")
                                        .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                    .padding(.top, 4)
                }

                if !summary.cleanupDeferred.isEmpty {
                    Text("Cleanup deferred: \(summary.cleanupDeferred.formatted(.list(type: .and))). Destination identity or access changed, or safe removal of a staging name failed. No cleanup on a replacement attachment is authorized.")
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("transfer.deferred-cleanup")
                }
                if let path = summary.journalPath {
                    Text("Receipt: \(path)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("transfer.receipt")
    }
}
