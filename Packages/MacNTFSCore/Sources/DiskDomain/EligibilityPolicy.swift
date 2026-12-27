import Foundation

/// The two destructive scopes supported by v1. Neither can silently widen into the other.
public enum FormatScope: String, Sendable, Codable, CaseIterable { case wholeDisk, existingPartition }

/// Machine-readable refusals; incomplete evidence is a refusal, not an invitation to bypass policy.
public enum EligibilityReason: String, Sendable, Codable, Hashable, CaseIterable {
    case targetMissing, targetChanged, unknownIdentity, invalidGraph, incompleteTopology, incompleteProtection
    case internalMedia, unknownLocation, readOnlyMedia, unknownWritability, unsupportedTopology
    case protectedStorage, backupMappingUncertain, invalidScope, missingPartitionGeometry, invalidGeometry
    case staleObservation, mountChanged, readOnlyMount, unsupportedFilesystem
}

/// Admission for ordinary-user file copying, independent of permission to change disk or mount state.
public enum CopyDestinationPolicy {
    /// A current native mount may receive files despite unrelated unresolved backup configuration.
    /// Explicit protection and ambiguity on its physical ancestry still deny copying. The transfer
    /// service must anchor to handles and recheck this mount identity at every publication boundary.
    public static func evaluate(mount: MountIdentity, in catalog: CatalogSnapshot) -> EligibilityDecision {
        let physical = EligibilityPolicy.evaluateVolume(target: mount.disk, in: catalog, action: .copy)
        var reasons = physical.reasons
        reasons.remove(.incompleteProtection)
        if !catalog.observationsCurrent { reasons.insert(.staleObservation) }
        guard let node = catalog.disk(id: mount.disk.attachmentID), let volume = node.volume else {
            return EligibilityDecision(reasons: reasons.union([.mountChanged]), protectionReasons: physical.protectionReasons,
                                       physicalDiskID: physical.physicalDiskID, affectedIdentities: physical.affectedIdentities)
        }
        // Even a read-only or unsupported mount can shadow a destination. Count equivalent
        // visible paths across the full catalog, then require the exact selected mount bytes.
        if volume.mount != mount || !mount.hasValidObservationSyntax() ||
            catalog.disks.count(where: { disk in
                guard let other = disk.volume?.mount else { return false }
                return other.mountID == mount.mountID || other.mountPath == mount.mountPath ||
                    other.filesystemID == mount.filesystemID
            }) != 1 {
            reasons.insert(.mountChanged)
        }
        if mount.accessMode != .readWrite { reasons.insert(.readOnlyMount) }
        if ![FilesystemKind.fat32, .exfat, .apfs, .hfsPlusJournaled].contains(volume.filesystem) {
            reasons.insert(.unsupportedFilesystem)
        }
        return EligibilityDecision(reasons: reasons, protectionReasons: physical.protectionReasons,
                                   physicalDiskID: physical.physicalDiskID, affectedIdentities: physical.affectedIdentities)
    }
}

/// A pure, advisory target policy result. Privileged callers must evaluate their own current discovery.
public struct EligibilityDecision: Sendable, Codable, Equatable {
    public let reasons: Set<EligibilityReason>
    public let protectionReasons: Set<ProtectionReason>
    public let physicalDiskID: UUID?
    public let affectedIdentities: [DiskIdentity]
    public var isEligible: Bool { reasons.isEmpty }

    public init(reasons: Set<EligibilityReason>, protectionReasons: Set<ProtectionReason> = [],
                physicalDiskID: UUID? = nil, affectedIdentities: [DiskIdentity] = []) {
        self.reasons = reasons
        self.protectionReasons = protectionReasons
        self.physicalDiskID = physicalDiskID
        self.affectedIdentities = affectedIdentities
    }

    private enum CodingKeys: String, CodingKey { case reasons, protectionReasons, physicalDiskID, affectedIdentities }

