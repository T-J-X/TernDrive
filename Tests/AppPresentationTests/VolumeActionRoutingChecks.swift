import DiskDomain
import Foundation
import Testing
import TransferKit
@testable import TernDrive

/// No device, helper, workspace, or filesystem access. The two namespaces
/// deliberately disagree about mount IDs, epochs, generations and attachments.
struct VolumeActionRoutingChecks {
    private let app = UUID()
    private let helper = UUID()
    private let volumeID = UUID()
    private let parentID = UUID()
    private let instance = UUID()
    private let operation = UUID()
    private let provider = ProviderBuildIdentity(identifier: "test", version: "test", digest: "test")

    private func disk(_ epoch: UUID, whole: Bool = false, registry: UInt64? = nil, name: String? = nil) -> DiskIdentity {
        DiskIdentity(helperEpoch: epoch, attachmentID: epoch == app ? (whole ? parentID : volumeID) : UUID(),
            generation: epoch == app ? 1 : 7, bsdName: name ?? (whole ? "disk80" : "disk80s1"),
            registryEntryID: registry ?? (whole ? 800 : 801))
    }

    private func mount(_ epoch: UUID, id: UUID? = nil, path: String = "/Volumes/Café",
                       registry: UInt64? = nil, name: String? = nil, fsid: String = "123:1",
                       access: MountAccessMode = .readWrite, owner: UInt32? = 501) -> MountIdentity {
        MountIdentity(mountID: id ?? (epoch == app ? instance : UUID()), generation: epoch == app ? 2 : 8,
            disk: disk(epoch, registry: registry, name: name), filesystemID: fsid,
            mountPath: path, accessMode: access, ownerUserID: owner)
    }

    private func node(_ mount: MountIdentity, filesystem: FilesystemKind = .ntfs) -> DiskSnapshot {
        DiskSnapshot(identity: mount.disk, displayName: "Fixture", kind: .partition, parentIDs: [parentID],
            volume: VolumeSnapshot(filesystem: filesystem, label: "Fixture", mount: mount), topologyComplete: true)
    }

    private func existingTarget(_ filesystem: FilesystemKind, observed: MountIdentity?) -> (ExistingMountTarget, CatalogSnapshot) {
        let drive = DiskSnapshot(identity: disk(app, whole: true), displayName: "Fixture", kind: .physical,
            isInternal: false, isWritable: true, topologyComplete: true)
        let volume = DiskSnapshot(identity: disk(app), displayName: "Data", kind: .partition, parentIDs: [drive.id],
            isInternal: false, isWritable: true,
            volume: .init(filesystem: filesystem, mount: observed, health: .clean, encryption: .none), topologyComplete: true)
        let catalog = CatalogSnapshot(revision: 1, disks: [drive, volume], protectionComplete: true, observationsCurrent: true)
        let candidate = ExistingProviderMountPolicy.candidate(for: volume.identity, in: catalog, qualifiedFilesystems: [filesystem])
        return (ExistingMountTarget(disk: volume, candidate: candidate), catalog)
    }

    @Test func manualMountDistinguishesQualifiedNTFSSwitchFromAlreadyMountedVolumes() {
        let readOnly = mount(app, access: .readOnly)
        let (target, catalog) = existingTarget(.ntfs, observed: readOnly)
        let replacement = target.readiness(in: catalog, qualifiedFilesystems: [.ntfs])
        #expect(replacement == .replaceReadOnlyNTFS)
        #expect(replacement.permitsRequest)
        let missing = ExistingMountTarget(disk: target.disk, candidate: nil)
        #expect(!missing.readiness(in: catalog, qualifiedFilesystems: [.ntfs]).permitsRequest)
        for filesystem in [FilesystemKind.ntfs, .ext4] {
            let (mounted, current) = existingTarget(filesystem, observed: filesystem == .ntfs ? mount(app) : readOnly)
            let unavailable = mounted.readiness(in: current, qualifiedFilesystems: [filesystem])
            #expect(unavailable == .alreadyMounted)
            #expect(!unavailable.permitsRequest)
            let (unmounted, fresh) = existingTarget(filesystem, observed: nil)
            let ready = unmounted.readiness(in: fresh, qualifiedFilesystems: [filesystem])
            #expect(ready == .ready)
            #expect(ready.permitsRequest)
        }
    }

