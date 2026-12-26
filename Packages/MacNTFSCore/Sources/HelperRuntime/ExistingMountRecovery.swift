import Darwin
import DiskDomain
import Foundation
import OperationContracts

/// Read-only recovery after a proven OS reboot: old processes, mount instances and descriptors cannot survive it.
/// Same-boot helper crashes remain uncertain until a separate exact worker-instance observer is qualified.
public actor ExistingMountRecovery {
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.existing-recovery", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let observe: @Sendable () async throws -> CatalogSnapshot

    public init(observe: @escaping @Sendable () async throws -> CatalogSnapshot) { self.observe = observe }

    /// Kernel-generated identity of this boot, recorded before a worker can exist.
    public func bootSessionID() throws -> UUID {
        var bytes = [CChar](repeating: 0, count: 128), size = 128
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0,
              size > 1, size <= bytes.count,
              let id = UUID(uuidString: String(decoding: bytes.prefix(size - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self)) else {
            throw HelperFailure.outcomeUnknown
        }
        return id
    }

    /// Never opens a raw device, unmounts, ejects, removes a path or signals a process.
    public func reconcile(_ record: ExistingMountRecord) async throws {
        guard let oldBoot = record.bootSessionID, oldBoot != (try bootSessionID()) else { throw HelperFailure.outcomeUnknown }
        let token = record.operationID.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let path = "/Volumes/TernDrive/" + token
        if let mount = record.mount {
            guard mount.mountPath == path, mount.disk == record.intent.target,
                  mount.ownerUserID == record.principal.userID else { throw HelperFailure.outcomeUnknown }
        }
        for _ in 0..<2 {
            let catalog = try await observe()
            guard catalog.observationsCurrent, catalog.protectionComplete,
                  !catalog.disks.contains(where: {
                      $0.identity.attachmentID == record.intent.target.attachmentID ||
                      $0.identity.bsdName == record.intent.target.bsdName ||
                      $0.identity.registryEntryID == record.intent.target.registryEntryID
                  }) else { throw HelperFailure.targetChanged }
            var pointer: UnsafeMutablePointer<statfs>?
            let count = getmntinfo_r_np(&pointer, MNT_NOWAIT)
            guard count > 0, let pointer else { throw HelperFailure.outcomeUnknown }
            defer { free(pointer) }
            for index in 0..<Int(count) {
                var mount = pointer[index]
                let mountPath = withUnsafeBytes(of: &mount.f_mntonname) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
                let filesystemID = "\(mount.f_fsid.val.0):\(mount.f_fsid.val.1)"
                guard mountPath != path, record.mount?.filesystemID != filesystemID else { throw HelperFailure.outcomeUnknown }
            }
        }
        guard oldBoot != (try bootSessionID()) else { throw HelperFailure.outcomeUnknown }
    }
}
