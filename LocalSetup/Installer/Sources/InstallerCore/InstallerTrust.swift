import Foundation
import Security
import CryptoKit
import Darwin

/// Synchronous trust checks. The service invokes these only on its dedicated serial executor.
enum InstallerTrust {
    static func signature(path: String, identifier: String) throws {
        var code: SecStaticCode?, requirement: SecRequirement?
        guard SecRequirementCreateWithString(InstallerContract.requirement(identifier: identifier) as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), requirement) == errSecSuccess else {
            throw InstallerFailure.untrustedInstallation
        }
    }

    static func installedApplication() throws -> InstalledApplication? {
        var metadata = stat()
        if lstat(InstallerContract.applicationPath, &metadata) != 0 {
            guard errno == ENOENT else { throw InstallerFailure.untrustedInstallation }
            return nil
        }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw InstallerFailure.untrustedInstallation }
        defer { close(fd) }
        try protectedMetadata(fd)
        for component in ["Library", "Application Support", "TernDrive", "TernDrive.app"] {
            let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw InstallerFailure.untrustedInstallation }
            close(fd); fd = next
            try protectedMetadata(fd)
        }
        var remaining = 8192
        try protectedTree(fd, depth: 0, remaining: &remaining)
        try signature(path: InstallerContract.applicationPath, identifier: "personal.macntfs.app")
        try signature(path: InstallerContract.helperPath, identifier: "personal.macntfs.helper")
        return try InstalledApplication(applicationSHA256: digest(path: InstallerContract.executablePath, limit: 128 * 1024 * 1024),
                                        helperSHA256: digest(path: InstallerContract.helperPath, limit: 128 * 1024 * 1024))
    }

    static func runningApplication(pid: Int32) throws {
        var code: SecCode?, staticCode: SecStaticCode?, requirement: SecRequirement?, information: CFDictionary?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary, [], &code) == errSecSuccess,
              let code,
              SecRequirementCreateWithString(InstallerContract.requirement(identifier: "personal.macntfs.app") as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, [], &information) == errSecSuccess,
              let values = information as? [String: Any],
              let executable = values[kSecCodeInfoMainExecutable as String] as? URL,
              executable.path == InstallerContract.executablePath,
              executable.resolvingSymlinksInPath().path == InstallerContract.executablePath else {
            throw InstallerFailure.otherApplicationCopy
        }
    }

    static func digest(path: String, limit: Int64) throws -> String {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw InstallerFailure.invalidPayload }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_size > 0, metadata.st_size <= limit else { throw InstallerFailure.invalidPayload }
        var hash = SHA256(), total: Int64 = 0, buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw InstallerFailure.invalidPayload }
            if count == 0 { break }
            total += Int64(count)
            guard total <= limit else { throw InstallerFailure.invalidPayload }
            hash.update(data: Data(buffer.prefix(count)))
        }
        guard total == metadata.st_size else { throw InstallerFailure.invalidPayload }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func privateDirectory(_ path: String) throws {
        guard mkdir(path, 0o700) == 0 else { throw InstallerFailure.systemFailure("A private installer workspace could not be created.") }
        var metadata = stat()
        guard lstat(path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR,
              metadata.st_uid == getuid(), metadata.st_mode & 0o077 == 0 else { throw InstallerFailure.invalidPayload }
    }

    static func boundedPrivateRead(_ url: URL, maximum: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw InstallerFailure.staleReport }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_uid == getuid(), metadata.st_nlink == 1, metadata.st_mode & 0o077 == 0,
              metadata.st_size > 0, metadata.st_size <= maximum else { throw InstallerFailure.staleReport }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while result.count <= maximum {
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw InstallerFailure.staleReport }
            if count == 0 { break }
            result.append(contentsOf: buffer.prefix(count))
        }
        guard result.count == metadata.st_size else { throw InstallerFailure.staleReport }
        return result
    }

    private static func protectedMetadata(_ fd: Int32) throws {
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_uid == 0, metadata.st_mode & 0o022 == 0,
              metadata.st_mode & S_IFMT == S_IFREG || metadata.st_mode & S_IFMT == S_IFDIR else {
            throw InstallerFailure.untrustedInstallation
        }
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            if errno == ENOENT { return }; throw InstallerFailure.untrustedInstallation
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        guard acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1, entry == nil else {
            throw InstallerFailure.untrustedInstallation
        }
    }

    private static func protectedTree(_ fd: Int32, depth: Int, remaining: inout Int) throws {
        guard depth < 32, remaining > 0 else { throw InstallerFailure.untrustedInstallation }
        let duplicate = dup(fd)
        guard duplicate >= 0 else { throw InstallerFailure.untrustedInstallation }
        guard let directory = fdopendir(duplicate) else { close(duplicate); throw InstallerFailure.untrustedInstallation }
        defer { closedir(directory) }
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            remaining -= 1
            guard remaining > 0 else { throw InstallerFailure.untrustedInstallation }
            let child = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard child >= 0 else { throw InstallerFailure.untrustedInstallation }
            defer { close(child) }
            try protectedMetadata(child)
            var metadata = stat()
            guard fstat(child, &metadata) == 0 else { throw InstallerFailure.untrustedInstallation }
            if metadata.st_mode & S_IFMT == S_IFDIR { try protectedTree(child, depth: depth + 1, remaining: &remaining) }
        }
    }
}
