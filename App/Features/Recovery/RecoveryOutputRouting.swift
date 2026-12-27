import DiskDomain
import Foundation
import RecoveryKit

/// A retained folder is independent of disk-operation authority. An external
/// destination also needs its verified catalog mount for the entire scan.
enum RecoveryOutputRoute: Sendable {
    case system
    case internalVolume(MountIdentity, physical: DiskIdentity, filesystem: FilesystemKind)
    case external(TransferDestinationChoice)

    var externalChoice: TransferDestinationChoice? {
        if case .external(let choice) = self { return choice }
        return nil
    }

    func matches(_ current: Self?) -> Bool {
        switch (self, current) {
        case (.system, .system): true
        case let (.internalVolume(a, p, first), .internalVolume(b, q, second)): a == b && p == q && first == second
        case let (.external(a), .external(b)): a.hasSameBinding(as: b)
        default: false
        }
    }

    func isBlocked(volumes: Set<DiskIdentity>, physicalDisks: Set<DiskIdentity>) -> Bool {
        switch self {
        case .system: false
        case .internalVolume(let mount, let physical, _):
            volumes.contains(mount.disk) || physicalDisks.contains(physical)
        case .external(let choice):
            volumes.contains(choice.mount.disk) || physicalDisks.contains(choice.physicalDisk)
        }
    }
}

/// Keep the unfiltered catalog alongside the eligible choices. A protected
/// mount, a competing owner or a reused name cannot become a standalone folder.
struct RecoveryOutputInventory: Sendable {
    let catalog: CatalogSnapshot?
    let choices: [TransferDestinationChoice]

    private static func nativeChoice(_ choice: TransferDestinationChoice) -> Bool {
        choice.freshNTFS == nil && choice.existingNTFS == nil &&
            [.apfs, .apfsCaseSensitive, .hfsPlusJournaled, .hfsPlusCaseSensitive].contains(choice.filesystem)
    }

    /// The injected callback shares the fixture's exact mount token. Conflicting
    /// choices still count even when they would be ineligible by themselves.
    func fixtureRoute(for observed: MountIdentity) -> RecoveryOutputRoute? {
        let claims = choices.filter {
            $0.mount.mountID == observed.mountID || $0.mount.mountPath == observed.mountPath ||
                $0.mount.filesystemID == observed.filesystemID
        }
        guard claims.count == 1, let choice = claims.first, Self.nativeChoice(choice),
              choice.mount == observed, RecoveryOutputFolder.sameMountObservation(observed, choice.mount) else { return nil }
        return .external(choice)
    }

    func route(for observed: MountIdentity) -> RecoveryOutputRoute? {
        guard observed.hasValidObservationSyntax(allowingRoot: true),
              RecoveryOutputFolder.sameMountObservation(observed, observed) else { return nil }
        func claims(_ mount: MountIdentity) -> Bool {
            mount.mountPath == observed.mountPath || mount.filesystemID == observed.filesystemID
        }
        let candidates = choices.filter { claims($0.mount) }
        let nodes = catalog?.disks.filter { $0.volume?.mount.map(claims) == true } ?? []
        let systemRoot = observed.mountPath == "/" || observed.mountPath == "/System/Volumes/Data"
        if nodes.isEmpty {
            // A folder on the Mac's system volume can be selected before discovery.
            // The coordinator still verifies local APFS/HFS+, free space and the open directory.
            return systemRoot && candidates.isEmpty ? .system : nil
        }
        guard let catalog, catalog.observationsCurrent, nodes.count == 1, let node = nodes.first,
              let volume = node.volume, let mount = volume.mount, mount.disk == node.identity,
              RecoveryOutputFolder.sameMountObservation(observed, mount) else { return nil }

        let admission = CopyDestinationPolicy.evaluate(mount: mount, in: catalog)
        guard let parentID = admission.physicalDiskID, let physical = catalog.disk(id: parentID) else { return nil }
        if physical.isInternal == true {
            // System and recovery siblings are normal on a Mac. The output
            // itself must be ordinary data or the actual startup/data root.
            // Discovery propagates every protective role throughout a physical
            // family. Only accept a propagated recovery role on either exact
            // startup path when the volume and disk both report the full set.
            let startupFamily: Set<ProtectionReason> = [.internalMedia, .startup, .system, .recovery]
            let propagated = systemRoot && node.protectionReasons == startupFamily &&
                physical.protectionReasons == startupFamily
            let directRoles: Set<ProtectionReason> = propagated ? startupFamily :
                (systemRoot ? [.internalMedia, .startup, .system] : [.internalMedia])
            guard candidates.isEmpty, node.isInternal != false, node.protectionReasons.isSubset(of: directRoles),
                  [.apfs, .apfsEncrypted, .apfsCaseSensitive, .hfsPlusJournaled, .hfsPlusCaseSensitive].contains(volume.filesystem),
                  admission.protectionReasons.isSubset(of: startupFamily) else { return nil }
            var refusals = admission.reasons.subtracting([.internalMedia, .protectedStorage, .unsupportedFilesystem])
            // The ordinary transfer picker excludes "/" as a destination.
            // Recovery reopens a chosen folder on that mount using its own handle.
            if mount.mountPath == "/" {
                guard mount.hasValidObservationSyntax(allowingRoot: true),
                      catalog.disks.count(where: { $0.volume?.mount?.mountID == mount.mountID }) == 1 else { return nil }
                refusals.remove(.mountChanged)
            }
            guard refusals.isEmpty else { return nil }
            // In a partially labelled graph a recovery role is only safe on a sibling.
            if !propagated && admission.protectionReasons.contains(.recovery) {
                var backing = node
                while backing.id != parentID {
                    guard backing.parentIDs.count == 1, let id = backing.parentIDs.first,
                          let parent = catalog.disk(id: id), !parent.protectionReasons.contains(.recovery) else { return nil }
                    backing = parent
                }
            }
            if systemRoot { return .system }
            return .internalVolume(mount, physical: physical.identity, filesystem: volume.filesystem)
        }

        guard !systemRoot, admission.isEligible, candidates.count == 1, let choice = candidates.first,
              Self.nativeChoice(choice),
              choice.filesystem == volume.filesystem, choice.physicalDisk == physical.identity,
              choice.mount == mount else { return nil }
        return .external(choice)
    }
}
