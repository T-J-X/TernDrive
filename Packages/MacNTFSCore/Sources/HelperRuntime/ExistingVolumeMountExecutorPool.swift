import DiskDomain
import Foundation
import OperationContracts

/// One independent worker owner per physical device; a failure cannot release another device's leases.
public actor ExistingVolumeMountExecutorPool: ExistingMountExecuting {
    private struct Entry: Sendable {
        let whole: DiskIdentity
        let executor: any ExistingMountExecuting
        var reserved = true
    }
    private let observe: @Sendable () async throws -> CatalogSnapshot
    private let makeExecutor: @Sendable () -> any ExistingMountExecuting
    private var entries: [UUID: Entry] = [:]

    public init(providers: [ExistingMountProviderConfiguration],
                observe: @escaping @Sendable () async throws -> CatalogSnapshot) {
        self.observe = observe
        makeExecutor = { ExistingVolumeMountExecutor(providers: providers, observe: observe) }
    }

    init(observe: @escaping @Sendable () async throws -> CatalogSnapshot,
         makeExecutor: @escaping @Sendable () -> any ExistingMountExecuting) {
        self.observe = observe; self.makeExecutor = makeExecutor
    }

    public func prepare(_ intent: ExistingVolumeMountIntent, operationID: UUID, userID: UInt32) async throws {
        guard entries[operationID] == nil, entries.count < 128,
              entries.values.count(where: \.reserved) < 16 else { throw HelperFailure.operationBusy }
        let target = try ExistingVolumeMountTarget.admit(intent, in: await observe())
        guard !entries.values.contains(where: { $0.reserved && Self.sameWhole($0.whole, target.whole.identity) }) else {
            throw HelperFailure.operationBusy
        }
        let executor = makeExecutor()
        entries[operationID] = .init(whole: target.whole.identity, executor: executor)
        try await executor.prepare(intent, operationID: operationID, userID: userID)
    }

    public func mount(operationID: UUID) async throws -> MountIdentity {
        guard let entry = entries[operationID], entry.reserved else { throw HelperFailure.operationNotFound }
        return try await entry.executor.mount(operationID: operationID)
    }

    public func finish(operationID: UUID, ejectWhole: Bool) async throws {
        guard let entry = entries[operationID] else { throw HelperFailure.outcomeUnknown }
        // An old clean-unmount receipt cannot eject a newer worker on the same whole device.
        guard !entries.contains(where: { $0.key != operationID && $0.value.reserved && Self.sameWhole($0.value.whole, entry.whole) }) else {
            throw HelperFailure.operationBusy
        }
        entries[operationID]?.reserved = true
        try await entry.executor.finish(operationID: operationID, ejectWhole: ejectWhole)
        guard !(await entry.executor.hasRetainedResources(operationID: operationID)) else { throw HelperFailure.outcomeUnknown }
        if ejectWhole { entries.removeValue(forKey: operationID) }
        else { entries[operationID]?.reserved = false }
    }

    public func reconcileExternalRemoval(operationID: UUID) async throws {
        guard let entry = entries[operationID], entry.reserved else { throw HelperFailure.outcomeUnknown }
        try await entry.executor.reconcileExternalRemoval(operationID: operationID)
        guard !(await entry.executor.hasRetainedResources(operationID: operationID)) else { throw HelperFailure.outcomeUnknown }
        entries.removeValue(forKey: operationID)
    }

    public func releaseFailedPreparation(operationID: UUID) async throws {
        guard let entry = entries[operationID] else { return }
        try await entry.executor.releaseFailedPreparation(operationID: operationID)
        guard !(await entry.executor.hasRetainedResources(operationID: operationID)) else { throw HelperFailure.outcomeUnknown }
        entries.removeValue(forKey: operationID)
    }

    public func hasRetainedResources() async -> Bool { entries.values.contains(where: \.reserved) }
    public func hasRetainedResources(operationID: UUID) async -> Bool { entries[operationID]?.reserved == true }

    private static func sameWhole(_ lhs: DiskIdentity, _ rhs: DiskIdentity) -> Bool {
        lhs.attachmentID == rhs.attachmentID || lhs.bsdName == rhs.bsdName ||
            (lhs.registryEntryID != nil && lhs.registryEntryID == rhs.registryEntryID)
    }
}
