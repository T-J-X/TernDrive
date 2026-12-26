import DiskDomain
import Foundation

/// The deliberately selected macFUSE transport; selection alone does not establish support.
public enum NTFSBackend: String, Codable, CaseIterable, Sendable {
    case fskit
    case kernel
}

/// Operations with independent qualification; formatting does not establish writable mounting.
public enum NTFSOperation: String, Codable, CaseIterable, Sendable {
    case format
    case mountReadOnly
    case mountReadWrite
    case inspectHealth
}

/// Exact runtime identity against which local evidence was collected.
public struct NTFSHostIdentity: Codable, Equatable, Sendable {
    public let operatingSystemBuild: String
    public let architecture: String

    public init(operatingSystemBuild: String, architecture: String) {
        self.operatingSystemBuild = operatingSystemBuild
        self.architecture = architecture
    }
}

/// Immutable identities for an installed engine, bridge, and selected backend.
public struct NTFSStackIdentity: Codable, Equatable, Sendable {
    public let engine: ProviderBuildIdentity
    public let bridge: ProviderBuildIdentity?
    public let backend: NTFSBackend?
    public let host: NTFSHostIdentity
    public let configurationRevision: UInt32

    public init(engine: ProviderBuildIdentity, bridge: ProviderBuildIdentity?,
                backend: NTFSBackend?, host: NTFSHostIdentity,
                configurationRevision: UInt32 = NTFSCommandPolicy.configurationRevision) {
        self.engine = engine
        self.bridge = bridge
        self.backend = backend
        self.host = host
        self.configurationRevision = configurationRevision
    }
}

/// Evidence required before enabling ordinary writable use on the selected stack.
public enum NTFSQualificationCheck: String, Codable, CaseIterable, Sendable {
    case protectedInstallation
    case formatAndLayout
    case noMutationHealthProbe
    case readOnlyMount
    case finderReadWrite
    case dirtyAndHibernatedRefusal
    case noRecoveryBehavior
    case userOwnership
    case exclusiveDeviceOwnership
    case workerSurvivesGUIExit
    case crashAndDisconnectRecovery
    case cleanUnmountAndReconnect
    case windowsRoundTrip
}

/// A tested sector-size pair; separate sets would accidentally admit untested combinations.
public struct NTFSSectorProfile: Codable, Hashable, Sendable {
    public let logical: UInt32
    public let physical: UInt32

    public init(logical: UInt32, physical: UInt32) {
        self.logical = logical
        self.physical = physical
    }
}

/// Trusted local evidence, not an IPC request or a client-provided readiness assertion.
public struct NTFSQualification: Codable, Equatable, Sendable {
    public let stack: NTFSStackIdentity
    public let passedChecks: Set<NTFSQualificationCheck>
    public let sectorProfiles: Set<NTFSSectorProfile>
    public let minimumBytes: UInt64
    public let maximumBytes: UInt64
    public let evidenceReference: String

    public init(stack: NTFSStackIdentity, passedChecks: Set<NTFSQualificationCheck>,
                sectorProfiles: Set<NTFSSectorProfile>,
                minimumBytes: UInt64, maximumBytes: UInt64, evidenceReference: String) {
        self.stack = stack
        self.passedChecks = passedChecks
        self.sectorProfiles = sectorProfiles
        self.minimumBytes = minimumBytes
        self.maximumBytes = maximumBytes
        self.evidenceReference = evidenceReference
    }
}

/// Inspection facts supplied by the helper's protected-artifact validator.
public enum NTFSInstallationState: String, Codable, Sendable {
    case missing
    case untrusted
    case protectedAndValidated
}

/// System approval is independent of finding a bridge executable on disk.
public enum NTFSApprovalState: String, Codable, Sendable {
    case unknown
    case required
    case approved
}

/// Provider-owned observations; no live filesystem execution occurs in this value.
public struct NTFSProviderState: Sendable {
    public let engine: NTFSInstallationState
    public let bridge: NTFSInstallationState
    public let approval: NTFSApprovalState
    public let stack: NTFSStackIdentity?
    public let qualification: NTFSQualification?
    public let competingMount: Bool

    public init(engine: NTFSInstallationState, bridge: NTFSInstallationState,
                approval: NTFSApprovalState, stack: NTFSStackIdentity?,
                qualification: NTFSQualification?, competingMount: Bool = false) {
        self.engine = engine
        self.bridge = bridge
        self.approval = approval
        self.stack = stack
        self.qualification = qualification
        self.competingMount = competingMount
    }