    /// Stable ordering avoids process-randomized Set iteration affecting encoded policy results.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(reasons.sorted { $0.rawValue < $1.rawValue }, forKey: .reasons)
        try container.encode(protectionReasons.sorted { $0.rawValue < $1.rawValue }, forKey: .protectionReasons)
        try container.encodeIfPresent(physicalDiskID, forKey: .physicalDiskID)
        try container.encode(affectedIdentities, forKey: .affectedIdentities)
    }
}

/// Resolves physical backing stores and propagates protection to every sibling before considering scope.
public enum EligibilityPolicy {
    public static func evaluate(target: DiskIdentity, scope: FormatScope, in catalog: CatalogSnapshot) -> EligibilityDecision {
        evaluate(target: target, formatScope: scope, in: catalog)
    }

    /// Shared physical admission for non-format operations; no mount or writable-filesystem promise is implied.
    public static func evaluate(target: DiskIdentity, in catalog: CatalogSnapshot) -> EligibilityDecision {
        evaluate(target: target, formatScope: nil, in: catalog)
    }

    /// Whole-device removal keeps identity and protection checks without requiring writable media.
    public static func evaluateEject(target: DiskIdentity, in catalog: CatalogSnapshot) -> EligibilityDecision {
        evaluate(target: target, formatScope: .wholeDisk, in: catalog, requiresWritableMedia: false)
    }

    /// Existing-volume admission; each provider independently checks supported filesystems and health.
    public static func evaluateMount(target: DiskIdentity, access: MountAccessMode, in catalog: CatalogSnapshot) -> EligibilityDecision {
        evaluateVolume(target: target, in: catalog, action: .mount(access))
    }

    /// Normal unmount may release a read-only volume, while preserving physical protection rules.
    public static func evaluateUnmount(target: DiskIdentity, in catalog: CatalogSnapshot) -> EligibilityDecision {
        evaluateVolume(target: target, in: catalog, action: .unmount)
    }

    fileprivate enum VolumeAction: Equatable { case mount(MountAccessMode), unmount, copy }

    fileprivate static func evaluateVolume(target: DiskIdentity, in catalog: CatalogSnapshot,
                                           action: VolumeAction) -> EligibilityDecision {
        let decision = evaluate(target: target, formatScope: nil, in: catalog,
                                requiresWritableMedia: action == .copy || action == .mount(.readWrite), volumeAction: action)
        guard let selected = catalog.disk(id: target.attachmentID),
              selected.kind == .partition || selected.kind == .apfsVolume,
              let volume = selected.volume, volume.filesystem != .unknown, volume.filesystem != .other,
              action != .unmount || volume.mount != nil else {
            return EligibilityDecision(reasons: decision.reasons.union([.invalidScope]), protectionReasons: decision.protectionReasons,
                                       physicalDiskID: decision.physicalDiskID, affectedIdentities: decision.affectedIdentities)
        }
        return decision
    }

