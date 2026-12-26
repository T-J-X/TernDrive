import BitLockerAccess
import Darwin
import DiskDiscovery
import DiskDomain
import FilesystemProviders
import Foundation
import OperationContracts

/// Only a currently eligible external physical partition with a BitLocker signature is admitted.
public struct BitLockerMountTarget: Sendable, Equatable {
    public let partition: DiskSnapshot
    public let whole: DiskSnapshot

    public static func admit(_ identity: DiskIdentity, in catalog: CatalogSnapshot) throws -> Self {
        guard catalog.observationsCurrent, catalog.protectionComplete,
              EligibilityPolicy.evaluateMount(target: identity, access: .readOnly, in: catalog).isEligible,
              let partition = catalog.disk(id: identity.attachmentID), partition.identity == identity,
              partition.kind == .partition, partition.parentIDs.count == 1,
              partition.volume?.filesystem == .bitlocker, partition.volume?.mount == nil,
              let whole = catalog.disk(id: partition.parentIDs[0]), whole.kind == .physical,
              let geometry = whole.geometry, let partitionGeometry = partition.geometry,
              let extent = partition.partitionExtent, let scheme = whole.partitionScheme,
              scheme == .gpt || scheme == .mbr,
              GeometryPolicy.validate(geometry, scheme: scheme).isEmpty,
              GeometryPolicy.validate(partitionGeometry).isEmpty,
              GeometryPolicy.validate(extent: extent, on: geometry, scheme: scheme).isEmpty,
              geometry.logicalSectorSize == 512, partitionGeometry.logicalSectorSize == 512,
              partitionGeometry.physicalSectorSize == geometry.physicalSectorSize,
              partitionGeometry.sizeBytes == extent.lengthBytes else { throw BitLockerAccessError.unsafeAttachment }
        return .init(partition: partition, whole: whole)
    }

    func revalidate(in catalog: CatalogSnapshot) throws {
        let observed = try Self.admit(partition.identity, in: catalog)
        guard observed == self else { throw BitLockerAccessError.attachmentChanged }
    }

    /// Used only after the worker and source capabilities were positively released.
    /// A replacement attachment may reuse a BSD locator without reviving our resources.
    func originalIdentitiesAbsent(in catalog: CatalogSnapshot) -> Bool {
        guard catalog.observationsCurrent else { return false }
        let originals = [whole.identity, partition.identity]
        return !catalog.disks.contains { disk in originals.contains {
            disk.identity.attachmentID == $0.attachmentID || disk.identity.registryEntryID == $0.registryEntryID
        } }
    }
}

