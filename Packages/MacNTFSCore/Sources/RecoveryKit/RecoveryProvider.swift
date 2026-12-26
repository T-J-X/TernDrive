import CryptoKit
import Darwin
import Foundation
import Security

/// Historical, signed PhotoRec executable only. Its pin says nothing about
/// the native scanner linked into a later app build. Retain for legacy checks.
public enum RecoveryProviderIdentity {
    public static let qualifiedSHA256: String? = "51db4d97b81016524c816eaf25c889659d9b5fe1dcc11a533f72f95cc4ac5bdc"
}

struct RecoveryProvider: Sendable {
    let path: String
    let sha256: String?
    let protected: Bool
    static let legacyPhotoRec = RecoveryProvider(path: RecoveryLimits.providerPath, sha256: RecoveryProviderIdentity.qualifiedSHA256, protected: true)

    func validate() throws {
        guard let sha256, sha256.count == 64 else { throw RecoveryFailure.providerUnavailable }
        let directory = try RecoveryFS.directory(URL(fileURLWithPath: path).deletingLastPathComponent()); defer { close(directory) }
        if protected {
            var location = URL(fileURLWithPath: path).deletingLastPathComponent()
            while location.path != "/" {
                let fd = try RecoveryFS.directory(location); defer { close(fd) }
                try trustedMetadata(fd)
                location.deleteLastPathComponent()
            }
        }
        let fd = openat(directory, URL(fileURLWithPath: path).lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RecoveryFailure.providerUnavailable }; defer { close(fd) }
        let metadata = try RecoveryFS.info(fd)
        guard metadata.st_mode & S_IFMT == S_IFREG, metadata.st_mode & 0o6000 == 0,
              metadata.st_size > 0, metadata.st_size <= 64 * 1024 * 1024 else { throw RecoveryFailure.providerUnavailable }
        if protected { try trustedMetadata(fd) }
        var hash = SHA256(), buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw RecoveryFailure.providerUnavailable }
            if count == 0 { break }
            buffer.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                }
            }
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == sha256 else { throw RecoveryFailure.providerUnavailable }
        if protected {
            var code: SecStaticCode?, requirement: SecRequirement?
            let text = "certificate leaf = H\"7294EFC385DC50FEABBD01A0253D99339B167F76\""
            guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
                  SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
                  let code, let requirement, SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else {
                throw RecoveryFailure.providerUnavailable
            }
        }
    }
    private func trustedMetadata(_ fd: Int32) throws {
        let metadata = try RecoveryFS.info(fd)
        guard metadata.st_uid == 0, metadata.st_mode & 0o022 == 0 else { throw RecoveryFailure.providerUnavailable }
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            if errno == ENOENT { return }; throw RecoveryFailure.providerUnavailable
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        guard acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1, entry == nil else { throw RecoveryFailure.providerUnavailable }
    }
}

/// Parses the historical worker's evidence format, independently of native receipts.
struct RecoveryWorkerReport: Equatable {
    let complete: Bool
    let candidates: Int
    let writeAttempts: UInt64
    let reads: UInt64
    static func parse(_ line: String) -> Self? {
        let fields = line.split(separator: " ")
        guard fields.count == 5, fields[0] == "TERNDRIVE_RECOVERY_RESULT_V1",
              let complete = number(fields[1], key: "completed"), complete <= 1,
              let candidates = number(fields[2], key: "candidates"), candidates <= RecoveryLimits.maximumCandidateFiles,
              let writes = number(fields[3], key: "source_write_attempts"), let reads = number(fields[4], key: "reads") else { return nil }
        return Self(complete: complete == 1, candidates: Int(candidates), writeAttempts: writes, reads: reads)
    }
    static func number(_ field: Substring, key: String) -> UInt64? {
        let parts = field.split(separator: "=", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == key, !parts[1].isEmpty, parts[1].utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return UInt64(parts[1])
    }
}
