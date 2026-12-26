import DiskDomain
import Foundation
import OperationContracts

/// Compiled provider identities are independent of client assertions and mutable installation manifests.
/// A missing or changed provider removes only that capability; journal recovery remains available.
enum ReviewedExistingMountProviders {
    static func configurations() async -> [ExistingMountProviderConfiguration] {
        guard ReviewedLocalProvider.currentHostIsQualified() else { return [] }
        let validator = FreshNTFSMountWorker()
        var available: [ExistingMountProviderConfiguration] = []
        for candidate in candidates {
            do {
                try await validator.validateExistingInstallation(candidate)
                available.append(candidate)
            } catch {
                // Read-only status and resource recovery must survive a provider/OS replacement.
                continue
            }
        }
        return available
    }

    private static let bridgeDependencies: [ExistingMountArtifact] = [
        ExistingMountArtifact(
            path: "/Library/Filesystems/macfuse.fs/Contents/Frameworks/MFMount.framework/Versions/A/MFMount",
            sha256: "e63b1a477d2ae0df65aec1d09707108476d9e4adbe2004f9f6aba9cd1c276fa6"
        ),
        ExistingMountArtifact(
            path: "/Library/Filesystems/macfuse.fs/Contents/Frameworks/MFMount.framework/Versions/A/Frameworks/libswiftCompatibilitySpan.dylib",
            sha256: "25a7269c3e5ce5e7094ff3169acfb6eaf1770be882e50fd442cf38a2e825776b"
        ),
        ExistingMountArtifact(
            path: "/Library/Filesystems/macfuse.fs/Contents/Resources/mount_macfuse",
            sha256: "36231a75f70f76faefbe5582e19972d724a238e0b5ad74827c353d7a79631088",
            setuid: true
        )
    ]

    private static let ntfsDependencies: [ExistingMountArtifact] = [
        ExistingMountArtifact(
            path: "/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/bin/ntfs-3g",
            sha256: "28ee4da47b6b8a55fa7b88068fa891faf05f1a8cabbb43d76856fa4b13641800"
        ),
        ExistingMountArtifact(
            path: "/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/lib/libfuse.2.dylib",
            sha256: "e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655"
        ),
        ExistingMountArtifact(
            path: "/Library/Application Support/TernDrive/TernDrive.app/Contents/Resources/NTFS.icns",
            sha256: "104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd",
            kind: .volumeIcon
        )
    ] + bridgeDependencies

