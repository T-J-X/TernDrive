import Foundation

/// User intent, before independent helper discovery, provider checks, or confirmation.
public struct FormatDraft: Sendable, Codable, Hashable {
    public let target: DiskIdentity
    public let scope: FormatScope
    public let filesystem: FilesystemKind
    public let scheme: PartitionScheme?
    public let label: String

    public init(target: DiskIdentity, scope: FormatScope, filesystem: FilesystemKind, scheme: PartitionScheme? = nil, label: String) {
        self.target = target
        self.scope = scope
        self.filesystem = filesystem
        self.scheme = scheme
        self.label = label
    }
}

/// An explicit selected-partition type change; it grants no permission to alter extents or siblings.
public struct PartitionTypeChange: Sendable, Codable, Hashable {
    public let previous: String
    public let replacement: String

    public init(previous: String, replacement: String) {
        self.previous = previous
        self.replacement = replacement
    }
}

/// Original geometry and metadata that a simple-partition reformat must preserve and verify.
public struct PartitionPreservation: Sendable, Codable, Equatable {
    public let physicalDisk: DiskIdentity
    public let scheme: PartitionScheme
    public let targetExtent: PartitionExtent
    public let siblingExtents: [UUID: PartitionExtent]
    public let typeChange: PartitionTypeChange?

    public init(physicalDisk: DiskIdentity, scheme: PartitionScheme, targetExtent: PartitionExtent, siblingExtents: [UUID: PartitionExtent],
                typeChange: PartitionTypeChange? = nil) {
        self.physicalDisk = physicalDisk
        self.scheme = scheme
        self.targetExtent = targetExtent
        self.siblingExtents = siblingExtents
        self.typeChange = typeChange
    }

    private struct Sibling: Codable {
        let id: UUID
        let extent: PartitionExtent
    }
    private enum CodingKeys: String, CodingKey { case physicalDisk, scheme, targetExtent, siblingExtents, typeChange }

    /// Uses a sorted sibling array so JSON sortedKeys produces a stable helper digest.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(physicalDisk, forKey: .physicalDisk)
        try container.encode(scheme, forKey: .scheme)
        try container.encode(targetExtent, forKey: .targetExtent)
        try container.encode(siblingExtents.map { Sibling(id: $0.key, extent: $0.value) }.sorted { $0.id.uuidString < $1.id.uuidString }, forKey: .siblingExtents)
        try container.encodeIfPresent(typeChange, forKey: .typeChange)
    }

    /// Duplicate sibling records are malformed rather than silently overwritten during decoding.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        physicalDisk = try container.decode(DiskIdentity.self, forKey: .physicalDisk)
        scheme = try container.decode(PartitionScheme.self, forKey: .scheme)
        targetExtent = try container.decode(PartitionExtent.self, forKey: .targetExtent)
        let siblings = try container.decode([Sibling].self, forKey: .siblingExtents)
        guard Set(siblings.map(\.id)).count == siblings.count else {
            throw DecodingError.dataCorruptedError(forKey: .siblingExtents, in: container, debugDescription: "Duplicate sibling identity")
        }
        siblingExtents = Dictionary(uniqueKeysWithValues: siblings.map { ($0.id, $0.extent) })
        typeChange = try container.decodeIfPresent(PartitionTypeChange.self, forKey: .typeChange)
    }
}

/// Exact output geometry reviewed for a whole-disk operation; it is never an implicit formatter default.
public struct WholeDiskLayout: Sendable, Codable, Equatable {
    public let geometry: DiskGeometry
    public let scheme: PartitionScheme
    public let partitions: [PartitionExtent]

    public init(geometry: DiskGeometry, scheme: PartitionScheme, partitions: [PartitionExtent]) {
        self.geometry = geometry
        self.scheme = scheme
        self.partitions = partitions
    }
}

/// An immutable helper plan. Only the helper owns single-use admission, canonical digesting, and authorization.
public struct PreparedOperation: Sendable, Codable, Equatable, Identifiable {
    public let id: UUID
    public let requestID: UUID
    public let clientSessionID: UUID
    public let helperEpoch: UUID
    public let draft: FormatDraft
    public let topologyRevision: UInt64
    public let affectedIdentities: [DiskIdentity]
    public let providerBuild: ProviderBuildIdentity
    public let createdAt: Date
    public let expiresAt: Date
    public let digest: String
    public let partitionPreservation: PartitionPreservation?
    public let wholeDiskLayout: WholeDiskLayout?

