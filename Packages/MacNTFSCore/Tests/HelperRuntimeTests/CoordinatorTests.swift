import Foundation
import Testing
import DiskDomain
import DriveHealth
import OperationContracts
import BootMediaKit
import Darwin
@testable import HelperRuntime

private actor Gate {
    var opened: Bool
    var waiters: [CheckedContinuation<Void, Never>] = []
    init(opened: Bool = false) { self.opened = opened }
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        let current = waiters; waiters.removeAll()
        for waiter in current { waiter.resume() }
    }
}

private actor FixtureExecutor: HelperFreshMountExecuting, HelperExternalRemovalReconciling {
    let preparing = Gate()
    let prepared: Gate
    let mutating = Gate()
    let mutated: Gate
    let releasing = Gate()
    let released: Gate
    var mutations = 0
    var releases = 0
    let mounting = Gate()
    let mounted = Gate()
    let preserveForMount: Bool
    var retained = false
    var ejections = 0
    let reconciling = Gate()
    let reconciled = Gate()
    let removalProven: Bool
    init(blockPrepare: Bool = false, blockMutation: Bool = false, blockRelease: Bool = false,
         preserveForMount: Bool = false, removalProven: Bool = false) {
        prepared = Gate(opened: !blockPrepare); mutated = Gate(opened: !blockMutation)
        released = Gate(opened: !blockRelease)
        self.preserveForMount = preserveForMount
        self.removalProven = removalProven
    }
    func prepare(_ plan: PreparedOperation) async throws { await preparing.open(); await prepared.wait() }
    func mutate(_ plan: PreparedOperation) async throws {
        mutations += 1; await mutating.open(); await mutated.wait()
    }
    func verify(_ plan: PreparedOperation) async throws { retained = preserveForMount }
    func release(_ plan: PreparedOperation) async throws {
        releases += 1; await releasing.open(); await released.wait()
    }
    func hasRetainedResources() async -> Bool { retained }
    func mountFresh(_ plan: PreparedOperation, userID: UInt32) async throws -> MountIdentity {
        await mounting.open(); await mounted.wait()
        return .init(mountID: UUID(), generation: 1, disk: plan.draft.target, filesystemID: "fixture",
                     mountPath: "/fixture-only", accessMode: .readWrite, ownerUserID: userID)
    }
    func unmountFresh(_ plan: PreparedOperation) async throws { ejections += 1; retained = false }
    func reconcileExternalRemoval(_ plan: PreparedOperation) async throws {
        await reconciling.open(); await reconciled.wait()
        guard removalProven else { throw HelperFailure.outcomeUnknown }
        retained = false
    }
}

private actor FixturePlanner: HelperPlanning {
    var changed = false
    func setChanged() { changed = true }
    func catalog() async throws -> CatalogSnapshot { .init(revision: 1, disks: [], protectionComplete: true) }
    func prepare(_ draft: FormatDraft, requestID: UUID, sessionID: UUID, helperEpoch: UUID, now: Date) async throws -> PreparedOperation {
        PreparedOperation(id: UUID(), requestID: requestID, clientSessionID: sessionID, helperEpoch: helperEpoch,
            draft: draft, topologyRevision: 1, affectedIdentities: [draft.target],
            providerBuild: .init(identifier: "fixture", version: "1", digest: "fixture-only"),
            createdAt: now, expiresAt: now.addingTimeInterval(60))
    }
    func revalidate(_ plan: PreparedOperation) async throws {
        if changed { throw HelperFailure.targetChanged }
    }
}

private struct FixtureAuthorization: HelperAuthorizing {
    let allowed: Bool
    func authorizeFormat(externalForm: Data) async throws {
        guard allowed, externalForm == Data([1]) else { throw HelperFailure.authorizationDenied }
    }
}

private actor PausedAuthorization: HelperAuthorizing {
    let entered = Gate()
    let proceed = Gate()
    var calls = 0
    func authorizeFormat(externalForm: Data) async throws {
        calls += 1
        await entered.open(); await proceed.wait()
    }
}

private actor ControlledJournal: OperationJournaling {
    let finalSaveStarted = Gate()
    let finishFinalSave = Gate()
    var records: [UUID: JournalRecord] = [:]
    func load() async throws -> [JournalRecord] { Array(records.values) }
    func save(_ record: JournalRecord) async throws {
        if record.phase == .succeeded {
            await finalSaveStarted.open()
            await finishFinalSave.wait()
            throw HelperFailure.persistenceFailure
        }
        records[record.operationID] = record
    }
}

