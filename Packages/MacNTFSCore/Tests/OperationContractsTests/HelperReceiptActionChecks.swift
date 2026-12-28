import DiskDomain
import Foundation
import OperationContracts
import Testing

/// Values only. No helper, authorization prompts, storage or mounts.
struct HelperReceiptActionChecks {
    private let operation = UUID(), request = UUID(), observation = UUID(), restoredSession = UUID()
    private let plan: PreparedOperation

    init() {
        let epoch = UUID(), now = Date(timeIntervalSince1970: 1_800_000_000)
        let target = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                                  bsdName: "disk42", registryEntryID: 42)
        plan = PreparedOperation(id: UUID(), requestID: UUID(), clientSessionID: UUID(), helperEpoch: epoch,
            draft: FormatDraft(target: target, scope: .wholeDisk, filesystem: .ntfs, scheme: .gpt, label: "Fixture"),
            topologyRevision: 3, affectedIdentities: [target],
            providerBuild: ProviderBuildIdentity(identifier: "fixture", version: "1", digest: "fixture"),
            createdAt: now, expiresAt: now.addingTimeInterval(60), digest: "bound")
    }

    private func handshake(_ session: UUID, epoch: UUID? = nil, available: Bool = true) -> HelperHandshake {
        .init(version: HelperProtocolIdentity.version, sessionID: session, helperEpoch: epoch ?? plan.helperEpoch,
              mutationAvailable: available)
    }

    private func status(_ phase: HelperOperationPhase = .succeeded, sequence: UInt64 = 4, mount: MountIdentity? = nil,
                        operationID: UUID? = nil, digest: String = "bound", mutated: Bool = true,
                        gap: Bool = false) -> HelperOperationStatus {
        .init(operationID: operationID ?? operation, phase: phase, latestSequence: sequence,
              mutationMayHaveBegun: mutated, eventGap: gap, events: [], mount: mount, planDigest: digest)
    }

    private func action(_ value: HelperOperationStatus?, session: UUID? = nil, requestID: UUID? = nil,
                        generation: UUID? = nil) -> HelperReceiptAction? {
        let active = session ?? restoredSession
        return .init(plan: plan, requestID: requestID ?? request, status: value, handshake: handshake(active),
                     sessionID: active, observation: generation ?? observation)
    }

    @Test func aRecoveredReceiptBindsToItsVerifyingSessionOnly() throws {
        let prior = try #require(action(status()))
        #expect(prior.canMount && prior.canEject)
        #expect(prior.matches(action(status(gap: true))))
        #expect(!prior.matches(action(status(), session: plan.clientSessionID)))
        #expect(!prior.matches(action(status(), generation: UUID())))
        #expect(!prior.matches(action(status(), requestID: UUID())))
        #expect(!prior.matches(action(status(operationID: UUID()))))
        #expect(!prior.matches(action(status(sequence: 5))))
        #expect(!prior.matches(action(status(.outcomeUnknown))))
        #expect(!prior.matches(action(status(mutated: false))))
        #expect(!prior.matches(nil))
    }

    @Test func staleAuthenticationOrIncompleteJournalCannotStartARequest() {
        func admitted(_ handshake: HelperHandshake?, _ session: UUID?) -> Bool {
            HelperReceiptAction(plan: plan, requestID: request, status: status(), handshake: handshake,
                sessionID: session, observation: observation) != nil
        }
        #expect(!admitted(nil, restoredSession))
        #expect(!admitted(handshake(restoredSession), nil))
        #expect(!admitted(handshake(restoredSession), UUID()))
        #expect(!admitted(handshake(restoredSession, epoch: UUID()), restoredSession))
        #expect(action(nil) == nil)
        #expect(action(status(sequence: 0)) == nil)
        #expect(action(status(digest: "other")) == nil)
        #expect(action(status(mutated: false))?.canMount == false)
    }

    @Test func contradictoryPhasesCannotBeginAnEjectReview() {
        let readOnly = MountIdentity(mountID: UUID(), generation: 1, disk: plan.draft.target,
            filesystemID: "42:1", mountPath: "/Volumes/Test", accessMode: .readOnly, ownerUserID: 501)
        let malformed = MountIdentity(mountID: UUID(), generation: 0, disk: plan.draft.target,
            filesystemID: "42:1", mountPath: "/Volumes/Test", accessMode: .readWrite, ownerUserID: 501)
        for invalid in [status(mutated: false), status(.mountedWritable), status(.succeeded, mount: readOnly),
                        status(.mountedWritable, mount: readOnly), status(.mountedWritable, mount: malformed),
                        status(.failedAfterMutation, mutated: false), status(.cancellationPending),
                        status(.unmountingOwned)] {
            #expect(action(invalid)?.canEject == false)
        }
        #expect(action(status(.outcomeUnknown, mutated: false))?.canEject == true)
        #expect(action(status(.unmountedOwned))?.canEject == true)
    }

    @Test func aChangedMountDuringCopyDrainInvalidatesTheReview() throws {
        let id = UUID()
        func mount(_ path: String) -> MountIdentity {
            .init(mountID: id, generation: 1, disk: plan.draft.target, filesystemID: "42:1",
                  mountPath: path, accessMode: .readWrite, ownerUserID: 501)
        }
        let selected = mount("/Volumes/Café")
        let prior = try #require(action(status(.mountedWritable, mount: selected)))
        #expect(!prior.canMount && prior.canEject)
        #expect(!prior.matches(action(status(.mountedWritable, mount: mount("/Volumes/Cafe\u{301}")))))
        #expect(!prior.matches(action(status(.mountedWritable))))
        #expect(!prior.matches(action(status(.mountedWritable, sequence: 5, mount: selected))))
        #expect(!prior.confirmsEjection(after: status(.unmountingOwned, sequence: 5),
                                       current: action(status(.ejectedOwned, sequence: 6))))
    }

    @Test func aCompletedEjectRequiresTheSameLiveRequestAndNewerJournalEvidence() throws {
        let start = try #require(action(status()))
        let reply = status(.unmountingOwned, sequence: 5)
        let final = status(.ejectedOwned, sequence: 6)
        #expect(start.confirmsEjection(after: reply, current: action(final)))
        #expect(!start.confirmsEjection(after: final, current: action(final)))
        #expect(!start.confirmsEjection(after: status(.unmountingOwned), current: action(final)))
        #expect(!start.confirmsEjection(after: status(.unmountingOwned, sequence: 5, operationID: UUID()),
                                       current: action(final)))
        for late in [action(final, session: UUID()), action(final, generation: UUID()),
                     action(final, requestID: UUID()), action(status(.ejectedOwned, sequence: 5)),
                     action(status(.ejectedOwned, sequence: 6, mutated: false)),
                     action(status(.ejectedOwned, sequence: 6, operationID: UUID())),
                     action(status(.unmountedOwned, sequence: 6)), action(status(.externallyRemoved, sequence: 6)),
                     action(status(.outcomeUnknown, sequence: 6)), nil] {
            #expect(!start.confirmsEjection(after: reply, current: late))
        }
        #expect(action(final)?.canEject == false)
        #expect(action(status(.externallyRemoved))?.canEject == false)
    }

    @Test func freshConsentIsRecheckedBeforePromptAfterPromptAndAfterSavingIntent() {
        let session = plan.clientSessionID
        func refusal(_ active: UUID?, epoch: UUID? = nil, current: Bool = true,
                     permits: Bool = true, available: Bool = true, now: Date? = nil) -> HelperFailure? {
            HelperReceiptAction.refusalBeforeCommit(plan, handshake: handshake(session, epoch: epoch, available: available),
                sessionID: active, observationCurrent: current, permitsOperation: permits, now: now ?? plan.createdAt)
        }
        #expect(refusal(session) == nil)
        #expect(refusal(nil) == .unauthorizedSession)
        #expect(refusal(restoredSession) == .unauthorizedSession)
        #expect(refusal(session, epoch: UUID()) == .unauthorizedSession)
        #expect(refusal(session, now: plan.createdAt.addingTimeInterval(-1)) == .planExpired)
        #expect(refusal(session, now: plan.expiresAt) == .planExpired)
        #expect(refusal(session, current: false) == .targetChanged)
        #expect(refusal(session, permits: false) == .operationBusy)
        #expect(refusal(session, available: false) == .operationBusy)
    }
}
