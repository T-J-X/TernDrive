import DiskDomain
import Foundation
import TransferKit

/// A receipt save suspends the main actor. Recheck later replies against the
/// result of that save, while allowing unrelated requests to make progress.
@MainActor
final class ReceiptUpdateQueue {
    private var waiting: [UUID: [CheckedContinuation<Void, Never>]] = [:]

    func update(_ id: UUID, _ body: @MainActor () async throws -> Void) async rethrows {
        if waiting[id] == nil {
            waiting[id] = []
        } else {
            await withCheckedContinuation { waiting[id, default: []].append($0) }
        }
        defer {
            if waiting[id]?.isEmpty == false { waiting[id]?.removeFirst().resume() }
            else { waiting.removeValue(forKey: id) }
        }
        try await body()
    }
}

/// Manual mount controls describe an existing helper candidate. A displayed
/// read-only NTFS mount can be part of that candidate, never permission by itself.
struct ExistingMountTarget: Identifiable {
    let disk: DiskSnapshot
    let candidate: ExistingProviderMountCandidate?
    var id: DiskIdentity { disk.identity }

    enum Readiness: Equatable {
        case stale, incompleteProtection, ineligible, unqualified, alreadyMounted, unavailable
        case ready, replaceReadOnlyNTFS

        var permitsRequest: Bool { self == .ready || self == .replaceReadOnlyNTFS }
    }

    /// A display name, volume label or free-space refresh leaves the selected
    /// attachment intact. All other observed target facts must still match.
    private func matchesTarget(_ current: DiskSnapshot) -> Bool {
        guard current.identity == disk.identity, current.kind == disk.kind,
              current.parentIDs == disk.parentIDs, current.geometry == disk.geometry,
              current.partitionScheme == disk.partitionScheme, current.partitionExtent == disk.partitionExtent,
              current.partitionUUID == disk.partitionUUID, current.serialNumber == disk.serialNumber,
              current.transport == disk.transport, current.isRemovable == disk.isRemovable,
              current.isInternal == disk.isInternal, current.isWritable == disk.isWritable,
              current.topologyComplete == disk.topologyComplete, current.protectionReasons == disk.protectionReasons,
              let volume = disk.volume, let observed = current.volume else { return false }
        return observed.filesystem == volume.filesystem && observed.uuid == volume.uuid && observed.mount == volume.mount &&
            observed.health == volume.health && observed.encryption == volume.encryption
    }

    func readiness(in catalog: CatalogSnapshot?, qualifiedFilesystems: Set<FilesystemKind>) -> Readiness {
        guard let catalog, catalog.observationsCurrent, let current = catalog.disk(id: disk.id),
              matchesTarget(current) else { return .stale }
        guard catalog.protectionComplete else { return .incompleteProtection }
        if let candidate, ExistingProviderMountPolicy.candidate(for: disk.identity, in: catalog,
            qualifiedFilesystems: qualifiedFilesystems) == candidate {
            return candidate.nativeMount == nil ? .ready : .replaceReadOnlyNTFS
        }
        let access: MountAccessMode = disk.volume?.filesystem == .ntfs ? .readWrite : .readOnly
        guard EligibilityPolicy.evaluateMount(target: disk.identity, access: access, in: catalog).isEligible else {
            return .ineligible
        }
        guard qualifiedFilesystems.contains(disk.volume?.filesystem ?? .unknown) else { return .unqualified }
        if candidate != nil { return .stale }
        return disk.volume?.mount == nil ? .unavailable : .alreadyMounted
    }
}

struct TransferDestinationChoice: Identifiable, Equatable, Sendable {
    let mount: MountIdentity
    let physicalDisk: DiskIdentity
    let label: String
    let filesystem: FilesystemKind
    var freshNTFS: FreshNTFSTransferBinding? = nil
    var existingNTFS: ExistingNTFSTransferBinding? = nil
    var id: UUID { mount.mountID }
}

struct FreshNTFSTransferBinding: Equatable, Sendable {
    let planID: UUID
    let operationID: UUID
    let sessionID: UUID
    let helperEpoch: UUID
    let providerBuild: ProviderBuildIdentity
}

