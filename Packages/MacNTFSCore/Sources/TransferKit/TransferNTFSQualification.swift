import CryptoKit
import Darwin
import DiskDomain
import Foundation

/// The qualified publication mechanism belongs to these exact bytes and host, not the FUSE type name.
enum TransferNTFSQualification {
    static let providerIdentifier = "ntfs-3g-fresh-gpt"
    static let providerVersion = "2026.9.18-local8-helper-gpt"
    static let manifestDigest = "58dc74c18fd98a7f42126dc6726cb6b9d74459a4fdf0d367e52248d12770facb"
    static let gptDigest = "0c9c46e2c8239169421eb90ab1b1dfd28b0e4387c62e8b0dfb27da1835e4491c"

    static func validate(providerBuild: ProviderBuildIdentity) throws {
        #if !arch(arm64)
        throw TransferFailure.unqualifiedFilesystem("NTFS provider architecture")
        #endif
        var build = [CChar](repeating: 0, count: 128)
        var size = build.count
        guard sysctlbyname("kern.osversion", &build, &size, nil, 0) == 0,
              String(decoding: build.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self) == "26B5101f",
              providerBuild.identifier == providerIdentifier, providerBuild.version == providerVersion else {
            throw TransferFailure.unqualifiedFilesystem("NTFS host or provider build")
        }
        let provider = "/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local8"
        let bridge = "/Library/Filesystems/macfuse.fs/Contents"
        let artifacts = [
            ("/Library/Application Support/TernDrive/TernDrive.app/Contents/Resources/NTFS.icns", "104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd"),
            (provider + "/bin/ntfs-3g", "11ac46330fb9a38613bf422f6493780c52696ffeb622146ed40467b0d25cc8bc"),
            (provider + "/lib/libfuse.2.dylib", "e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655"),
            (provider + "/libexec/ntfs-worker-launcher", "0291f044e15e42a7d9b3415c81aeb088f34e2080f02a7dde46531ecf873c08cb"),
            (bridge + "/version.plist", "9b5244c7651473de39357400d52c1b73a4cff35f4937491f91b4b5dce3392617"),
            (bridge + "/Frameworks/MFMount.framework/Versions/A/MFMount", "e63b1a477d2ae0df65aec1d09707108476d9e4adbe2004f9f6aba9cd1c276fa6"),
            (bridge + "/Frameworks/MFMount.framework/Versions/A/Frameworks/libswiftCompatibilitySpan.dylib", "25a7269c3e5ce5e7094ff3169acfb6eaf1770be882e50fd442cf38a2e825776b"),
            (bridge + "/Resources/mount_macfuse", "36231a75f70f76faefbe5582e19972d724a238e0b5ad74827c353d7a79631088"),
        ]
        for (path, expected) in artifacts {
            guard try protectedSHA256(path) == expected else {
                throw TransferFailure.unqualifiedFilesystem("NTFS provider artifact")
            }
        }
        let helper = try protectedSHA256("/Library/Application Support/TernDrive/TernDrive.app/Contents/Library/HelperTools/MacNTFSHelper")
        guard providerBuild.digest == planProviderDigest(helperSHA256: helper) else {
            throw TransferFailure.unqualifiedFilesystem("NTFS helper plan identity")
        }
    }

    static func planProviderDigest(helperSHA256: String) -> String {
        SHA256.hash(data: Data("fresh-gpt-ntfs-v2\n\(manifestDigest)\n\(helperSHA256)\n\(gptDigest)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func protectedSHA256(_ path: String) throws -> String {
        let components = path.split(separator: "/")
        var parent = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw TransferFailure.unqualifiedFilesystem("protected provider path") }
        defer { close(parent) }
        try validateProtection(parent)
        for component in components.dropLast() {
            let next = openat(parent, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw TransferFailure.unqualifiedFilesystem("protected provider path") }
            close(parent)
            parent = next
            try validateProtection(parent)
        }
        guard let name = components.last else { throw TransferFailure.invalidPath }
        let file = openat(parent, String(name), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw TransferFailure.unqualifiedFilesystem("protected provider artifact") }
        defer { close(file) }
        try validateProtection(file)
        let before = try TransferFS.info(file)
        guard FileIdentity(before).kind == S_IFREG, before.st_uid == 0, before.st_mode & 0o022 == 0,
              before.st_size > 0, before.st_size <= 128 * 1_024 * 1_024 else {
            throw TransferFailure.unqualifiedFilesystem("protected provider artifact")
        }
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(file, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw TransferFS.failure("read provider artifact") }
            if count == 0 { break }
            buffer.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                }
            }
        }
        guard TransferFS.sameContentObservation(before, try TransferFS.info(file)),
              let entry = try TransferFS.entry(parent, String(name)), TransferFS.sameContentObservation(before, entry) else {
            throw TransferFailure.unqualifiedFilesystem("changed provider artifact")
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func validateProtection(_ descriptor: Int32) throws {
        let metadata = try TransferFS.info(descriptor)
        guard metadata.st_uid == 0, metadata.st_mode & 0o022 == 0 else {
            throw TransferFailure.unqualifiedFilesystem("writable provider path")
        }
        // Match LocalTrust's protected-layout rule, including mode-invisible named-user grants.
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else {
            if errno == ENOENT { return }
            throw TransferFailure.unqualifiedFilesystem("unreadable provider ACL")
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        guard acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1, entry == nil else {
            throw TransferFailure.unqualifiedFilesystem("provider ACL")
        }
    }
}