    private static func evaluate(target: DiskIdentity, formatScope: FormatScope?, in catalog: CatalogSnapshot,
                                 requiresWritableMedia: Bool = true, volumeAction: VolumeAction? = nil) -> EligibilityDecision {
        var reasons = Set<EligibilityReason>()
        if !catalog.protectionComplete { reasons.insert(.incompleteProtection) }
        let ids = catalog.disks.map(\.id)
        let names = catalog.disks.map { $0.identity.bsdName }
        guard ids.count <= 4096, Set(ids).count == ids.count, Set(names).count == names.count,
              catalog.disks.allSatisfy({ $0.identity.helperEpoch == target.helperEpoch }) else {
            return EligibilityDecision(reasons: reasons.union([.invalidGraph]))
        }
        let nodes = Dictionary(uniqueKeysWithValues: catalog.disks.map { ($0.id, $0) })
        guard let selected = nodes[target.attachmentID] else {
            return EligibilityDecision(reasons: reasons.union([.targetMissing]))
        }
        guard selected.identity == target else {
            return EligibilityDecision(reasons: reasons.union([.targetChanged]))
        }
        // Validate all links before traversing: an unmapped protected node cannot be assumed unrelated.
        var ancestors: [UUID: Set<UUID>] = [:]
        func resolve(_ id: UUID, visiting: Set<UUID>) -> Set<UUID>? {
            if let cached = ancestors[id] { return cached }
            guard visiting.count < 64, !visiting.contains(id), let node = nodes[id], Set(node.parentIDs).count == node.parentIDs.count else { return nil }
            var result: Set<UUID> = [id]
            for parent in node.parentIDs {
                guard let resolved = resolve(parent, visiting: visiting.union([id])) else { return nil }
                result.formUnion(resolved)
            }
            ancestors[id] = result
            return result
        }
        for id in ids {
            guard resolve(id, visiting: []) != nil else {
                return EligibilityDecision(reasons: reasons.union([.invalidGraph]))
            }
        }
        let stores = ancestors[selected.id, default: []].filter { nodes[$0]?.kind == .physical }
        guard stores.count == 1, let physicalID = stores.first, let physical = nodes[physicalID] else {
            return EligibilityDecision(reasons: reasons.union([.unsupportedTopology]))
        }
        for identity in [selected.identity, physical.identity] {
            if identity.registryEntryID == nil || identity.registryEntryID == 0 || identity.generation == 0 ||
                identity.bsdName.utf8.count > 64 || identity.bsdName.range(of: #"^disk[0-9]+(s[0-9]+)*\z"#, options: .regularExpression) == nil {
                reasons.insert(.unknownIdentity)
            }
        }
        let related = catalog.disks.filter { ancestors[$0.id, default: []].contains(physicalID) }
        let protected = related.reduce(into: Set<ProtectionReason>()) { $0.formUnion($1.protectionReasons) }
        if !protected.isEmpty { reasons.insert(.protectedStorage) }
        if protected.contains(.ambiguousBackupMapping) { reasons.insert(.backupMappingUncertain) }
        if related.contains(where: { !$0.topologyComplete }) { reasons.insert(.incompleteTopology) }
        if !physical.parentIDs.isEmpty || related.contains(where: { node in
            node.kind == .unknown || node.kind == .virtual ||
            ancestors[node.id, default: []].count(where: { nodes[$0]?.kind == .physical }) != 1
        }) { reasons.insert(.unsupportedTopology) }
        switch physical.isInternal {
        case true: reasons.insert(.internalMedia)
        case nil: reasons.insert(.unknownLocation)
        default: break
        }
        if requiresWritableMedia {
            switch physical.isWritable {
            case false: reasons.insert(.readOnlyMedia)
            case nil: reasons.insert(.unknownWritability)
            default: break
            }
        }
        if volumeAction == .copy {
            // The physical drive must pass its own checks above. A writable mount cannot
            // override a contrary observation on its partition or APFS backing chain.
            for id in ancestors[selected.id, default: []] {
                if nodes[id]?.isInternal == true { reasons.insert(.internalMedia) }
                if nodes[id]?.isWritable == false { reasons.insert(.readOnlyMedia) }
            }
        }
        let affected = related.filter { node in
            (formatScope != .existingPartition && volumeAction == nil) || ancestors[node.id, default: []].contains(selected.id)
        }
        switch formatScope {
        case .wholeDisk:
            if selected.kind != .physical { reasons.insert(.invalidScope) }
        case .existingPartition:
            if selected.kind != .partition || selected.parentIDs != [physicalID] ||
                affected.contains(where: { $0.kind == .apfsContainer || $0.kind == .apfsVolume }) ||
                [.apfs, .apfsCaseSensitive, .apfsEncrypted].contains(selected.volume?.filesystem) ||
                (physical.partitionScheme != .gpt && physical.partitionScheme != .mbr) {
                reasons.insert(.invalidScope)
            }
            if let extent = selected.partitionExtent, let geometry = physical.geometry {
                if !GeometryPolicy.validate(extent: extent, on: geometry, scheme: physical.partitionScheme ?? .unknown).isEmpty {
                    reasons.insert(.invalidGeometry)
                }
                let partitions = related.filter { $0.kind == .partition && $0.parentIDs == [physicalID] }
                let extents = partitions.compactMap(\.partitionExtent).sorted { $0.startBytes < $1.startBytes }
                if extents.count != partitions.count { reasons.insert(.missingPartitionGeometry) }
                for (index, siblingExtent) in extents.enumerated() {
                    if !GeometryPolicy.validate(extent: siblingExtent, on: geometry, scheme: physical.partitionScheme ?? .unknown).isEmpty {
                        reasons.insert(.invalidGeometry)
                    }
                    if index > 0 {
                        let previous = extents[index - 1]
                        let end = previous.startBytes.addingReportingOverflow(previous.lengthBytes)
                        if end.overflow || end.partialValue > siblingExtent.startBytes { reasons.insert(.invalidGeometry) }
                    }
                }
            } else { reasons.insert(.missingPartitionGeometry) }
        case nil: break
        }
        return EligibilityDecision(reasons: reasons, protectionReasons: protected, physicalDiskID: physicalID,
                                   affectedIdentities: affected.map(\.identity).sorted { $0.attachmentID.uuidString < $1.attachmentID.uuidString })
    }
}