    public init(id: UUID, requestID: UUID, clientSessionID: UUID, helperEpoch: UUID, draft: FormatDraft,
                topologyRevision: UInt64, affectedIdentities: [DiskIdentity], providerBuild: ProviderBuildIdentity,
                createdAt: Date, expiresAt: Date, digest: String = "", partitionPreservation: PartitionPreservation? = nil,
                wholeDiskLayout: WholeDiskLayout? = nil) {
        self.id = id
        self.requestID = requestID
        self.clientSessionID = clientSessionID
        self.helperEpoch = helperEpoch
        self.draft = draft
        self.topologyRevision = topologyRevision
        self.affectedIdentities = affectedIdentities
        self.providerBuild = providerBuild
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.digest = digest
        self.partitionPreservation = partitionPreservation
        self.wholeDiskLayout = wholeDiskLayout
    }

    /// Produces a copy for canonical helper digest generation or attachment without mutating any plan facts.
    public func withDigest(_ digest: String) -> PreparedOperation {
        PreparedOperation(id: id, requestID: requestID, clientSessionID: clientSessionID, helperEpoch: helperEpoch,
                          draft: draft, topologyRevision: topologyRevision, affectedIdentities: affectedIdentities,
                          providerBuild: providerBuild, createdAt: createdAt, expiresAt: expiresAt, digest: digest,
                          partitionPreservation: partitionPreservation, wholeDiskLayout: wholeDiskLayout)
    }
}

/// Conservative label validation failures; provider-specific qualification can narrow these limits.
public enum LabelIssue: String, Sendable, Codable, Hashable {
    case empty, reservedName, controlCharacter, pathSeparator, forbiddenCharacter, tooLong, unsupportedEncoding
}

/// Checks labels as data, never as filenames, root paths, shell fragments, or executable options.
public enum LabelPolicy {
    public static func validate(_ label: String, for filesystem: FilesystemKind) -> Set<LabelIssue> {
        var issues = Set<LabelIssue>()
        if label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.insert(.empty) }
        if label == "." || label == ".." { issues.insert(.reservedName) }
        if label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { issues.insert(.controlCharacter) }
        if label.utf8.contains(47) || label.utf8.contains(92) { issues.insert(.pathSeparator) }
        switch filesystem {
        case .fat12, .fat16, .fat32:
            if label.utf8.count > 11 { issues.insert(.tooLong) }
            if !label.unicodeScalars.allSatisfy(\.isASCII) { issues.insert(.unsupportedEncoding) }
            if label.unicodeScalars.contains(where: { "\"*+,./:;<=>?[\\]|".unicodeScalars.contains($0) }) { issues.insert(.forbiddenCharacter) }
        case .exfat:
            if label.utf16.count > 11 { issues.insert(.tooLong) }
            if label.unicodeScalars.contains(where: { "\"*/:<>?\\|".unicodeScalars.contains($0) }) { issues.insert(.forbiddenCharacter) }
        case .ntfs:
            if label.utf16.count > 32 { issues.insert(.tooLong) }
            if label.unicodeScalars.contains(where: { "\"*/:<>?\\|".unicodeScalars.contains($0) }) { issues.insert(.forbiddenCharacter) }
        case .hfsPlusJournaled, .hfsPlusCaseSensitive:
            if label.utf16.count > 255 { issues.insert(.tooLong) }
            if label.unicodeScalars.contains(":") { issues.insert(.forbiddenCharacter) }
        default:
            if label.utf8.count > 255 { issues.insert(.tooLong) }
        }
        return issues
    }
}

/// Reasons a draft cannot be prepared, independently of provider readiness.
public enum DraftIssue: String, Sendable, Codable, Hashable {
    case unsupportedFilesystem, invalidLabel, schemeRequired, schemeNotAllowed, ineligibleTarget, invalidGeometry
}

