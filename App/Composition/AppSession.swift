import BootMediaKit
import Foundation
import Observation
import DiskDiscovery
import DiskDomain
import DriveHealth
import TransferKit
import RecoveryKit
import AppKit
import os

struct FixtureLaunchObservation: Equatable, Sendable {
    enum KnownCase: String, Sendable { case empty, selectionHappy, selectionDelayed, backupUncertainCopy }
    enum Stage: String, Sendable { case seedPublished }
    enum Occurrence: Equatable, Sendable {
        case known(KnownCase)
        case redactedUnknown
        case missingValue

        var marker: String {
            switch self {
            case .known(let value): value.rawValue
            case .redactedUnknown: "unknown"
            case .missingValue: "missing"
            }
        }
    }

    let selected: KnownCase
    let occurrences: [Occurrence]
    let totalOccurrences: Int
    let omittedOccurrences: Int
    let unknownOccurrences: Int
    let missingOccurrences: Int
    let stage: Stage
    let startEntered: Bool
    let deviceCount: Int
    let publishedDisk90: Bool
    let publishedDisk91: Bool

    static func capture(arguments: [String], selectedFixture: String?, devices: [DevicePresentation]) -> Self? {
        guard arguments.contains("--ui-testing-fixtures"),
              arguments.contains("--polish-fixture-launch-diagnostic"),
              let selectedFixture, let selected = KnownCase(rawValue: selectedFixture) else { return nil }
        var retained: [Occurrence] = []
        var total = 0
        var unknown = 0
        var missing = 0
        for index in arguments.indices where arguments[index] == "--fixture" {
            total += 1
            let occurrence: Occurrence
            if !arguments.indices.contains(index + 1) {
                occurrence = .missingValue
                missing += 1
            } else if let value = KnownCase(rawValue: arguments[index + 1]) {
                occurrence = .known(value)
            } else {
                occurrence = .redactedUnknown
                unknown += 1
            }
            if retained.count < 8 { retained.append(occurrence) }
        }
        return Self(selected: selected, occurrences: retained, totalOccurrences: total,
            omittedOccurrences: total - retained.count, unknownOccurrences: unknown, missingOccurrences: missing,
            stage: .seedPublished, startEntered: false, deviceCount: devices.count,
            publishedDisk90: devices.contains { $0.name == "Portable SSD" && $0.locator == "disk90" },
            publishedDisk91: devices.contains { $0.name == "Portable SSD" && $0.locator == "disk91" })
    }

    func recordingStart() -> Self {
        Self(selected: selected, occurrences: occurrences, totalOccurrences: totalOccurrences,
            omittedOccurrences: omittedOccurrences, unknownOccurrences: unknownOccurrences, missingOccurrences: missingOccurrences,
            stage: stage, startEntered: true, deviceCount: deviceCount, publishedDisk90: publishedDisk90, publishedDisk91: publishedDisk91)
    }

    var marker: String {
        "stage=\(stage.rawValue);startEntered=\(startEntered);selected=\(selected.rawValue);occurrences=\(occurrences.map(\.marker).joined(separator: ","));total=\(totalOccurrences);omitted=\(omittedOccurrences);unknown=\(unknownOccurrences);missing=\(missingOccurrences);devices=\(deviceCount);disk90=\(publishedDisk90);disk91=\(publishedDisk91)"
    }
}

enum SidebarSelection: Hashable {
    case device(String)
    case volume(String, String)
    case activity
    case transfers
    case providers
    case operations
    case existingMounts
    case driveHealth
    case backups
    case storageAnalysis
    case bitlocker
    case driveRules
    case recovery
    case bootMedia
}

struct DevicePresentation: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let locator: String
    let sizeBytes: Int64?
    let transport: String?
    let isProtected: Bool
    let restriction: String?
    let volumes: [VolumePresentation]
    var observationsCurrent = true

    var mountStatusUnknown: Bool { !observationsCurrent || volumes.contains { $0.access == .unresolved } }
}

struct VolumePresentation: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let filesystem: String
    let filesystemKind: FilesystemKind
    let access: Access

    /// Store display facts only. Neither the sidebar nor a fixture can
    /// manufacture a mount capability from a displayed path.
    enum Access: Equatable, Sendable {
        case unresolved, unmounted, mounted(String, MountAccessMode)

        init(_ observation: VolumeAccessObservation) {
            switch observation {
            case .unresolved: self = .unresolved
            case .unmounted: self = .unmounted
            case .mounted(let mount): self = .mounted(mount.mountPath, mount.accessMode)
            }
        }
    }

    var mountPath: String? {
        if case .mounted(let path, _) = access { return path }
        return nil
    }

    var isReadOnly: Bool {
        if case .mounted(_, .readOnly) = access { return true }
        return false
    }

    var accessDescription: String {
        switch access {
        case .unresolved: String(localized: "Status unknown")
        case .unmounted: String(localized: "Not mounted")
        case .mounted(_, .readOnly): String(localized: "Read-only")
        case .mounted(_, .readWrite): String(localized: "Writable mount observed")
        }
    }
}

extension ActivityFamily {
    var owningSelection: SidebarSelection {
        switch self {
        case .format: .operations
        case .existingMount: .existingMounts
        case .boot: .bootMedia
        case .bitlocker: .bitlocker
        case .copy: .transfers
        case .backup: .backups
        case .recovery: .recovery
        case .analysis: .storageAnalysis
        }
    }
}

@MainActor
@Observable
final class AppSession: Equatable {
    private(set) var devices: [DevicePresentation] = []
    private(set) var externalDevices: [DevicePresentation] = []
    private(set) var protectedDevices: [DevicePresentation] = []
    private(set) var discoveryError: LocalizedStringResource?
    private(set) var isLoading = true
    private var directFinderMessage: LocalizedStringResource?
    private enum FinderMessageOwner { case direct, existingMount, bitlocker }
    private var finderMessageOwner = FinderMessageOwner.direct
    var finderMessage: LocalizedStringResource? {
        switch finderMessageOwner {
        case .direct: directFinderMessage
        case .existingMount: existingMounts.message
        case .bitlocker: bitlocker.message
        }
    }
    private(set) var isOpeningFinder = false
    private(set) var fixtureFinderOpenCount = 0
    private(set) var fixtureFinderVerificationPending = false
    private var isClosing = false
    @ObservationIgnored private var finderMountOpener = FinderMountOpener.disabled
    var selection: SidebarSelection? {
        didSet {
            guard selection != oldValue else { return }
            switch selection {
            case .device, .volume, nil:
                formatReview = nil
                operations.clearFormatSelection()
            default: break
            }
        }
    }
    var formatReview: FormatReviewModel?
    var ejectReview: EjectReviewModel?
    var volumeOperation: VolumeOperationModel?
    let fixture: String?
    let fixtureControlsRequested: Bool
    let fixtureWindowSize: FixtureLaunch.WindowSize?
    private let historyUXFixtureEnabled: Bool
    private(set) var fixtureLaunchObservation: FixtureLaunchObservation?
    let activity: ActivityHistoryModel
    let transfers: TransferModel
    let backups: BackupsModel
    let toolDevices: ToolDeviceCatalog
    let driveHealth: DriveHealthModel
    let bitlocker: BitLockerUnlockModel
    let driveRules: DriveRulesModel
    let bootMedia: BootMediaModel
    let recovery: RecoveryModel
    let storageAnalysis: StorageAnalysisModel
    let storageAnalysisFixture: StorageAnalysisFixture?
    public let updater: UpdateManager
    private(set) var fixtureAnalysisQuitFinished = false
    private let bitlockerService: AuthenticatedBitLockerService
    let operations: HelperOperations
    let existingMounts: ExistingMounts
    private let catalog: DiskCatalog
    private let ejector: DiskEjector
    private let volumeService: DiskMountService
    private let mountRegistry: TransferMountRegistry
    private var currentCatalog: CatalogSnapshot?
    private var nativeTransferDestinations: [TransferDestinationChoice] = []
    private var helperTransferDestination: TransferDestinationChoice?
    private var existingTransferDestinations: [TransferDestinationChoice] = []
    @ObservationIgnored private var pendingEjectRecovery: Task<Void, Never>?
    @ObservationIgnored private var pendingVolumeRecovery: Task<Void, Never>?
    @ObservationIgnored private var discoveryTask: Task<Void, Never>?
    private var manualRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var finderTask: Task<Void, Never>?
    @ObservationIgnored private var fixtureFinderWaiter: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var backupLoadTask: Task<Void, Never>?
    @ObservationIgnored private let recoveryFixtureEarlierQuit: (@MainActor @Sendable () async -> Void)?

