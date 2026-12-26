import Darwin
import Foundation
import BootMediaKit
import DiskDomain
import OperationContracts

/// A duplicated, immutable descriptor lifetime. No file path is accepted by the privileged writer.
public final class BootFlashSource: Sendable {
    public let descriptor: Int32
    public let byteCount: UInt64
    public let owner: UInt32
    private let device: dev_t
    private let inode: ino_t
    private let modifiedSeconds: Int
    private let modifiedNanoseconds: Int
    private let changedSeconds: Int
    private let changedNanoseconds: Int

    public init(duplicating descriptor: Int32, owner: UInt32) throws {
        let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 10)
        guard copy >= 0 else { throw HelperFailure.malformedRequest }
        var value = stat()
        guard fcntl(copy, F_GETFL) & O_ACCMODE == O_RDONLY,
              fstat(copy, &value) == 0, value.st_mode & S_IFMT == S_IFREG,
              value.st_uid == owner, owner != 0, value.st_nlink == 1,
              value.st_size >= 512, value.st_size <= 2 * 1_024 * 1_024 * 1_024 * 1_024 else {
            close(copy); throw HelperFailure.malformedRequest
        }
        self.descriptor = copy; self.owner = owner; byteCount = UInt64(value.st_size)
        device = value.st_dev; inode = value.st_ino
        modifiedSeconds = value.st_mtimespec.tv_sec; modifiedNanoseconds = value.st_mtimespec.tv_nsec
        changedSeconds = value.st_ctimespec.tv_sec; changedNanoseconds = value.st_ctimespec.tv_nsec
    }

    deinit { close(descriptor) }

    public func revalidate() throws {
        var value = stat()
        guard fstat(descriptor, &value) == 0, value.st_mode & S_IFMT == S_IFREG,
              value.st_uid == owner, value.st_dev == device, value.st_ino == inode,
              value.st_size == byteCount, value.st_nlink == 1,
              value.st_mtimespec.tv_sec == modifiedSeconds, value.st_mtimespec.tv_nsec == modifiedNanoseconds,
              value.st_ctimespec.tv_sec == changedSeconds, value.st_ctimespec.tv_nsec == changedNanoseconds else {
            throw HelperFailure.planMismatch
        }
    }
}

/// Blocking reads/writes belong to the implementation's dedicated I/O queue.
public protocol BootFlashExecuting: Sendable {
    func validateSource(_ source: BootFlashSource, image: BootImageDescriptor, geometry: DiskGeometry) async throws
    /// Normally unmounts descendants, validates current protection, then retains exclusive whole-device access.
    func prepare(_ plan: BootFlashPlan, source: BootFlashSource) async throws
    /// Called only after the coordinator's durable irreversible boundary.
    func write(_ plan: BootFlashPlan, source: BootFlashSource,
               progress: @escaping @Sendable (UInt64) async -> Void) async throws
    func verify(_ plan: BootFlashPlan, source: BootFlashSource) async throws
    /// Flushes and ejects via the retained whole descriptor; never reports success on mere absence.
    func eject(_ plan: BootFlashPlan) async throws
    func release(_ plan: BootFlashPlan) async throws
    func hasRetainedResources() async -> Bool
}
