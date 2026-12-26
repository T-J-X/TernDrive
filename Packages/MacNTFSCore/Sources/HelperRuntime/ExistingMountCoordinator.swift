import DiskDomain
import Foundation
import OperationContracts

/// Concrete providers retain device/worker ownership until positive settlement, including on error.
public protocol ExistingMountExecuting: Sendable {
    func prepare(_ intent: ExistingVolumeMountIntent, operationID: UUID, userID: UInt32) async throws
    func mount(operationID: UUID) async throws -> MountIdentity
    func finish(operationID: UUID, ejectWhole: Bool) async throws
    func reconcileExternalRemoval(operationID: UUID) async throws
    func releaseFailedPreparation(operationID: UUID) async throws
    func hasRetainedResources() async -> Bool
    func hasRetainedResources(operationID: UUID) async -> Bool
}
public extension ExistingMountExecuting {
    func hasRetainedResources(operationID: UUID) async -> Bool { await hasRetainedResources() }
}

/// Emitted only after an exact reviewed provider proves its guard refused before any filesystem write.
public enum ExistingMountExecutionFailure: Error, Sendable { case refusedBeforeMutation }

/// Existing-volume records never contain authorization forms or a destructive format plan.
public struct ExistingMountRecord: Codable, Sendable {
    public let operationID: UUID
    public let requestID: UUID
    public let principal: HelperPrincipal
    public let intent: ExistingVolumeMountIntent
    public let canonicalDigest: String
    public let admittedAt: Date
    public var bootSessionID: UUID?
    public var providerBuild: ProviderBuildIdentity?
    public var driveRuleID: UUID?
    public var phase: ExistingVolumeMountPhase = .accepted
    public var mutationMayHaveBegun = false
    public var resourcesMayExist = false
    public var sequence: UInt64 = 1
    public var mount: MountIdentity?
    public var failure: HelperFailure?

    public var status: ExistingVolumeMountStatus {
        .init(operationID: operationID, requestID: requestID, intent: intent, phase: phase,
              mutationMayHaveBegun: mutationMayHaveBegun, sequence: sequence, mount: mount, failure: failure, providerBuild: providerBuild)
    }
}

/// Saved opt-in has no bearer secret and ceases to apply when app trust or provider bytes change.
public struct SavedAutomaticMountPolicy: Codable, Sendable {
    public let userID: UInt32
    public let enabled: Bool
    public let clientRequirement: String
    public let providerBuilds: [ProviderBuildIdentity]
    public var capabilities: [ExistingMountCapability]? = nil
    public var driveRules: [SavedDriveRuleBinding]? = nil
}

/// Each saved rule retains its own trust binding; editing another rule cannot refresh its authority.
public struct SavedDriveRuleBinding: Codable, Sendable {
    public let rule: DriveRule
    public let clientRequirement: String
    public let capabilities: [ExistingMountCapability]
}

public protocol ExistingMountJournaling: Sendable {
    func saveExistingMount(_ record: ExistingMountRecord) async throws
    func loadExistingMounts() async throws -> [ExistingMountRecord]
    func saveAutomaticMountPolicy(_ policy: SavedAutomaticMountPolicy) async throws
    func loadAutomaticMountPolicies() async throws -> [SavedAutomaticMountPolicy]
}

