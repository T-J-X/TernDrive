import CryptoKit
import Darwin
import DiskDomain
import Foundation
import OperationContracts

/// Server-owned artifact hashes plus the protected helper's actual compiled policy identity.
actor ReviewedLocalProvider {
    static let shared = ReviewedLocalProvider()
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.provider-fingerprint", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Called only after ProtectedInstallation validates the entire installed signed app/helper.
    func configuration() throws -> FreshNTFSConfiguration {
        let path = "/Library/Application Support/TernDrive/TernDrive.app/Contents/Library/HelperTools/MacNTFSHelper"
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw HelperFailure.providerUnqualified }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o022 == 0, info.st_size > 0, info.st_size < 128 * 1024 * 1024 else {
            throw HelperFailure.providerUnqualified
        }
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; throw HelperFailure.providerUnqualified }
            buffer.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                }
            }
        }
        let helperDigest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let manifest = "58dc74c18fd98a7f42126dc6726cb6b9d74459a4fdf0d367e52248d12770facb"
        let gpt = "0c9c46e2c8239169421eb90ab1b1dfd28b0e4387c62e8b0dfb27da1835e4491c"
        let combined = SHA256.hash(data: Data("fresh-gpt-ntfs-v2\n\(manifest)\n\(helperDigest)\n\(gpt)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        return FreshNTFSConfiguration(
            providerBuild: .init(identifier: "ntfs-3g-fresh-gpt", version: "2026.9.18-local8-helper-gpt", digest: combined),
            gptSHA256: gpt,
            mkntfsSHA256: "cc0c9430be4116a62d460bbc7bbc21f85089cfe3534b7a1b5decda947858cb93",
            ntfsinfoSHA256: "5a4475866fcd9c6d3f6893271aff69e6595934069c12e2e80362f887c092d847",
            hostIsQualified: Self.currentHostIsQualified())
    }

    /// An OS update must not prevent journal/status/cleanup service startup.
    /// Only new mutating admissions depend on this positive exact-host result.
    static func currentHostIsQualified() -> Bool {
        func value(_ name: String) -> String? {
            var bytes = [UInt8](repeating: 0, count: 128)
            var size = bytes.count
            guard sysctlbyname(name, &bytes, &size, nil, 0) == 0,
                  size > 0, size <= bytes.count, bytes[size - 1] == 0 else { return nil }
            return String(bytes: bytes.prefix(size - 1), encoding: .utf8)
        }
        return value("kern.osversion") == "26B5101f" && value("hw.machine") == "arm64"
    }
}
