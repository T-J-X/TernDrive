import DiskDomain
import Foundation
import Testing
@testable import TernDrive

/// Catalog values only. No path lookup, device access or helper session.
struct VolumeAccessChecks {
    private struct Drive {
        let physical: DiskSnapshot
        let partition: DiskIdentity
        let fsid: String

        init(_ number: UInt64, epoch: UUID, startup: Bool = false) {
            let disk = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                bsdName: "disk\(number)", registryEntryID: number * 10)
            physical = DiskSnapshot(identity: disk, displayName: "Drive", kind: .physical,
                isInternal: startup, isRemovable: !startup, isWritable: true, partitionScheme: .gpt,
                protectionReasons: startup ? [.internalMedia, .startup] : [], topologyComplete: true)
            partition = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                bsdName: "disk\(number)s1", registryEntryID: number * 10 + 1)
            fsid = "\(number):1"
        }

        func mount(_ path: String = "/Volumes/Café", access: MountAccessMode = .readWrite,
                   disk: DiskIdentity? = nil, id: UUID = UUID(), generation: UInt64 = 1,
                   filesystemID: String? = nil) -> MountIdentity {
            MountIdentity(mountID: id, generation: generation, disk: disk ?? partition,
                filesystemID: filesystemID ?? fsid, mountPath: path, accessMode: access,
                ownerUserID: physical.isInternal == true ? 0 : 501)
        }

        func row(_ mount: MountIdentity?, filesystem: FilesystemKind = .exfat,
                 identity: DiskIdentity? = nil, reasons: Set<ProtectionReason> = [],
                 complete: Bool = true) -> DiskSnapshot {
            DiskSnapshot(identity: identity ?? partition, displayName: "Data", kind: .partition,
                parentIDs: [physical.id], isInternal: physical.isInternal, isRemovable: physical.isRemovable,
                isWritable: true, volume: .init(filesystem: filesystem, label: "Data", mount: mount,
                    health: .clean, encryption: .none),
                protectionReasons: physical.protectionReasons.union(reasons), topologyComplete: complete)
        }
    }

    private let drive = Drive(80, epoch: UUID())
    private var epoch: UUID { drive.partition.helperEpoch }

    private func catalog(_ disks: [DiskSnapshot], current: Bool = true, protectionComplete: Bool = true) -> CatalogSnapshot {
        CatalogSnapshot(revision: 2, disks: disks, protectionComplete: protectionComplete, observationsCurrent: current)
    }

    private func expectUnresolved(_ node: DiskSnapshot, in snapshot: CatalogSnapshot,
                                  sourceLocation: SourceLocation = #_sourceLocation) {
        let access = VolumeAccessObservation.resolve(node, in: snapshot)
        #expect(access == .unresolved, sourceLocation: sourceLocation)
        #expect(access.mount == nil, sourceLocation: sourceLocation)
    }

    @Test func currentAccessIsIndependentOfUnrelatedProtectionGaps() {
        let external = drive
        let system = Drive(81, epoch: epoch, startup: true)
        let writable = external.mount()
        let root = system.mount("/", access: .readOnly)
        let data = external.row(writable)
        let startup = system.row(root, filesystem: .hfsPlusJournaled)
        let snapshot = catalog([system.physical, startup, external.physical, data], protectionComplete: false)
        let access = VolumeAccessObservation.resolve(data, in: snapshot)
        #expect(access == .mounted(writable))
        #expect(access.mount?.accessMode == .readWrite)
        #expect(VolumeAccessObservation.resolve(startup, in: snapshot) == .mounted(root))
    }

    @Test func unmountedRequiresCurrentEvidenceEvenWhenNoPathWasRecorded() {
        let disk = drive
        let readOnly = disk.mount(access: .readOnly)
        let mounted = disk.row(readOnly, filesystem: .ntfs)
        let unmounted = disk.row(nil, filesystem: .ntfs)
        let observed = VolumeAccessObservation.resolve(mounted, in: catalog([disk.physical, mounted]))
        #expect(observed == .mounted(readOnly))
        #expect(observed.mount?.accessMode == .readOnly)
        let absent = VolumeAccessObservation.resolve(unmounted, in: catalog([disk.physical, unmounted]))
        #expect(absent == .unmounted)
        #expect(absent.mount == nil)
        for row in [mounted, unmounted] {
            expectUnresolved(row, in: catalog([disk.physical, row], current: false))
        }
    }

    @Test func rejectsMissingAmbiguousAndMismatchedBindings() {
        let disk = drive
        let mounted = disk.row(disk.mount())
        expectUnresolved(mounted, in: catalog([disk.physical]))
        expectUnresolved(disk.physical, in: catalog([disk.physical, mounted]))
        // Only the node ID collides. The second entry contributes no duplicate mount path.
        let duplicate = disk.row(nil)
        let ambiguous = catalog([disk.physical, mounted, duplicate])
        expectUnresolved(mounted, in: ambiguous)
        expectUnresolved(duplicate, in: ambiguous)
        let mismatched = disk.row(disk.mount(disk: disk.physical.identity))
        expectUnresolved(mismatched, in: catalog([disk.physical, mismatched]))
    }

    @Test func malformedMountCannotBecomeAnUnmountedVolume() {
        let disk = drive
        for mount in [disk.mount("relative"), disk.mount("/Volumes/../Other"), disk.mount("/Volumes/A\0B"),
                      disk.mount("//"), disk.mount(generation: 0), disk.mount(filesystemID: "0:0"),
                      disk.mount(filesystemID: "080:1")] {
            let row = disk.row(mount)
            expectUnresolved(row, in: catalog([disk.physical, row]))
        }
    }

    @Test func duplicateVisiblePathsAreAmbiguousEvenAcrossDifferentPathBytes() {
        let first = drive
        let second = Drive(81, epoch: epoch)
        let selected = first.row(first.mount())
        for path in ["/Volumes/Café", "/Volumes/Cafe\u{301}"] {
            let shadow = second.row(second.mount(path, access: .readOnly), filesystem: .ntfs)
            let snapshot = catalog([first.physical, selected, second.physical, shadow])
            expectUnresolved(selected, in: snapshot)
            expectUnresolved(shadow, in: snapshot)
        }
    }

    @Test func localUncertaintyHidesMountFactsWithoutHidingOtherDrives() {
        let disk = drive
        let other = Drive(81, epoch: epoch)
        let safe = other.mount("/Volumes/Other")
        let current = other.row(safe)
        for mount in [disk.mount(), nil] {
            for row in [disk.row(mount, reasons: [.unknownProtection]),
                        disk.row(mount, reasons: [.unsupportedTopology]), disk.row(mount, complete: false)] {
                let snapshot = catalog([disk.physical, row, other.physical, current], protectionComplete: false)
                expectUnresolved(row, in: snapshot)
                #expect(VolumeAccessObservation.resolve(current, in: snapshot) == .mounted(safe))
            }
        }
    }

    @Test func conflictingMountIDsOrFilesystemIDsBlockFinderOnDistinctPaths() {
        let a = drive, b = Drive(81, epoch: epoch)
        let mount = a.mount(), row = a.row(mount)
        for shadow in [b.mount("/Volumes/Other", id: mount.mountID),
                       b.mount("/Volumes/Other", filesystemID: mount.filesystemID)] {
            let other = b.row(shadow)
            let snapshot = catalog([a.physical, row, b.physical, other])
            expectUnresolved(row, in: snapshot)
            expectUnresolved(other, in: snapshot)
            #expect(!FinderTargetObservation.isCurrent(node: row, mount: mount, in: snapshot))
        }
    }

    @Test func missingConflictingAndCyclicParentsAreUnresolved() {
        let a = drive
        for mount in [a.mount(), nil] {
            let row = a.row(mount)
            expectUnresolved(row, in: catalog([row]))
            expectUnresolved(row, in: catalog([a.physical, row, a.physical]))
            let cyclic = DiskSnapshot(identity: a.physical.identity, displayName: "Cycle",
                kind: .apfsContainer, parentIDs: [row.id], topologyComplete: true)
            let uncertain = DiskSnapshot(identity: a.physical.identity, displayName: "Uncertain",
                kind: .physical, protectionReasons: [.unknownProtection], topologyComplete: true)
            for parent in [cyclic, uncertain] {
                expectUnresolved(row, in: catalog([row, parent]))
            }
        }
    }

    @Test func completeFlagCannotSubstituteForRegistryIdentityOrUniqueLocator() {
        let disk = drive, original = disk.row(disk.mount())
        let parent = disk.physical.identity
        func row(_ registry: UInt64?, _ name: String, id: UUID) -> DiskSnapshot {
            let identity = DiskIdentity(helperEpoch: epoch, attachmentID: id, generation: 1,
                                        bsdName: name, registryEntryID: registry)
            return DiskSnapshot(identity: identity, displayName: "Parent", kind: .physical, topologyComplete: true)
        }
        for registry in [nil, UInt64(0)] {
            expectUnresolved(original, in: catalog([original, row(registry, "disk80", id: parent.attachmentID)]))
        }
        for shadow in [row(900, parent.bsdName, id: UUID()), row(parent.registryEntryID, "disk90", id: UUID()),
                       row(901, disk.partition.bsdName, id: UUID()), row(disk.partition.registryEntryID, "disk91", id: UUID())] {
            expectUnresolved(original, in: catalog([disk.physical, original, shadow]))
        }
        expectUnresolved(original, in: catalog([original, row(800, "not-a-disk", id: parent.attachmentID)]))
    }

    @Test func pendingNativeReviewsRejectRemountsAndStaleOrChangedScopes() throws {
        let d = drive, mount = d.mount()
        let row = d.row(mount), idle = d.row(nil)
        let mounted = catalog([d.physical, row]), unmounted = catalog([d.physical, idle])
        let eject = try #require(NativeActionReview(d.physical.identity, action: .eject, in: mounted))
        let release = try #require(NativeActionReview(d.partition, action: .unmount, in: mounted))
        let attach = try #require(NativeActionReview(d.partition, action: .mount(.readOnly), in: unmounted))
        #expect(attach.isCurrent(in: unmounted))
        #expect(!attach.isCurrent(in: mounted))
        #expect(NativeActionReview(d.partition, action: .mount(.readOnly), in: mounted) == nil)
        for review in [eject, release] {
            #expect(review.isCurrent(in: catalog([row, d.physical])))
            #expect(!review.isCurrent(in: nil))
            #expect(!review.isCurrent(in: catalog([row, d.physical], current: false)))
            #expect(!review.isCurrent(in: catalog([row, d.physical], protectionComplete: false)))
            #expect(!review.isCurrent(in: unmounted))
            #expect(!review.isCurrent(in: catalog([d.physical, d.row(d.mount())])))
            #expect(!review.isCurrent(in: catalog([d.physical, d.row(d.mount(id: mount.mountID, generation: 2))])))
        }
        let other = Drive(81, epoch: epoch)
        #expect(eject.isCurrent(in: catalog([d.physical, row, other.physical])))
        #expect(!eject.isCurrent(in: catalog([d.physical])))
    }

    @Test func replacementAtTheSameVisiblePathCannotReviveAnOldSelection() {
        let disk = drive
        let mount = disk.mount()
        let selected = disk.row(mount)
        let changed = DiskIdentity(helperEpoch: epoch, attachmentID: disk.partition.attachmentID,
            generation: 2, bsdName: disk.partition.bsdName, registryEntryID: 809)
        for replacement in [disk.mount(disk: changed), disk.mount(generation: 2),
                            disk.mount("/Volumes/Cafe\u{301}", id: mount.mountID)] {
            let current = disk.row(replacement, identity: replacement.disk)
            let snapshot = catalog([disk.physical, current])
            expectUnresolved(selected, in: snapshot)
            #expect(VolumeAccessObservation.resolve(current, in: snapshot) == .mounted(replacement))
        }
    }
}