private struct Harness {
    let directory: URL
    let journal: OperationJournal
    let coordinator: OperationCoordinator
    let planner: FixturePlanner
    let executor: FixtureExecutor
    let connection: UUID
    let principal: HelperPrincipal
    var sessionID: UUID
    var plan: PreparedOperation

    static func make(executor: FixtureExecutor = FixtureExecutor(), allowed: Bool = true, journalOverride: (any OperationJournaling)? = nil,
                     authorizationOverride: (any HelperAuthorizing)? = nil,
                     qualifyOwnedImage: (@Sendable (UInt32) async throws -> Data)? = nil,
                     reconcileOwnedImage: (@Sendable () async throws -> Data)? = nil,
                     inspectDriveHealth: (@Sendable (DiskIdentity) async throws -> DriveHealthReport)? = nil) async throws -> Harness {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("macntfs-journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let journal = try await OperationJournal.fixture(directory: directory)
        let planner = FixturePlanner()
        let coordinator = OperationCoordinator(journal: journalOverride ?? journal, planner: planner,
                                               authorization: authorizationOverride ?? FixtureAuthorization(allowed: allowed), executor: executor,
                                               qualifyOwnedImage: qualifyOwnedImage, reconcileOwnedImage: reconcileOwnedImage, inspectDriveHealth: inspectDriveHealth)
        try await coordinator.recover()
        let connection = UUID()
        let principal = HelperPrincipal(userID: 501, auditSessionID: 42)
        try await coordinator.opened(connectionID: connection, principal: principal)
        let hello = await coordinator.handle(.init(body: .handshake(versions: [HelperProtocolIdentity.version])), connectionID: connection, principal: principal)
        guard case let .handshake(handshake) = hello.body else { throw HelperFailure.serviceUnavailable }
        let identity = DiskIdentity(helperEpoch: handshake.helperEpoch, attachmentID: UUID(), generation: 1,
                                    bsdName: "disk999", registryEntryID: 123)
        let draft = FormatDraft(target: identity, scope: .wholeDisk, filesystem: .exfat, scheme: .gpt, label: "Fixture")
        let response = await coordinator.handle(.init(sessionID: handshake.sessionID, body: .prepareFormat(draft)),
                                                connectionID: connection, principal: principal)
        guard case let .prepared(plan) = response.body else { throw HelperFailure.serviceUnavailable }
        return Harness(directory: directory, journal: journal, coordinator: coordinator, planner: planner,
                       executor: executor, connection: connection, principal: principal, sessionID: handshake.sessionID, plan: plan)
    }

    private init(directory: URL, journal: OperationJournal, coordinator: OperationCoordinator, planner: FixturePlanner,
                 executor: FixtureExecutor, connection: UUID, principal: HelperPrincipal, sessionID: UUID, plan: PreparedOperation) {
        self.directory = directory; self.journal = journal; self.coordinator = coordinator; self.planner = planner
        self.executor = executor; self.sessionID = sessionID; self.plan = plan
        self.connection = connection; self.principal = principal
    }

    func request(_ body: HelperRequestBody, id: UUID = UUID()) async -> HelperResponseBody {
        await coordinator.handle(.init(requestID: id, sessionID: sessionID, body: body), connectionID: connection, principal: principal).body
    }
    func commit(id: UUID = UUID()) async throws -> HelperOperationStatus {
        let response = await request(.commit(planID: plan.id, digest: plan.digest, authorization: Data([1])), id: id)
        guard case let .status(status) = response else { throw HelperFailure.serviceUnavailable }
        return status
    }
}

struct CoordinatorTests {
    @Test func descriptorRefusalsKeepTheirDecodedRequestIdentity() async throws {
        let h = try await Harness.make()
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let principal = HelperPrincipal(userID: getuid(), auditSessionID: 42)
        let connection = UUID()
        try await h.coordinator.opened(connectionID: connection, principal: principal)
        let hello = await h.coordinator.handle(.init(body: .handshake(versions: [HelperProtocolIdentity.version])),
                                               connectionID: connection, principal: principal)
        guard case let .handshake(handshake) = hello.body else { throw HelperFailure.serviceUnavailable }
        let endpoint = ConnectionEndpoint(connectionID: connection, principal: principal, coordinator: h.coordinator)
        let file = h.directory.appendingPathComponent("transport-fixture")
        try Data(repeating: 0, count: 512).write(to: file, options: .withoutOverwriting)
        let readable = try FileHandle(forReadingFrom: file)
        let writable = try FileHandle(forUpdating: file)
        defer { try? readable.close(); try? writable.close() }
        let image = BootImageDescriptor(kind: .linuxHybrid, logicalByteCount: 512,
            ranges: [.init(offset: 0, byteCount: 512, sha256: String(repeating: "0", count: 64))],
            sourceISOHash: String(repeating: "0", count: 64))
        for variant in 0..<4 {
            let request = HelperRequest(sessionID: handshake.sessionID,
                body: variant == 3 ? .catalog : .prepareBootFlash(target: h.plan.draft.target, image: image))
            let bytes = try StrictEnvelope.encode(request)
            let reply: Data = await withCheckedContinuation { continuation in
                if variant == 2 {
                    endpoint.exchange(bytes) { continuation.resume(returning: $0) }
                } else {
                    endpoint.exchangeImage(bytes, source: variant == 1 ? writable : readable) {
                        continuation.resume(returning: $0)
                    }
                }
            }
            let response = try StrictEnvelope.decode(HelperResponse.self, from: reply)
            #expect(response.requestID == request.requestID)
            guard case .failure(let failure) = response.body else {
                Issue.record("Expected a closed fixture rejection"); return
            }
            // The valid read-only descriptor reaches this fixture coordinator's
            // missing provider. All other cases are rejected at the transport boundary.
            #expect(failure == (variant == 0 ? .providerUnqualified : .malformedRequest))
        }
        #expect(await h.executor.mutations == 0)
    }

