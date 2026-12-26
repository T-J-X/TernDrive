import DiskDomain
import Foundation
import OperationContracts

/// Closed launcher entrypoints. Configuration is built by the helper, never decoded from IPC.
public enum ExistingMountBackend: Sendable {
    case ntfsReadOnly, ntfsReadWrite, extReadOnly, btrfsReadOnly, bitlockerReadOnly

    public var access: MountAccessMode { self == .ntfsReadWrite ? .readWrite : .readOnly }
    public func supports(_ filesystem: FilesystemKind) -> Bool {
        switch self {
        case .ntfsReadOnly, .ntfsReadWrite: filesystem == .ntfs
        case .extReadOnly: [.ext2, .ext3, .ext4].contains(filesystem)
        case .btrfsReadOnly: filesystem == .btrfs
        case .bitlockerReadOnly: filesystem == .bitlocker
        }
    }
    var command: String {
        switch self {
        case .ntfsReadOnly: "mount-existing-readonly"
        case .ntfsReadWrite: "mount-existing-kernel"
        case .extReadOnly, .btrfsReadOnly, .bitlockerReadOnly: "mount-readonly"
        }
    }
    var usesLabel: Bool { self == .ntfsReadOnly || self == .ntfsReadWrite }
}

/// An exact protected runtime dependency, including the separately installed macFUSE support stack.
public struct ExistingMountArtifact: Sendable {
    public enum Kind: Sendable { case executable(setuid: Bool), volumeIcon }
    public let path: String
    public let sha256: String
    public let kind: Kind
    public init(path: String, sha256: String, setuid: Bool = false) {
        self.path = path; self.sha256 = sha256; self.kind = .executable(setuid: setuid)
    }
    public init(path: String, sha256: String, kind: Kind) {
        self.path = path; self.sha256 = sha256; self.kind = kind
    }
}

/// Root-owned reviewed build configuration; qualification must cover the exact host and descriptor mode.
public struct ExistingMountProviderConfiguration: Sendable {
    public let backend: ExistingMountBackend
    public let build: ProviderBuildIdentity
    public let launcher: ExistingMountArtifact
    public let dependencies: [ExistingMountArtifact]
    public let qualified: Bool
    public let requiresIndependentReadOnlyDescriptor: Bool

    public var capabilities: [ExistingMountCapability] {
        guard qualified else { return [] }
        return FilesystemKind.allCases.filter(backend.supports).map {
            ExistingMountCapability(filesystem: $0, access: backend.access, providerBuild: build)
        }
    }

    public init(backend: ExistingMountBackend, build: ProviderBuildIdentity, launcher: ExistingMountArtifact,
                dependencies: [ExistingMountArtifact], qualified: Bool = false,
                requiresIndependentReadOnlyDescriptor: Bool = true) {
        self.backend = backend; self.build = build; self.launcher = launcher; self.dependencies = dependencies
        self.qualified = qualified
        self.requiresIndependentReadOnlyDescriptor = requiresIndependentReadOnlyDescriptor
    }
}
