import Darwin
import DiskDomain
import Foundation

extension RecoveryFS {
    static func filesystem(_ fd: Int32) throws -> statfs {
        var value = statfs(); guard fstatfs(fd, &value) == 0 else { throw RecoveryFailure.io(errno) }; return value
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
    static func validateDestination(_ descriptor: Int32, mount: MountIdentity) throws -> statfs {
        guard mount.accessMode == .readWrite else { throw RecoveryFailure.readOnlyDestination }
        let current = try filesystem(descriptor)
        guard filesystemID(current) == mount.filesystemID, mountPath(current) == mount.mountPath else { throw RecoveryFailure.destinationChanged }
        guard current.f_flags & UInt32(MNT_RDONLY) == 0 else { throw RecoveryFailure.readOnlyDestination }
        guard ["apfs", "hfs"].contains(type(current)) else { throw RecoveryFailure.unsupportedDestination }
        let mountRoot = try directory(URL(fileURLWithPath: mount.mountPath)); defer { close(mountRoot) }
        guard filesystemID(try filesystem(mountRoot)) == mount.filesystemID else { throw RecoveryFailure.destinationChanged }
        return current
    }
}
