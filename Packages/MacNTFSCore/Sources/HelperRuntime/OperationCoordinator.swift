import Foundation
import DiskDomain
import DriveHealth
import BitLockerAccess
import OperationContracts

/// OS boundary for independent helper planning and final target/provider revalidation.
public protocol HelperPlanning: Sendable {
    func catalog() async throws -> CatalogSnapshot
    func prepare(_ draft: FormatDraft, requestID: UUID, sessionID: UUID, helperEpoch: UUID, now: Date) async throws -> PreparedOperation
    func revalidate(_ plan: PreparedOperation) async throws
}

/// Scoped rights are evaluated separately from authenticated code identity.
public protocol HelperAuthorizing: Sendable {
    func authorizeFormat(externalForm: Data) async throws
}

/// The runtime owns execution beyond a connection. A provider must revalidate identity at actual use.
/// Implementations retain their own admitted media handles and expose any surviving worker lifetime.
public protocol HelperExecuting: Sendable {
    func prepare(_ plan: PreparedOperation) async throws
    func mutate(_ plan: PreparedOperation) async throws
    func verify(_ plan: PreparedOperation) async throws
    func release(_ plan: PreparedOperation) async throws
    func hasRetainedResources() async -> Bool
}
public extension HelperExecuting { func hasRetainedResources() async -> Bool { false } }
public protocol HelperFreshMountExecuting: HelperExecuting {
    func mountFresh(_ plan: PreparedOperation, userID: UInt32) async throws -> MountIdentity
    func unmountFresh(_ plan: PreparedOperation) async throws
}

/// Releases only positively reconciled dead ownership; never unmounts, ejects or signals a worker.
public protocol HelperExternalRemovalReconciling: HelperExecuting {
    func reconcileExternalRemoval(_ plan: PreparedOperation) async throws
}

private struct Session: Sendable {
    let id: UUID
    let principal: HelperPrincipal
}

private struct RequestBudget: Sendable {
    var windowStart: Date
    var requests: Int
    var outstanding: Int
}

private struct PendingPlan: Sendable {
    let plan: PreparedOperation
    let principal: HelperPrincipal
    let sessionID: UUID
}

private struct CommitIdentity: Codable { let planID: UUID; let digest: String }
private struct CommitAttemptKey: Hashable { let principal: HelperPrincipal; let requestID: UUID }
private struct CommitAttempt {
    let canonicalDigest: String
    var result: HelperCommitLookup
}

