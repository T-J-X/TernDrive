import Foundation

public struct WholeDeviceSelectionRequest: Sendable, Equatable {
    public let target: DiskIdentity
    public let catalog: CatalogSnapshot
    public let capturedAt: Date

    public init(target: DiskIdentity, catalog: CatalogSnapshot, capturedAt: Date = Date()) {
        self.target = target
        self.catalog = catalog
        self.capturedAt = capturedAt
    }
}

public enum WholeDeviceSelectionFailure: Error, Sendable, Equatable {
    case staleRequest, staleCatalog, changedDevice, ambiguousDevice, ineligibleDevice
}

public enum WholeDeviceSelectionPolicy {
    public static let maximumAge: TimeInterval = 30

    public static func select(_ request: WholeDeviceSelectionRequest, in helperCatalog: CatalogSnapshot,
                              now: Date = Date()) throws(WholeDeviceSelectionFailure) -> DiskSnapshot {
        let age = now.timeIntervalSince(request.capturedAt)
        guard age.isFinite, age >= 0, age <= maximumAge else { throw .staleRequest }
        let catalogAge = now.timeIntervalSince(helperCatalog.observedAt)
        guard request.catalog.observationsCurrent, request.catalog.protectionComplete,
              helperCatalog.observationsCurrent, helperCatalog.protectionComplete,
              helperCatalog.observedAt >= request.capturedAt,
              catalogAge.isFinite, catalogAge >= 0, catalogAge <= maximumAge else { throw .staleCatalog }
        guard let advisory = request.catalog.disk(id: request.target.attachmentID),
              advisory.identity == request.target, advisory.kind == .physical else { throw .changedDevice }
        guard EligibilityPolicy.evaluate(target: advisory.identity, scope: .wholeDisk, in: request.catalog).isEligible,
              let registryID = advisory.identity.registryEntryID, registryID != 0 else { throw .ineligibleDevice }
        let matches = helperCatalog.disks.filter { $0.identity.registryEntryID == registryID }
        guard matches.count <= 1 else { throw .ambiguousDevice }
        guard let helper = matches.first, helper.kind == .physical,
              helper.identity.bsdName == advisory.identity.bsdName else { throw .changedDevice }
        guard EligibilityPolicy.evaluate(target: helper.identity, scope: .wholeDisk, in: helperCatalog).isEligible else {
            throw .ineligibleDevice
        }
        let advisoryNodes = affected(advisory, in: request.catalog)
        let helperNodes = affected(helper, in: helperCatalog)
        guard advisoryNodes.count == helperNodes.count else { throw .changedDevice }
        for node in advisoryNodes {
            guard let nodeRegistry = node.identity.registryEntryID, nodeRegistry != 0 else { throw .ambiguousDevice }
            guard request.catalog.disks.count(where: { $0.identity.registryEntryID == nodeRegistry }) == 1 else {
                throw .ambiguousDevice
            }
            let candidates = helperCatalog.disks.filter { $0.identity.registryEntryID == nodeRegistry }
            guard candidates.count == 1, let candidate = candidates.first else { throw .ambiguousDevice }
            guard helperNodes.contains(candidate), sameMedia(node, candidate),
                  parentRegistryIDs(node, in: request.catalog) == parentRegistryIDs(candidate, in: helperCatalog) else {
                throw .changedDevice
            }
        }
        return helper
    }

    public static func remainsCurrent(_ request: WholeDeviceSelectionRequest, in catalog: CatalogSnapshot) -> Bool {
        guard catalog.observationsCurrent, catalog.protectionComplete,
              let original = request.catalog.disk(id: request.target.attachmentID),
              let current = catalog.disk(id: request.target.attachmentID), current.identity == request.target,
              EligibilityPolicy.evaluate(target: current.identity, scope: .wholeDisk, in: catalog).isEligible else { return false }
        return Set(affected(original, in: request.catalog)) == Set(affected(current, in: catalog))
    }

    private static func affected(_ disk: DiskSnapshot, in catalog: CatalogSnapshot) -> [DiskSnapshot] {
        let decision = EligibilityPolicy.evaluate(target: disk.identity, scope: .wholeDisk, in: catalog)
        return decision.affectedIdentities.compactMap { catalog.disk(id: $0.attachmentID) }
    }

    private static func parentRegistryIDs(_ node: DiskSnapshot, in catalog: CatalogSnapshot) -> Set<UInt64?> {
        Set(node.parentIDs.map { catalog.disk(id: $0)?.identity.registryEntryID })
    }

    private static func sameMedia(_ advisory: DiskSnapshot, _ helper: DiskSnapshot) -> Bool {
        advisory.identity.bsdName == helper.identity.bsdName && advisory.kind == helper.kind &&
        advisory.geometry == helper.geometry && advisory.partitionScheme == helper.partitionScheme &&
        advisory.partitionExtent == helper.partitionExtent && advisory.partitionUUID == helper.partitionUUID &&
        advisory.isInternal == helper.isInternal && advisory.isWritable == helper.isWritable &&
        advisory.volume?.filesystem == helper.volume?.filesystem && advisory.volume?.uuid == helper.volume?.uuid
    }
}