    /// No installed or qualified third-party stack has been established.
    public static let unavailable = NTFSProviderState(
        engine: .missing, bridge: .missing, approval: .unknown,
        stack: nil, qualification: nil
    )
}

/// An explicit reason why an NTFS action cannot be offered.
public enum NTFSReadinessBlocker: Equatable, Sendable {
    case engineMissing
    case bridgeMissing
    case untrustedInstallation
    case approvalRequired
    case approvalUnknown
    case unqualifiedStack
    case changedStack
    case missingChecks(Set<NTFSQualificationCheck>)
    case unqualifiedGeometry
    case unsafeVolume(NTFSVolumeHealth)
    case conflictingMount
}

/// A per-operation result; the helper must still admit an exact current target and plan.
public enum NTFSReadiness: Equatable, Sendable {
    case available
    case unavailable(NTFSReadinessBlocker)
}

/// Fail-closed capability policy with no filesystem I/O or mutation authority.
public enum NTFSReadinessPolicy {
    private static func identifiesBuild(_ identity: ProviderBuildIdentity) -> Bool {
        !identity.identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !identity.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        identity.digest.isSHA256
    }

    public static func evaluate(
        _ operation: NTFSOperation, state: NTFSProviderState,
        geometry: DiskGeometry, health: NTFSVolumeHealth
    ) -> NTFSReadiness {
        guard state.engine != .missing else { return .unavailable(.engineMissing) }
        guard state.engine == .protectedAndValidated else { return .unavailable(.untrustedInstallation) }
        let mounts = operation == .mountReadOnly || operation == .mountReadWrite
        if mounts {
            guard state.bridge != .missing else { return .unavailable(.bridgeMissing) }
            guard state.bridge == .protectedAndValidated else { return .unavailable(.untrustedInstallation) }
            guard state.approval != .required else { return .unavailable(.approvalRequired) }
            guard state.approval == .approved else { return .unavailable(.approvalUnknown) }
            guard !state.competingMount else { return .unavailable(.conflictingMount) }
        }
        guard let stack = state.stack, let qualification = state.qualification,
              !qualification.evidenceReference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .unavailable(.unqualifiedStack) }
        // Two matching records can both predate the current fixed command policy.
        guard stack == qualification.stack,
              stack.configurationRevision == NTFSCommandPolicy.configurationRevision
        else { return .unavailable(.changedStack) }
        guard identifiesBuild(stack.engine),
              !stack.host.operatingSystemBuild.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !stack.host.architecture.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !mounts || (stack.bridge.map(identifiesBuild) == true && stack.backend != nil)
        else { return .unavailable(.unqualifiedStack) }
        let missing = requiredChecks(for: operation).subtracting(qualification.passedChecks)
        guard missing.isEmpty else { return .unavailable(.missingChecks(missing)) }
        guard GeometryPolicy.validate(geometry).isEmpty,
              let physicalSectorSize = geometry.physicalSectorSize,
              qualification.minimumBytes > 0,
              qualification.maximumBytes >= qualification.minimumBytes,
              geometry.sizeBytes >= qualification.minimumBytes,
              geometry.sizeBytes <= qualification.maximumBytes,
              qualification.sectorProfiles.contains(NTFSSectorProfile(
                logical: geometry.logicalSectorSize, physical: physicalSectorSize)) else {
            return .unavailable(.unqualifiedGeometry)
        }
        // Safe native read-only fallback is a separate provider. Neither mode
        // of this worker can rely on a single flag or unverified health state.
        if mounts && health != .cleanSupported {
            return .unavailable(.unsafeVolume(health))
        }
        return .available
    }

    /// Required evidence is intentionally narrower for format and health inspection.
    public static func requiredChecks(for operation: NTFSOperation) -> Set<NTFSQualificationCheck> {
        switch operation {
        case .format:
            [.protectedInstallation, .formatAndLayout, .exclusiveDeviceOwnership]
        case .inspectHealth:
            [.protectedInstallation, .noMutationHealthProbe]
        case .mountReadOnly:
            [.protectedInstallation, .readOnlyMount, .userOwnership,
             .exclusiveDeviceOwnership, .workerSurvivesGUIExit,
             .crashAndDisconnectRecovery, .cleanUnmountAndReconnect]
        case .mountReadWrite:
            [.protectedInstallation, .noMutationHealthProbe, .finderReadWrite,
             .dirtyAndHibernatedRefusal, .noRecoveryBehavior, .userOwnership,
             .exclusiveDeviceOwnership, .workerSurvivesGUIExit,
             .crashAndDisconnectRecovery, .cleanUnmountAndReconnect, .windowsRoundTrip]
        }
    }
}
