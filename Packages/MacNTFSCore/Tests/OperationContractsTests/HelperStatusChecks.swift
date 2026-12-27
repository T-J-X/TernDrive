import DiskDomain
import Foundation
import OperationContracts
import Testing

struct HelperStatusChecks {
    private let id = UUID()
    private let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1,
                                    bsdName: "disk42s1", registryEntryID: 42)

    private func mount(_ id: UUID, path: String = "/Volumes/Café") -> MountIdentity {
        .init(mountID: id, generation: 2, disk: disk, filesystemID: "123:4",
              mountPath: path, accessMode: .readWrite, ownerUserID: 501)
    }

    private func status(_ mount: MountIdentity?, sequence: UInt64 = 9, phase: HelperOperationPhase = .mountedWritable,
                        mutated: Bool = true, operation: UUID? = nil, digest: String = "plan",
                        gap: Bool = false, events: [HelperOperationEvent] = []) -> HelperOperationStatus {
        .init(operationID: operation ?? id, phase: phase, latestSequence: sequence,
              mutationMayHaveBegun: mutated, eventGap: gap, events: events, mount: mount, planDigest: digest)
    }

    @Test func aDifferentEventWindowDoesNotChangeTheAcceptedState() {
        let volume = mount(UUID())
        let all = status(volume, gap: true, events: [.init(sequence: 9, phase: .mountedWritable,
                                                           date: Date(timeIntervalSince1970: 1))])
        let latest = status(volume)
        #expect(latest.isConsistentUpdate(of: all))
        #expect(all.isConsistentUpdate(of: latest))
    }

    @Test func theSameSequenceCannotReplaceStateOrAByteExactMount() {
        let instance = UUID()
        let volume = mount(instance), previous = status(volume)
        for other in [status(nil), status(mount(UUID())), status(mount(instance, path: "/Volumes/Cafe\u{301}")),
                      status(volume, phase: .outcomeUnknown), status(volume, mutated: false)] {
            #expect(!other.isConsistentUpdate(of: previous))
        }
    }

    @Test func aNewSequenceMustStillBelongToTheOriginalOperation() {
        let previous = status(mount(UUID()))
        #expect(!status(previous.mount, sequence: 8).isConsistentUpdate(of: previous))
        #expect(!status(previous.mount, sequence: 10, operation: UUID()).isConsistentUpdate(of: previous))
        #expect(!status(previous.mount, sequence: 10, digest: "another").isConsistentUpdate(of: previous))
        #expect(!status(previous.mount, sequence: 10, mutated: false).isConsistentUpdate(of: previous))
        #expect(status(nil, sequence: 10, phase: .externallyRemoved).isConsistentUpdate(of: previous))
    }

    @Test func existingMountRepliesMustBelongToTheRequestAndKnownOperation() {
        let request = UUID(), intent = ExistingVolumeMountIntent(target: disk, filesystem: .ntfs, access: .readWrite)
        let reply = ExistingVolumeMountStatus(operationID: id, requestID: request, intent: intent, phase: .mounted,
                                              mutationMayHaveBegun: true, sequence: 7, mount: mount(UUID()))
        #expect(reply.matches(requestID: request, intent: intent, operationID: nil))
        #expect(reply.matches(requestID: request, intent: intent, operationID: id))
        #expect(!reply.matches(requestID: UUID(), intent: intent, operationID: nil))
        #expect(!reply.matches(requestID: request, intent: intent, operationID: UUID()))
        let readOnly = ExistingVolumeMountIntent(target: disk, filesystem: .ntfs, access: .readOnly)
        #expect(!reply.matches(requestID: request, intent: readOnly, operationID: id))
        let mismatched = ExistingVolumeMountStatus(operationID: id, requestID: request, intent: readOnly,
            phase: .mounted, mutationMayHaveBegun: true, sequence: 7, mount: reply.mount)
        #expect(!mismatched.matches(requestID: request, intent: readOnly, operationID: id))
    }

    @Test func aFinderReplyIncludesFailureAndMutationEvidence() {
        let request = UUID(), intent = ExistingVolumeMountIntent(target: disk, filesystem: .ntfs, access: .readWrite)
        let volume = mount(UUID())
        func reply(mutated: Bool = true, failure: HelperFailure? = nil) -> ExistingVolumeMountStatus {
            .init(operationID: id, requestID: request, intent: intent, phase: .mounted,
                  mutationMayHaveBegun: mutated, sequence: 7, mount: volume, failure: failure)
        }
        #expect(reply() == reply())
        #expect(reply() != reply(mutated: false))
        #expect(reply() != reply(failure: .outcomeUnknown))
    }
}
