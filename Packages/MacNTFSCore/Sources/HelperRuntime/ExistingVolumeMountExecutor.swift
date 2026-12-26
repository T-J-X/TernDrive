import Darwin
import DiskDiscovery
import DiskDomain
import FilesystemProviders
import Foundation
import OperationContracts

/// Independently discovered simple-partition scope. Filesystem health is checked by its exact provider.
public struct ExistingVolumeMountTarget: Sendable, Equatable {
    public let partition: DiskSnapshot
    public let whole: DiskSnapshot

    public static func admit(_ intent: ExistingVolumeMountIntent, in catalog: CatalogSnapshot) throws -> Self {
        guard intent.hasSupportedShape, catalog.observationsCurrent, catalog.protectionComplete,
              EligibilityPolicy.evaluateMount(target: intent.target, access: intent.access, in: catalog).isEligible,
              let partition = catalog.disk(id: intent.target.attachmentID), partition.identity == intent.target,
              partition.kind == .partition, partition.parentIDs.count == 1,
              let whole = catalog.disk(id: partition.parentIDs[0]), whole.kind == .physical,
              let scheme = whole.partitionScheme, scheme == .gpt || scheme == .mbr,
              let geometry = whole.geometry, let partitionGeometry = partition.geometry,
              let extent = partition.partitionExtent,
              GeometryPolicy.validate(geometry, scheme: scheme).isEmpty,
              GeometryPolicy.validate(partitionGeometry).isEmpty,
              GeometryPolicy.validate(extent: extent, on: geometry, scheme: scheme).isEmpty,
              geometry.logicalSectorSize == 512, partitionGeometry.logicalSectorSize == 512,
              partitionGeometry.physicalSectorSize == geometry.physicalSectorSize,
              extent.lengthBytes == partitionGeometry.sizeBytes,
              let volume = partition.volume, volume.filesystem == intent.filesystem,
              volume.encryption != .encrypted else { throw HelperFailure.targetChanged }
        if intent.access == .readWrite {
            guard partition.isWritable == true,
                  ![VolumeHealth.dirty, .hibernated, .unsupported].contains(volume.health) else {
                throw HelperFailure.providerUnqualified
            }
        }
        if let mount = volume.mount {
            // Native NTFS read-only is the sole automatic provider-switch case.
            guard intent.filesystem == .ntfs, mount.disk == intent.target, mount.accessMode == .readOnly,
                  mount.generation > 0, !mount.filesystemID.isEmpty,
                  mount.mountPath.hasPrefix("/"), mount.mountPath != "/" else { throw HelperFailure.operationBusy }
        }
        return .init(partition: partition, whole: whole)
    }

    /// Normal unmount changes only volatile mount facts; topology, protection and volume identity remain bound.
    public func revalidated(_ intent: ExistingVolumeMountIntent, in catalog: CatalogSnapshot) throws -> Self {
        let current = try Self.admit(intent, in: catalog)
        guard Self.withoutMount(current.partition) == Self.withoutMount(partition),
              Self.withoutMount(current.whole) == Self.withoutMount(whole) else { throw HelperFailure.targetChanged }
        return current
    }

