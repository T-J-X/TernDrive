import AppKit
import DiskDomain
import Foundation
import HelperClient
import Observation
import OperationContracts
import TransferKit

/// Owns preserved-content requests independently of formatting receipts and advisory discovery.
@MainActor @Observable
final class ExistingMounts: Equatable {
    private(set) var targets: [ExistingMountTarget] = []
    private(set) var receipts: [SavedExistingMount] = [] {
        didSet { activityReceiptsChanged(receipts) }
    }
    @ObservationIgnored var activityReceiptsChanged: @MainActor ([SavedExistingMount]) -> Void = { _ in }
    private(set) var automaticEnabled = false
    private(set) var capabilities: [ExistingMountCapability] = []
    private(set) var isBusy = false
    private(set) var isRefreshing = false
    private(set) var isConnected = false
    private(set) var recoveryUncertain = true
    private(set) var message: LocalizedStringResource?
    private(set) var verifiedMounts = Set<UUID>()
    private(set) var copyDestinations: [TransferDestinationChoice] = []
    var ejectConfirmation: UUID?
    @ObservationIgnored var otherOperationPending: @MainActor () -> Bool = { true }
    @ObservationIgnored var finderMountOpener = FinderMountOpener.disabled
    @ObservationIgnored var copyDestinationsChanged: @MainActor ([TransferDestinationChoice]) -> Void = { _ in }
    @ObservationIgnored var onChooseCopyDestination: @MainActor (TransferDestinationChoice) -> Void = { _ in }
    @ObservationIgnored var copyValidationBlocked: @MainActor () -> Bool = { true }
    @ObservationIgnored var startRuleBackup: @MainActor (UUID, MountIdentity) -> Bool = { _, _ in false }
    @ObservationIgnored private let client = AuthenticatedHelperClient()
    @ObservationIgnored private let receiptUpdates = ReceiptUpdateQueue()
    @ObservationIgnored private let authorization = FormatAuthorization()
    @ObservationIgnored private let transfers: TransferModel
    @ObservationIgnored private var observationTask: Task<Void, Never>?
    @ObservationIgnored private var actionTask: Task<Void, Never>?
    @ObservationIgnored private var handshake: HelperHandshake?
    @ObservationIgnored private var catalog: CatalogSnapshot?
    @ObservationIgnored private var tracker = ExistingProviderMountTracker()
    @ObservationIgnored private var baselineNextCatalog = false
    @ObservationIgnored private var authorizationLeases: [UUID: UUID] = [:]
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var driveRules: DriveRulesStatus?
    @ObservationIgnored private var postMountIntents: [UUID: DriveRulePostMountIntent] = [:]
    private let fixture: Bool

    init(transfers: TransferModel, fixture: String?) {
        self.transfers = transfers
        self.fixture = fixture != nil
        if fixture != nil { recoveryUncertain = false }
        if let fixture, fixture.hasPrefix("existingMount") { applyFixture(fixture) }
        if let fixture, fixture.hasPrefix("readiness") {
            isConnected = !["readinessMissing", "readinessMismatch"].contains(fixture)
            if fixture == "readinessMissing" { message = "Fixture: the matching helper is not installed." }
            if fixture == "readinessMismatch" { message = "Fixture: helper protocol or signing identity does not match this app." }
            if fixture == "readinessExistingGated" { applyFixture("existingMountWritable") }
            if fixture == "readinessLinuxRO" { applyFixture("existingMountReadOnly") }
            catalog = CatalogPresentation.readinessFixtureCatalog(fixture)
            targets = catalog?.disks.compactMap { disk in
                guard let filesystem = disk.volume?.filesystem, [.ntfs, .ext4].contains(filesystem) else { return nil }
                return ExistingMountTarget(disk: disk, candidate: nil)
            } ?? []
            if fixture == "readinessBusy" { isBusy = true }
            if fixture == "readinessUnknown" { recoveryUncertain = true }
        }
        client.onConnectionEnded = { [weak self] in
            guard let self else { return }
            handshake = nil
            isConnected = false
            capabilities = []
            verifiedMounts.removeAll()
            publishCopyDestinations([])
            postMountIntents.removeAll()
            message = "The helper disconnected. Saved requests will be reconciled without repeating a mount."
        }
    }

    nonisolated static func == (lhs: ExistingMounts, rhs: ExistingMounts) -> Bool { lhs === rhs }