/// Pure validation shared for presentation and independently repeated by the privileged helper.
public enum FormatDraftPolicy {
    public static func validate(_ draft: FormatDraft, in catalog: CatalogSnapshot) -> Set<DraftIssue> {
        var issues = Set<DraftIssue>()
        if !draft.filesystem.isV1FormatCandidate { issues.insert(.unsupportedFilesystem) }
        if !LabelPolicy.validate(draft.label, for: draft.filesystem).isEmpty { issues.insert(.invalidLabel) }
        switch draft.scope {
        case .wholeDisk:
            if draft.scheme != .gpt && draft.scheme != .mbr { issues.insert(.schemeRequired) }
        case .existingPartition:
            if draft.scheme != nil { issues.insert(.schemeNotAllowed) }
        }
        if !EligibilityPolicy.evaluate(target: draft.target, scope: draft.scope, in: catalog).isEligible { issues.insert(.ineligibleTarget) }
        if let geometry = catalog.disk(id: draft.target.attachmentID)?.geometry {
            let geometryIssues = draft.scope == .wholeDisk ? GeometryPolicy.validate(geometry, scheme: draft.scheme ?? .unknown) : GeometryPolicy.validate(geometry)
            if !geometryIssues.isEmpty { issues.insert(.invalidGeometry) }
        } else { issues.insert(.invalidGeometry) }
        return issues
    }
}

/// Staleness or inconsistency requires a newly prepared plan and fresh confirmation.
public enum PlanInvalidation: String, Sendable, Codable, Hashable {
    case helperRestarted, sessionChanged, expired, invalidLifetime, confirmationChanged, topologyChanged
    case providerChanged, targetChanged, affectedScopeChanged, ineligibleTarget, invalidDraft, preservationChanged
}

/// Revalidates a plan against current helper observations; no persisted plan alone authorizes use.
public enum PreparedOperationPolicy {
    public static func validate(_ plan: PreparedOperation, in catalog: CatalogSnapshot, helperEpoch: UUID,
                                clientSessionID: UUID, providerBuild: ProviderBuildIdentity,
                                confirmedDigest: String, now: Date) -> Set<PlanInvalidation> {
        var issues = Set<PlanInvalidation>()
        if plan.helperEpoch != helperEpoch || plan.draft.target.helperEpoch != helperEpoch { issues.insert(.helperRestarted) }
        if plan.clientSessionID != clientSessionID { issues.insert(.sessionChanged) }
        if now >= plan.expiresAt { issues.insert(.expired) }
        if !plan.createdAt.timeIntervalSinceReferenceDate.isFinite || !plan.expiresAt.timeIntervalSinceReferenceDate.isFinite ||
            !now.timeIntervalSinceReferenceDate.isFinite ||
            now < plan.createdAt || plan.expiresAt <= plan.createdAt || plan.expiresAt.timeIntervalSince(plan.createdAt) > 300 {
            issues.insert(.invalidLifetime)
        }
        if plan.digest.isEmpty || confirmedDigest != plan.digest { issues.insert(.confirmationChanged) }
        if catalog.revision != plan.topologyRevision { issues.insert(.topologyChanged) }
        if plan.providerBuild != providerBuild { issues.insert(.providerChanged) }
        if catalog.disk(id: plan.draft.target.attachmentID)?.identity != plan.draft.target { issues.insert(.targetChanged) }
        let decision = EligibilityPolicy.evaluate(target: plan.draft.target, scope: plan.draft.scope, in: catalog)
        if !decision.isEligible { issues.insert(.ineligibleTarget) }
        if !FormatDraftPolicy.validate(plan.draft, in: catalog).isEmpty { issues.insert(.invalidDraft) }
        if Set(plan.affectedIdentities).count != plan.affectedIdentities.count ||
            Set(plan.affectedIdentities) != Set(decision.affectedIdentities) { issues.insert(.affectedScopeChanged) }
        if plan.draft.scope == .existingPartition {
            guard let preservation = plan.partitionPreservation, let physicalID = decision.physicalDiskID,
                  let target = catalog.disk(id: plan.draft.target.attachmentID),
                  preservation.physicalDisk == catalog.disk(id: physicalID)?.identity,
                  preservation.scheme == catalog.disk(id: physicalID)?.partitionScheme,
                  preservation.targetExtent == target.partitionExtent else {
                return issues.union([.preservationChanged])
            }
            let siblings = catalog.disks.filter { $0.kind == .partition && $0.parentIDs.contains(physicalID) && $0.id != target.id }
            let extents = siblings.compactMap { node in node.partitionExtent.map { (node.id, $0) } }
            if extents.count != siblings.count || Dictionary(uniqueKeysWithValues: extents) != preservation.siblingExtents ||
                (preservation.typeChange != nil && preservation.typeChange?.previous != preservation.targetExtent.typeIdentifier) {
                issues.insert(.preservationChanged)
            }
        } else if plan.partitionPreservation != nil { issues.insert(.preservationChanged) }
        return issues
    }
}
