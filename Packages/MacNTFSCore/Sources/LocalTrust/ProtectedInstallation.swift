import Foundation
import Security
import Darwin
import MachO
import CryptoKit

/// A narrowly scoped validation failure; this module never installs or changes ownership.
public enum InstallationTrustError: Error, Sendable {
    case protectedInstallationRequired
}

/// Fixed personal installation coordinates shared by the application and its embedded daemon.
public enum PersonalInstallation: Sendable {
    public static let applicationPath = "/Library/Application Support/TernDrive/TernDrive.app"
    public static let helperPath = applicationPath + "/Contents/Library/HelperTools/MacNTFSHelper"
    public static let appExecutablePath = applicationPath + "/Contents/MacOS/TernDrive"

    public static let standardApplicationPath = "/Applications/TernDrive.app"
    public static let standardHelperPath = "/Library/PrivilegedHelperTools/personal.macntfs.helper"
    public static let standardAppExecutablePath = standardApplicationPath + "/Contents/MacOS/TernDrive"

    public static let admittedApplicationPaths: [String] = [
        standardApplicationPath,
        applicationPath
    ]

    public static let admittedAppExecutablePaths: [String] = [
        standardAppExecutablePath,
        appExecutablePath
    ]

    public static let admittedHelperPaths: [String] = [
        standardHelperPath,
        helperPath
    ]

    public static func isAdmittedApplicationPath(_ path: String) -> Bool {
        admittedApplicationPaths.contains(path)
    }

    public static func isAdmittedHelperPath(_ path: String) -> Bool {
        admittedHelperPaths.contains(path)
    }

    public static func isAdmittedAppExecutablePath(_ path: String) -> Bool {
        admittedAppExecutablePaths.contains(path)
    }
}

/// All blocking filesystem/signature work runs on this dedicated serial executor.
public actor ProtectedInstallation {
    public enum ExecutableRole: Sendable { case application, helper }
    public static let shared = ProtectedInstallation()
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.installation-trust", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public func validate(role: ExecutableRole, appRequirement: String, helperRequirement: String) throws {
        var length: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &length)
        guard length > 0, length < 16_384 else { throw InstallationTrustError.protectedInstallationRequired }
        var buffer = [CChar](repeating: 0, count: Int(length))
        guard _NSGetExecutablePath(&buffer, &length) == 0,
              let canonical = realpath(buffer, nil) else { throw InstallationTrustError.protectedInstallationRequired }
        let executable = String(cString: canonical)
        free(canonical)

        if role == .application {
            guard PersonalInstallation.admittedAppExecutablePaths.contains(executable) else {
                throw InstallationTrustError.protectedInstallationRequired
            }
        } else {
            guard PersonalInstallation.admittedHelperPaths.contains(executable) else {
                throw InstallationTrustError.protectedInstallationRequired
            }
        }

        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
        defer { close(descriptor) }
        try validateMetadata(descriptor)

        let components: [String]
        if role == .application {
            if executable == PersonalInstallation.standardAppExecutablePath {
                components = ["Applications", "TernDrive.app"]
            } else {
                components = ["Library", "Application Support", "TernDrive", "TernDrive.app"]
            }
        } else {
            if executable == PersonalInstallation.standardHelperPath {
                components = ["Library", "PrivilegedHelperTools"]
            } else {
                components = ["Library", "Application Support", "TernDrive", "TernDrive.app"]
            }
        }

        for component in components {
            let next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
            close(descriptor); descriptor = next
            try validateMetadata(descriptor)
        }

        var remaining = 4096
        if components.last == "TernDrive.app" {
            try validateTree(descriptor, depth: 0, remaining: &remaining)
        } else if executable == PersonalInstallation.standardHelperPath {
            let helperFd = openat(descriptor, "personal.macntfs.helper", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard helperFd >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
            defer { close(helperFd) }
            try validateMetadata(helperFd)
        }

        var appValidated = false
        for appPath in PersonalInstallation.admittedApplicationPaths {
            if access(appPath, R_OK) == 0 {
                try validateSignature(path: appPath, requirement: appRequirement)
                appValidated = true
            }
        }
        guard appValidated else { throw InstallationTrustError.protectedInstallationRequired }

        var helperValidated = false
        for helperPath in PersonalInstallation.admittedHelperPaths {
            if access(helperPath, R_OK) == 0 {
                try validateSignature(path: helperPath, requirement: helperRequirement)
                helperValidated = true
            }
        }
        guard helperValidated else { throw InstallationTrustError.protectedInstallationRequired }
    }
}

