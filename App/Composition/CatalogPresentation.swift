import DiskDomain
import Foundation

enum CatalogPresentation {
    static func readinessFixtureCatalog(_ name: String) -> CatalogSnapshot {
        let epoch = UUID(uuidString: "00000000-0000-0000-0000-000000000080")!
        let physical = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(uuidString: "00000000-0000-0000-0000-000000000081")!,
            generation: 1, bsdName: "disk80", registryEntryID: 800)
        let partition = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(uuidString: "00000000-0000-0000-0000-000000000082")!,
            generation: name == "readinessReplaced" ? 2 : 1, bsdName: "disk80s1", registryEntryID: name == "readinessReplaced" ? 802 : 801)
        let native = ["readinessNative", "readinessIncomplete", "readinessProtected", "readinessStale", "readinessBusy", "readinessUnknown"].contains(name)
        let filesystem: FilesystemKind = native ? .exfat : name == "readinessLinuxRO" ? .ext4 : .ntfs
        let readOnly = ["readinessNTFSReadOnly", "readinessLinuxRO"].contains(name)
        let mount = MountIdentity(mountID: UUID(uuidString: "00000000-0000-0000-0000-000000000083")!, generation: partition.generation,
            disk: partition, filesystemID: name == "readinessReplaced" ? "fixture:replacement" : "fixture:readiness", mountPath: "/Volumes/Fixture Readiness",
            accessMode: readOnly ? .readOnly : .readWrite, ownerUserID: getuid())
        return CatalogSnapshot(revision: 1, disks: [
            DiskSnapshot(identity: physical, displayName: "Fixture USB Drive", kind: .physical,
                geometry: DiskGeometry(sizeBytes: 64_000_000_000, logicalSectorSize: 512, physicalSectorSize: 512),
                isInternal: false, isRemovable: true, isWritable: true, transport: "USB", partitionScheme: .gpt,
                protectionReasons: ["readinessProtected", "readinessNTFSProtected"].contains(name) ? [.startup] : [], topologyComplete: true),
            DiskSnapshot(identity: partition, displayName: "Fixture Data", kind: .partition, parentIDs: [physical.attachmentID],
                isInternal: false, isRemovable: true, isWritable: true,
                volume: VolumeSnapshot(filesystem: filesystem, label: "Fixture Data", mount: mount, health: .clean, encryption: .none),
                topologyComplete: true)
        ], protectionComplete: !["readinessIncomplete", "readinessNTFSIncomplete"].contains(name), observationsCurrent: name != "readinessStale")
    }

    static func devices(from snapshot: CatalogSnapshot) -> [DevicePresentation] {
        let roots = snapshot.disks.filter { $0.kind == .physical || $0.parentIDs.isEmpty }
        return roots.map { disk in
            let descendants = descendants(of: disk.id, in: snapshot)
            let protected = disk.isInternal == true || descendants.contains { !$0.protectionReasons.isEmpty }
            let decision = EligibilityPolicy.evaluate(target: disk.identity, scope: .wholeDisk, in: snapshot)
            return DevicePresentation(
                id: selectionID(disk.identity), name: disk.displayName, locator: disk.identity.bsdName,
                sizeBytes: disk.geometry.flatMap { Int64(exactly: $0.sizeBytes) }, transport: disk.transport,
                isProtected: protected,
                restriction: decision.isEligible ? nil : restriction(for: decision),
                volumes: descendants.compactMap { node in
                    guard let volume = node.volume else { return nil }
                    return VolumePresentation(id: selectionID(node.identity), name: volume.label ?? node.displayName,
                        filesystem: filesystemName(volume.filesystem), filesystemKind: volume.filesystem, isReadOnly: volume.mount?.accessMode != .readWrite,
                        mountPath: volume.mount?.mountPath)
                }
            )
        }
    }

    static func destinations(from snapshot: CatalogSnapshot) -> [TransferDestinationChoice] {
        guard snapshot.observationsCurrent else { return [] }
        return snapshot.disks.compactMap { disk in
            guard let volume = disk.volume, let mount = volume.mount else { return nil }
            guard [.fat12, .fat16, .fat32, .exfat, .apfs, .apfsCaseSensitive, .hfsPlusJournaled, .hfsPlusCaseSensitive]
                .contains(volume.filesystem) else { return nil }
            let admission = CopyDestinationPolicy.evaluate(mount: mount, in: snapshot)
            guard admission.isEligible, let physicalID = admission.physicalDiskID,
                  let physicalDisk = snapshot.disk(id: physicalID)?.identity else { return nil }
            return TransferDestinationChoice(mount: mount, physicalDisk: physicalDisk, label: volume.label ?? disk.displayName,
                                             filesystem: volume.filesystem)
        }
    }

    static func mergedDestinations(native: [TransferDestinationChoice], helper: TransferDestinationChoice?,
                                   existing: [TransferDestinationChoice] = []) -> [TransferDestinationChoice] {
        let helpers = (helper.map { [$0] } ?? []) + existing
        let paths = Dictionary(grouping: helpers, by: { $0.mount.mountPath })
        let identities = Dictionary(grouping: helpers, by: \.id)
        // Paths only suppress duplicate presentation; ambiguous helper choices grant no copy authority.
        let unique = helpers.filter { paths[$0.mount.mountPath]?.count == 1 && identities[$0.id]?.count == 1 }
        return native.filter { paths[$0.mount.mountPath] == nil } + unique
    }

    static func descendants(of id: UUID, in snapshot: CatalogSnapshot) -> [DiskSnapshot] {
        var ids: Set<UUID> = [id]
        var changed = true
        while changed {
            let previous = ids.count
            for node in snapshot.disks where !ids.isDisjoint(with: node.parentIDs) { ids.insert(node.id) }
            changed = previous != ids.count
        }
        return snapshot.disks.filter { ids.contains($0.id) }
    }

    static func selectionID(_ identity: DiskIdentity) -> String {
        "\(identity.helperEpoch)-\(identity.attachmentID)-\(identity.generation)"
    }

    private static func restriction(for decision: EligibilityDecision) -> String {
        if decision.reasons.contains(.internalMedia) { return String(localized: "Internal storage is protected.") }
        if decision.reasons.contains(.protectedStorage) { return String(localized: "This device contains protected system, recovery, or backup storage, or its protection is uncertain.") }
        if decision.reasons.contains(.incompleteProtection) { return String(localized: "System and backup protection checks are incomplete. Disk operations remain unavailable.") }
        if decision.reasons.contains(.readOnlyMedia) { return String(localized: "The device reports read-only media.") }
        return String(localized: "The device topology or identity could not be fully validated. Disk operations remain unavailable.")
    }

    private static func filesystemName(_ kind: FilesystemKind) -> String {
        switch kind {
        case .ntfs: "NTFS"
        case .ext2: "ext2"
        case .ext3: "ext3"
        case .ext4: "ext4"
        case .btrfs: "Btrfs"
        case .fat12: "FAT12"
        case .fat16: "FAT16"
        case .fat32: "FAT32"
        case .exfat: "exFAT"
        case .apfs: "APFS"
        case .apfsCaseSensitive: String(localized: "APFS (Case-sensitive)")
        case .apfsEncrypted: String(localized: "APFS (Encrypted)")
        case .hfsPlusJournaled: String(localized: "Mac OS Extended (Journaled)")
        case .hfsPlusCaseSensitive: String(localized: "Mac OS Extended (Case-sensitive)")
        case .bitlocker: "BitLocker"
        case .other: String(localized: "Unsupported filesystem")
        case .unknown: String(localized: "Unknown")
        }
    }
}
