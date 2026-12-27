import DiskDomain
import Foundation

/// A preserved-content mount request; paths, commands and filesystem options are helper-owned.
public struct ExistingVolumeMountIntent: Codable, Sendable, Equatable {
    public let target: DiskIdentity
    public let filesystem: FilesystemKind
    public let access: MountAccessMode

    public init(target: DiskIdentity, filesystem: FilesystemKind, access: MountAccessMode) {
        self.target = target; self.filesystem = filesystem; self.access = access
    }

    /// This vocabulary does not establish qualification for any provider or volume.
    public var hasSupportedShape: Bool {
        switch filesystem {
        case .ntfs: true
        case .ext2, .ext3, .ext4, .btrfs: access == .readOnly
        default: false
        }
    }
}

/// Automatic admission requires the helper's separately persisted, authorized user policy.
/// Interactive bearer forms are transient and must never enter a journal or request fingerprint.
public enum ExistingMountAuthorization: Codable, Sendable {
    case interactive(Data)
    case automatic
}

/// The effective helper policy, bound to the exact protected provider builds at opt-in time.
public struct AutomaticMountPolicyStatus: Codable, Sendable {
    public let enabled: Bool
    public let providerBuilds: [ProviderBuildIdentity]
    public let capabilities: [ExistingMountCapability]
    public init(enabled: Bool, providerBuilds: [ProviderBuildIdentity], capabilities: [ExistingMountCapability] = []) {
        self.enabled = enabled; self.providerBuilds = providerBuilds; self.capabilities = capabilities
    }
}

/// Qualified helper build capability, still subject to current target/health admission at actual use.
public struct ExistingMountCapability: Codable, Sendable, Hashable {
    public let filesystem: FilesystemKind
    public let access: MountAccessMode
    public let providerBuild: ProviderBuildIdentity
    public init(filesystem: FilesystemKind, access: MountAccessMode, providerBuild: ProviderBuildIdentity) {
        self.filesystem = filesystem; self.access = access; self.providerBuild = providerBuild
    }
}

/// An unknown lookup never authorizes replay of the original request.
public enum ExistingMountLookup: Codable, Sendable {
    case journaled(ExistingVolumeMountStatus)
    case unknown
}

/// Existing-volume lifetime is separate from formatting and never authorizes formatting replay.
public enum ExistingVolumeMountPhase: String, Codable, Sendable {
    case accepted, preparing, mounting, mounted, unmounting, unmounted, ejecting, ejected
    case externallyRemoved, failedBeforeMount, outcomeUnknown

    public var hasReleasedResources: Bool {
        self == .unmounted || self == .ejected || self == .externallyRemoved || self == .failedBeforeMount
    }
}

/// Durable principal-owned mount status, suitable for reconnect without reissuing a mount.
public struct ExistingVolumeMountStatus: Codable, Equatable, Sendable {
    public let operationID: UUID
    public let requestID: UUID
    public let intent: ExistingVolumeMountIntent
    public let phase: ExistingVolumeMountPhase
    public let mutationMayHaveBegun: Bool
    public let sequence: UInt64
    public let mount: MountIdentity?
    public let failure: HelperFailure?
    public let providerBuild: ProviderBuildIdentity?

    public init(operationID: UUID, requestID: UUID, intent: ExistingVolumeMountIntent,
                phase: ExistingVolumeMountPhase, mutationMayHaveBegun: Bool, sequence: UInt64,
                mount: MountIdentity? = nil, failure: HelperFailure? = nil, providerBuild: ProviderBuildIdentity? = nil) {
        self.operationID = operationID; self.requestID = requestID; self.intent = intent
        self.phase = phase; self.mutationMayHaveBegun = mutationMayHaveBegun
        self.sequence = sequence; self.mount = mount; self.failure = failure; self.providerBuild = providerBuild
    }

    /// Initial lookup has no operation ID yet. A follow-up must also identify
    /// the same journal entry. Neither reply can substitute another request.
    public func matches(requestID: UUID, intent: ExistingVolumeMountIntent, operationID: UUID?) -> Bool {
        self.requestID == requestID && self.intent == intent &&
            (operationID == nil || self.operationID == operationID) &&
            (mount == nil || (mount?.disk == intent.target && mount?.accessMode == intent.access))
    }
}