struct ExistingNTFSTransferBinding: Equatable, Sendable {
    let operationID: UUID
    let requestID: UUID
    let sessionID: UUID
    let helperEpoch: UUID
    let providerBuild: ProviderBuildIdentity
}

/// An async copy or backup owns one continuously registered choice. Synthetic
/// callbacks can carry a choice, but never receive a real registration.
struct TransferSelection: Sendable {
    let choice: TransferDestinationChoice
    let registration: TransferMountRegistration?

    func matches(_ other: Self?) -> Bool {
        guard let other else { return false }
        return registration == other.registration && choice.hasSameBinding(as: other.choice)
    }

    /// A newer status for the same operation may describe a different mount.
    /// It cannot replace the identity that the user chose.
    static func reviewedMount(_ selected: MountIdentity?, observed: MountIdentity?,
                              epoch: UUID, owner: UInt32) -> MountIdentity? {
        guard let selected, selected == observed, selected.generation > 0,
              selected.disk.helperEpoch == epoch, selected.ownerUserID == owner,
              selected.accessMode == .readWrite else { return nil }
        return selected
    }

    static func resolve(_ id: UUID?, in choices: [TransferDestinationChoice], simulated: Bool,
                        registration: (MountIdentity) -> TransferMountRegistration?) -> Self? {
        guard let id, let choice = choices.first(where: { $0.id == id }),
              choice.mount.accessMode == .readWrite,
              choice.hasUniqueBinding(in: choices), choice.hasConsistentProvider else { return nil }
        if simulated { return Self(choice: choice, registration: nil) }
        guard let current = registration(choice.mount), current.mount == choice.mount else { return nil }
        return Self(choice: choice, registration: current)
    }
}

// The app and helper have independent attachment namespaces. This join is only
// for choosing the user's intended destination. It never authorizes an action.
private extension DiskIdentity {
    func describesMedia(of other: Self) -> Bool {
        guard let registryEntryID, registryEntryID != 0, registryEntryID == other.registryEntryID,
              !bsdName.isEmpty, bsdName == other.bsdName else { return false }
        return helperEpoch != other.helperEpoch || self == other
    }
}

private extension MountIdentity {
    func describesHelperMount(_ other: Self) -> Bool {
        guard disk.describesMedia(of: other.disk), ownerUserID != nil, ownerUserID == other.ownerUserID,
              !filesystemID.isEmpty, filesystemID == other.filesystemID, accessMode == other.accessMode,
              mountPath.utf8.elementsEqual(other.mountPath.utf8) else { return false }
        return disk.helperEpoch != other.disk.helperEpoch || self == other
    }
}

extension TransferDestinationChoice {
    /// A catalog label can change without replacing a destination. Keep
    /// normal Equatable for the UI so a label refresh still renders.
    func hasSameBinding(as prior: Self?) -> Bool {
        guard let prior else { return false }
        return mount == prior.mount && physicalDisk == prior.physicalDisk && filesystem == prior.filesystem &&
            freshNTFS == prior.freshNTFS && existingNTFS == prior.existingNTFS
    }

    var hasConsistentProvider: Bool {
        if filesystem == .ntfs { return (freshNTFS != nil) != (existingNTFS != nil) }
        return freshNTFS == nil && existingNTFS == nil
    }

    /// A competing claim revokes the selected attachment, even if one row
    /// still matches and the competing row disappears on the next refresh.
    func hasUniqueBinding(in choices: [Self]) -> Bool {
        var found = false
        for candidate in choices where candidate.id == id || candidate.mount.mountPath == mount.mountPath ||
            candidate.mount.filesystemID == mount.filesystemID {
            guard !found, candidate.hasSameBinding(as: self) else { return false }
            found = true
        }
        return found
    }

    /// Verification can be withdrawn for one request while a refresh is
    /// awaiting the helper. Keep the other drives' new observations usable.
    static func withdrawnRequests(from initial: [Self], remaining: [Self]) -> Set<UUID> {
        Set(initial.compactMap { prior in
            guard let request = prior.existingNTFS?.requestID,
                  !remaining.contains(where: { prior.hasSameBinding(as: $0) }) else { return nil }
            return request
        })
    }

