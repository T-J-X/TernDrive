import DiskDomain
import Foundation
import OperationContracts
import Testing
@testable import HelperRuntime

private actor PoolFixtureExecutor: ExistingMountExecuting {
    private var intent: ExistingVolumeMountIntent?
    private var userID: UInt32 = 0
    private var retained = false
    let refusalRegistryID: UInt64?
    init(refusalRegistryID: UInt64? = nil) { self.refusalRegistryID = refusalRegistryID }
    func prepare(_ intent: ExistingVolumeMountIntent, operationID: UUID, userID: UInt32) throws {
        self.intent = intent; self.userID = userID; retained = true
        if intent.target.registryEntryID == refusalRegistryID { throw HelperFailure.operationBusy }
    }
    func mount(operationID: UUID) throws -> MountIdentity {
        let intent = try #require(intent)
        return .init(mountID: UUID(), generation: 1, disk: intent.target, filesystemID: operationID.uuidString,
            mountPath: "/fixture/no-real-mount/\(operationID)", accessMode: intent.access, ownerUserID: userID)
    }
    func finish(operationID: UUID, ejectWhole: Bool) { retained = false }
    func reconcileExternalRemoval(operationID: UUID) { retained = false }
    func releaseFailedPreparation(operationID: UUID) { retained = false }
    func hasRetainedResources() -> Bool { retained }
}

private actor PoolJournal: ExistingMountJournaling {
    var records: [UUID: ExistingMountRecord] = [:]
    func saveExistingMount(_ record: ExistingMountRecord) { records[record.operationID] = record }
    func loadExistingMounts() -> [ExistingMountRecord] { Array(records.values) }
    func saveAutomaticMountPolicy(_ policy: SavedAutomaticMountPolicy) {}
    func loadAutomaticMountPolicies() -> [SavedAutomaticMountPolicy] { [] }
}

private struct PoolAuthorization: HelperMountAuthorizing {
    func authorizeMount(externalForm: Data) async throws {}
    func authorizeAutomaticMountPolicy(externalForm: Data) async throws {}
}

private func multipleDiskFixture() -> CatalogSnapshot {
    let epoch = UUID()
    var disks: [DiskSnapshot] = []
    for number in [997, 998] {
        let whole = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                                 bsdName: "disk\(number)", registryEntryID: UInt64(number))
        disks.append(.init(identity: whole, displayName: "Policy fixture", kind: .physical,
            geometry: .init(sizeBytes: 1_073_741_824, logicalSectorSize: 512, physicalSectorSize: 512),
            isInternal: false, isWritable: true, partitionScheme: .gpt, topologyComplete: true))
        for index in 1...2 {
            let identity = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                bsdName: "disk\(number)s\(index)", registryEntryID: UInt64(number * 10 + index))
            disks.append(.init(identity: identity, displayName: "Volume fixture", kind: .partition,
                parentIDs: [whole.attachmentID],
                geometry: .init(sizeBytes: 268_435_456, logicalSectorSize: 512, physicalSectorSize: 512),
                isInternal: false, isWritable: true,
                partitionExtent: .init(startBytes: UInt64(index) * 268_435_456, lengthBytes: 268_435_456, typeIdentifier: "Linux"),
                volume: .init(filesystem: .ext4), topologyComplete: true))
        }
    }
    return .init(revision: 1, disks: disks, protectionComplete: true, observationsCurrent: true)
}

