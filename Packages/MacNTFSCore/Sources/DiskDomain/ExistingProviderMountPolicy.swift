import Foundation

/// Advisory preserved-content mount candidate. Only the helper can authorize provider execution.
public struct ExistingProviderMountCandidate: Sendable, Equatable {
    public let target: DiskIdentity
    public let access: MountAccessMode
    public let filesystem: FilesystemKind
    /// The parent and any existing read-only mount must remain identical across review and claim.
    public let physicalDisk: DiskIdentity?
    public let nativeMount: MountIdentity?

    public init(target: DiskIdentity, access: MountAccessMode, filesystem: FilesystemKind,
                physicalDisk: DiskIdentity? = nil, nativeMount: MountIdentity? = nil) {
        self.target = target
        self.access = access
        self.filesystem = filesystem
        self.physicalDisk = physicalDisk
        self.nativeMount = nativeMount
    }
}

/// Qualification is an explicit helper capability, never inferred from filesystem recognition.
public enum ExistingProviderMountPolicy {
    public static func candidate(for target: DiskIdentity, in snapshot: CatalogSnapshot,
                                 qualifiedFilesystems: Set<FilesystemKind>,
                                 qualifiedReadOnlyTargets: Set<DiskIdentity> = []) -> ExistingProviderMountCandidate? {
        guard snapshot.observationsCurrent, snapshot.protectionComplete,
              let node = snapshot.disk(id: target.attachmentID), node.identity == target,
              node.kind == .partition, node.isInternal == false, let volume = node.volume,
              qualifiedFilesystems.contains(volume.filesystem) || qualifiedReadOnlyTargets.contains(target),
              volume.encryption == .none,
              volume.health != .dirty, volume.health != .hibernated, volume.health != .unsupported else { return nil }
        let access: MountAccessMode
        switch volume.filesystem {
        case .ntfs:
            if let mount = volume.mount {
                guard mount.disk == target, mount.accessMode == .readOnly, mount.generation > 0,
                      MountObservationSyntax.validAbsolutePath(mount.mountPath),
                      MountObservationSyntax.validFilesystemID(mount.filesystemID),
                      snapshot.disks.count(where: { disk in
                          guard let other = disk.volume?.mount else { return false }
                          return other.mountID == mount.mountID || other.mountPath == mount.mountPath ||
                              other.filesystemID == mount.filesystemID
                      }) == 1 else { return nil }
            }
            access = qualifiedReadOnlyTargets.contains(target) ? .readOnly : .readWrite
            guard access == .readOnly || node.isWritable == true else { return nil }
        case .ext2, .ext3, .ext4, .btrfs:
            guard volume.mount == nil else { return nil }
            access = .readOnly
        default: return nil
        }
        let decision = EligibilityPolicy.evaluateMount(target: target, access: access, in: snapshot)
        guard decision.isEligible, decision.affectedIdentities == [target],
              let physicalID = decision.physicalDiskID, node.parentIDs == [physicalID],
              let physical = snapshot.disk(id: physicalID),
              [target, physical.identity].allSatisfy({ identity in
                  snapshot.disks.count(where: { $0.identity.registryEntryID == identity.registryEntryID }) == 1
              }) else { return nil }
        return ExistingProviderMountCandidate(target: target, access: access, filesystem: volume.filesystem,
                                              physicalDisk: physical.identity, nativeMount: volume.mount)
    }
}

/// App-lifetime arrival tracking with one attempt per exact attachment, including unsuccessful attempts.
/// Initial devices, disabled arrivals, writable mounts and manual unmount/eject targets are consumed.
/// A new app process establishes a new baseline; it never replays an uncertain prior writable request.
public struct ExistingProviderMountTracker: Sendable {
    private var initialized = false
    private var observedEpoch: UUID?
    private var observed = Set<DiskIdentity>()
    private var suppressed = Set<DiskIdentity>()
    private var eligibleArrivals = Set<DiskIdentity>()
    private var exhausted = false
    private static let maximumObservations = 16_384

    public init() {}

