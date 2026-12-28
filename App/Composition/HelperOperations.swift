import AppKit
import Foundation
import Observation
import DiskDomain
import FilesystemProviders
import HelperClient
import OperationContracts
import TransferKit

enum JourneyFixture: String, Sendable {
    case happy = "journeyHappy", mountFailed = "journeyMountFailed"
    case lookupJournaled = "journeyLookupJournaled", lookupInFlight = "journeyLookupInFlight"
    case lookupUnknown = "journeyLookupUnknown", lookupRejected = "journeyLookupRejected"
    case lookupForeign = "journeyLookupForeign"
    case copyReplaced = "journeyCopyReplaced", publicationUnknown = "journeyPublicationUnknown"
    case ejectInterrupted = "journeyEjectInterrupted", ejectBusy = "journeyEjectBusy"
    case externalRemoval = "journeyExternalRemoval"

    var losesFirstReply: Bool {
        switch self {
        case .lookupJournaled, .lookupInFlight, .lookupUnknown, .lookupRejected, .lookupForeign: true
        default: false
        }
    }

    var suspendsCopy: Bool { self == .copyReplaced || self == .publicationUnknown }
}

struct HelperFormatTarget: Identifiable, Sendable {
    let disk: DiskSnapshot
    let restriction: LocalizedStringResource?
    var id: UUID { disk.id }
}

struct HelperFormatReview: Identifiable, Equatable, Sendable {
    let plan: PreparedOperation
    let target: DiskSnapshot
    let affected: [DiskSnapshot]
    var mountAfterFormatting = true
    var id: UUID { plan.id }
}

/// The app owns observation and confirmation; the helper owns committed work and mounts.
@MainActor
@Observable
final class HelperOperations: Equatable {
    private(set) var targets: [HelperFormatTarget] = []
    private(set) var review: HelperFormatReview?
    private(set) var receipts: [SavedHelperOperation] = [] {
        didSet { activityReceiptsChanged(receipts) }
    }
    @ObservationIgnored var activityReceiptsChanged: @MainActor ([SavedHelperOperation]) -> Void = { _ in }
    private(set) var isBusy = false
    private(set) var hasLoaded = false
    private(set) var mutationAvailable = false
    private(set) var message: LocalizedStringResource?
    private(set) var safeToRemovePlanID: UUID?
    private(set) var verifiedPlanIDs: Set<UUID> = []
    private(set) var recoveryUncertain = false
    private(set) var copyDestination: TransferDestinationChoice?
    private(set) var finderSelection: FinderVolumeSelection?
    var selectedTargetID: UUID? {
        didSet {
            if oldValue != selectedTargetID {
                invalidateReview()
                finderSelection = nil
                sidebarRequest = nil
                selectionGeneration = UUID()
            }
        }
    }
    var label = "Untitled" { didSet { if oldValue != label { invalidateReview() } } }
    var confirmation = ""
    struct EjectConfirmation {
        let id: UUID
        let action: HelperReceiptAction
    }
    private(set) var ejectConfirmation: EjectConfirmation?
    var automaticallyMountAfterFormatting = true {
        didSet {
            if !isFixture { UserDefaults.standard.set(automaticallyMountAfterFormatting, forKey: "mountAfterFormatting") }
        }
    }
    var presentedReview: HelperFormatReview? {
        get { review }
        set { if newValue == nil { invalidateReview() } }
    }
    var isShowingEjectConfirmation: Bool {
        get { ejectConfirmation != nil }
        set { if !newValue { ejectConfirmation = nil } }
    }
    let isFixture: Bool
    private let selectionFixture: String?
    var isSelectionFixture: Bool { selectionFixture != nil }
    let isJourneyFixture: Bool
    let journeyFixture: JourneyFixture?
    private let journeyMountFails: Bool
    private var journeyCompetingOperationPending = false
    private(set) var journeyPreparedCount = 0
    private(set) var journeyCommitCount = 0
    private(set) var journeyMountCount = 0
    private(set) var journeyCaptureCount = 0
    private(set) var journeyUnmountCount = 0
    private(set) var journeyWorkerExitCount = 0
    private(set) var journeyEjectCount = 0
    private(set) var journeyLookupCount = 0
    private(set) var journeyEjectRequestCount = 0
    private(set) var journeyEjectPending = false
    private(set) var journeyRestartCount = 0
    private(set) var journeyReplacementMount: MountIdentity?
    @ObservationIgnored private var journeyOriginalIntent: SavedHelperOperation?
    @ObservationIgnored private var journeySavedIntent: Data?
    @ObservationIgnored private var journeyOwnerUID: UInt32?
    @ObservationIgnored private var journeyJournaledStatus: HelperOperationStatus?
    @ObservationIgnored private var journeyRecoveryEpoch: UUID?
    @ObservationIgnored private var journeyEjectWaiter: CheckedContinuation<Void, Never>?
    let isCopyHandoffFixture: Bool
    private var usesFixtureCopyVerifier: Bool { isCopyHandoffFixture || isJourneyFixture }
    private(set) var fixtureCopyVerificationPending = false
    private(set) var fixtureCopyStopped = false
    private let transfers: TransferModel
    @ObservationIgnored private let client = AuthenticatedHelperClient()
    @ObservationIgnored private var handshake: HelperHandshake?
    @ObservationIgnored private var sidebarRequest: WholeDeviceSelectionRequest?
    @ObservationIgnored private var selectionGeneration = UUID()
    @ObservationIgnored private var discoveryGeneration = UUID()
    @ObservationIgnored private var selectionExpirationTask: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var expirationTask: Task<Void, Never>?
    @ObservationIgnored private var shuttingDown = false
    @ObservationIgnored private var authorizationBoundaryPending = false
    @ObservationIgnored private var authorizationBoundaryWaiter: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var fixtureLookup: HelperCommitLookup?
    @ObservationIgnored private var fixtureReviewEnabled = false
    @ObservationIgnored private var restoringStartupReceipts = false
    @ObservationIgnored private var pendingStartupFinderRequest: (id: UUID, result: Result<FinderVolumeRequest, FinderVolumeSelectionFailure>)?
    @ObservationIgnored private var startupFinderExpirationTask: Task<Void, Never>?
    @ObservationIgnored private var copyObservationTask: Task<Void, Never>?
    @ObservationIgnored private var copyAdmissionGeneration = UUID()
    @ObservationIgnored private let receiptUpdates = ReceiptUpdateQueue()
    @ObservationIgnored private var fixtureCopyVerification: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var fixtureCopyDestination: TransferDestinationChoice?
    @ObservationIgnored private var fixtureCopyStopTask: Task<Void, Never>?
    @ObservationIgnored var nativeOperationPending: @MainActor () -> Bool = { false }
    @ObservationIgnored var finderMountOpener = FinderMountOpener.disabled
    @ObservationIgnored var otherFileJobRunning: @MainActor () -> Bool = { false }
    private var mutationAdmissionBlocked: Bool {
        nativeOperationPending() || otherFileJobRunning() || journeyCompetingOperationPending
    }
    @ObservationIgnored var copyDestinationChanged: @MainActor (TransferDestinationChoice?) -> Void = { _ in }
    @ObservationIgnored var onChooseCopyDestination: @MainActor (TransferDestinationChoice) -> Void = { _ in }

    init(transfers: TransferModel, fixture: String?) {
        self.transfers = transfers
        isFixture = fixture != nil
        let journey = fixture.flatMap(JourneyFixture.init(rawValue:))
        journeyFixture = journey
        selectionFixture = fixture.flatMap { $0.hasPrefix("selection") || journey != nil ? $0 : nil }
        isJourneyFixture = journey != nil
        journeyMountFails = journey == .mountFailed
        isCopyHandoffFixture = fixture == "readinessFreshHandoff"
        automaticallyMountAfterFormatting = fixture == nil
            ? UserDefaults.standard.object(forKey: "mountAfterFormatting") as? Bool ?? true : true
        client.onConnectionEnded = { [weak self] in
            guard let self else { return }
            self.clearFormatSelection()
            self.verifiedPlanIDs.removeAll()
            self.ejectConfirmation = nil
            self.safeToRemovePlanID = nil
            self.mutationAvailable = false
            self.revokeCopyDestination()
            self.message = "The helper connection ended. Refresh status to recover recorded work, or refresh the device list for a new review. No erase request will be repeated."
        }
        if let fixture, fixture.hasPrefix("helper") { installFixture(fixture) }
        if let fixture, fixture.hasPrefix("readiness") {
            hasLoaded = true
            if !["readinessMissing", "readinessMismatch"].contains(fixture) {
                handshake = HelperHandshake(version: HelperProtocolIdentity.version, sessionID: UUID(), helperEpoch: UUID(),
                    mutationAvailable: fixture != "readinessUnqualified")
                mutationAvailable = fixture != "readinessUnqualified"
            }
        }
        if let selectionFixture {
            hasLoaded = true
            fixtureReviewEnabled = true
            mutationAvailable = selectionFixture != "selectionUnavailable"
            let snapshot = Self.selectionFixtureCatalog(authoritative: true, name: "selectionHappy")
            targets = snapshot.disks.filter { $0.kind == .physical && $0.isInternal == false }.map {
                HelperFormatTarget(disk: $0, restriction: Self.restriction(for: $0, in: snapshot))
            }
            selectedTargetID = targets.first?.id
            if selectionFixture == "selectionBusy" { isBusy = true }
            if selectionFixture == "selectionUnresolved" { recoveryUncertain = true }
        }
        if isCopyHandoffFixture { installFixture("readinessFreshHandoff") }
    }

    nonisolated static func == (lhs: HelperOperations, rhs: HelperOperations) -> Bool { lhs === rhs }

