import Foundation
import DiskDomain

/// Stable digest over all plan facts, with UUID-keyed maps and affected identities sorted explicitly.
public enum PlanFingerprint {
    public static func digest(_ plan: PreparedOperation) throws -> String {
        try StrictEnvelope.digest(CanonicalPlan(plan))
    }
}

private struct CanonicalPlan: Encodable {
    let id: UUID
    let requestID: UUID
    let clientSessionID: UUID
    let helperEpoch: UUID
    let draft: FormatDraft
    let topologyRevision: UInt64
    let affectedIdentities: [DiskIdentity]
    let providerBuild: ProviderBuildIdentity
    let createdAt: Date
    let expiresAt: Date
    let wholeDiskLayout: WholeDiskLayout?
    let preservation: CanonicalPreservation?
    init(_ plan: PreparedOperation) {
        id = plan.id; requestID = plan.requestID; clientSessionID = plan.clientSessionID; helperEpoch = plan.helperEpoch
        draft = plan.draft; topologyRevision = plan.topologyRevision; providerBuild = plan.providerBuild
        createdAt = plan.createdAt; expiresAt = plan.expiresAt
        affectedIdentities = plan.affectedIdentities.sorted { $0.attachmentID.uuidString < $1.attachmentID.uuidString }
        wholeDiskLayout = plan.wholeDiskLayout
        preservation = plan.partitionPreservation.map(CanonicalPreservation.init)
    }
}
private struct CanonicalPreservation: Encodable {
    struct Sibling: Encodable { let id: UUID; let extent: PartitionExtent }
    let physicalDisk: DiskIdentity
    let scheme: PartitionScheme
    let targetExtent: PartitionExtent
    let siblings: [Sibling]
    let typeChange: PartitionTypeChange?
    init(_ preservation: PartitionPreservation) {
        physicalDisk = preservation.physicalDisk
        scheme = preservation.scheme; targetExtent = preservation.targetExtent; typeChange = preservation.typeChange
        siblings = preservation.siblingExtents.map { Sibling(id: $0.key, extent: $0.value) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }
}