    /// A mount can outlive a helper session or a change in physical ancestry.
    /// Retire its old registration before any worker sees the refreshed choices.
    static func changedBindings(from previous: [Self], to current: [Self]) -> Set<MountIdentity> {
        let earlier = Dictionary(grouping: previous, by: \.mount)
        return Set(current.compactMap { choice -> MountIdentity? in
            guard let matches = earlier[choice.mount] else { return nil }
            return matches.count == 1 && choice.hasSameBinding(as: matches.first) ? nil : choice.mount
        })
    }

    /// A picker tag must identify exactly one choice across all providers.
    /// Canonically equivalent paths compete for the same visible name.
    static func merged(native: [Self], helper: Self?, existing: [Self]) -> [Self] {
        let helpers = (helper.map { [$0] } ?? []) + existing
        let helperPaths = Dictionary(grouping: helpers, by: { $0.mount.mountPath })
        let nativePaths = Dictionary(grouping: native, by: { $0.mount.mountPath })
        let ids = Dictionary(grouping: native + helpers, by: \.id)
        // Count claims *before* dropping a path or tag conflict. A hidden
        // claimant at a second path can still shadow a surviving filesystem.
        let filesystems = Dictionary(grouping: native + helpers, by: \.mount.filesystemID)
        let visibleNative = native.filter {
            ids[$0.id]?.count == 1 && filesystems[$0.mount.filesystemID]?.count == 1 &&
                nativePaths[$0.mount.mountPath]?.count == 1 && helperPaths[$0.mount.mountPath] == nil
        }
        return visibleNative + helpers.filter { choice in
            guard ids[choice.id]?.count == 1, helperPaths[choice.mount.mountPath]?.count == 1,
                  let claims = filesystems[choice.mount.filesystemID] else { return false }
            guard let peers = nativePaths[choice.mount.mountPath] else { return claims.count == 1 }
            // A single helper can supersede the same mount observed natively.
            guard claims.count == 2, peers.count == 1, let peer = peers.first, ids[peer.id]?.count == 1,
                  peer.filesystem == choice.filesystem else { return false }
            return peer.mount.describesHelperMount(choice.mount) &&
                peer.physicalDisk.describesMedia(of: choice.physicalDisk)
        }
    }

    /// Only the current native mount or a uniquely matched NTFS helper
    /// destination can represent this Device Details or menu-bar selection.
    static func selected(for node: DiskSnapshot, physical: DiskIdentity, among choices: [Self]) -> Self? {
        guard let volume = node.volume, let observed = volume.mount, observed.disk == node.identity,
              observed.accessMode == .readWrite else { return nil }
        let matches = choices.filter { choice in
            guard choice.filesystem == volume.filesystem else { return false }
            if choice.freshNTFS == nil && choice.existingNTFS == nil {
                return choice.filesystem != .ntfs && choice.mount == observed && choice.physicalDisk == physical
            }
            guard choice.filesystem == .ntfs, node.kind == .partition, node.parentIDs == [physical.attachmentID],
                  (choice.freshNTFS == nil) != (choice.existingNTFS == nil),
                  let epoch = choice.freshNTFS?.helperEpoch ?? choice.existingNTFS?.helperEpoch,
                  choice.mount.disk.helperEpoch == epoch, choice.physicalDisk.helperEpoch == epoch else { return false }
            return observed.describesHelperMount(choice.mount) && physical.describesMedia(of: choice.physicalDisk)
        }
        return matches.count == 1 ? matches.first : nil
    }
}

/// A retained row is useful for selection, but cannot prove either presence
/// or absence of a mount. This value grants no permission to write or eject.
enum VolumeAccessObservation: Equatable, Sendable {
    case unresolved, unmounted, mounted(MountIdentity)

    var mount: MountIdentity? {
        if case .mounted(let value) = self { return value }
        return nil
    }