/// Failures in representability or alignment; provider-qualified size limits remain a separate check.
public enum GeometryIssue: String, Sendable, Codable, Hashable {
    case zeroCapacity, unsupportedLogicalSectorSize, unknownPhysicalSectorSize, invalidPhysicalSectorSize
    case unalignedCapacity, zeroExtent, overflow, outOfBounds, unalignedExtent, unsupportedScheme, mbrAddressOverflow
}

/// Checked arithmetic for observed geometry. Passing this policy is not backend qualification.
public enum GeometryPolicy {
    /// Validates whole-device representability without inferring backend support from theoretical limits.
    public static func validate(_ geometry: DiskGeometry, scheme: PartitionScheme) -> Set<GeometryIssue> {
        var issues = validate(geometry)
        if scheme == .unknown { issues.insert(.unsupportedScheme) }
        if scheme == .mbr, geometry.logicalSectorSize > 0,
           geometry.sizeBytes / UInt64(geometry.logicalSectorSize) > UInt64(UInt32.max) + 1 {
            issues.insert(.mbrAddressOverflow)
        }
        return issues
    }

    public static func validate(_ geometry: DiskGeometry) -> Set<GeometryIssue> {
        var issues = Set<GeometryIssue>()
        if geometry.sizeBytes == 0 { issues.insert(.zeroCapacity) }
        let logical = UInt64(geometry.logicalSectorSize)
        guard logical == 512 || logical == 4096 else {
            issues.insert(.unsupportedLogicalSectorSize)
            return issues
        }
        if geometry.sizeBytes % logical != 0 { issues.insert(.unalignedCapacity) }
        if let physical = geometry.physicalSectorSize {
            if physical < geometry.logicalSectorSize || physical.nonzeroBitCount != 1 || physical % geometry.logicalSectorSize != 0 {
                issues.insert(.invalidPhysicalSectorSize)
            }
        } else { issues.insert(.unknownPhysicalSectorSize) }
        return issues
    }

    public static func validate(extent: PartitionExtent, on geometry: DiskGeometry, scheme: PartitionScheme) -> Set<GeometryIssue> {
        var issues = validate(geometry)
        if extent.lengthBytes == 0 { issues.insert(.zeroExtent) }
        if extent.startBytes == 0 { issues.insert(.outOfBounds) }
        let end = extent.startBytes.addingReportingOverflow(extent.lengthBytes)
        if end.overflow { issues.insert(.overflow) }
        else if end.partialValue > geometry.sizeBytes { issues.insert(.outOfBounds) }
        let logical = UInt64(geometry.logicalSectorSize)
        guard logical > 0 else { return issues }
        if extent.startBytes % logical != 0 || extent.lengthBytes % logical != 0 { issues.insert(.unalignedExtent) }
        if scheme == .unknown { issues.insert(.unsupportedScheme) }
        if scheme == .mbr {
            let start = extent.startBytes / logical
            let length = extent.lengthBytes / logical
            let last = start.addingReportingOverflow(length == 0 ? 0 : length - 1)
            if start > UInt32.max || length > UInt32.max || last.overflow || last.partialValue > UInt32.max {
                issues.insert(.mbrAddressOverflow)
            }
        }
        return issues
    }
}