    private static func withoutMount(_ node: DiskSnapshot) -> DiskSnapshot {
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

/// Preserved-content executor. Disk/process I/O uses its dedicated dispatch executor.
/// Existing NTFS RW admission is enforced inside the exact provider before upstream mount may write.
public actor ExistingVolumeMountExecutor: ExistingMountExecuting {
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.existing-mount", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let observe: @Sendable () async throws -> CatalogSnapshot
    private let providers: [ExistingMountProviderConfiguration]
    private let worker = FreshNTFSMountWorker()
    private let arbitration = HelperDiskArbitrationOperations()
    private var operationID: UUID?
    private var intent: ExistingVolumeMountIntent?
    private var userID: UInt32?
    private var target: ExistingVolumeMountTarget?
    private var provider: ExistingMountProviderConfiguration?
    private var whole: NativeDeviceLease?
    private var partition: NativeDeviceLease?
    private var inspection: NativeDeviceLease?
    private var wholeTermination: OwnedMediaTermination?
    private var partitionTermination: OwnedMediaTermination?
    private var workerStatus: FreshNTFSMountStatus?

    public init(providers: [ExistingMountProviderConfiguration],
                observe: @escaping @Sendable () async throws -> CatalogSnapshot) {
        self.providers = providers; self.observe = observe
    }

    public func prepare(_ intent: ExistingVolumeMountIntent, operationID: UUID, userID: UInt32) async throws {
        guard geteuid() == 0, self.operationID == nil, userID > 0 else { throw HelperFailure.operationBusy }
        let matches = providers.filter { $0.qualified && $0.backend.supports(intent.filesystem) && $0.backend.access == intent.access }
        guard matches.count == 1, let provider = matches.first else { throw HelperFailure.providerUnqualified }
        let target = try ExistingVolumeMountTarget.admit(intent, in: await observe())
        try await worker.validateExistingInstallation(provider)
        self.operationID = operationID; self.intent = intent; self.userID = userID
        self.target = target; self.provider = provider
        guard let geometry = target.whole.geometry, let partitionGeometry = target.partition.geometry,
              let extent = target.partition.partitionExtent else { throw HelperFailure.targetChanged }
        whole = try NativeDeviceLease(identity: target.whole.identity, geometry: geometry,
                                      role: .wholeDisk, access: .readOnlyIdentityPin)
        wholeTermination = try OwnedMediaTermination(identity: target.whole.identity)
        partitionTermination = try OwnedMediaTermination(identity: target.partition.identity)
        if let nativeMount = target.partition.volume?.mount {
            try whole?.revalidate()
            let beforeSwitch = try target.revalidated(intent, in: await observe())
            guard beforeSwitch.partition.volume?.mount == nativeMount else { throw HelperFailure.targetChanged }
            try await worker.unmountNativeReadOnly(nativeMount)
        }
        try whole?.revalidate()
        let unmounted = try target.revalidated(intent, in: await observe())
        guard unmounted.partition.volume?.mount == nil else { throw HelperFailure.operationBusy }
        let role = NativeMediaRole.partition(parent: target.whole.identity, extent: extent)
        // Exclusive IOMedia ownership is preserved. Unsupported dual-open combinations fail here.
        partition = try NativeDeviceLease(identity: target.partition.identity, geometry: partitionGeometry,
            role: role, access: intent.access == .readWrite ? .exclusiveMutation : .readOnlyIdentityPin, nodeKind: .block)
        if provider.backend == .ntfsReadWrite, provider.requiresIndependentReadOnlyDescriptor {
            inspection = try NativeDeviceLease(identity: target.partition.identity, geometry: partitionGeometry,
                role: role, access: .readOnlyIdentityPin, nodeKind: .block)
        }
        try whole?.revalidate(); try partition?.revalidate(); try inspection?.revalidate()
    }

    public func mount(operationID: UUID) async throws -> MountIdentity {
        guard self.operationID == operationID, let intent, let target, let provider, let userID,
              let whole, let partition, workerStatus == nil else { throw HelperFailure.planMismatch }
        let current = try target.revalidated(intent, in: await observe())
        guard current.partition.volume?.mount == nil else { throw HelperFailure.operationBusy }
        try whole.revalidate(); try partition.revalidate(); try inspection?.revalidate()
        let device = try partition.duplicateDescriptor()
        let inspected = try inspection?.duplicateDescriptor()
        defer { close(device); if let inspected { close(inspected) } }
        let fallbackLabel = try NTFSMountLabel("TernDrive NTFS")
        let label = (try? NTFSMountLabel(target.partition.volume?.label ?? "")) ?? fallbackLabel
        let status = try await worker.launchExisting(userID: userID, deviceDescriptor: device,
            inspectionDescriptor: inspected, label: label, configuration: provider, operationID: operationID)
        workerStatus = status
        let expected: FreshNTFSMountState = intent.access == .readWrite ? .mountedWritable : .mountedReadOnly
        guard status.state == expected, let filesystemID = status.filesystemID else {
            if provider.backend == .ntfsReadWrite, status.exitCode == 78, status.signal == nil,
               !status.diagnosticsTruncated,
               status.diagnostics.split(separator: "\n").contains(where: {
                   $0.hasPrefix("TERNDRIVE_EXISTING_REFUSED_V1 reason=") && $0.hasSuffix(" writes=0")
               }), !status.diagnostics.contains("TERNDRIVE_EXISTING_ADMITTED_V1") {
                throw ExistingMountExecutionFailure.refusedBeforeMutation
            }
            throw HelperFailure.providerUnqualified
        }
        try whole.revalidate(); try partition.revalidate()
        return MountIdentity(mountID: UUID(), generation: 1, disk: intent.target, filesystemID: filesystemID,
                             mountPath: status.mountpoint, accessMode: intent.access, ownerUserID: userID)
    }

    public func hasRetainedResources() async -> Bool {
        whole != nil || partition != nil || inspection != nil || workerStatus != nil
    }

    public func releaseFailedPreparation(operationID: UUID) async throws {
        guard self.operationID == operationID else { return }
        if let status = workerStatus {
            let settled = try await worker.reconcileFailedStartup(token: status.token)
            workerStatus = settled
            guard settled.state == .unmounted else { throw HelperFailure.outcomeUnknown }
        }
        guard !(await arbitration.hasPendingOSRequest()) else { throw HelperFailure.operationBusy }
        release()
    }

    public func finish(operationID: UUID, ejectWhole: Bool) async throws {
        guard self.operationID == operationID, let target, let intent,
              !(await arbitration.hasPendingOSRequest()) else { throw HelperFailure.operationBusy }
        if let status = workerStatus {
            let settled = try await worker.normalUnmount(token: status.token)
            workerStatus = settled
            guard settled.state == .unmounted else { throw HelperFailure.operationBusy }
        }
        workerStatus = nil
        inspection?.close(); inspection = nil; partition?.close(); partition = nil
        if !ejectWhole { release(keepEjectContext: true); return }
        let catalog = try await observe()
        guard EligibilityPolicy.evaluateEject(target: target.whole.identity, in: catalog).isEligible,
              catalog.disk(id: target.whole.id)?.identity == target.whole.identity,
              catalog.disk(id: intent.target.attachmentID)?.identity == intent.target else { throw HelperFailure.targetChanged }
        if whole == nil {
            guard let geometry = target.whole.geometry else { throw HelperFailure.targetChanged }
            whole = try NativeDeviceLease(identity: target.whole.identity, geometry: geometry,
                                          role: .wholeDisk, access: .readOnlyIdentityPin)
        }
        guard await arbitration.unmountWhole(target.whole.identity) == .unmounted else { throw HelperFailure.operationBusy }
        try whole?.revalidate()
        let after = try await observe()
        guard after.observationsCurrent, after.protectionComplete,
              EligibilityPolicy.evaluateEject(target: target.whole.identity, in: after).isEligible,
              after.disks.filter({ $0.parentIDs.contains(target.whole.id) }).allSatisfy({ $0.volume?.mount == nil }),
              let geometry = target.whole.geometry else { throw HelperFailure.targetChanged }
        whole?.close(); whole = nil
        let terminal = try NativeDeviceLease(identity: target.whole.identity, geometry: geometry,
                                            role: .wholeDisk, access: .exclusiveMutation)
        whole = terminal
        do { try terminal.ejectAndClose() }
        catch { whole = nil; throw error }
        whole = nil
        release()
    }

    public func reconcileExternalRemoval(operationID: UUID) async throws {
        guard self.operationID == operationID, let target,
              wholeTermination?.terminationObserved == true, partitionTermination?.terminationObserved == true,
              !(await arbitration.hasPendingOSRequest()) else { throw HelperFailure.outcomeUnknown }
        try await requireAbsent(target)
        if let status = workerStatus {
            let settled = try await worker.reconcileExternalRemoval(token: status.token)
            workerStatus = settled
            guard settled.state == .resourcesReleased else { throw HelperFailure.outcomeUnknown }
        }
        try await requireAbsent(target)
        release()
    }

    private func requireAbsent(_ target: ExistingVolumeMountTarget) async throws {
        let catalog = try await observe()
        guard catalog.observationsCurrent else { throw HelperFailure.outcomeUnknown }
        let originals = [target.whole.identity, target.partition.identity]
        guard !catalog.disks.contains(where: { disk in originals.contains {
            disk.identity.attachmentID == $0.attachmentID || disk.identity.bsdName == $0.bsdName ||
                disk.identity.registryEntryID == $0.registryEntryID
        } }) else { throw HelperFailure.targetChanged }
    }

    private func release(keepEjectContext: Bool = false) {
        inspection?.close(); inspection = nil; partition?.close(); partition = nil; whole?.close(); whole = nil
        workerStatus = nil
        if !keepEjectContext {
            operationID = nil; intent = nil; target = nil; provider = nil; userID = nil
            wholeTermination = nil; partitionTermination = nil
        }
    }
}