    init(arguments: [String] = ProcessInfo.processInfo.arguments, analysisBoundary: StorageAnalysisBoundary? = nil,
         analysisProgressHandled: (@MainActor @Sendable (Bool) -> Void)? = nil,
         copyHistoryFixtureModel: CopyHistoryModel? = nil,
         copyFixtureBoundary: (@MainActor @Sendable (UUID) async throws -> TransferReceipt)? = nil,
         backupHistoryFixtureModel: BackupHistoryModel? = nil,
         backupFixtureBoundary: (@MainActor @Sendable (UUID, UUID, @escaping @Sendable (BackupProgress) -> Void) async throws -> BackupReceipt)? = nil,
         backupProgressHandled: (@MainActor @Sendable (Bool) -> Void)? = nil,
         recoveryHistoryFixtureModel: RecoveryHistoryModel? = nil,
         recoveryFixtureSelection: (@MainActor @Sendable () async throws -> (URL, RecoveryOutputFolder))? = nil,
         recoveryFixtureBoundary: (@MainActor @Sendable (UUID, @escaping @Sendable (RecoveryProgress) -> Void) async throws -> RecoveryReceipt)? = nil,
         recoveryProgressHandled: (@MainActor @Sendable (Bool) -> Void)? = nil,
         recoveryFixtureEarlierQuit: (@MainActor @Sendable () async -> Void)? = nil) {
        let deviceCatalog = DiskCatalog()
        catalog = deviceCatalog
        ejector = DiskEjector(catalog: deviceCatalog)
        volumeService = DiskMountService(catalog: deviceCatalog)
        let registry = TransferMountRegistry()
        mountRegistry = registry
        let transferCoordinator = TransferCoordinator(
            receiptDirectory: URL.applicationSupportDirectory.appending(path: "TernDrive/TransferReceipts", directoryHint: .isDirectory),
            mountRegistry: registry)
        let launch = FixtureLaunch(arguments: arguments)
        let selectedFixture = launch.name
        fixtureControlsRequested = launch.showControls
        fixtureWindowSize = launch.windowSize
        fixture = selectedFixture
        historyUXFixtureEnabled = arguments.contains("--polish-history-ux-fixture") &&
            selectedFixture.map { ["copyHistoryMissing", "backupHistoryMissing", "recoveryHistoryMissing"].contains($0) } == true
        self.recoveryFixtureEarlierQuit = selectedFixture.map { RecoveryHistoryModel.fixtureNames.contains($0) } == true ? recoveryFixtureEarlierQuit : nil
        activity = ActivityHistoryModel(isFixture: selectedFixture != nil)
        let analysisFixture = selectedFixture.flatMap { StorageAnalysisFixture.names.contains($0) ? StorageAnalysisFixture() : nil }
        storageAnalysisFixture = analysisFixture
        storageAnalysis = StorageAnalysisModel(isFixture: selectedFixture != nil,
            boundary: selectedFixture == nil ? nil : analysisBoundary ?? analysisFixture?.boundary,
            fixtureProgressHandled: analysisProgressHandled)
        let transferModel = TransferModel(coordinator: transferCoordinator, isFixture: selectedFixture != nil,
            journeyFixture: selectedFixture.flatMap(JourneyFixture.init(rawValue:)),
            resultsFixture: selectedFixture.flatMap(TransferResultsFixture.init(rawValue:)),
            copyHistory: selectedFixture.map { CopyHistoryModel.fixtureNames.contains($0) } == true ? copyHistoryFixtureModel : nil,
            fixtureCopyResultBoundary: selectedFixture.map { CopyHistoryModel.fixtureNames.contains($0) } == true ? copyFixtureBoundary : nil)
        transfers = transferModel
        recovery = RecoveryModel(registry: registry, isFixture: selectedFixture != nil, fixtureName: selectedFixture,
            history: recoveryHistoryFixtureModel, fixtureSelection: recoveryFixtureSelection,
            fixtureResult: recoveryFixtureBoundary, fixtureProgressHandled: recoveryProgressHandled)
        bootMedia = BootMediaModel(preparation: selectedFixture == nil ? BootMediaToolchain.installedQualified.map { BootMediaService(toolchain: $0) } : nil,
            isFixture: selectedFixture != nil)
        let bitlockerService = AuthenticatedBitLockerService()
        self.bitlockerService = bitlockerService
        bitlocker = BitLockerUnlockModel(service: bitlockerService, isFixture: selectedFixture != nil)
        updater = UpdateManager(isFixture: selectedFixture != nil)
        driveRules = DriveRulesModel(isFixture: selectedFixture != nil)
        let toolCatalog = ToolDeviceCatalog(isFixture: selectedFixture != nil)
        toolDevices = toolCatalog
        driveHealth = DriveHealthModel(query: { [weak toolCatalog] identity in
            guard let toolCatalog else { throw CancellationError() }
            return try await toolCatalog.inspectHealth(identity)
        }, snapshot: { [weak toolCatalog] identity in
            guard let toolCatalog else { throw StorageBenchmarkError.targetChanged }
            return try await toolCatalog.benchmarkSnapshot(for: identity)
        }, benchmark: { target, refresh, progress in
            try await StorageBenchmarkEngine.run(reviewed: target, refresh: refresh, progress: progress)
        })
        backups = BackupsModel(coordinator: transferCoordinator, backupCoordinator: BackupCoordinator(
            receiptDirectory: URL.applicationSupportDirectory.appending(path: "TernDrive/Backups", directoryHint: .isDirectory),
            mountRegistry: registry), isFixture: selectedFixture != nil, fixtureName: selectedFixture,
            history: backupHistoryFixtureModel, fixtureResult: backupFixtureBoundary, fixtureProgressHandled: backupProgressHandled)
        operations = HelperOperations(transfers: transferModel, fixture: selectedFixture)
        existingMounts = ExistingMounts(transfers: transferModel, fixture: selectedFixture)
        finderMountOpener = FinderMountOpener(isAllowed: { [weak self] in
            guard let self else { return false }
            return !self.isFixture && !self.isClosing
        }, open: { NSWorkspace.shared.open($0) })
        operations.finderMountOpener = finderMountOpener
        existingMounts.finderMountOpener = finderMountOpener
        bitlocker.finderMountOpener = finderMountOpener
        driveHealth.benchmarkPermitted = { [weak self] identity in
            guard let self, !isFixture, !isClosing, toolDevices.selectedDevice?.identity == identity,
                  !toolDevices.isRefreshing, !toolDevices.isInspectingHealth else { return false }
            return !bootMedia.blocksDiskOperations && !existingMounts.blocksDiskOperations && !bitlocker.blocksDiskOperations &&
                !transfers.isRunning && !transfers.diskOperationBlocksCopy && !backups.isRunning && !recovery.blocksDiskOperations &&
                !operations.isBusy && !operations.hasUnresolvedOperation && formatReview == nil && ejectReview == nil &&
                volumeOperation == nil && pendingEjectRecovery == nil && pendingVolumeRecovery == nil
        }
        existingMounts.otherOperationPending = { [weak self] in
            guard let self else { return true }
            return bootMedia.blocksDiskOperations || bitlocker.blocksDiskOperations || backgroundFileJobRunning || operations.isBusy || operations.hasUnresolvedOperation || ejectReview != nil ||
                volumeOperation != nil || pendingEjectRecovery != nil || pendingVolumeRecovery != nil
        }
        transferModel.existingMountBlocksCopy = { [weak self] in
            guard let self else { return true }
            return bootMedia.blocksDiskOperations || existingMounts.blocksCopy || bitlocker.blocksCopy || backgroundFileJobRunning ||
                operations.isBusy || ejectReview != nil || volumeOperation != nil || pendingEjectRecovery != nil || pendingVolumeRecovery != nil
        }
        backups.otherTransferBlocksBackup = { [weak self] in
            guard let self else { return true }
            return transfers.isRunning || recovery.blocksDiskOperations || driveHealth.blocksDiskOperations
        }
        recovery.otherTransferBlocksRecovery = { [weak self] in
            guard let self else { return true }
            return isClosing || transfers.isRunning || backups.isRunning || driveHealth.blocksDiskOperations
        }
        recovery.existingMountBlocksCopy = { [weak self] in
            guard let self else { return true }
            return isClosing || bootMedia.blocksDiskOperations || existingMounts.blocksCopy || bitlocker.blocksCopy || transfers.diskOperationBlocksCopy ||
                ejectReview != nil || volumeOperation != nil || pendingEjectRecovery != nil || pendingVolumeRecovery != nil
        }
        backups.existingMountBlocksCopy = { [weak self] in
            guard let self else { return true }
            return isClosing || bootMedia.blocksDiskOperations || existingMounts.blocksCopy || bitlocker.blocksCopy || transfers.diskOperationBlocksCopy ||
                ejectReview != nil || volumeOperation != nil || pendingEjectRecovery != nil || pendingVolumeRecovery != nil
        }
        bitlocker.otherOperationPending = { [weak self] in
            guard let self else { return true }
            return bootMedia.blocksDiskOperations || backgroundFileJobRunning || transfers.isRunning || operations.isBusy || operations.hasUnresolvedOperation ||
                existingMounts.blocksDiskOperations || ejectReview != nil || volumeOperation != nil ||
                pendingEjectRecovery != nil || pendingVolumeRecovery != nil
        }
        bootMedia.otherOperationPending = { [weak self] in
            guard let self else { return true }
            return transfers.isRunning || backgroundFileJobRunning || toolDevices.isInspectingHealth ||
                operations.isBusy || operations.hasUnresolvedOperation || existingMounts.blocksDiskOperations ||
                bitlocker.blocksDiskOperations || formatReview != nil || ejectReview != nil || volumeOperation != nil ||
                pendingEjectRecovery != nil || pendingVolumeRecovery != nil
        }
        toolDevices.otherOperationPending = { [weak self] in self?.bootMedia.blocksDiskOperations ?? true }
        existingMounts.startRuleBackup = { [weak backups] jobID, mount in
            backups?.startBackup(jobID: jobID, on: mount) ?? false
        }
        operations.otherFileJobRunning = { [weak self] in
            guard let self else { return true }
            return bootMedia.blocksDiskOperations || backgroundFileJobRunning
        }
        operations.nativeOperationPending = { [weak self] in
            guard let self, !isClosing else { return true }
            return toolDevices.isInspectingHealth || driveHealth.blocksDiskOperations || bootMedia.blocksDiskOperations || existingMounts.blocksDiskOperations || bitlocker.blocksDiskOperations || ejectReview != nil || volumeOperation != nil || pendingEjectRecovery != nil || pendingVolumeRecovery != nil
        }
        existingMounts.copyValidationBlocked = { [weak self] in
            guard let self else { return true }
            return driveHealth.blocksDiskOperations || bootMedia.blocksDiskOperations || bitlocker.blocksCopy || operations.isBusy ||
                (operations.hasUnresolvedOperation && operations.copyDestination == nil) || ejectReview != nil ||
                volumeOperation != nil || pendingEjectRecovery != nil || pendingVolumeRecovery != nil
        }
        existingMounts.copyDestinationsChanged = { [weak self] values in
            guard let self else { return }
            existingTransferDestinations = values
            publishTransferDestinations()
        }
        existingMounts.onChooseCopyDestination = { [weak self] destination in
            guard let self, transfers.readiness(for: destination).canChooseSources else { return }
            transfers.selectedDestinationID = destination.id
            selection = .transfers
            transfers.chooseSources()
        }
        transferModel.validateExistingNTFSDestination = { [weak existingMounts] destination in
            guard let existingMounts else { throw TransferFailure.identityChanged }
            try await existingMounts.validateCopyDestination(destination)
        }
        backups.validateExistingNTFSDestination = { [weak existingMounts] destination in
            guard let existingMounts else { throw TransferFailure.identityChanged }
            try await existingMounts.validateCopyDestination(destination)
        }
        operations.copyDestinationChanged = { [weak self] destination in
            guard let self else { return }
            helperTransferDestination = destination
            publishTransferDestinations()
        }
        operations.onChooseCopyDestination = { [weak self] destination in
            guard let self, transfers.readiness(for: destination).canChooseSources else { return }
            transfers.selectedDestinationID = destination.id
            selection = .transfers
            transfers.chooseSources()
        }
        backups.validateFreshNTFSDestination = { [weak operations] destination in
            guard let operations else { throw TransferFailure.identityChanged }
            try await operations.validateCopyDestination(destination)
        }
        backups.resolveBackupVolumeIdentity = { [weak self] destination in
            guard let self, !isFixture else { return nil }
            let snapshot: CatalogSnapshot
            if destination.freshNTFS != nil || destination.existingNTFS != nil {
                snapshot = try await toolDevices.currentSnapshot()
            } else {
                snapshot = await catalog.refresh()
            }
            return BackupVolumeIdentity.capture(for: destination.mount, in: snapshot)
        }
        transferModel.validateFreshNTFSDestination = { [weak operations] destination in
            guard let operations else { throw TransferFailure.identityChanged }
            try await operations.validateCopyDestination(destination)
        }
        transferModel.fixtureCopyDestinationRevoked = { [weak operations] in operations?.revokeCopyDestination() }
        let history = activity
        operations.activityReceiptsChanged = { [weak history] receipts in
            guard let history else { return }
            for receipt in receipts { history.observe(ActivityAdapters.format(receipt, observed: history.observation)) }
        }
        existingMounts.activityReceiptsChanged = { [weak history] receipts in
            guard let history else { return }
            for receipt in receipts { history.observe(ActivityAdapters.existingMount(receipt, observed: history.observation)) }
        }
        bootMedia.activityReceiptsChanged = { [weak history] receipts in
            guard let history else { return }
            for receipt in receipts { history.observe(ActivityAdapters.boot(receipt, observed: history.observation)) }
        }
        bitlocker.activityReceiptsChanged = { [weak history] receipts in
            guard let history else { return }
            for receipt in receipts { history.observe(ActivityAdapters.bitlocker(receipt, observed: history.observation)) }
        }
        transferModel.activityObserver = { [weak history] in history?.observe($0) }
        backups.activityObserver = { [weak history] in history?.observe($0) }
        recovery.activityObserver = { [weak history] in history?.observe($0) }
        storageAnalysis.activityObserver = { [weak history] in history?.observe(ActivityAdapters.analysis($0)) }
        operations.activityReceiptsChanged(operations.receipts)
        existingMounts.activityReceiptsChanged(existingMounts.receipts)
        bootMedia.activityReceiptsChanged(bootMedia.receipts)
        bitlocker.activityReceiptsChanged(bitlocker.receipts)
        if let fixture = selectedFixture {
            applyFixture(fixture)
            if fixture.hasPrefix("helper") { selection = .operations }
            if fixture.hasPrefix("existingMount") { selection = .existingMounts }
            if let observation = FixtureLaunchObservation.capture(arguments: arguments, selectedFixture: fixture, devices: devices) {
                fixtureLaunchObservation = observation
                Logger(subsystem: "personal.macntfs.app", category: "fixture-launch")
                    .notice("fixture_launch_observation \(observation.marker, privacy: .public)")
            }
        }
    }

