import DiskDomain
import Foundation
import OperationContracts
import Testing
@testable import HelperRuntime

private actor MountGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { if !opened { await withCheckedContinuation { waiters.append($0) } } }
    func open() { opened = true; let pending = waiters; waiters.removeAll(); pending.forEach { $0.resume() } }
}

private actor MountJournalFixture: ExistingMountJournaling {
    var records: [UUID: ExistingMountRecord] = [:]
    var policies: [UInt32: SavedAutomaticMountPolicy] = [:]
    var writes: [ExistingMountRecord] = []
    var failingPhase: ExistingVolumeMountPhase?
    func fail(on phase: ExistingVolumeMountPhase) { failingPhase = phase }
    func saveExistingMount(_ record: ExistingMountRecord) throws {
        if record.phase == failingPhase { throw HelperFailure.persistenceFailure }
        records[record.operationID] = record; writes.append(record)
    }
    func loadExistingMounts() -> [ExistingMountRecord] { Array(records.values) }
    func saveAutomaticMountPolicy(_ policy: SavedAutomaticMountPolicy) { policies[policy.userID] = policy }
    func loadAutomaticMountPolicies() -> [SavedAutomaticMountPolicy] { Array(policies.values) }
    func last(_ id: UUID) -> ExistingMountRecord? { records[id] }
}

private actor MountCatalogFixture {
    var identities: [DiskIdentity] = []
    var currentSession = true
    var failObservation = false
    func add(_ identity: DiskIdentity) { identities.append(identity) }
    func current() throws -> [DiskIdentity] {
        if failObservation { throw HelperFailure.serviceUnavailable }
        return identities
    }
    func failObservations() { failObservation = true }
    func resumeObservations() { failObservation = false }
    func session() -> Bool { currentSession }
    func setSession(_ value: Bool) { currentSession = value }
}

private actor MountAuthorizationFixture: HelperMountAuthorizing {
    var mountChecks = 0
    var policyChecks = 0
    func authorizeMount(externalForm: Data) throws {
        mountChecks += 1
        guard externalForm == Data("mount-bearer-never-persist".utf8) else { throw HelperFailure.authorizationDenied }
    }
    func authorizeAutomaticMountPolicy(externalForm: Data) throws {
        policyChecks += 1
        guard externalForm == Data("policy-bearer-never-persist".utf8) else { throw HelperFailure.authorizationDenied }
    }
}

private actor MountExecutorFixture: ExistingMountExecuting {
    let preparing = MountGate()
    let continuePreparation = MountGate()
    let journal: MountJournalFixture
    var blockPreparation = false
    var failPreparation = false
    var failMount = false
    var guardedRefusal = false
    var refuseFinish = false
    var refuseReconcile = true
    var retained = false
    var operationID: UUID?
    var intent: ExistingVolumeMountIntent?
    var userID: UInt32?
    var mountCalls = 0
    var prepareCalls = 0
    var sawDurableBoundary = false
    init(journal: MountJournalFixture) { self.journal = journal }
    func configure(block: Bool = false, failPrepare: Bool = false, failMount: Bool = false, guarded: Bool = false) {
        blockPreparation = block; failPreparation = failPrepare; self.failMount = failMount; guardedRefusal = guarded
    }
    func setFinishRefusal(_ value: Bool) { refuseFinish = value }
    func prepare(_ intent: ExistingVolumeMountIntent, operationID: UUID, userID: UInt32) async throws {
        prepareCalls += 1; self.intent = intent; self.operationID = operationID; self.userID = userID; retained = true
        await preparing.open()
        if blockPreparation { await continuePreparation.wait() }
        if failPreparation { throw HelperFailure.operationBusy }
    }
    func mount(operationID: UUID) async throws -> MountIdentity {
        mountCalls += 1
        let record = await journal.last(operationID)
        sawDurableBoundary = record?.phase == .mounting && record?.resourcesMayExist == true &&
            (intent?.access == .readOnly || record?.mutationMayHaveBegun == true)
        if guardedRefusal { throw ExistingMountExecutionFailure.refusedBeforeMutation }
        if failMount { throw HelperFailure.outcomeUnknown }
        let intent = try #require(intent), userID = try #require(userID)
        return .init(mountID: UUID(), generation: 1, disk: intent.target, filesystemID: "fixture:1",
                     mountPath: "/fixture/never-mounted", accessMode: intent.access, ownerUserID: userID)
    }
    func finish(operationID: UUID, ejectWhole: Bool) throws {
        guard self.operationID == operationID, !refuseFinish else { throw HelperFailure.operationBusy }
        retained = false
    }
    func reconcileExternalRemoval(operationID: UUID) throws {
        guard self.operationID == operationID, !refuseReconcile else { throw HelperFailure.outcomeUnknown }
        retained = false
    }
    func releaseFailedPreparation(operationID: UUID) { retained = false }
    func hasRetainedResources() -> Bool { retained }
}

