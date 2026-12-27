import DiskDomain
import Foundation

/// Pure admission for read-only inspection of one independently identified external physical device.
public enum DriveHealthPolicy {
    /// Admits an exact whole-device identity. Mounted descendants need not be unmounted for health reads.
    public static func admit(_ target: DiskIdentity, in catalog: CatalogSnapshot) throws -> DiskSnapshot {
        guard catalog.observationsCurrent, catalog.protectionComplete, target.generation > 0,
              let disk = catalog.disk(id: target.attachmentID), disk.identity == target,
              disk.kind == .physical, disk.isInternal == false, disk.topologyComplete,
              disk.parentIDs.isEmpty, disk.protectionReasons.isEmpty,
              let registry = target.registryEntryID, registry > 0,
              catalog.disks.count(where: { $0.id == target.attachmentID ||
                  $0.identity.bsdName == target.bsdName || $0.identity.registryEntryID == registry }) == 1,
              let geometry = disk.geometry, geometry.sizeBytes > 0,
              geometry.logicalSectorSize >= 512, geometry.logicalSectorSize <= 65536,
              geometry.logicalSectorSize.nonzeroBitCount == 1,
              geometry.sizeBytes % UInt64(geometry.logicalSectorSize) == 0,
              target.bsdName.range(of: #"^disk[0-9]{1,8}\z"#, options: .regularExpression) != nil else {
            throw DriveHealthError.targetIneligible
        }
        var descendants: Set<UUID> = [disk.id]
        var frontier = [disk.id]
        while let parent = frontier.popLast() {
            for child in catalog.disks where child.parentIDs.contains(parent) {
                guard child.topologyComplete, child.protectionReasons.isEmpty,
                      child.id != disk.id else { throw DriveHealthError.targetIneligible }
                if descendants.insert(child.id).inserted { frontier.append(child.id) }
            }
        }
        return disk
    }

    /// Must run again after controller I/O; a reused BSD name cannot validate an old observation.
    public static func revalidate(_ original: DiskSnapshot, in catalog: CatalogSnapshot) throws {
        let current = try admit(original.identity, in: catalog)
        guard InspectedHardware(current) == InspectedHardware(original) else {
            throw DriveHealthError.targetChanged
        }
    }
}

/// These observations may change while an attachment still has the same BSD name
/// and registry entry. Keep the original bytes in memory and out of result records.
struct InspectedHardware: Equatable, Sendable {
    private let identity: DiskIdentity
    private let geometry: DiskGeometry?
    private let transport: Data?
    private let serial: Data?

    init(_ disk: DiskSnapshot) {
        identity = disk.identity
        geometry = disk.geometry
        transport = disk.transport.map { Data($0.utf8) }
        serial = disk.serialNumber.map { Data($0.utf8) }
    }
}