    nonisolated static func == (lhs: AppSession, rhs: AppSession) -> Bool { lhs === rhs }

    var isFixture: Bool { fixture != nil }

    func checkForUpdates() {
        updater.checkForUpdates(userInitiated: true)
    }

    var menuBarDevices: [DevicePresentation] {
        guard let currentCatalog else { return externalDevices }
        return devices.filter { device in
            currentCatalog.disks.contains {
                CatalogPresentation.selectionID($0.identity) == device.id && $0.isInternal == false
            }
        }
    }

    func start() {
        guard !isClosing else { return }
        if let observation = fixtureLaunchObservation {
            fixtureLaunchObservation = observation.recordingStart()
        }
        activity.start()
        transfers.copyHistory.start()
        backups.backupHistory.start()
        recovery.recoveryHistory.start()
        operations.start()
        existingMounts.start()
        bitlocker.start()
        bootMedia.start()
        if backupLoadTask == nil {
            backupLoadTask = Task { [weak backups] in await backups?.load() }
        }
        guard discoveryTask == nil, !isFixture else { return }
        discoveryTask = Task { [weak self] in await self?.observeDevices() }
    }

    var canRefreshDevices: Bool { !isClosing && !isFixture && manualRefreshTask == nil }

    func refreshDevices() {
        guard canRefreshDevices else { return }
        // The observer is the only publisher. A task returning after a
        // disconnect must never replace a newer streamed invalidation.
        manualRefreshTask = Task { [weak self, catalog] in
            defer { self?.manualRefreshTask = nil }
            guard !Task.isCancelled else { return }
            _ = await catalog.refreshForUser()
        }
        // observeDevices refreshes helper-owned catalogs upon delivery.
        // Do not run automatic arrival rules twice for a single request.
    }

