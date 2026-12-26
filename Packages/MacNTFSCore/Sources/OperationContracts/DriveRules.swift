import DiskDomain
import Foundation

/// Automatic attachment behavior; none of these preferences grants provider authority.
public enum DriveMountPreference: String, Codable, Sendable, CaseIterable {
    case automatic, readWriteIfQualified, readOnly, never
}

/// Remembered matching facts, never a live device capability or a pathname.
public struct DriveRuleSelector: Codable, Sendable, Hashable {
    public let filesystem: FilesystemKind
    public let volumeUUID: String?
    public let partitionUUID: String?
    public let physicalSerial: String?
    public let physicalGeometry: DiskGeometry
    public let partitionExtent: PartitionExtent

    public init(filesystem: FilesystemKind, volumeUUID: String?, partitionUUID: String?,
                physicalSerial: String?, physicalGeometry: DiskGeometry, partitionExtent: PartitionExtent) {
        self.filesystem = filesystem; self.volumeUUID = volumeUUID; self.partitionUUID = partitionUUID
        self.physicalSerial = physicalSerial; self.physicalGeometry = physicalGeometry
        self.partitionExtent = partitionExtent
    }
}

/// A helper-created remembered preference for one unambiguous existing volume.
public struct DriveRule: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let selector: DriveRuleSelector
    public let displayName: String
    public let mountPreference: DriveMountPreference
    public let openFinderAfterMount: Bool
    public let backupJobID: UUID?

    public init(id: UUID = UUID(), selector: DriveRuleSelector, displayName: String,
                mountPreference: DriveMountPreference, openFinderAfterMount: Bool, backupJobID: UUID?) {
        self.id = id; self.selector = selector; self.displayName = displayName
        self.mountPreference = mountPreference; self.openFinderAfterMount = openFinderAfterMount
        self.backupJobID = backupJobID
    }
}

/// Save requests identify a current helper attachment; the helper derives all remembered matching facts.
public struct DriveRuleUpdate: Codable, Sendable, Equatable {
    public let ruleID: UUID?
    public let target: DiskIdentity
    public let mountPreference: DriveMountPreference
    public let openFinderAfterMount: Bool
    public let backupJobID: UUID?

    public init(ruleID: UUID? = nil, target: DiskIdentity, mountPreference: DriveMountPreference,
                openFinderAfterMount: Bool, backupJobID: UUID?) {
        self.ruleID = ruleID; self.target = target; self.mountPreference = mountPreference
        self.openFinderAfterMount = openFinderAfterMount; self.backupJobID = backupJobID
    }
}

/// Inactive rules block automatic fallback until the user reauthorizes or removes them.
public struct DriveRulesStatus: Codable, Sendable, Equatable {
    public let rules: [DriveRule]
    public let inactiveRuleIDs: [UUID]
    public let automaticMountingEnabled: Bool

    public init(rules: [DriveRule], inactiveRuleIDs: [UUID] = [], automaticMountingEnabled: Bool) {
        self.rules = rules; self.inactiveRuleIDs = inactiveRuleIDs
        self.automaticMountingEnabled = automaticMountingEnabled
    }
}

/// An advisory choice which still requires current helper admission and independent volume inspection.
public enum DriveRuleDecision: Sendable, Equatable {
    case noRule
    case blocked
    case mount(ExistingVolumeMountIntent, DriveRule)
}

/// Pure selector and access checks shared by presentation and authoritative helper admission.
public enum DriveRulePolicy {
    public static let maximumRules = 32

    /// Simple physical partitions only. A name, size, or serial without a filesystem/partition UUID is insufficient.
    public static func selector(for target: DiskIdentity, in catalog: CatalogSnapshot) -> DriveRuleSelector? {
        guard catalog.observationsCurrent, catalog.protectionComplete, catalog.disks.count <= 4096,
              Set(catalog.disks.map(\.id)).count == catalog.disks.count,
              catalog.disks.allSatisfy({ $0.identity.helperEpoch == target.helperEpoch }),
              let disk = catalog.disk(id: target.attachmentID), disk.identity == target,
              disk.kind == .partition, disk.topologyComplete, disk.parentIDs.count == 1,
              let physical = catalog.disk(id: disk.parentIDs[0]), physical.kind == .physical,
              physical.parentIDs.isEmpty, physical.topologyComplete,
              let geometry = physical.geometry, geometry.sizeBytes > 0,
              geometry.logicalSectorSize >= 512, geometry.logicalSectorSize <= 65_536,
              geometry.logicalSectorSize.nonzeroBitCount == 1,
              let extent = disk.partitionExtent, extent.lengthBytes > 0,
              extent.startBytes <= geometry.sizeBytes, extent.lengthBytes <= geometry.sizeBytes - extent.startBytes,
              extent.startBytes % UInt64(geometry.logicalSectorSize) == 0,
              extent.lengthBytes % UInt64(geometry.logicalSectorSize) == 0,
              bounded(extent.typeIdentifier, maximum: 128),
              let volume = disk.volume, [.ntfs, .ext2, .ext3, .ext4, .btrfs].contains(volume.filesystem)
        else { return nil }
        let volumeID = normalizedID(volume.uuid), partitionID = normalizedID(disk.partitionUUID)
        guard volumeID != nil || partitionID != nil,
              volume.uuid == nil || volumeID != nil, disk.partitionUUID == nil || partitionID != nil,
              physical.serialNumber == nil || bounded(physical.serialNumber!, maximum: 256) else { return nil }
        return DriveRuleSelector(filesystem: volume.filesystem, volumeUUID: volumeID, partitionUUID: partitionID,
            physicalSerial: physical.serialNumber, physicalGeometry: geometry, partitionExtent: extent)
    }

