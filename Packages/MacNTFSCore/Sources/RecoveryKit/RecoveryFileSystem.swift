#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation

/// The scanner retains its descriptors. Only the filesystem observations behind
/// those descriptors vary between Darwin and the in-process fixture tests.
struct RecoveryVolume: Sendable {
    let filesystemID: String
    let mountPath: String
    let type: String
    let local: Bool
    let readOnly: Bool
    let availableBlocks: UInt64
    let blockSize: UInt64

    func admitOutput(source: Self, bytes: UInt64) throws {
        guard !source.filesystemID.isEmpty, source.filesystemID != "0:0" else { throw RecoveryFailure.sourceUnsupported }
        guard source.filesystemID != filesystemID else { throw RecoveryFailure.sameFilesystem }
        let (available, overflow) = availableBlocks.multipliedReportingOverflow(by: blockSize)
        guard blockSize > 0, !overflow, available >= bytes else { throw RecoveryFailure.insufficientSpace }
    }

    fileprivate func validate(_ mount: MountIdentity) throws {
        guard !filesystemID.isEmpty, filesystemID != "0:0", filesystemID == mount.filesystemID,
              mountPath.utf8.elementsEqual(mount.mountPath.utf8), mountPath.utf8.first == 47,
              !mountPath.utf8.contains(0) else { throw RecoveryFailure.destinationChanged }
        guard !readOnly, mount.accessMode == .readWrite else { throw RecoveryFailure.readOnlyDestination }
        guard local, ["apfs", "hfs"].contains(type) else { throw RecoveryFailure.unsupportedDestination }
    }
}

struct RecoveryStorage: Sendable {
    let observe: @Sendable (Int32) throws -> RecoveryVolume

    func validateDestination(_ descriptor: Int32, mount: MountIdentity) throws -> RecoveryVolume {
        let current = try observe(descriptor)
        try current.validate(mount)
        let root = try RecoveryFS.directory(URL(fileURLWithPath: mount.mountPath, isDirectory: true))
        defer { close(root) }
        let named = try observe(root)
        try named.validate(mount)
        guard named.type == current.type else { throw RecoveryFailure.destinationChanged }
        return current
    }
}

#if os(macOS)
extension RecoveryStorage {
    /// This is the sole observation source exposed through the public coordinator.
    static let live = Self { descriptor in
        let fs = try RecoveryFS.filesystem(descriptor)
        return RecoveryVolume(
            filesystemID: RecoveryFS.filesystemID(fs), mountPath: RecoveryFS.mountPath(fs),
            type: RecoveryFS.type(fs), local: fs.f_flags & UInt32(MNT_LOCAL) != 0,
            readOnly: fs.f_flags & UInt32(MNT_RDONLY) != 0,
            availableBlocks: fs.f_bavail, blockSize: UInt64(fs.f_bsize)
        )
    }
}

extension RecoveryFS {
    static func filesystem(_ fd: Int32) throws -> statfs {
        var value = statfs()
        guard fstatfs(fd, &value) == 0 else { throw RecoveryFailure.io(errno) }
        return value
    }

    static func filesystemID(_ value: statfs) -> String { "\(value.f_fsid.val.0):\(value.f_fsid.val.1)" }

    static func type(_ value: statfs) -> String {
        var name = value.f_fstypename
        return withUnsafeBytes(of: &name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }

    static func mountPath(_ value: statfs) -> String {
        var name = value.f_mntonname
        return withUnsafeBytes(of: &name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }
}
#endif