    /// Observe every catalog, including while disabled. Stale catalogs cannot establish arrivals.
    public mutating func candidates(in snapshot: CatalogSnapshot, enabled: Bool,
                                    qualifiedFilesystems: Set<FilesystemKind>,
                                    qualifiedReadOnlyTargets: Set<DiskIdentity> = []) -> [ExistingProviderMountCandidate] {
        guard snapshot.observationsCurrent, !exhausted else { return [] }
        let current = Set(snapshot.disks.map(\.identity))
        let epochs = Set(current.map(\.helperEpoch))
        guard epochs.count <= 1 else { return [] }
        if let epoch = epochs.first {
            if let observedEpoch, observedEpoch != epoch {
                // A restarted catalog gives existing media new identities. It cannot
                // distinguish a new arrival from an uncertain pre-restart request.
                guard current.count <= Self.maximumObservations else {
                    exhausted = true
                    eligibleArrivals.removeAll()
                    return []
                }
                self.observedEpoch = epoch
                observed = current
                suppressed = current
                eligibleArrivals.removeAll()
                return []
            }
            observedEpoch = epoch
        }
        guard observed.count + current.subtracting(observed).count <= Self.maximumObservations else {
            exhausted = true
            eligibleArrivals.removeAll()
            return []
        }
        if !initialized {
            initialized = true
            observed.formUnion(current)
            suppressed.formUnion(current)
            return []
        }
        // Disappearance retires a pending attachment even before a claim. A
        // reattachment must have a fresh identity, including its parent chain.
        suppressed.formUnion(eligibleArrivals.subtracting(current))
        eligibleArrivals.formIntersection(current)
        let arrivals = current.subtracting(observed)
        observed.formUnion(current)
        if enabled {
            eligibleArrivals.formUnion(arrivals)
        } else {
            suppressed.formUnion(current)
            eligibleArrivals.subtract(current)
        }
        for disk in snapshot.disks where disk.volume?.mount != nil &&
            !(disk.volume?.filesystem == .ntfs && disk.volume?.mount?.accessMode == .readOnly) {
            suppressed.insert(disk.identity)
            eligibleArrivals.remove(disk.identity)
        }
        guard enabled else { return [] }
        return snapshot.disks.compactMap { disk in
            guard eligibleArrivals.contains(disk.identity), !isSuppressed(disk, in: snapshot) else { return nil }
            return ExistingProviderMountPolicy.candidate(for: disk.identity, in: snapshot,
                qualifiedFilesystems: qualifiedFilesystems, qualifiedReadOnlyTargets: qualifiedReadOnlyTargets)
        }
    }

    /// Consume before the asynchronous request begins. Failure, cancellation or uncertainty never retries.
    public mutating func claim(_ candidate: ExistingProviderMountCandidate, in snapshot: CatalogSnapshot,
                               qualifiedFilesystems: Set<FilesystemKind>,
                               qualifiedReadOnlyTargets: Set<DiskIdentity> = []) -> Bool {
        guard !exhausted, eligibleArrivals.contains(candidate.target),
              let node = snapshot.disk(id: candidate.target.attachmentID), !isSuppressed(node, in: snapshot),
              ExistingProviderMountPolicy.candidate(for: candidate.target, in: snapshot,
                qualifiedFilesystems: qualifiedFilesystems, qualifiedReadOnlyTargets: qualifiedReadOnlyTargets) == candidate else { return false }
        eligibleArrivals.remove(candidate.target)
        suppressed.insert(candidate.target)
        return true
    }

    /// A deliberate unmount/eject must not be undone, including when a descendant appears later.
    public mutating func suppress(_ target: DiskIdentity, in snapshot: CatalogSnapshot) {
        guard snapshot.disk(id: target.attachmentID)?.identity == target else { return }
        suppressed.insert(target)
        eligibleArrivals.remove(target)
        for node in snapshot.disks where isSuppressed(node, in: snapshot) {
            eligibleArrivals.remove(node.identity)
        }
    }

    private func isSuppressed(_ node: DiskSnapshot, in snapshot: CatalogSnapshot) -> Bool {
        var pending = [node.id]
        var visited = Set<UUID>()
        while let id = pending.popLast() {
            guard visited.insert(id).inserted, visited.count <= 64,
                  let current = snapshot.disk(id: id) else { return true }
            if suppressed.contains(current.identity) { return true }
            pending.append(contentsOf: current.parentIDs)
        }
        return false
    }
}