    func existingMountTarget(for volumeID: String) -> ExistingMountTarget? {
        guard !isClosing, let snapshot = currentCatalog,
              let node = snapshot.disks.first(where: { CatalogPresentation.selectionID($0.identity) == volumeID }),
              VolumeAccessObservation.resolve(node, in: snapshot) != .unresolved else { return nil }
        // The helper usually has an independent epoch. A matching BSD name
        // or label cannot bind a helper operation to a native selection.
        let matches = existingMounts.targets.filter { $0.disk.identity == node.identity }
        guard matches.count == 1, let target = matches.first,
              target.disk.volume?.filesystem == node.volume?.filesystem,
              target.disk.volume?.mount == node.volume?.mount else { return nil }
        return target
    }

    func mountExisting(_ target: ExistingMountTarget, for volumeID: String) {
        guard existingMountTarget(for: volumeID)?.disk.identity == target.disk.identity,
              existingMounts.canMount(target) else { return }
        existingMounts.mount(target)
    }

    private func finderRoute(for mount: MountIdentity) -> FinderTargetObservation.Route? {
        var claims: [FinderTargetObservation.Claim] = []
        for receipt in existingMounts.receipts {
            guard let status = receipt.status, !status.phase.hasReleasedResources,
                  let claimed = status.mount else { continue }
            claims.append(.init(route: .existing(receipt.id), mount: claimed, available: existingMounts.canOpen(receipt)))
        }
        for receipt in bitlocker.receipts {
            guard let status = receipt.status, !BitLockerUnlockModel.released(status.phase),
                  let claimed = status.mount else { continue }
            claims.append(.init(route: .bitlocker(receipt.id), mount: claimed, available: bitlocker.canOpen(receipt)))
        }
        return FinderTargetObservation.route(for: mount, claims: claims)
    }

    private func finderTarget(_ volumeID: String) -> (DiskSnapshot, MountIdentity, FinderTargetObservation.Route)? {
        guard (!isFixture || finderFixture != nil), !isClosing, !isOpeningFinder,
              let snapshot = currentCatalog, let node = snapshot.disks.first(where: {
                  CatalogPresentation.selectionID($0.identity) == volumeID
              }), let mount = node.volume?.mount, finderTargetIsCurrent(node: node, mount: mount, in: snapshot),
              let route = finderRoute(for: mount) else { return nil }
        return (node, mount, route)
    }

    func canOpenVolumeInFinder(_ volumeID: String) -> Bool { finderTarget(volumeID) != nil }

    func openVolumeInFinder(_ volumeID: String) {
        guard !isOpeningFinder, !isClosing else { return }
        finderMessageOwner = .direct
        directFinderMessage = nil
        guard let (node, mount, route) = finderTarget(volumeID) else {
            directFinderMessage = "This volume changed or is no longer mounted. Reconnect it and try again."
            return
        }
        switch route {
        case .existing(let id):
            finderMessageOwner = .existingMount
            existingMounts.openInFinder(id)
            return
        case .bitlocker(let id):
            finderMessageOwner = .bitlocker
            bitlocker.openInFinder(id)
            return
        case .direct: break
        }
        isOpeningFinder = true
        finderTask = Task { [weak self] in
            guard let self else { return }
            defer { isOpeningFinder = false; finderTask = nil }
            let fresh: CatalogSnapshot
            if isFixture {
                guard let mode = finderFixture, !Task.isCancelled, !isClosing else { return }
                await Task.yield()
                fresh = fixtureFinderCatalog(mode)
            } else {
                fresh = await catalog.refresh()
            }
            guard !Task.isCancelled, !isClosing,
                  finderTargetIsCurrent(node: node, mount: mount, in: fresh),
                  await finderMountIsCurrent(mount), !Task.isCancelled, !isClosing,
                  let currentCatalog, finderTargetIsCurrent(node: node, mount: mount, in: currentCatalog),
                  finderRoute(for: mount) == .direct else {
                directFinderMessage = "This volume changed or is no longer mounted. Reconnect it and try again."
                return
            }
            let opened: Bool
            if isFixture {
                guard let mode = finderFixture else { return }
                fixtureFinderOpenCount += 1
                opened = mode != .failed
            } else {
                opened = finderMountOpener.openVerified(mount)
            }
            if !opened {
                directFinderMessage = "Finder could not open this volume. Check that it is still connected."
            }
        }
    }

    private enum FinderFixture: String {
        case success = "finderSuccess", failed = "finderFailed", replaced = "finderReplaced"
        case unavailable = "finderUnavailable", pending = "finderPending"
        case readOnlyNTFS = "finderReadOnlyNTFS"
    }

    private var finderFixture: FinderFixture? { fixture.flatMap(FinderFixture.init(rawValue:)) }
    var isFinderFixture: Bool { finderFixture != nil }

    private func finderTargetIsCurrent(node: DiskSnapshot, mount: MountIdentity, in snapshot: CatalogSnapshot) -> Bool {
        FinderTargetObservation.isCurrent(node: node, mount: mount, in: snapshot)
    }

    private func fixtureFinderCatalog(_ mode: FinderFixture) -> CatalogSnapshot {
        switch mode {
        case .replaced: CatalogPresentation.readinessFixtureCatalog("readinessReplaced")
        case .unavailable: CatalogPresentation.readinessFixtureCatalog("readinessStale")
        case .readOnlyNTFS: CatalogPresentation.readinessFixtureCatalog("readinessNTFSReadOnly")
        case .success, .failed, .pending: CatalogPresentation.readinessFixtureCatalog("readinessNative")
        }
    }

    private func finderMountIsCurrent(_ mount: MountIdentity) async -> Bool {
        guard isFixture else { return await HelperMountObservation.isCurrent(mount) }
        guard let mode = finderFixture, !Task.isCancelled, !isClosing else { return false }
        if mode == .pending {
            fixtureFinderVerificationPending = true
            await withCheckedContinuation { fixtureFinderWaiter = $0 }
            fixtureFinderVerificationPending = false
        }
        return !Task.isCancelled && !isClosing
    }

    func finishFixtureFinderVerification(replacingMount: Bool = false) {
        guard finderFixture == .pending else { return }
        if replacingMount {
            let replacement = fixtureFinderCatalog(.replaced)
            currentCatalog = replacement
            updateDevices(CatalogPresentation.devices(from: replacement))
        }
        let continuation = fixtureFinderWaiter
        fixtureFinderWaiter = nil
        continuation?.resume()
    }

    var selectedDevice: DevicePresentation? {
        switch selection {
        case .device(let id), .volume(let id, _): devices.first { $0.id == id }
        default: nil
        }
    }

    var selectedVolume: VolumePresentation? {
        guard case .volume(_, let id) = selection else { return nil }
        return selectedDevice?.volumes.first { $0.id == id }
    }

    /// Only an explicitly selected, current volume may supply a header.
    /// Display identifiers are opaque and never become device paths.
    var selectedBootInspection: BootInspectionRequest? {
        guard !isFixture, !isClosing, let selected = selectedVolume, selected.filesystemKind.supportsBootInspection,
              let currentCatalog, let node = currentCatalog.disks.first(where: {
                  CatalogPresentation.selectionID($0.identity) == selected.id
              }), node.volume?.filesystem == selected.filesystemKind else { return nil }
        return BootInspectionRequest(target: node.identity, in: currentCatalog)
    }

