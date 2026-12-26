import DiskDomain
import Foundation
import OperationContracts
import Testing

private func automaticFreshPlan() -> PreparedOperation {
    let epoch = UUID()
    let target = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                              bsdName: "disk20", registryEntryID: 42)
    let draft = FormatDraft(target: target, scope: .wholeDisk, filesystem: .ntfs, scheme: .gpt, label: "Example")
    return PreparedOperation(id: UUID(), requestID: UUID(), clientSessionID: UUID(), helperEpoch: epoch,
        draft: draft, topologyRevision: 1, affectedIdentities: [target],
        providerBuild: ProviderBuildIdentity(identifier: "fixture", version: "1", digest: String(repeating: "a", count: 64)),
        createdAt: Date(), expiresAt: Date().addingTimeInterval(60)).withDigest(String(repeating: "b", count: 64))
}

private func automaticFreshStatus(plan: PreparedOperation, operationID: UUID,
                                  phase: HelperOperationPhase = .succeeded, mutated: Bool = true,
                                  digest: String? = nil, mount: MountIdentity? = nil) -> HelperOperationStatus {
    HelperOperationStatus(operationID: operationID, phase: phase, latestSequence: 5,
                          mutationMayHaveBegun: mutated, eventGap: false, events: [], mount: mount,
                          planDigest: digest ?? plan.digest)
}

@Test func freshAutomountConsumesSuccessfulLiveConsentOnlyOnce() {
    let plan = automaticFreshPlan(), operation = UUID()
    var intent = FreshFormatAutomountIntent(plan: plan, acceptedOperationID: operation, enabled: true)
    let status = automaticFreshStatus(plan: plan, operationID: operation)
    let first = intent.consume(status: status, sessionID: plan.clientSessionID,
                               helperEpoch: plan.helperEpoch, permitsOperation: true)
    let repeated = intent.consume(status: status, sessionID: plan.clientSessionID,
                                  helperEpoch: plan.helperEpoch, permitsOperation: true)
    #expect(first)
    #expect(!repeated)
}

@Test(arguments: [HelperOperationPhase.outcomeUnknown, .failedAfterMutation, .failedBeforeMutation,
                   .cancelledBeforeMutation, .mountedWritable, .accepted, .verifying])
func freshAutomountNeverFollowsAnUnverifiedOrUncertainFormat(_ phase: HelperOperationPhase) {
    let plan = automaticFreshPlan(), operation = UUID()
    var intent = FreshFormatAutomountIntent(plan: plan, acceptedOperationID: operation, enabled: true)
    let denied = intent.consume(status: automaticFreshStatus(plan: plan, operationID: operation, phase: phase),
                                sessionID: plan.clientSessionID, helperEpoch: plan.helperEpoch, permitsOperation: true)
    let later = intent.consume(status: automaticFreshStatus(plan: plan, operationID: operation),
                               sessionID: plan.clientSessionID, helperEpoch: plan.helperEpoch, permitsOperation: true)
    #expect(!denied)
    #expect(!later)
}

@Test func freshAutomountRejectsChangedSessionEpochPlanOperationAndRevokedAdmission() {
    let plan = automaticFreshPlan(), operation = UUID()
    let good = automaticFreshStatus(plan: plan, operationID: operation)
    let mount = MountIdentity(mountID: UUID(), generation: 1, disk: plan.draft.target,
                              filesystemID: "1:2", mountPath: "/Volumes/Example", accessMode: .readWrite)
    let cases: [(HelperOperationStatus, UUID?, UUID?, Bool, Bool)] = [
        (good, UUID(), plan.helperEpoch, true, true),
        (good, plan.clientSessionID, UUID(), true, true),
        (good, nil, plan.helperEpoch, true, true),
        (good, plan.clientSessionID, nil, true, true),
        (good, plan.clientSessionID, plan.helperEpoch, false, true),
        (good, plan.clientSessionID, plan.helperEpoch, true, false),
        (automaticFreshStatus(plan: plan, operationID: UUID()), plan.clientSessionID, plan.helperEpoch, true, true),
        (automaticFreshStatus(plan: plan, operationID: operation, mutated: false), plan.clientSessionID, plan.helperEpoch, true, true),
        (automaticFreshStatus(plan: plan, operationID: operation, digest: "changed"), plan.clientSessionID, plan.helperEpoch, true, true),
        (automaticFreshStatus(plan: plan, operationID: operation, mount: mount), plan.clientSessionID, plan.helperEpoch, true, true)
    ]
    for (status, session, epoch, permits, enabled) in cases {
        var intent = FreshFormatAutomountIntent(plan: plan, acceptedOperationID: operation, enabled: enabled)
        let result = intent.consume(status: status, sessionID: session, helperEpoch: epoch, permitsOperation: permits)
        #expect(!result)
    }
}