private func validateMetadata(_ descriptor: Int32) throws {
    var metadata = stat()
    guard fstat(descriptor, &metadata) == 0, metadata.st_uid == 0, metadata.st_mode & 0o022 == 0,
          metadata.st_mode & S_IFMT == S_IFDIR || metadata.st_mode & S_IFMT == S_IFREG else {
        throw InstallationTrustError.protectedInstallationRequired
    }
    // This initial package layout has no ACLs. Refuse even mode-invisible named-user grants.
    guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else {
        if errno == ENOENT { return }
        throw InstallationTrustError.protectedInstallationRequired
    }
    defer { acl_free(UnsafeMutableRawPointer(acl)) }
    var entry: acl_entry_t?
    let result = acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry)
    guard result == -1, entry == nil else { throw InstallationTrustError.protectedInstallationRequired }
}

private func validateTree(_ descriptor: Int32, depth: Int, remaining: inout Int) throws {
    guard depth < 32, remaining > 0 else { throw InstallationTrustError.protectedInstallationRequired }
    let duplicate = dup(descriptor)
    guard duplicate >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
    guard let directory = fdopendir(duplicate) else { close(duplicate); throw InstallationTrustError.protectedInstallationRequired }
    defer { closedir(directory) }
    while let entry = readdir(directory) {
        let name = withUnsafePointer(to: &entry.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
        }
        if name == "." || name == ".." { continue }
        remaining -= 1
        guard remaining > 0 else { throw InstallationTrustError.protectedInstallationRequired }
        let child = openat(descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard child >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
        defer { close(child) }
        try validateMetadata(child)
        var metadata = stat()
        guard fstat(child, &metadata) == 0 else { throw InstallationTrustError.protectedInstallationRequired }
        if metadata.st_mode & S_IFMT == S_IFDIR { try validateTree(child, depth: depth + 1, remaining: &remaining) }
    }
}

private func validateSignature(path: String, requirement: String) throws {
    var code: SecStaticCode?
    var parsed: SecRequirement?
    guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess,
          SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
          let code, let parsed,
          SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), parsed) == errSecSuccess else {
        throw InstallationTrustError.protectedInstallationRequired
    }
}