    func inspectBoot(_ request: BootInspectionRequest) async -> InspectedBootHeader? {
        guard selectedBootInspection == request, !Task.isCancelled else { return nil }
        let result = await catalog.inspectBoot(request)
        guard selectedBootInspection == request, !Task.isCancelled else { return nil }
        return result
    }

    func observeDevices() async {
        guard !isFixture, !isClosing else { return }
        let snapshots = await catalog.snapshots()
        for await snapshot in snapshots {
            guard !Task.isCancelled else { break }
            if isClosing || snapshot.revision == 0 { continue }
            currentCatalog = snapshot
            operations.revalidateDeviceSelection(in: snapshot)
            // Notification gaps or changing topology revoke admission before a full reprobe completes.
            nativeTransferDestinations = CatalogPresentation.destinations(from: snapshot)
            publishTransferDestinations()
            updateDevices(CatalogPresentation.devices(from: snapshot), finishesLoading: false)
            if !snapshot.observationsCurrent {
                operations.discoveryBecameUncertain()
                operations.revokeCopyDestination()
            }
            if !snapshot.protectionComplete { formatReview = nil }
            // The helper namespace is independent. Observe its exact OS attachment instead of
            // replacing its authority with an advisory discovery identity or an empty native list.
            await operations.revalidateCopyDestination(checkHelper: false)
            guard !isClosing, !Task.isCancelled else { continue }
            let messages = await catalog.diagnostics()
            // Initial DA appearance notifications invalidate an empty catalog before its
            // first probe completes. Keep the loading state until observations or a failure arrive.
            let completed = await catalog.hasCompletedObservation(through: snapshot.revision)
            guard !isClosing, !Task.isCancelled else { continue }
            if completed { isLoading = false }
            discoveryError = snapshot.disks.isEmpty && !messages.isEmpty
                ? "Device information could not be read. No disk operations were attempted. Check system access permissions and reconnect the device."
                : nil
            existingMounts.refresh()
            bitlocker.refresh()
        }
        operations.revokeCopyDestination()
        nativeTransferDestinations = []
        publishTransferDestinations()
        await catalog.stop()
    }

    private func publishTransferDestinations() {
        let destinations = CatalogPresentation.mergedDestinations(
            native: nativeTransferDestinations, helper: helperTransferDestination, existing: existingTransferDestinations)
        // Revoke the worker's authority before cancelling or changing presentation.
        let changed = TransferDestinationChoice.changedBindings(from: transfers.destinations, to: destinations)
        mountRegistry.update(destinations.map(\.mount), revoking: changed)
        transfers.updateDestinations(destinations)
        backups.updateDestinations(destinations)
        recovery.updateDestinations(destinations, catalog: currentCatalog)
    }

    /// Keep write admission closed until the underlying file workers finish cancelling.
    private var backgroundFileJobRunning: Bool {
        backups.isRunning || recovery.blocksDiskOperations || driveHealth.blocksDiskOperations
    }

    func prepareToQuit() async {
        isClosing = true
        manualRefreshTask?.cancel()
        driveHealth.stop()
        transfers.beginClosing()
        backups.beginClosing()
        recovery.beginClosing()
        storageAnalysis.beginClosing()
        if let recoveryFixtureEarlierQuit { await recoveryFixtureEarlierQuit() }
        finderTask?.cancel()
        finishFixtureFinderVerification()
        await finderTask?.value
        finderTask = nil
        await transfers.stop()
        await backupLoadTask?.value
        await backups.stop()
        await recovery.stop()
        await bootMedia.stop()
        await driveHealth.waitForCompletion()
        driveRules.stop()
        await bitlocker.stop()
        await bitlockerService.stop()
        toolDevices.stop()
        await operations.stopObserving()
        await existingMounts.stop()
        await storageAnalysis.stop()
        await activity.flush()
        await ejectReview?.waitForCompletion()
        await volumeOperation?.waitForCompletion()
        pendingEjectRecovery?.cancel()
        pendingEjectRecovery = nil
        pendingVolumeRecovery?.cancel()
        pendingVolumeRecovery = nil
        mountRegistry.update([])
        discoveryTask?.cancel()
        await catalog.stop()
        await manualRefreshTask?.value
        await discoveryTask?.value
        discoveryTask = nil
    }

    var canOpenSelectedVolumeInFinder: Bool {
        selectedVolume.map { canOpenVolumeInFinder($0.id) } ?? false
    }

    var canReviewSelectedDevice: Bool {
        guard let selectedDevice, !selectedDevice.isProtected, selectedDevice.restriction == nil,
              !isLoading, formatReview == nil, operations.canReceiveDeviceSelection else { return false }
        if !isFixture || operations.isSelectionFixture {
            guard let snapshot = currentCatalog, let identity = selectedIdentity,
                  snapshot.observationsCurrent, snapshot.protectionComplete,
                  EligibilityPolicy.evaluate(target: identity, scope: .wholeDisk, in: snapshot).isEligible else { return false }
        }
        return !transfers.diskOperationBlocksCopy && !existingMounts.blocksDiskOperations && !bitlocker.blocksDiskOperations &&
            !transfers.isRunning && !backgroundFileJobRunning && !bootMedia.blocksDiskOperations && ejectReview == nil && volumeOperation == nil &&
            pendingEjectRecovery == nil && pendingVolumeRecovery == nil
    }

    var canEjectSelectedDevice: Bool {
        guard let selectedDevice else { return false }
        return canEjectDevice(selectedDevice.id)
    }

    private var canRequestNativeOperation: Bool {
        !isClosing && !operations.isBusy && !operations.hasUnresolvedOperation &&
            !existingMounts.blocksDiskOperations && !bitlocker.blocksDiskOperations &&
            !backgroundFileJobRunning && !bootMedia.blocksDiskOperations
    }

    func canEjectDevice(_ deviceID: String) -> Bool {
        guard canRequestNativeOperation else { return false }
        guard DiskEjector.unavailableReason.isEmpty else { return false }
        guard !isFixture, ejectReview?.isRunning != true, pendingEjectRecovery == nil,
              volumeOperation == nil, pendingVolumeRecovery == nil,
              let snapshot = currentCatalog,
              let node = snapshot.disks.first(where: { CatalogPresentation.selectionID($0.identity) == deviceID }) else { return false }
        return NativeActionReview(node.identity, action: .eject, in: snapshot) != nil
    }

    private var selectedIdentity: DiskIdentity? {
        guard let device = selectedDevice else { return nil }
        return currentCatalog?.disks.first {
            CatalogPresentation.selectionID($0.identity) == device.id
        }?.identity
    }

    private var selectedVolumeNode: DiskSnapshot? {
        guard let volume = selectedVolume else { return nil }
        return currentCatalog?.disks.first { CatalogPresentation.selectionID($0.identity) == volume.id }
    }

    private func transferDestination(for node: DiskSnapshot, in snapshot: CatalogSnapshot,
                                     decision: EligibilityDecision) -> TransferDestinationChoice? {
        guard let physicalID = decision.physicalDiskID, let physical = snapshot.disk(id: physicalID),
              physical.kind == .physical else { return nil }
        return TransferDestinationChoice.selected(for: node, physical: physical.identity, among: transfers.destinations)
    }

    var canCopyToSelectedVolume: Bool {
        selectedCopyReadiness.canChooseSources
    }

    var selectedCopyReadiness: CopyReadiness {
        selectedVolume.map { copyReadiness(for: $0.id) } ?? .chooseVolume
    }

    var transferUnavailableReason: LocalizedStringResource? {
        guard transfers.destinations.isEmpty else { return nil }
        let reasons = Set(devices.flatMap(\.volumes).map { copyReadiness(for: $0.id) })
        if reasons.count == 1, let reason = reasons.first { return reason.message }
        return existingMounts.capabilitySummary
    }

