import DiskDomain
import Foundation
import Testing
@testable import TernDrive

/// Catalog and folder capture issue independent identities. No directories are opened.
struct RecoveryOutputRoutingChecks {
    private let drive = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 2,
                                     bsdName: "disk80", registryEntryID: 800)
    private let volumeID = UUID()
    private let mountID = UUID()

    private func mount(_ path: String = "/Volumes/Café", fsid: String = "81:1", owner: UInt32? = 501,
                       access: MountAccessMode = .readWrite, shadow: Bool = false) -> MountIdentity {
        let disk = DiskIdentity(helperEpoch: drive.helperEpoch, attachmentID: shadow ? UUID() : volumeID,
            generation: 4, bsdName: shadow ? "disk81s2" : "disk81s1", registryEntryID: shadow ? 812 : 811)
        return MountIdentity(mountID: shadow ? UUID() : mountID, generation: 3, disk: disk,
            filesystemID: fsid, mountPath: path, accessMode: access, ownerUserID: owner)
    }

    private func capture(_ native: MountIdentity) -> MountIdentity {
        let token = UUID()
        let folder = DiskIdentity(helperEpoch: UUID(), attachmentID: token, generation: 1, bsdName: "recovery-output")
        return MountIdentity(mountID: token, generation: 1, disk: folder, filesystemID: native.filesystemID,
            mountPath: native.mountPath, accessMode: native.accessMode, ownerUserID: native.ownerUserID)
    }

    private func choice(_ native: MountIdentity, label: String = "Output", parent: DiskIdentity? = nil,
                        filesystem: FilesystemKind = .apfs) -> TransferDestinationChoice {
        TransferDestinationChoice(mount: native, physicalDisk: parent ?? drive, label: label, filesystem: filesystem)
    }

    private func inventory(_ native: MountIdentity, choices: [TransferDestinationChoice] = [],
                           parent: DiskIdentity? = nil, current: Bool = true, isInternal: Bool = false,
                           protection: Set<ProtectionReason> = [], shadow: MountIdentity? = nil,
                           directRoles: Set<ProtectionReason> = [], siblingRoles: Set<ProtectionReason> = [],
                           filesystem: FilesystemKind = .apfs) -> RecoveryOutputInventory {
        let physical = DiskSnapshot(identity: parent ?? drive, displayName: "Drive", kind: .physical,
            isInternal: isInternal, isWritable: true, protectionReasons: protection, topologyComplete: true)
        let container = DiskSnapshot(identity: DiskIdentity(helperEpoch: drive.helperEpoch, attachmentID: UUID(),
            generation: 3, bsdName: "disk81", registryEntryID: 810), displayName: "Container", kind: .apfsContainer,
            parentIDs: [physical.id], isInternal: isInternal, topologyComplete: true)
        let volumes = ([native] + (shadow.map { [$0] } ?? [])).map { observed in
            DiskSnapshot(identity: observed.disk, displayName: "Volume", kind: .apfsVolume, parentIDs: [container.id],
                isInternal: isInternal, volume: VolumeSnapshot(filesystem: filesystem, mount: observed),
                protectionReasons: observed.disk == native.disk ? directRoles : siblingRoles, topologyComplete: true)
        }
        let catalog = CatalogSnapshot(revision: 4, disks: [physical, container] + volumes,
            protectionComplete: true, observationsCurrent: current)
        return RecoveryOutputInventory(catalog: catalog, choices: choices)
    }

    @Test func freshCaptureAndLabelRefreshPreserveOnlyTheSameExternalBinding() throws {
        let native = mount(), observed = capture(native)
        let route = try #require(inventory(native, choices: [choice(native)]).route(for: observed))
        #expect(route.externalChoice?.mount == native)
        let renamed = inventory(native, choices: [choice(native, label: "Renamed")])
        #expect(route.matches(renamed.route(for: capture(native))))
        #expect(route.isBlocked(volumes: [native.disk], physicalDisks: []))
        #expect(route.isBlocked(volumes: [], physicalDisks: [drive]))
        #expect(!route.isBlocked(volumes: [observed.disk], physicalDisks: []))

        let replaced = DiskIdentity(helperEpoch: drive.helperEpoch, attachmentID: UUID(), generation: 9,
            bsdName: drive.bsdName, registryEntryID: 900)
        #expect(inventory(native, choices: [choice(native)], parent: replaced).route(for: observed) == nil)
        let replacement = inventory(native, choices: [choice(native, parent: replaced)], parent: replaced)
        let fresh = try #require(replacement.route(for: observed))
        #expect(!route.matches(fresh))
        #expect(!route.matches(inventory(native).route(for: observed)))
        #expect(!route.matches(.system))
    }

    @Test func missingStaleOrProtectedExternalClaimsNeverBecomeLocal() {
        let native = mount(), observed = capture(native), eligible = choice(native)
        #expect(RecoveryOutputInventory(catalog: nil, choices: [eligible]).route(for: observed) == nil)
        #expect(inventory(native).route(for: observed) == nil)
        #expect(inventory(native, choices: [eligible], current: false).route(for: observed) == nil)
        #expect(inventory(native, protection: [.apfsBackupRole]).route(for: observed) == nil)
        #expect(inventory(native, choices: [eligible], protection: [.activeBackup]).route(for: observed) == nil)
        #expect(inventory(native, choices: [eligible, eligible]).route(for: observed) == nil)
    }

    @Test func filteredReadOnlyMountsStillCompeteByVisiblePathOrFilesystemID() {
        let native = mount(), observed = capture(native)
        let unrelated = mount("/Volumes/Other", fsid: "81:2", access: .readOnly, shadow: true)
        #expect(inventory(native, choices: [choice(native)], shadow: unrelated).route(for: observed) != nil)
        for other in [mount("/Volumes/Cafe\u{301}", fsid: "81:2", access: .readOnly, shadow: true),
                      mount("/Volumes/Other", access: .readOnly, shadow: true)] {
            #expect(inventory(native, choices: [choice(native)], shadow: other).route(for: observed) == nil)
        }
    }

    @Test func matchingRequiresExactBytesOwnerAndWriteAccess() {
        let native = mount(), current = inventory(native, choices: [choice(native)])
        for changed in [mount("/Volumes/Cafe\u{301}"), mount(fsid: "81:2"), mount(owner: 502),
                        mount(owner: nil), mount(access: .readOnly)] {
            #expect(current.route(for: capture(changed)) == nil)
            #expect(inventory(native, choices: [choice(changed)]).route(for: capture(native)) == nil)
        }
    }

    @Test(arguments: ["/", "/System/Volumes/Data"])
    func systemFoldersMayPrecedeDiscoveryButCannotOverrideExternalClaims(_ path: String) throws {
        let native = mount(path, owner: 0), observed = capture(native)
        let empty = RecoveryOutputInventory(catalog: nil, choices: [])
        let route = try #require(empty.route(for: observed))
        #expect(route.matches(.system))
        let system = inventory(native, isInternal: true, protection: [.internalMedia, .system, .startup])
        #expect(route.matches(system.route(for: observed)))
        #expect(inventory(native, choices: [choice(native)]).route(for: observed) == nil)
        #expect(empty.route(for: capture(mount(path + "Extra"))) == nil)
        #expect(empty.route(for: capture(mount(path, access: .readOnly))) == nil)
    }

    @Test(arguments: ["/", "/System/Volumes/Data"])
    func propagatedAPFSFamilyAllowsOnlyKnownStartupRoots(_ path: String) throws {
        let native = mount(path, owner: 0), observed = capture(native)
        let roles: Set<ProtectionReason> = [.internalMedia, .startup, .system, .recovery]
        let system = inventory(native, isInternal: true, protection: roles, directRoles: roles, filesystem: .apfsEncrypted)
        let route = try #require(system.route(for: observed))
        #expect(route.matches(.system))
        for role in [ProtectionReason.internalMedia, .startup, .system] {
            let partial = roles.subtracting([role])
            #expect(inventory(native, isInternal: true, protection: partial, directRoles: partial).route(for: observed) == nil)
        }
        for role in ProtectionReason.allCases where !roles.contains(role) {
            let unsafe = roles.union([role])
            #expect(inventory(native, isInternal: true, protection: unsafe, directRoles: unsafe).route(for: observed) == nil)
        }
        let other = mount("/Volumes/Recovery", owner: 0)
        #expect(inventory(other, isInternal: true, protection: roles, directRoles: roles).route(for: capture(other)) == nil)
    }

    @Test func secondaryInternalAPFSNeedsItsBindingAndRefusesBackupStorage() throws {
        let native = mount(), observed = capture(native)
        let local = inventory(native, isInternal: true, protection: [.internalMedia])
        let route = try #require(local.route(for: observed))
        #expect(route.externalChoice == nil)
        #expect(!route.matches(.system))
        #expect(route.isBlocked(volumes: [], physicalDisks: [drive]))
        #expect(route.matches(local.route(for: capture(native))))
        let backup = inventory(native, isInternal: true, protection: [.internalMedia, .timeMachineDestination])
        #expect(backup.route(for: observed) == nil)
        #expect(!route.matches(RecoveryOutputInventory(catalog: nil, choices: []).route(for: observed)))
    }

    @Test(arguments: ["/", "/System/Volumes/Data", "/Volumes/Work"])
    func internalFoldersDistinguishTheirOwnRolesFromSystemSiblings(_ path: String) {
        let native = mount(path, owner: 0), observed = capture(native)
        let sibling = mount("/Volumes/Recovery", fsid: "81:2", access: .readOnly, shadow: true)
        let roles: Set<ProtectionReason> = path == "/Volumes/Work" ? [.internalMedia] : [.internalMedia, .system, .startup]
        let normal = inventory(native, isInternal: true, shadow: sibling, directRoles: roles, siblingRoles: [.recovery])
        #expect(normal.route(for: observed) != nil)
        for role in [ProtectionReason.recovery, .apfsBackupRole, .activeBackup, .timeMachineDestination,
                     .ambiguousBackupMapping, .unknownProtection, .unsupportedTopology] {
            let protected = inventory(native, isInternal: true, shadow: sibling,
                                      directRoles: roles.union([role]), siblingRoles: [.recovery])
            #expect(protected.route(for: observed) == nil)
        }
        #expect(inventory(native, isInternal: true, protection: [.recovery]).route(for: observed) == nil)
        #expect(inventory(native, isInternal: true, shadow: sibling,
                          siblingRoles: [.activeBackup]).route(for: observed) == nil)
        #expect(inventory(native, isInternal: true, filesystem: .ntfs).route(for: observed) == nil)
    }

    @Test func secondaryInternalMountChecksDirectSystemRolesAndFilesystemChanges() throws {
        let native = mount(), observed = capture(native)
        let sibling = mount("/System/Volumes/Data", fsid: "81:2", shadow: true)
        let normal = inventory(native, isInternal: true, shadow: sibling, siblingRoles: [.system, .startup])
        let route = try #require(normal.route(for: observed))
        for role in [ProtectionReason.startup, .system] {
            let protected = inventory(native, isInternal: true, shadow: sibling,
                                      directRoles: [role], siblingRoles: [.system, .startup])
            #expect(protected.route(for: observed) == nil)
        }
        let changed = inventory(native, isInternal: true, filesystem: .apfsCaseSensitive)
        let changedRoute = try #require(changed.route(for: observed))
        #expect(!route.matches(changedRoute))
        let other = DiskIdentity(helperEpoch: drive.helperEpoch, attachmentID: UUID(), generation: 9,
                                 bsdName: drive.bsdName, registryEntryID: 900)
        let replaced = try #require(inventory(native, parent: other, isInternal: true).route(for: observed))
        #expect(!route.matches(replaced))
    }

    @Test func allowingTheRootPathDoesNotWaiveMountIdentityChecks() {
        let root = mount("/", owner: 0)
        let other = mount("/Volumes/Other", fsid: "81:2", shadow: true)
        let sameID = MountIdentity(mountID: root.mountID, generation: other.generation, disk: other.disk,
            filesystemID: other.filesystemID, mountPath: other.mountPath, accessMode: .readWrite, ownerUserID: 0)
        #expect(inventory(root, isInternal: true, shadow: sameID).route(for: capture(root)) == nil)
        let zero = MountIdentity(mountID: root.mountID, generation: 0, disk: root.disk,
            filesystemID: root.filesystemID, mountPath: "/", accessMode: .readWrite, ownerUserID: 0)
        for invalid in [zero, mount("/", fsid: "081:1"), mount("/", fsid: "0:0")] {
            #expect(inventory(invalid, isInternal: true).route(for: capture(invalid)) == nil)
        }
    }

    @Test func injectedFixtureOnlyAcceptsOneExactNativeWritableChoice() throws {
        let native = mount(), exact = choice(native)
        func route(_ choices: [TransferDestinationChoice], for observed: MountIdentity) -> RecoveryOutputRoute? {
            RecoveryOutputInventory(catalog: nil, choices: choices).fixtureRoute(for: observed)
        }
        let valid = try #require(route([exact], for: native))
        #expect(valid.externalChoice == exact)
        #expect(valid.matches(route([choice(native, label: "New label")], for: native)))
        #expect(route([choice(native, filesystem: .hfsPlusJournaled)], for: native) != nil)
        #expect(route([], for: native) == nil)
        #expect(route([exact], for: capture(native)) == nil)
        let readOnly = mount(access: .readOnly)
        #expect(route([choice(readOnly)], for: readOnly) == nil)
        for filesystem in [FilesystemKind.exfat, .ntfs, .ext4, .unknown] {
            #expect(route([choice(native, filesystem: filesystem)], for: native) == nil)
        }
        let provider = ProviderBuildIdentity(identifier: "fixture", version: "fixture", digest: "fixture")
        var fresh = exact, existing = exact
        fresh.freshNTFS = .init(planID: UUID(), operationID: UUID(), sessionID: UUID(),
                                helperEpoch: drive.helperEpoch, providerBuild: provider)
        existing.existingNTFS = .init(operationID: UUID(), requestID: UUID(), sessionID: UUID(),
                                      helperEpoch: drive.helperEpoch, providerBuild: provider)
        #expect(route([fresh], for: native) == nil)
        #expect(route([existing], for: native) == nil)
        let alias = mount("/Volumes/Cafe\u{301}", fsid: "81:2", access: .readOnly, shadow: true)
        let sameFS = mount("/Volumes/Other", shadow: true)
        let sameID = mount("/Volumes/Other", fsid: "81:2")
        for other in [exact, choice(alias, filesystem: .ntfs), choice(sameFS), choice(sameID)] {
            #expect(route([exact, other], for: native) == nil)
        }
        let unrelated = mount("/Volumes/Other", fsid: "81:2", shadow: true)
        #expect(route([choice(unrelated), exact], for: native)?.externalChoice == exact)
    }
}