    /// Reject matching clones even when the other matching volume is protected or currently mounted.
    public static func isUnique(_ selector: DriveRuleSelector, target: DiskIdentity, in catalog: CatalogSnapshot) -> Bool {
        let matches = catalog.disks.filter {
            sharesIdentity(selector, volumeUUID: normalizedID($0.volume?.uuid), partitionUUID: normalizedID($0.partitionUUID))
        }
        return matches.count == 1 && matches.first?.identity == target
    }

    /// Shared filesystem/partition IDs with changed observations require review, never global fallback.
    public static func sharesIdentity(_ first: DriveRuleSelector, _ second: DriveRuleSelector) -> Bool {
        sharesIdentity(first, volumeUUID: second.volumeUUID, partitionUUID: second.partitionUUID)
    }

    private static func sharesIdentity(_ selector: DriveRuleSelector, volumeUUID: String?, partitionUUID: String?) -> Bool {
        (selector.volumeUUID != nil && selector.volumeUUID == volumeUUID) ||
            (selector.partitionUUID != nil && selector.partitionUUID == partitionUUID)
    }

    public static func decision(for target: DiskIdentity, in catalog: CatalogSnapshot, rules: [DriveRule],
                                inactiveRuleIDs: Set<UUID> = [], capabilities: [ExistingMountCapability]) -> DriveRuleDecision {
        guard rules.count <= maximumRules, Set(rules.map(\.id)).count == rules.count else { return .blocked }
        guard let selector = selector(for: target, in: catalog) else {
            // Unreadable remembered identity facts cannot safely choose the global fallback.
            return rules.isEmpty ? .noRule : .blocked
        }
        let matches = rules.filter { sharesIdentity($0.selector, selector) }
        guard !matches.isEmpty else { return .noRule }
        guard matches.count == 1, let rule = matches.first, rule.selector == selector,
              !inactiveRuleIDs.contains(rule.id), isUnique(selector, target: target, in: catalog),
              let volume = catalog.disk(id: target.attachmentID)?.volume,
              volume.encryption == .none, ![.dirty, .hibernated, .unsupported].contains(volume.health)
        else { return .blocked }
        let choices: [MountAccessMode]
        switch rule.mountPreference {
        case .never: return .blocked
        case .readOnly: choices = [.readOnly]
        case .readWriteIfQualified: choices = [.readWrite]
        case .automatic: choices = [.readWrite, .readOnly]
        }
        guard let access = choices.first(where: { access in
            capabilities.contains(where: { $0.filesystem == selector.filesystem && $0.access == access }) &&
                ExistingVolumeMountIntent(target: target, filesystem: selector.filesystem, access: access).hasSupportedShape &&
                EligibilityPolicy.evaluateMount(target: target, access: access, in: catalog).isEligible
        }),
              volume.mount == nil || (selector.filesystem == .ntfs && volume.mount?.accessMode == .readOnly)
        else { return .blocked }
        return .mount(.init(target: target, filesystem: selector.filesystem, access: access), rule)
    }

    private static func normalizedID(_ value: String?) -> String? {
        guard let value, bounded(value, maximum: 128), value.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { return nil }
        return value.uppercased()
    }
    private static func bounded(_ value: String, maximum: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= maximum &&
            !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }
}

/// In-memory only: recovered mounts and app/helper restarts cannot recreate after-mount actions.
public struct DriveRulePostMountIntent: Sendable {
    private let requestID: UUID
    private let intent: ExistingVolumeMountIntent
    private let sessionID: UUID
    private let rule: DriveRule
    private var consumed = false

    public init(requestID: UUID, intent: ExistingVolumeMountIntent, sessionID: UUID, rule: DriveRule) {
        self.requestID = requestID; self.intent = intent; self.sessionID = sessionID; self.rule = rule
    }

    /// Consume before Finder or a backup is invoked, including failures or unavailable destinations.
    public mutating func consume(status: ExistingVolumeMountStatus, sessionID: UUID?, helperEpoch: UUID?,
                                 mountVerified: Bool) -> DriveRule? {
        guard !consumed else { return nil }
        guard status.requestID == requestID, status.intent == intent, sessionID == self.sessionID,
              helperEpoch == intent.target.helperEpoch else { consumed = true; return nil }
        guard status.phase == .mounted else {
            if status.phase != .accepted && status.phase != .preparing && status.phase != .mounting { consumed = true }
            return nil
        }
        consumed = true
        guard mountVerified, let mount = status.mount, mount.disk == intent.target,
              mount.accessMode == intent.access else { return nil }
        return rule
    }
}