    @Test func manualMountRechecksTheDisplayedCandidateAgainstCurrentHelperEvidence() {
        let (target, catalog) = existingTarget(.ntfs, observed: mount(app, access: .readOnly))
        let (_, remounted) = existingTarget(.ntfs, observed: mount(app, id: UUID(), access: .readOnly))
        let changedDrive = DiskSnapshot(identity: disk(app, whole: true, registry: 999), displayName: "Replacement",
            kind: .physical, isInternal: false, isWritable: true, topologyComplete: true)
        let changed = CatalogSnapshot(revision: 2, disks: [changedDrive, target.disk], protectionComplete: true, observationsCurrent: true)
        let stale = CatalogSnapshot(revision: 2, disks: catalog.disks, protectionComplete: true, observationsCurrent: false)
        for snapshot in [remounted, changed, stale] {
            let result = target.readiness(in: snapshot, qualifiedFilesystems: [.ntfs])
            #expect(result == .stale)
            #expect(!result.permitsRequest)
        }
        let incomplete = CatalogSnapshot(revision: 2, disks: catalog.disks, protectionComplete: false, observationsCurrent: true)
        #expect(target.readiness(in: incomplete, qualifiedFilesystems: [.ntfs]) == .incompleteProtection)
        #expect(target.readiness(in: catalog, qualifiedFilesystems: []) == .unqualified)
        let protectedDrive = DiskSnapshot(identity: disk(app, whole: true), displayName: "Protected", kind: .physical,
            isInternal: false, isWritable: true, protectionReasons: [.startup], topologyComplete: true)
        let protected = CatalogSnapshot(revision: 2, disks: [protectedDrive, target.disk],
            protectionComplete: true, observationsCurrent: true)
        #expect(target.readiness(in: protected, qualifiedFilesystems: [.ntfs]) == .ineligible)
    }

    @Test func manualMountKeepsItsBindingAcrossDisplayAndFreeSpaceRefreshesOnly() {
        let readOnly = mount(app, access: .readOnly)
        let (target, catalog) = existingTarget(.ntfs, observed: readOnly)
        func refreshed(name: String = "Data", label: String? = nil, free: UInt64? = nil, partitionUUID: String? = nil,
                       uuid: String? = nil, filesystem: FilesystemKind = .ntfs, health: VolumeHealth = .clean,
                       encryption: VolumeEncryption = .none, writable: Bool = true) -> ExistingMountTarget.Readiness {
            let volume = VolumeSnapshot(filesystem: filesystem, label: label, uuid: uuid, mount: readOnly,
                freeBytes: free, health: health, encryption: encryption)
            let current = DiskSnapshot(identity: target.disk.identity, displayName: name, kind: .partition,
                parentIDs: [parentID], isInternal: false, isWritable: writable, partitionUUID: partitionUUID,
                volume: volume, topologyComplete: true)
            let snapshot = CatalogSnapshot(revision: 2, disks: [catalog.disks[0], current],
                protectionComplete: true, observationsCurrent: true)
            return target.readiness(in: snapshot, qualifiedFilesystems: [.ntfs, .ext4])
        }
        #expect(refreshed(name: "New display name") == .replaceReadOnlyNTFS)
        #expect(refreshed(label: "New volume label") == .replaceReadOnlyNTFS)
        #expect(refreshed(free: 8192) == .replaceReadOnlyNTFS)
        #expect(refreshed(name: "Data 2", label: "Archive", free: 4096) == .replaceReadOnlyNTFS)
        for changed in [refreshed(label: "Archive", partitionUUID: "other"), refreshed(free: 4096, uuid: "other"),
                        refreshed(filesystem: .ext4), refreshed(health: .unknown), refreshed(health: .dirty),
                        refreshed(encryption: .encrypted), refreshed(writable: false)] {
            #expect(changed == .stale)
            #expect(!changed.permitsRequest)
        }
    }

