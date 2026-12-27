import DiskDomain
import Foundation
import Testing
@testable import TransferKit

/// In-memory observations only. Filesystem IDs are opaque to the registry.
struct MountRegistrationChecks {
    private func mount(_ path: String = "/Volumes/Café", id: UUID = UUID(), fsid: String = "8:1",
                       disk: DiskIdentity? = nil, generation: UInt64 = 1, owner: UInt32 = 501,
                       access: MountAccessMode = .readWrite) -> MountIdentity {
        let identity = disk ?? DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "fixture")
        return MountIdentity(mountID: id, generation: generation, disk: identity, filesystemID: fsid,
                             mountPath: path, accessMode: access, ownerUserID: owner)
    }

    @Test func newHelperBindingRevokesOnlyOneMountAndCannotBeReplayed() throws {
        let registry = TransferMountRegistry()
        let first = mount(), second = mount("/Volumes/Two", fsid: "8:2")
        registry.update([first, second])
        let old = try #require(registry.registration(for: first))
        let unchanged = try #require(registry.registration(for: second))
        registry.update([second, first], revoking: [first])
        #expect(!old.isCurrent(in: registry))
        #expect(unchanged.isCurrent(in: registry))
        let replacement = try #require(registry.registration(for: first))
        #expect(replacement != old)
        #expect(replacement.mount == old.mount)
        #expect(replacement.isCurrent(in: registry))
        let otherRegistry = TransferMountRegistry()
        otherRegistry.update([first])
        #expect(!replacement.isCurrent(in: otherRegistry))
        registry.update([])
        registry.update([first])
        #expect(!replacement.isCurrent(in: registry))
        #expect(!old.isCurrent(in: registry))
    }

    @Test func staleDeliveryKeepsOnlyCorrectlyBoundPartialOrCancelledEvidence() {
        let job = UUID(), destination = mount()
        func result(cancelled: Bool = false, failed: Int = 0, skipped: Int = 0) -> TransferReceipt {
            TransferReceipt(jobID: job, destination: destination, copiedFiles: 1, skippedItems: skipped,
                failedItems: failed, bytesCopied: 12, cancelled: cancelled, recentItems: [], itemCount: 1 + failed + skipped,
                journalURL: URL(filePath: "/fixture-only/no-output", directoryHint: .notDirectory), cleanupDeferred: [])
        }
        #expect(result().matches(jobID: job, destination: destination, selectionCurrent: true))
        #expect(!result().matches(jobID: job, destination: destination, selectionCurrent: false))
        for partial in [result(cancelled: true), result(failed: 1), result(skipped: 1)] {
            #expect(partial.matches(jobID: job, destination: destination, selectionCurrent: false))
            #expect(!partial.matches(jobID: UUID(), destination: destination, selectionCurrent: true))
            #expect(!partial.matches(jobID: job, destination: mount(), selectionCurrent: true))
        }
    }

    @Test func unchangedRefreshAndUnrelatedRemovalKeepOnlyContinuousRegistrations() throws {
        let registry = TransferMountRegistry()
        let first = mount(), other = mount("/fixture-only/output", fsid: "FAKE FSID")
        #expect(registry.registration(for: first) == nil)
        registry.update([first, other])
        let original = try #require(registry.registration(for: first))
        let stable = try #require(registry.registration(for: other))
        #expect(original != stable)
        registry.update([other, first])
        #expect(registry.registration(for: first) == original)
        registry.update([other])
        #expect(!registry.contains(first))
        #expect(registry.registration(for: first) == nil)
        registry.update([first, other])
        let restored = try #require(registry.registration(for: first))
        #expect(restored != original)
        #expect(registry.registration(for: other) == stable)
        #expect(registry.contains(other))
    }

    @Test func identityChangesEndThePriorRegistrationEvenWhenTheOriginalReturns() throws {
        let registry = TransferMountRegistry()
        let original = mount()
        let id = original.mountID, disk = original.disk
        registry.update([original])
        for replacement in [mount(disk: disk), mount(id: id), mount(id: id, disk: disk, generation: 2),
                            mount(id: id, disk: disk, owner: 502), mount(id: id, disk: disk, access: .readOnly),
                            mount(id: id, fsid: "-1:-1", disk: disk), mount("/Volumes/Cafe\u{301}", id: id, disk: disk)] {
            let before = try #require(registry.registration(for: original))
            registry.update([replacement])
            #expect(!registry.contains(original))
            let changed = try #require(registry.registration(for: replacement))
            #expect(changed != before)
            registry.update([original])
            let after = try #require(registry.registration(for: original))
            #expect(after != before)
            #expect(after != changed)
        }
    }

    @Test func ambiguousClaimsRevokeBothEntriesWithoutDisturbingOtherMounts() throws {
        let registry = TransferMountRegistry()
        let first = mount(), other = mount("/Volumes/Other", fsid: "9:1")
        registry.update([first, other])
        let stable = try #require(registry.registration(for: other))
        for shadow in [first, mount("/Volumes/Cafe\u{301}", fsid: "8:2"),
                       mount("/Volumes/Shadow", id: first.mountID, fsid: "8:2"),
                       mount("/Volumes/Shadow", fsid: first.filesystemID)] {
            let before = try #require(registry.registration(for: first))
            registry.update([shadow, other, first])
            for denied in [first, shadow] {
                #expect(!registry.contains(denied))
                #expect(registry.registration(for: denied) == nil)
            }
            registry.update([first, other])
            let after = try #require(registry.registration(for: first))
            #expect(after != before)
            #expect(registry.registration(for: other) == stable)
        }
    }

    @Test func overlappingConflictsAreCountedBeforeAnyFiltering() {
        let registry = TransferMountRegistry()
        let first = mount()
        let middle = mount(first.mountPath, fsid: "8:2")
        let last = mount("/Volumes/Last", fsid: middle.filesystemID)
        registry.update([first, middle, last])
        #expect(!registry.contains(first))
        #expect(!registry.contains(middle))
        #expect(!registry.contains(last))
    }
}