    static func resolve(_ node: DiskSnapshot, in snapshot: CatalogSnapshot) -> Self {
        guard snapshot.observationsCurrent, snapshot.disks.count <= 4096, let current = snapshot.disk(id: node.id),
              current.identity == node.identity, current.kind == node.kind,
              current.parentIDs == node.parentIDs, current.partitionUUID == node.partitionUUID, node.topologyComplete,
              node.protectionReasons.isDisjoint(with: [.unknownProtection, .unsupportedTopology]),
              let volume = current.volume, let selected = node.volume,
              volume.filesystem == selected.filesystem, volume.uuid == selected.uuid,
              volume.mount == selected.mount, hasCurrentLineage(current, in: snapshot) else { return .unresolved }
        guard let mount = volume.mount else { return .unmounted }
        // Compare the selected path byte-for-byte via MountIdentity. A second
        // row with an equivalent visible path is ambiguous even if bytes differ.
        guard mount.disk == current.identity, mount.hasValidObservationSyntax(allowingRoot: true),
              snapshot.disks.count(where: { row in
                  guard let other = row.volume?.mount else { return false }
                  return mount.mountID == other.mountID || mount.filesystemID == other.filesystemID ||
                      mount.mountPath == other.mountPath
              }) == 1 else { return .unresolved }
        return .mounted(mount)
    }

    /// Uncertainty elsewhere (for example an offline backup) need not hide
    /// what macOS observed on this drive. Follow only its unambiguous parents.
    private static func hasCurrentLineage(_ node: DiskSnapshot, in snapshot: CatalogSnapshot) -> Bool {
        var current = node
        var seen = Set<UUID>()
        while seen.count < 64, seen.insert(current.id).inserted {
            let identity = current.identity
            guard current.topologyComplete, current.kind != .unknown, identity.hasValidObservationSyntax,
                  identity.helperEpoch == node.identity.helperEpoch,
                  snapshot.disks.count(where: {
                      $0.identity.bsdName == identity.bsdName || $0.identity.registryEntryID == identity.registryEntryID
                  }) == 1,
                  current.protectionReasons.isDisjoint(with: [.unknownProtection, .unsupportedTopology]) else { return false }
            if current.parentIDs.isEmpty { return current.kind == .physical || current.kind == .virtual }
            guard current.kind != .physical, current.parentIDs.count == 1,
                  let parent = snapshot.disk(id: current.parentIDs[0]) else { return false }
            current = parent
        }
        return false
    }
}

/// Retain only the reviewed native scope across an asynchronous copy drain.
/// Free-space and naming changes alone cannot substitute for mount identity.
struct NativeActionReview: Sendable {
    enum Action: Sendable { case mount(MountAccessMode), unmount, eject }
    private let target: DiskIdentity
    private let action: Action
    private let affected: [DiskSnapshot]

    private static func decision(_ target: DiskIdentity, _ action: Action,
                                 in snapshot: CatalogSnapshot) -> EligibilityDecision {
        switch action {
        case .mount(let mode): EligibilityPolicy.evaluateMount(target: target, access: mode, in: snapshot)
        case .unmount: EligibilityPolicy.evaluateUnmount(target: target, in: snapshot)
        case .eject: EligibilityPolicy.evaluateEject(target: target, in: snapshot)
        }
    }

    init?(_ target: DiskIdentity, action: Action, in snapshot: CatalogSnapshot) {
        guard snapshot.observationsCurrent else { return nil }
        let result = Self.decision(target, action, in: snapshot)
        guard result.isEligible, result.affectedIdentities.contains(target) else { return nil }
        self.target = target
        self.action = action
        affected = result.affectedIdentities.compactMap { snapshot.disk(id: $0.attachmentID) }
        guard affected.count == result.affectedIdentities.count, matchesRows(in: snapshot) else { return nil }
        if case .mount = action, snapshot.disk(id: target.attachmentID)?.volume?.mount != nil { return nil }
    }