    private func choice(_ mount: MountIdentity, parent: DiskIdentity? = nil,
                        ntfs: Bool = true, existing: Bool = false) -> TransferDestinationChoice {
        var value = TransferDestinationChoice(mount: mount,
            physicalDisk: parent ?? disk(mount.disk.helperEpoch, whole: true),
            label: "Fixture", filesystem: ntfs ? .ntfs : .exfat)
        if ntfs && existing {
            value.existingNTFS = .init(operationID: operation, requestID: UUID(), sessionID: UUID(),
                                       helperEpoch: helper, providerBuild: provider)
        } else if ntfs {
            value.freshNTFS = .init(planID: UUID(), operationID: operation, sessionID: UUID(),
                                    helperEpoch: helper, providerBuild: provider)
        }
        return value
    }

    @Test func nativeCopyRequiresCurrentMountInstanceAndExactPath() {
        let selected = node(mount(app), filesystem: .exfat)
        let parent = disk(app, whole: true)
        let current = choice(mount(app), ntfs: false)
        #expect(TransferDestinationChoice.selected(for: selected, physical: parent, among: [current]) == current)
        for stale in [mount(app, id: UUID()), mount(app, path: "/Volumes/Cafe\u{301}"),
                      mount(app, access: .readOnly), mount(app, fsid: "234:1")] {
            #expect(TransferDestinationChoice.selected(for: selected, physical: parent,
                                                       among: [choice(stale, ntfs: false)]) == nil)
        }
        #expect(TransferDestinationChoice.selected(for: selected, physical: parent,
                                                   among: [choice(mount(helper))]) == nil)
    }

    @Test func helperCopyChecksMediaInBothNamespacesAndRequiresOneBinding() {
        let selected = node(mount(app))
        let parent = disk(app, whole: true)
        let fresh = choice(mount(helper))
        let existing = choice(mount(helper), existing: true)
        func resolve(_ values: [TransferDestinationChoice]) -> TransferDestinationChoice? {
            .selected(for: selected, physical: parent, among: values)
        }
        #expect(resolve([fresh]) == fresh)
        #expect(resolve([existing]) == existing)
        #expect(resolve([fresh, existing]) == nil)
        var conflicted = fresh
        conflicted.existingNTFS = existing.existingNTFS
        #expect(resolve([conflicted]) == nil)
        var missing = fresh
        missing.freshNTFS = nil
        #expect(resolve([missing]) == nil)
        #expect(resolve([choice(mount(UUID()))]) == nil)
        #expect(resolve([choice(mount(helper), parent: disk(helper, whole: true, registry: 999))]) == nil)
        #expect(resolve([choice(mount(helper), parent: disk(helper, whole: true, name: "disk81"))]) == nil)
        #expect(resolve([choice(mount(helper), parent: disk(app, whole: true))]) == nil)
        for other in [mount(helper, registry: 802), mount(helper, registry: 0), mount(helper, name: "disk81s1"),
                      mount(helper, path: "/Volumes/Cafe\u{301}"), mount(helper, fsid: "123:2"),
                      mount(helper, access: .readOnly), mount(helper, owner: 502), mount(helper, owner: nil)] {
            #expect(resolve([choice(other)]) == nil)
        }
    }

    @Test func labelChangesPreserveSelectionButSessionAndPathChangesRevokeIt() throws {
        let value = choice(mount(helper))
        let fresh = try #require(value.freshNTFS)
        var updated = TransferDestinationChoice(mount: value.mount, physicalDisk: value.physicalDisk,
            label: "New display label", filesystem: .ntfs, freshNTFS: fresh)
        #expect(updated != value)
        #expect(updated.hasSameBinding(as: value))
        #expect(!updated.hasSameBinding(as: nil))
        updated.freshNTFS = .init(planID: fresh.planID, operationID: fresh.operationID, sessionID: UUID(),
                                  helperEpoch: fresh.helperEpoch, providerBuild: fresh.providerBuild)
        #expect(!updated.hasSameBinding(as: value))
        let original = choice(mount(app), ntfs: false)
        let respelled = choice(mount(app, path: "/Volumes/Cafe\u{301}"), ntfs: false)
        #expect(!original.hasSameBinding(as: respelled))
    }

    @Test @MainActor func updatesWaitForTheSameReceiptOnlyAndReleaseAfterAnError() async {
        enum Failure: Error { case save }
        let queue = ReceiptUpdateQueue(), id = UUID()
        let (entered, enteredSignal) = AsyncStream<Void>.makeStream()
        let (allowed, resume) = AsyncStream<Void>.makeStream()
        let (second, secondSignal) = AsyncStream<Void>.makeStream()
        var history: [String] = []
        let first = Task { @MainActor in
            try await queue.update(id) {
                history.append("saving")
                enteredSignal.finish()
                for await _ in allowed {}
                history.append("failed")
                throw Failure.save
            }
        }
        for await _ in entered {}
        let next = Task { @MainActor in
            secondSignal.finish()
            await queue.update(id) { history.append("retry") }
        }
        for await _ in second {}
        await queue.update(UUID()) { history.append("independent") }
        #expect(history == ["saving", "independent"])
        resume.finish()
        do {
            try await first.value
            Issue.record("The simulated save must fail")
        } catch { #expect(error is Failure) }
        await next.value
        #expect(history == ["saving", "independent", "failed", "retry"])
    }

    @Test func withdrawingOneRequestDoesNotSuppressANewDriveOrAnUnchangedBinding() throws {
        let first = choice(mount(helper, path: "/Volumes/Old"), existing: true)
        let second = choice(mount(helper, path: "/Volumes/New"), existing: true)
        let third = choice(mount(helper, path: "/Volumes/StillHere"), existing: true)
        let old = try #require(first.existingNTFS)
        let new = try #require(second.existingNTFS)
        let unchanged = try #require(third.existingNTFS)
        let relabeled = TransferDestinationChoice(mount: third.mount, physicalDisk: third.physicalDisk,
            label: "Updated", filesystem: .ntfs, existingNTFS: unchanged)
        let withdrawn = TransferDestinationChoice.withdrawnRequests(from: [first, third], remaining: [relabeled])
        let verified = Set([old.requestID, new.requestID, unchanged.requestID])
        #expect(verified.subtracting(withdrawn) == [new.requestID, unchanged.requestID])
        var rebound = first
        rebound.existingNTFS = .init(operationID: old.operationID, requestID: old.requestID,
            sessionID: UUID(), helperEpoch: old.helperEpoch, providerBuild: old.providerBuild)
        #expect(TransferDestinationChoice.withdrawnRequests(from: [first], remaining: [rebound]) == [old.requestID])
    }

    @Test func duplicateTagsAndAmbiguousVisiblePathsAreWithheld() {
        let native = choice(mount(app, path: "/Volumes/Native", fsid: "456:1"), ntfs: false)
        let provider = choice(mount(helper, id: native.id))
        #expect(TransferDestinationChoice.merged(native: [native], helper: provider, existing: []).isEmpty)
        let fresh = choice(mount(helper))
        let other = choice(mount(helper, path: "/Volumes/Cafe\u{301}"), existing: true)
        #expect(TransferDestinationChoice.merged(native: [native], helper: fresh, existing: [other]) == [native])
        #expect(TransferDestinationChoice.merged(native: [native], helper: fresh, existing: []) == [native, fresh])
        #expect(TransferDestinationChoice.merged(native: [native, native], helper: nil, existing: []).isEmpty)
    }

    @Test func refreshedHelperStatusCannotSubstituteAnotherGenerationOrMount() {
        let chosen = mount(helper)
        let replacement = MountIdentity(mountID: chosen.mountID, generation: chosen.generation + 1, disk: chosen.disk,
            filesystemID: chosen.filesystemID, mountPath: chosen.mountPath, accessMode: .readWrite, ownerUserID: 501)
        func resolve(_ selected: MountIdentity?, _ observed: MountIdentity?, epoch: UUID, owner: UInt32 = 501) -> MountIdentity? {
            TransferSelection.reviewedMount(selected, observed: observed, epoch: epoch, owner: owner)
        }
        #expect(resolve(chosen, chosen, epoch: helper) == chosen)
        #expect(resolve(chosen, replacement, epoch: helper) == nil)
        #expect(resolve(chosen, mount(helper), epoch: helper) == nil)
        #expect(resolve(nil, chosen, epoch: helper) == nil)
        #expect(resolve(chosen, nil, epoch: helper) == nil)
        #expect(resolve(chosen, chosen, epoch: app) == nil)
        #expect(resolve(chosen, chosen, epoch: helper, owner: 502) == nil)
        let readOnly = mount(helper, access: .readOnly)
        #expect(resolve(readOnly, readOnly, epoch: helper) == nil)
    }

    @Test func competingFilesystemIDsCannotReachThePickerOrCapture() {
        let first = choice(mount(app), ntfs: false)
        let sameFS = choice(mount(helper, path: "/Volumes/Provider"))
        let distinct = choice(mount(app, id: UUID(), path: "/Volumes/Safe", fsid: "456:1"), ntfs: false)
        let visible = TransferDestinationChoice.merged(native: [first, distinct], helper: sameFS, existing: [])
        #expect(visible == [distinct])
        let shadow = choice(mount(helper, path: "/Volumes/Provider", fsid: "789:1"), existing: true)
        let chained = TransferDestinationChoice.merged(native: [first, distinct], helper: sameFS, existing: [shadow])
        #expect(chained == [distinct])
        let wrongFS = choice(mount(helper, fsid: "789:1"))
        #expect(TransferDestinationChoice.merged(native: [first], helper: wrongFS, existing: []).isEmpty)
        let observed = TransferDestinationChoice(mount: first.mount, physicalDisk: first.physicalDisk,
                                                 label: "Observed", filesystem: .ntfs)
        let provider = choice(mount(helper))
        #expect(TransferDestinationChoice.merged(native: [observed], helper: provider, existing: []) == [provider])
        for extra in [sameFS, first, choice(mount(helper, path: "/Volumes/Cafe\u{301}", fsid: "456:1"))] {
            #expect(TransferSelection.resolve(first.id, in: [first, extra], simulated: true, registration: { _ in nil }) == nil)
        }
    }

    @Test func aSelectedRowCannotOutliveACompetingClaim() {
        let selected = choice(mount(app), ntfs: false)
        let renamed = TransferDestinationChoice(mount: selected.mount, physicalDisk: selected.physicalDisk,
                                             label: "New label", filesystem: selected.filesystem)
        let other = choice(mount(helper, id: UUID(), path: "/Volumes/Other", fsid: "987:8"), ntfs: false)
        #expect(selected.hasUniqueBinding(in: [renamed, other]))
        #expect(!selected.hasUniqueBinding(in: [other]))
        #expect(!selected.hasUniqueBinding(in: []))
        for conflict in [selected, choice(mount(helper, id: UUID(), path: "/Volumes/Other"), ntfs: false),
                         choice(mount(helper, id: UUID(), fsid: "987:8"), ntfs: false)] {
            #expect(!selected.hasUniqueBinding(in: [renamed, conflict]))
            #expect(!selected.hasUniqueBinding(in: [conflict, renamed]))
        }
    }

    @Test func registrationTracksSessionAndPhysicalParentButIgnoresLabelChanges() throws {
        let registry = TransferMountRegistry()
        let first = choice(mount(helper)), helperMount = first.mount
        func refresh(_ before: [TransferDestinationChoice], _ current: [TransferDestinationChoice]) {
            let revoke = TransferDestinationChoice.changedBindings(from: before, to: current)
            registry.update(current.map(\.mount), revoking: revoke)
        }
        func resolve(_ value: TransferDestinationChoice) -> TransferSelection? {
            TransferSelection.resolve(value.id, in: [value], simulated: false, registration: registry.registration(for:))
        }
        #expect(resolve(first) == nil)
        refresh([], [first])
        let selected = try #require(resolve(first))
        let renamed = TransferDestinationChoice(mount: helperMount, physicalDisk: first.physicalDisk,
            label: "Renamed", filesystem: .ntfs, freshNTFS: first.freshNTFS)
        refresh([first], [renamed])
        #expect(selected.matches(resolve(renamed)))
        let reconnected = choice(helperMount, parent: first.physicalDisk)
        refresh([renamed], [reconnected])
        #expect(selected.registration?.isCurrent(in: registry) == false)
        let current = try #require(resolve(reconnected))
        #expect(!selected.matches(current))
        let replaced = TransferDestinationChoice(mount: helperMount, physicalDisk: disk(helper, whole: true, registry: 900),
            label: "Renamed", filesystem: .ntfs, freshNTFS: reconnected.freshNTFS)
        refresh([reconnected], [replaced])
        #expect(current.registration?.isCurrent(in: registry) == false)
        refresh([replaced], [first])
        #expect(!selected.matches(resolve(first)))
    }

    @Test func fixtureAndNativeSelectionCannotExchangeAuthority() throws {
        let native = choice(mount(app), ntfs: false)
        let registry = TransferMountRegistry()
        registry.update([native.mount])
        let synthetic = try #require(TransferSelection.resolve(native.id, in: [native], simulated: true,
            registration: { _ in Issue.record("Fixtures must not query the registry"); return nil }))
        #expect(synthetic.registration == nil)
        #expect(!synthetic.matches(TransferSelection.resolve(native.id, in: [native], simulated: false,
            registration: registry.registration(for:))))
        let readOnly = choice(mount(app, access: .readOnly), ntfs: false)
        let unsupported = TransferDestinationChoice(mount: native.mount, physicalDisk: native.physicalDisk,
                                                   label: "NTFS", filesystem: .ntfs)
        var wrongFilesystem = native
        wrongFilesystem.freshNTFS = choice(mount(helper)).freshNTFS
        var bothProviders = choice(mount(helper))
        bothProviders.existingNTFS = choice(mount(helper), existing: true).existingNTFS
        #expect(native.hasConsistentProvider)
        #expect(!unsupported.hasConsistentProvider)
        #expect(!wrongFilesystem.hasConsistentProvider)
        #expect(!bothProviders.hasConsistentProvider)
        for item in [readOnly, unsupported, wrongFilesystem, bothProviders] {
            #expect(TransferSelection.resolve(item.id, in: [item], simulated: true, registration: { _ in nil }) == nil)
        }
    }

    @Test func finderMustResolveOneVerifiedClaimForTheSelectedVolume() {
        let current = mount(app)
        let claim = FinderTargetObservation.Claim(route: .existing(operation), mount: mount(helper), available: true)
        let other = FinderTargetObservation.Claim(route: .bitlocker(UUID()), mount: mount(helper), available: true)
        #expect(FinderTargetObservation.route(for: current, claims: []) == .direct)
        #expect(FinderTargetObservation.route(for: current, claims: [claim]) == .existing(operation))
        #expect(FinderTargetObservation.route(for: current, claims: [claim, other]) == nil)
        #expect(FinderTargetObservation.route(for: current,
            claims: [.init(route: .existing(operation), mount: claim.mount, available: false)]) == nil)
        for changed in [mount(helper, registry: 802), mount(helper, fsid: "123:2"),
                        mount(helper, path: "/Volumes/Cafe\u{301}"), mount(helper, path: "/Volumes/Changed"),
                        mount(helper, owner: 0), mount(helper, access: .readOnly), mount(app, id: UUID())] {
            #expect(FinderTargetObservation.route(for: current,
                claims: [.init(route: .existing(operation), mount: changed, available: true)]) == nil)
        }
        let locked = FinderTargetObservation.Claim(route: .bitlocker(operation), mount: mount(helper, access: .readOnly), available: true)
        #expect(FinderTargetObservation.route(for: mount(app, access: .readOnly), claims: [locked]) == .bitlocker(operation))
    }

    @Test func finderRechecksCurrentCatalogAndPathUniqueness() {
        let selected = mount(app, access: .readOnly)
        let drive = DiskSnapshot(identity: disk(app, whole: true), displayName: "Drive",
                                 kind: .physical, topologyComplete: true)
        func current(_ rows: [DiskSnapshot], fresh: Bool = true) -> Bool {
            FinderTargetObservation.isCurrent(node: node(selected), mount: selected,
                in: .init(revision: 2, disks: [drive] + rows, observationsCurrent: fresh))
        }
        #expect(current([node(selected)]))
        #expect(!current([node(selected)], fresh: false))
        #expect(!current([node(mount(app, id: UUID(), access: .readOnly))]))
        #expect(!current([node(mount(app, path: "/Volumes/Cafe\u{301}", access: .readOnly))]))
        #expect(!current([node(selected, filesystem: .exfat)]))
        #expect(!current([node(selected), node(mount(helper, path: "/Volumes/Cafe\u{301}"))]))
        #expect(!current([]))
    }

    @Test @MainActor func finderNavigationChecksShutdownAndCancellationAtDelivery() async {
        let current = mount(app)
        var closing = false
        var opened: [URL] = []
        let opener = FinderMountOpener(isAllowed: { !closing }, open: { opened.append($0); return true })
        #expect(!FinderMountOpener.disabled.openVerified(current))
        #expect(opener.openVerified(current))
        #expect(opened.first?.path(percentEncoded: false).utf8.elementsEqual("/Volumes/Café/".utf8) == true)
        for invalid in ["relative/path", "//remote/share", "/Volumes/../Elsewhere", "/Volumes//Drive",
                        "/Volumes/./Drive", "/Volumes/Zero\u{0}Suffix"] {
            #expect(!opener.openVerified(mount(app, path: invalid)))
        }
        let lateReply = Task { @MainActor in opener.openVerified(current) }
        closing = true
        #expect(await lateReply.value == false)
        closing = false
        let cancelled = Task { @MainActor in opener.openVerified(current) }
        cancelled.cancel()
        #expect(await cancelled.value == false)
        #expect(opened.count == 1)
    }

    @Test func mountTableRequiresLosslessTerminatedBytesAndRejectsShadowedPaths() {
        #expect(FinderMountRow.field([47, 0, 1]) == "/")
        #expect(FinderMountRow.field([47, 255, 0]) == nil)
        #expect(FinderMountRow.field([47, 111]) == nil)
        let current = mount(app)
        func row(_ path: String = "/Volumes/Café", fsid: String = "123:1", owner: UInt32 = 501,
                 access: MountAccessMode = .readWrite, source: String = "/dev/disk80s1") -> FinderMountRow {
            .init(path: path, filesystemID: fsid, owner: owner, access: access, type: "macfuse", source: source)
        }
        #expect(FinderMountRow.confirms(current, filesystem: nil, in: [row()]))
        #expect(FinderMountRow.confirms(current, filesystem: "macfuse", in: [row(source: "provider")]))
        #expect(!FinderMountRow.confirms(current, filesystem: "exfat", in: [row()]))
        for rows in [[], [row(source: "/dev/disk81s1")], [row(owner: 502)], [row(access: .readOnly)],
                     [row("/Volumes/Cafe\u{301}")], [row(), row(fsid: "888:1")],
                     [row(), row("/Volumes/Cafe\u{301}", fsid: "888:1")]] {
            #expect(!FinderMountRow.confirms(current, filesystem: nil, in: rows))
        }
    }
}
