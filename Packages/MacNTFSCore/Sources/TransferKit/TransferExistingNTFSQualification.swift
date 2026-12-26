import Darwin
import DiskDomain
import Foundation

/// Existing-volume writing and copying are separate qualifications from freshly formatted NTFS.
/// Only a reviewed, compiled profile may enable this path; no IPC or manifest supplies trust pins.
enum TransferExistingNTFSQualification {
    enum ArtifactRole: String, Sendable, CaseIterable {
        case worker, launcher, fuseLibrary, manifest, volumeIcon, bridgeVersion
        case mountFramework, compatibilityLibrary, mountTool
    }

    struct Artifact: Sendable {
        let role: ArtifactRole
        let path: String
        let sha256: String
    }

    struct Profile: Sendable {
        let hostBuild: String
        let providerBuild: ProviderBuildIdentity
        let artifacts: [Artifact]

        var isComplete: Bool {
            func digest(_ value: String) -> Bool {
                value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            }
            return !hostBuild.isEmpty && !providerBuild.identifier.isEmpty && !providerBuild.version.isEmpty
                && digest(providerBuild.digest) && artifacts.count == ArtifactRole.allCases.count
                && Set(artifacts.map(\.role)) == Set(ArtifactRole.allCases)
                && Set(artifacts.map(\.path)).count == artifacts.count
                && artifacts.allSatisfy { artifact in
                    let components = artifact.path.split(separator: "/", omittingEmptySubsequences: true)
                    return artifact.path.hasPrefix("/Library/") && !components.contains(".") && !components.contains("..")
                        && !artifact.path.contains("\0") && digest(artifact.sha256)
                }
        }
    }

    // Reviewed, signed existing-volume worker, launcher, manifest and bridge closure
    // qualified against the TransferKit publication/verification/cancellation matrix on this host.
    // The fresh-volume pins intentionally remain in TransferNTFSQualification.
    static let qualifiedProfile: Profile? = Profile(
        hostBuild: "26B5101f",
        providerBuild: ProviderBuildIdentity(
            identifier: "ntfs-3g-existing",
            version: "2026.9.18-existing1",
            digest: "28ee4da47b6b8a55fa7b88068fa891faf05f1a8cabbb43d76856fa4b13641800"
        ),
        artifacts: [
            Artifact(
                role: .worker,
                path: "/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/bin/ntfs-3g",
                sha256: "28ee4da47b6b8a55fa7b88068fa891faf05f1a8cabbb43d76856fa4b13641800"
            ),
            Artifact(
                role: .launcher,
                path: "/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/libexec/ntfs-existing-launcher",
                sha256: "c473c66392f18c750b328e0bc20280c723608a87df0f2bd4a558838a4ef92c51"
            ),
            Artifact(
                role: .fuseLibrary,
                path: "/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/lib/libfuse.2.dylib",
                sha256: "e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655"
            ),
            Artifact(
                role: .manifest,
                path: "/Library/Application Support/TernDrive/Providers/existing-local1-manifest.json",
                sha256: "aa0a6e55219522116484a4ac631291bbbb6f6591dfc9789173a3e2fb31d4397c"
            ),
            Artifact(
                role: .volumeIcon,
                path: "/Library/Application Support/TernDrive/TernDrive.app/Contents/Resources/NTFS.icns",
                sha256: "104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd"
            ),
            Artifact(
                role: .bridgeVersion,
                path: "/Library/Filesystems/macfuse.fs/Contents/version.plist",
                sha256: "9b5244c7651473de39357400d52c1b73a4cff35f4937491f91b4b5dce3392617"
            ),
            Artifact(
                role: .mountFramework,
                path: "/Library/Filesystems/macfuse.fs/Contents/Frameworks/MFMount.framework/Versions/A/MFMount",
                sha256: "e63b1a477d2ae0df65aec1d09707108476d9e4adbe2004f9f6aba9cd1c276fa6"
            ),
            Artifact(
                role: .compatibilityLibrary,
                path: "/Library/Filesystems/macfuse.fs/Contents/Frameworks/MFMount.framework/Versions/A/Frameworks/libswiftCompatibilitySpan.dylib",
                sha256: "25a7269c3e5ce5e7094ff3169acfb6eaf1770be882e50fd442cf38a2e825776b"
            ),
            Artifact(
                role: .mountTool,
                path: "/Library/Filesystems/macfuse.fs/Contents/Resources/mount_macfuse",
                sha256: "36231a75f70f76faefbe5582e19972d724a238e0b5ad74827c353d7a79631088"
            )
        ]
    )

    static func supports(providerBuild: ProviderBuildIdentity) -> Bool {
        guard let profile = qualifiedProfile, profile.isComplete else { return false }
        return profile.providerBuild == providerBuild
    }

    static func validate(providerBuild: ProviderBuildIdentity) throws {
        #if !arch(arm64)
        throw TransferFailure.unqualifiedFilesystem("existing NTFS provider architecture")
        #endif
        guard let profile = qualifiedProfile, profile.isComplete, profile.providerBuild == providerBuild else {
            throw TransferFailure.unqualifiedFilesystem("existing NTFS copy qualification")
        }
        var build = [CChar](repeating: 0, count: 128)
        var size = build.count
        guard sysctlbyname("kern.osversion", &build, &size, nil, 0) == 0,
              String(decoding: build.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self) == profile.hostBuild else {
            throw TransferFailure.unqualifiedFilesystem("existing NTFS host build")
        }
        for artifact in profile.artifacts {
            guard try TransferNTFSQualification.protectedSHA256(artifact.path) == artifact.sha256 else {
                throw TransferFailure.unqualifiedFilesystem("existing NTFS protected \(artifact.role.rawValue)")
            }
        }
    }
}
