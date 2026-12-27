import Foundation

/// Advisory filesystem observations; existing paths are never treated as trusted execution roots.
public struct NTFSInstallationInspection: Sendable, Equatable {
    public let engineCandidatePaths: [String]
    public let bridgeCandidatePaths: [String]
    public let competingProviderPaths: [String]

    public var hasTernDriveEngineCandidate: Bool {
        engineCandidatePaths.contains { NTFSInstallationInspector.ternDriveEngines.contains($0) }
    }

    public var hasMacFUSECandidate: Bool {
        bridgeCandidatePaths.contains(NTFSInstallationInspector.macFUSE)
    }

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
    // Keep the two hints aligned with the fresh and existing provider profiles.
    // These strings must never become helper inputs or execution paths.
    fileprivate static let ternDriveEngines = [
        "/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local8/bin/ntfs-3g",
        "/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/bin/ntfs-3g"
    ]
    fileprivate static let macFUSE = "/Library/Filesystems/macfuse.fs"

    static func inspect(exists: (String) -> Bool) -> NTFSInstallationInspection {
        NTFSInstallationInspection(
            engineCandidatePaths: (ternDriveEngines + [
                "/Library/Filesystems/ntfs-3g.fs",
                "/opt/homebrew/bin/ntfs-3g", "/opt/homebrew/sbin/ntfs-3g",
                "/usr/local/bin/ntfs-3g", "/usr/local/sbin/ntfs-3g"
            ]).filter(exists),
            bridgeCandidatePaths: [macFUSE, "/Library/Filesystems/osxfuse.fs"].filter(exists),
            competingProviderPaths: [
                "/Library/Filesystems/ufsd_NTFS.fs", "/Library/Filesystems/tuxera_ntfs.fs"
            ].filter(exists)
        )
    }

    #if os(macOS)
    private static let queue = DispatchQueue(label: "MacNTFS.NTFSInstallationInspection", qos: .utility)

    /// Returns installed-path hints; helper validation must establish provenance and protection.
    public static func inspect() async -> NTFSInstallationInspection {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: inspect { FileManager.default.fileExists(atPath: $0) })
            }
        }
    }
    #endif
}
