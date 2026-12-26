import Foundation
import Security
import Darwin
import MachO
import CryptoKit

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

        switch role {
        case .application:
            guard PersonalInstallation.isAdmittedAppExecutablePath(executable) else {
                throw InstallationTrustError.protectedInstallationRequired
            }
        case .helper:
            guard PersonalInstallation.isAdmittedHelperPath(executable) else {
                throw InstallationTrustError.protectedInstallationRequired
            }
        }

        let descriptor = try openProtectedPath(.application)
        defer { close(descriptor) }
        var remaining = 4096
        try validateTree(descriptor, depth: 0, remaining: &remaining)
        try validateSignature(path: PersonalInstallation.applicationPath, requirement: appRequirement)
        try validateSignature(path: PersonalInstallation.helperPath, requirement: helperRequirement)
    }
}

/// Walk only fixed package paths. Each component must be root-owned, protected and link-free.
private enum ProtectedPath {
    case support, application, helper

    var path: String {
        switch self {
        case .support: PersonalInstallation.supportDirectory
        case .application: PersonalInstallation.applicationPath
        case .helper: PersonalInstallation.helperPath
        }
    }
}

private func openProtectedPath(_ target: ProtectedPath) throws -> Int32 {
    var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
    do {
        try validateMetadata(fd)
        let parts = target.path.split(separator: "/")
        for (index, component) in parts.enumerated() {
            let file = target == .helper && index == parts.count - 1
            let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (file ? 0 : O_DIRECTORY)
            let next = openat(fd, String(component), flags)
            guard next >= 0 else { throw InstallationTrustError.protectedInstallationRequired }
            close(fd)
            fd = next
            try validateMetadata(fd)
        }
        return fd
    } catch {
        close(fd)
        throw error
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
    private var completedQuiescence: HelperStartupRecord?

    public func recordStarted(epoch: UUID) throws {
        guard geteuid() == 0 else { throw InstallationTrustError.protectedInstallationRequired }
        let base = try openProtectedPath(.support)
        defer { close(base) }
        let digest = try installedHelperDigest()
        let record = try HelperStartupRecord.forStartup(
            previous: read(base: base), installedSHA256: digest, epoch: epoch
        )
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
        completedQuiescence = nil
    }

    /// Called only after the coordinator has frozen admissions and proved no owned lifetime remains.
    public func recordQuiesced(epoch: UUID) throws {
        guard geteuid() == 0 else { throw InstallationTrustError.protectedInstallationRequired }
        let base = try openProtectedPath(.support)
        defer { close(base) }
        let digest = try installedHelperDigest()
        guard let receipt = try HelperStartupRecord.receiptToRetire(
            current: read(base: base), completed: completedQuiescence, installedSHA256: digest, epoch: epoch
        ) else { return }
        guard unlinkat(base, Self.name, 0) == 0, fsync(base) == 0 else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        completedQuiescence = receipt
    }

    package func requireHandshake(epoch: UUID, scope: HelperSessionScope) throws {
        let digest = try installedHelperDigest()
        let base = try openProtectedPath(.support)
        defer { close(base) }
        try HelperStartupRecord.requireHandshake(
            read(base: base), installedSHA256: digest, epoch: epoch, scope: scope
        )
    }

    /// Requires a verified signed helper that declares this startup-receipt contract.
    /// Legacy binaries cannot be inferred never-started merely because they lack a receipt.
    public func currentBuildNeverStarted(helperRequirement: String, expectedHelperSHA256: String) throws -> Bool {
        let helperPath = PersonalInstallation.helperPath
        try validateSignature(path: helperPath, requirement: helperRequirement)
        var code: SecStaticCode?, information: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: helperPath) as CFURL, [], &code) == errSecSuccess,
              let code, SecCodeCopySigningInformation(code, [], &information) == errSecSuccess,
              let values = information as? [String: Any],
              let securedInfo = values[kSecCodeInfoPList as String] as? [String: Any],
              securedInfo["MacNTFSStartupReceiptVersion"] as? Int == 1 else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        return try hasNoStartupReceipt(expectedHelperSHA256: expectedHelperSHA256)
    }

    /// A separate absence check for the exact pre-contract builds reviewed by HelperClient.
    /// This alone never establishes eligibility to remove a registration.
    package func hasNoStartupReceipt(expectedHelperSHA256: String) throws -> Bool {
        let digest = try installedHelperDigest()
        let base = try openProtectedPath(.support)
        defer { close(base) }
        return try HelperStartupRecord.hasNoReceipt(
            read(base: base), expectedSHA256: expectedHelperSHA256, installedSHA256: digest
        )
    }

    private func read(base: Int32) throws -> HelperStartupRecord? {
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
        return try JSONDecoder().decode(HelperStartupRecord.self, from: Data(bytes.prefix(count)))
    }

    /// Recovery and startup hash the same protected descriptor path, regardless of other copies.
    package func installedHelperDigest() throws -> String {
        let fd = try openProtectedPath(.helper)
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_size > 0, metadata.st_size < 128 * 1024 * 1024 else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        var remaining = metadata.st_size
        var hash = SHA256(), bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; throw InstallationTrustError.protectedInstallationRequired }
            guard count <= remaining else { throw InstallationTrustError.protectedInstallationRequired }
            remaining -= off_t(count)
            bytes.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                }
            }
        }
        guard remaining == 0 else { throw InstallationTrustError.protectedInstallationRequired }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