/// A durable, root-owned receipt binds actual helper startup to its exact installed bytes.
/// Its only purpose is distinguishing a pre-main registration failure from an operational daemon.
public actor HelperStartupReceipt {
    public static let shared = HelperStartupReceipt()
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.startup-receipt", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private static let name = "helper-startup.json"
    private struct Record: Codable { let schema: Int; let helperSHA256: String; let epoch: UUID }

    public func recordStarted(epoch: UUID) throws {
        guard geteuid() == 0 else { throw InstallationTrustError.protectedInstallationRequired }
        let base = try baseDirectory()
        defer { close(base) }
        let record = Record(schema: 1, helperSHA256: try helperDigest(), epoch: epoch)
        let data = try JSONEncoder().encode(record)
        let temporary = ".helper-startup-" + UUID().uuidString + ".json"
        let fd = openat(base, temporary, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
        defer { close(fd); unlinkat(base, temporary, 0) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw InstallationTrustError.protectedInstallationRequired }
                offset += count
            }
        }
        guard fchmod(fd, 0o644) == 0, fsync(fd) == 0, fcntl(fd, F_FULLFSYNC) == 0,
              renameat(base, temporary, base, Self.name) == 0, fsync(base) == 0 else {
            throw InstallationTrustError.protectedInstallationRequired
        }
    }

    /// Called only after the coordinator has frozen admissions and proved no owned lifetime remains.
    public func recordQuiesced(epoch: UUID) throws {
        guard geteuid() == 0 else { throw InstallationTrustError.protectedInstallationRequired }
        let base = try baseDirectory()
        defer { close(base) }
        guard let receipt = try read(base: base) else { return }
        guard receipt.epoch == epoch, receipt.helperSHA256 == (try helperDigest()) else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        guard unlinkat(base, Self.name, 0) == 0, fsync(base) == 0 else {
            throw InstallationTrustError.protectedInstallationRequired
        }
    }

    /// Requires a verified signed helper that declares this startup-receipt contract.
    /// Legacy binaries cannot be inferred never-started merely because they lack a receipt.
    public func currentBuildNeverStarted(helperRequirement: String) throws -> Bool {
        let helperPath = PersonalInstallation.admittedHelperPaths.first(where: { access($0, R_OK) == 0 }) ?? PersonalInstallation.helperPath
        try validateSignature(path: helperPath, requirement: helperRequirement)
        var code: SecStaticCode?, information: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: helperPath) as CFURL, [], &code) == errSecSuccess,
              let code, SecCodeCopySigningInformation(code, [], &information) == errSecSuccess,
              let values = information as? [String: Any],
              let securedInfo = values[kSecCodeInfoPList as String] as? [String: Any],
              securedInfo["MacNTFSStartupReceiptVersion"] as? Int == 1 else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        let digest = try helperDigest(), base = try baseDirectory()
        defer { close(base) }
        return try read(base: base)?.helperSHA256 != digest
    }

    private func baseDirectory() throws -> Int32 {
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
        do {
            try validateMetadata(fd)
            for component in ["Library", "Application Support", "TernDrive"] {
                let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
                close(fd); fd = next
                try validateMetadata(fd)
            }
            return fd
        } catch { close(fd); throw error }
    }

    private func read(base: Int32) throws -> Record? {
        let fd = openat(base, Self.name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw InstallationTrustError.protectedInstallationRequired
        }
        defer { close(fd) }
        try validateMetadata(fd)
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_nlink == 1, metadata.st_size > 0, metadata.st_size <= 1024 else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        var bytes = [UInt8](repeating: 0, count: 1025)
        let count = Darwin.read(fd, &bytes, bytes.count)
        guard count == metadata.st_size else { throw InstallationTrustError.protectedInstallationRequired }
        let record = try JSONDecoder().decode(Record.self, from: Data(bytes.prefix(count)))
        guard record.schema == 1, record.helperSHA256.count == 64 else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        return record
    }

    private func helperDigest() throws -> String {
        if access(PersonalInstallation.standardHelperPath, R_OK) == 0 {
            return try digestOfStandardHelper()
        }
        var fd = try baseDirectory()
        defer { close(fd) }
        let parts = ["TernDrive.app", "Contents", "Library", "HelperTools", "MacNTFSHelper"]
        for (index, component) in parts.enumerated() {
            let next = openat(fd, component, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (index == parts.count - 1 ? 0 : O_DIRECTORY))
            guard next >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
            close(fd); fd = next
            try validateMetadata(fd)
        }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_size > 0, metadata.st_size < 128 * 1024 * 1024 else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        return try computeSHA256(fd: fd)
    }

    private func digestOfStandardHelper() throws -> String {
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
        do {
            try validateMetadata(fd)
            for component in ["Library", "PrivilegedHelperTools"] {
                let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
                close(fd); fd = next
                try validateMetadata(fd)
            }
            let helperFd = openat(fd, "personal.macntfs.helper", O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard helperFd >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
            defer { close(helperFd) }
            try validateMetadata(helperFd)
            var metadata = stat()
            guard fstat(helperFd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
                  metadata.st_size > 0, metadata.st_size < 128 * 1024 * 1024 else {
                throw InstallationTrustError.protectedInstallationRequired
            }
            return try computeSHA256(fd: helperFd)
        } catch {
            close(fd)
            throw error
        }
    }

    private func computeSHA256(fd: Int32) throws -> String {
        var hash = SHA256(), bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; throw InstallationTrustError.protectedInstallationRequired }
            bytes.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                }
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