    var hasRetainedResources: Bool {
        recoveryUncertain || receipts.contains { $0.refused == nil && $0.status?.phase.hasReleasedResources != true }
    }
    var blocksDiskOperations: Bool { isBusy || hasRetainedResources }
    var blocksCopy: Bool {
        isBusy || recoveryUncertain || receipts.contains {
            $0.refused == nil && $0.status?.phase.hasReleasedResources != true && $0.status?.phase != .mounted
        }
    }
    private var hasPendingMount: Bool {
        recoveryUncertain || receipts.contains {
            $0.refused == nil && $0.status?.phase.hasReleasedResources != true && $0.status?.phase != .mounted
        }
    }
    var canChangeAutomaticPolicy: Bool {
        !fixture && isConnected && !isBusy && !isRefreshing && !stopping && (automaticEnabled || !capabilities.isEmpty)
    }
    var capabilitySummary: LocalizedStringResource {
        if !isConnected { return "Matching authenticated helper unavailable. Open Providers to check its installation and signing, then refresh Existing Volumes." }
        if capabilities.isEmpty { return "No qualified existing-volume provider is available from the authenticated helper. No NTFS or Linux mount request is enabled." }
        return "The authenticated helper advertises existing-volume capabilities. Each target still needs current protection and health checks; mounting does not by itself qualify in-app copying."
    }
    func mountAvailability(for filesystem: FilesystemKind?) -> LocalizedStringResource {
        guard isConnected else { return capabilitySummary }
        guard let filesystem, capabilities.contains(where: {
            $0.filesystem == filesystem && $0.access == (filesystem == .ntfs ? .readWrite : .readOnly)
        }) else {
            if filesystem == .ntfs {
                return "No qualified writable existing NTFS provider is available. Open Existing Volumes to refresh helper capabilities. A native read-only mount does not enable NTFS writing."
            }
            return "No qualified read-only provider is available for this existing filesystem. Open Existing Volumes to refresh helper capabilities. A listed mount path is not provider authority."
        }
        if filesystem == .ntfs {
            return "A qualified existing NTFS mount provider is available. Open Existing Volumes for current target and health checks before writable access. In-app copying has separate transfer qualification."
        }
        return "A qualified Linux provider is available for read-only access. Open Existing Volumes for current target checks; Linux destinations cannot receive file copies."
    }
    func mountPresentation(for target: ExistingMountTarget) -> (canMount: Bool, message: LocalizedStringResource?) {
        guard isConnected else { return (false, capabilitySummary) }
        guard !mountOperationPending else {
            return (false, "A disk operation or copy is running or uncertain. Finish it or reconcile its recorded status before requesting a mount.")
        }
        let readiness = target.readiness(in: catalog, qualifiedFilesystems: qualifiedFilesystems)
        let message: LocalizedStringResource? = switch readiness {
        case .stale: "This target is no longer current. Refresh Existing Volumes and select the current attachment."
        case .incompleteProtection: "System and backup protection checks are incomplete. Refresh after resolving protection; no mount request is enabled."
        case .ineligible: "Current topology or protection checks refuse this target. Choose another external data volume."
        case .unqualified: mountAvailability(for: target.disk.volume?.filesystem)
        case .alreadyMounted: "This volume is already mounted. Use its current mount controls; a new mount is not requested."
        case .unavailable: "Current volume state does not permit this mount. Refresh and review its health; no repair or forced mount is attempted."
        case .replaceReadOnlyNTFS: "This NTFS volume is mounted read-only. Writable access requires a normal unmount first. Close files on the volume before continuing."
        case .ready: nil
        }
        return (!fixture && readiness.permitsRequest, message)
    }
    var automaticSummary: LocalizedStringResource {
        if !isConnected { return "Automatic mounting · Helper unavailable" }
        if capabilities.isEmpty { return "Automatic mounting · No qualified provider" }
        return automaticEnabled ? "Automatic mounting · On for new attachments" : "Automatic mounting · Off"
    }
    private var qualifiedFilesystems: Set<FilesystemKind> {
        Set(capabilities.filter {
            ($0.filesystem == .ntfs && $0.access == .readWrite) ||
            ([.ext2, .ext3, .ext4, .btrfs].contains($0.filesystem) && $0.access == .readOnly)
        }.map(\.filesystem))
    }
    private var mountOperationPending: Bool {
        stopping || isBusy || isRefreshing || hasPendingMount || otherOperationPending() || transfers.isRunning
    }
    private var canBeginMount: Bool { !fixture && isConnected && !mountOperationPending }
    func canMount(_ target: ExistingMountTarget) -> Bool { mountPresentation(for: target).canMount }
    func canFinish(_ receipt: SavedExistingMount, ejectWhole: Bool = false) -> Bool {
        guard !fixture, !stopping, isConnected, !isBusy, !isRefreshing, !otherOperationPending(),
              !recoveryUncertain, receipt.refused == nil, receipt.status?.requestID == receipt.id,
              receipt.status?.intent == receipt.intent else { return false }
        // The helper revalidates the original attachment before ejecting a previously unmounted device.
        if ejectWhole && receipt.status?.phase == .unmounted { return true }
        return (receipt.status?.phase == .mounted || receipt.status?.phase == .outcomeUnknown) && verifiedMounts.contains(receipt.id)
    }
    func canOpen(_ receipt: SavedExistingMount) -> Bool {
        !fixture && !stopping && !isBusy && !isRefreshing && isConnected && receipt.refused == nil &&
            receipt.status?.phase == .mounted && receipt.status?.requestID == receipt.id &&
            receipt.status?.intent == receipt.intent && verifiedMounts.contains(receipt.id)
    }

    func canCopy(_ receipt: SavedExistingMount) -> Bool {
        guard !fixture, !stopping, !isBusy, !isRefreshing, !hasPendingMount,
              !otherOperationPending(), !transfers.isRunning,
              let destination = copyDestinations.first(where: { $0.existingNTFS?.requestID == receipt.id }) else { return false }
        return transfers.readiness(for: destination).canChooseSources
    }

