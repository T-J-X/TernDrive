import AppKit
import DiskDomain
import Foundation
import HelperClient
import Observation
import OperationContracts
import TransferKit

struct ExistingMountTarget: Identifiable {
    let disk: DiskSnapshot
    let candidate: ExistingProviderMountCandidate?
    var id: DiskIdentity { disk.identity }
}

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
    @ObservationIgnored var copyDestinationsChanged: @MainActor ([TransferDestinationChoice]) -> Void = { _ in }
    @ObservationIgnored var onChooseCopyDestination: @MainActor (TransferDestinationChoice) -> Void = { _ in }
    @ObservationIgnored var copyValidationBlocked: @MainActor () -> Bool = { true }
    @ObservationIgnored var startRuleBackup: @MainActor (UUID, MountIdentity) -> Bool = { _, _ in false }
    @ObservationIgnored private let client = AuthenticatedHelperClient()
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
    func mountUnavailableReason(for target: ExistingMountTarget) -> LocalizedStringResource? {
        if !isConnected { return capabilitySummary }
        if stopping || isBusy || isRefreshing || hasPendingMount || otherOperationPending() || transfers.isRunning {
            return "A disk operation or copy is running or uncertain. Finish it or reconcile its recorded status before requesting a mount."
        }
        guard let catalog, catalog.observationsCurrent, catalog.disk(id: target.disk.id) == target.disk else {
            return "This target is no longer current. Refresh Existing Volumes and select the current attachment."
        }
        guard catalog.protectionComplete else { return "System and backup protection checks are incomplete. Refresh after resolving protection; no mount request is enabled." }
        let access: MountAccessMode = target.disk.volume?.filesystem == .ntfs ? .readWrite : .readOnly
        if !EligibilityPolicy.evaluateMount(target: target.disk.identity, access: access, in: catalog).isEligible {
            return "Current topology or protection checks refuse this target. Choose another external data volume."
        }
        if !qualifiedFilesystems.contains(target.disk.volume?.filesystem ?? .unknown) {
            return mountAvailability(for: target.disk.volume?.filesystem)
        }
        if target.disk.volume?.mount != nil { return "This volume is already mounted. Use its current mount controls; a new mount is not requested." }
        if target.candidate == nil { return "Current volume state does not permit this mount. Refresh and review its health; no repair or forced mount is attempted." }
        return nil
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
    private var canBeginMount: Bool {
        !fixture && !stopping && isConnected && !isBusy && !isRefreshing && !hasPendingMount &&
        !otherOperationPending() && !transfers.isRunning
    }
    func canMount(_ target: ExistingMountTarget) -> Bool { canBeginMount && target.candidate != nil }
    func canFinish(_ receipt: SavedExistingMount, ejectWhole: Bool = false) -> Bool {
        guard !fixture, !stopping, isConnected, !isBusy, !isRefreshing, !otherOperationPending() else { return false }
        // The helper revalidates the original attachment before ejecting a previously unmounted device.
        if ejectWhole && receipt.status?.phase == .unmounted { return true }
        return (receipt.status?.phase == .mounted || receipt.status?.phase == .outcomeUnknown) && verifiedMounts.contains(receipt.id)
    }
    func canOpen(_ receipt: SavedExistingMount) -> Bool {
        !fixture && !isBusy && receipt.status?.phase == .mounted && verifiedMounts.contains(receipt.id)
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

    private func refreshCopyDestinations() {
        guard !fixture, isConnected, !stopping, let sessionID = client.sessionID,
              let epoch = handshake?.helperEpoch, let catalog, catalog.observationsCurrent else {
            publishCopyDestinations([]); return
        }
        let choices = receipts.compactMap { receipt -> TransferDestinationChoice? in
            guard receipt.refused == nil, verifiedMounts.contains(receipt.id), let status = receipt.status,
                  status.phase == .mounted, status.intent.filesystem == .ntfs, status.intent.access == .readWrite,
                  status.intent.target.helperEpoch == epoch, let mount = status.mount,
                  mount.disk == status.intent.target, mount.accessMode == .readWrite,
                  let provider = status.providerBuild, TransferCoordinator.supportsExistingNTFS(providerBuild: provider) else { return nil }
            let eligibility = EligibilityPolicy.evaluateMount(target: status.intent.target, access: .readWrite, in: catalog)
            guard eligibility.isEligible, let physicalID = eligibility.physicalDiskID,
                  let physical = catalog.disk(id: physicalID) else { return nil }
            return TransferDestinationChoice(mount: mount, physicalDisk: physical.identity, label: receipt.displayName,
                filesystem: .ntfs, existingNTFS: ExistingNTFSTransferBinding(operationID: status.operationID,
                    requestID: status.requestID, sessionID: sessionID, helperEpoch: epoch, providerBuild: provider))
        }
        publishCopyDestinations(choices)
    }

    /// A displayed destination is never sufficient authority for a new ordinary-user file job.
    func validateCopyDestination(_ destination: TransferDestinationChoice) async throws {
        guard !fixture, !stopping, !isBusy, !hasPendingMount, !copyValidationBlocked(), isConnected,
              copyDestinations.contains(destination), destination.freshNTFS == nil,
              let binding = destination.existingNTFS, client.sessionID == binding.sessionID,
              handshake?.helperEpoch == binding.helperEpoch,
              TransferCoordinator.supportsExistingNTFS(providerBuild: binding.providerBuild) else {
            throw TransferFailure.identityChanged
        }
        do {
            guard case .existingMount(let status) = try await client.request(.existingMountStatus(operationID: binding.operationID)),
                  status.operationID == binding.operationID, status.requestID == binding.requestID,
                  status.intent.target == destination.mount.disk, status.intent.target.helperEpoch == binding.helperEpoch,
                  status.intent.filesystem == .ntfs, status.intent.access == .readWrite, status.phase == .mounted,
                  status.mount == destination.mount, status.providerBuild == binding.providerBuild,
                  case .catalog(let snapshot) = try await client.request(.catalog), snapshot.observationsCurrent else {
                throw TransferFailure.identityChanged
            }
            let eligibility = EligibilityPolicy.evaluateMount(target: status.intent.target, access: .readWrite, in: snapshot)
            guard eligibility.isEligible, let physicalID = eligibility.physicalDiskID,
                  snapshot.disk(id: physicalID)?.identity == destination.physicalDisk,
                  await HelperMountObservation.isCurrentExisting(destination.mount), !Task.isCancelled,
                  !stopping, !isBusy, !copyValidationBlocked(), client.sessionID == binding.sessionID,
                  handshake?.helperEpoch == binding.helperEpoch, copyDestinations.contains(destination) else {
                throw TransferFailure.identityChanged
            }
            try await accept(status)
        } catch {
            publishCopyDestinations(copyDestinations.filter { $0.id != destination.id })
            throw TransferFailure.identityChanged
        }
    }

    func start() {
        guard !fixture, observationTask == nil else { return }
        observationTask = Task { [weak self] in
            guard let self else { return }
            do {
                receipts = try await ExistingMountReceiptStore.load()
                for receipt in receipts {
                    guard receipt.digest == (try StrictEnvelope.digest(receipt.intent)), receipt.intent.hasSupportedShape,
                          receipt.status == nil || (receipt.status?.requestID == receipt.requestID && receipt.status?.intent == receipt.intent)
                    else { throw HelperFailure.persistenceFailure }
                }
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
                if case .journaled(let status) = lookup { try await accept(status) }
            }
            for receipt in receipts where receipt.refused == nil && receipt.status?.phase.hasReleasedResources == false {
                guard let previous = receipt.status,
                      case .existingMount(let status) = try await client.request(.existingMountStatus(operationID: previous.operationID))
                else { throw HelperFailure.incompatibleProtocol }
                try await accept(status)
            }
            guard case .existingMounts(let statuses) = try await client.request(.existingMountOperations) else {
                throw HelperFailure.incompatibleProtocol
            }
            for status in statuses { try await accept(status) }
            verifiedMounts.removeAll()
            for receipt in receipts where receipt.status?.phase == .mounted || receipt.status?.phase == .outcomeUnknown {
                guard let mount = receipt.status?.mount, await HelperMountObservation.isCurrentExisting(mount) else { continue }
                verifiedMounts.insert(receipt.id)
            }
            refreshCopyDestinations()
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
                    var refused = receipt
                    refused.refused = failure
                    try await ExistingMountReceiptStore.save(refused)
                    if let index = receipts.firstIndex(where: { $0.id == receipt.id }) { receipts[index] = refused }
                    await releaseAuthorization(for: receipt.id)
                    postMountIntents.removeValue(forKey: receipt.id)
                }
                throw error
            }
            guard case .existingMount(let status) = response else { throw HelperFailure.incompatibleProtocol }
            try await accept(status)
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
                  case .existingMount(let current) = try? await client.request(.existingMountStatus(operationID: status.operationID)),
                  current.operationID == status.operationID, current.requestID == status.requestID,
                  current.intent == status.intent, current.sequence == status.sequence,
                  current.phase == .mounted, current.mount == mount,
                  await HelperMountObservation.isCurrentExisting(mount) else { continue }
            if rule.openFinderAfterMount {
                _ = NSWorkspace.shared.open(URL(fileURLWithPath: mount.mountPath, isDirectory: true))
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
            self.verifiedMounts.remove(id)
            self.publishCopyDestinations(self.copyDestinations.filter { $0.existingNTFS?.requestID != id })
            guard case .existingMount(let latest) = try await self.client.request(.finishExistingMount(
                operationID: status.operationID, ejectWhole: ejectWhole)) else { throw HelperFailure.incompatibleProtocol }
            try await self.accept(latest)
        }
    }

    func reconcile(_ id: UUID) {
        guard !fixture, !isBusy, !isRefreshing, isConnected, !stopping,
              let status = receipts.first(where: { $0.id == id })?.status else { refresh(); return }
        run {
            guard case .existingMount(let latest) = try await self.client.request(.reconcileExistingMount(
                operationID: status.operationID)) else { throw HelperFailure.incompatibleProtocol }
            try await self.accept(latest)
        }
    }

    func openInFinder(_ id: UUID) {
        guard let receipt = receipts.first(where: { $0.id == id }), canOpen(receipt),
              let status = receipt.status, let mount = status.mount else { return }
        run {
            guard case .existingMount(let current) = try await self.client.request(.existingMountStatus(operationID: status.operationID)),
                  current.phase == .mounted, current.mount == mount,
                  await HelperMountObservation.isCurrentExisting(mount) else {
                self.verifiedMounts.remove(id)
                throw HelperFailure.targetChanged
            }
            guard NSWorkspace.shared.open(URL(fileURLWithPath: mount.mountPath, isDirectory: true)) else {
                throw HelperFailure.serviceUnavailable
            }
        }
    }

    private func accept(_ status: ExistingVolumeMountStatus) async throws {
        guard status.intent.hasSupportedShape else { throw HelperFailure.incompatibleProtocol }
        if let mount = status.mount {
            guard mount.disk == status.intent.target, mount.accessMode == status.intent.access else { throw HelperFailure.targetChanged }
        }
        let index = receipts.firstIndex { $0.id == status.requestID }
        var receipt: SavedExistingMount
        if let index {
            receipt = receipts[index]
            guard receipt.intent == status.intent, receipt.refused == nil,
                  receipt.status == nil || receipt.status?.operationID == status.operationID,
                  (receipt.status?.sequence ?? 0) <= status.sequence else { throw HelperFailure.targetChanged }
            if receipt.status?.sequence == status.sequence { return }
        } else {
            guard receipts.count < 256 else { throw HelperFailure.limitExceeded }
            receipt = SavedExistingMount(requestID: status.requestID, intent: status.intent,
                digest: try StrictEnvelope.digest(status.intent), displayName: status.intent.target.bsdName, createdAt: Date())
        }
        receipt.status = status
        try await ExistingMountReceiptStore.save(receipt)
        if let index { receipts[index] = receipt } else { receipts.insert(receipt, at: 0) }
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
                        try await accept(status)
                    } else {
                        guard case .existingMountLookup(let lookup) = try await client.request(.lookupExistingMount(requestID: requestID, digest: receipt.digest))
                        else { throw HelperFailure.incompatibleProtocol }
                        if case .journaled(let status) = lookup { try await accept(status) }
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