private struct MountHarness {
    let journal: MountJournalFixture
    let catalog: MountCatalogFixture
    let authorization: MountAuthorizationFixture
    let executor: MountExecutorFixture
    let coordinator: ExistingMountCoordinator
    let principal = HelperPrincipal(userID: 501, auditSessionID: 42)
    let intent: ExistingVolumeMountIntent
    static let build = ProviderBuildIdentity(identifier: "fixture", version: "qualified-fixture", digest: String(repeating: "a", count: 64))
    static let bearer = Data("mount-bearer-never-persist".utf8)

    static func make(filesystem: FilesystemKind = .ntfs, access: MountAccessMode = .readWrite,
                     baseline: Bool = false, journal: MountJournalFixture = .init(), recover: Bool = true,
                     initialObservationUnavailable: Bool = false) async throws -> Self {
        let identity = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1,
                                    bsdName: "disk999s1", registryEntryID: 123)
        let intent = ExistingVolumeMountIntent(target: identity, filesystem: filesystem, access: access)
        let catalog = MountCatalogFixture(), authorization = MountAuthorizationFixture()
        let executor = MountExecutorFixture(journal: journal)
        if baseline { await catalog.add(identity) }
        if initialObservationUnavailable { await catalog.failObservations() }
        let coordinator = ExistingMountCoordinator(journal: journal, executor: executor, authorization: authorization,
            clientRequirement: "fixed-authenticated-client", providerBuilds: [build],
            capabilities: [.init(filesystem: filesystem, access: access, providerBuild: build)],
            currentAttachments: { try await catalog.current() }, isCurrentUserSession: { _ in await catalog.session() })
        if recover { try await coordinator.recover() }
        if !baseline { await catalog.add(identity) }
        return .init(journal: journal, catalog: catalog, authorization: authorization, executor: executor,
                     coordinator: coordinator, intent: intent)
    }

    func begin(requestID: UUID = UUID(), authorization: ExistingMountAuthorization? = nil) async throws -> ExistingVolumeMountStatus {
        try await coordinator.begin(intent: intent, authorization: authorization ?? .interactive(Self.bearer),
            requestID: requestID, principal: principal, validateSession: {})
    }

    func enable() async throws {
        _ = try await coordinator.configureAutomaticMounts(enabled: true,
            externalForm: Data("policy-bearer-never-persist".utf8), principal: principal, validateSession: {})
    }
}

@Suite struct ExistingMountLifecycleTests {
    @Test func writableBoundaryPersistsBeforeWorkerAndBearerNeverPersists() async throws {
        let h = try await MountHarness.make()
        await h.executor.configure(block: true)
        let accepted = try await h.begin()
        await h.executor.preparing.wait()
        #expect(await h.journal.last(accepted.operationID)?.phase == .preparing)
        #expect(await h.journal.last(accepted.operationID)?.mutationMayHaveBegun == false)
        await h.executor.continuePreparation.open()
        await h.coordinator.waitForCompletion()
        let final = try await h.coordinator.status(operationID: accepted.operationID, principal: h.principal)
        #expect(final.phase == .mounted)
        #expect(final.mount?.accessMode == .readWrite)
        #expect(await h.executor.sawDurableBoundary)
        #expect(await h.authorization.mountChecks == 2)
        let encoded = try JSONEncoder().encode(await h.journal.loadExistingMounts())
        #expect(!String(decoding: encoded, as: UTF8.self).contains("bearer"))
    }