    func isCurrent(in snapshot: CatalogSnapshot?) -> Bool {
        guard let snapshot, snapshot.observationsCurrent else { return false }
        let result = Self.decision(target, action, in: snapshot)
        return result.isEligible && result.affectedIdentities == affected.map(\.identity) && matchesRows(in: snapshot)
    }

    private func matchesRows(in snapshot: CatalogSnapshot) -> Bool {
        affected.allSatisfy { original in
            guard let current = snapshot.disk(id: original.id), current.identity == original.identity,
                  current.identity.hasValidObservationSyntax, current.parentIDs == original.parentIDs,
                  current.kind == original.kind, current.geometry == original.geometry,
                  current.partitionScheme == original.partitionScheme, current.partitionExtent == original.partitionExtent,
                  current.partitionUUID == original.partitionUUID else { return false }
            guard original.volume != nil else { return current.volume == nil }
            return VolumeAccessObservation.resolve(original, in: snapshot) != .unresolved
        }
    }
}

enum FinderTargetObservation {
    enum Route: Equatable {
        case direct, existing(UUID), bitlocker(UUID)
    }

    struct Claim {
        let route: Route
        let mount: MountIdentity
        let available: Bool
    }

    static func isCurrent(node: DiskSnapshot, mount: MountIdentity, in snapshot: CatalogSnapshot) -> Bool {
        VolumeAccessObservation.resolve(node, in: snapshot) == .mounted(mount)
    }

    /// A related but ambiguous or unverified receipt must not fall through
    /// to direct opening. A released receipt is history and supplies no claim.
    static func route(for mount: MountIdentity, claims: [Claim]) -> Route? {
        let related = claims.filter {
            $0.mount.mountPath == mount.mountPath || $0.mount.filesystemID == mount.filesystemID
        }
        if related.isEmpty { return .direct }
        guard related.count == 1, let claim = related.first, claim.available,
              mount.describesHelperMount(claim.mount) else { return nil }
        return claim.route
    }
}

/// A bounded projection of one mount-table entry. A native device must
/// retain its BSD source. A helper-owned mount has a separate media check.
struct FinderMountRow {
    let path: String
    let filesystemID: String
    let owner: UInt32
    let access: MountAccessMode
    let type: String?
    let source: String?

    static func field(_ bytes: some Collection<UInt8>) -> String? {
        guard let end = bytes.firstIndex(of: 0) else { return nil }
        return String(validating: bytes[..<end], as: UTF8.self)
    }

    static func confirms(_ mount: MountIdentity, filesystem: String?, in rows: [Self]) -> Bool {
        // Check for shadowed paths before comparing the filesystem or owner.
        let matches = rows.filter { $0.path == mount.mountPath }
        guard matches.count == 1, let row = matches.first, row.path.utf8.first == UInt8(ascii: "/"),
              !row.path.utf8.contains(0), row.path.utf8.elementsEqual(mount.mountPath.utf8),
              row.filesystemID == mount.filesystemID, row.owner == mount.ownerUserID,
              row.access == mount.accessMode else { return false }
        if let filesystem { return row.type == filesystem }
        return row.source == "/dev/\(mount.disk.bsdName)"
    }
}

/// All mounted-volume navigation goes through this synchronous check on
/// the main actor, including replies that arrive while quit is in progress.
@MainActor
struct FinderMountOpener {
    let isAllowed: () -> Bool
    let open: (URL) -> Bool
    static let disabled = FinderMountOpener(isAllowed: { false }, open: { _ in false })

    func openVerified(_ mount: MountIdentity) -> Bool {
        guard isAllowed(), !Task.isCancelled else { return false }
        let path = mount.mountPath
        guard path.utf8.first == UInt8(ascii: "/"), !path.utf8.contains(0) else { return false }
        if path != "/" {
            let names = path.utf8.dropFirst().split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            guard names.allSatisfy({ !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8) })
            else { return false }
        }
        let url = URL(filePath: path, directoryHint: .isDirectory)
        guard let decoded = try? LocalFileURLSyntax.absolutePath(of: url),
              decoded.utf8.elementsEqual(path.utf8) || decoded.utf8.elementsEqual((path + "/").utf8) else { return false }
        return open(url)
    }
}