    @Test func credentialRefusalsKeepTheirDecodedRequestIdentity() async throws {
        let h = try await Harness.make()
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let endpoint = ConnectionEndpoint(connectionID: h.connection, principal: h.principal, coordinator: h.coordinator)
        for frame in [Data([0]), Data(repeating: 0, count: 1033)] {
            let request = HelperRequest(sessionID: h.sessionID,
                body: .unlockBitLocker(target: h.plan.draft.target, authorization: Data()))
            let bytes = try StrictEnvelope.encode(request)
            let reply: Data = await withCheckedContinuation { continuation in
                endpoint.exchangeCredential(bytes, credential: frame) { continuation.resume(returning: $0) }
            }
            let response = try StrictEnvelope.decode(HelperResponse.self, from: reply)
            #expect(response.requestID == request.requestID)
            guard case .failure(let failure) = response.body else { Issue.record("Expected refusal"); return }
            #expect(failure == .malformedRequest)
        }
        #expect(await h.executor.mutations == 0)
    }

    @Test func healthReadReservesAgainstCommitAndMaintenanceUntilInspectorReaped() async throws {
        let entered = Gate(), finish = Gate()
        let h = try await Harness.make(inspectDriveHealth: { target in
            await entered.open(); await finish.wait()
            return try .init(target: target, providerVersion: "fixture", outcome: .unsupported,
                             warnings: [.bridgeUnsupported])
        })
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let inspection = Task { await h.request(.driveHealth(target: h.plan.draft.target)) }
        await entered.wait()
        let commit = await h.request(.commit(planID: h.plan.id, digest: h.plan.digest, authorization: Data([1])))
        let maintenance = await h.request(.beginMaintenance)
        let duplicate = await h.request(.driveHealth(target: h.plan.draft.target))
        await finish.open()
        guard case .failure(.operationBusy) = commit,
              case .failure(.operationBusy) = maintenance,
              case .failure(.operationBusy) = duplicate else {
            _ = await inspection.value
            Issue.record("Health descriptor lifetime must exclude mutation and helper replacement"); return
        }
        guard case let .driveHealth(report) = await inspection.value else {
            Issue.record("Expected bounded read-only report"); return
        }
        #expect(report.target == h.plan.draft.target)
        #expect(await h.executor.mutations == 0)
        #expect(await h.coordinator.canQuiesce)
    }

