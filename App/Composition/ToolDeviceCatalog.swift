import DiskDomain
import DriveHealth
import Foundation
import HelperClient
import Observation
import OperationContracts

/// Read-only helper connection for tools whose targets must come from the helper's own namespace.
@MainActor @Observable
final class ToolDeviceCatalog: Equatable {
    private(set) var devices: [DiskSnapshot] = []
    private(set) var isRefreshing = false
    private(set) var isInspectingHealth = false
    private(set) var message: LocalizedStringResource?
    var selectedIdentity: DiskIdentity?
    @ObservationIgnored private let client = AuthenticatedHelperClient()
    @ObservationIgnored private var handshake: HelperHandshake?
    @ObservationIgnored var otherOperationPending: @MainActor () -> Bool = { false }
    private let isFixture: Bool
    private var stopped = false

    init(isFixture: Bool) {
        self.isFixture = isFixture
        if isFixture { message = "Fixture preview: drive inspection does not contact the helper." }
        client.onConnectionEnded = { [weak self] in
            self?.handshake = nil
            self?.devices = []
            self?.selectedIdentity = nil
            self?.message = "The helper disconnected. Refresh the device list before inspecting a drive."
        }
    }

    nonisolated static func == (lhs: ToolDeviceCatalog, rhs: ToolDeviceCatalog) -> Bool { lhs === rhs }

    var selectedDevice: DiskSnapshot? { devices.first { $0.identity == selectedIdentity } }
    var unavailableReason: String? {
        if otherOperationPending() { return String(localized: "Wait for the USB operation to release the device before inspecting its health.") }
        if let message { return String(localized: message) }
        if isRefreshing { return String(localized: "Refreshing the helper’s current device identities…") }
        if selectedDevice == nil { return String(localized: "Choose an eligible external drive to inspect.") }
        return nil
    }

    func refresh() async {
        guard !isFixture, !stopped, !isRefreshing else { return }
        do {
            let snapshot = try await currentSnapshot()
            guard !stopped, !Task.isCancelled else { return }
            devices = snapshot.disks.filter {
                $0.kind == .physical && $0.isInternal == false &&
                EligibilityPolicy.evaluateEject(target: $0.identity, in: snapshot).isEligible
            }
            if selectedDevice == nil { selectedIdentity = nil }
            message = devices.isEmpty ? "No eligible external drives are available from the helper." : nil
        } catch {
            devices = []
            selectedIdentity = nil
            message = "The helper could not provide current eligible drives. Refresh after checking its installation and connection."
        }
    }

    /// A fresh helper snapshot for a helper-issued destination identity; never remaps advisory IDs.
    func currentSnapshot() async throws -> CatalogSnapshot {
        guard !isFixture, !stopped, !isRefreshing else { throw HelperFailure.operationBusy }
        isRefreshing = true
        defer { isRefreshing = false }
        if client.sessionID == nil || handshake == nil { handshake = try await client.connect() }
        guard case .catalog(let snapshot) = try await client.request(.catalog),
              !stopped, !Task.isCancelled, let handshake,
              snapshot.observationsCurrent, snapshot.protectionComplete,
              snapshot.disks.allSatisfy({ $0.identity.helperEpoch == handshake.helperEpoch }) else {
            throw HelperFailure.targetChanged
        }
        return snapshot
    }

    func inspectHealth(_ identity: DiskIdentity) async throws -> DriveHealthReport {
        guard !isFixture, !stopped, !isRefreshing, !isInspectingHealth, !otherOperationPending(), selectedDevice?.identity == identity,
              client.sessionID != nil, let handshake, identity.helperEpoch == handshake.helperEpoch else {
            throw HelperFailure.targetChanged
        }
        isInspectingHealth = true
        defer { isInspectingHealth = false }
        guard case .driveHealth(let report) = try await client.request(.driveHealth(target: identity)) else {
            throw HelperFailure.incompatibleProtocol
        }
        return report
    }

    func stop() {
        stopped = true
        selectedIdentity = nil
        devices = []
        client.disconnect()
    }
}
