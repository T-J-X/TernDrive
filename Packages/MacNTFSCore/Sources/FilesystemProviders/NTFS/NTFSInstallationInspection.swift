import Foundation

/// Advisory filesystem observations; existing paths are never treated as trusted execution roots.
public struct NTFSInstallationInspection: Sendable, Equatable {
    public let engineCandidatePaths: [String]
    public let bridgeCandidatePaths: [String]
    public let competingProviderPaths: [String]

    /// Inspection alone supplies no qualified stack or approved backend.
    public var providerState: NTFSProviderState {
        NTFSProviderState(
            engine: engineCandidatePaths.isEmpty ? .missing : .untrusted,
            bridge: bridgeCandidatePaths.isEmpty ? .missing : .untrusted,
            approval: .unknown, stack: nil, qualification: nil,
            competingMount: !competingProviderPaths.isEmpty
        )
    }
}

/// Reads known installation locations on a dedicated I/O queue, never executing discovered tools.
public enum NTFSInstallationInspector {
    private static let queue = DispatchQueue(label: "MacNTFS.NTFSInstallationInspection", qos: .utility)

    /// Returns installed-path hints; helper validation must establish provenance and protection.
    public static func inspect() async -> NTFSInstallationInspection {
        await withCheckedContinuation { continuation in
            queue.async {
                let manager = FileManager.default
                func existing(_ paths: [String]) -> [String] {
                    paths.filter { manager.fileExists(atPath: $0) }
                }
                continuation.resume(returning: NTFSInstallationInspection(
                    engineCandidatePaths: existing([
                        "/Library/Filesystems/ntfs-3g.fs",
                        "/opt/homebrew/bin/ntfs-3g", "/opt/homebrew/sbin/ntfs-3g",
                        "/usr/local/bin/ntfs-3g", "/usr/local/sbin/ntfs-3g"
                    ]),
                    bridgeCandidatePaths: existing([
                        "/Library/Filesystems/macfuse.fs", "/Library/Filesystems/osxfuse.fs"
                    ]),
                    competingProviderPaths: existing([
                        "/Library/Filesystems/ufsd_NTFS.fs", "/Library/Filesystems/tuxera_ntfs.fs"
                    ])
                ))
            }
        }
    }
}