    var selectedTarget: HelperFormatTarget? { targets.first { $0.id == selectedTargetID } }
    var isAuthenticated: Bool {
        guard let handshake else { return false }
        return isFixture || client.sessionID == handshake.sessionID
    }
    var formatAvailability: LocalizedStringResource {
        if !hasLoaded { return "Checking authenticated helper readiness…" }
        if !isAuthenticated { return "Matching authenticated helper unavailable. Open Providers to check the protected installation and signing; no format request can be prepared." }
        if !mutationAvailable { return "No qualified format provider is available from the authenticated helper. Check Disk Operations; installed tools alone do not enable formatting." }
        return "The authenticated helper advertises NTFS formatting. Review an eligible whole device in Disk Operations; formatting and mounting remain separate outcomes."
    }
    var labelIssue: LocalizedStringResource? {
        let issues = LabelPolicy.validate(label, for: .ntfs)
        if issues.contains(.empty) { return "Enter a volume label." }
        if issues.contains(.tooLong) { return "Use a volume label of at most 32 UTF-16 code units." }
        if label.contains(",") { return "Commas are unavailable in NTFS volume labels with this provider. Choose a label without commas." }
        if !issues.isEmpty { return "The volume label contains a reserved name, control character, or character that NTFS does not allow. Avoid slashes, quotation marks, colons, asterisks, question marks, angle brackets, and vertical bars." }
        if (try? NTFSMountLabel(label)) == nil { return "This label cannot be used by the installed NTFS mount provider. Choose a shorter label without control characters." }
        return nil
    }
    var hasUnresolvedOperation: Bool {
        recoveryUncertain || receipts.contains { receipt in
            if receipt.rejectedBeforeAdmission != nil { return false }
            guard let phase = receipt.status?.phase else { return true }
            return ![.ejectedOwned, .externallyRemoved, .cancelledBeforeMutation, .failedBeforeMutation].contains(phase)
        }
    }
    var canPrepare: Bool {
        (!isFixture || isSelectionFixture) && !isBusy && !shuttingDown && !transfers.isRunning &&
        !transfers.diskOperationBlocksCopy && !hasUnresolvedOperation && mutationAvailable &&
        !mutationAdmissionBlocked &&
        handshake != nil && (isSelectionFixture ? handshake?.sessionID : client.sessionID) == handshake?.sessionID &&
        (sidebarRequest.map { (0...WholeDeviceSelectionPolicy.maximumAge).contains(Date().timeIntervalSince($0.capturedAt)) } ?? true) &&
        selectedTarget?.restriction == nil && selectedTarget != nil && labelIssue == nil
    }
    var canCommit: Bool {
        guard (!isFixture || fixtureReviewEnabled), !isBusy, !shuttingDown, !transfers.isRunning, !hasUnresolvedOperation,
              !mutationAdmissionBlocked,
              let review, review.plan.expiresAt > Date(), let handshake,
              (isFixture ? handshake.sessionID : client.sessionID) == handshake.sessionID,
              review.plan.clientSessionID == handshake.sessionID,
              review.plan.helperEpoch == handshake.helperEpoch else { return false }
        return confirmation == review.target.displayName
    }

    var canReceiveDeviceSelection: Bool {
        !isBusy && !shuttingDown && !hasUnresolvedOperation && !transfers.isRunning &&
        !transfers.diskOperationBlocksCopy && !mutationAdmissionBlocked && !restoringStartupReceipts
    }

    func clearFormatSelection() {
        selectionGeneration = UUID()
        selectionExpirationTask?.cancel()
        selectionExpirationTask = nil
        pendingStartupFinderRequest = nil
        startupFinderExpirationTask?.cancel()
        startupFinderExpirationTask = nil
        invalidateReview()
        sidebarRequest = nil
        finderSelection = nil
        selectedTargetID = nil
        targets = []
    }

    func revalidateDeviceSelection(in catalog: CatalogSnapshot) {
        guard let sidebarRequest, !WholeDeviceSelectionPolicy.remainsCurrent(sidebarRequest, in: catalog) else { return }
        clearFormatSelection()
        message = "The selected drive changed or its protection checks are incomplete. Select the current drive again. No format request was sent."
    }

    func receiveDeviceSelection(_ request: WholeDeviceSelectionRequest) {
        clearFormatSelection()
        guard !isFixture || isSelectionFixture else {
            message = "Fixture preview: selected-device reception is disabled. No helper connection or request was made."
            return
        }
        guard canReceiveDeviceSelection else {
            message = "Finish or reconcile the current operation and copies before reviewing another drive."
            return
        }
        let generation = selectionGeneration
        sidebarRequest = request
        run {
            do {
                let catalog: CatalogSnapshot
                if let fixture = self.selectionFixture {
                    if fixture == "selectionUnavailable" { throw HelperFailure.signingNotConfigured }
                    if fixture == "selectionDelayed" { try await Task.sleep(for: .seconds(6)) }
                    catalog = Self.selectionFixtureCatalog(authoritative: true, name: fixture)
                    self.handshake = HelperHandshake(version: HelperProtocolIdentity.version, sessionID: UUID(),
                        helperEpoch: catalog.disks[0].identity.helperEpoch, mutationAvailable: true)
                } else {
                    try await self.connect()
                    var current = try await self.readCatalog()
                    if current.observedAt < request.capturedAt {
                        try await Task.sleep(for: .milliseconds(1100))
                        current = try await self.readCatalog()
                    }
                    catalog = current
                }
                guard !Task.isCancelled, !self.shuttingDown, self.selectionGeneration == generation,
                      self.canReceiveSelectionResult else { throw HelperFailure.targetChanged }
                let target = try WholeDeviceSelectionPolicy.select(request, in: catalog)
                guard Self.restriction(for: target, in: catalog) == nil else { throw WholeDeviceSelectionFailure.ineligibleDevice }
                self.targets = [HelperFormatTarget(disk: target, restriction: nil)]
                self.selectedTargetID = target.id
                self.sidebarRequest = request
                self.label = "Untitled"
                self.scheduleSelectionExpiration(request)
                if !self.mutationAvailable {
                    self.message = "The selected drive was identified, but NTFS formatting is unavailable with this installed provider."
                }
            } catch {
                self.clearFormatSelection()
                throw error
            }
        }
    }

    private var canReceiveSelectionResult: Bool {
        !shuttingDown && !hasUnresolvedOperation && !transfers.isRunning &&
        !transfers.diskOperationBlocksCopy && !mutationAdmissionBlocked
    }

    private func scheduleSelectionExpiration(_ request: WholeDeviceSelectionRequest) {
        selectionExpirationTask?.cancel()
        let generation = selectionGeneration
        selectionExpirationTask = Task { [weak self] in
            let remaining = WholeDeviceSelectionPolicy.maximumAge - Date().timeIntervalSince(request.capturedAt)
            do { try await Task.sleep(for: .seconds(max(0, remaining))) } catch { return }
            guard let self, !shuttingDown, selectionGeneration == generation, review == nil else { return }
            clearFormatSelection()
            message = "The drive selection expired. Select the current drive again before preparing a plan."
        }
    }

    func start() {
        guard !hasLoaded, !isFixture else { return }
        hasLoaded = true
        transfers.diskOperationBlocksCopy = true
        restoringStartupReceipts = true
        run {
            try await self.loadReceipts()
            guard !self.receipts.isEmpty else { return }
            try await self.connect()
            try await self.refreshSavedStatuses()
        }
    }

    func refreshTargets() {
        guard !isFixture, !isBusy, !shuttingDown, !hasUnresolvedOperation else { return }
        invalidateReview()
        sidebarRequest = nil
        selectionExpirationTask?.cancel()
        selectionExpirationTask = nil
        finderSelection = nil
        let generation = selectionGeneration
        run {
            try await self.connect()
            let catalog = try await self.readCatalog()
            guard !Task.isCancelled, self.selectionGeneration == generation else { throw HelperFailure.targetChanged }
            self.targets = catalog.disks.filter { $0.kind == .physical && $0.isInternal == false }.map { disk in
                HelperFormatTarget(disk: disk, restriction: Self.restriction(for: disk, in: catalog))
            }
            if !self.targets.contains(where: { $0.id == self.selectedTargetID }) { self.selectedTargetID = nil }
            if !self.mutationAvailable { self.message = "The helper is authenticated, but formatting is unavailable with this installed provider." }
            else if self.targets.isEmpty { self.message = "The helper did not discover an external physical device." }
        }
    }

    /// Finder supplies an advisory mount observation. Only the fresh helper catalog selects a target.
    func receiveFinderRequest(_ result: Result<FinderVolumeRequest, FinderVolumeSelectionFailure>) {
        guard !isFixture, !shuttingDown else { return }
        if restoringStartupReceipts {
            guard !transfers.isRunning, !mutationAdmissionBlocked,
                  recoveryUncertain || !hasUnresolvedOperation else {
                message = "Finish the current operation or copy before opening a format request from Finder."
                return
            }
            queueFinderRequestDuringStartup(result)
            return
        }
        guard !isBusy, !hasUnresolvedOperation, !transfers.isRunning, !mutationAdmissionBlocked else {
            message = "Finish the current operation or copy before opening a format request from Finder."
            return
        }
        clearFormatSelection()
        let generation = selectionGeneration
        switch result {
        case .failure(let error):
            message = "\(error.localizedDescription)"
        case .success(let request):
            run {
                try await self.connect()
                var catalog = try await self.readCatalog()
                // A normal helper refresh can reuse a coherent catalog for one second.
                // Wait out that cache once without weakening the selection's freshness checks.
                if catalog.observedAt < request.capturedAt {
                    try await Task.sleep(for: .milliseconds(1100))
                    catalog = try await self.readCatalog()
                }
                guard !Task.isCancelled, self.selectionGeneration == generation,
                      self.canReceiveSelectionResult else { throw HelperFailure.targetChanged }
                let selected = try FinderVolumeSelectionPolicy.select(request, in: catalog)
                let restriction = Self.restriction(for: selected.physicalDevice, in: catalog)
                self.targets = [HelperFormatTarget(disk: selected.physicalDevice, restriction: restriction)]
                self.selectedTargetID = selected.physicalDevice.id
                self.finderSelection = selected
                self.label = "Untitled"
                if !self.mutationAvailable {
                    self.message = "The selected drive was identified, but NTFS formatting is unavailable with this installed provider."
                }
            }
        }
    }

