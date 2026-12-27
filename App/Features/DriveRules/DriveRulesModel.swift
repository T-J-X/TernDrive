import DiskDomain
import Foundation
import HelperClient
import Observation
import OperationContracts

@MainActor @Observable
final class DriveRulesModel: Equatable {
    private(set) var targets: [DiskSnapshot] = []
    private(set) var status = DriveRulesStatus(rules: [], automaticMountingEnabled: false)
    private(set) var isBusy = false
    private(set) var isConnected = false
    private(set) var message: LocalizedStringResource?
    var selectedTarget: DiskIdentity?
    var mountPreference: DriveMountPreference = .automatic
    var openFinderAfterMount = false
    var backupJobID: UUID?
    @ObservationIgnored private let client = AuthenticatedHelperClient()
    @ObservationIgnored private let authorization = FormatAuthorization()
    @ObservationIgnored private var catalog: CatalogSnapshot?
    @ObservationIgnored private var stopped = false
    private let isFixture: Bool

    init(isFixture: Bool = false) {
        self.isFixture = isFixture
        client.onConnectionEnded = { [weak self] in
            self?.isConnected = false
            self?.targets = []
            self?.selectedTarget = nil
        }
    }
    nonisolated static func == (lhs: DriveRulesModel, rhs: DriveRulesModel) -> Bool { lhs === rhs }

    var selectedRule: DriveRule? {
        guard let selectedTarget, let catalog,
              let selector = DriveRulePolicy.selector(for: selectedTarget, in: catalog) else { return nil }
        let matches = status.rules.filter { DriveRulePolicy.sharesIdentity($0.selector, selector) }
        return matches.count == 1 ? matches.first : nil
    }
    var canSave: Bool { !isFixture && !stopped && isConnected && !isBusy && selectedTarget != nil }

    func refresh() async {
        guard !isFixture, !stopped, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do { try await reload() }
        catch { fail(error) }
    }

    private func reload() async throws {
        let handshake = try await client.connect()
        guard case .driveRules(let rules) = try await client.request(.driveRulesStatus),
              case .catalog(let snapshot) = try await client.request(.catalog),
              snapshot.observationsCurrent, snapshot.protectionComplete,
              snapshot.disks.allSatisfy({ $0.identity.helperEpoch == handshake.helperEpoch }) else {
            throw HelperFailure.targetChanged
        }
        guard !stopped, !Task.isCancelled else { return }
        catalog = snapshot
        status = rules
        targets = snapshot.disks.filter { disk in
            guard let selector = DriveRulePolicy.selector(for: disk.identity, in: snapshot) else { return false }
            return DriveRulePolicy.isUnique(selector, target: disk.identity, in: snapshot) &&
                EligibilityPolicy.evaluateMount(target: disk.identity, access: .readOnly, in: snapshot).isEligible
        }
        if !targets.contains(where: { $0.identity == selectedTarget }) { select(nil) }
        isConnected = true
    }

    func select(_ identity: DiskIdentity?) {
        selectedTarget = identity
        let rule = selectedRule
        mountPreference = rule?.mountPreference ?? .automatic
        openFinderAfterMount = rule?.openFinderAfterMount ?? false
        backupJobID = rule?.backupJobID
    }

    func save(jobs: BackupJobState) async {
        guard canSave, let selectedTarget, jobs.permitsRule(jobID: backupJobID),
              let session = client.sessionID else { return }
        let update = DriveRuleUpdate(ruleID: selectedRule?.id, target: selectedTarget,
            mountPreference: mountPreference, openFinderAfterMount: openFinderAfterMount, backupJobID: backupJobID)
        await change(message: "Rule saved. It applies to a future attachment while automatic mounting is enabled.") {
            form in
            guard self.client.sessionID == session, self.selectedTarget == selectedTarget,
                  self.selectedRule?.id == update.ruleID, self.mountPreference == update.mountPreference,
                  self.openFinderAfterMount == update.openFinderAfterMount,
                  self.backupJobID == update.backupJobID, jobs.permitsRule(jobID: update.backupJobID)
            else { throw HelperFailure.targetChanged }
            return .saveDriveRule(update: update, authorization: form)
        }
    }

    func remove(_ ruleID: UUID) async {
        guard !isFixture, !stopped, isConnected, !isBusy, status.rules.contains(where: { $0.id == ruleID }) else { return }
        await change(message: "Rule removed. Current mounts are unchanged.") {
            form in .removeDriveRule(ruleID: ruleID, authorization: form)
        }
    }

    private func change(message successMessage: LocalizedStringResource, _ request: (Data) throws -> HelperRequestBody) async {
        isBusy = true
        message = nil
        defer { isBusy = false }
        var lease: FormatAuthorizationLease?
        do {
            lease = try await authorization.requestAutomaticMountPolicyRight()
            guard !stopped, !Task.isCancelled, let lease else { throw CancellationError() }
            let command = try request(lease.externalForm)
            guard case .driveRules(let rules) = try await client.request(command) else {
                throw HelperFailure.incompatibleProtocol
            }
            status = rules
            await authorization.release(lease.id)
            try await reload()
            select(selectedTarget)
            message = successMessage
        } catch {
            if let lease { await authorization.release(lease.id) }
            fail(error)
        }
    }

    private func fail(_ error: any Error) {
        switch error {
        case HelperFailure.authorizationDenied: message = "The rule was not changed because administrator authorization was not granted."
        case HelperFailure.targetChanged: message = "This volume changed or cannot be identified uniquely. Refresh before saving its rule."
        case HelperFailure.operationBusy: message = "Wait for the current disk operation to finish, then try again."
        default:
            isConnected = false
            message = "The helper could not confirm the change. Refresh to read the saved rules before trying again."
        }
    }

    func stop() { stopped = true; selectedTarget = nil; targets = []; client.disconnect() }
}