/// Owns one admitted mount independently of XPC. Recovery records uncertainty and never invokes a provider.
public actor ExistingMountCoordinator {
    private let journal: any ExistingMountJournaling
    private let executor: any ExistingMountExecuting
    private let authorization: any HelperMountAuthorizing
    private let clientRequirement: String
    private let providerBuilds: [ProviderBuildIdentity]
    private let capabilities: [ExistingMountCapability]
    private let currentAttachments: @Sendable () async throws -> [DiskIdentity]
    private let currentCatalog: (@Sendable () async throws -> CatalogSnapshot)?
    private let isCurrentUserSession: @Sendable (HelperPrincipal) async -> Bool
    private let bootSessionID: UUID?
    private let reconcileRecovered: (@Sendable (ExistingMountRecord) async throws -> Void)?
    private var records: [UUID: ExistingMountRecord] = [:]
    private var policies: [UInt32: SavedAutomaticMountPolicy] = [:]
    private var consumedAttachments: Set<DiskIdentity> = []
    private var baselineAttachments: Set<DiskIdentity> = []
    private var baselineReady = false
    private var baselineCaptureInProgress = false
    private var running: Task<Void, Never>?
    private var admitting = false
    private var healthy = false
    private var recoveredOperations: Set<UUID> = []

    public init(journal: any ExistingMountJournaling, executor: any ExistingMountExecuting,
                authorization: any HelperMountAuthorizing, clientRequirement: String,
                providerBuilds: [ProviderBuildIdentity], capabilities: [ExistingMountCapability] = [],
                currentAttachments: @escaping @Sendable () async throws -> [DiskIdentity],
                isCurrentUserSession: @escaping @Sendable (HelperPrincipal) async -> Bool,
                bootSessionID: UUID? = nil,
                reconcileRecovered: (@Sendable (ExistingMountRecord) async throws -> Void)? = nil,
                currentCatalog: (@Sendable () async throws -> CatalogSnapshot)? = nil) {
        self.journal = journal; self.executor = executor; self.authorization = authorization
        self.clientRequirement = clientRequirement; self.providerBuilds = providerBuilds
        self.capabilities = capabilities
        self.currentAttachments = currentAttachments; self.isCurrentUserSession = isCurrentUserSession
        self.currentCatalog = currentCatalog
        self.bootSessionID = bootSessionID; self.reconcileRecovered = reconcileRecovered
    }

    /// Controller reads may coexist with settled mounts, but never a lifecycle transition.
    public var permitsHealthInspection: Bool {
        healthy && !admitting && running == nil && !records.values.contains { $0.phase == .outcomeUnknown }
    }

    public var blocksAdmission: Bool {
        !healthy || admitting || running != nil || records.values.contains { $0.resourcesMayExist || $0.phase == .outcomeUnknown }
    }

    public func recover() async throws {
        guard !healthy, records.isEmpty, running == nil else { throw HelperFailure.operationBusy }
        for var record in try await journal.loadExistingMounts() {
            recoveredOperations.insert(record.operationID)
            consumedAttachments.insert(record.intent.target)
            if !record.phase.hasReleasedResources {
                record.phase = .outcomeUnknown
                record.sequence += 1
                // Even accepted work can have crossed an uncertain persistence boundary.
                record.resourcesMayExist = true
                try await journal.saveExistingMount(record)
            }
            records[record.operationID] = record
        }
        for policy in try await journal.loadAutomaticMountPolicies() {
            let rules = policy.driveRules ?? []
            guard policy.userID > 0, policies[policy.userID] == nil, rules.count <= DriveRulePolicy.maximumRules,
                  Set(rules.map { $0.rule.id }).count == rules.count,
                  Set(rules.map { $0.rule.selector }).count == rules.count else { throw HelperFailure.persistenceFailure }
            policies[policy.userID] = policy
        }
        healthy = true
        await refreshAutomaticBaseline()
    }

    /// Discovery can be incomplete during daemon startup. Read-only recovery stays available while
    /// automatic mounting remains disabled until a complete observation baselines every present attachment.
    public func refreshAutomaticBaseline() async {
        guard healthy, !baselineReady, !baselineCaptureInProgress, !admitting else { return }
        baselineCaptureInProgress = true
        defer { baselineCaptureInProgress = false }
        do {
            let baseline = Set(try await currentAttachments())
            if !baselineReady { baselineAttachments.formUnion(baseline); baselineReady = true }
        } catch { /* No automatic authority exists until a subsequent coherent snapshot succeeds. */ }
    }

    public func policyStatus(principal: HelperPrincipal) -> AutomaticMountPolicyStatus {
        let enabled = baselineReady && (policies[principal.userID].map {
            $0.enabled && $0.clientRequirement == clientRequirement && Set($0.providerBuilds) == Set(providerBuilds) &&
                $0.capabilities.map { Set($0) == Set(capabilities) } == true
        } ?? false)
        return .init(enabled: enabled, providerBuilds: providerBuilds, capabilities: capabilities)
    }

    public func configureAutomaticMounts(enabled: Bool, externalForm: Data?, principal: HelperPrincipal,
                                        validateSession: @Sendable () async throws -> Void) async throws -> AutomaticMountPolicyStatus {
        guard healthy, !admitting, principal.userID > 0, policies.count < 64 || policies[principal.userID] != nil else {
            throw HelperFailure.operationBusy
        }
        admitting = true
        defer { admitting = false }
        if enabled {
            guard !providerBuilds.isEmpty, let externalForm else { throw HelperFailure.authorizationDenied }
            try await authorization.authorizeAutomaticMountPolicy(externalForm: externalForm)
            guard await isCurrentUserSession(principal) else { throw HelperFailure.authorizationDenied }
        }
        let consentBaseline = enabled ? Set(try await currentAttachments()) : []
        try await validateSession()
        var policy = SavedAutomaticMountPolicy(userID: principal.userID, enabled: enabled,
            clientRequirement: clientRequirement, providerBuilds: providerBuilds)
        policy.capabilities = capabilities
        policy.driveRules = policies[principal.userID]?.driveRules
        do { try await journal.saveAutomaticMountPolicy(policy) }
        catch { healthy = false; throw HelperFailure.persistenceFailure }
        policies[principal.userID] = policy
        // Enabling never takes over an attachment already present at the moment of consent.
        if enabled { baselineAttachments.formUnion(consentBaseline); baselineReady = true }
        return policyStatus(principal: principal)
    }

    public func driveRulesStatus(principal: HelperPrincipal) -> DriveRulesStatus {
        let bindings = policies[principal.userID]?.driveRules ?? []
        return .init(rules: bindings.map(\.rule), inactiveRuleIDs: bindings.filter {
            $0.clientRequirement != clientRequirement || Set($0.capabilities) != Set(capabilities)
        }.map { $0.rule.id }, automaticMountingEnabled: policyStatus(principal: principal).enabled)
    }

    public func saveDriveRule(_ update: DriveRuleUpdate, externalForm: Data, principal: HelperPrincipal,
                              validateSession: @Sendable () async throws -> Void) async throws -> DriveRulesStatus {
        guard healthy, !admitting, running == nil, principal.userID > 0,
              policies.count < 64 || policies[principal.userID] != nil, let currentCatalog else {
            throw HelperFailure.operationBusy
        }
        admitting = true
        defer { admitting = false }
        try await authorization.authorizeAutomaticMountPolicy(externalForm: externalForm)
        guard await isCurrentUserSession(principal) else { throw HelperFailure.authorizationDenied }
        try await validateSession()
        let catalog = try await currentCatalog()
        guard let selector = DriveRulePolicy.selector(for: update.target, in: catalog),
              DriveRulePolicy.isUnique(selector, target: update.target, in: catalog),
              EligibilityPolicy.evaluateMount(target: update.target, access: .readOnly, in: catalog).isEligible,
              let disk = catalog.disk(id: update.target.attachmentID),
              capabilities.contains(where: { $0.filesystem == selector.filesystem }) else { throw HelperFailure.targetChanged }
        var bindings = policies[principal.userID]?.driveRules ?? []
        let previous = update.ruleID.flatMap { id in bindings.first { $0.rule.id == id } }
        guard update.ruleID == nil || previous != nil else { throw HelperFailure.operationNotFound }
        // Changed ancillary facts require explicit administrator review of the same remembered UUID.
        guard previous == nil || previous.map({ DriveRulePolicy.sharesIdentity($0.rule.selector, selector) }) == true,
              !bindings.contains(where: { DriveRulePolicy.sharesIdentity($0.rule.selector, selector) && $0.rule.id != update.ruleID }),
              bindings.count < DriveRulePolicy.maximumRules || previous != nil else { throw HelperFailure.limitExceeded }
        let rule = DriveRule(id: update.ruleID ?? UUID(), selector: selector,
            displayName: String(decoding: disk.displayName.utf8.prefix(256), as: UTF8.self), mountPreference: update.mountPreference,
            openFinderAfterMount: update.openFinderAfterMount, backupJobID: update.backupJobID)
        bindings.removeAll { $0.rule.id == rule.id }
        bindings.append(.init(rule: rule, clientRequirement: clientRequirement, capabilities: capabilities))
        try await validateSession()
        try await saveRules(bindings, principal: principal, baseline: Set(catalog.disks.map(\.identity)))
        return driveRulesStatus(principal: principal)
    }

    public func removeDriveRule(ruleID: UUID, externalForm: Data, principal: HelperPrincipal,
                                validateSession: @Sendable () async throws -> Void) async throws -> DriveRulesStatus {
        guard healthy, !admitting, running == nil, principal.userID > 0 else { throw HelperFailure.operationBusy }
        admitting = true
        defer { admitting = false }
        try await authorization.authorizeAutomaticMountPolicy(externalForm: externalForm)
        guard await isCurrentUserSession(principal) else { throw HelperFailure.authorizationDenied }
        var bindings = policies[principal.userID]?.driveRules ?? []
        guard bindings.contains(where: { $0.rule.id == ruleID }) else { throw HelperFailure.operationNotFound }
        bindings.removeAll { $0.rule.id == ruleID }
        let baseline = Set(try await currentAttachments())
        try await validateSession()
        try await saveRules(bindings, principal: principal, baseline: baseline)
        return driveRulesStatus(principal: principal)
    }

    private func saveRules(_ bindings: [SavedDriveRuleBinding], principal: HelperPrincipal,
                           baseline: Set<DiskIdentity>) async throws {
        var policy = policies[principal.userID] ?? SavedAutomaticMountPolicy(userID: principal.userID,
            enabled: false, clientRequirement: clientRequirement, providerBuilds: providerBuilds)
        policy.driveRules = bindings
        do { try await journal.saveAutomaticMountPolicy(policy) }
        catch { healthy = false; throw HelperFailure.persistenceFailure }
        policies[principal.userID] = policy
        baselineAttachments.formUnion(baseline)
    }

    private func automaticRule(for intent: ExistingVolumeMountIntent, principal: HelperPrincipal) async throws -> UUID? {
        let status = driveRulesStatus(principal: principal)
        guard !status.rules.isEmpty else { return nil }
        guard let currentCatalog else { throw HelperFailure.authorizationDenied }
        switch DriveRulePolicy.decision(for: intent.target, in: try await currentCatalog(), rules: status.rules,
            inactiveRuleIDs: Set(status.inactiveRuleIDs), capabilities: capabilities) {
        case .noRule: return nil
        case .blocked: throw HelperFailure.authorizationDenied
        case .mount(let selected, let rule):
            guard selected == intent else { throw HelperFailure.authorizationDenied }
            return rule.id
        }
    }

    public func begin(intent: ExistingVolumeMountIntent, authorization evidence: ExistingMountAuthorization,
                      requestID: UUID, principal: HelperPrincipal,
                      validateSession: @Sendable () async throws -> Void) async throws -> ExistingVolumeMountStatus {
        let digest = try StrictEnvelope.digest(intent)
        if let previous = records.values.first(where: { $0.requestID == requestID && $0.principal == principal }) {
            guard previous.canonicalDigest == digest else { throw HelperFailure.requestIDConflict }
            return previous.status
        }
        guard healthy else { throw HelperFailure.persistenceFailure }
        guard !admitting, running == nil,
              !records.values.contains(where: { $0.phase == .outcomeUnknown || ($0.resourcesMayExist && $0.phase != .mounted) }) else {
            throw HelperFailure.operationBusy
        }
        guard intent.hasSupportedShape, capabilities.contains(where: {
            $0.filesystem == intent.filesystem && $0.access == intent.access && providerBuilds.contains($0.providerBuild)
        }) else { throw HelperFailure.providerUnqualified }
        guard principal.userID > 0, records.count < 4096 else { throw HelperFailure.limitExceeded }
        admitting = true
        defer { admitting = false }
        var driveRuleID: UUID?
        switch evidence {
        case .interactive(let form): try await authorization.authorizeMount(externalForm: form)
        case .automatic:
            guard policyStatus(principal: principal).enabled,
                  !baselineAttachments.contains(intent.target), !consumedAttachments.contains(intent.target),
                  await isCurrentUserSession(principal) else {
                throw HelperFailure.authorizationDenied
            }
            driveRuleID = try await automaticRule(for: intent, principal: principal)
        }
        try await validateSession()
        guard try await currentAttachments().contains(intent.target) else { throw HelperFailure.targetChanged }
        try await validateSession()
        var record = ExistingMountRecord(operationID: UUID(), requestID: requestID, principal: principal,
                                         intent: intent, canonicalDigest: digest, admittedAt: Date())
        record.bootSessionID = bootSessionID
        record.driveRuleID = driveRuleID
        record.providerBuild = capabilities.first { $0.filesystem == intent.filesystem && $0.access == intent.access }?.providerBuild
        try await persist(record)
        consumedAttachments.insert(intent.target)
        running = Task { await self.run(record.operationID, authorization: evidence) }
        return record.status
    }

    public func status(operationID: UUID, principal: HelperPrincipal) throws -> ExistingVolumeMountStatus {
        try ownedRecord(operationID, principal: principal, allowHistoricalRead: true).status
    }

    public func lookup(requestID: UUID, digest: String, principal: HelperPrincipal) throws -> ExistingMountLookup {
        guard let record = records.values.first(where: {
            $0.requestID == requestID && ($0.principal == principal || permitsHistoricalRead($0, principal: principal))
        }) else { return .unknown }
        guard record.canonicalDigest == digest else { throw HelperFailure.requestIDConflict }
        return .journaled(record.status)
    }

    public func operations(principal: HelperPrincipal) -> [ExistingVolumeMountStatus] {
        records.values.filter {
            ($0.principal == principal || permitsHistoricalRead($0, principal: principal)) && ($0.resourcesMayExist || $0.phase == .outcomeUnknown)
        }
            .sorted { $0.admittedAt < $1.admittedAt }.prefix(64).map(\.status)
    }

    public func waitForCompletion() async { await running?.value }

    public func finish(operationID: UUID, ejectWhole: Bool, principal: HelperPrincipal) async throws -> ExistingVolumeMountStatus {
        let record = try ownedRecord(operationID, principal: principal)
        if record.phase == .ejected || (!ejectWhole && record.phase == .unmounted) { return record.status }
        guard healthy, running == nil, !admitting,
              record.resourcesMayExist || (ejectWhole && record.phase == .unmounted) else { throw HelperFailure.operationBusy }
        admitting = true
        defer { admitting = false }
        try await transition(operationID, phase: ejectWhole ? .ejecting : .unmounting, resources: true)
        running = Task {
            defer { running = nil }
            do {
                try await executor.finish(operationID: operationID, ejectWhole: ejectWhole)
                guard !(await executor.hasRetainedResources(operationID: operationID)) else { throw HelperFailure.outcomeUnknown }
                try await transition(operationID, phase: ejectWhole ? .ejected : .unmounted, released: true)
            } catch { try? await transition(operationID, phase: .outcomeUnknown, failure: safeFailure(error)) }
        }
        return try ownedRecord(operationID, principal: principal).status
    }

    public func reconcile(operationID: UUID, principal: HelperPrincipal) async throws -> ExistingVolumeMountStatus {
        let record = try ownedRecord(operationID, principal: principal, allowHistoricalRead: true)
        if record.phase == .externallyRemoved { return record.status }
        guard healthy, running == nil, !admitting, record.resourcesMayExist else { throw HelperFailure.operationBusy }
        admitting = true
        defer { admitting = false }
        running = Task {
            defer { running = nil }
            do {
                if recoveredOperations.contains(operationID) {
                    guard let reconcileRecovered, let oldBoot = record.bootSessionID,
                          let bootSessionID, oldBoot != bootSessionID else { throw HelperFailure.outcomeUnknown }
                    try await reconcileRecovered(record)
                } else {
                    try await executor.reconcileExternalRemoval(operationID: operationID)
                }
                guard !(await executor.hasRetainedResources(operationID: operationID)) else { throw HelperFailure.outcomeUnknown }
                try await transition(operationID, phase: .externallyRemoved, released: true)
            } catch { try? await transition(operationID, phase: .outcomeUnknown, failure: safeFailure(error)) }
        }
        return record.status
    }

    private func run(_ operationID: UUID, authorization evidence: ExistingMountAuthorization) async {
        defer { running = nil }
        guard let record = records[operationID] else { return }
        do {
            try await transition(operationID, phase: .preparing, resources: true)
            try await executor.prepare(record.intent, operationID: operationID, userID: record.principal.userID)
            switch evidence {
            case .interactive(let form): try await authorization.authorizeMount(externalForm: form)
            case .automatic:
                guard policyStatus(principal: record.principal).enabled,
                      await isCurrentUserSession(record.principal) else { throw HelperFailure.authorizationDenied }
                guard try await automaticRule(for: record.intent, principal: record.principal) == record.driveRuleID else {
                    throw HelperFailure.authorizationDenied
                }
            }
            // An RW worker may mutate during mount. Persist before its process can exist.
            try await transition(operationID, phase: .mounting, mutation: record.intent.access == .readWrite)
            let mount = try await executor.mount(operationID: operationID)
            guard mount.disk == record.intent.target, mount.accessMode == record.intent.access,
                  mount.ownerUserID == record.principal.userID else { throw HelperFailure.outcomeUnknown }
            try await transition(operationID, phase: .mounted, mount: mount)
        } catch {
            do { try await executor.releaseFailedPreparation(operationID: operationID) } catch {}
            let retained = await executor.hasRetainedResources(operationID: operationID)
            let mutationExcluded = error is ExistingMountExecutionFailure && !retained
            let mutated = records[operationID]?.mutationMayHaveBegun == true && !mutationExcluded
            try? await transition(operationID, phase: retained || mutated ? .outcomeUnknown : .failedBeforeMount,
                                  released: !retained, mutationExcluded: mutationExcluded, failure: safeFailure(error))
        }
    }

    private func ownedRecord(_ id: UUID, principal: HelperPrincipal, allowHistoricalRead: Bool = false) throws -> ExistingMountRecord {
        guard let record = records[id], record.principal == principal ||
                (allowHistoricalRead && permitsHistoricalRead(record, principal: principal)) else { throw HelperFailure.operationNotFound }
        return record
    }

    /// Same-user recovery after a reboot is read-only; it never transfers control of a live worker.
    private func permitsHistoricalRead(_ record: ExistingMountRecord, principal: HelperPrincipal) -> Bool {
        guard recoveredOperations.contains(record.operationID), record.principal.userID == principal.userID,
              let oldBoot = record.bootSessionID, let bootSessionID else { return false }
        return oldBoot != bootSessionID
    }

    private func transition(_ id: UUID, phase: ExistingVolumeMountPhase, resources: Bool = false,
                            mutation: Bool = false, released: Bool = false, mutationExcluded: Bool = false, mount: MountIdentity? = nil,
                            failure: HelperFailure? = nil) async throws {
        guard var record = records[id] else { throw HelperFailure.operationNotFound }
        record.phase = phase; record.sequence += 1; record.failure = failure
        if resources { record.resourcesMayExist = true }
        if mutation { record.mutationMayHaveBegun = true }
        if mutationExcluded { record.mutationMayHaveBegun = false }
        if let mount { record.mount = mount }
        if released { record.resourcesMayExist = false; record.mount = nil }
        try await persist(record)
    }

    private func persist(_ record: ExistingMountRecord) async throws {
        guard healthy else { throw HelperFailure.persistenceFailure }
        do { try await journal.saveExistingMount(record) }
        catch { healthy = false; throw HelperFailure.persistenceFailure }
        records[record.operationID] = record
    }

    private func safeFailure(_ error: any Error) -> HelperFailure {
        if error is ExistingMountExecutionFailure { return .providerUnqualified }
        return (error as? HelperFailure) ?? .serviceUnavailable
    }
}
