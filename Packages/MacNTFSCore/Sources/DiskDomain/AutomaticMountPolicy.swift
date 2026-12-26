import Foundation

/// An advisory request for a newly attached native volume. The mount service revalidates at dispatch.
public struct AutomaticMountCandidate: Sendable, Equatable {
    public let target: DiskIdentity
    public let access: MountAccessMode

    public init(target: DiskIdentity, access: MountAccessMode) {
        self.target = target
        self.access = access
    }
}

/// Pure admission for automatic native mounts. Qualification comes from the executing provider.
/// Existing NTFS never inherits native filesystem qualification or a discovery health assertion.
public enum AutomaticMountPolicy {
    public static func candidate(for target: DiskIdentity, in snapshot: CatalogSnapshot,
                                 qualifiedFilesystems: Set<FilesystemKind>) -> AutomaticMountCandidate? {
        guard snapshot.observationsCurrent, snapshot.protectionComplete,
              let node = snapshot.disk(id: target.attachmentID), node.identity == target,
              let volume = node.volume, volume.mount == nil,
              [.fat12, .fat16, .fat32, .exfat, .apfs, .apfsCaseSensitive,
               .hfsPlusJournaled, .hfsPlusCaseSensitive].contains(volume.filesystem),
              qualifiedFilesystems.contains(volume.filesystem), volume.encryption == .none,
              volume.health != .dirty, volume.health != .hibernated, volume.health != .unsupported,
              EligibilityPolicy.evaluateMount(target: target, access: .readWrite, in: snapshot).isEligible else {
            return nil
        }
        return AutomaticMountCandidate(target: target, access: .readWrite)
    }
}

/// App-lifetime arrival tracking with one attempt per exact attachment, including unsuccessful attempts.
/// Initial devices, disabled arrivals, observed mounts and manual unmount/eject targets are consumed.
/// A new app process establishes a new baseline; it never replays an uncertain prior writable request.
public struct AutomaticMountTracker: Sendable {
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
                                    qualifiedFilesystems: Set<FilesystemKind>) -> [AutomaticMountCandidate] {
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
        for disk in snapshot.disks where disk.volume?.mount != nil {
            suppressed.insert(disk.identity)
            eligibleArrivals.remove(disk.identity)
        }
        guard enabled else { return [] }
        return snapshot.disks.compactMap { disk in
            guard eligibleArrivals.contains(disk.identity), !isSuppressed(disk, in: snapshot) else { return nil }
            return AutomaticMountPolicy.candidate(for: disk.identity, in: snapshot,
                                                   qualifiedFilesystems: qualifiedFilesystems)
        }
    }

    /// Consume before the asynchronous request begins. Failure, cancellation or uncertainty never retries.
    public mutating func claim(_ candidate: AutomaticMountCandidate, in snapshot: CatalogSnapshot,
                               qualifiedFilesystems: Set<FilesystemKind>) -> Bool {
        guard !exhausted, eligibleArrivals.contains(candidate.target),
              let node = snapshot.disk(id: candidate.target.attachmentID), !isSuppressed(node, in: snapshot),
              AutomaticMountPolicy.candidate(for: candidate.target, in: snapshot,
                                             qualifiedFilesystems: qualifiedFilesystems) == candidate else { return false }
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
