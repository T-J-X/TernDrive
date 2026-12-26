import Foundation
import DiskDomain
import DiskDiscovery
import OperationContracts
import FilesystemProviders

/// Locally approved fixed tool builds. Paths and arguments never come from an XPC caller.
public struct FreshNTFSConfiguration: Sendable {
    public let providerBuild: ProviderBuildIdentity
    public let gptSHA256: String
    public let mkntfsSHA256: String
    public let ntfsinfoSHA256: String
    /// Unknown hosts retain read-only recovery, but cannot start formatting or writable mounts.
    public let hostIsQualified: Bool

    public init(providerBuild: ProviderBuildIdentity, gptSHA256: String, mkntfsSHA256: String, ntfsinfoSHA256: String,
                hostIsQualified: Bool = false) {
        self.providerBuild = providerBuild
        self.gptSHA256 = gptSHA256
        self.mkntfsSHA256 = mkntfsSHA256
        self.ntfsinfoSHA256 = ntfsinfoSHA256
        self.hostIsQualified = hostIsQualified
    }
}

/// Narrow whole-disk GPT/NTFS planning. This grants no writable mount capability.
public actor FreshNTFSPlanning: HelperPlanning {
    private struct Evidence: Sendable {
        let plan: PreparedOperation
        let nodes: [DiskSnapshot]
    }
    private let observe: @Sendable () async -> CatalogSnapshot
    private let configuration: FreshNTFSConfiguration
    private var evidence: [UUID: Evidence] = [:]

    public init(discovery: DiskCatalog, configuration: FreshNTFSConfiguration) {
        self.configuration = configuration
        observe = { await discovery.refresh() }
    }

    init(configuration: FreshNTFSConfiguration, observe: @escaping @Sendable () async -> CatalogSnapshot) {
        self.configuration = configuration
        self.observe = observe
    }

    public func catalog() async throws -> CatalogSnapshot { await observe() }

    public func prepare(_ draft: FormatDraft, requestID: UUID, sessionID: UUID, helperEpoch: UUID,
                        now: Date) async throws -> PreparedOperation {
        guard configuration.hostIsQualified else { throw HelperFailure.providerUnqualified }
        let snapshot = await observe()
        let (decision, layout) = try Self.admit(draft, in: snapshot, helperEpoch: helperEpoch, configuration: configuration)
        evidence = evidence.filter { $0.value.plan.expiresAt > now }
        guard evidence.count < 64, now.timeIntervalSinceReferenceDate.isFinite else { throw HelperFailure.limitExceeded }
        let plan = PreparedOperation(id: UUID(), requestID: requestID, clientSessionID: sessionID,
            helperEpoch: helperEpoch, draft: draft, topologyRevision: snapshot.revision,
            affectedIdentities: decision.affectedIdentities, providerBuild: configuration.providerBuild,
            createdAt: now, expiresAt: now.addingTimeInterval(120), wholeDiskLayout: layout)
        let ids = Set(decision.affectedIdentities.map(\.attachmentID))
        evidence[plan.id] = Evidence(plan: plan, nodes: snapshot.disks.filter { ids.contains($0.id) })
        return plan
    }

    public func revalidate(_ plan: PreparedOperation) async throws {
        guard let original = evidence[plan.id], original.plan == plan.withDigest("") else { throw HelperFailure.planMismatch }
        guard plan.expiresAt > Date() else { throw HelperFailure.planExpired }
        let snapshot = await observe()
        let (decision, layout) = try Self.admit(plan.draft, in: snapshot, helperEpoch: plan.helperEpoch, configuration: configuration)
        guard plan.providerBuild == configuration.providerBuild, plan.wholeDiskLayout == layout,
              Set(plan.affectedIdentities) == Set(decision.affectedIdentities),
              original.nodes.allSatisfy({ before in
                  guard let current = snapshot.disk(id: before.id) else { return false }
                  // Normal unmount is expected; any new or changed mount requires a fresh confirmation.
                  if let mount = current.volume?.mount, mount != before.volume?.mount { return false }
                  return Self.withoutVolatileMountFacts(before) == Self.withoutVolatileMountFacts(current)
              }) else { throw HelperFailure.targetChanged }
    }

    private static func admit(_ draft: FormatDraft, in snapshot: CatalogSnapshot, helperEpoch: UUID,
                              configuration: FreshNTFSConfiguration) throws -> (EligibilityDecision, WholeDiskLayout) {
        do { _ = try NTFSMountLabel(draft.label) }
        catch { throw HelperFailure.planMismatch }
        guard configuration.hostIsQualified,
              [configuration.gptSHA256, configuration.mkntfsSHA256, configuration.ntfsinfoSHA256].allSatisfy(validDigest),
              !configuration.providerBuild.identifier.isEmpty, !configuration.providerBuild.version.isEmpty,
              validDigest(configuration.providerBuild.digest),
              draft.scope == .wholeDisk, draft.filesystem == .ntfs, draft.scheme == .gpt else {
            throw HelperFailure.providerUnqualified
        }
        guard snapshot.observationsCurrent, snapshot.protectionComplete,
              draft.target.helperEpoch == helperEpoch,
              FormatDraftPolicy.validate(draft, in: snapshot).isEmpty,
              let target = snapshot.disk(id: draft.target.attachmentID), target.identity == draft.target,
              let geometry = target.geometry else { throw HelperFailure.targetChanged }
        guard target.partitionScheme == .gpt || target.partitionScheme == .mbr else { throw HelperFailure.providerUnqualified }
        let decision = EligibilityPolicy.evaluate(target: draft.target, scope: .wholeDisk, in: snapshot)
        guard decision.isEligible else { throw HelperFailure.targetChanged }
        return (decision, try layout(for: geometry))
    }

    /// One 1-MiB-aligned Microsoft Basic Data partition, with GPT backup structures reserved.
    public static func layout(for geometry: DiskGeometry) throws -> WholeDiskLayout {
        // The current formatter produced an undersized NTFS log on the 256 MiB
        // Windows fixture. At this whole-device minimum its aligned 510 MiB
        // partition gets a log larger than 2 MiB. The separate Windows round
        // trip used a 512 MiB partition; this is a conservative admission limit.
        guard geometry.sizeBytes >= 512 * 1_024 * 1_024,
              geometry.logicalSectorSize == 512,
              geometry.physicalSectorSize == 512 || geometry.physicalSectorSize == 4096,
              GeometryPolicy.validate(geometry, scheme: .gpt).isEmpty else { throw HelperFailure.providerUnqualified }
        let sectors = geometry.sizeBytes / 512
        let start: UInt64 = 2048
        guard sectors > start + 33 else { throw HelperFailure.providerUnqualified }
        let length = ((sectors - 33 - start) / 2048) * 2048
        // Avoid claiming qualification for tiny filesystems; NTFS requires usable metadata space.
        guard length >= 131_072 else { throw HelperFailure.providerUnqualified }
        return WholeDiskLayout(geometry: geometry, scheme: .gpt, partitions: [
            PartitionExtent(startBytes: start * 512, lengthBytes: length * 512,
                            typeIdentifier: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")
        ])
    }

    private static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }

    private static func withoutVolatileMountFacts(_ node: DiskSnapshot) -> DiskSnapshot {
        let volume = node.volume.map { VolumeSnapshot(filesystem: $0.filesystem, label: $0.label, uuid: $0.uuid,
                                                      health: $0.health, encryption: $0.encryption) }
        return DiskSnapshot(identity: node.identity, displayName: node.displayName, kind: node.kind,
            parentIDs: node.parentIDs, geometry: node.geometry, isInternal: node.isInternal,
            isRemovable: node.isRemovable, isWritable: node.isWritable, transport: node.transport,
            serialNumber: node.serialNumber, partitionScheme: node.partitionScheme,
            partitionExtent: node.partitionExtent, partitionUUID: node.partitionUUID, volume: volume,
            protectionReasons: node.protectionReasons, topologyComplete: node.topologyComplete)
    }
}