    func copyAvailability(for receipt: SavedExistingMount) -> LocalizedStringResource {
        if let destination = copyDestinations.first(where: { $0.existingNTFS?.requestID == receipt.id }) {
            if stopping || isBusy || isRefreshing || hasPendingMount || otherOperationPending() {
                return CopyReadiness.operationPending.message
            }
            return transfers.readiness(for: destination).message
        }
        guard receipt.status?.phase == .mounted, verifiedMounts.contains(receipt.id) else {
            return "This recorded mount is not currently verified. Reconcile it before opening or copying; a saved path is not a current destination."
        }
        if receipt.intent.access == .readOnly { return CopyReadiness.readOnly.message }
        if let provider = receipt.status?.providerBuild, TransferCoordinator.supportsExistingNTFS(providerBuild: provider) {
            return "This existing NTFS mount has no admitted current copy destination. Refresh and reconcile its attachment, protection and ownership before copying."
        }
        return "In-app copying is unavailable until this exact existing-volume provider passes separate transfer qualification. Open the verified mount in Finder if available; do not use a saved path after disconnection."
    }

    func chooseSourcesForCopy(_ id: UUID) {
        guard let receipt = receipts.first(where: { $0.id == id }), canCopy(receipt),
              let destination = copyDestinations.first(where: { $0.existingNTFS?.requestID == id }) else { return }
        onChooseCopyDestination(destination)
    }

    private func publishCopyDestinations(_ values: [TransferDestinationChoice]) {
        guard values != copyDestinations else { return }
        copyDestinations = values
        copyDestinationsChanged(values)
    }

    private func revokeVerification(for id: UUID) {
        verifiedMounts.remove(id)
        publishCopyDestinations(copyDestinations.filter { $0.existingNTFS?.requestID != id })
    }

    /// An intermediate observation may revoke a choice. Only a completed refresh can add one.
    private func refreshCopyDestinations(in catalog: CatalogSnapshot, retainingOnly: Bool = false) {
        guard !fixture, isConnected, !stopping, let sessionID = client.sessionID,
              handshake?.sessionID == sessionID, let epoch = handshake?.helperEpoch, catalog.observationsCurrent else {
            publishCopyDestinations([]); return
        }
        let choices = receipts.compactMap { receipt -> TransferDestinationChoice? in
            guard receipt.refused == nil, verifiedMounts.contains(receipt.id), let status = receipt.status,
                  status.phase == .mounted, status.intent.filesystem == .ntfs, status.intent.access == .readWrite,
                  status.intent.target.helperEpoch == epoch, let mount = status.mount,
                  catalog.disk(id: status.intent.target.attachmentID)?.volume?.filesystem == .ntfs,
                  mount.disk == status.intent.target, mount.accessMode == .readWrite,
                  let provider = status.providerBuild, TransferCoordinator.supportsExistingNTFS(providerBuild: provider) else { return nil }
            let eligibility = EligibilityPolicy.evaluateMount(target: status.intent.target, access: .readWrite, in: catalog)
            guard eligibility.isEligible, let physicalID = eligibility.physicalDiskID,
                  let physical = catalog.disk(id: physicalID) else { return nil }
            return TransferDestinationChoice(mount: mount, physicalDisk: physical.identity, label: receipt.displayName,
                filesystem: .ntfs, existingNTFS: ExistingNTFSTransferBinding(operationID: status.operationID,
                    requestID: status.requestID, sessionID: sessionID, helperEpoch: epoch, providerBuild: provider))
        }
        publishCopyDestinations(retainingOnly ? copyDestinations.filter { previous in
            choices.contains { $0.hasSameBinding(as: previous) }
        } : choices)
    }

    private func matches(_ status: ExistingVolumeMountStatus, _ destination: TransferDestinationChoice) -> Bool {
        guard let binding = destination.existingNTFS else { return false }
        return status.operationID == binding.operationID && status.requestID == binding.requestID &&
            status.intent.target == destination.mount.disk && status.intent.target.helperEpoch == binding.helperEpoch &&
            status.intent.filesystem == .ntfs && status.intent.access == .readWrite && status.phase == .mounted &&
            status.mount == destination.mount && status.providerBuild == binding.providerBuild
    }

    private func revokeIncompatibleChoices(_ status: ExistingVolumeMountStatus) {
        publishCopyDestinations(copyDestinations.filter { choice in
            guard let binding = choice.existingNTFS else { return false }
            return (binding.requestID != status.requestID && binding.operationID != status.operationID) ||
                matches(status, choice)
        })
    }

    private func currentCopyBinding(for destination: TransferDestinationChoice) -> ExistingNTFSTransferBinding? {
        guard !fixture, !Task.isCancelled, !stopping, !isBusy, !hasPendingMount, !copyValidationBlocked(), isConnected,
              copyDestinations.contains(where: { $0.hasSameBinding(as: destination) }), destination.freshNTFS == nil,
              let binding = destination.existingNTFS, client.sessionID == binding.sessionID,
              handshake?.sessionID == binding.sessionID, handshake?.helperEpoch == binding.helperEpoch,
              TransferCoordinator.supportsExistingNTFS(providerBuild: binding.providerBuild) else { return nil }
        return binding
    }

