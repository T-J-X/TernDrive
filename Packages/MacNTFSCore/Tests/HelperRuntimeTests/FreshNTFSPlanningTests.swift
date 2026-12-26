import Foundation
import Testing
import DiskDomain
import OperationContracts
@testable import HelperRuntime

private actor FreshCatalogStore {
    var value: CatalogSnapshot
    init(_ value: CatalogSnapshot) { self.value = value }
    func read() -> CatalogSnapshot { value }
    func replace(_ value: CatalogSnapshot) { self.value = value }
}

private struct FreshFixture {
    let epoch = UUID()
    let wholeID = UUID()
    let partitionID = UUID()
    let mountID = UUID()
    let geometry = DiskGeometry(sizeBytes: 1_073_741_824, logicalSectorSize: 512, physicalSectorSize: 512)
    var target: DiskIdentity { .init(helperEpoch: epoch, attachmentID: wholeID, generation: 1, bsdName: "disk99", registryEntryID: 99) }
    var partition: DiskIdentity { .init(helperEpoch: epoch, attachmentID: partitionID, generation: 2, bsdName: "disk99s1", registryEntryID: 100) }
    var draft: FormatDraft { .init(target: target, scope: .wholeDisk, filesystem: .ntfs, scheme: .gpt, label: "Test") }
    var config: FreshNTFSConfiguration {
        let digest = String(repeating: "a", count: 64)
        return .init(providerBuild: .init(identifier: "fixture", version: "1", digest: digest),
                     gptSHA256: digest, mkntfsSHA256: digest, ntfsinfoSHA256: digest, hostIsQualified: true)
    }
    func snapshot(mounted: Bool = true, replacementMount: Bool = false, geometry: DiskGeometry? = nil,
                  protection: Set<ProtectionReason> = [], complete: Bool = true, current: Bool = true) -> CatalogSnapshot {
        let mount: MountIdentity? = mounted ? .init(mountID: replacementMount ? UUID() : mountID, generation: 1,
            disk: partition, filesystemID: "1:2", mountPath: "/Volumes/Test", accessMode: .readWrite) : nil
        return .init(revision: mounted ? 1 : 2, disks: [
            .init(identity: target, displayName: "Fake external", kind: .physical, geometry: geometry ?? self.geometry,
                  isInternal: false, isWritable: true, partitionScheme: .gpt, topologyComplete: true),
            .init(identity: partition, displayName: "Test", kind: .partition, parentIDs: [wholeID],
                  geometry: .init(sizeBytes: 536_870_912, logicalSectorSize: 512, physicalSectorSize: 512),
                  partitionExtent: .init(startBytes: 1_048_576, lengthBytes: 536_870_912, typeIdentifier: "Microsoft Basic Data"),
                  volume: .init(filesystem: .exfat, label: "Test", mount: mount),
                  protectionReasons: protection, topologyComplete: true)
        ], protectionComplete: complete, observationsCurrent: current)
    }
}