    private func queueFinderRequestDuringStartup(_ result: Result<FinderVolumeRequest, FinderVolumeSelectionFailure>) {
        guard pendingStartupFinderRequest == nil else {
            message = "TernDrive is restoring its operation history before checking the first Finder selection."
            return
        }
        let lifetime: TimeInterval
        if case .success(let request) = result {
            let age = Date().timeIntervalSince(request.capturedAt)
            guard age.isFinite, age >= 0, age < FinderVolumeSelectionPolicy.maximumAge else {
                message = "The Finder selection expired. Select the drive again."
                return
            }
            lifetime = FinderVolumeSelectionPolicy.maximumAge - age
        } else {
            lifetime = FinderVolumeSelectionPolicy.maximumAge
        }
        let id = UUID()
        pendingStartupFinderRequest = (id, result)
        startupFinderExpirationTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(lifetime)) } catch { return }
            guard let self, !shuttingDown, pendingStartupFinderRequest?.id == id else { return }
            pendingStartupFinderRequest = nil
            startupFinderExpirationTask = nil
            message = "The Finder selection expired while TernDrive restored its operation history. Select the drive again."
        }
    }

    private func finishStartupReceiptRestoration() {
        restoringStartupReceipts = false
        startupFinderExpirationTask?.cancel()
        startupFinderExpirationTask = nil
        let pending = pendingStartupFinderRequest?.result
        pendingStartupFinderRequest = nil
        guard !shuttingDown, let pending else { return }
        receiveFinderRequest(pending)
    }

    func prepare() {
        guard canPrepare, let target = selectedTarget?.disk else { return }
        let generation = selectionGeneration
        let draft = FormatDraft(target: target.identity, scope: .wholeDisk, filesystem: .ntfs, scheme: .gpt, label: label)
        invalidateReview()
        run {
            defer { if self.review == nil { self.clearFormatSelection() } }
            guard let handshake = self.handshake,
                  (self.isSelectionFixture ? handshake.sessionID : self.client.sessionID) == handshake.sessionID else {
                throw HelperFailure.unauthorizedSession
            }
            if let request = self.sidebarRequest {
                let catalog = try await self.selectionCatalog()
                do {
                    guard try WholeDeviceSelectionPolicy.select(request, in: catalog).identity == target.identity else {
                        throw HelperFailure.targetChanged
                    }
                } catch {
                    self.clearFormatSelection()
                    throw error
                }
            }
            if let selected = self.finderSelection {
                let catalog = try await self.readCatalog()
                guard selected.physicalDevice.identity == target.identity,
                      catalog.disk(id: selected.volume.id)?.identity == selected.volume.identity,
                      catalog.disk(id: selected.volume.id)?.volume?.mount == selected.volume.volume?.mount else {
                    self.finderSelection = nil
                    self.selectedTargetID = nil
                    self.targets = []
                    throw HelperFailure.targetChanged
                }
            }
            let requestID = UUID()
            let plan: PreparedOperation
            if self.isSelectionFixture {
                guard let geometry = target.geometry else { throw HelperFailure.targetChanged }
                let catalog = try await self.selectionCatalog()
                let decision = EligibilityPolicy.evaluate(target: target.identity, scope: .wholeDisk, in: catalog)
                let initial = PreparedOperation(id: UUID(), requestID: requestID, clientSessionID: handshake.sessionID,
                    helperEpoch: handshake.helperEpoch, draft: draft, topologyRevision: catalog.revision,
                    affectedIdentities: decision.affectedIdentities,
                    providerBuild: ProviderBuildIdentity(identifier: "Fixture provider", version: "fixture", digest: String(repeating: "0", count: 64)),
                    createdAt: Date(), expiresAt: Date().addingTimeInterval(120),
                    wholeDiskLayout: WholeDiskLayout(geometry: geometry, scheme: .gpt,
                        partitions: [PartitionExtent(startBytes: 1_048_576, lengthBytes: geometry.sizeBytes - 2_097_152,
                            typeIdentifier: "fixture")]))
                plan = initial.withDigest(try PlanFingerprint.digest(initial))
                if self.isJourneyFixture { self.journeyPreparedCount += 1 }
            } else {
                guard case .prepared(let prepared) = try await self.client.request(.prepareFormat(draft), requestID: requestID) else {
                    throw HelperFailure.incompatibleProtocol
                }
                plan = prepared
            }
            guard plan.requestID == requestID, plan.draft == draft,
                  plan.helperEpoch == handshake.helperEpoch, plan.clientSessionID == handshake.sessionID,
                  plan.digest == (try PlanFingerprint.digest(plan)), plan.expiresAt > Date(),
                  plan.partitionPreservation == nil, plan.wholeDiskLayout?.scheme == .gpt,
                  plan.wholeDiskLayout?.geometry == target.geometry else { throw HelperFailure.planMismatch }
            let current = try await self.selectionCatalog()
            if let request = self.sidebarRequest {
                guard try WholeDeviceSelectionPolicy.select(request, in: current).identity == target.identity else {
                    throw HelperFailure.targetChanged
                }
            }
            let decision = EligibilityPolicy.evaluate(target: draft.target, scope: .wholeDisk, in: current)
            guard !Task.isCancelled, self.selectionGeneration == generation, self.selectedTarget?.disk == target,
                  self.canReceiveSelectionResult,
                  current.observationsCurrent, current.protectionComplete, decision.isEligible,
                  current.disk(id: target.id) == target,
                  Set(decision.affectedIdentities) == Set(plan.affectedIdentities), plan.expiresAt > Date() else {
                throw HelperFailure.targetChanged
            }
            let affected = plan.affectedIdentities.compactMap { identity in current.disks.first { $0.identity == identity } }
            guard affected.count == plan.affectedIdentities.count else { throw HelperFailure.targetChanged }
            self.review = HelperFormatReview(plan: plan, target: target, affected: affected,
                                            mountAfterFormatting: self.automaticallyMountAfterFormatting)
            self.confirmation = ""
            self.selectionExpirationTask?.cancel()
            self.selectionExpirationTask = nil
            self.scheduleReviewExpiration(plan)
        }
    }

    func setReviewedMountAfterFormatting(_ enabled: Bool) {
        guard var reviewed = review, reviewed.mountAfterFormatting != enabled else { return }
        reviewed.mountAfterFormatting = enabled
        review = reviewed
        confirmation = ""
    }

    private func refusalBeforeCommit(_ plan: PreparedOperation,
                                     generation: (discovery: UUID, selection: UUID)) -> HelperFailure? {
        HelperReceiptAction.refusalBeforeCommit(plan, handshake: handshake, sessionID: client.sessionID,
            observationCurrent: discoveryGeneration == generation.discovery && selectionGeneration == generation.selection,
            permitsOperation: !Task.isCancelled && !shuttingDown && !mutationAdmissionBlocked &&
                !transfers.isRunning && !hasUnresolvedOperation && mutationAvailable,
            now: Date())
    }

    func commitReviewedPlan() {
        guard canCommit, let reviewed = review else { return }
        if isJourneyFixture {
            commitJourneyFixture(reviewed)
            return
        }
        // Interactive review fixtures exercise admission presentation without credentials,
        // receipt persistence, XPC, or disk requests.
        guard !isFixture else {
            invalidateReview()
            message = "Fixture confirmation completed. No disk request was sent."
            return
        }
        // Disable duplicate submission synchronously, before authorization can suspend.
        review = nil
        expirationTask?.cancel()
        confirmation = ""
        transfers.diskOperationBlocksCopy = true
        authorizationBoundaryPending = true
        let generation = (discovery: discoveryGeneration, selection: selectionGeneration)
        run {
            if let refusal = self.refusalBeforeCommit(reviewed.plan, generation: generation) { throw refusal }
            let broker = FormatAuthorization()
            let lease = try await broker.requestFormatRight()
            do {
                if let refusal = self.refusalBeforeCommit(reviewed.plan, generation: generation) { throw refusal }
                let receipt = SavedHelperOperation(plan: reviewed.plan, target: reviewed.target, affected: reviewed.affected,
                                                   commitRequestID: UUID(), status: nil)
                // Once this exclusive durable intent exists, no path automatically commits it again.
                try await OperationReceiptStore.save(receipt, createOnly: true)
                // Check before inserting this unresolved intent into hasUnresolvedOperation.
                // Only a known local stop before the first send is a pre-admission refusal.
                let refusal = self.refusalBeforeCommit(reviewed.plan, generation: generation)
                self.receipts.insert(receipt, at: 0)
                if let refusal {
                    try await self.recordRefusal(refusal, for: receipt)
                    throw refusal
                }
                let response: HelperResponseBody
                do {
                    response = try await self.client.request(
                        .commit(planID: receipt.plan.id, digest: receipt.plan.digest, authorization: lease.externalForm),
                        requestID: receipt.commitRequestID)
                } catch let failure as HelperFailure where Self.isConfirmedPreAdmissionRefusal(failure) {
                    try await self.recordRefusal(failure, for: receipt)
                    throw failure
                }
                guard case .status(let status) = response else { throw HelperFailure.incompatibleProtocol }
                var automaticMount = FreshFormatAutomountIntent(plan: reviewed.plan,
                    acceptedOperationID: status.operationID, enabled: reviewed.mountAfterFormatting)
                try await self.accept(status, for: receipt.id)
                try await self.poll(receipt.id)
                if let completed = self.receipts.first(where: { $0.id == receipt.id })?.status,
                   automaticMount.consume(status: completed, sessionID: self.client.sessionID,
                       helperEpoch: self.handshake?.helperEpoch,
                       permitsOperation: !Task.isCancelled && !self.shuttingDown && !self.mutationAdmissionBlocked &&
                           !self.transfers.isRunning && self.verifiedPlanIDs.contains(receipt.id)) {
                    // This continuation belongs only to the live confirmed format request.
                    // Status recovery and application restart never enter this path.
                    self.authorizationBoundaryPending = true
                    guard case .status(let mounted) = try await self.client.request(
                        .mountFreshlyFormatted(operationID: completed.operationID, authorization: lease.externalForm)) else {
                        throw HelperFailure.incompatibleProtocol
                    }
                    self.resolveAuthorizationBoundary()
                    try await self.accept(mounted, for: receipt.id)
                    try await self.poll(receipt.id)
                }
                await broker.release(lease.id)
            } catch {
                await broker.release(lease.id)
                throw error
            }
        }
    }

    func reconnect() {
        guard !isBusy, !shuttingDown else { return }
        invalidateReview()
        if isFixture {
            if journeyFixture?.losesFirstReply == true {
                run { try await self.recoverJourneyIntent(restarting: false) }
                return
            }
            guard let lookup = fixtureLookup, let receipt = receipts.first else { return }
            run { try await self.acceptLookup(lookup, for: receipt) }
            return
        }
        run {
            if self.recoveryUncertain {
                try await self.loadReceipts()
            }
            try await self.connect()
            try await self.refreshSavedStatuses()
        }
    }

    var canRefreshStatus: Bool {
        !isBusy && !shuttingDown && (!isFixture || fixtureLookup != nil || journeySavedIntent != nil)
    }

    func canReconcile(_ receipt: SavedHelperOperation) -> Bool {
        !transfers.isRunning && (!isFixture || journeyFixture == .externalRemoval) && canEject(receipt) &&
        receipt.status.map { [.outcomeUnknown, .failedAfterMutation, .unmountedOwned].contains($0.phase) } == true
    }

    func reconcile(_ receipt: SavedHelperOperation) {
        let id = receipt.id
        guard canReconcile(receipt), let status = receipt.status,
              let action = receiptAction(id, matching: receipt) else { return }
        safeToRemovePlanID = nil
        if journeyFixture == .externalRemoval {
            run {
                try self.recheck(action, for: id)
                try await self.acceptJourneyPhase(id, phase: .externallyRemoved, mount: nil)
                self.journeyWorkerExitCount += 1
                self.message = "Fixture reconciliation: original device, mount and worker are gone. Removed externally is not a confirmed clean eject. No media action occurred."
            }
            return
        }
        run {
            try self.recheck(action, for: id)
            guard case .status(let update) = try await self.client.request(.reconcileFreshlyFormatted(operationID: status.operationID)) else {
                throw HelperFailure.incompatibleProtocol
            }
            try await self.accept(update, for: id)
            try await self.poll(id)
        }
    }

    /// A displayed receipt is actionable only while the same helper still
    /// verifies one plan, commit attempt and operation. The helper rechecks
    /// ownership, retained resources and disk identity independently.
    private func receiptAction(_ id: UUID, matching selected: SavedHelperOperation? = nil) -> HelperReceiptAction? {
        guard !shuttingDown, !mutationAdmissionBlocked, verifiedPlanIDs.contains(id),
              let receipt = receipts.first(where: { $0.id == id }),
              receipt.rejectedBeforeAdmission == nil, let status = receipt.status,
              !isFixture || (isJourneyFixture && handshake?.sessionID == receipt.plan.clientSessionID),
              receipts.count(where: {
                  $0.id == id || $0.commitRequestID == receipt.commitRequestID || $0.status?.operationID == status.operationID
              }) == 1 else { return nil }
        if let selected {
            guard selected.plan == receipt.plan, selected.commitRequestID == receipt.commitRequestID,
                  selected.rejectedBeforeAdmission == nil, let previous = selected.status,
                  previous.latestSequence == status.latestSequence, status.isConsistentUpdate(of: previous) else { return nil }
        }
        return HelperReceiptAction(plan: receipt.plan, requestID: receipt.commitRequestID, status: status,
            handshake: handshake, sessionID: isJourneyFixture ? handshake?.sessionID : client.sessionID,
            observation: discoveryGeneration)
    }

    private func recheck(_ action: HelperReceiptAction, for id: UUID) throws {
        guard !Task.isCancelled, !transfers.isRunning, action.matches(receiptAction(id)) else {
            throw HelperFailure.targetChanged
        }
    }

    func canMount(_ receipt: SavedHelperOperation) -> Bool {
        !isBusy && receiptAction(receipt.id, matching: receipt)?.canMount == true
    }

    func mount(_ receipt: SavedHelperOperation) {
        let id = receipt.id
        guard !isBusy, let status = receipt.status,
              let action = receiptAction(id, matching: receipt), action.canMount else { return }
        transfers.diskOperationBlocksCopy = true
        authorizationBoundaryPending = !isJourneyFixture
        run {
            await self.transfers.waitForCompletion()
            try self.recheck(action, for: id)
            if self.isJourneyFixture {
                self.mountJourneyFixture(receipt)
                return
            }
            let broker = FormatAuthorization()
            let lease = try await broker.requestFormatRight()
            do {
                try self.recheck(action, for: id)
                guard case .status(let update) = try await self.client.request(
                    .mountFreshlyFormatted(operationID: status.operationID, authorization: lease.externalForm)) else {
                    throw HelperFailure.incompatibleProtocol
                }
                self.resolveAuthorizationBoundary()
                try await self.accept(update, for: id)
                try await self.poll(id)
                await broker.release(lease.id)
            } catch {
                await broker.release(lease.id)
                throw error
            }
        }
    }

    func canEject(_ receipt: SavedHelperOperation) -> Bool {
        !isBusy && receiptAction(receipt.id, matching: receipt)?.canEject == true
    }

    func canOpenFinder(_ receipt: SavedHelperOperation) -> Bool {
        !isFixture && !recoveryUncertain && canEject(receipt) && receipt.status?.phase == .mountedWritable &&
            receipt.status?.mount?.ownerUserID == getuid()
    }

    func canCopy(_ receipt: SavedHelperOperation) -> Bool {
        let fixtureReceiptIsCurrent = usesFixtureCopyVerifier && !isBusy && !shuttingDown &&
            !mutationAdmissionBlocked && verifiedPlanIDs.contains(receipt.id) &&
            handshake?.sessionID == receipt.plan.clientSessionID && handshake?.helperEpoch == receipt.plan.helperEpoch &&
            receipt.status?.phase == .mountedWritable && receipt.status?.mount == fixtureCopyDestination?.mount &&
            receipt.status?.mount?.ownerUserID == getuid()
        return (canOpenFinder(receipt) || fixtureReceiptIsCurrent) &&
            transfers.readiness(for: nil) == .chooseVolume && !recoveryUncertain
    }

    func chooseSourcesForCopy(_ id: UUID) {
        guard let receipt = receipts.first(where: { $0.id == id }), canCopy(receipt) else { return }
        let generation = copyAdmissionGeneration
        let handoffGeneration = UUID()
        run(onSuccess: {
            guard self.copyAdmissionGeneration == handoffGeneration else { return }
            guard let destination = self.copyDestination, let binding = destination.freshNTFS,
                  binding.planID == receipt.id, binding.providerBuild == receipt.plan.providerBuild,
                  binding.sessionID == self.handshake?.sessionID, binding.helperEpoch == self.handshake?.helperEpoch,
                  self.usesFixtureCopyVerifier || self.client.sessionID == binding.sessionID,
                  let current = self.receipts.first(where: { $0.id == receipt.id }),
                  destination.physicalDisk == current.plan.draft.target,
                  destination.mount.disk.helperEpoch == binding.helperEpoch,
                  current.plan == receipt.plan, current.status?.operationID == binding.operationID,
                  current.status?.planDigest == receipt.plan.digest, current.status?.mount == destination.mount,
                  self.canCopy(current), self.transfers.readiness(for: destination).canChooseSources else {
                self.revokeCopyDestination()
                self.message = "Copy readiness changed while the destination was checked. Review the current volume and operation state."
                return
            }
            self.onChooseCopyDestination(destination)
        }) {
            let destination = try await self.checkedCopyDestination(for: receipt)
            guard generation == self.copyAdmissionGeneration,
                  !self.shuttingDown, !self.transfers.isRunning, !self.mutationAdmissionBlocked else {
                throw TransferFailure.identityChanged
            }
            self.copyAdmissionGeneration = handoffGeneration
            self.copyDestination = destination
            self.copyDestinationChanged(destination)
            self.observeCopyDestination()
        }
    }

    /// Every new copy rechecks the authenticated operation; a retained UI choice is not authority.
    func validateCopyDestination(_ destination: TransferDestinationChoice) async throws {
        let generation = copyAdmissionGeneration
        guard !isFixture, !isBusy, !shuttingDown, !nativeOperationPending(),
              destination.hasSameBinding(as: copyDestination), let binding = destination.freshNTFS,
              let receipt = receipts.first(where: { $0.id == binding.planID }) else {
            throw TransferFailure.identityChanged
        }
        do {
            let current = try await checkedCopyDestination(for: receipt)
            guard !isBusy, !shuttingDown, !nativeOperationPending(),
                  generation == copyAdmissionGeneration, current.hasSameBinding(as: destination),
                  destination.hasSameBinding(as: copyDestination) else { throw TransferFailure.identityChanged }
        } catch {
            if generation == copyAdmissionGeneration && destination.hasSameBinding(as: copyDestination) {
                revokeCopyDestination()
            }
            throw TransferFailure.identityChanged
        }
    }

    private func checkedCopyDestination(for receipt: SavedHelperOperation) async throws -> TransferDestinationChoice {
        guard let prior = receipt.status, prior.phase == .mountedWritable else { throw TransferFailure.identityChanged }
        if isFixture {
            try Task.checkCancellation()
            guard !shuttingDown else { throw CancellationError() }
            guard usesFixtureCopyVerifier, let destination = fixtureCopyDestination,
                  destination.freshNTFS?.planID == receipt.id,
                  TransferSelection.reviewedMount(prior.mount, observed: destination.mount,
                      epoch: receipt.plan.helperEpoch, owner: getuid()) != nil else { throw TransferFailure.identityChanged }
            if isJourneyFixture {
                journeyCaptureCount += 1
                await Task.yield()
            } else {
                fixtureCopyVerificationPending = true
                await withCheckedContinuation { fixtureCopyVerification = $0 }
                fixtureCopyVerificationPending = false
            }
            guard !Task.isCancelled, !shuttingDown, !recoveryUncertain,
                  handshake?.sessionID == destination.freshNTFS?.sessionID,
                  handshake?.helperEpoch == destination.freshNTFS?.helperEpoch,
                  verifiedPlanIDs.contains(receipt.id),
                  let current = receipts.first(where: { $0.id == receipt.id }), current.plan == receipt.plan,
                  current.status?.phase == .mountedWritable,
                  current.status?.operationID == destination.freshNTFS?.operationID,
                  current.status?.planDigest == receipt.plan.digest, current.status?.mount == destination.mount,
                  destination.mount.accessMode == .readWrite, destination.mount.ownerUserID == getuid() else {
                throw TransferFailure.identityChanged
            }
            return destination
        }
        guard !isFixture, !shuttingDown, !recoveryUncertain,
              let sessionID = client.sessionID, sessionID == handshake?.sessionID,
              handshake?.helperEpoch == receipt.plan.helperEpoch,
              verifiedPlanIDs.contains(receipt.id) else { throw TransferFailure.identityChanged }
        guard case .status(let fresh) = try await client.request(
            .status(operationID: prior.operationID, afterSequence: prior.latestSequence)) else {
            throw HelperFailure.incompatibleProtocol
        }
        try await accept(fresh, for: receipt.id)
        guard fresh.operationID == prior.operationID, fresh.planDigest == receipt.plan.digest,
              fresh.phase == .mountedWritable,
              let mount = TransferSelection.reviewedMount(prior.mount, observed: fresh.mount,
                  epoch: receipt.plan.helperEpoch, owner: getuid()),
              TransferDestinationPolicy.isManagedNTFSMountPath(mount.mountPath),
              await HelperMountObservation.isCurrentFreshNTFS(mount, physicalDisk: receipt.plan.draft.target),
              !Task.isCancelled, !shuttingDown,
              client.sessionID == sessionID, handshake?.sessionID == sessionID,
              handshake?.helperEpoch == receipt.plan.helperEpoch,
              verifiedPlanIDs.contains(receipt.id),
              let current = receipts.first(where: { $0.id == receipt.id })?.status,
              current.operationID == fresh.operationID, current.latestSequence == fresh.latestSequence,
              current.phase == .mountedWritable, current.mount == mount else {
            throw TransferFailure.identityChanged
        }
        return TransferDestinationChoice(mount: mount, physicalDisk: receipt.plan.draft.target,
            label: receipt.plan.draft.label, filesystem: .ntfs,
            freshNTFS: FreshNTFSTransferBinding(planID: receipt.id, operationID: fresh.operationID,
                sessionID: sessionID, helperEpoch: receipt.plan.helperEpoch, providerBuild: receipt.plan.providerBuild))
    }

    func revalidateCopyDestination(checkHelper: Bool = true) async {
        guard let destination = copyDestination, let binding = destination.freshNTFS else { return }
        let generation = copyAdmissionGeneration
        if checkHelper && !isBusy {
            do {
                guard case .status(let status) = try await client.request(.status(operationID: binding.operationID, afterSequence: 0)),
                      let receipt = receipts.first(where: { $0.id == binding.planID }),
                      status.operationID == binding.operationID, status.planDigest == receipt.plan.digest,
                      status.phase == .mountedWritable, status.mount == destination.mount else {
                    throw TransferFailure.identityChanged
                }
                try await accept(status, for: binding.planID)
            } catch {
                if generation == copyAdmissionGeneration { revokeCopyDestination() }
                return
            }
        }
        let live = await HelperMountObservation.isCurrentFreshNTFS(destination.mount, physicalDisk: destination.physicalDisk)
        guard generation == copyAdmissionGeneration, destination.hasSameBinding(as: copyDestination) else { return }
        if !live || client.sessionID != binding.sessionID || handshake?.helperEpoch != binding.helperEpoch {
            revokeCopyDestination()
        }
    }

    func revokeCopyDestination() {
        copyAdmissionGeneration = UUID()
        copyObservationTask?.cancel()
        copyObservationTask = nil
        guard copyDestination != nil else { return }
        copyDestination = nil
        copyDestinationChanged(nil)
    }

    private func observeCopyDestination() {
        guard !isFixture else { return }
        copyObservationTask?.cancel()
        copyObservationTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, copyDestination != nil else { return }
                await revalidateCopyDestination()
            }
        }
    }

    func reviewEject(_ receipt: SavedHelperOperation) {
        guard !isBusy, let action = receiptAction(receipt.id, matching: receipt), action.canEject else { return }
        ejectConfirmation = EjectConfirmation(id: receipt.id, action: action)
    }

    func eject(_ review: EjectConfirmation) {
        // Use the action captured when the dialog was presented. Never
        // reconstruct consent from a newer receipt with the same plan ID.
        let id = review.id, action = review.action
        ejectConfirmation = nil
        guard !isBusy, action.canEject, action.matches(receiptAction(id)),
              let status = receipts.first(where: { $0.id == id })?.status else { return }
        safeToRemovePlanID = nil
        transfers.diskOperationBlocksCopy = true
        run {
            // App discovery and helper identities are separate. Wait for all app
            // copies without guessing a device mapping, then recheck the receipt.
            await self.transfers.waitForCompletion()
            try self.recheck(action, for: id)
            if self.isJourneyFixture {
                try await self.ejectJourneyFixture(id, action: action, mount: status.mount)
                return
            }
            guard case .status(let update) = try await self.client.request(.unmountFreshlyFormatted(operationID: status.operationID)) else {
                throw HelperFailure.incompatibleProtocol
            }
            try await self.accept(update, for: id)
            try await self.poll(id)
            if !Task.isCancelled, action.confirmsEjection(after: update, current: self.receiptAction(id)) {
                self.safeToRemovePlanID = id
            }
        }
    }

    func openInFinder(_ id: UUID) {
        guard !isFixture, !isBusy, let receipt = receipts.first(where: { $0.id == id }), canOpenFinder(receipt) else { return }
        run {
            let destination = try await self.checkedCopyDestination(for: receipt)
            guard destination.mount == receipt.status?.mount else { throw HelperFailure.targetChanged }
            if !self.finderMountOpener.openVerified(destination.mount) {
                // Finder failure says nothing about the just-verified device.
                self.message = "Finder could not open this volume. Check that it is still connected."
            }
        }
    }

    func invalidateReview() {
        review = nil
        confirmation = ""
        expirationTask?.cancel()
        expirationTask = nil
    }

    private func scheduleReviewExpiration(_ plan: PreparedOperation) {
        expirationTask?.cancel()
        expirationTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, plan.expiresAt.timeIntervalSinceNow))) } catch { return }
            guard let self, self.review?.id == plan.id else { return }
            self.invalidateReview()
            self.message = "This plan expired. Refresh the device list and review a new plan before erasing."
        }
    }

    func discoveryBecameUncertain() {
        discoveryGeneration = UUID()
        ejectConfirmation = nil
        safeToRemovePlanID = nil
        guard review != nil || sidebarRequest != nil else { return }
        clearFormatSelection()
        message = "Device information changed. Request a new plan and review the affected contents again."
    }

    func stopObserving() async {
        shuttingDown = true
        ejectConfirmation = nil
        safeToRemovePlanID = nil
        finishFixtureCopyVerification()
        finishJourneyEjectWaiter()
        selectionExpirationTask?.cancel()
        selectionExpirationTask = nil
        restoringStartupReceipts = false
        startupFinderExpirationTask?.cancel()
        startupFinderExpirationTask = nil
        pendingStartupFinderRequest = nil
        revokeCopyDestination()
        invalidateReview()
        // The helper repeats authorization after normal unmount. Retain the lease during
        // that stage instead of revoking its rights merely because Quit was selected.
        if authorizationBoundaryPending {
            await withCheckedContinuation { authorizationBoundaryWaiter = $0 }
        }
        task?.cancel()
        await task?.value
        task = nil
        client.disconnect()
        // Disconnecting never cancels, unmounts, ejects, or replays helper-owned work.
    }

    func finishFixtureCopyVerification() {
        guard isCopyHandoffFixture else { return }
        let continuation = fixtureCopyVerification
        fixtureCopyVerification = nil
        continuation?.resume()
    }

    func stopFixtureCopyVerification(beforeRegistration: Bool) {
        guard isCopyHandoffFixture, fixtureCopyStopTask == nil, !fixtureCopyStopped else { return }
        fixtureCopyStopTask = Task { [weak self] in
            guard let self else { return }
            if beforeRegistration, let receipt = receipts.first { chooseSourcesForCopy(receipt.id) }
            await stopObserving()
            fixtureCopyStopped = true
            fixtureCopyStopTask = nil
        }
    }

    private func run(onSuccess: (@MainActor () -> Void)? = nil,
                     _ action: @escaping @MainActor () async throws -> Void) {
        guard !isBusy, !shuttingDown else { return }
        isBusy = true
        message = nil
        task = Task { [weak self] in
            guard let self else { return }
            var succeeded = false
            do {
                try await action()
                succeeded = true
            }
            catch {
                revokeCopyDestination()
                verifiedPlanIDs.removeAll()
                ejectConfirmation = nil
                safeToRemovePlanID = nil
                message = Self.message(for: error)
                if receipts.contains(where: { $0.status == nil && $0.rejectedBeforeAdmission == nil }) {
                    message = "The erase request has a saved intent but no confirmed operation identifier. Its outcome is unknown. Do not erase again; the helper must reconcile the original request."
                }
            }
            transfers.diskOperationBlocksCopy = recoveryUncertain || receipts.contains {
                $0.rejectedBeforeAdmission == nil && ($0.status == nil || $0.status?.phase == .outcomeUnknown || $0.status?.phase.isTerminal == false)
            }
            resolveAuthorizationBoundary()
            isBusy = false
            task = nil
            if restoringStartupReceipts { finishStartupReceiptRestoration() }
            if succeeded, !Task.isCancelled, !shuttingDown { onSuccess?() }
        }
    }

    private func connect() async throws {
        revokeCopyDestination()
        invalidateReview()
        verifiedPlanIDs.removeAll()
        ejectConfirmation = nil
        safeToRemovePlanID = nil
        handshake = nil
        mutationAvailable = false
        handshake = try await client.connect()
        mutationAvailable = handshake?.mutationAvailable == true
    }

    private func loadReceipts() async throws {
        recoveryUncertain = true
        receipts = try await OperationReceiptStore.load()
        for receipt in receipts {
            try Self.validate(receipt)
            // Preserve imported recovery pointers outside the temporary directory before
            // observing the helper. They still grant no operation authority.
            try await OperationReceiptStore.save(receipt)
        }
        recoveryUncertain = false
    }

    private func readCatalog() async throws -> CatalogSnapshot {
        guard case .catalog(let snapshot) = try await client.request(.catalog) else { throw HelperFailure.incompatibleProtocol }
        guard let handshake, snapshot.disks.allSatisfy({ $0.identity.helperEpoch == handshake.helperEpoch }) else {
            throw HelperFailure.targetChanged
        }
        return snapshot
    }

    private func selectionCatalog() async throws -> CatalogSnapshot {
        if let selectionFixture {
            let snapshot = Self.selectionFixtureCatalog(authoritative: true, name: selectionFixture)
            if isJourneyFixture {
                let removed = Set(receipts.filter { $0.status?.phase == .ejectedOwned }.flatMap { $0.plan.affectedIdentities })
                return CatalogSnapshot(revision: snapshot.revision + UInt64(removed.count),
                    disks: snapshot.disks.filter { !removed.contains($0.identity) }, observedAt: snapshot.observedAt,
                    protectionComplete: snapshot.protectionComplete, observationsCurrent: snapshot.observationsCurrent)
            }
            return snapshot
        }
        return try await readCatalog()
    }

    static func selectionFixtureCatalog(authoritative: Bool, name: String) -> CatalogSnapshot {
        let epoch = UUID(uuidString: authoritative ? "10000000-0000-0000-0000-000000000001" : "20000000-0000-0000-0000-000000000001")!
        var disks: [DiskSnapshot] = []
        for index in 0..<3 {
            let identity = DiskIdentity(helperEpoch: epoch,
                attachmentID: UUID(uuidString: "\(authoritative ? "10000000" : "20000000")-0000-0000-0000-00000000000\(index + 2)")!,
                generation: authoritative ? 7 : 2, bsdName: "disk\(90 + index)",
                registryEntryID: authoritative && name == "selectionReplaced" && index == 1 ? 9999 : UInt64(900 + index))
            let protected = index == 2 || index == 1 &&
                (name == "selectionProtectedSidebar" || authoritative && name == "selectionProtectedHelper")
            disks.append(DiskSnapshot(identity: identity, displayName: index == 2 ? "Internal Storage" : "Portable SSD", kind: .physical,
                geometry: DiskGeometry(sizeBytes: index == 0 ? 64_000_000_000 : 32_000_000_000, logicalSectorSize: 512, physicalSectorSize: 512),
                isInternal: index == 2, isRemovable: index != 2, isWritable: true, transport: "Fixture USB", partitionScheme: .gpt,
                protectionReasons: protected ? [.startup] : [], topologyComplete: true))
        }
        if JourneyFixture(rawValue: name) != nil {
            for partition in 1...2 {
                let identity = DiskIdentity(helperEpoch: epoch,
                    attachmentID: UUID(uuidString: "\(authoritative ? "10000000" : "20000000")-0000-0000-0000-00000000001\(partition)")!,
                    generation: authoritative ? 7 : 2, bsdName: "disk90s\(partition)", registryEntryID: UInt64(9000 + partition))
                let label = partition == 1 ? "Fixture Photos" : "Fixture Archive"
                disks.append(DiskSnapshot(identity: identity, displayName: label, kind: .partition,
                    parentIDs: [disks[0].id], geometry: DiskGeometry(sizeBytes: 24_000_000_000,
                        logicalSectorSize: 512, physicalSectorSize: 512),
                    isInternal: false, isRemovable: true, isWritable: true,
                    partitionExtent: PartitionExtent(startBytes: partition == 1 ? 1_048_576 : 24_001_048_576,
                        lengthBytes: 24_000_000_000, typeIdentifier: "fixture-data"),
                    volume: VolumeSnapshot(filesystem: .exfat, label: label), topologyComplete: true))
            }
        }
        if authoritative && name == "selectionAmbiguous" {
            let identity = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1, bsdName: "disk94", registryEntryID: 901)
            disks.append(DiskSnapshot(identity: identity, displayName: "Portable SSD", kind: .physical,
                geometry: disks[1].geometry, isInternal: false, isWritable: true, partitionScheme: .gpt, topologyComplete: true))
        }
        return CatalogSnapshot(revision: 1, disks: disks,
            observedAt: Date().addingTimeInterval(authoritative && name == "selectionStale" ? -31 : 0),
            protectionComplete: true, observationsCurrent: true)
    }

    private func refreshSavedStatuses() async throws {
        for receipt in receipts {
            try Task.checkCancellation()
            if receipt.rejectedBeforeAdmission != nil { continue }
            guard let old = receipt.status else {
                guard case .commitLookup(let lookup) = try await client.request(.lookupCommit(
                    requestID: receipt.commitRequestID, planID: receipt.plan.id, digest: receipt.plan.digest)) else {
                    throw HelperFailure.incompatibleProtocol
                }
                try await acceptLookup(lookup, for: receipt)
                continue
            }
            guard case .status(let status) = try await client.request(.status(operationID: old.operationID, afterSequence: old.latestSequence)) else {
                throw HelperFailure.incompatibleProtocol
            }
            try await accept(status, for: receipt.id)
            if !status.phase.isTerminal { try await poll(receipt.id) }
        }
    }

    private func acceptLookup(_ lookup: HelperCommitLookup, for receipt: SavedHelperOperation) async throws {
        switch lookup {
        case .journaled(let status):
            try await accept(status, for: receipt.id)
            if !status.phase.isTerminal && !isFixture { try await poll(receipt.id) }
        case .rejected(let failure):
            // The typed read-only lookup itself proves rejection before admission;
            // its reason need not be safe to infer from a generic request failure.
            try await recordRefusal(failure, for: receipt)
        case .inFlight:
            message = "The helper is still admitting the original erase request. Refresh status again; no duplicate request will be sent."
        case .unknown:
            message = "The helper could not establish the outcome of the original erase request. Its saved intent remains unresolved; do not erase again."
        }
    }

    private func recordRefusal(_ failure: HelperFailure, for receipt: SavedHelperOperation) async throws {
        try await receiptUpdates.update(receipt.id) {
            guard receipt.status == nil, var saved = receipts.first(where: { $0.id == receipt.id }),
                  saved.status == nil, saved.plan == receipt.plan, saved.commitRequestID == receipt.commitRequestID,
                  saved.rejectedBeforeAdmission == nil || saved.rejectedBeforeAdmission == failure else {
                throw HelperFailure.planMismatch
            }
            saved.rejectedBeforeAdmission = failure
            if !isFixture { try await OperationReceiptStore.save(saved) }
            guard let index = receipts.firstIndex(where: { $0.id == receipt.id }),
                  receipts[index].status == nil, receipts[index].commitRequestID == receipt.commitRequestID,
                  receipts[index].plan == receipt.plan else { throw HelperFailure.planMismatch }
            receipts[index] = saved
        }
    }

    private func accept(_ status: HelperOperationStatus, for id: UUID) async throws {
        if copyDestination?.freshNTFS?.planID == id,
           status.phase != .mountedWritable || status.mount != copyDestination?.mount {
            revokeCopyDestination()
        }
        try await receiptUpdates.update(id) {
            try await saveStatus(status, for: id)
        }
    }

    private func saveStatus(_ status: HelperOperationStatus, for id: UUID) async throws {
        guard var receipt = receipts.first(where: { $0.id == id }) else { throw HelperFailure.operationNotFound }
        try Self.validate(receipt)
        guard receipt.rejectedBeforeAdmission == nil, status.planDigest == receipt.plan.digest,
              receipt.status.map({ status.isConsistentUpdate(of: $0) }) ?? true else {
            verifiedPlanIDs.remove(id)
            if copyDestination?.freshNTFS?.planID == id { revokeCopyDestination() }
            throw HelperFailure.planMismatch
        }
        if status.phase == .mountedWritable {
            guard status.mount?.accessMode == .readWrite, status.mount?.ownerUserID == getuid() else { throw HelperFailure.targetChanged }
        }
        if status.phase.isTerminal || [.readyToMutate, .mutating, .verifying].contains(status.phase) {
            resolveAuthorizationBoundary()
        }
        if receipt.status?.latestSequence == status.latestSequence {
            if handshake?.helperEpoch == receipt.plan.helperEpoch { verifiedPlanIDs.insert(id) }
            return
        }
        if ejectConfirmation?.id == id { ejectConfirmation = nil }
        if safeToRemovePlanID == id { safeToRemovePlanID = nil }
        receipt.status = status
        // Replace the status snapshot, including on eventGap; never append an unbounded event log.
        if !isFixture { try await OperationReceiptStore.save(receipt) }
        guard let index = receipts.firstIndex(where: { $0.id == id }),
              receipts[index].commitRequestID == receipt.commitRequestID, receipts[index].plan == receipt.plan,
              receipts[index].rejectedBeforeAdmission == nil,
              receipts[index].status.map({ status.isConsistentUpdate(of: $0) }) ?? true else {
            throw HelperFailure.planMismatch
        }
        receipts[index] = receipt
        if handshake?.helperEpoch == receipt.plan.helperEpoch { verifiedPlanIDs.insert(id) }
        else { verifiedPlanIDs.remove(id) }
    }

    private func poll(_ id: UUID) async throws {
        for _ in 0..<900 {
            guard let status = receipts.first(where: { $0.id == id })?.status else { throw HelperFailure.operationNotFound }
            if status.phase.isTerminal { return }
            try await Task.sleep(for: .seconds(1))
            guard case .status(let update) = try await client.request(.status(operationID: status.operationID, afterSequence: status.latestSequence)) else {
                throw HelperFailure.incompatibleProtocol
            }
            try await accept(update, for: id)
        }
        message = "The helper still owns this operation. Refresh its status to continue observing; no operation will be repeated."
    }

    private func resolveAuthorizationBoundary() {
        authorizationBoundaryPending = false
        let waiter = authorizationBoundaryWaiter
        authorizationBoundaryWaiter = nil
        waiter?.resume()
    }

    private static func validate(_ receipt: SavedHelperOperation) throws {
        guard receipt.plan.digest == (try PlanFingerprint.digest(receipt.plan)),
              receipt.plan.draft.scope == .wholeDisk, receipt.plan.draft.filesystem == .ntfs,
              receipt.plan.draft.scheme == .gpt, receipt.plan.wholeDiskLayout?.scheme == .gpt,
              receipt.plan.partitionPreservation == nil else { throw HelperFailure.planMismatch }
        if let status = receipt.status, status.planDigest != receipt.plan.digest { throw HelperFailure.planMismatch }
        if receipt.rejectedBeforeAdmission != nil {
            guard receipt.status == nil else { throw HelperFailure.planMismatch }
        }
    }

    private static func isConfirmedPreAdmissionRefusal(_ failure: HelperFailure) -> Bool {
        // These typed commit replies precede journal admission in the current protocol.
        // Transport, persistence, consumed-plan, and request-conflict errors remain unknown.
        [.planExpired, .authorizationDenied, .operationBusy, .targetChanged, .planMismatch,
         .unauthorizedSession, .providerUnqualified, .maintenanceMode, .limitExceeded].contains(failure)
    }

    private static func restriction(for disk: DiskSnapshot, in catalog: CatalogSnapshot) -> LocalizedStringResource? {
        guard catalog.observationsCurrent, catalog.protectionComplete,
              EligibilityPolicy.evaluate(target: disk.identity, scope: .wholeDisk, in: catalog).isEligible else {
            return "The helper could not establish complete identity, topology, and storage-protection checks for this device."
        }
        guard disk.partitionScheme == .gpt || disk.partitionScheme == .mbr,
              let geometry = disk.geometry, geometry.logicalSectorSize == 512,
              geometry.physicalSectorSize == 512 || geometry.physicalSectorSize == 4096 else {
            return "This provider supports existing GPT or MBR media with 512-byte logical sectors and known 512-byte or 4096-byte physical sectors."
        }
        guard geometry.sizeBytes >= 512 * 1_024 * 1_024 else {
            return "This NTFS provider requires a whole device of at least 512 MiB."
        }
        return nil
    }

    var journeyIdentityChainIsConsistent: Bool {
        guard isJourneyFixture, let saved = receipts.first, let captured = fixtureCopyDestination,
              let copied = transfers.fixtureCopyReceipt else { return false }
        return saved.plan.draft.target == captured.physicalDisk && captured.physicalDisk == copied.physicalDisk &&
            captured.mount == copied.destination && captured.freshNTFS?.planID == saved.id &&
            captured.freshNTFS == copied.freshNTFS && captured.freshNTFS?.providerBuild == saved.plan.providerBuild &&
            captured.freshNTFS?.operationID == saved.status?.operationID &&
            captured.freshNTFS?.sessionID == saved.plan.clientSessionID &&
            captured.freshNTFS?.helperEpoch == saved.plan.helperEpoch &&
            captured.mount.disk.helperEpoch == saved.plan.helperEpoch && saved.status?.planDigest == saved.plan.digest
    }

    func simulateJourneyCompetition() {
        guard isJourneyFixture, review != nil, !isBusy, !shuttingDown else { return }
        journeyCompetingOperationPending = true
        transfers.diskOperationBlocksCopy = true
    }

    func simulateJourneyReviewExpiry() {
        guard isJourneyFixture, let reviewed = review, !isBusy, !shuttingDown else { return }
        let prior = reviewed.plan
        let expired = PreparedOperation(id: prior.id, requestID: prior.requestID,
            clientSessionID: prior.clientSessionID, helperEpoch: prior.helperEpoch, draft: prior.draft,
            topologyRevision: prior.topologyRevision, affectedIdentities: prior.affectedIdentities,
            providerBuild: prior.providerBuild, createdAt: prior.createdAt, expiresAt: Date(),
            partitionPreservation: prior.partitionPreservation, wholeDiskLayout: prior.wholeDiskLayout)
        guard let digest = try? PlanFingerprint.digest(expired) else { return }
        let plan = expired.withDigest(digest)
        review = HelperFormatReview(plan: plan, target: reviewed.target, affected: reviewed.affected,
            mountAfterFormatting: reviewed.mountAfterFormatting)
        confirmation = ""
        scheduleReviewExpiration(plan)
    }

    private func commitJourneyFixture(_ reviewed: HelperFormatReview) {
        guard isJourneyFixture, reviewed.plan.digest == (try? PlanFingerprint.digest(reviewed.plan)),
              !receipts.contains(where: { $0.id == reviewed.id }) else { return }
        invalidateReview()
        let status = HelperOperationStatus(operationID: UUID(), phase: .succeeded, latestSequence: 1,
            mutationMayHaveBegun: true, eventGap: false, events: [], mount: nil, planDigest: reviewed.plan.digest)
        let lostReply = journeyFixture?.losesFirstReply == true
        let saved = SavedHelperOperation(plan: reviewed.plan, target: reviewed.target, affected: reviewed.affected,
            commitRequestID: UUID(), status: lostReply ? nil : status)
        receipts.insert(saved, at: 0)
        if lostReply {
            journeyOriginalIntent = saved
            journeyOwnerUID = getuid()
            journeyJournaledStatus = status
            run {
                self.journeySavedIntent = try JSONEncoder().encode(saved)
                self.journeyCommitCount += 1
                await Task.yield()
                throw HelperFailure.serviceUnavailable
            }
            return
        }
        journeyCommitCount += 1
        verifiedPlanIDs.insert(saved.id)
        message = "Fixture journey: format and verification simulated. No disk request was sent."
        if reviewed.mountAfterFormatting { mount(saved) }
    }

    private func mountJourneyFixture(_ saved: SavedHelperOperation) {
        guard isJourneyFixture, let status = saved.status else { return }
        journeyMountCount += 1
        if journeyMountFails {
            fixtureCopyDestination = nil
            message = "Fixture journey: format remains verified, but the writable mount failed before becoming live. No copy destination or safe-removal result was created. No mount occurred."
            return
        }
        let physical = saved.plan.draft.target
        let volume = DiskIdentity(helperEpoch: physical.helperEpoch, attachmentID: UUID(), generation: physical.generation,
            bsdName: physical.bsdName + "s1", registryEntryID: 9900)
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: volume,
            filesystemID: "99:1", mountPath: "/Volumes/TernDrive/Journey-Fixture",
            accessMode: .readWrite, ownerUserID: getuid())
        updateJourneyFixture(saved.id, phase: .mountedWritable, mount: mount)
        fixtureCopyDestination = TransferDestinationChoice(mount: mount, physicalDisk: physical,
            label: saved.plan.draft.label, filesystem: .ntfs, freshNTFS: FreshNTFSTransferBinding(
                planID: saved.id, operationID: status.operationID, sessionID: saved.plan.clientSessionID,
                helperEpoch: saved.plan.helperEpoch, providerBuild: saved.plan.providerBuild))
        message = "Fixture journey: helper-owned writable mount simulated. Capture it before choosing sources. No mount occurred."
    }

    private func updateJourneyFixture(_ id: UUID, phase: HelperOperationPhase, mount: MountIdentity?) {
        guard isJourneyFixture, let index = receipts.firstIndex(where: { $0.id == id }),
              let prior = receipts[index].status else { return }
        receipts[index].status = HelperOperationStatus(operationID: prior.operationID, phase: phase,
            latestSequence: prior.latestSequence + 1, mutationMayHaveBegun: true, eventGap: false,
            events: [], mount: mount, planDigest: receipts[index].plan.digest)
    }

    var journeyRecoveryBindingsIntact: Bool {
        guard let original = journeyOriginalIntent, let current = receipts.first else { return false }
        return original.plan == current.plan && original.commitRequestID == current.commitRequestID &&
            journeyOwnerUID == getuid() && current.status.map { $0.planDigest == original.plan.digest } != false
    }

    var journeyRecoveryEpochChanged: Bool {
        journeyOriginalIntent.map { handshake?.helperEpoch != $0.plan.helperEpoch } == true
    }

    func restartJourneyObservation() {
        guard journeyFixture?.losesFirstReply == true, !isBusy, !shuttingDown, journeySavedIntent != nil else { return }
        run { try await self.recoverJourneyIntent(restarting: true) }
    }

    private func recoverJourneyIntent(restarting: Bool) async throws {
        guard let mode = journeyFixture, mode.losesFirstReply, let bytes = journeySavedIntent,
              let original = journeyOriginalIntent else { throw HelperFailure.planMismatch }
        invalidateReview()
        revokeCopyDestination()
        safeToRemovePlanID = nil
        verifiedPlanIDs.removeAll()
        let saved = try JSONDecoder().decode(SavedHelperOperation.self, from: bytes)
        try Self.validate(saved)
        guard saved.plan == original.plan, saved.commitRequestID == original.commitRequestID,
              journeyOwnerUID == getuid() else { throw HelperFailure.planMismatch }
        receipts = [saved]
        if restarting {
            journeyRestartCount += 1
            journeyRecoveryEpoch = UUID()
        }
        handshake = HelperHandshake(version: HelperProtocolIdentity.version, sessionID: UUID(),
            helperEpoch: journeyRecoveryEpoch ?? saved.plan.helperEpoch, mutationAvailable: true)
        let request = HelperRequestBody.lookupCommit(requestID: saved.commitRequestID,
            planID: saved.plan.id, digest: saved.plan.digest)
        let lookup = try lookupJourneyCommit(request, principalUID: mode == .lookupForeign ? getuid() ^ 1 : getuid())
        try await acceptLookup(lookup, for: saved)
    }

    private func lookupJourneyCommit(_ request: HelperRequestBody, principalUID: UInt32) throws -> HelperCommitLookup {
        guard let mode = journeyFixture, mode.losesFirstReply, let original = journeyOriginalIntent,
              case .lookupCommit(let requestID, let planID, let digest) = request,
              requestID == original.commitRequestID, planID == original.id, digest == original.plan.digest else {
            throw HelperFailure.requestIDConflict
        }
        journeyLookupCount += 1
        guard principalUID == journeyOwnerUID else { return .unknown }
        switch mode {
        case .lookupJournaled:
            guard let status = journeyJournaledStatus else { throw HelperFailure.operationNotFound }
            return .journaled(status)
        case .lookupInFlight: return journeyRestartCount == 0 ? .inFlight : .unknown
        case .lookupRejected: return journeyRestartCount == 0 ? .rejected(.authorizationDenied) : .unknown
        default: return .unknown
        }
    }

    func simulateJourneyDestinationReplacement() {
        guard journeyFixture == .copyReplaced, !isBusy, !shuttingDown,
              let receipt = receipts.first, receipt.status?.phase == .mountedWritable,
              let prior = receipt.status?.mount else { return }
        let disk = DiskIdentity(helperEpoch: prior.disk.helperEpoch, attachmentID: UUID(),
            generation: prior.disk.generation + 1, bsdName: prior.disk.bsdName,
            registryEntryID: (prior.disk.registryEntryID ?? 0) + 1)
        let replacement = MountIdentity(mountID: prior.mountID, generation: prior.generation + 1,
            disk: disk, filesystemID: prior.filesystemID + ":replacement", mountPath: prior.mountPath,
            accessMode: prior.accessMode, ownerUserID: prior.ownerUserID)
        journeyReplacementMount = replacement
        run {
            try await self.acceptJourneyPhase(receipt.id, phase: .outcomeUnknown, mount: replacement)
            self.fixtureCopyDestination = nil
            self.message = "Fixture destination replaced: the captured attachment is no longer current. Publication and temporary cleanup remain uncertain; no stale-path cleanup or copy retry occurred."
        }
    }

    private func acceptJourneyPhase(_ id: UUID, phase: HelperOperationPhase, mount: MountIdentity?) async throws {
        guard isJourneyFixture, let saved = receipts.first(where: { $0.id == id }), let prior = saved.status else {
            throw HelperFailure.operationNotFound
        }
        let status = HelperOperationStatus(operationID: prior.operationID, phase: phase,
            latestSequence: prior.latestSequence + 1, mutationMayHaveBegun: true, eventGap: false,
            events: [], mount: mount, planDigest: saved.plan.digest)
        try await accept(status, for: id)
    }

    func cancelJourneyEject() {
        guard journeyFixture == .ejectInterrupted, journeyEjectPending else { return }
        task?.cancel()
        finishJourneyEjectWaiter()
    }

    func finishJourneyEject() {
        guard journeyFixture == .ejectInterrupted, journeyEjectPending, !shuttingDown else { return }
        finishJourneyEjectWaiter()
    }

    private func finishJourneyEjectWaiter() {
        let continuation = journeyEjectWaiter
        journeyEjectWaiter = nil
        continuation?.resume()
    }

    private func ejectJourneyFixture(_ id: UUID, action: HelperReceiptAction, mount: MountIdentity?) async throws {
        guard isJourneyFixture else { throw HelperFailure.providerUnqualified }
        journeyEjectRequestCount += 1
        if journeyFixture == .copyReplaced {
            message = "Fixture eject refused: the original attachment was replaced. Its historical identity cannot authorize ejecting the replacement. No media action occurred."
            return
        }
        if journeyFixture == .ejectBusy {
            message = "Fixture eject refused: another application keeps the volume busy. No forced unmount, worker stop or whole-device eject occurred."
            return
        }
        if journeyFixture == .externalRemoval {
            try await acceptJourneyPhase(id, phase: .outcomeUnknown, mount: mount)
            message = "Fixture eject reply is uncertain after external disappearance. Check for external removal; absence is not a confirmed clean eject."
            return
        }
        try await acceptJourneyPhase(id, phase: .unmountingOwned, mount: mount)
        guard let update = receipts.first(where: { $0.id == id })?.status else { throw HelperFailure.operationNotFound }
        await Task.yield()
        try Task.checkCancellation()
        journeyUnmountCount += 1
        try await acceptJourneyPhase(id, phase: .unmountedOwned, mount: nil)
        if journeyFixture == .ejectInterrupted {
            guard !Task.isCancelled, !shuttingDown else { throw CancellationError() }
            journeyEjectPending = true
            await withCheckedContinuation { journeyEjectWaiter = $0 }
            journeyEjectPending = false
            if Task.isCancelled || shuttingDown {
                try await acceptJourneyPhase(id, phase: .outcomeUnknown, mount: nil)
                message = "Fixture eject interrupted after normal unmount. Worker exit and whole-device eject are unconfirmed; do not assume safe removal or repeat the erase."
                return
            }
        }
        journeyWorkerExitCount += 1
        await Task.yield()
        try Task.checkCancellation()
        journeyEjectCount += 1
        try await acceptJourneyPhase(id, phase: .ejectedOwned, mount: nil)
        if !Task.isCancelled, action.confirmsEjection(after: update, current: receiptAction(id)) {
            safeToRemovePlanID = id
        }
        message = "Fixture journey: normal unmount, worker completion and whole-device eject simulated. No media action occurred."
    }

    private func installFixture(_ name: String) {
        hasLoaded = true
        let epoch = UUID()
        let identity = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                                    bsdName: name == "helperFinderSelection" ? "disk999" : "fixture-disk", registryEntryID: 999)
        let geometry = DiskGeometry(sizeBytes: 64_000_000_000, logicalSectorSize: 512, physicalSectorSize: 512)
        let target = DiskSnapshot(identity: identity, displayName: "Fixture USB Drive", kind: .physical,
            geometry: geometry, isInternal: false, isRemovable: true, isWritable: true,
            transport: "Fixture", partitionScheme: .gpt, topologyComplete: true)
        if name == "helperFinderSelection" {
            let volumeID = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                                        bsdName: "disk999s1", registryEntryID: 1000)
            let mount = MountIdentity(mountID: UUID(), generation: 1, disk: volumeID,
                filesystemID: "100:1", mountPath: "/Volumes/Fixture Selected Volume", accessMode: .readOnly)
            let volume = DiskSnapshot(identity: volumeID, displayName: "Selected Volume", kind: .partition,
                parentIDs: [target.id], isInternal: false, isRemovable: true, isWritable: true,
                volume: VolumeSnapshot(filesystem: .ntfs, label: "Selected Volume", mount: mount), topologyComplete: true)
            let now = Date()
            let catalog = CatalogSnapshot(revision: 1, disks: [target, volume], observedAt: now,
                                          protectionComplete: true, observationsCurrent: true)
            targets = [HelperFormatTarget(disk: target, restriction: nil)]
            selectedTargetID = target.id
            finderSelection = try? FinderVolumeSelectionPolicy.select(
                FinderVolumeRequest(mountPath: mount.mountPath, filesystemID: mount.filesystemID, capturedAt: now),
                in: catalog, now: now)
            return
        }
        let draft = FormatDraft(target: identity, scope: .wholeDisk, filesystem: .ntfs, scheme: .gpt, label: "FIXTURE MEDIA")
        let interactiveReview = name == "helperInteractiveReview" || name == "helperExpiringReview"
        let expiry = interactiveReview ? Date().addingTimeInterval(name == "helperExpiringReview" ? 30 : 120) : Date().addingTimeInterval(-60)
        let initial = PreparedOperation(id: UUID(), requestID: UUID(), clientSessionID: UUID(), helperEpoch: epoch,
            draft: draft, topologyRevision: 1, affectedIdentities: [identity],
            providerBuild: ProviderBuildIdentity(identifier: "Fixture provider", version: "fixture", digest: String(repeating: "0", count: 64)),
            createdAt: Date().addingTimeInterval(-180), expiresAt: expiry,
            wholeDiskLayout: WholeDiskLayout(geometry: geometry, scheme: .gpt,
                partitions: [PartitionExtent(startBytes: 1_048_576, lengthBytes: 63_997_000_000, typeIdentifier: "fixture")]))
        guard let digest = try? PlanFingerprint.digest(initial) else { return }
        let plan = initial.withDigest(digest)
        if name == "helperExpiredReview" || interactiveReview {
            review = HelperFormatReview(plan: plan, target: target, affected: [target])
            fixtureReviewEnabled = true
            handshake = HelperHandshake(version: HelperProtocolIdentity.version, sessionID: plan.clientSessionID,
                                        helperEpoch: epoch, mutationAvailable: true)
            confirmation = name == "helperInteractiveReview" ? "" : target.displayName
            if interactiveReview { scheduleReviewExpiration(plan) }
            return
        }
        let phase: HelperOperationPhase
        switch name {
        case "helperFormatted": phase = .succeeded
        case "helperMounted", "readinessFreshHandoff": phase = .mountedWritable
        case "helperHistoricalEject": phase = .ejectedOwned
        case "helperExternallyRemoved": phase = .externallyRemoved
        case "helperLookupFound": phase = .succeeded
        default: phase = .outcomeUnknown
        }
        let mount = phase == .mountedWritable ? MountIdentity(mountID: UUID(), generation: 1, disk: identity,
            filesystemID: "fixture", mountPath: "/Volumes/Fixture Media", accessMode: .readWrite, ownerUserID: getuid()) : nil
        let status = HelperOperationStatus(operationID: UUID(), phase: phase, latestSequence: 7,
            mutationMayHaveBegun: true, eventGap: false, events: [], mount: mount, planDigest: plan.digest)
        var receipt = SavedHelperOperation(plan: plan, target: target, affected: [target], commitRequestID: UUID(),
                                          status: name == "helperIntentLost" || name == "helperCommitRefused" || name.hasPrefix("helperLookup") ? nil : status)
        if name == "helperCommitRefused" { receipt.rejectedBeforeAdmission = .planExpired }
        switch name {
        case "helperLookupFound": fixtureLookup = .journaled(status)
        case "helperLookupRefused": fixtureLookup = .rejected(.planConsumed)
        case "helperLookupInFlight": fixtureLookup = .inFlight
        case "helperLookupUnknown": fixtureLookup = .unknown
        default: break
        }
        receipts = [receipt]
        if isCopyHandoffFixture, let mount {
            handshake = HelperHandshake(version: HelperProtocolIdentity.version, sessionID: plan.clientSessionID,
                helperEpoch: epoch, mutationAvailable: true)
            verifiedPlanIDs = [plan.id]
            fixtureCopyDestination = TransferDestinationChoice(mount: mount, physicalDisk: identity,
                label: "Verified Handoff Fixture", filesystem: .ntfs, freshNTFS: FreshNTFSTransferBinding(
                    planID: plan.id, operationID: status.operationID, sessionID: plan.clientSessionID,
                    helperEpoch: epoch, providerBuild: plan.providerBuild))
        }
    }

    private static func message(for error: any Error) -> LocalizedStringResource {
        if let failure = error as? WholeDeviceSelectionFailure {
            return switch failure {
            case .staleRequest: "The drive selection expired. Select the current drive again before preparing a plan."
            case .staleCatalog: "Fresh helper identity and protection checks are unavailable. Refresh the device list and select the drive again."
            case .changedDevice: "The selected drive was removed, replaced, or changed. Select the current drive again. No format request was sent."
            case .ambiguousDevice: "The selected drive could not be identified uniquely. Refresh the device list and select the drive again."
            case .ineligibleDevice: "The selected drive is protected or unsupported. No format review was started."
            }
        }
        if let error = error as? FinderVolumeSelectionFailure { return "\(error.localizedDescription)" }
        return switch error as? HelperFailure {
        case .signingNotConfigured: "Signing is not configured for the authenticated helper. Complete local setup first."
        case .authorizationDenied: "Authorization was declined. Review the recorded operation state before trying again."
        case .targetChanged, .planMismatch: "The device, plan, or operation identity changed. Refresh and review the current information."
        case .planExpired, .unauthorizedSession: "The plan or connection expired. Request and review a fresh plan before erasing."
        case .providerUnqualified: "The installed helper does not support this operation or provider configuration."
        case .operationBusy, .maintenanceMode: "The helper is busy or retains an unresolved operation. Complete or reconcile it before starting another."
        case .persistenceFailure: "The operation receipt could not be saved. No automatic retry will occur. Check the existing operation before continuing."
        case .operationNotFound: "The helper could not find this saved operation. Its saved result is history, not permission to mount or eject."
        default: "The helper connection did not return a confirmed result. Refresh status; committed work remains owned by the helper and will not be repeated."
        }
    }
}