/// Reuses existing worker supervision and descriptor-based terminal eject; performs no disk writes.
public actor BitLockerMountExecutor: BitLockerExecuting {
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.bitlocker-executor", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let configuration: ExistingMountProviderConfiguration?
    private let observe: @Sendable () async throws -> CatalogSnapshot
    private let worker = FreshNTFSMountWorker()
    private let arbitration = HelperDiskArbitrationOperations()
    private var operationID: UUID?
    private var target: BitLockerMountTarget?
    private var userID: UInt32?
    private var whole: NativeDeviceLease?
    private var partition: NativeDeviceLease?
    private var workerStatus: FreshNTFSMountStatus?
    private var mountedIdentity: MountIdentity?
    private var wholeTermination: OwnedMediaTermination?
    private var partitionTermination: OwnedMediaTermination?

    public init(configuration: ExistingMountProviderConfiguration?,
                observe: @escaping @Sendable () async throws -> CatalogSnapshot) {
        self.configuration = configuration; self.observe = observe
    }

    public func availability() async -> BitLockerAccessAvailability {
        guard let configuration else { return .unavailable(.providerNotInstalled) }
        guard configuration.backend == .bitlockerReadOnly, configuration.qualified else { return .unavailable(.providerNotQualified) }
        do { try await worker.validateExistingInstallation(configuration); return .available }
        catch { return .unavailable(.providerNotInstalled) }
    }

    public func prepare(target identity: DiskIdentity, operationID: UUID, userID: UInt32) async throws {
        guard geteuid() == 0, self.operationID == nil || (whole == nil && partition == nil && workerStatus == nil),
              userID > 0, await availability() == .available else { throw BitLockerAccessError.unavailable }
        let target = try BitLockerMountTarget.admit(identity, in: await observe())
        self.operationID = operationID; self.target = target; self.userID = userID; mountedIdentity = nil
        guard let geometry = target.whole.geometry, let partitionGeometry = target.partition.geometry,
              let extent = target.partition.partitionExtent else { throw BitLockerAccessError.attachmentChanged }
        whole = try NativeDeviceLease(identity: target.whole.identity, geometry: geometry,
                                      role: .wholeDisk, access: .readOnlyIdentityPin)
        partition = try NativeDeviceLease(identity: identity, geometry: partitionGeometry,
            role: .partition(parent: target.whole.identity, extent: extent), access: .readOnlyIdentityPin, nodeKind: .block)
        wholeTermination = try OwnedMediaTermination(identity: target.whole.identity)
        partitionTermination = try OwnedMediaTermination(identity: identity)
        try whole?.revalidate(); try partition?.revalidate()
        try target.revalidate(in: await observe())
    }

    public func mount(operationID: UUID, credential: BitLockerCredential) async throws -> MountIdentity {
        guard self.operationID == operationID, let target, let whole, let partition,
              let userID, let configuration, workerStatus == nil else { throw BitLockerAccessError.outcomeUnknown }
        try target.revalidate(in: await observe())
        try whole.revalidate(); try partition.revalidate()
        let device = try partition.duplicateDescriptor()
        defer { close(device) }
        var descriptors = [Int32](repeating: -1, count: 2)
        guard pipe(&descriptors) == 0 else { throw BitLockerAccessError.unavailable }
        defer { descriptors.filter { $0 >= 0 }.forEach { close($0) } }
        for descriptor in descriptors {
            guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else { throw BitLockerAccessError.unavailable }
        }
        guard fcntl(descriptors[1], F_SETFL, O_NONBLOCK) == 0 else { throw BitLockerAccessError.unavailable }
        var frame = credential.transientTransportFrame()
        defer { frame.resetBytes(in: 0..<frame.count) }
        guard frame.count <= 1032 else { throw BitLockerAccessError.invalidPassword }
        let written = frame.withUnsafeBytes { Darwin.write(descriptors[1], $0.baseAddress, $0.count) }
        guard written == frame.count else { throw BitLockerAccessError.unavailable }
        close(descriptors[1]); descriptors[1] = -1
        let status = try await worker.launchExisting(userID: userID, deviceDescriptor: device,
            secretPipeDescriptor: descriptors[0], label: NTFSMountLabel("TernDrive BitLocker"),
            configuration: configuration, operationID: operationID)
        workerStatus = status
        guard let mount = try mountIdentity(from: status) else {
            if status.signal == nil, status.exitCode == 81 { throw BitLockerAccessError.incorrectCredential }
            throw status.exitCode == nil ? BitLockerAccessError.outcomeUnknown : BitLockerAccessError.unsupportedVolume
        }
        try whole.revalidate(); try partition.revalidate()
        mountedIdentity = mount
        return mount
    }

    public func reconcileStatus(operationID: UUID) async throws -> BitLockerObservedState {
        guard self.operationID == operationID, let target else { return .uncertain }
        if whole == nil, partition == nil, workerStatus == nil {
            if wholeTermination?.terminationObserved == true, partitionTermination?.terminationObserved == true {
                guard target.originalIdentitiesAbsent(in: try await observe()) else {
                    throw BitLockerAccessError.attachmentChanged
                }
                release(keepContext: false)
                return .externallyRemoved
            }
            return .unmounted
        }
        if wholeTermination?.terminationObserved == true, partitionTermination?.terminationObserved == true {
            guard !(await arbitration.hasPendingOSRequest()) else { return .uncertain }
            try await requireAbsent(target)
            if let status = workerStatus {
                let settled = try await worker.reconcileExternalRemoval(token: status.token)
                workerStatus = settled
                guard settled.state == .resourcesReleased else { return .uncertain }
            }
            try await requireAbsent(target)
            release(keepContext: false)
            return .externallyRemoved
        }
        try whole?.revalidate(); try partition?.revalidate()
        guard let status = workerStatus,
              let current = await worker.status(token: status.token) else { return .uncertain }
        workerStatus = current
        if let mount = try mountIdentity(from: current) {
            mountedIdentity = mount
            return .mounted(mount)
        }
        if mountedIdentity != nil {
            let settled = try await worker.reconcileExternalUnmount(token: status.token)
            workerStatus = settled
            guard settled.state == .unmounted else { return .uncertain }
            release(keepContext: true)
            return .unmounted
        }
        let settled = try await worker.reconcileFailedStartup(token: status.token)
        workerStatus = settled
        guard settled.state == .unmounted else { return .uncertain }
        let failure: BitLockerAccessError = current.signal == nil && current.exitCode == 81 ? .incorrectCredential : .unsupportedVolume
        release(keepContext: false)
        return .failedBeforeMount(failure)
    }

    private func mountIdentity(from status: FreshNTFSMountStatus) throws -> MountIdentity? {
        guard status.state == .mountedReadOnly, let filesystemID = status.filesystemID,
              let target, let userID else { return nil }
        if let mountedIdentity {
            guard mountedIdentity.filesystemID == filesystemID, mountedIdentity.mountPath == status.mountpoint else {
                throw BitLockerAccessError.outcomeUnknown
            }
            return mountedIdentity
        }
        return .init(mountID: UUID(), generation: 1, disk: target.partition.identity,
                     filesystemID: filesystemID, mountPath: status.mountpoint, accessMode: .readOnly, ownerUserID: userID)
    }

    public func hasRetainedResources() async -> Bool { whole != nil || partition != nil || workerStatus != nil }

    public func releaseFailedPreparation(operationID: UUID) async throws {
        guard self.operationID == operationID else { return }
        if let status = workerStatus {
            let settled = try await worker.reconcileFailedStartup(token: status.token)
            workerStatus = settled
            guard settled.state == .unmounted else { throw BitLockerAccessError.outcomeUnknown }
        }
        release(keepContext: false)
    }

    public func finish(operationID: UUID, ejectWhole: Bool) async throws {
        guard self.operationID == operationID, let target,
              !(await arbitration.hasPendingOSRequest()) else { throw BitLockerAccessError.outcomeUnknown }
        if let status = workerStatus {
            let settled = try await worker.normalUnmount(token: status.token)
            workerStatus = settled
            guard settled.state == .unmounted else { throw BitLockerAccessError.busy }
        }
        workerStatus = nil
        partition?.close(); partition = nil
        if !ejectWhole { release(keepContext: true); return }
        let catalog = try await observe()
        guard EligibilityPolicy.evaluateEject(target: target.whole.identity, in: catalog).isEligible,
              catalog.disk(id: target.whole.id)?.identity == target.whole.identity,
              catalog.disk(id: target.partition.id)?.identity == target.partition.identity,
              let geometry = target.whole.geometry else { throw BitLockerAccessError.attachmentChanged }
        if whole == nil {
            whole = try NativeDeviceLease(identity: target.whole.identity, geometry: geometry,
                                          role: .wholeDisk, access: .readOnlyIdentityPin)
        }
        guard await arbitration.unmountWhole(target.whole.identity) == .unmounted else { throw BitLockerAccessError.busy }
        try whole?.revalidate()
        let after = try await observe()
        guard after.observationsCurrent, after.protectionComplete,
              EligibilityPolicy.evaluateEject(target: target.whole.identity, in: after).isEligible,
              after.disks.filter({ $0.parentIDs.contains(target.whole.id) }).allSatisfy({ $0.volume?.mount == nil }) else {
            throw BitLockerAccessError.attachmentChanged
        }
        whole?.close(); whole = nil
        let terminal = try NativeDeviceLease(identity: target.whole.identity, geometry: geometry,
                                            role: .wholeDisk, access: .exclusiveMutation)
        whole = terminal
        do { try terminal.ejectAndClose() }
        catch { whole = nil; throw error }
        whole = nil
        release(keepContext: false)
    }

    private func release(keepContext: Bool) {
        partition?.close(); partition = nil; whole?.close(); whole = nil; workerStatus = nil
        if !keepContext {
            operationID = nil; target = nil; userID = nil; mountedIdentity = nil
            wholeTermination = nil; partitionTermination = nil
        }
    }

    private func requireAbsent(_ target: BitLockerMountTarget) async throws {
        let catalog = try await observe()
        guard catalog.observationsCurrent else { throw BitLockerAccessError.outcomeUnknown }
        let originals = [target.whole.identity, target.partition.identity]
        guard !catalog.disks.contains(where: { disk in originals.contains {
            disk.identity.attachmentID == $0.attachmentID || disk.identity.bsdName == $0.bsdName ||
                disk.identity.registryEntryID == $0.registryEntryID
        } }) else { throw BitLockerAccessError.attachmentChanged }
    }
}