    @Test func healthReadRejectsReportForReplacementTarget() async throws {
        let h = try await Harness.make(inspectDriveHealth: { target in
            let replacement = DiskIdentity(helperEpoch: target.helperEpoch, attachmentID: UUID(),
                generation: target.generation, bsdName: target.bsdName, registryEntryID: target.registryEntryID)
            return try .init(target: replacement, providerVersion: "fixture", outcome: .unsupported)
        })
        defer { try? FileManager.default.removeItem(at: h.directory) }
        guard case .failure(.targetChanged) = await h.request(.driveHealth(target: h.plan.draft.target)) else {
            Issue.record("An inspector cannot return another attachment's health"); return
        }
        #expect(await h.coordinator.canQuiesce)
    }

    @Test func commitLookupSeesAdmissionInFlightWithoutRepeatingAuthorization() async throws {
        let authorization = PausedAuthorization()
        let h = try await Harness.make(authorizationOverride: authorization)
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let requestID = UUID()
        let commit = Task { try await h.commit(id: requestID) }
        await authorization.entered.wait()
        let body = HelperRequestBody.lookupCommit(requestID: requestID, planID: h.plan.id, digest: h.plan.digest)
        guard case .commitLookup(.inFlight) = await h.request(body) else {
            await authorization.proceed.open(); _ = try await commit.value
            Issue.record("Expected tracked in-flight admission"); return
        }
        #expect(await authorization.calls == 1)
        #expect(await h.executor.mutations == 0)
        guard case .failure(.operationBusy) = await h.request(.commit(planID: h.plan.id, digest: h.plan.digest,
                                                                    authorization: Data([1])), id: requestID) else {
            await authorization.proceed.open(); _ = try await commit.value
            Issue.record("Repeated admission must not execute"); return
        }
        await authorization.proceed.open()
        let admitted = try await commit.value
        _ = try await h.coordinator.waitForCompletion(operationID: admitted.operationID, principal: h.principal)
        guard case let .commitLookup(.journaled(found)) = await h.request(body) else {
            Issue.record("Lost first reply must resolve by read-only request identity"); return
        }
        #expect(found.operationID == admitted.operationID)
        #expect(await h.executor.mutations == 1)
    }

    @Test func commitLookupBindsOwnerAndDigestAndSurvivesRestart() async throws {
        let h = try await Harness.make()
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let requestID = UUID()
        let admitted = try await h.commit(id: requestID)
        _ = try await h.coordinator.waitForCompletion(operationID: admitted.operationID, principal: h.principal)
        guard case .failure(.requestIDConflict) = await h.request(.lookupCommit(requestID: requestID,
                planID: UUID(), digest: h.plan.digest)) else { Issue.record("Expected binding conflict"); return }
        let restartedExecutor = FixtureExecutor()
        let restarted = OperationCoordinator(journal: h.journal, planner: FixturePlanner(),
            authorization: FixtureAuthorization(allowed: false), executor: restartedExecutor)
        try await restarted.recover()
        for principal in [h.principal, HelperPrincipal(userID: 501, auditSessionID: 99),
                          HelperPrincipal(userID: 502, auditSessionID: 42)] {
            let connection = UUID()
            try await restarted.opened(connectionID: connection, principal: principal)
            let hello = await restarted.handle(.init(body: .handshake(versions: [HelperProtocolIdentity.version])), connectionID: connection, principal: principal)
            guard case let .handshake(session) = hello.body else { Issue.record("No handshake"); return }
            let lookup = await restarted.handle(.init(sessionID: session.sessionID,
                body: .lookupCommit(requestID: requestID, planID: h.plan.id, digest: h.plan.digest)),
                connectionID: connection, principal: principal)
            if principal == h.principal {
                guard case let .commitLookup(.journaled(found)) = lookup.body else { Issue.record("Lost persisted operation"); return }
                #expect(found.operationID == admitted.operationID)
            } else {
                guard case .commitLookup(.unknown) = lookup.body else { Issue.record("Foreign owner learned operation"); return }
            }
        }
        #expect(await restartedExecutor.mutations == 0)
        #expect(await restartedExecutor.releases == 0)
    }