    /// A displayed destination is never sufficient authority for a new ordinary-user file job.
    func validateCopyDestination(_ destination: TransferDestinationChoice) async throws {
        guard let binding = currentCopyBinding(for: destination) else { throw TransferFailure.identityChanged }
        do {
            guard case .existingMount(let status) = try await client.request(.existingMountStatus(operationID: binding.operationID)),
                  matches(status, destination), currentCopyBinding(for: destination) == binding,
                  case .catalog(let snapshot) = try await client.request(.catalog),
                  client.sessionID == binding.sessionID else {
                throw TransferFailure.identityChanged
            }
            refreshCopyDestinations(in: snapshot, retainingOnly: true)
            guard currentCopyBinding(for: destination) == binding,
                  await HelperMountObservation.isCurrentExisting(destination.mount),
                  currentCopyBinding(for: destination) == binding else {
                throw TransferFailure.identityChanged
            }
            guard let receipt = receipts.first(where: { $0.id == binding.requestID }) else {
                throw TransferFailure.identityChanged
            }
            try await accept(status, for: receipt)
            guard currentCopyBinding(for: destination) == binding,
                  let current = receipts.first(where: { $0.id == binding.requestID })?.status,
                  current == status, matches(current, destination) else {
                throw TransferFailure.identityChanged
            }
        } catch {
            publishCopyDestinations(copyDestinations.filter { !$0.hasSameBinding(as: destination) })
            throw TransferFailure.identityChanged
        }
    }