@Suite struct ExistingMountPoolTests {
    @Test func differentWholeDevicesMountAndSameWholeNeverTakesOverSibling() async throws {
        let catalog = multipleDiskFixture()
        let partitions = catalog.disks.filter { $0.kind == .partition }
        let pool = ExistingVolumeMountExecutorPool(observe: { catalog }, makeExecutor: { PoolFixtureExecutor() })
        let build = ProviderBuildIdentity(identifier: "fixture-ext", version: "1", digest: String(repeating: "a", count: 64))
        let coordinator = ExistingMountCoordinator(journal: PoolJournal(), executor: pool, authorization: PoolAuthorization(),
            clientRequirement: "fixture-client", providerBuilds: [build],
            capabilities: [.init(filesystem: .ext4, access: .readOnly, providerBuild: build)],
            currentAttachments: { catalog.disks.map(\.identity) }, isCurrentUserSession: { _ in true })
        try await coordinator.recover()
        let principal = HelperPrincipal(userID: 501, auditSessionID: 42)
        func mount(_ index: Int) async throws -> ExistingVolumeMountStatus {
            try await coordinator.begin(intent: .init(target: partitions[index].identity, filesystem: .ext4, access: .readOnly),
                authorization: .interactive(Data()), requestID: UUID(), principal: principal, validateSession: {})
        }
        let first = try await mount(0)
        await coordinator.waitForCompletion()
        let other = try await mount(2)
        await coordinator.waitForCompletion()
        #expect(try await coordinator.status(operationID: first.operationID, principal: principal).phase == .mounted)
        #expect(try await coordinator.status(operationID: other.operationID, principal: principal).phase == .mounted)
        let sibling = try await mount(1)
        await coordinator.waitForCompletion()
        #expect(try await coordinator.status(operationID: sibling.operationID, principal: principal).phase == .failedBeforeMount)
        #expect(await pool.hasRetainedResources(operationID: first.operationID))
        #expect(await pool.hasRetainedResources(operationID: other.operationID))
        _ = try await coordinator.finish(operationID: first.operationID, ejectWhole: true, principal: principal)
        await coordinator.waitForCompletion()
        #expect(try await coordinator.status(operationID: first.operationID, principal: principal).phase == .ejected)
        #expect(await pool.hasRetainedResources(operationID: other.operationID))
        #expect(await coordinator.blocksAdmission)
    }

    @Test func oneFailedPreparationNeverDropsAnotherDevicesWorker() async throws {
        let catalog = multipleDiskFixture(), first = UUID(), second = UUID()
        let partitions = catalog.disks.filter { $0.kind == .partition }
        let refused = partitions[2].identity.registryEntryID
        let pool = ExistingVolumeMountExecutorPool(observe: { catalog },
            makeExecutor: { PoolFixtureExecutor(refusalRegistryID: refused) })
        let firstIntent = ExistingVolumeMountIntent(target: partitions[0].identity, filesystem: .ext4, access: .readOnly)
        try await pool.prepare(firstIntent, operationID: first, userID: 501)
        _ = try await pool.mount(operationID: first)
        await #expect(throws: HelperFailure.operationBusy) {
            try await pool.prepare(.init(target: partitions[2].identity, filesystem: .ext4, access: .readOnly),
                                   operationID: second, userID: 501)
        }
        try await pool.releaseFailedPreparation(operationID: second)
        #expect(await pool.hasRetainedResources(operationID: first))
        #expect(await !pool.hasRetainedResources(operationID: second))
    }

    @Test func cleanUnmountCanEjectLaterButOldReceiptCannotEjectNewWorker() async throws {
        let catalog = multipleDiskFixture(), old = UUID(), current = UUID()
        let target = try #require(catalog.disks.first { $0.kind == .partition })
        let pool = ExistingVolumeMountExecutorPool(observe: { catalog }, makeExecutor: { PoolFixtureExecutor() })
        let intent = ExistingVolumeMountIntent(target: target.identity, filesystem: .ext4, access: .readOnly)
        try await pool.prepare(intent, operationID: old, userID: 501)
        _ = try await pool.mount(operationID: old)
        try await pool.finish(operationID: old, ejectWhole: false)
        #expect(await !pool.hasRetainedResources(operationID: old))
        try await pool.prepare(intent, operationID: current, userID: 501)
        _ = try await pool.mount(operationID: current)
        await #expect(throws: HelperFailure.operationBusy) { try await pool.finish(operationID: old, ejectWhole: true) }
        #expect(await pool.hasRetainedResources(operationID: current))
        try await pool.finish(operationID: current, ejectWhole: false)
        try await pool.finish(operationID: old, ejectWhole: true)
        #expect(await !pool.hasRetainedResources())
    }
}