    @Test func commitLookupReportsDefiniteRejectionAndUnknownAbsence() async throws {
        let h = try await Harness.make(allowed: false)
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let requestID = UUID()
        _ = await h.request(.commit(planID: h.plan.id, digest: h.plan.digest, authorization: Data([1])), id: requestID)
        guard case .commitLookup(.rejected(.authorizationDenied)) = await h.request(.lookupCommit(requestID: requestID,
            planID: h.plan.id, digest: h.plan.digest)) else { Issue.record("Expected definite refusal"); return }
        guard case .commitLookup(.unknown) = await h.request(.lookupCommit(requestID: UUID(),
            planID: h.plan.id, digest: h.plan.digest)) else { Issue.record("Missing request must stay unknown"); return }
        #expect(try await h.journal.load().isEmpty)
        #expect(await h.executor.mutations == 0)
        let restarted = OperationCoordinator(journal: h.journal, planner: FixturePlanner(),
            authorization: FixtureAuthorization(allowed: false), executor: FixtureExecutor())
        try await restarted.recover()
        let connection = UUID()
        try await restarted.opened(connectionID: connection, principal: h.principal)
        let hello = await restarted.handle(.init(body: .handshake(versions: [HelperProtocolIdentity.version])), connectionID: connection, principal: h.principal)
        guard case let .handshake(session) = hello.body else { Issue.record("No handshake"); return }
        let result = await restarted.handle(.init(sessionID: session.sessionID,
            body: .lookupCommit(requestID: requestID, planID: h.plan.id, digest: h.plan.digest)),
            connectionID: connection, principal: h.principal)
        guard case .commitLookup(.unknown) = result.body else {
            Issue.record("A volatile rejection must become unknown after restart"); return
        }
    }

    @Test(arguments: [false, true]) func externalRemovalReleasesOnlyProvenOwnershipWithoutClaimingEject(proven: Bool) async throws {
        let h = try await Harness.make(executor: FixtureExecutor(preserveForMount: true, removalProven: proven))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let admitted = try await h.commit()
        _ = try await h.coordinator.waitForCompletion(operationID: admitted.operationID, principal: h.principal)
        await h.executor.mounted.open()
        _ = await h.request(.mountFreshlyFormatted(operationID: admitted.operationID, authorization: Data([1])))
        _ = try await h.coordinator.waitForCompletion(operationID: admitted.operationID, principal: h.principal)
        _ = await h.request(.reconcileFreshlyFormatted(operationID: admitted.operationID))
        await h.executor.reconciling.wait()
        #expect(await h.coordinator.canQuiesce == false)
        let pending = try #require(await h.journal.load().first)
        #expect(pending.phase == .reconcilingOwned)
        #expect(pending.workerMayExist == true)
        await h.executor.reconciled.open()
        let status = try await h.coordinator.waitForCompletion(operationID: admitted.operationID, principal: h.principal)
        #expect(status.phase == (proven ? .externallyRemoved : .outcomeUnknown))
        #expect(await h.coordinator.canQuiesce == proven)
        let durable = try #require(await h.journal.load().first)
        #expect(durable.workerMayExist == !proven)
        #expect((durable.mount == nil) == proven)
        #expect(!durable.events.contains { $0.phase == .ejectedOwned })
        #expect(await h.executor.ejections == 0)
        let restarted = OperationCoordinator(journal: h.journal, planner: FixturePlanner(),
            authorization: FixtureAuthorization(allowed: true), executor: FixtureExecutor())
        try await restarted.recover()
        #expect(await restarted.canQuiesce == proven)
    }