@Suite("Fresh whole-disk NTFS planning")
struct FreshNTFSPlanningTests {
    @Test(arguments: [UInt64(64), 128, 256, 511])
    func tinyTargetsWithUnqualifiedWindowsLogSizingAreRefused(mebibytes: UInt64) {
        #expect(throws: HelperFailure.providerUnqualified) {
            try FreshNTFSPlanning.layout(for: .init(sizeBytes: mebibytes * 1_024 * 1_024,
                                                     logicalSectorSize: 512, physicalSectorSize: 512))
        }
    }

    @Test func minimumSizeRetainsAlignedGPTLayout() throws {
        let size: UInt64 = 512 * 1_024 * 1_024
        let layout = try FreshNTFSPlanning.layout(for: .init(sizeBytes: size, logicalSectorSize: 512, physicalSectorSize: 512))
        let partition = try #require(layout.partitions.first)
        #expect(partition.startBytes == 1_048_576)
        #expect(partition.lengthBytes % 1_048_576 == 0)
        #expect(partition.startBytes + partition.lengthBytes <= size - 33 * 512)
    }

    @Test func `Unqualified host refuses formatting before target observation`() async {
        let fixture = FreshFixture()
        let trusted = fixture.config
        let unqualified = FreshNTFSConfiguration(providerBuild: trusted.providerBuild,
            gptSHA256: trusted.gptSHA256, mkntfsSHA256: trusted.mkntfsSHA256,
            ntfsinfoSHA256: trusted.ntfsinfoSHA256)
        #expect(!unqualified.hostIsQualified)
        let planner = FreshNTFSPlanning(configuration: unqualified, observe: {
            Issue.record("An unqualified host must refuse before discovering a formatting target.")
            return fixture.snapshot()
        })
        await #expect(throws: HelperFailure.providerUnqualified) {
            try await planner.prepare(fixture.draft, requestID: UUID(), sessionID: UUID(),
                                      helperEpoch: fixture.epoch, now: Date())
        }
    }

    @Test(arguments: ["Bad,ro", "Bad\u{0085}Name"]) func invalidMountLabelIsRejectedBeforeFormatPlan(label: String) async {
        let fixture = FreshFixture()
        let planner = FreshNTFSPlanning(configuration: fixture.config, observe: { fixture.snapshot() })
        let draft = FormatDraft(target: fixture.target, scope: .wholeDisk, filesystem: .ntfs, scheme: .gpt, label: label)
        await #expect(throws: HelperFailure.planMismatch) {
            try await planner.prepare(draft, requestID: UUID(), sessionID: UUID(), helperEpoch: fixture.epoch, now: Date())
        }
    }

    @Test func `Normal unmount preserves plan but same path replacement does not`() async throws {
        let fixture = FreshFixture()
        let store = FreshCatalogStore(fixture.snapshot())
        let planner = FreshNTFSPlanning(configuration: fixture.config, observe: { await store.read() })
        let plan = try await planner.prepare(fixture.draft, requestID: UUID(), sessionID: UUID(), helperEpoch: fixture.epoch, now: Date())
        #expect(plan.wholeDiskLayout?.partitions.count == 1)
        await store.replace(fixture.snapshot(mounted: false))
        try await planner.revalidate(plan.withDigest("confirmed"))
        await store.replace(fixture.snapshot(replacementMount: true))
        await #expect(throws: HelperFailure.targetChanged) { try await planner.revalidate(plan) }
    }

    @Test func `Unknown protection and stale observation never prepare a plan`() async {
        let fixture = FreshFixture()
        for snapshot in [fixture.snapshot(complete: false), fixture.snapshot(current: false), fixture.snapshot(protection: [.startup])] {
            let planner = FreshNTFSPlanning(configuration: fixture.config, observe: { snapshot })
            await #expect(throws: HelperFailure.targetChanged) {
                try await planner.prepare(fixture.draft, requestID: UUID(), sessionID: UUID(), helperEpoch: fixture.epoch, now: Date())
            }
        }
    }

    @Test func `Geometry changes invalidate despite unchanged attachment`() async throws {
        let fixture = FreshFixture()
        let store = FreshCatalogStore(fixture.snapshot())
        let planner = FreshNTFSPlanning(configuration: fixture.config, observe: { await store.read() })
        let plan = try await planner.prepare(fixture.draft, requestID: UUID(), sessionID: UUID(), helperEpoch: fixture.epoch, now: Date())
        await store.replace(fixture.snapshot(geometry: .init(sizeBytes: 2_147_483_648, logicalSectorSize: 512, physicalSectorSize: 512)))
        await #expect(throws: HelperFailure.targetChanged) { try await planner.revalidate(plan) }
    }

    @Test func `Reviewed layout is part of confirmation and cannot be replaced`() async throws {
        let fixture = FreshFixture()
        let planner = FreshNTFSPlanning(configuration: fixture.config, observe: { fixture.snapshot() })
        let plan = try await planner.prepare(fixture.draft, requestID: UUID(), sessionID: UUID(), helperEpoch: fixture.epoch, now: Date())
        let layout = try #require(plan.wholeDiskLayout)
        let extent = try #require(layout.partitions.first)
        let changed = PreparedOperation(id: plan.id, requestID: plan.requestID, clientSessionID: plan.clientSessionID,
            helperEpoch: plan.helperEpoch, draft: plan.draft, topologyRevision: plan.topologyRevision,
            affectedIdentities: plan.affectedIdentities, providerBuild: plan.providerBuild,
            createdAt: plan.createdAt, expiresAt: plan.expiresAt,
            wholeDiskLayout: .init(geometry: layout.geometry, scheme: layout.scheme, partitions: [
                .init(startBytes: extent.startBytes, lengthBytes: extent.lengthBytes - 512, typeIdentifier: extent.typeIdentifier)
            ]))
        #expect(try PlanFingerprint.digest(plan) != PlanFingerprint.digest(changed))
        #expect(try JSONDecoder().decode(PreparedOperation.self, from: JSONEncoder().encode(plan)) == plan)
        await #expect(throws: HelperFailure.planMismatch) { try await planner.revalidate(changed) }
    }

    @Test func `Only whole disk GPT NTFS scope reaches preparation`() async {
        let fixture = FreshFixture()
        let planner = FreshNTFSPlanning(configuration: fixture.config, observe: { fixture.snapshot() })
        for draft in [FormatDraft(target: fixture.target, scope: .wholeDisk, filesystem: .exfat, scheme: .gpt, label: "Test"),
                      FormatDraft(target: fixture.target, scope: .wholeDisk, filesystem: .ntfs, scheme: .mbr, label: "Test"),
                      FormatDraft(target: fixture.partition, scope: .existingPartition, filesystem: .ntfs, label: "Test")] {
            await #expect(throws: HelperFailure.providerUnqualified) {
                try await planner.prepare(draft, requestID: UUID(), sessionID: UUID(), helperEpoch: fixture.epoch, now: Date())
            }
        }
    }

    @Test func `Layout reserves backup GPT and uses checked aligned geometry`() throws {
        for size: UInt64 in [1_073_741_824, 64_000_000_000, UInt64.max - 511] {
            let layout = try FreshNTFSPlanning.layout(for: .init(sizeBytes: size, logicalSectorSize: 512, physicalSectorSize: 512))
            let partition = try #require(layout.partitions.first)
            #expect(partition.startBytes == 1_048_576)
            #expect(partition.lengthBytes % 1_048_576 == 0)
            #expect(partition.startBytes + partition.lengthBytes <= size - 33 * 512)
        }
        #expect(throws: HelperFailure.providerUnqualified) {
            try FreshNTFSPlanning.layout(for: .init(sizeBytes: 1_073_741_824, logicalSectorSize: 4096, physicalSectorSize: 4096))
        }
    }
}