    @Test func readonlyWorkerDoesNotClaimWriteBoundary() async throws {
        let h = try await MountHarness.make(filesystem: .ext4, access: .readOnly)
        let accepted = try await h.begin()
        await h.coordinator.waitForCompletion()
        let status = try await h.coordinator.status(operationID: accepted.operationID, principal: h.principal)
        #expect(status.phase == .mounted && !status.mutationMayHaveBegun)
        #expect(status.mount?.accessMode == .readOnly)
        #expect(await h.executor.sawDurableBoundary)
    }

    @Test func linuxWritableRequestNeverReachesPreparation() async throws {
        let h = try await MountHarness.make(filesystem: .ext4, access: .readWrite)
        await #expect(throws: HelperFailure.providerUnqualified) { try await h.begin() }
        #expect(await h.executor.prepareCalls == 0)
    }

    @Test func failedBoundaryPersistencePreventsWorkerAndBlocksMaintenance() async throws {
        let h = try await MountHarness.make()
        await h.journal.fail(on: .mounting)
        _ = try await h.begin()
        await h.coordinator.waitForCompletion()
        #expect(await h.executor.mountCalls == 0)
        #expect(await h.coordinator.blocksAdmission)
    }

    @Test func requestReplayReturnsOriginalAndConflictingDigestRefuses() async throws {
        let h = try await MountHarness.make(), requestID = UUID()
        let first = try await h.begin(requestID: requestID)
        await h.coordinator.waitForCompletion()
        let replay = try await h.begin(requestID: requestID)
        #expect(first.operationID == replay.operationID)
        #expect(await h.executor.mountCalls == 1)
        await #expect(throws: HelperFailure.requestIDConflict) {
            try await h.coordinator.lookup(requestID: requestID, digest: "different", principal: h.principal)
        }
        let lookup = try await h.coordinator.lookup(requestID: requestID, digest: StrictEnvelope.digest(h.intent), principal: h.principal)
        guard case .journaled(let recovered) = lookup else { Issue.record("Missing durable lookup"); return }
        #expect(recovered.operationID == first.operationID)
        let unknown = try await h.coordinator.lookup(requestID: UUID(), digest: "unknown", principal: h.principal)
        guard case .unknown = unknown else { Issue.record("Unknown lookup granted authority"); return }
    }

    @Test func restartNeverReplaysWorkerAndBlocksUncertainOwnership() async throws {
        let h = try await MountHarness.make()
        let accepted = try await h.begin()
        await h.coordinator.waitForCompletion()
        let fresh = try await MountHarness.make(journal: h.journal)
        let recovered = try await fresh.coordinator.status(operationID: accepted.operationID, principal: h.principal)
        #expect(recovered.phase == .outcomeUnknown)
        #expect(await fresh.executor.prepareCalls == 0)
        #expect(await fresh.executor.mountCalls == 0)
        #expect(await fresh.coordinator.blocksAdmission)
        _ = try await fresh.coordinator.reconcile(operationID: accepted.operationID, principal: h.principal)
        await fresh.coordinator.waitForCompletion()
        #expect(await fresh.coordinator.blocksAdmission)
    }

    @Test func principalAndSessionChecksPrecedeAdmission() async throws {
        let h = try await MountHarness.make()
        await #expect(throws: HelperFailure.unauthorizedSession) {
            try await h.coordinator.begin(intent: h.intent, authorization: .interactive(MountHarness.bearer),
                requestID: UUID(), principal: h.principal, validateSession: { throw HelperFailure.unauthorizedSession })
        }
        #expect(await h.journal.loadExistingMounts().isEmpty)
        let accepted = try await h.begin()
        await h.coordinator.waitForCompletion()
        await #expect(throws: HelperFailure.operationNotFound) {
            try await h.coordinator.status(operationID: accepted.operationID,
                principal: .init(userID: h.principal.userID, auditSessionID: 99))
        }
    }

    @Test func automaticPolicyDoesNotTakeOverBaselineOrReplayConsumedAttachment() async throws {
        let h = try await MountHarness.make(baseline: true)
        try await h.enable()
        await #expect(throws: HelperFailure.authorizationDenied) { try await h.begin(authorization: .automatic) }
        let identity = DiskIdentity(helperEpoch: h.intent.target.helperEpoch, attachmentID: UUID(), generation: 2,
                                    bsdName: "disk998s1", registryEntryID: 456)
        await h.catalog.add(identity)
        let arrival = ExistingVolumeMountIntent(target: identity, filesystem: .ntfs, access: .readWrite)
        let mounted = try await h.coordinator.begin(intent: arrival, authorization: .automatic,
            requestID: UUID(), principal: h.principal, validateSession: {})
        await h.coordinator.waitForCompletion()
        _ = try await h.coordinator.finish(operationID: mounted.operationID, ejectWhole: false, principal: h.principal)
        await h.coordinator.waitForCompletion()
        await #expect(throws: HelperFailure.authorizationDenied) {
            try await h.coordinator.begin(intent: arrival, authorization: .automatic,
                requestID: UUID(), principal: h.principal, validateSession: {})
        }
        #expect(await h.authorization.mountChecks == 0)
        #expect(await h.authorization.policyChecks == 1)
    }

    @Test func staleProviderPolicyAndNoncurrentUserNeverGrantAutomaticMount() async throws {
        let journal = MountJournalFixture()
        await journal.saveAutomaticMountPolicy(.init(userID: 501, enabled: true,
            clientRequirement: "fixed-authenticated-client", providerBuilds: []))
        let h = try await MountHarness.make(journal: journal)
        #expect(await !h.coordinator.policyStatus(principal: h.principal).enabled)
        await h.catalog.setSession(false)
        await #expect(throws: HelperFailure.authorizationDenied) { try await h.enable() }
        _ = try await h.coordinator.configureAutomaticMounts(enabled: false, externalForm: nil,
            principal: h.principal, validateSession: {})
        #expect(await !h.coordinator.policyStatus(principal: h.principal).enabled)
    }

    @Test func failedConsentBaselineNeverEnablesAutomaticMountPolicy() async throws {
        let h = try await MountHarness.make()
        await h.catalog.failObservations()
        await #expect(throws: HelperFailure.serviceUnavailable) { try await h.enable() }
        #expect(await !h.coordinator.policyStatus(principal: h.principal).enabled)
        #expect(await h.journal.loadAutomaticMountPolicies().isEmpty)
    }

    @Test func incompleteStartupBaselineKeepsRecoveryAvailableAndSuppressesPresentAttachments() async throws {
        let h = try await MountHarness.make()
        try await h.enable()
        let restarted = try await MountHarness.make(journal: h.journal, initialObservationUnavailable: true)
        #expect(await !restarted.coordinator.blocksAdmission)
        #expect(await !restarted.coordinator.policyStatus(principal: restarted.principal).enabled)
        await restarted.catalog.resumeObservations()
        await restarted.coordinator.refreshAutomaticBaseline()
        #expect(await restarted.coordinator.policyStatus(principal: restarted.principal).enabled)
        await #expect(throws: HelperFailure.authorizationDenied) { try await restarted.begin(authorization: .automatic) }
    }

    @Test func rebootRecoveryRequiresIndependentProofAndDoesNotTransferLiveControl() async throws {
        let h = try await MountHarness.make()
        let admitted = try await h.begin()
        await h.coordinator.waitForCompletion()
        var record = try #require(await h.journal.last(admitted.operationID))
        record.bootSessionID = UUID()
        try await h.journal.saveExistingMount(record)
        let observation = RecoveryFixture()
        let currentBoot = UUID()
        let restarted = ExistingMountCoordinator(journal: h.journal, executor: MountExecutorFixture(journal: h.journal),
            authorization: h.authorization, clientRequirement: "fixed-authenticated-client", providerBuilds: [MountHarness.build],
            currentAttachments: { [] }, isCurrentUserSession: { _ in true }, bootSessionID: currentBoot,
            reconcileRecovered: { try await observation.verify($0) })
        try await restarted.recover()
        let newSession = HelperPrincipal(userID: h.principal.userID, auditSessionID: 99)
        #expect(try await restarted.status(operationID: admitted.operationID, principal: newSession).phase == .outcomeUnknown)
        await #expect(throws: HelperFailure.operationNotFound) {
            try await restarted.finish(operationID: admitted.operationID, ejectWhole: true, principal: newSession)
        }
        _ = try await restarted.reconcile(operationID: admitted.operationID, principal: newSession)
        await restarted.waitForCompletion()
        #expect(await restarted.blocksAdmission)
        await observation.proveAbsent()
        _ = try await restarted.reconcile(operationID: admitted.operationID, principal: newSession)
        await restarted.waitForCompletion()
        #expect(await !restarted.blocksAdmission)
        #expect(try await restarted.status(operationID: admitted.operationID, principal: newSession).phase == .externallyRemoved)
    }

    @Test func busyPreparationFailsWithoutMutationAndBusyUnmountRetainsOwnership() async throws {
        let h = try await MountHarness.make()
        await h.executor.configure(failPrepare: true)
        let refused = try await h.begin()
        await h.coordinator.waitForCompletion()
        let status = try await h.coordinator.status(operationID: refused.operationID, principal: h.principal)
        #expect(status.phase == .failedBeforeMount && !status.mutationMayHaveBegun)
        #expect(await !h.coordinator.blocksAdmission)
        await h.executor.configure()
        let mounted = try await h.begin()
        await h.coordinator.waitForCompletion()
        await h.executor.setFinishRefusal(true)
        _ = try await h.coordinator.finish(operationID: mounted.operationID, ejectWhole: true, principal: h.principal)
        await h.coordinator.waitForCompletion()
        #expect(await h.coordinator.blocksAdmission)
        await h.executor.setFinishRefusal(false)
        _ = try await h.coordinator.finish(operationID: mounted.operationID, ejectWhole: true, principal: h.principal)
        await h.coordinator.waitForCompletion()
        #expect(await !h.coordinator.blocksAdmission)
    }

    @Test func onlyProvenGuardRefusalClearsPotentialWriteUncertainty() async throws {
        for guarded in [false, true] {
            let h = try await MountHarness.make()
            await h.executor.configure(failMount: true, guarded: guarded)
            let accepted = try await h.begin()
            await h.coordinator.waitForCompletion()
            let status = try await h.coordinator.status(operationID: accepted.operationID, principal: h.principal)
            #expect(status.phase == (guarded ? .failedBeforeMount : .outcomeUnknown))
            #expect(status.mutationMayHaveBegun == !guarded)
            #expect(await h.coordinator.blocksAdmission == !guarded)
        }
    }

    @Test func parentCoordinatorSerializesFormatAndMaintenanceWithExistingMountLifetime() async throws {
        let h = try await MountHarness.make(recover: false)
        let format = FormatBoundaryFixture()
        let parent = OperationCoordinator(journal: format, planner: format, authorization: format, executor: format,
            helperEpoch: h.intent.target.helperEpoch, existingMounts: h.coordinator)
        try await parent.recover()
        let connection = UUID()
        try await parent.opened(connectionID: connection, principal: h.principal)
        let hello = await parent.handle(.init(body: .handshake(versions: [HelperProtocolIdentity.version])),
                                        connectionID: connection, principal: h.principal)
        guard case .handshake(let handshake) = hello.body else { Issue.record("Handshake failed"); return }
        let mounted = await parent.handle(.init(sessionID: handshake.sessionID,
            body: .mountExisting(intent: h.intent, authorization: .interactive(MountHarness.bearer))),
            connectionID: connection, principal: h.principal)
        guard case .existingMount(let accepted) = mounted.body else { Issue.record("Mount rejected"); return }
        await h.coordinator.waitForCompletion()
        let maintenance = await parent.handle(.init(sessionID: handshake.sessionID, body: .beginMaintenance),
                                               connectionID: connection, principal: h.principal)
        guard case .failure(.operationBusy) = maintenance.body else { Issue.record("Mounted worker allowed maintenance"); return }
        let draft = FormatDraft(target: h.intent.target, scope: .wholeDisk, filesystem: .ntfs, scheme: .gpt, label: "Fixture")
        let preparation = await parent.handle(.init(sessionID: handshake.sessionID, body: .prepareFormat(draft)),
                                               connectionID: connection, principal: h.principal)
        guard case .prepared(let plan) = preparation.body else { Issue.record("Fixture plan missing"); return }
        let commit = await parent.handle(.init(sessionID: handshake.sessionID,
            body: .commit(planID: plan.id, digest: plan.digest, authorization: Data())), connectionID: connection, principal: h.principal)
        guard case .failure(.operationBusy) = commit.body else { Issue.record("Format overlapped mount"); return }
        _ = await parent.handle(.init(sessionID: handshake.sessionID,
            body: .finishExistingMount(operationID: accepted.operationID, ejectWhole: true)), connectionID: connection, principal: h.principal)
        await h.coordinator.waitForCompletion()
        let ready = await parent.handle(.init(sessionID: handshake.sessionID, body: .beginMaintenance),
                                       connectionID: connection, principal: h.principal)
        guard case .maintenanceReady = ready.body else { Issue.record("Settled mount retained stale admission lock"); return }
    }

    @Test func sqlitePreservesExistingMountAndPolicyWithoutFormatRecord() async throws {
        let h = try await MountHarness.make()
        let accepted = try await h.begin()
        await h.coordinator.waitForCompletion()
        try await h.enable()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("existing-mount-journal-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try await OperationJournal.fixture(directory: directory)
        let record = try #require(await h.journal.last(accepted.operationID))
        let policy = try #require(await h.journal.loadAutomaticMountPolicies().first)
        try await journal.saveExistingMount(record)
        try await journal.saveAutomaticMountPolicy(policy)
        #expect(try await journal.load().isEmpty)
        #expect(try await journal.loadExistingMounts().first?.operationID == record.operationID)
        #expect(try await journal.loadAutomaticMountPolicies().first?.userID == h.principal.userID)
    }
}