    func copyReadiness(for volumeID: String) -> CopyReadiness {
        let admission = transfers.readiness(for: nil)
        if admission != .chooseVolume { return admission }
        guard let volume = devices.lazy.flatMap(\.volumes).first(where: { $0.id == volumeID }) else { return .staleMount }
        guard !isClosing, volume.access != .unresolved else { return .staleMount }
        guard let snapshot = currentCatalog else {
            return volume.mountPath == nil ? .notMounted : volume.isReadOnly ? .readOnly : .staleMount
        }
        guard snapshot.observationsCurrent, let node = snapshot.disks.first(where: {
            CatalogPresentation.selectionID($0.identity) == volumeID
        }) else { return .staleMount }
        let observed = VolumeAccessObservation.resolve(node, in: snapshot)
        guard let mount = observed.mount else { return observed == .unmounted ? .notMounted : .staleMount }
        let decision = CopyDestinationPolicy.evaluate(mount: mount, in: snapshot)
        if !decision.reasons.isDisjoint(with: [.internalMedia, .protectedStorage, .invalidGraph, .unsupportedTopology, .incompleteTopology]) {
            return .protectedStorage
        }
        if !decision.reasons.isDisjoint(with: [.mountChanged, .staleObservation]) { return .staleMount }
        if mount.accessMode != .readWrite { return .readOnly }
        if !decision.reasons.subtracting([.unsupportedFilesystem]).isEmpty { return .protectedStorage }
        if let destination = transferDestination(for: node, in: snapshot, decision: decision) {
            return transfers.readiness(for: destination)
        }
        if node.volume?.filesystem == .ntfs { return .ntfsNotCaptured }
        return decision.isEligible ? .staleMount : .unsupported
    }

    func chooseSourcesForSelectedVolume() {
        guard let volume = selectedVolume else { return }
        chooseSourcesForVolume(volume.id)
    }

    func chooseSourcesForVolume(_ volumeID: String) {
        guard copyReadiness(for: volumeID).canChooseSources,
              let snapshot = currentCatalog,
              let node = snapshot.disks.first(where: { CatalogPresentation.selectionID($0.identity) == volumeID }),
              let mount = node.volume?.mount, let destination = transferDestination(for: node, in: snapshot,
                  decision: CopyDestinationPolicy.evaluate(mount: mount, in: snapshot)) else { return }
        transfers.selectedDestinationID = destination.id
        selection = .transfers
        if !isFixture { transfers.chooseSources() }
    }

    func canMountSelectedVolume(access: MountAccessMode) -> Bool {
        guard canRequestNativeOperation else { return false }
        guard DiskMountService.unavailableReason.isEmpty else { return false }
        guard !isFixture, ejectReview == nil, volumeOperation?.isRunning != true,
              pendingEjectRecovery == nil, pendingVolumeRecovery == nil,
              let node = selectedVolumeNode, let volume = node.volume, let snapshot = currentCatalog,
              [.fat12, .fat16, .fat32, .exfat, .apfs, .apfsCaseSensitive, .hfsPlusJournaled, .hfsPlusCaseSensitive].contains(volume.filesystem)
        else { return false }
        return NativeActionReview(node.identity, action: .mount(access), in: snapshot) != nil
    }

    var canUnmountSelectedVolume: Bool {
        guard canRequestNativeOperation else { return false }
        guard DiskMountService.unavailableReason.isEmpty else { return false }
        guard !isFixture, ejectReview == nil, volumeOperation?.isRunning != true,
              pendingEjectRecovery == nil, pendingVolumeRecovery == nil,
              let node = selectedVolumeNode, let snapshot = currentCatalog else { return false }
        return NativeActionReview(node.identity, action: .unmount, in: snapshot) != nil
    }

    var nativeOperationUnavailableReason: String? {
        DiskEjector.unavailableReason.isEmpty ? nil : DiskEjector.unavailableReason
    }

    func reviewVolumeOperation(_ operation: VolumeOperationKind) {
        let available = switch operation {
        case .mountReadOnly: canMountSelectedVolume(access: .readOnly)
        case .mountWritable: canMountSelectedVolume(access: .readWrite)
        case .unmount: canUnmountSelectedVolume
        }
        let action: NativeActionReview.Action = switch operation {
        case .mountReadOnly: .mount(.readOnly)
        case .mountWritable: .mount(.readWrite)
        case .unmount: .unmount
        }
        guard available, let node = selectedVolumeNode, let volume = selectedVolume,
              let snapshot = currentCatalog,
              let review = NativeActionReview(node.identity, action: action, in: snapshot) else { return }
        volumeOperation = VolumeOperationModel(volume: volume, kind: operation, hasActiveCopy: { [weak self] in
            guard let mount = self?.transfers.activeMount else { return false }
            return mount.disk == node.identity
        }) { [weak self] in
            guard let self else { return .refused("The app session ended before the request began.") }
            guard canRequestNativeOperation, !Task.isCancelled else {
                return .refused(String(localized: "The volume is no longer available for this request. Check active operations and try again."))
            }
            guard selectedVolume?.id == volume.id, review.isCurrent(in: currentCatalog),
                  devices.lazy.flatMap(\.volumes).first(where: { $0.id == volume.id }) == volume else {
                return .refused("The selected volume changed. Inspect it and create a new request.")
            }
            transfers.blockedVolumes.insert(node.identity)
            backups.blockedVolumes.insert(node.identity)
            recovery.blockedVolumes.insert(node.identity)
            if transfers.activeMount?.disk == node.identity {
                await transfers.cancelAndWait()
            }
            guard canRequestNativeOperation, !Task.isCancelled, selectedVolume?.id == volume.id,
                  review.isCurrent(in: currentCatalog) else {
                transfers.blockedVolumes.remove(node.identity)
                backups.blockedVolumes.remove(node.identity)
                recovery.blockedVolumes.remove(node.identity)
                return .refused(String(localized: "The volume or its availability changed while copies finished. Review the volume again."))
            }
            let outcome: VolumeOperationOutcome
            switch operation {
            case .mountReadOnly, .mountWritable:
                outcome = VolumeOperationOutcome(await volumeService.mount(node.identity, access: operation == .mountReadOnly ? .readOnly : .readWrite))
            case .unmount:
                outcome = VolumeOperationOutcome(await volumeService.unmount(node.identity))
            }
            if case .unknown = outcome {
                monitorPendingVolumeOperation(volume: node.identity)
            } else {
                transfers.blockedVolumes.remove(node.identity)
                backups.blockedVolumes.remove(node.identity)
                recovery.blockedVolumes.remove(node.identity)
            }
            await catalog.refresh()
            return outcome
        }
    }