    @Test(arguments: [false, true]) func qualificationReconciliationRequiresOwnerAndConfirmedCleanup(cleaned: Bool) async throws {
        let gate = Gate()
        let initial = Data(#"{"passed":false,"workerMayExist":true,"normalCleanup":false}"#.utf8)
        let reconciled = try JSONSerialization.data(withJSONObject: ["passed": false, "workerMayExist": false, "normalCleanup": cleaned])
        let h = try await Harness.make(qualifyOwnedImage: { _ in initial }, reconcileOwnedImage: {
            await gate.wait(); return reconciled
        })
        defer { try? FileManager.default.removeItem(at: h.directory) }
        guard case let .ownedImageQualification(start) = await h.request(.beginOwnedImageQualification(authorization: Data([1]))) else {
            Issue.record("Qualification was not admitted"); return
        }
        func finished() async throws -> OwnedImageQualificationStatus {
            for _ in 0..<100 {
                if case let .ownedImageQualification(status) = await h.request(.ownedImageQualificationStatus(jobID: start.jobID)),
                   status.phase != .running { return status }
                try await Task.sleep(for: .milliseconds(2))
            }
            throw HelperFailure.serviceUnavailable
        }
        #expect(try await finished().phase == .outcomeUnknown)
        #expect(await h.coordinator.canQuiesce == false)
        let other = HelperPrincipal(userID: 502, auditSessionID: 99), connection = UUID()
        try await h.coordinator.opened(connectionID: connection, principal: other)
        let hello = await h.coordinator.handle(.init(body: .handshake(versions: [HelperProtocolIdentity.version])), connectionID: connection, principal: other)
        guard case let .handshake(session) = hello.body else { Issue.record("Missing fixture handshake"); return }
        let denied = await h.coordinator.handle(.init(sessionID: session.sessionID,
            body: .reconcileOwnedImageQualification(jobID: start.jobID)), connectionID: connection, principal: other)
        guard case .failure(.operationNotFound) = denied.body else { Issue.record("Foreign principal reconciled another job"); return }
        _ = await h.request(.reconcileOwnedImageQualification(jobID: start.jobID))
        #expect(await h.coordinator.canQuiesce == false)
        await gate.open()
        #expect(try await finished().phase == (cleaned ? .failed : .outcomeUnknown))
        #expect(await h.coordinator.canQuiesce == cleaned)
        #expect(await h.executor.mutations == 0)
        #expect(try await h.journal.load().isEmpty)
    }

    @Test func writableLifetimeIsDurableAndBlocksMaintenanceAcrossRestart() async throws {
        let h = try await Harness.make(executor: FixtureExecutor(preserveForMount: true))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let accepted = try await h.commit()
        _ = try await h.coordinator.waitForCompletion(operationID: accepted.operationID, principal: h.principal)
        #expect(await h.coordinator.canQuiesce == false)
        guard case .failure(.operationBusy) = await h.request(.beginMaintenance) else {
            Issue.record("A retained fresh media pin must block unregister"); return
        }
        _ = await h.request(.mountFreshlyFormatted(operationID: accepted.operationID, authorization: Data([1])))
        await h.executor.mounting.wait()
        let launching = try #require(await h.journal.load().first)
        #expect(launching.phase == .mountingWritable)
        #expect(launching.workerMayExist == true)
        #expect(launching.mount == nil)
        await h.coordinator.disconnected(connectionID: h.connection)
        await h.executor.mounted.open()
        let final = try await h.coordinator.waitForCompletion(operationID: accepted.operationID, principal: h.principal)
        #expect(final.phase == .mountedWritable)
        #expect(final.mount?.ownerUserID == h.principal.userID)
        let restarted = OperationCoordinator(journal: h.journal, planner: FixturePlanner(),
            authorization: FixtureAuthorization(allowed: true), executor: FixtureExecutor())
        try await restarted.recover()
        #expect(await restarted.canQuiesce == false)
        let unknown = try await restarted.waitForCompletion(operationID: accepted.operationID, principal: h.principal)
        #expect(unknown.phase == .outcomeUnknown)
    }

    @Test func authorizationSmokeHasNoOperationSideEffects() async throws {
        let h = try await Harness.make()
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let response = await h.request(.checkFormatAuthorization(Data([1])))
        guard case .authorizationVerified = response else { Issue.record("Expected verified right"); return }
        #expect(try await h.journal.load().isEmpty)
        #expect(await h.executor.mutations == 0)
    }

    @Test func rateLimitSurvivesReconnectAndIncludesHandshake() async throws {
        let h = try await Harness.make()
        defer { try? FileManager.default.removeItem(at: h.directory) }
        for _ in 0..<TransportLimits.requestsPerMinute {
            _ = await h.coordinator.handle(.init(body: .handshake(versions: [HelperProtocolIdentity.version])), connectionID: h.connection, principal: h.principal)
        }
        await h.coordinator.disconnected(connectionID: h.connection)
        let connection = UUID()
        try await h.coordinator.opened(connectionID: connection, principal: h.principal)
        let response = await h.coordinator.handle(.init(body: .handshake(versions: [HelperProtocolIdentity.version])), connectionID: connection, principal: h.principal)
        guard case let .failure(error) = response.body else { Issue.record("Expected retained principal limit"); return }
        #expect(error == .limitExceeded)
    }

    @Test func unpersistedSuccessIsNeverPublished() async throws {
        let journal = ControlledJournal()
        let h = try await Harness.make(journalOverride: journal)
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let accepted = try await h.commit()
        await journal.finalSaveStarted.wait()
        guard case let .status(beforeSave) = await h.request(.status(operationID: accepted.operationID, afterSequence: 0)) else {
            Issue.record("Expected durable snapshot"); await journal.finishFinalSave.open(); return
        }
        #expect(beforeSave.phase == .verifying)
        #expect(!beforeSave.events.contains { $0.phase == .succeeded })
        await journal.finishFinalSave.open()
        await #expect(throws: HelperFailure.persistenceFailure) {
            try await h.coordinator.waitForCompletion(operationID: accepted.operationID, principal: h.principal)
        }
        #expect(await h.coordinator.canQuiesce == false)
        guard case let .failure(error) = await h.request(.status(operationID: accepted.operationID, afterSequence: 0)) else {
            Issue.record("Expected persistence failure after failed durable completion"); return
        }
        #expect(error == .persistenceFailure)
    }