private actor RecoveryFixture {
    var absent = false
    func proveAbsent() { absent = true }
    func verify(_ record: ExistingMountRecord) throws {
        guard absent else { throw HelperFailure.outcomeUnknown }
    }
}

private struct FormatBoundaryFixture: OperationJournaling, HelperPlanning, HelperAuthorizing, HelperExecuting {
    func save(_ record: JournalRecord) async throws {}
    func load() async throws -> [JournalRecord] { [] }
    func catalog() async throws -> CatalogSnapshot { .init(revision: 1, disks: []) }
    func prepare(_ draft: FormatDraft, requestID: UUID, sessionID: UUID, helperEpoch: UUID, now: Date) async throws -> PreparedOperation {
        .init(id: UUID(), requestID: requestID, clientSessionID: sessionID, helperEpoch: helperEpoch,
              draft: draft, topologyRevision: 1, affectedIdentities: [draft.target], providerBuild: MountHarness.build,
              createdAt: now, expiresAt: now.addingTimeInterval(60))
    }
    func revalidate(_ plan: PreparedOperation) async throws {}
    func authorizeFormat(externalForm: Data) async throws {}
    func prepare(_ plan: PreparedOperation) async throws {}
    func mutate(_ plan: PreparedOperation) async throws {}
    func verify(_ plan: PreparedOperation) async throws {}
    func release(_ plan: PreparedOperation) async throws {}
}