/// Serializes admissions and the durable mutation boundary; blocking work belongs to injected services.
public actor OperationCoordinator {
    public let helperEpoch: UUID
    private let journal: any OperationJournaling
    private let planner: any HelperPlanning
    private let authorization: any HelperAuthorizing
    private let executor: any HelperExecuting
    private let existingMounts: ExistingMountCoordinator?
    private let bitLocker: BitLockerCoordinator?
    private let bootFlash: BootFlashCoordinator?
    private var bootFlashBlocksAdmission = false
    private var bitLockerBlocksAdmission = false
    private let inspectDriveHealth: (@Sendable (DiskIdentity) async throws -> DriveHealthReport)?
    private var existingMountBlocksAdmission = false
    private var existingAdmissionGeneration: UInt64 = 0
    private let mutationAvailable: Bool
    private let qualifyOwnedImage: (@Sendable (UInt32) async throws -> Data)?
    private let reconcileOwnedImage: (@Sendable () async throws -> Data)?
    private let prepareMaintenance: (@Sendable () async throws -> Void)?
    private var qualificationJobs: [UUID: (principal: HelperPrincipal, requestID: UUID, status: OwnedImageQualificationStatus)] = [:]
    private var qualificationTask: Task<Void, Never>?
    private var qualificationWorkerUncertain = false
    private var uncertainQualificationJob: UUID?
    private var sessions: [UUID: Session] = [:]
    private var principalBudgets: [HelperPrincipal: RequestBudget] = [:]
    private var connections: [UUID: HelperPrincipal] = [:]
    private var plans: [UUID: PendingPlan] = [:]
    private var consumedPlans: Set<UUID> = []
    private var commitAttempts: [CommitAttemptKey: CommitAttempt] = [:]
    private var records: [UUID: JournalRecord] = [:]
    private var stagedRecords: [UUID: JournalRecord] = [:]
    private var journalWrites: [UUID: (id: UUID, task: Task<Void, any Error>)] = [:]
    private var persistenceFailures: Set<UUID> = []
    private var mutationReservations: Set<UUID> = []
    private var running: [UUID: Task<Void, Never>] = [:]
    private var activeOperation: UUID?
    private var retainedOperations: Set<UUID> = []
    private var admissionInProgress = false
    private var cancellationRequests: Set<UUID> = []
    private var healthy = false
    private var maintenance = false

    public init(journal: any OperationJournaling, planner: any HelperPlanning, authorization: any HelperAuthorizing,
                executor: any HelperExecuting, helperEpoch: UUID = UUID(),
                qualifyOwnedImage: (@Sendable (UInt32) async throws -> Data)? = nil,
                reconcileOwnedImage: (@Sendable () async throws -> Data)? = nil,
                prepareMaintenance: (@Sendable () async throws -> Void)? = nil, mutationAvailable: Bool = false,
                existingMounts: ExistingMountCoordinator? = nil,
                inspectDriveHealth: (@Sendable (DiskIdentity) async throws -> DriveHealthReport)? = nil,
                bitLocker: BitLockerCoordinator? = nil, bootFlash: BootFlashCoordinator? = nil) {
        self.helperEpoch = helperEpoch
        self.journal = journal; self.planner = planner; self.authorization = authorization; self.executor = executor
        self.qualifyOwnedImage = qualifyOwnedImage
        self.reconcileOwnedImage = reconcileOwnedImage
        self.prepareMaintenance = prepareMaintenance
        self.mutationAvailable = mutationAvailable
        self.existingMounts = existingMounts
        self.bitLocker = bitLocker
        self.bootFlash = bootFlash
        bootFlashBlocksAdmission = bootFlash != nil
        bitLockerBlocksAdmission = bitLocker != nil
        self.inspectDriveHealth = inspectDriveHealth
        existingMountBlocksAdmission = existingMounts != nil
    }

    /// Recovery records uncertain operations and never calls the executor or reuses old plans.
    public func recover() async throws {
        guard !healthy, sessions.isEmpty, running.isEmpty else { throw HelperFailure.operationBusy }
        let persisted = try await journal.load()
        if let existingMounts {
            try await existingMounts.recover()
            existingMountBlocksAdmission = await existingMounts.blocksAdmission
        }
        if let bitLocker {
            try await bitLocker.recover()
            bitLockerBlocksAdmission = await bitLocker.blocksAdmission
        }
        if let bootFlash {
            try await bootFlash.recover()
            bootFlashBlocksAdmission = await bootFlash.blocksAdmission
        }
        for var record in persisted {
            if record.workerMayExist == true { retainedOperations.insert(record.operationID) }
            if !record.phase.isTerminal || record.phase == .mountedWritable {
                // Conservative even for accepted: no execution is replayed across restart.
                record.transition(to: .outcomeUnknown, at: Date())
                try await journal.save(record)
            }
            records[record.operationID] = record
        }
        healthy = true
    }

    public func opened(connectionID: UUID, principal: HelperPrincipal) throws {
        guard healthy, principal.userID != 0, connections[connectionID] == nil,
              connections.count < TransportLimits.connections else { throw HelperFailure.unauthorizedSession }
        connections[connectionID] = principal
    }

    public func disconnected(connectionID: UUID) {
        connections.removeValue(forKey: connectionID)
        guard let session = sessions.removeValue(forKey: connectionID) else { return }
        plans = plans.filter { $0.value.sessionID != session.id }
        if let bootFlash { Task { await bootFlash.disconnected(sessionID: session.id) } }
        // Accepted operations deliberately retain their task and provider lifetime.
    }

    /// New connections carry kernel-observed principal values captured by the XPC listener.
    public func handle(_ request: HelperRequest, connectionID: UUID, principal: HelperPrincipal,
                       now: Date = Date(), credential: BitLockerCredential? = nil, bootSource: BootFlashSource? = nil) async -> HelperResponse {
        do {
            guard healthy else { throw HelperFailure.persistenceFailure }
            if case .prepareBootFlash = request.body {
                guard bootSource != nil else { throw HelperFailure.malformedRequest }
            } else if bootSource != nil { throw HelperFailure.malformedRequest }
            if case .unlockBitLocker = request.body {
                guard credential != nil else { throw HelperFailure.malformedRequest }
            } else if credential != nil { throw HelperFailure.malformedRequest }
            guard connections[connectionID] == principal else { throw HelperFailure.unauthorizedSession }
            try beginRequest(principal: principal, now: now)
            defer { principalBudgets[principal]?.outstanding -= 1 }
            guard request.version == HelperProtocolIdentity.version else { throw HelperFailure.incompatibleProtocol }
            if case let .handshake(versions) = request.body {
                guard request.sessionID == nil, versions.contains(HelperProtocolIdentity.version), versions.count <= 4 else {
                    throw HelperFailure.incompatibleProtocol
                }
                guard principal.userID != 0 else { throw HelperFailure.unauthorizedSession }
                guard sessions[connectionID] != nil || sessions.count < TransportLimits.connections else { throw HelperFailure.limitExceeded }
                if let existing = sessions[connectionID] {
                    guard existing.principal == principal else { throw HelperFailure.unauthorizedSession }
                    return .init(requestID: request.requestID, body: .handshake(.init(version: HelperProtocolIdentity.version,
                        sessionID: existing.id, helperEpoch: helperEpoch, mutationAvailable: mutationAvailable)))
                }
                let session = Session(id: UUID(), principal: principal)
                sessions[connectionID] = session
                return .init(requestID: request.requestID, body: .handshake(.init(version: HelperProtocolIdentity.version,
                    sessionID: session.id, helperEpoch: helperEpoch, mutationAvailable: mutationAvailable)))
            }
            guard let session = sessions[connectionID], session.principal == principal, session.id == request.sessionID else {
                throw HelperFailure.unauthorizedSession
            }
            if let existingMounts {
                let generation = existingAdmissionGeneration
                let blocked = await existingMounts.blocksAdmission
                // An actor reply can arrive after a newer mount reservation. It cannot clear that reservation.
                if generation == existingAdmissionGeneration, !admissionInProgress { existingMountBlocksAdmission = blocked }
            }
            if let bitLocker {
                let generation = existingAdmissionGeneration
                let blocked = await bitLocker.blocksAdmission
                if generation == existingAdmissionGeneration, !admissionInProgress { bitLockerBlocksAdmission = blocked }
            }
            if let bootFlash {
                let generation = existingAdmissionGeneration
                let blocked = await bootFlash.blocksAdmission
                if generation == existingAdmissionGeneration, !admissionInProgress { bootFlashBlocksAdmission = blocked }
            }
            try requireCurrentSession(connectionID, sessionID: session.id)
            if bootFlashBlocksAdmission && !Self.permittedDuringBootFlash(request.body) { throw HelperFailure.operationBusy }
            let body: HelperResponseBody
            switch request.body {
            case .handshake: throw HelperFailure.incompatibleProtocol
            case .catalog: body = .catalog(try await planner.catalog())
            case .bootFlashAvailability:
                body = .bootFlashAvailability(await bootFlash?.availability() ?? .init(available: false, supportedKinds: []))
            case let .prepareBootFlash(target, image):
                guard let bootFlash, let bootSource else { throw HelperFailure.providerUnqualified }
                guard !maintenance else { throw HelperFailure.maintenanceMode }
                guard canQuiesce else { throw HelperFailure.operationBusy }
                admissionInProgress = true
                existingAdmissionGeneration &+= 1
                defer { admissionInProgress = false; existingAdmissionGeneration &+= 1 }
                body = .bootFlashPrepared(try await bootFlash.prepare(target: target, image: image, source: bootSource,
                    requestID: request.requestID, principal: principal, sessionID: session.id, helperEpoch: helperEpoch,
                    validateSession: { try await self.requireCurrentSession(connectionID, sessionID: session.id) }))
            case let .discardBootFlash(planID):
                guard let bootFlash else { throw HelperFailure.providerUnqualified }
                try await bootFlash.discard(planID: planID, principal: principal, sessionID: session.id)
                body = .bootFlashDiscarded
            case let .commitBootFlash(planID, digest, form):
                guard let bootFlash else { throw HelperFailure.providerUnqualified }
                guard !maintenance else { throw HelperFailure.maintenanceMode }
                guard canQuiesce else { throw HelperFailure.operationBusy }
                admissionInProgress = true
                existingAdmissionGeneration &+= 1
                bootFlashBlocksAdmission = true
                defer { admissionInProgress = false; existingAdmissionGeneration &+= 1 }
                do {
                    body = .bootFlashStatus(try await bootFlash.commit(planID: planID, digest: digest,
                        requestID: request.requestID, principal: principal, sessionID: session.id, authorization: form,
                        validateSession: { try await self.requireCurrentSession(connectionID, sessionID: session.id) }))
                    bootFlashBlocksAdmission = await bootFlash.blocksAdmission
                } catch {
                    bootFlashBlocksAdmission = await bootFlash.blocksAdmission
                    throw error
                }
            case let .lookupBootFlash(requestID, planID, digest):
                guard let bootFlash else { throw HelperFailure.providerUnqualified }
                body = .bootFlashLookup(try await bootFlash.lookup(requestID: requestID, planID: planID, digest: digest, principal: principal))
            case let .bootFlashStatus(operationID):
                guard let bootFlash else { throw HelperFailure.providerUnqualified }
                body = .bootFlashStatus(try await bootFlash.status(operationID: operationID, principal: principal))
            case .bootFlashOperations:
                guard let bootFlash else { throw HelperFailure.providerUnqualified }
                body = .bootFlashOperations(await bootFlash.operations(principal: principal))
            case let .reconcileBootFlash(operationID):
                guard let bootFlash else { throw HelperFailure.providerUnqualified }
                guard !admissionInProgress, activeOperation == nil, retainedOperations.isEmpty,
                      !existingMountBlocksAdmission, !bitLockerBlocksAdmission,
                      qualificationTask == nil, !qualificationWorkerUncertain else { throw HelperFailure.operationBusy }
                admissionInProgress = true
                existingAdmissionGeneration &+= 1
                defer { admissionInProgress = false; existingAdmissionGeneration &+= 1 }
                body = .bootFlashStatus(try await bootFlash.reconcile(operationID: operationID, principal: principal))
                bootFlashBlocksAdmission = await bootFlash.blocksAdmission
            case let .cancelBootFlash(operationID):
                guard let bootFlash else { throw HelperFailure.providerUnqualified }
                body = .bootFlashStatus(try await bootFlash.cancel(operationID: operationID, principal: principal))
            case let .driveHealth(target):
                guard !maintenance else { throw HelperFailure.maintenanceMode }
                guard activeOperation == nil, retainedOperations.isEmpty, !admissionInProgress,
                      qualificationTask == nil, !qualificationWorkerUncertain else { throw HelperFailure.operationBusy }
                guard target.helperEpoch == helperEpoch else { throw HelperFailure.targetChanged }
                admissionInProgress = true
                defer { admissionInProgress = false }
                if let existingMounts, !(await existingMounts.permitsHealthInspection) {
                    throw HelperFailure.operationBusy
                }
                if let bitLocker, !(await bitLocker.permitsHealthInspection) {
                    throw HelperFailure.operationBusy
                }
                try requireCurrentSession(connectionID, sessionID: session.id)
                if let inspectDriveHealth {
                    let report = try await inspectDriveHealth(target)
                    try requireCurrentSession(connectionID, sessionID: session.id)
                    guard report.target == target else { throw HelperFailure.targetChanged }
                    try report.validate()
                    body = .driveHealth(report)
                } else {
                    _ = try DriveHealthPolicy.admit(target, in: await planner.catalog())
                    body = .driveHealth(try .init(target: target, providerVersion: "unavailable",
                        outcome: .unavailable, warnings: [.providerUnavailable]))
                }
            case .bitLockerAvailability:
                body = .bitLockerAvailability(await bitLocker?.availability() ?? .unavailable(.providerNotInstalled))
            case let .unlockBitLocker(target, form):
                guard let bitLocker else { throw BitLockerAccessError.unavailable }
                guard !maintenance else { throw HelperFailure.maintenanceMode }
                guard canQuiesce else { throw BitLockerAccessError.busy }
                guard target.helperEpoch == helperEpoch, let credential else { throw BitLockerAccessError.attachmentChanged }
                admissionInProgress = true
                existingAdmissionGeneration &+= 1
                bitLockerBlocksAdmission = true
                defer { admissionInProgress = false; existingAdmissionGeneration &+= 1 }
                do {
                    let status = try await bitLocker.begin(target: target, credential: credential, authorization: form,
                        requestID: request.requestID, principal: principal,
                        validateSession: { try await self.requireCurrentSession(connectionID, sessionID: session.id) })
                    bitLockerBlocksAdmission = await bitLocker.blocksAdmission
                    existingAdmissionGeneration &+= 1
                    body = .bitLockerStatus(status)
                } catch {
                    bitLockerBlocksAdmission = await bitLocker.blocksAdmission
                    existingAdmissionGeneration &+= 1
                    throw error
                }
            case let .bitLockerStatus(requestID):
                guard let bitLocker else { throw BitLockerAccessError.unavailable }
                let generation = existingAdmissionGeneration
                body = .bitLockerStatus(try await bitLocker.status(requestID: requestID, principal: principal))
                let blocked = await bitLocker.blocksAdmission
                if generation == existingAdmissionGeneration, !admissionInProgress { bitLockerBlocksAdmission = blocked }
            case .bitLockerOperations:
                guard let bitLocker else { throw BitLockerAccessError.unavailable }
                body = .bitLockerOperations(await bitLocker.listStatuses(principal: principal))
            case let .unmountBitLocker(operationID, ejectWhole):
                guard let bitLocker else { throw BitLockerAccessError.unavailable }
                guard !admissionInProgress, activeOperation == nil, retainedOperations.isEmpty,
                      !existingMountBlocksAdmission, qualificationTask == nil,
                      !qualificationWorkerUncertain else { throw BitLockerAccessError.busy }
                admissionInProgress = true
                existingAdmissionGeneration &+= 1
                defer { admissionInProgress = false; existingAdmissionGeneration &+= 1 }
                body = .bitLockerStatus(try await bitLocker.finish(operationID: operationID, ejectWhole: ejectWhole, principal: principal))
                bitLockerBlocksAdmission = await bitLocker.blocksAdmission
                existingAdmissionGeneration &+= 1
            case let .checkFormatAuthorization(form):
                try await authorization.authorizeFormat(externalForm: form)
                try requireCurrentSession(connectionID, sessionID: session.id)
                body = .authorizationVerified
            case let .beginOwnedImageQualification(form):
                body = .ownedImageQualification(try await beginQualification(form: form, requestID: request.requestID,
                    connectionID: connectionID, session: session))
            case let .ownedImageQualificationStatus(jobID):
                guard let job = qualificationJobs[jobID], job.principal == principal else { throw HelperFailure.operationNotFound }
                body = .ownedImageQualification(job.status)
            case let .reconcileOwnedImageQualification(jobID):
                body = .ownedImageQualification(try beginQualificationReconciliation(jobID, principal: principal))
            case let .mountFreshlyFormatted(operationID, form):
                body = .status(try await beginFreshMount(operationID, form: form, connectionID: connectionID, session: session))
            case let .unmountFreshlyFormatted(operationID):
                body = .status(try await beginFreshUnmount(operationID, principal: principal))
            case let .reconcileFreshlyFormatted(operationID):
                body = .status(try await beginExternalRemovalReconciliation(operationID, principal: principal))
            case let .mountExisting(intent, evidence):
                guard let existingMounts else { throw HelperFailure.providerUnqualified }
                guard !maintenance else { throw HelperFailure.maintenanceMode }
                guard activeOperation == nil, retainedOperations.isEmpty, !admissionInProgress, !bitLockerBlocksAdmission,
                      qualificationTask == nil, !qualificationWorkerUncertain else { throw HelperFailure.operationBusy }
                guard intent.target.helperEpoch == helperEpoch else { throw HelperFailure.targetChanged }
                admissionInProgress = true
                existingAdmissionGeneration &+= 1
                existingMountBlocksAdmission = true
                defer { admissionInProgress = false; existingAdmissionGeneration &+= 1 }
                do {
                    let status = try await existingMounts.begin(intent: intent, authorization: evidence,
                        requestID: request.requestID, principal: principal,
                        validateSession: { try await self.requireCurrentSession(connectionID, sessionID: session.id) })
                    existingMountBlocksAdmission = await existingMounts.blocksAdmission
                    existingAdmissionGeneration &+= 1
                    body = .existingMount(status)
                } catch {
                    existingMountBlocksAdmission = await existingMounts.blocksAdmission
                    existingAdmissionGeneration &+= 1
                    throw error
                }
            case let .existingMountStatus(operationID):
                guard let existingMounts else { throw HelperFailure.providerUnqualified }
                body = .existingMount(try await existingMounts.status(operationID: operationID, principal: principal))
            case let .lookupExistingMount(requestID, digest):
                guard let existingMounts else { throw HelperFailure.providerUnqualified }
                body = .existingMountLookup(try await existingMounts.lookup(requestID: requestID, digest: digest, principal: principal))
            case .existingMountOperations:
                guard let existingMounts else { throw HelperFailure.providerUnqualified }
                body = .existingMounts(await existingMounts.operations(principal: principal))
            case let .finishExistingMount(operationID, ejectWhole):
                guard let existingMounts else { throw HelperFailure.providerUnqualified }
                guard activeOperation == nil, retainedOperations.isEmpty, !admissionInProgress, !bitLockerBlocksAdmission,
                      qualificationTask == nil, !qualificationWorkerUncertain else { throw HelperFailure.operationBusy }
                admissionInProgress = true
                existingAdmissionGeneration &+= 1
                defer { admissionInProgress = false; existingAdmissionGeneration &+= 1 }
                body = .existingMount(try await existingMounts.finish(operationID: operationID, ejectWhole: ejectWhole,
                                                                     principal: principal))
                existingMountBlocksAdmission = await existingMounts.blocksAdmission
                existingAdmissionGeneration &+= 1
            case let .reconcileExistingMount(operationID):
                guard let existingMounts else { throw HelperFailure.providerUnqualified }
                guard activeOperation == nil, retainedOperations.isEmpty, !admissionInProgress, !bitLockerBlocksAdmission,
                      qualificationTask == nil, !qualificationWorkerUncertain else { throw HelperFailure.operationBusy }
                admissionInProgress = true
                existingAdmissionGeneration &+= 1
                defer { admissionInProgress = false; existingAdmissionGeneration &+= 1 }
                body = .existingMount(try await existingMounts.reconcile(operationID: operationID, principal: principal))
                existingMountBlocksAdmission = await existingMounts.blocksAdmission
                existingAdmissionGeneration &+= 1
            case let .configureAutomaticMounts(enabled, form):
                guard let existingMounts else { throw HelperFailure.providerUnqualified }
                guard !maintenance else { throw HelperFailure.maintenanceMode }
                guard !admissionInProgress else { throw HelperFailure.operationBusy }
                admissionInProgress = true
                existingAdmissionGeneration &+= 1
                defer { admissionInProgress = false; existingAdmissionGeneration &+= 1 }
                body = .automaticMountPolicy(try await existingMounts.configureAutomaticMounts(enabled: enabled,
                    externalForm: form, principal: principal,
                    validateSession: { try await self.requireCurrentSession(connectionID, sessionID: session.id) }))
                existingMountBlocksAdmission = await existingMounts.blocksAdmission
                existingAdmissionGeneration &+= 1
            case .automaticMountPolicyStatus:
                guard let existingMounts else { throw HelperFailure.providerUnqualified }
                await existingMounts.refreshAutomaticBaseline()
                body = .automaticMountPolicy(await existingMounts.policyStatus(principal: principal))
            case .driveRulesStatus:
                guard let existingMounts else { throw HelperFailure.providerUnqualified }
                body = .driveRules(await existingMounts.driveRulesStatus(principal: principal))
            case let .saveDriveRule(update, form):
                guard let existingMounts else { throw HelperFailure.providerUnqualified }
                guard !maintenance else { throw HelperFailure.maintenanceMode }
                guard !admissionInProgress else { throw HelperFailure.operationBusy }
                admissionInProgress = true
                existingAdmissionGeneration &+= 1
                defer { admissionInProgress = false; existingAdmissionGeneration &+= 1 }
                body = .driveRules(try await existingMounts.saveDriveRule(update, externalForm: form,
                    principal: principal,
                    validateSession: { try await self.requireCurrentSession(connectionID, sessionID: session.id) }))
            case let .removeDriveRule(ruleID, form):
                guard let existingMounts else { throw HelperFailure.providerUnqualified }
                guard !maintenance else { throw HelperFailure.maintenanceMode }
                guard !admissionInProgress else { throw HelperFailure.operationBusy }
                admissionInProgress = true
                existingAdmissionGeneration &+= 1
                defer { admissionInProgress = false; existingAdmissionGeneration &+= 1 }
                body = .driveRules(try await existingMounts.removeDriveRule(ruleID: ruleID, externalForm: form,
                    principal: principal,
                    validateSession: { try await self.requireCurrentSession(connectionID, sessionID: session.id) }))
            case .beginMaintenance:
                guard canQuiesce else { throw HelperFailure.operationBusy }
                maintenance = true
                plans.removeAll()
                try await prepareMaintenance?()
                body = .maintenanceReady
            case let .prepareFormat(draft):
                guard !maintenance else { throw HelperFailure.maintenanceMode }
                plans = plans.filter { $0.value.plan.expiresAt > now }
                guard plans.count < TransportLimits.pendingPlans else { throw HelperFailure.limitExceeded }
                let proposed = try await planner.prepare(draft, requestID: request.requestID, sessionID: session.id,
                                                     helperEpoch: helperEpoch, now: now)
                let plan = proposed.withDigest(try PlanFingerprint.digest(proposed))
                try requireCurrentSession(connectionID, sessionID: session.id)
                guard !maintenance else { throw HelperFailure.maintenanceMode }
                guard plan.clientSessionID == session.id, plan.helperEpoch == helperEpoch,
                      plan.requestID == request.requestID, plan.expiresAt > now,
                      plan.expiresAt.timeIntervalSince(now) <= 300, plans.count < TransportLimits.pendingPlans else {
                    throw HelperFailure.planMismatch
                }
                plans[plan.id] = PendingPlan(plan: plan, principal: principal, sessionID: session.id)
                body = .prepared(plan)
            case let .commit(planID, digest, externalForm):
                body = .status(try await commit(planID: planID, digest: digest, externalForm: externalForm,
                    requestID: request.requestID, connectionID: connectionID, session: session, now: now))
            case let .lookupCommit(requestID, planID, digest):
                body = .commitLookup(try lookupCommit(requestID: requestID, planID: planID,
                                                     digest: digest, principal: principal))
            case let .status(operationID, afterSequence):
                body = .status(try ownedRecord(operationID, principal: principal).status(after: afterSequence))
            case let .cancel(operationID): body = .status(try await cancel(operationID, principal: principal))
            case .mount, .unmount, .eject: throw HelperFailure.providerUnqualified
            }
            return .init(requestID: request.requestID, body: body)
        } catch let error as BitLockerAccessError { return .init(requestID: request.requestID, body: .bitLockerFailure(error)) }
        catch let error as HelperFailure { return .init(requestID: request.requestID, body: .failure(error)) }
        catch { return .init(requestID: request.requestID, body: .failure(.serviceUnavailable)) }
    }

    /// Removal is denied while admitted work still needs the daemon.
    private static func permittedDuringBootFlash(_ request: HelperRequestBody) -> Bool {
        switch request {
        case .handshake, .catalog, .checkFormatAuthorization, .bootFlashAvailability, .discardBootFlash,
             .lookupBootFlash, .bootFlashStatus, .bootFlashOperations, .cancelBootFlash, .reconcileBootFlash,
             .bitLockerAvailability, .bitLockerStatus, .bitLockerOperations,
             .ownedImageQualificationStatus, .existingMountStatus, .lookupExistingMount,
             .existingMountOperations, .automaticMountPolicyStatus, .driveRulesStatus, .lookupCommit, .status:
            true
        default: false
        }
    }

    public var canQuiesce: Bool {
        healthy && !bootFlashBlocksAdmission && running.isEmpty && activeOperation == nil && retainedOperations.isEmpty && !admissionInProgress && !existingMountBlocksAdmission && !bitLockerBlocksAdmission
            && qualificationTask == nil && !qualificationWorkerUncertain
    }

    private func beginQualification(form: Data, requestID: UUID, connectionID: UUID,
                                    session: Session) async throws -> OwnedImageQualificationStatus {
        if let old = qualificationJobs.values.first(where: { $0.principal == session.principal && $0.requestID == requestID }) {
            return old.status
        }
        guard !maintenance else { throw HelperFailure.maintenanceMode }
        guard let qualifyOwnedImage else { throw HelperFailure.providerUnqualified }
        guard canQuiesce else { throw HelperFailure.operationBusy }
        guard qualificationJobs.count < 16 else { throw HelperFailure.limitExceeded }
        admissionInProgress = true
        defer { admissionInProgress = false }
        try await authorization.authorizeFormat(externalForm: form)
        try requireCurrentSession(connectionID, sessionID: session.id)
        let id = UUID()
        let status = OwnedImageQualificationStatus(jobID: id, phase: .running)
        qualificationJobs[id] = (session.principal, requestID, status)
        qualificationTask = Task {
            let completed: OwnedImageQualificationStatus
            do {
                let report = try await qualifyOwnedImage(session.principal.userID)
                guard report.count <= 3_000 else { throw HelperFailure.limitExceeded }
                struct Summary: Decodable { let passed: Bool; let workerMayExist: Bool? }
                let summary = try JSONDecoder().decode(Summary.self, from: report)
                qualificationWorkerUncertain = summary.workerMayExist == true
                uncertainQualificationJob = qualificationWorkerUncertain ? id : nil
                completed = .init(jobID: id, phase: qualificationWorkerUncertain ? .outcomeUnknown : summary.passed ? .passed : .failed, report: report)
            } catch {
                qualificationWorkerUncertain = true
                uncertainQualificationJob = id
                completed = .init(jobID: id, phase: .outcomeUnknown)
            }
            qualificationJobs[id]?.status = completed
            qualificationTask = nil
        }
        return status
    }

    /// Refreshes only the originating job's retained fixture; never retries a format or writable mount.
    private func beginQualificationReconciliation(_ id: UUID, principal: HelperPrincipal) throws -> OwnedImageQualificationStatus {
        guard let job = qualificationJobs[id], job.principal == principal else { throw HelperFailure.operationNotFound }
        guard let reconcileOwnedImage else { throw HelperFailure.providerUnqualified }
        guard qualificationWorkerUncertain, uncertainQualificationJob == id else { return job.status }
        guard qualificationTask == nil, !admissionInProgress else { return job.status }
        let status = OwnedImageQualificationStatus(jobID: id, phase: .running, report: job.status.report)
        qualificationJobs[id]?.status = status
        qualificationTask = Task {
            let completed: OwnedImageQualificationStatus
            do {
                let report = try await reconcileOwnedImage()
                guard report.count <= 3_000 else { throw HelperFailure.limitExceeded }
                struct Summary: Decodable { let workerMayExist: Bool; let normalCleanup: Bool }
                let summary = try JSONDecoder().decode(Summary.self, from: report)
                let reconciled = !summary.workerMayExist && summary.normalCleanup
                qualificationWorkerUncertain = !reconciled
                uncertainQualificationJob = reconciled ? nil : id
                completed = .init(jobID: id, phase: reconciled ? .failed : .outcomeUnknown, report: report)
            } catch {
                completed = .init(jobID: id, phase: .outcomeUnknown, report: job.status.report)
            }
            qualificationJobs[id]?.status = completed
            qualificationTask = nil
        }
        return status
    }

    /// Waits for the owned operation task to release resources; waiting never cancels the provider.
    public func waitForCompletion(operationID: UUID, principal: HelperPrincipal) async throws -> HelperOperationStatus {
        _ = try ownedRecord(operationID, principal: principal)
        if let task = running[operationID] { await task.value }
        guard !persistenceFailures.contains(operationID) else { throw HelperFailure.persistenceFailure }
        return try ownedRecord(operationID, principal: principal).status(after: 0)
    }

    private func beginRequest(principal: HelperPrincipal, now: Date) throws {
        principalBudgets = principalBudgets.filter { now.timeIntervalSince($0.value.windowStart) < 60 || $0.value.outstanding > 0 }
        guard principalBudgets[principal] != nil || principalBudgets.count < 64 else { throw HelperFailure.limitExceeded }
        var budget = principalBudgets[principal] ?? RequestBudget(windowStart: now, requests: 0, outstanding: 0)
        if now.timeIntervalSince(budget.windowStart) >= 60 { budget.windowStart = now; budget.requests = 0 }
        guard budget.requests < TransportLimits.requestsPerMinute, budget.outstanding < TransportLimits.outstandingRequests else {
            throw HelperFailure.limitExceeded
        }
        budget.requests += 1; budget.outstanding += 1
        principalBudgets[principal] = budget
    }

    private func requireCurrentSession(_ connectionID: UUID, sessionID: UUID) throws {
        guard sessions[connectionID]?.id == sessionID else { throw HelperFailure.unauthorizedSession }
    }

    private func ownedRecord(_ operationID: UUID, principal: HelperPrincipal) throws -> JournalRecord {
        guard let record = records[operationID], record.principal == principal else { throw HelperFailure.operationNotFound }
        return record
    }

    private func commit(planID: UUID, digest: String, externalForm: Data, requestID: UUID,
                        connectionID: UUID, session: Session, now: Date) async throws -> HelperOperationStatus {
        let canonical = try StrictEnvelope.digest(CommitIdentity(planID: planID, digest: digest))
        if let old = records.values.first(where: { $0.requestID == requestID && $0.principal == session.principal }) {
            guard old.canonicalDigest == canonical else { throw HelperFailure.requestIDConflict }
            return old.status(after: 0)
        }
        let key = CommitAttemptKey(principal: session.principal, requestID: requestID)
        if let attempt = commitAttempts[key] {
            guard attempt.canonicalDigest == canonical else { throw HelperFailure.requestIDConflict }
            switch attempt.result {
            case let .rejected(error): throw error
            case .inFlight: throw HelperFailure.operationBusy
            case .unknown, .journaled: throw HelperFailure.outcomeUnknown
            }
        }
        guard commitAttempts.count < 4096 else { throw HelperFailure.limitExceeded }
        // Reserve the exact attempt before authorization or journal I/O can suspend the actor.
        commitAttempts[key] = CommitAttempt(canonicalDigest: canonical, result: .inFlight)
        do {
            return try await admitCommit(planID: planID, digest: digest, externalForm: externalForm,
                                         requestID: requestID, canonical: canonical,
                                         connectionID: connectionID, session: session, now: now)
        } catch {
            let failure = (error as? HelperFailure) ?? .serviceUnavailable
            // A failed save may have committed before reporting failure. Never call it rejected.
            commitAttempts[key]?.result = healthy ? .rejected(failure) : .unknown
            throw error
        }
    }

    private func lookupCommit(requestID: UUID, planID: UUID, digest: String,
                              principal: HelperPrincipal) throws -> HelperCommitLookup {
        let canonical = try StrictEnvelope.digest(CommitIdentity(planID: planID, digest: digest))
        if let record = records.values.first(where: { $0.requestID == requestID && $0.principal == principal }) {
            guard record.canonicalDigest == canonical else { throw HelperFailure.requestIDConflict }
            return .journaled(record.status(after: 0))
        }
        guard let attempt = commitAttempts[.init(principal: principal, requestID: requestID)] else { return .unknown }
        guard attempt.canonicalDigest == canonical else { throw HelperFailure.requestIDConflict }
        return attempt.result
    }

    private func admitCommit(planID: UUID, digest: String, externalForm: Data, requestID: UUID,
                             canonical: String, connectionID: UUID, session: Session,
                             now: Date) async throws -> HelperOperationStatus {
        guard !maintenance else { throw HelperFailure.maintenanceMode }
        guard !consumedPlans.contains(planID) else { throw HelperFailure.planConsumed }
        guard let pending = plans[planID], pending.principal == session.principal, pending.sessionID == session.id else {
            throw HelperFailure.planMismatch
        }
        guard pending.plan.digest == digest else { throw HelperFailure.planMismatch }
        guard pending.plan.expiresAt > now else { throw HelperFailure.planExpired }
        guard activeOperation == nil, retainedOperations.isEmpty, !admissionInProgress, !existingMountBlocksAdmission, !bitLockerBlocksAdmission,
              qualificationTask == nil, !qualificationWorkerUncertain else { throw HelperFailure.operationBusy }
        guard records.count < 4096, consumedPlans.count < 4096 else { throw HelperFailure.limitExceeded }
        admissionInProgress = true
        defer { admissionInProgress = false }
        try await authorization.authorizeFormat(externalForm: externalForm)
        try requireCurrentSession(connectionID, sessionID: session.id)
        guard plans[planID] != nil, pending.plan.expiresAt > Date() else { throw HelperFailure.planExpired }
        try await planner.revalidate(pending.plan)
        try requireCurrentSession(connectionID, sessionID: session.id)
        guard plans[planID] != nil, pending.plan.expiresAt > Date() else { throw HelperFailure.planExpired }
        let operationID = UUID()
        let record = JournalRecord(operationID: operationID, requestID: requestID, principal: session.principal,
                                   canonicalDigest: canonical, plan: pending.plan, date: now)
        do { try await journal.save(record) } catch { healthy = false; throw HelperFailure.persistenceFailure }
        plans.removeValue(forKey: planID); consumedPlans.insert(planID)
        records[operationID] = record; activeOperation = operationID
        running[operationID] = Task { await self.run(operationID, externalForm: externalForm) }
        return record.status(after: 0)
    }

    private func transition(_ operationID: UUID, to phase: HelperOperationPhase, mount: MountIdentity? = nil) async throws {
        guard !persistenceFailures.contains(operationID),
              var record = stagedRecords[operationID] ?? records[operationID] else { throw HelperFailure.persistenceFailure }
        if phase == .mutating { mutationReservations.insert(operationID) }
        record.transition(to: phase, at: Date())
        if phase == .mountingWritable { record.workerMayExist = true }
        if phase == .ejectedOwned || phase == .externallyRemoved {
            record.workerMayExist = false
            record.mount = nil
        }
        if let mount { record.mount = mount }
        stagedRecords[operationID] = record
        let preceding = journalWrites[operationID]?.task
        let journal = self.journal
        let writeID = UUID()
        let nextRecord = record
        let write = Task {
            if let preceding { try await preceding.value }
            try await journal.save(nextRecord)
        }
        journalWrites[operationID] = (writeID, write)
        defer {
            if journalWrites[operationID]?.id == writeID {
                journalWrites.removeValue(forKey: operationID)
                stagedRecords.removeValue(forKey: operationID)
            }
        }
        do {
            try await write.value
            // Snapshots expose only persisted events. Concurrent cancellation writes retain order.
            if (records[operationID]?.events.last?.sequence ?? 0) < (record.events.last?.sequence ?? 0) {
                records[operationID] = record
            }
        } catch {
            persistenceFailures.insert(operationID); healthy = false
            throw HelperFailure.persistenceFailure
        }
    }

    private func checkCancellation(_ operationID: UUID) throws {
        if cancellationRequests.contains(operationID) { throw CancellationError() }
    }

    private func run(_ operationID: UUID, externalForm: Data) async {
        guard let original = records[operationID] else { return }
        defer {
            running.removeValue(forKey: operationID); activeOperation = nil
            cancellationRequests.remove(operationID)
        }
        var outcome: HelperOperationPhase
        do {
            try checkCancellation(operationID)
            try await transition(operationID, to: .unmounting)
            try checkCancellation(operationID)
            try await executor.prepare(original.plan)
            try checkCancellation(operationID)
            try await planner.revalidate(original.plan)
            try checkCancellation(operationID)
            try await authorization.authorizeFormat(externalForm: externalForm)
            try checkCancellation(operationID)
            try await planner.revalidate(original.plan)
            try checkCancellation(operationID)
            guard original.plan.expiresAt > Date() else { throw HelperFailure.planExpired }
            try await transition(operationID, to: .readyToMutate)
            try checkCancellation(operationID)
            // Set in memory before yielding; cancellation cannot pass this boundary during SQLite I/O.
            try await transition(operationID, to: .mutating)
            // No suspension after this validation is assumed to establish universal exclusion:
            // the qualified executor must independently validate its owned handle at actual use.
            try await planner.revalidate(original.plan)
            guard original.plan.expiresAt > Date() else { throw HelperFailure.planExpired }
            try await executor.mutate(original.plan)
            try await transition(operationID, to: .verifying)
            try await executor.verify(original.plan)
            outcome = .succeeded
        } catch {
            if records[operationID]?.mutationMayHaveBegun == true { outcome = .outcomeUnknown }
            else if cancellationRequests.contains(operationID) { outcome = .cancelledBeforeMutation }
            else { outcome = .failedBeforeMutation }
        }
        // A pending cancellation does not become terminal until owned preparation resources settle.
        do { try await executor.release(original.plan) }
        catch { outcome = records[operationID]?.mutationMayHaveBegun == true ? .outcomeUnknown : .failedBeforeMutation }
        if await executor.hasRetainedResources() { retainedOperations.insert(operationID) }
        try? await transition(operationID, to: outcome)
    }

    private func beginFreshMount(_ operationID: UUID, form: Data, connectionID: UUID,
                                 session: Session) async throws -> HelperOperationStatus {
        let record = try ownedRecord(operationID, principal: session.principal)
        if record.phase == .mountingWritable || record.phase == .mountedWritable { return record.status(after: 0) }
        guard !maintenance, !existingMountBlocksAdmission, !bitLockerBlocksAdmission, !bootFlashBlocksAdmission, record.phase == .succeeded, retainedOperations.contains(operationID),
              running[operationID] == nil, activeOperation == nil, !admissionInProgress,
              let mounting = executor as? any HelperFreshMountExecuting else { throw HelperFailure.operationBusy }
        admissionInProgress = true
        defer { admissionInProgress = false }
        try await authorization.authorizeFormat(externalForm: form)
        try requireCurrentSession(connectionID, sessionID: session.id)
        try await transition(operationID, to: .mountingWritable)
        activeOperation = operationID
        running[operationID] = Task {
            defer { running.removeValue(forKey: operationID); activeOperation = nil }
            do {
                let mount = try await mounting.mountFresh(record.plan, userID: session.principal.userID)
                try await transition(operationID, to: .mountedWritable, mount: mount)
            } catch { try? await transition(operationID, to: .outcomeUnknown) }
        }
        return try ownedRecord(operationID, principal: session.principal).status(after: 0)
    }

    private func beginFreshUnmount(_ operationID: UUID, principal: HelperPrincipal) async throws -> HelperOperationStatus {
        let record = try ownedRecord(operationID, principal: principal)
        if record.phase == .unmountingOwned || record.phase == .ejectedOwned { return record.status(after: 0) }
        guard retainedOperations.contains(operationID), running[operationID] == nil, activeOperation == nil,
              !admissionInProgress, let mounting = executor as? any HelperFreshMountExecuting else {
            throw HelperFailure.operationBusy
        }
        admissionInProgress = true
        defer { admissionInProgress = false }
        try await transition(operationID, to: .unmountingOwned)
        activeOperation = operationID
        running[operationID] = Task {
            defer { running.removeValue(forKey: operationID); activeOperation = nil }
            do {
                try await mounting.unmountFresh(record.plan)
                guard !(await executor.hasRetainedResources()) else { throw HelperFailure.operationBusy }
                retainedOperations.remove(operationID)
                try await transition(operationID, to: .ejectedOwned)
            } catch { try? await transition(operationID, to: .outcomeUnknown) }
        }
        return try ownedRecord(operationID, principal: principal).status(after: 0)
    }

    private func beginExternalRemovalReconciliation(_ operationID: UUID,
                                                    principal: HelperPrincipal) async throws -> HelperOperationStatus {
        let record = try ownedRecord(operationID, principal: principal)
        if record.phase == .externallyRemoved || record.phase == .reconcilingOwned { return record.status(after: 0) }
        guard retainedOperations.contains(operationID), running[operationID] == nil, activeOperation == nil,
              !admissionInProgress, let reconciling = executor as? any HelperExternalRemovalReconciling else {
            throw HelperFailure.operationBusy
        }
        admissionInProgress = true
        defer { admissionInProgress = false }
        try await transition(operationID, to: .reconcilingOwned)
        activeOperation = operationID
        running[operationID] = Task {
            defer { running.removeValue(forKey: operationID); activeOperation = nil }
            do {
                try await reconciling.reconcileExternalRemoval(record.plan)
                guard !(await executor.hasRetainedResources()) else { throw HelperFailure.outcomeUnknown }
                // Maintenance stays blocked until the terminal ownership change is durable.
                try await transition(operationID, to: .externallyRemoved)
                retainedOperations.remove(operationID)
            } catch { try? await transition(operationID, to: .outcomeUnknown) }
        }
        return try ownedRecord(operationID, principal: principal).status(after: 0)
    }

    private func cancel(_ operationID: UUID, principal: HelperPrincipal) async throws -> HelperOperationStatus {
        let record = try ownedRecord(operationID, principal: principal)
        if record.phase.isTerminal { return record.status(after: 0) }
        guard !record.mutationMayHaveBegun, !mutationReservations.contains(operationID) else { throw HelperFailure.cannotSafelyCancel }
        cancellationRequests.insert(operationID)
        try await transition(operationID, to: .cancellationPending)
        return try ownedRecord(operationID, principal: principal).status(after: 0)
    }
}