    @Test func closedConnectionCannotRecreateSessionWithLateHandshake() async throws {
        let h = try await Harness.make()
        defer { try? FileManager.default.removeItem(at: h.directory) }
        await h.coordinator.disconnected(connectionID: h.connection)
        let response = await h.coordinator.handle(.init(body: .handshake(versions: [HelperProtocolIdentity.version])), connectionID: h.connection,
                                                   principal: h.principal)
        guard case let .failure(error) = response.body else { Issue.record("Expected stale connection denial"); return }
        #expect(error == .unauthorizedSession)
    }

    @Test func expiredAndCrossSessionPlansAreRejected() async throws {
        let h = try await Harness.make()
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let secondConnection = UUID()
        try await h.coordinator.opened(connectionID: secondConnection, principal: h.principal)
        let hello = await h.coordinator.handle(.init(body: .handshake(versions: [HelperProtocolIdentity.version])), connectionID: secondConnection, principal: h.principal)
        guard case let .handshake(session) = hello.body else { Issue.record("Expected handshake"); return }
        let cross = await h.coordinator.handle(.init(sessionID: session.sessionID,
            body: .commit(planID: h.plan.id, digest: h.plan.digest, authorization: Data([1]))),
            connectionID: secondConnection, principal: h.principal)
        guard case let .failure(crossError) = cross.body else { Issue.record("Expected session binding"); return }
        #expect(crossError == .planMismatch)
        let old = await h.coordinator.handle(.init(sessionID: h.sessionID, body: .prepareFormat(h.plan.draft)),
            connectionID: h.connection, principal: h.principal, now: Date().addingTimeInterval(-61))
        guard case let .prepared(expired) = old.body else { Issue.record("Expected old fixture plan"); return }
        let result = await h.request(.commit(planID: expired.id, digest: expired.digest, authorization: Data([1])))
        guard case let .failure(error) = result else { Issue.record("Expected expiry"); return }
        #expect(error == .planExpired)
        #expect(await h.executor.mutations == 0)
    }

    @Test func malformedAuthorizationExternalFormsFailWithoutUI() async {
        for count in [0, 31, 32, 33] {
            await #expect(throws: HelperFailure.authorizationDenied) {
                try await ScopedAuthorization().authorizeFormat(externalForm: Data(repeating: 0, count: count))
            }
        }
    }

    @Test func authorizationRefusalNeverAdmitsOrMutates() async throws {
        let h = try await Harness.make(allowed: false)
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let result = await h.request(.commit(planID: h.plan.id, digest: h.plan.digest, authorization: Data([1])))
        guard case let .failure(error) = result else { Issue.record("Expected refusal"); return }
        #expect(error == .authorizationDenied)
        #expect(try await h.journal.load().isEmpty)
        #expect(await h.executor.mutations == 0)
    }

    @Test func cancellationRemainsPendingThroughOwnedCleanup() async throws {
        let h = try await Harness.make(executor: FixtureExecutor(blockPrepare: true, blockRelease: true))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let accepted = try await h.commit()
        await h.executor.preparing.wait()
        guard case let .status(pending) = await h.request(.cancel(operationID: accepted.operationID)) else {
            Issue.record("Expected pending status"); return
        }
        #expect(pending.phase == .cancellationPending)
        #expect(await h.coordinator.canQuiesce == false)
        await h.executor.prepared.open()
        await h.executor.releasing.wait()
        guard case let .status(cleaning) = await h.request(.status(operationID: accepted.operationID, afterSequence: 0)) else {
            Issue.record("Expected status"); return
        }
        #expect(cleaning.phase == .cancellationPending)
        await h.executor.released.open()
        let final = try await h.coordinator.waitForCompletion(operationID: accepted.operationID, principal: h.principal)
        #expect(final.phase == .cancelledBeforeMutation)
        #expect(final.mutationMayHaveBegun == false)
        #expect(await h.executor.mutations == 0)
        #expect(await h.executor.releases == 1)
    }

