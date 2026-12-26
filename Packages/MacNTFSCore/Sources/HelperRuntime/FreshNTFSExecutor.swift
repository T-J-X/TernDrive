import Darwin
import DiskDomain
import DiskDiscovery
import FilesystemProviders
import Foundation
import OperationContracts

/// The first physical backend is deliberately limited to one freshly created GPT NTFS partition.
/// The coordinator persists its irreversible marker before calling mutate; accepted work outlives XPC.
public actor FreshNTFSExecutor: HelperFreshMountExecuting, HelperExternalRemovalReconciling {
    private nonisolated let worker = DispatchSerialQueue(label: "personal.macntfs.fresh-ntfs", qos: .userInitiated)
    nonisolated public var unownedExecutor: UnownedSerialExecutor { worker.asUnownedSerialExecutor() }
    private let planner: FreshNTFSPlanning
    private let configuration: FreshNTFSConfiguration
    private let tools = InheritedDeviceToolRunner()
    private let arbitration = HelperDiskArbitrationOperations()
    private var operation: UUID?
    private var whole: NativeDeviceLease?
    private var partition: NativeDeviceLease?
    private var wholeTermination: OwnedMediaTermination?
    private var partitionTermination: OwnedMediaTermination?
    private var originalScheme: PartitionScheme?
    private var formatted = false
    private var verified = false
    private var retainedPlan: UUID?
    private let mountWorker = FreshNTFSMountWorker()
    private var mountStatus: FreshNTFSMountStatus?

    public init(planner: FreshNTFSPlanning, configuration: FreshNTFSConfiguration) {
        self.planner = planner; self.configuration = configuration
    }

    public func prepare(_ plan: PreparedOperation) async throws {
        guard configuration.hostIsQualified, geteuid() == 0, operation == nil, whole == nil, partition == nil, plan.draft.scope == .wholeDisk,
              plan.draft.filesystem == .ntfs, plan.draft.scheme == .gpt,
              plan.providerBuild == configuration.providerBuild,
              let layout = plan.wholeDiskLayout, layout.scheme == .gpt, layout.partitions.count == 1 else {
            throw HelperFailure.providerUnqualified
        }
        operation = plan.id
        try await validateProvider(plan)
        let snapshot = try await planner.catalog()
        guard let target = snapshot.disk(id: plan.draft.target.attachmentID), target.identity == plan.draft.target,
              target.geometry == layout.geometry, target.partitionScheme == .gpt || target.partitionScheme == .mbr else {
            throw HelperFailure.targetChanged
        }
        originalScheme = target.partitionScheme
        whole = try NativeDeviceLease(identity: target.identity, geometry: layout.geometry,
                                      role: .wholeDisk, access: .readOnlyIdentityPin)
        wholeTermination = try OwnedMediaTermination(identity: target.identity)
        switch await arbitration.unmountWhole(target.identity) {
        case .unmounted: break
        case .identityChanged: throw HelperFailure.targetChanged
        case .refused, .outcomeUnknown: throw HelperFailure.operationBusy
        }
        try whole?.revalidate()
        try await planner.revalidate(plan)
        let unmounted = try await planner.catalog()
        guard plan.affectedIdentities.allSatisfy({ identity in
            guard let disk = unmounted.disk(id: identity.attachmentID) else { return false }
            return disk.identity == identity && disk.volume?.mount == nil
        }) else { throw HelperFailure.operationBusy }
        // Retain the read pin through the coordinator's final plan checks. A whole exclusive
        // writer legitimately retires partition IOMedia nodes, so acquire it only in mutate.
    }

    public func mutate(_ plan: PreparedOperation) async throws {
        guard operation == plan.id, let layout = plan.wholeDiskLayout,
              layout.partitions.count == 1, let pin = whole, pin.access == .readOnlyIdentityPin else {
            throw HelperFailure.planMismatch
        }
        let extent = layout.partitions[0]
        let sector = UInt64(layout.geometry.logicalSectorSize)
        guard sector == 512, extent.startBytes % sector == 0, extent.lengthBytes % sector == 0 else {
            throw HelperFailure.planMismatch
        }
        try await validateProvider(plan)
        try pin.revalidate()
        pin.close(); self.whole = nil
        let whole = try NativeDeviceLease(identity: plan.draft.target, geometry: layout.geometry,
                                         role: .wholeDisk, access: .exclusiveMutation)
        self.whole = whole
        try whole.writeFreshGPT(layout)
        whole.close(); self.whole = nil
        // Closing the writer lets the kernel rescan its partition scheme. Reopen only the
        // original registry identity; a replacement cannot advance to the partition formatter.
        self.whole = try NativeDeviceLease(identity: plan.draft.target, geometry: layout.geometry,
                                          role: .wholeDisk, access: .readOnlyIdentityPin)
        _ = try await observeNewPartition(plan, expected: extent, requireUnmounted: false)
        // Old filesystem signatures can cause an automatic mount when the new map is probed.
        // Normally unmount only this pinned whole device again; busy media never gets forced.
        guard await arbitration.unmountWhole(plan.draft.target) == .unmounted else { throw HelperFailure.operationBusy }
        let target = try await observeNewPartition(plan, expected: extent)
        guard let geometry = target.geometry else { throw HelperFailure.targetChanged }
        partition = try NativeDeviceLease(identity: target.identity, geometry: geometry,
            role: .partition(parent: plan.draft.target, extent: extent), access: .exclusiveMutation, nodeKind: .block)
        partitionTermination = try OwnedMediaTermination(identity: target.identity)
        guard let partition else { throw HelperFailure.targetChanged }
        try self.whole?.revalidate()
        try await run(.quickFormatNTFS(label: plan.draft.label, sectorSize: UInt32(sector),
                      startSector: extent.startBytes / sector, sectorCount: extent.lengthBytes / sector),
                      on: partition, digest: configuration.mkntfsSHA256)
        formatted = true
    }

    public func verify(_ plan: PreparedOperation) async throws {
        guard operation == plan.id, formatted, let partition,
              let layout = plan.wholeDiskLayout, layout.partitions.count == 1 else { throw HelperFailure.planMismatch }
        try whole?.revalidate()
        try partition.revalidate()
        let boot = try partition.readBootSector()
        let expectedSectors = layout.partitions[0].lengthBytes / UInt64(layout.geometry.logicalSectorSize)
        let observedSectors = boot.count >= 48 ? (0..<8).reduce(UInt64(0)) { $0 | UInt64(boot[40 + $1]) << (8 * $1) } : 0
        guard boot.count >= 512, Array(boot[3..<11]) == Array("NTFS    ".utf8),
              boot[510] == 0x55, boot[511] == 0xaa,
              UInt32(boot[11]) | UInt32(boot[12]) << 8 == layout.geometry.logicalSectorSize,
              observedSectors == expectedSectors - 1 else {
            throw HelperFailure.targetChanged
        }
        let result = try await run(.inspectNTFS, on: partition, digest: configuration.ntfsinfoSHA256)
        let output = String(decoding: result.standardOutput, as: UTF8.self)
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        func field(_ key: String) -> String? {
            let matches = lines.filter { $0.hasPrefix(key + ":") }
            guard matches.count == 1 else { return nil }
            return String(matches[0].dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        guard field("Volume Flags") == "0x0000", field("Volume Name") == plan.draft.label,
              field("Volume Version") == "3.1",
              field("Sector Size") == String(layout.geometry.logicalSectorSize) else {
            throw HelperFailure.providerUnqualified
        }
        // Inspection uses the same exclusive block descriptor; observation of a name alone
        // never establishes the formatted result. Mounting writable is a separate operation.
        try partition.revalidate()
        _ = try await observeNewPartition(plan, expected: layout.partitions[0])
        verified = true
    }

    public func release(_ plan: PreparedOperation) async throws {
        guard operation == plan.id else { return }
        // A timed-out DA request still owns its callback. Preserve its media pin until terminal.
        while await arbitration.hasPendingOSRequest() {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { continuation.resume() }
            }
        }
        if verified {
            retainedPlan = plan.id
            operation = nil
            return
        }
        partition?.close(); partition = nil
        whole?.close(); whole = nil
        wholeTermination = nil; partitionTermination = nil
        operation = nil; originalScheme = nil; formatted = false
    }

    public func hasRetainedResources() async -> Bool { retainedPlan != nil || whole != nil || partition != nil || mountStatus != nil }

    public func mountFresh(_ plan: PreparedOperation, userID: UInt32) async throws -> MountIdentity {
        guard configuration.hostIsQualified else { throw HelperFailure.providerUnqualified }
        guard retainedPlan == plan.id, verified, userID != 0, let whole, let partition, mountStatus == nil else {
            throw HelperFailure.planMismatch
        }
        try whole.revalidate(); try partition.revalidate()
        let descriptor = try partition.duplicateDescriptor()
        defer { close(descriptor) }
        let status = try await mountWorker.launch(userID: userID, deviceDescriptor: descriptor,
                                                 label: NTFSMountLabel(plan.draft.label))
        mountStatus = status
        guard status.state == .mountedWritable else { throw HelperFailure.providerUnqualified }
        try whole.revalidate(); try partition.revalidate()
        // The user-owned FUSE mount intentionally denies root filesystem traversal.
        // Its supervisor independently verifies the kernel mount table and returns that fsid.
        guard let fsid = status.filesystemID else { throw HelperFailure.providerUnqualified }
        return MountIdentity(mountID: UUID(), generation: 1, disk: partition.identity, filesystemID: fsid,
                             mountPath: status.mountpoint, accessMode: .readWrite, ownerUserID: userID)
    }

    public func unmountFresh(_ plan: PreparedOperation) async throws {
        guard retainedPlan == plan.id else { throw HelperFailure.planMismatch }
        guard await !arbitration.hasPendingOSRequest() else { throw HelperFailure.operationBusy }
        if let status = mountStatus {
            let settled = try await mountWorker.normalUnmount(token: status.token)
            mountStatus = settled
            guard settled.state == .unmounted else { throw HelperFailure.operationBusy }
        }
        mountStatus = nil
        partition?.close(); partition = nil
        guard let geometry = plan.wholeDiskLayout?.geometry else { throw HelperFailure.planMismatch }
        // A failed prior terminal attempt retains the original plan, never a reusable consumed fd.
        if whole == nil {
            whole = try NativeDeviceLease(identity: plan.draft.target, geometry: geometry,
                                          role: .wholeDisk, access: .readOnlyIdentityPin)
            guard await arbitration.unmountWhole(plan.draft.target) == .unmounted else { throw HelperFailure.operationBusy }
        }
        try whole?.revalidate()
        whole?.close(); whole = nil
        // A remaining partition driver can keep a read-pin eject busy. Exclusive whole access
        // retires only already-unmounted children and refuses any mounted/busy consumer.
        let terminal = try NativeDeviceLease(identity: plan.draft.target, geometry: geometry,
                                            role: .wholeDisk, access: .exclusiveMutation)
        whole = terminal
        defer { whole = nil }
        try terminal.ejectAndClose()
        retainedPlan = nil; verified = false; formatted = false; originalScheme = nil
        wholeTermination = nil; partitionTermination = nil
    }

    /// Recovery never opens a device node or invokes an unmount, eject, formatter or process signal.
    /// Observed termination is tied to IOKit objects watched before use, not a missing BSD name.
    public func reconcileExternalRemoval(_ plan: PreparedOperation) async throws {
        guard retainedPlan == plan.id, operation == nil,
              !(await arbitration.hasPendingOSRequest()) else { throw HelperFailure.operationBusy }
        guard wholeTermination?.terminationObserved == true,
              partitionTermination?.terminationObserved == true else { throw HelperFailure.outcomeUnknown }
        try await requireNoOriginalOrReplacementMedia(plan)
        if let status = mountStatus {
            let settled = try await mountWorker.reconcileExternalRemoval(token: status.token)
            mountStatus = settled
            guard settled.state == .resourcesReleased else { throw HelperFailure.outcomeUnknown }
        }
        // Recheck after the worker actor hop. A replacement never becomes a cleanup target.
        try await requireNoOriginalOrReplacementMedia(plan)
        partition?.close(); partition = nil
        whole?.close(); whole = nil
        mountStatus = nil; retainedPlan = nil; verified = false; formatted = false; originalScheme = nil
        wholeTermination = nil; partitionTermination = nil
    }

    private func requireNoOriginalOrReplacementMedia(_ plan: PreparedOperation) async throws {
        let snapshot = try await planner.catalog()
        guard snapshot.observationsCurrent else { throw HelperFailure.outcomeUnknown }
        let originals = [plan.draft.target] + (partition.map { [$0.identity] } ?? [])
        guard !snapshot.disks.contains(where: { disk in
            originals.contains { original in
                disk.identity.attachmentID == original.attachmentID || disk.identity.bsdName == original.bsdName ||
                    (original.registryEntryID != nil && disk.identity.registryEntryID == original.registryEntryID)
            }
        }) else { throw HelperFailure.targetChanged }
    }

    @discardableResult
    private func run(_ command: InheritedDeviceCommand, on lease: NativeDeviceLease,
                     digest: String) async throws -> HelperToolResult {
        try lease.revalidate()
        let duplicate = try lease.duplicateDescriptor()
        defer { close(duplicate) }
        let result = try await tools.run(command, deviceDescriptor: duplicate, expectedBinarySHA256: digest)
        guard result.exitCode == 0, result.signal == nil, !result.outputTruncated else {
            throw HelperFailure.providerUnqualified
        }
        try lease.revalidate()
        return result
    }

    private func observeNewPartition(_ plan: PreparedOperation, expected: PartitionExtent,
                                     requireUnmounted: Bool = true) async throws -> DiskSnapshot {
        for _ in 0..<25 {
            try whole?.revalidate()
            let snapshot = try await planner.catalog()
            guard let parent = snapshot.disk(id: plan.draft.target.attachmentID), parent.identity == plan.draft.target,
                  parent.geometry == plan.wholeDiskLayout?.geometry else { throw HelperFailure.targetChanged }
            let children = snapshot.disks.filter { $0.parentIDs.contains(parent.id) }
            if snapshot.observationsCurrent, parent.partitionScheme == .gpt, children.count == 1,
               let child = children.first, child.kind == .partition, let extent = child.partitionExtent,
               extent.startBytes == expected.startBytes, extent.lengthBytes == expected.lengthBytes,
               ["Microsoft Basic Data", "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"].contains(extent.typeIdentifier),
               (!requireUnmounted || child.volume?.mount == nil) {
                return child
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw HelperFailure.targetChanged
    }

    private func validateProvider(_ plan: PreparedOperation) async throws {
        guard let layout = plan.wholeDiskLayout, let extent = layout.partitions.first else { throw HelperFailure.planMismatch }
        try await tools.validate(.quickFormatNTFS(label: plan.draft.label, sectorSize: layout.geometry.logicalSectorSize,
            startSector: extent.startBytes / UInt64(layout.geometry.logicalSectorSize),
            sectorCount: extent.lengthBytes / UInt64(layout.geometry.logicalSectorSize)), expectedBinarySHA256: configuration.mkntfsSHA256)
        try await tools.validate(.inspectNTFS, expectedBinarySHA256: configuration.ntfsinfoSHA256)
        try await mountWorker.validateInstallation()
    }
}
