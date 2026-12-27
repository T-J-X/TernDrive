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
    var selectedIdentity: DiskIdentity? {
        didSet {
            if selectedIdentity != oldValue { selectionID = UUID() }
        }
    }
    @ObservationIgnored private var selectionID = UUID()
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
    private var healthSession: DriveHealthSession? {
        DriveHealthSession(target: selectedDevice?.identity, selection: selectionID, client: client.sessionID,
                           handshake: handshake?.sessionID, epoch: handshake?.helperEpoch)
    }
    var unavailableReason: String? {
        if otherOperationPending() { return String(localized: "Wait for the USB operation to release the device before inspecting its health.") }
        if let message { return String(localized: message) }
        if isRefreshing { return String(localized: "Refreshing the helper’s current device identities…") }
        if selectedDevice == nil { return String(localized: "Choose an eligible external drive to inspect.") }
        return nil
    }

    func refresh() async {
        guard !isFixture, !stopped, !isRefreshing, !isInspectingHealth else { return }
        do {
            let snapshot = try await currentSnapshot()
            guard !stopped, !Task.isCancelled else { return }
            let previous = selectedDevice
            devices = snapshot.disks.filter {
                $0.kind == .physical && $0.isInternal == false &&
                EligibilityPolicy.evaluateEject(target: $0.identity, in: snapshot).isEligible
            }
            if let previous, selectedDevice != nil {
                // A stable registry entry can outlast the controller evidence behind a pass.
                do { try DriveHealthPolicy.revalidate(previous, in: snapshot) }
                catch { selectedIdentity = nil }
            } else { selectedIdentity = nil }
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
              !stopped, !Task.isCancelled, let handshake, handshake.sessionID == client.sessionID,
              snapshot.observationsCurrent, snapshot.protectionComplete,
              snapshot.disks.allSatisfy({ $0.identity.helperEpoch == handshake.helperEpoch }) else {
            throw HelperFailure.targetChanged
        }
        return snapshot
    }

    func inspectHealth(_ identity: DiskIdentity) async throws -> DriveHealthReport {
        guard !isFixture, !stopped, !isRefreshing, !isInspectingHealth, !otherOperationPending(),
              let selected = selectedDevice, selected.identity == identity,
              let session = healthSession else {
            throw HelperFailure.targetChanged
        }
        isInspectingHealth = true
        defer { isInspectingHealth = false }
        guard case .driveHealth(let report) = try await client.request(.driveHealth(target: identity)) else {
            throw HelperFailure.incompatibleProtocol
        }
        guard !stopped, !Task.isCancelled, healthSession == session else { throw HelperFailure.targetChanged }
        return try await session.checked(report) {
            _ = try await revalidatedSnapshot(selected, session: session)
        }
    }

    func benchmarkSnapshot(for identity: DiskIdentity) async throws -> CatalogSnapshot {
        guard !isInspectingHealth, let selected = selectedDevice, selected.identity == identity,
              let session = healthSession else {
            throw StorageBenchmarkError.targetChanged
        }
        return try await revalidatedSnapshot(selected, session: session)
    }

    private func revalidatedSnapshot(_ selected: DiskSnapshot, session: DriveHealthSession) async throws -> CatalogSnapshot {
        guard !stopped, !Task.isCancelled, healthSession == session else { throw HelperFailure.targetChanged }
        let snapshot = try await currentSnapshot()
        guard !stopped, !Task.isCancelled, healthSession == session else {
            throw HelperFailure.targetChanged
        }
        do { try DriveHealthPolicy.revalidate(selected, in: snapshot) }
        catch {
            selectedIdentity = nil
            throw HelperFailure.targetChanged
        }
        return snapshot
    }

    func stop() {
        stopped = true
        selectedIdentity = nil
        devices = []
        client.disconnect()
    }
}