    @Test func durableBoundaryPrecedesMutationAndRejectsCancellation() async throws {
        let h = try await Harness.make(executor: FixtureExecutor(blockMutation: true))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let accepted = try await h.commit()
        await h.executor.mutating.wait()
        let persisted = try #require(await h.journal.load().first)
        #expect(persisted.phase == .mutating)
        #expect(persisted.mutationMayHaveBegun)
        guard case let .failure(error) = await h.request(.cancel(operationID: accepted.operationID)) else {
            Issue.record("Expected cancellation refusal"); return
        }
        #expect(error == .cannotSafelyCancel)
        await h.executor.mutated.open()
        let final = try await h.coordinator.waitForCompletion(operationID: accepted.operationID, principal: h.principal)
        #expect(final.phase == .succeeded)
        #expect(await h.executor.releases == 1)
    }

    @Test func retryAndDisconnectDoNotExecuteTwice() async throws {
        let h = try await Harness.make(executor: FixtureExecutor(blockMutation: true))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let requestID = UUID()
        let first = try await h.commit(id: requestID)
        #expect(first.planDigest == h.plan.digest)
        await h.executor.mutating.wait()
        let second = try await h.commit(id: requestID)
        #expect(first.operationID == second.operationID)
        let conflicting = await h.request(.commit(planID: UUID(), digest: h.plan.digest, authorization: Data([1])), id: requestID)
        guard case let .failure(error) = conflicting else { Issue.record("Expected conflict"); return }
        #expect(error == .requestIDConflict)
        await h.coordinator.disconnected(connectionID: h.connection)
        await h.executor.mutated.open()
        let final = try await h.coordinator.waitForCompletion(operationID: first.operationID, principal: h.principal)
        #expect(final.phase == .succeeded)
        #expect(await h.executor.mutations == 1)
        await #expect(throws: HelperFailure.operationNotFound) {
            try await h.coordinator.waitForCompletion(operationID: first.operationID,
                                                     principal: .init(userID: 501, auditSessionID: 43))
        }
    }

    @Test func replacedTargetDuringPreparationNeverMutates() async throws {
        let h = try await Harness.make(executor: FixtureExecutor(blockPrepare: true))
        defer { try? FileManager.default.removeItem(at: h.directory) }
        let accepted = try await h.commit()
        await h.executor.preparing.wait()
        await h.planner.setChanged()
        await h.executor.prepared.open()
        let final = try await h.coordinator.waitForCompletion(operationID: accepted.operationID, principal: h.principal)
        #expect(final.phase == .failedBeforeMutation)
        #expect(await h.executor.mutations == 0)
    }

    @Test func restartRecordsUncertaintyWithoutReplay() async throws {
        let h = try await Harness.make()
        defer { try? FileManager.default.removeItem(at: h.directory) }
        var record = JournalRecord(operationID: UUID(), requestID: UUID(), principal: h.principal,
                                   canonicalDigest: "fixture", plan: h.plan, date: Date())
        record.transition(to: .mutating, at: Date())
        try await h.journal.save(record)
        let restartedExecutor = FixtureExecutor()
        let restarted = OperationCoordinator(journal: h.journal, planner: FixturePlanner(),
            authorization: FixtureAuthorization(allowed: true), executor: restartedExecutor)
        try await restarted.recover()
        let recovered = try await restarted.waitForCompletion(operationID: record.operationID, principal: h.principal)
        #expect(recovered.phase == .outcomeUnknown)
        #expect(recovered.mutationMayHaveBegun)
        #expect(await restartedExecutor.mutations == 0)
        #expect(await restartedExecutor.releases == 0)
    }

    @Test func journalRejectsSymlinkLeaf() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("macntfs-symlink-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createSymbolicLink(atPath: directory.appendingPathComponent("operations.sqlite").path,
                                                  withDestinationPath: directory.appendingPathComponent("replacement").path)
        await #expect(throws: HelperFailure.persistenceFailure) { try await OperationJournal.fixture(directory: directory) }
    }
}
