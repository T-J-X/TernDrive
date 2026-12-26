import Foundation
import ServiceManagement
import OperationContracts
import LocalTrust

/// Code identity, ServiceManagement approval, and operation authorization remain distinct states.
public enum HelperSetupState: String, Sendable {
    case signingNotConfigured, protectedInstallationRequired, notRegistered, approvalRequired, enabled, notFound, unknown
}

/// User-initiated supported registration. No install script or root-copy endpoint exists.
@MainActor public final class HelperSetup {
    private let service = SMAppService.daemon(plistName: HelperProtocolIdentity.daemonPlist)
    public init() {}
    public var state: HelperSetupState {
        guard let requirement = Bundle.main.object(forInfoDictionaryKey: "MacNTFSHelperRequirement") as? String,
              PeerSigningPolicy.isSpecific(requirement, peer: .helper) else { return .signingNotConfigured }
        guard PersonalInstallation.isAdmittedApplicationPath(Bundle.main.bundleURL.path) else { return .protectedInstallationRequired }
        switch service.status {
        case .notRegistered: return .notRegistered
        case .enabled: return .enabled
        case .requiresApproval: return .approvalRequired
        case .notFound: return .notFound
        @unknown default: return .unknown
        }
    }
    public func register() async throws {
        let current = state
        guard current != .signingNotConfigured else { throw HelperFailure.signingNotConfigured }
        guard current != .protectedInstallationRequired else { throw InstallationTrustError.protectedInstallationRequired }
        guard let helperRequirement = Bundle.main.object(forInfoDictionaryKey: "MacNTFSHelperRequirement") as? String else {
            throw HelperFailure.signingNotConfigured
        }
        let appRequirement = helperRequirement.replacingOccurrences(of: "identifier \"personal.macntfs.helper\"", with: "identifier \"personal.macntfs.app\"")
        try await ProtectedInstallation.shared.validate(role: .application, appRequirement: appRequirement, helperRequirement: helperRequirement)
        try service.register()
    }
    public func openApprovalSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// Fixed post-reboot build-3 recovery; no connection that could demand-launch the old
    /// daemon is made. The root journal is inspected through a native administrator prompt.
    /// Releasing registration does not establish helper-confirmed physical eject.
    public func unregisterKnownExternallyRemovedBuild() async throws {
        try await inspectKnownExternallyRemovedBuild()
        try await service.unregister()
    }

    /// Explicit read-only diagnostic for the one reviewed reboot and journal record.
    public func inspectKnownExternallyRemovedBuild() async throws {
        guard Bundle.main.bundleIdentifier == "personal.macntfs.app",
              let requirement = Bundle.main.object(forInfoDictionaryKey: "MacNTFSHelperRequirement") as? String,
              PeerSigningPolicy.isSpecific(requirement, peer: .helper) else { throw HelperFailure.signingNotConfigured }
        try await LegacyExternalRemovalRecovery.shared.verify()
    }

    /// Explicit recovery for a proven pre-main failure, including signed startup-receipt builds.
    /// This removes a registration only; it never registers or executes user-writable root code.
    public func unregisterKnownUnstartedBuild() async throws {
        guard Bundle.main.bundleIdentifier == "personal.macntfs.app",
              let requirement = Bundle.main.object(forInfoDictionaryKey: "MacNTFSHelperRequirement") as? String,
              PeerSigningPolicy.isSpecific(requirement, peer: .helper) else { throw HelperFailure.signingNotConfigured }
        try await UnstartedHelperRecovery.shared.verify(helperRequirement: requirement)
        try await service.unregister()
    }

    /// Explicitly reviewed recovery for one frozen owned-image fixture, after independent root
    /// journal inspection proved no production operation was ever admitted in that installation.
    public func unregisterKnownFailedFixture(client: AuthenticatedHelperClient) async throws {
        guard Bundle.main.bundleIdentifier == "personal.macntfs.app",
              let requirement = Bundle.main.object(forInfoDictionaryKey: "MacNTFSHelperRequirement") as? String,
              PeerSigningPolicy.isSpecific(requirement, peer: .helper) else { throw HelperFailure.signingNotConfigured }
        let jobID = OwnedFixtureMaintenanceRecovery.jobID
        guard case let .ownedImageQualification(status) = try await client.request(.ownedImageQualificationStatus(jobID: jobID)),
              status.jobID == jobID, status.phase == .outcomeUnknown, let report = status.report else {
            throw HelperFailure.operationBusy
        }
        try await OwnedFixtureMaintenanceRecovery.shared.verify(report: report)
        guard case let .ownedImageQualification(current) = try await client.request(.ownedImageQualificationStatus(jobID: jobID)),
              current.jobID == jobID, current.phase == .outcomeUnknown, current.report == report else {
            throw HelperFailure.operationBusy
        }
        try await service.unregister()
        client.disconnect()
    }

    /// ServiceManagement kills the daemon; atomically stop its admissions and verify no owned work first.
    public func unregister(client: AuthenticatedHelperClient) async throws {
        guard PersonalInstallation.isAdmittedApplicationPath(Bundle.main.bundleURL.path) else {
            throw InstallationTrustError.protectedInstallationRequired
        }
        guard case .maintenanceReady = try await client.request(.beginMaintenance) else { throw HelperFailure.operationBusy }
        try await service.unregister()
        client.disconnect()
    }
}
