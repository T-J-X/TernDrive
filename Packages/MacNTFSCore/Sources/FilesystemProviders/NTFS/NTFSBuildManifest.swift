import DiskDomain

/// Source provenance is separate from the identity and protection of built artifacts.
public struct NTFSSourcePin: Codable, Equatable, Sendable {
    public let version: String
    public let revision: String
    public let archiveURL: String
    public let archiveSHA256: String
    public let license: String

    public init(version: String, revision: String, archiveURL: String,
                archiveSHA256: String, license: String) {
        self.version = version
        self.revision = revision
        self.archiveURL = archiveURL
        self.archiveSHA256 = archiveSHA256
        self.license = license
    }

    /// Existing integration candidate inspected locally; not a production approval.
    public static let inspectedFormulaCandidate = NTFSSourcePin(
        version: "2026.7.7",
        revision: "d327833ec1d5eb1358b6f2c37139f10a3460944d",
        archiveURL: "https://tuxera.com/opensource/ntfs-3g_ntfsprogs-2026.7.7.tgz",
        archiveSHA256: "d67b769025d32860549d35c2147e45024d172f81c540d750390ce3602c059dab",
        license: "GPL-2.0-or-later; bundled fuse-lite LGPL-2.0-or-later"
    )

    /// Current upstream source built locally against official macFUSE; mounting remains unqualified.
    public static let externalFUSECandidate = NTFSSourcePin(
        version: "2026.9.18",
        revision: "a784bbad0f3af595146427f27ed85ce0ea7e4257",
        archiveURL: "https://tuxera.com/opensource/ntfs-3g_ntfsprogs-2026.9.18.tgz",
        archiveSHA256: "bcf3cf301a79e42d330128ffb52d4cf615bd1d30c10a92d9d8d14f2bb4fcd9bf",
        license: "GPL-2.0-or-later; macFUSE has separate terms"
    )
}

/// Pinned installed artifact metadata. Protection and dependency closure require live validation.
public struct NTFSArtifactManifest: Codable, Equatable, Sendable {
    public let relativePath: String
    public let sha256: String
    public let codeSigningRequirement: String?
    public let dependencyPaths: [String]

    public init(relativePath: String, sha256: String, codeSigningRequirement: String?,
                dependencyPaths: [String]) {
        self.relativePath = relativePath
        self.sha256 = sha256
        self.codeSigningRequirement = codeSigningRequirement
        self.dependencyPaths = dependencyPaths
    }
}

/// A local installation recipe; client-supplied copies never confer execution trust.
public struct NTFSBuildManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let source: NTFSSourcePin
    public let build: ProviderBuildIdentity
    public let architecture: String
    public let configureArguments: [String]
    public let artifacts: [NTFSArtifactManifest]

    public init(source: NTFSSourcePin, build: ProviderBuildIdentity, architecture: String,
                configureArguments: [String], artifacts: [NTFSArtifactManifest]) {
        self.schemaVersion = 1
        self.source = source
        self.build = build
        self.architecture = architecture
        self.configureArguments = configureArguments
        self.artifacts = artifacts
    }

    /// Structural validation only; it does not check hashes, signatures, ownership, or symlinks.
    public var isStructurallyValid: Bool {
        guard schemaVersion == 1, !artifacts.isEmpty, artifacts.count <= 64,
              source.archiveSHA256.isSHA256, build.digest.isSHA256,
              !source.version.isEmpty, !source.revision.isEmpty,
              architecture == "arm64",
              Set(artifacts.map(\.relativePath)).count == artifacts.count else { return false }
        let paths = Set(artifacts.map(\.relativePath))
        return artifacts.allSatisfy { artifact in
            artifact.relativePath.isRelativeArtifactPath && artifact.sha256.isSHA256 &&
            artifact.dependencyPaths.count <= 64 &&
            artifact.dependencyPaths.allSatisfy { dependency in
                // System library identities are resolved by the protected validator;
                // all non-system libraries must be explicitly pinned in this manifest.
                paths.contains(dependency) || Self.isSystemLibrary(dependency)
            }
        }
    }

    private static func isSystemLibrary(_ path: String) -> Bool {
        let prefixes = ["/usr/lib/", "/System/Library/Frameworks/"]
        return prefixes.contains(where: path.hasPrefix) &&
            !path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).contains { String($0) == ".." } &&
            !path.contains("\0")
    }
}

extension String {
    var isSHA256: Bool {
        utf8.count == 64 && utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    fileprivate var isRelativeArtifactPath: Bool {
        !isEmpty && utf8.count <= 512 && utf8.first != 47 &&
        !unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) &&
        unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).map(String.init).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }
}