    private func monitorPendingVolumeOperation(volume: DiskIdentity) {
        pendingVolumeRecovery?.cancel()
        pendingVolumeRecovery = Task { [weak self] in
            guard let self else { return }
            while await volumeService.hasPendingOSRequest() {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await catalog.refresh()
            transfers.blockedVolumes.remove(volume)
            backups.blockedVolumes.remove(volume)
            recovery.blockedVolumes.remove(volume)
            pendingVolumeRecovery = nil
        }
    }

    func reviewEject() {
        guard canEjectSelectedDevice, let device = selectedDevice, let identity = selectedIdentity,
              let snapshot = currentCatalog,
              let review = NativeActionReview(identity, action: .eject, in: snapshot) else { return }
        ejectReview = EjectReviewModel(device: device, hasActiveCopy: { [weak self] in
            self?.transfers.activePhysicalDisk == identity
        }) { [weak self] in
            guard let self else { return .refused("The app session ended before ejection began.") }
            guard canRequestNativeOperation, !Task.isCancelled else {
                return .refused(String(localized: "The device is no longer available for eject. Check active operations and try again."))
            }
            guard selectedIdentity == identity, review.isCurrent(in: currentCatalog),
                  devices.first(where: { $0.id == device.id }) == device else {
                return .refused("The device or its volumes changed. Inspect it and review eject again.")
            }
            transfers.blockedPhysicalDisks.insert(identity)
            backups.blockedPhysicalDisks.insert(identity)
            recovery.blockedPhysicalDisks.insert(identity)
            if transfers.activePhysicalDisk == identity {
                await transfers.cancelAndWait()
            }
            guard canRequestNativeOperation, !Task.isCancelled, selectedIdentity == identity,
                  review.isCurrent(in: currentCatalog) else {
                transfers.blockedPhysicalDisks.remove(identity)
                backups.blockedPhysicalDisks.remove(identity)
                recovery.blockedPhysicalDisks.remove(identity)
                return .refused(String(localized: "The device or its availability changed while copies finished. Review eject again."))
            }
            let result = await ejector.eject(identity)
            if case .outcomeUnknown = result {
                monitorPendingEject(physicalDisk: identity)
            } else {
                transfers.blockedPhysicalDisks.remove(identity)
                backups.blockedPhysicalDisks.remove(identity)
                recovery.blockedPhysicalDisks.remove(identity)
            }
            await catalog.refresh()
            return result
        }
    }

    private func monitorPendingEject(physicalDisk: DiskIdentity) {
        pendingEjectRecovery?.cancel()
        pendingEjectRecovery = Task { [weak self] in
            guard let self else { return }
            while await ejector.hasPendingOSRequest() {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await catalog.refresh()
            transfers.blockedPhysicalDisks.remove(physicalDisk)
            backups.blockedPhysicalDisks.remove(physicalDisk)
            recovery.blockedPhysicalDisks.remove(physicalDisk)
            pendingEjectRecovery = nil
            // Ending a pending request does not establish successful eject; retain its uncertain receipt.
        }
    }

    func updateDevices(_ newDevices: [DevicePresentation], finishesLoading: Bool = true) {
        devices = newDevices
        externalDevices = newDevices.filter { !$0.isProtected }
        protectedDevices = newDevices.filter(\.isProtected)
        if finishesLoading { isLoading = false }
        if case .device(let id) = selection, !newDevices.contains(where: { $0.id == id }) {
            selection = nil
        }
        if case .volume(let diskID, let volumeID) = selection,
           !newDevices.contains(where: { $0.id == diskID && $0.volumes.contains(where: { $0.id == volumeID }) }) {
            selection = nil
        }
        if let review = formatReview,
           !newDevices.contains(where: { $0 == review.device }) {
            formatReview = nil
        }
    }

    func reviewSelectedDevice() {
        guard canReviewSelectedDevice, let selectedDevice else {
            formatReview = nil
            operations.clearFormatSelection()
            return
        }
        if !isFixture || operations.isSelectionFixture {
            guard let snapshot = currentCatalog, let identity = selectedIdentity else {
                operations.clearFormatSelection()
                return
            }
            let request = WholeDeviceSelectionRequest(target: identity, catalog: snapshot)
            formatReview = nil
            operations.receiveDeviceSelection(request)
            selection = .operations
            return
        }
        formatReview = FormatReviewModel(device: selectedDevice, selectedVolume: selectedVolume)
    }

    func removeFixtureDevice() {
        guard isFixture, let selectedDevice else { return }
        updateDevices(devices.filter { $0.id != selectedDevice.id })
    }

    private func applyHistoryUXFixture(_ name: String) {
        guard isFixture, historyUXFixtureEnabled,
              ["copyHistoryMissing", "backupHistoryMissing", "recoveryHistoryMissing"].contains(name) else { return }
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let runIDs = [UUID(uuidString: "11111111-2222-3333-4444-000000000001")!,
                      UUID(uuidString: "11111111-2222-3333-4444-000000000002")!]
        for runID in runIDs {
            switch name {
            case "copyHistoryMissing": transfers.copyHistory.observe(.requested(id: runID, date: date, isSimulation: true))
            case "backupHistoryMissing": backups.backupHistory.observe(.request(runID: runID, jobID: runID, date: date, isSimulation: true))
            case "recoveryHistoryMissing": recovery.recoveryHistory.observe(.request(runID: runID, date: date, isSimulation: true))
            default: break
            }
        }
    }

    private func applyFixture(_ name: String) {
        if RecoveryHistoryModel.fixtureNames.contains(name) {
            updateDevices([])
            let request = RecoveryHistoryRecord.request(runID: UUID(), isSimulation: true)
            if ["recoveryHistoryComplete", "recoveryHistoryPartial", "recoveryHistoryCancelled"].contains(name) {
                let summary = RecoveryHistorySummary(candidateFiles: name == "recoveryHistoryPartial" ? 0 : 2,
                    candidateBytes: name == "recoveryHistoryPartial" ? 0 : 512,
                    scanCompleted: name != "recoveryHistoryPartial", cancelled: name == "recoveryHistoryCancelled",
                    sourceObservationUnchanged: true, issueDetailsOmitted: name != "recoveryHistoryComplete")
                recovery.recoveryHistory.observe(RecoveryHistoryRecord(schemaVersion: 1, id: request.id,
                    requested: request.requested, resultObserved: ActivityTimestamp(date: .now, provenance: .resultObserved),
                    phase: .receiptObserved, summary: summary, failure: nil, isSimulation: true))
            } else if name == "recoveryHistoryNoReceipt" { recovery.recoveryHistory.observe(request.failed(RecoveryFailure.io(0))) }
            else { recovery.recoveryHistory.observe(request) }
            applyHistoryUXFixture(name)
            recovery.recoveryHistory.focus(name == "recoveryHistoryMissing" ? UUID() : request.id)
            selection = .recovery
            return
        }
        if BackupHistoryModel.fixtureNames.contains(name) {
            updateDevices([])
            let request = BackupHistoryRecord.request(runID: UUID(), jobID: UUID(), isSimulation: true)
            if name == "backupHistoryVerified" || name == "backupHistoryPartial" {
                backups.backupHistory.observe(BackupHistoryRecord(schemaVersion: 1, id: request.id, jobID: request.jobID,
                    requested: request.requested, resultObserved: ActivityTimestamp(date: .now, provenance: .resultObserved),
                    phase: .receiptObserved, summary: .simulated(partial: name == "backupHistoryPartial"),
                    failure: nil, isSimulation: true))
            } else if name == "backupHistoryNoReceipt" { backups.backupHistory.observe(request.failed(TransferFailure.receiptUnavailable)) }
            else { backups.backupHistory.observe(request) }
            applyHistoryUXFixture(name)
            backups.backupHistory.focus(name == "backupHistoryMissing" ? UUID() : request.id)
            selection = .backups
            return
        }
        if CopyHistoryModel.fixtureNames.contains(name) {
            updateDevices([])
            transfers.applyCopyHistoryFixture(name)
            applyHistoryUXFixture(name)
            selection = .transfers
            return
        }
        if isFixture, let record = ActivityPresentationFixture.record(name, observed: activity.observation) {
            updateDevices([])
            activity.observe(record)
            activity.simulateReopen()
            selection = .activity
            return
        }
        if StorageAnalysisFixture.names.contains(name) {
            updateDevices([])
            storageAnalysis.acceptFolders(.success([URL(fileURLWithPath: "/fixture-only/analysis-root", isDirectory: true)]))
            selection = .storageAnalysis
            return
        }
        if ["activityFamilies", "activityPartial", "activityLimited", "activityExport"].contains(name) {
            updateDevices([])
            activity.applyFixture(name)
            selection = .activity
            return
        }
        if TransferResultsFixture(rawValue: name) != nil || finderFixture != nil {
            let snapshot = CatalogPresentation.readinessFixtureCatalog(
                finderFixture == .readOnlyNTFS ? "readinessNTFSReadOnly" : "readinessNative")
            currentCatalog = snapshot
            updateDevices(CatalogPresentation.devices(from: snapshot))
            nativeTransferDestinations = CatalogPresentation.destinations(from: snapshot)
            publishTransferDestinations()
            if TransferResultsFixture(rawValue: name) != nil {
                transfers.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/selected-source")]))
                transfers.selectedDestinationID = transfers.destinations.first?.id
                selection = .transfers
            } else if let device = devices.first, let volume = device.volumes.first {
                selection = .volume(device.id, volume.id)
            }
            return
        }
        if name.hasPrefix("readiness") {
            let snapshot = CatalogPresentation.readinessFixtureCatalog(name)
            currentCatalog = snapshot
            updateDevices(CatalogPresentation.devices(from: snapshot))
            nativeTransferDestinations = CatalogPresentation.destinations(from: snapshot)
            if name == "readinessFreshNTFS", let node = snapshot.disks.last,
               let mount = node.volume?.mount, let physical = snapshot.disks.first {
                let helperDisk = DiskIdentity(helperEpoch: UUID(uuidString: "00000000-0000-0000-0000-000000000088")!,
                    attachmentID: UUID(uuidString: "00000000-0000-0000-0000-000000000089")!, generation: 9,
                    bsdName: node.identity.bsdName, registryEntryID: node.identity.registryEntryID)
                let helperMount = MountIdentity(mountID: mount.mountID, generation: 9, disk: helperDisk,
                    filesystemID: mount.filesystemID, mountPath: mount.mountPath, accessMode: mount.accessMode,
                    ownerUserID: mount.ownerUserID)
                let helperPhysical = DiskIdentity(helperEpoch: helperDisk.helperEpoch,
                    attachmentID: UUID(uuidString: "00000000-0000-0000-0000-000000000090")!, generation: 9,
                    bsdName: physical.identity.bsdName, registryEntryID: physical.identity.registryEntryID)
                helperTransferDestination = TransferDestinationChoice(mount: helperMount, physicalDisk: helperPhysical,
                    label: "Fixture Data", filesystem: .ntfs, freshNTFS: FreshNTFSTransferBinding(
                        planID: UUID(), operationID: UUID(), sessionID: UUID(), helperEpoch: helperDisk.helperEpoch,
                        providerBuild: ProviderBuildIdentity(identifier: "fixture-only", version: "fixture", digest: "fixture")))
            }
            publishTransferDestinations()
            if operations.isCopyHandoffFixture {
                selection = .operations
                return
            }
            if ["readinessBusy", "readinessUnknown"].contains(name) { transfers.diskOperationBlocksCopy = true }
            transfers.acceptSources(.success([URL(fileURLWithPath: "/fixture-only/source.txt")]))
            if let device = devices.first, let volume = device.volumes.first { selection = .volume(device.id, volume.id) }
            return
        }
        if name.hasPrefix("selection") || operations.isJourneyFixture {
            let snapshot = HelperOperations.selectionFixtureCatalog(authoritative: false, name: name)
            currentCatalog = snapshot
            updateDevices(CatalogPresentation.devices(from: snapshot))
            if name == "selectionCopyDraining" { transfers.diskOperationBlocksCopy = true }
            return
        }
        if name == "discovering" {
            updateDevices([], finishesLoading: false)
            return
        }
        if name == "backupUncertainCopy" {
            let epoch = UUID()
            let physical = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1, bsdName: "disk80", registryEntryID: 800)
            let partition = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1, bsdName: "disk80s1", registryEntryID: 801)
            let mount = MountIdentity(mountID: UUID(), generation: 1, disk: partition, filesystemID: "81:1", mountPath: "/Volumes/Fixture Travel", accessMode: .readWrite)
            let snapshot = CatalogSnapshot(revision: 1, disks: [
                DiskSnapshot(identity: physical, displayName: "Fixture USB Drive", kind: .physical,
                    geometry: DiskGeometry(sizeBytes: 64_000_000_000, logicalSectorSize: 512, physicalSectorSize: 512),
                    isInternal: false, isRemovable: true, isWritable: true, transport: "USB", partitionScheme: .gpt, topologyComplete: true),
                DiskSnapshot(identity: partition, displayName: "Travel", kind: .partition, parentIDs: [physical.attachmentID],
                    isInternal: false, isRemovable: true, isWritable: true,
                    volume: VolumeSnapshot(filesystem: .exfat, label: "Travel", mount: mount), topologyComplete: true)
            ], protectionComplete: false, observationsCurrent: true)
            updateDevices(CatalogPresentation.devices(from: snapshot))
            transfers.updateDestinations(CatalogPresentation.destinations(from: snapshot))
            selection = .transfers
            return
        }
        if name == "error" {
            discoveryError = "Device information could not be read. Reconnect the device, then reopen TernDrive. No disk operations were attempted."
            isLoading = false
            return
        }
        if name == "empty" {
            updateDevices([])
            return
        }
        let archive = VolumePresentation(id: "fixture-volume-1", name: "Archive", filesystem: "NTFS", filesystemKind: .ntfs, access: .mounted("/Volumes/Fixture Archive", .readOnly))
        let external = DevicePresentation(id: "fixture-attachment-1-generation-1", name: "Portable SSD", locator: "Fixture A", sizeBytes: 1_000_000_000_000, transport: "USB", isProtected: false, restriction: nil, volumes: [archive])
        let second = DevicePresentation(id: "fixture-attachment-2-generation-1", name: "Portable SSD", locator: "Fixture B", sizeBytes: 500_000_000_000, transport: "USB", isProtected: false, restriction: nil, volumes: [VolumePresentation(id: "fixture-volume-2", name: "Travel", filesystem: "exFAT", filesystemKind: .exfat, access: .unmounted)])
        let system = DevicePresentation(id: "fixture-system-generation-1", name: "Internal Storage", locator: "Fixture system disk", sizeBytes: 1_000_000_000_000, transport: nil, isProtected: true, restriction: "Internal and startup storage is protected. Disk operations are unavailable.", volumes: [])
        updateDevices(name == "readOnly" ? [external] : [external, second, system])
        if name == "readOnly" { selection = .volume(external.id, archive.id) }
        if name == "ejectSuccess" || name == "ejectBusy" || name == "ejectUnknown" {
            selection = .device(external.id)
            ejectReview = EjectReviewModel(device: external, hasActiveCopy: { false }) {
                switch name {
                case "ejectSuccess": .ejected
                case "ejectBusy": .failedUnmount("Fixture: a file is open in another application.")
                default: .outcomeUnknown("Fixture: macOS has not returned an eject result.")
                }
            }
        }
        if name == "mountReadOnlySuccess" || name == "mountAccessMismatch" || name == "unmountSuccess" {
            let nativeVolume = VolumePresentation(id: "fixture-native-volume", name: "Travel", filesystem: "exFAT", filesystemKind: .exfat,
                                                 access: name == "unmountSuccess" ? .mounted("/Volumes/Fixture Travel", .readWrite) : .unmounted)
            let nativeDevice = DevicePresentation(id: "fixture-native-attachment", name: "Travel Drive", locator: "Fixture C",
                sizeBytes: 64_000_000_000, transport: "USB", isProtected: false, restriction: nil, volumes: [nativeVolume])
            updateDevices([nativeDevice])
            selection = .volume(nativeDevice.id, nativeVolume.id)
            volumeOperation = VolumeOperationModel(volume: nativeVolume, kind: name == "unmountSuccess" ? .unmount : .mountReadOnly,
                                                   hasActiveCopy: { false }) {
                switch name {
                case "unmountSuccess": return .unmounted
                case "mountAccessMismatch": return .failed("Fixture: the observed mount access did not match read-only. The mount was not accepted.")
                default:
                    return .mounted(MountIdentity(mountID: UUID(), generation: 1,
                        disk: DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "fixture-volume"),
                        filesystemID: "fixture", mountPath: "/Volumes/Fixture Travel", accessMode: .readOnly))
                }
            }
        }
    }

    func simulateFixtureAnalysisQuit() async {
        guard storageAnalysisFixture != nil else { return }
        await prepareToQuit()
        fixtureAnalysisQuitFinished = true
    }

    func simulateFixtureSelectionReception() {
        guard isFixture, !operations.isSelectionFixture, let snapshot = currentCatalog,
              let identity = snapshot.disks.first?.identity else { return }
        operations.receiveDeviceSelection(WholeDeviceSelectionRequest(target: identity, catalog: snapshot))
        selection = .operations
    }

    func showActivityRecord(_ key: ActivityRecordKey) {
        guard !isClosing, activity.records.contains(where: { $0.key == key }) else { return }
        activity.focusedKey = key
        selection = key.family.owningSelection
        if key.family == .copy { transfers.copyHistory.focus(key.runID) }
        if key.family == .backup { backups.backupHistory.focus(key.runID) }
        if key.family == .recovery { recovery.recoveryHistory.focus(key.runID) }
    }

    func simulateFixtureMountReplacement() {
        guard fixture == "readinessFreshNTFS" else { return }
        let snapshot = CatalogPresentation.readinessFixtureCatalog("readinessReplaced")
        currentCatalog = snapshot
        helperTransferDestination = nil
        nativeTransferDestinations = []
        publishTransferDestinations()
        updateDevices(CatalogPresentation.devices(from: snapshot))
        if let device = devices.first, let volume = device.volumes.first { selection = .volume(device.id, volume.id) }
    }

    func simulateFixtureCopyRevocation() {
        guard operations.isCopyHandoffFixture else { return }
        operations.revokeCopyDestination()
    }

    func simulateFixtureCopyCompetition() {
        guard operations.isCopyHandoffFixture, let receipt = operations.receipts.first else { return }
        transfers.blockedPhysicalDisks.insert(receipt.plan.draft.target)
    }
}