    // Filled only from the complete reviewed, signed and descriptor-qualified local payload.
    // No build directory or client-provided manifest is a privileged executable trust anchor.
    static let candidates: [ExistingMountProviderConfiguration] = [
        ExistingMountProviderConfiguration(
            backend: .ntfsReadOnly,
            build: ProviderBuildIdentity(
                identifier: "ntfs-3g-existing",
                version: "2026.9.18-existing1-ro",
                digest: "28ee4da47b6b8a55fa7b88068fa891faf05f1a8cabbb43d76856fa4b13641800"
            ),
            launcher: ExistingMountArtifact(
                path: "/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/libexec/ntfs-existing-launcher",
            sha256: "c473c66392f18c750b328e0bc20280c723608a87df0f2bd4a558838a4ef92c51"
            ),
            dependencies: ntfsDependencies,
            qualified: true,
            requiresIndependentReadOnlyDescriptor: false
        ),
        ExistingMountProviderConfiguration(
            backend: .ntfsReadWrite,
            build: ProviderBuildIdentity(
                identifier: "ntfs-3g-existing",
                version: "2026.9.18-existing1",
                digest: "28ee4da47b6b8a55fa7b88068fa891faf05f1a8cabbb43d76856fa4b13641800"
            ),
            launcher: ExistingMountArtifact(
                path: "/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/libexec/ntfs-existing-launcher",
                sha256: "c473c66392f18c750b328e0bc20280c723608a87df0f2bd4a558838a4ef92c51"
            ),
            dependencies: ntfsDependencies,
            qualified: true,
            requiresIndependentReadOnlyDescriptor: false
        ),
        ExistingMountProviderConfiguration(
            backend: .extReadOnly,
            build: ProviderBuildIdentity(
                identifier: "e2fsprogs-ext-ro",
                version: "1.47.4-local1",
                digest: "738bb26b76696a925dea1b1806ff3eb152f69d4f9cd705e9b3b93e2a70a3db7c"
            ),
            launcher: ExistingMountArtifact(
                path: "/Library/Application Support/TernDrive/Providers/linux-ro-local1/libexec/linux-worker-launcher",
                sha256: "081388b2b70b497d5dc50a1858204071a15b728aff14ef221f0f428dec8f6a6a"
            ),
            dependencies: [
                ExistingMountArtifact(
                    path: "/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/bin/terndrive-ext-ro",
                    sha256: "738bb26b76696a925dea1b1806ff3eb152f69d4f9cd705e9b3b93e2a70a3db7c"
                ),
                ExistingMountArtifact(
                    path: "/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/lib/libfuse.2.dylib",
                    sha256: "e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655"
                ),
                ExistingMountArtifact(
                    path: "/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/resources/EXT2.icns",
                    sha256: "6fac6211ef565403a6a08c38c5a024424e28bc5ef6219b19bc78d82de655bf62",
                    kind: .volumeIcon
                ),
                ExistingMountArtifact(
                    path: "/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/resources/EXT3.icns",
                    sha256: "477587a3368f3d6b1b632d1847caca7a08091eb87618a5c6c9b3241c232f1830",
                    kind: .volumeIcon
                ),
                ExistingMountArtifact(
                    path: "/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/resources/EXT4.icns",
                    sha256: "29185382d43a0a517b3818bab58e802bd0a47dacb54a13e0e054dfb84c972891",
                    kind: .volumeIcon
                )
            ] + bridgeDependencies,
            qualified: true,
            requiresIndependentReadOnlyDescriptor: false
        ),
        ExistingMountProviderConfiguration(
            backend: .btrfsReadOnly,
            build: ProviderBuildIdentity(
                identifier: "btrfs-fuse-ro",
                version: "2026.9.27-local1",
                digest: "83e4d1e8f920d02033c847f28fddf6b41ffabf542c26bb803bac5ac1f1bff16d"
            ),
            launcher: ExistingMountArtifact(
                path: "/Library/Application Support/TernDrive/Providers/linux-ro-local1/libexec/linux-worker-launcher",
                sha256: "081388b2b70b497d5dc50a1858204071a15b728aff14ef221f0f428dec8f6a6a"
            ),
            dependencies: [
                ExistingMountArtifact(
                    path: "/Library/Application Support/TernDrive/Providers/linux-ro-local1/btrfs/bin/terndrive-btrfs-ro",
                    sha256: "83e4d1e8f920d02033c847f28fddf6b41ffabf542c26bb803bac5ac1f1bff16d"
                ),
                ExistingMountArtifact(
                    path: "/Library/Application Support/TernDrive/Providers/linux-ro-local1/btrfs/lib/libfuse3.4.dylib",
                    sha256: "7b3825d48db500917e3e0bf0f8f600b336482d8ca0e376887e63d32b0becd18a"
                ),
                ExistingMountArtifact(
                    path: "/Library/Application Support/TernDrive/Providers/linux-ro-local1/btrfs/resources/BTRFS.icns",
                    sha256: "073802bfce592240c6b4003db44f54ad5fe7431560427de425796c3cc03a5d52",
                    kind: .volumeIcon
                )
            ] + bridgeDependencies,
            qualified: true,
            requiresIndependentReadOnlyDescriptor: false
        ),
        ExistingMountProviderConfiguration(
            backend: .bitlockerReadOnly,
            build: ProviderBuildIdentity(
                identifier: "libbde-ntfs-ro",
                version: "20260916-local1",
                digest: "3550461aebcdbf5ec130d2a94dee88447726c3b0ff86416b9f17f4cfe6cacab5"
            ),
            launcher: ExistingMountArtifact(
                path: "/Library/Application Support/TernDrive/Providers/bitlocker-ro-local1/libexec/bitlocker-worker-launcher",
                sha256: "e1c686210c227eddd2d5959d476d365dbf6c905547881cd3c9fc9d57ef945f04"
            ),
            dependencies: [
                ExistingMountArtifact(
                    path: "/Library/Application Support/TernDrive/Providers/bitlocker-ro-local1/bin/terndrive-bitlocker-ro",
                    sha256: "3550461aebcdbf5ec130d2a94dee88447726c3b0ff86416b9f17f4cfe6cacab5"
                ),
                ExistingMountArtifact(
                    path: "/Library/Application Support/TernDrive/Providers/bitlocker-ro-local1/lib/libfuse.2.dylib",
                    sha256: "e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655"
                ),
                ExistingMountArtifact(
                    path: "/Library/Application Support/TernDrive/Providers/bitlocker-ro-local1/resources/NTFS.icns",
                    sha256: "104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd",
                    kind: .volumeIcon
                )
            ] + bridgeDependencies,
            qualified: true,
            requiresIndependentReadOnlyDescriptor: false
        )
    ]
}