    func start() {
        guard !fixture, observationTask == nil else { return }
        observationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let loaded = try await ExistingMountReceiptStore.load()
                var operations = Set<UUID>()
                for receipt in loaded {
                    guard receipt.digest == (try StrictEnvelope.digest(receipt.intent)), receipt.intent.hasSupportedShape,
                          receipt.status == nil || receipt.refused == nil
                    else { throw HelperFailure.persistenceFailure }
                    if let status = receipt.status {
                        guard operations.insert(status.operationID).inserted,
                              status.matches(requestID: receipt.id, intent: receipt.intent, operationID: nil)
                        else { throw HelperFailure.persistenceFailure }
                    }
                }
                receipts = loaded
                recoveryUncertain = false
            } catch {
                message = "Saved mount requests could not be read safely. New mounts are blocked until their status is recovered."
                return
            }
            while !Task.isCancelled && !stopping {
                if !isBusy && !isRefreshing {
                    await refreshOnce()
                    dispatchNextArrival()
                }
                do { try await Task.sleep(for: .seconds(3)) } catch { break }
            }
        }
    }

    func refresh() {
        guard !fixture, !isBusy, !isRefreshing, !stopping else { return }
        actionTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshOnce()
            self.dispatchNextArrival()
        }
    }

    private func refreshOnce() async {
        guard !isRefreshing, !isBusy, !stopping else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            if handshake == nil || client.sessionID == nil { handshake = try await client.connect() }
            guard let handshake else { throw HelperFailure.unauthorizedSession }
            guard case .automaticMountPolicy(let policy) = try await client.request(.automaticMountPolicyStatus),
                  case .driveRules(let rules) = try await client.request(.driveRulesStatus),
                  case .catalog(let snapshot) = try await client.request(.catalog),
                  snapshot.disks.allSatisfy({ $0.identity.helperEpoch == handshake.helperEpoch })
            else { throw HelperFailure.incompatibleProtocol }
            if let driveRules, driveRules != rules {
                baselineNextCatalog = true
                postMountIntents.removeAll()
            }
            driveRules = rules
            automaticEnabled = policy.enabled && rules.automaticMountingEnabled
            capabilities = policy.capabilities
            isConnected = true
            catalog = snapshot
            refreshCopyDestinations(in: snapshot, retainingOnly: true)
            let retained = copyDestinations
            // Observe disabled arrivals too, and establish a baseline before recovery or dispatch.
            _ = tracker.candidates(in: snapshot, enabled: automaticEnabled && !baselineNextCatalog,
                qualifiedFilesystems: qualifiedFilesystems)
            if snapshot.observationsCurrent { baselineNextCatalog = false }
            targets = snapshot.disks.compactMap { disk in
                guard let filesystem = disk.volume?.filesystem,
                      [.ntfs, .ext2, .ext3, .ext4, .btrfs].contains(filesystem) else { return nil }
                return ExistingMountTarget(disk: disk, candidate: ExistingProviderMountPolicy.candidate(
                    for: disk.identity, in: snapshot, qualifiedFilesystems: qualifiedFilesystems))
            }
            for receipt in receipts where receipt.refused == nil && receipt.status == nil {
                guard case .existingMountLookup(let lookup) = try await client.request(.lookupExistingMount(
                    requestID: receipt.id, digest: receipt.digest)) else { throw HelperFailure.incompatibleProtocol }
                if case .journaled(let status) = lookup { try await accept(status, for: receipt) }
            }
            for receipt in receipts where receipt.refused == nil && receipt.status?.phase.hasReleasedResources == false {
                guard let previous = receipt.status,
                      case .existingMount(let status) = try await client.request(.existingMountStatus(operationID: previous.operationID)),
                      status.requestID == receipt.id, status.operationID == previous.operationID
                else { throw HelperFailure.incompatibleProtocol }
                try await accept(status, for: receipt)
            }
            guard case .existingMounts(let statuses) = try await client.request(.existingMountOperations),
                  Set(statuses.map(\.requestID)).count == statuses.count,
                  Set(statuses.map(\.operationID)).count == statuses.count else {
                throw HelperFailure.incompatibleProtocol
            }
            // Withdraw every incompatible row in this reply before the first save can suspend.
            for status in statuses { revokeIncompatibleChoices(status) }
            for status in statuses { try await acceptJournalEntry(status) }
            var verified = Set<UUID>()
            for receipt in receipts where receipt.refused == nil &&
                (receipt.status?.phase == .mounted || receipt.status?.phase == .outcomeUnknown) {
                guard let status = receipt.status, let mount = status.mount,
                      await HelperMountObservation.isCurrentExisting(mount),
                      let saved = receipts.first(where: { $0.id == receipt.id })?.status,
                      saved == status else {
                    revokeVerification(for: receipt.id)
                    continue
                }
                verified.insert(receipt.id)
            }
            guard !stopping, client.sessionID == handshake.sessionID,
                  self.handshake?.sessionID == handshake.sessionID, self.handshake?.helperEpoch == handshake.helperEpoch
            else { throw HelperFailure.unauthorizedSession }
            let withdrawn = TransferDestinationChoice.withdrawnRequests(from: retained, remaining: copyDestinations)
            verifiedMounts = verified.subtracting(withdrawn)
            refreshCopyDestinations(in: snapshot)
            await performPostMountActions()
        } catch {
            isConnected = false
            capabilities = []
            verifiedMounts.removeAll()
            publishCopyDestinations([])
            message = Self.message(for: error)
            handshake = nil
        }
    }

    func setAutomaticEnabled(_ enabled: Bool) {
        guard canChangeAutomaticPolicy, enabled != automaticEnabled else { return }
        baselineNextCatalog = true
        run {
            var lease: FormatAuthorizationLease?
            do {
                if enabled { lease = try await self.authorization.requestAutomaticMountPolicyRight() }
                guard !self.stopping else { throw CancellationError() }
                guard case .automaticMountPolicy(let status) = try await self.client.request(.configureAutomaticMounts(
                    enabled: enabled, authorization: lease?.externalForm)) else { throw HelperFailure.incompatibleProtocol }
                self.automaticEnabled = status.enabled
                self.capabilities = status.capabilities
                // Changing preference cannot convert already-connected devices into new arrivals.
                if let snapshot = self.catalog {
                    _ = self.tracker.candidates(in: snapshot, enabled: false, qualifiedFilesystems: self.qualifiedFilesystems)
                }
                self.message = enabled ? "Automatic mounting is enabled for new attachments. NTFS health is checked before writable access; Linux volumes mount read-only." : "Automatic mounting is off. Current mounts are unchanged."
                if let lease { await self.authorization.release(lease.id) }
            } catch {
                if let lease { await self.authorization.release(lease.id) }
                throw error
            }
        }
    }

    func mount(_ target: ExistingMountTarget) {
        guard canMount(target), let candidate = target.candidate, let snapshot = catalog else { return }
        tracker.suppress(candidate.target, in: snapshot)
        run { try await self.requestMount(candidate, automatic: false, displayName: target.disk.displayName) }
    }

    private func dispatchNextArrival() {
        guard canBeginMount, automaticEnabled, let snapshot = catalog, let driveRules else { return }
        let readOnlyTargets = qualifiedRuleReadOnlyTargets(in: snapshot)
        for candidate in tracker.candidates(in: snapshot, enabled: true, qualifiedFilesystems: qualifiedFilesystems,
            qualifiedReadOnlyTargets: readOnlyTargets) {
            let decision = DriveRulePolicy.decision(for: candidate.target, in: snapshot,
                rules: driveRules.rules, inactiveRuleIDs: Set(driveRules.inactiveRuleIDs), capabilities: capabilities)
            if decision == .blocked {
                tracker.suppress(candidate.target, in: snapshot)
                continue
            }
            guard tracker.claim(candidate, in: snapshot, qualifiedFilesystems: qualifiedFilesystems,
                qualifiedReadOnlyTargets: readOnlyTargets) else { continue }
            let name = snapshot.disk(id: candidate.target.attachmentID)?.displayName ?? candidate.target.bsdName
            run { try await self.requestMount(candidate, automatic: true, displayName: name, ruleDecision: decision) }
            return
        }
    }

    private func qualifiedRuleReadOnlyTargets(in snapshot: CatalogSnapshot) -> Set<DiskIdentity> {
        guard let driveRules else { return [] }
        return Set(snapshot.disks.compactMap { disk in
            let decision = DriveRulePolicy.decision(for: disk.identity, in: snapshot,
                rules: driveRules.rules, inactiveRuleIDs: Set(driveRules.inactiveRuleIDs), capabilities: capabilities)
            guard case .mount(let intent, _) = decision, intent.access == .readOnly else { return nil }
            return intent.target
        })
    }

    private func requestMount(_ candidate: ExistingProviderMountCandidate, automatic: Bool, displayName: String,
                              ruleDecision: DriveRuleDecision = .noRule) async throws {
        var lease: FormatAuthorizationLease?
        var retainedRequestID: UUID?
        do {
            if !automatic { lease = try await authorization.requestMountRight() }
            guard !stopping, !otherOperationPending(), !transfers.isRunning, let catalog,
                  ExistingProviderMountPolicy.candidate(for: candidate.target, in: catalog,
                    qualifiedFilesystems: qualifiedFilesystems,
                    qualifiedReadOnlyTargets: automatic ? qualifiedRuleReadOnlyTargets(in: catalog) : []) == candidate else {
                throw HelperFailure.targetChanged
            }
            let intent: ExistingVolumeMountIntent
            var selectedRule: DriveRule?
            if automatic {
                guard automaticEnabled, let driveRules,
                      DriveRulePolicy.decision(for: candidate.target, in: catalog, rules: driveRules.rules,
                        inactiveRuleIDs: Set(driveRules.inactiveRuleIDs), capabilities: capabilities) == ruleDecision else {
                    throw HelperFailure.targetChanged
                }
            }
            switch ruleDecision {
            case .mount(let adjusted, let rule): intent = adjusted; selectedRule = rule
            case .noRule: intent = ExistingVolumeMountIntent(target: candidate.target, filesystem: candidate.filesystem, access: candidate.access)
            case .blocked: throw HelperFailure.providerUnqualified
            }
            let receipt = SavedExistingMount(requestID: UUID(), intent: intent, digest: try StrictEnvelope.digest(intent),
                displayName: displayName, createdAt: Date())
            try await ExistingMountReceiptStore.save(receipt, createOnly: true)
            receipts.insert(receipt, at: 0)
            if let selectedRule, let sessionID = client.sessionID {
                postMountIntents[receipt.id] = DriveRulePostMountIntent(requestID: receipt.id, intent: intent,
                    sessionID: sessionID, rule: selectedRule)
            }
            if let lease {
                authorizationLeases[receipt.id] = lease.id
                retainedRequestID = receipt.id
            }
            let response: HelperResponseBody
            do {
                response = try await client.request(.mountExisting(intent: intent,
                    authorization: lease.map { .interactive($0.externalForm) } ?? .automatic), requestID: receipt.id)
            } catch {
                // Only an explicit pre-admission refusal can release this intent. Transport, persistence
                // or outcome uncertainty keeps its request ID for read-only lookup; it is never replayed.
                if let failure = error as? HelperFailure,
                   [.authorizationDenied, .providerUnqualified, .targetChanged, .operationBusy,
                    .malformedRequest, .maintenanceMode, .limitExceeded].contains(failure) {
                    try await receiptUpdates.update(receipt.id) {
                        guard var refused = receipts.first(where: { $0.id == receipt.id }),
                              refused.status == nil, refused.intent == receipt.intent,
                              refused.digest == receipt.digest else { throw HelperFailure.targetChanged }
                        refused.refused = failure
                        try await ExistingMountReceiptStore.save(refused)
                        guard let index = receipts.firstIndex(where: { $0.id == receipt.id }),
                              receipts[index].status == nil, receipts[index].intent == receipt.intent,
                              receipts[index].digest == receipt.digest else { throw HelperFailure.targetChanged }
                        receipts[index] = refused
                    }
                    await releaseAuthorization(for: receipt.id)
                    postMountIntents.removeValue(forKey: receipt.id)
                }
                throw error
            }
            guard case .existingMount(let status) = response else { throw HelperFailure.incompatibleProtocol }
            try await accept(status, for: receipt)
            message = "Mount request recorded. The helper is checking the volume and provider."
            // The helper performs a second authorization check after preparation. Its accepted
            // reply is not that boundary; keep the native right alive through mounting or refusal.
        } catch {
            if retainedRequestID == nil, let lease { await authorization.release(lease.id) }
            throw error
        }
    }

    private func performPostMountActions() async {
        for receipt in receipts {
            guard var pending = postMountIntents[receipt.id], let status = receipt.status else { continue }
            let rule = pending.consume(status: status, sessionID: client.sessionID,
                helperEpoch: handshake?.helperEpoch, mountVerified: verifiedMounts.contains(receipt.id))
            postMountIntents[receipt.id] = pending
            guard let rule, let mount = status.mount else { continue }
            postMountIntents.removeValue(forKey: receipt.id)
            // The intent is consumed before any side effect. Reconnection cannot recreate it.
            guard !stopping, !otherOperationPending(), !transfers.isRunning,
                  let session = client.sessionID, let epoch = handshake?.helperEpoch else { continue }
            guard case .existingMount(let current) = try? await client.request(.existingMountStatus(operationID: status.operationID)),
                  current.phase == .mounted, current == status,
                  await HelperMountObservation.isCurrentExisting(mount) else {
                revokeVerification(for: receipt.id)
                continue
            }
            guard !Task.isCancelled, !stopping,
                  client.sessionID == session, handshake?.sessionID == session, handshake?.helperEpoch == epoch,
                  receipts.first(where: { $0.id == receipt.id })?.status == status,
                  !otherOperationPending(), !transfers.isRunning, verifiedMounts.contains(receipt.id) else { continue }
            if rule.openFinderAfterMount {
                _ = finderMountOpener.openVerified(mount)
            }
            if let jobID = rule.backupJobID, !startRuleBackup(jobID, mount) {
                message = "The volume mounted, but its backup did not start because the job or qualified writable destination was unavailable. Start it manually from Backups when ready."
            }
        }
    }

    func finish(_ id: UUID, ejectWhole: Bool) {
        guard let receipt = receipts.first(where: { $0.id == id }), canFinish(receipt, ejectWhole: ejectWhole), let status = receipt.status else { return }
        if let catalog {
            tracker.suppress(receipt.intent.target, in: catalog)
            if ejectWhole, let physical = EligibilityPolicy.evaluateMount(target: receipt.intent.target,
                access: receipt.intent.access, in: catalog).physicalDiskID, let disk = catalog.disk(id: physical) {
                tracker.suppress(disk.identity, in: catalog)
            }
        }
        run {
            // A helper eject affects every sibling; stop app copies before it can begin.
            await self.transfers.cancelAndWait()
            guard !self.otherOperationPending(), !self.stopping else { throw HelperFailure.operationBusy }
            guard self.receipts.first(where: { $0.id == id })?.status == status else { throw HelperFailure.targetChanged }
            self.revokeVerification(for: id)
            guard case .existingMount(let latest) = try await self.client.request(.finishExistingMount(
                operationID: status.operationID, ejectWhole: ejectWhole)) else { throw HelperFailure.incompatibleProtocol }
            try await self.accept(latest, for: receipt)
        }
    }

    func reconcile(_ id: UUID) {
        guard !fixture, !isBusy, !isRefreshing, isConnected, !stopping,
              let receipt = receipts.first(where: { $0.id == id }), receipt.refused == nil,
              let status = receipt.status else { refresh(); return }
        run {
            guard case .existingMount(let latest) = try await self.client.request(.reconcileExistingMount(
                operationID: status.operationID)) else { throw HelperFailure.incompatibleProtocol }
            try await self.accept(latest, for: receipt)
        }
    }

    func openInFinder(_ id: UUID) {
        guard let receipt = receipts.first(where: { $0.id == id }), canOpen(receipt),
              let session = client.sessionID, let epoch = handshake?.helperEpoch,
              let status = receipt.status, let mount = status.mount else { return }
        run {
            guard case .existingMount(let current) = try await self.client.request(.existingMountStatus(operationID: status.operationID)),
                  current == status, current.phase == .mounted,
                  await HelperMountObservation.isCurrentExisting(mount), !Task.isCancelled, !self.stopping,
                  self.client.sessionID == session, self.handshake?.sessionID == session, self.handshake?.helperEpoch == epoch,
                  self.isConnected, self.verifiedMounts.contains(id),
                  self.receipts.first(where: { $0.id == id })?.status == status else {
                self.revokeVerification(for: id)
                throw HelperFailure.targetChanged
            }
            guard self.finderMountOpener.openVerified(mount) else {
                throw HelperFailure.serviceUnavailable
            }
        }
    }

    private func accept(_ status: ExistingVolumeMountStatus, for receipt: SavedExistingMount) async throws {
        guard receipt.refused == nil,
              status.matches(requestID: receipt.id, intent: receipt.intent, operationID: receipt.status?.operationID)
        else {
            revokeVerification(for: receipt.id)
            throw HelperFailure.targetChanged
        }
        try await acceptJournalEntry(status)
    }

    private func acceptJournalEntry(_ status: ExistingVolumeMountStatus) async throws {
        revokeIncompatibleChoices(status)
        try await receiptUpdates.update(status.requestID) {
            try await saveStatus(status)
        }
    }

    private func saveStatus(_ status: ExistingVolumeMountStatus) async throws {
        guard status.intent.hasSupportedShape,
              !receipts.contains(where: { $0.id != status.requestID && $0.status?.operationID == status.operationID })
        else { throw HelperFailure.incompatibleProtocol }
        if let mount = status.mount {
            guard mount.disk == status.intent.target, mount.accessMode == status.intent.access else { throw HelperFailure.targetChanged }
        }
        let previous = receipts.first { $0.id == status.requestID }
        var receipt: SavedExistingMount
        if let previous {
            receipt = previous
            guard receipt.intent == status.intent, receipt.refused == nil,
                  receipt.status == nil || receipt.status?.operationID == status.operationID,
                  (receipt.status?.sequence ?? 0) <= status.sequence else { throw HelperFailure.targetChanged }
            if let prior = receipt.status, prior.sequence == status.sequence {
                guard prior == status else { throw HelperFailure.targetChanged }
                return
            }
        } else {
            guard receipts.count < 256 else { throw HelperFailure.limitExceeded }
            receipt = SavedExistingMount(requestID: status.requestID, intent: status.intent,
                digest: try StrictEnvelope.digest(status.intent), displayName: status.intent.target.bsdName, createdAt: Date())
        }
        receipt.status = status
        try await ExistingMountReceiptStore.save(receipt)
        // Main-actor work may insert a different row or advance this request during the save.
        if let index = receipts.firstIndex(where: { $0.id == receipt.id }) {
            let current = receipts[index]
            guard current.intent == receipt.intent, current.digest == receipt.digest,
                  current.refused == nil else { throw HelperFailure.targetChanged }
            if current.status == status { return }
            guard let previous, current.status?.operationID == previous.status?.operationID,
                  current.status?.sequence == previous.status?.sequence else { throw HelperFailure.targetChanged }
            receipts[index] = receipt
        } else {
            guard previous == nil, receipts.count < 256 else { throw HelperFailure.targetChanged }
            receipts.insert(receipt, at: 0)
        }
        if status.phase != .accepted && status.phase != .preparing {
            await releaseAuthorization(for: receipt.id)
        }
    }

    private func releaseAuthorization(for requestID: UUID) async {
        if let leaseID = authorizationLeases.removeValue(forKey: requestID) { await authorization.release(leaseID) }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !isBusy, !stopping else { return }
        isBusy = true
        message = nil
        actionTask = Task { [weak self] in
            guard let self else { return }
            do { try await action() } catch { message = Self.message(for: error) }
            isBusy = false
            actionTask = nil
            if !stopping { await refreshOnce() }
        }
    }

    func stop() async {
        stopping = true
        publishCopyDestinations([])
        observationTask?.cancel()
        await observationTask?.value
        // Keep authorization alive through the helper admission reply. GUI termination never kills a worker.
        await actionTask?.value
        // Preserve a normal in-flight admission across window closure. If the helper becomes
        // unreachable, destroying the remaining right makes its deferred check fail closed.
        for _ in 0..<90 {
            guard !authorizationLeases.isEmpty, client.sessionID != nil else { break }
            do {
                for requestID in Array(authorizationLeases.keys) {
                    guard let receipt = receipts.first(where: { $0.id == requestID }) else { continue }
                    if let previous = receipt.status {
                        guard case .existingMount(let status) = try await client.request(.existingMountStatus(operationID: previous.operationID))
                        else { throw HelperFailure.incompatibleProtocol }
                        try await accept(status, for: receipt)
                    } else {
                        guard case .existingMountLookup(let lookup) = try await client.request(.lookupExistingMount(requestID: requestID, digest: receipt.digest))
                        else { throw HelperFailure.incompatibleProtocol }
                        if case .journaled(let status) = lookup { try await accept(status, for: receipt) }
                    }
                }
                if !authorizationLeases.isEmpty { try await Task.sleep(for: .seconds(1)) }
            } catch { break }
        }
        for requestID in Array(authorizationLeases.keys) { await releaseAuthorization(for: requestID) }
        client.disconnect()
        verifiedMounts.removeAll()
    }

    private func applyFixture(_ name: String) {
        guard name != "existingMountUnavailable" else { return }
        let epoch = UUID()
        let disk = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
            bsdName: "fixture-volume", registryEntryID: 1)
        let readOnly = name == "existingMountReadOnly"
        let filesystem: FilesystemKind = readOnly ? .ext4 : .ntfs
        let access: MountAccessMode = readOnly ? .readOnly : .readWrite
        let intent = ExistingVolumeMountIntent(target: disk, filesystem: filesystem, access: access)
        let requestID = UUID()
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: disk,
            filesystemID: "fixture:existing", mountPath: "/Volumes/Fixture Existing", accessMode: access)
        isConnected = true
        automaticEnabled = true
        capabilities = [ExistingMountCapability(filesystem: filesystem, access: access,
            providerBuild: ProviderBuildIdentity(identifier: "fixture", version: "fixture", digest: "fixture"))]
        let status: ExistingVolumeMountStatus? = name == "existingMountUncertain" ? nil :
            ExistingVolumeMountStatus(operationID: UUID(), requestID: requestID, intent: intent,
                phase: .mounted, mutationMayHaveBegun: !readOnly, sequence: 1, mount: mount)
        receipts = [SavedExistingMount(requestID: requestID, intent: intent, digest: "fixture",
            displayName: readOnly ? "Fixture Linux Data" : "Fixture NTFS Data", createdAt: Date(), status: status)]
        if status != nil { verifiedMounts.insert(requestID) }
        if status == nil { message = "The original request has no confirmed result. It will be looked up without repeating the mount." }
    }

    static func title(for receipt: SavedExistingMount) -> LocalizedStringResource {
        if receipt.refused != nil { return "Mount refused" }
        switch receipt.status?.phase {
        case nil: return "Request outcome unknown — reconcile before retrying"
        case .accepted, .preparing: return "Checking volume"
        case .mounting: return "Mounting"
        case .mounted: return receipt.intent.access == .readOnly ? "Mounted read-only" : "Mounted writable"
        case .unmounting: return "Unmounting"
        case .unmounted: return "Unmounted"
        case .ejecting: return "Ejecting whole device"
        case .ejected: return "Device ejected"
        case .externallyRemoved: return "Removed outside TernDrive"
        case .failedBeforeMount: return "Mount refused before provider launch"
        case .outcomeUnknown: return "Outcome unknown — reconcile before retrying"
        }
    }

    static func message(for error: any Error) -> LocalizedStringResource {
        switch error as? HelperFailure {
        case .providerUnqualified: "This provider or volume state is unsupported. Writable NTFS requires successful independent health checks; Linux mounts require a qualified read-only provider."
        case .targetChanged: "The volume changed or could not be verified. Refresh its identity before making a new request."
        case .authorizationDenied: "Authorization was declined. No new mount was authorized."
        case .operationBusy: "Another operation is using the device. Finish or reconcile it before continuing."
        case .signingNotConfigured, .authenticationUnavailable, .incompatibleProtocol: "This app cannot use the installed helper. Install the matching complete signed build to enable preserved-content mounts."
        case .persistenceFailure: "The request could not be saved safely. Reconcile its recorded status before trying another mount."
        default: "The helper could not confirm the result. Refresh or reconcile the saved request; TernDrive will not repeat it automatically."
        }
    }
}
