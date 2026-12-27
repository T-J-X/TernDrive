import AppKit
import BitLockerAccess
import DiskDomain
import Foundation
import HelperClient
import Observation
import OperationContracts

@MainActor @Observable
final class BitLockerUnlockModel: Equatable {
    private(set) var targets: [DiskSnapshot] = []
    private(set) var receipts: [SavedBitLockerUnlock] = [] {
        didSet { activityReceiptsChanged(receipts) }
    }
    @ObservationIgnored var activityReceiptsChanged: @MainActor ([SavedBitLockerUnlock]) -> Void = { _ in }
    private(set) var availability: BitLockerAccessAvailability = .unavailable(.helperUnavailable)
    private(set) var isBusy = false
    private(set) var isRefreshing = false
    private(set) var recoveryUncertain = true
    private(set) var verifiedMounts = Set<UUID>()
    private(set) var message: LocalizedStringResource?
    var selectedIdentity: DiskIdentity?
    var ejectConfirmation: UUID?
    @ObservationIgnored var otherOperationPending: @MainActor () -> Bool = { true }
    @ObservationIgnored var finderMountOpener = FinderMountOpener.disabled
    @ObservationIgnored private let service: any BitLockerAccessServicing
    @ObservationIgnored private let client = AuthenticatedHelperClient()
    @ObservationIgnored private var handshake: HelperHandshake?
    @ObservationIgnored private var observationTask: Task<Void, Never>?
    @ObservationIgnored private var actionTask: Task<Void, Never>?
    @ObservationIgnored private var pendingAdmissions = Set<UUID>()
    private let isFixture: Bool
    private var stopping = false

    init(service: any BitLockerAccessServicing, isFixture: Bool) {
        self.service = service
        self.isFixture = isFixture
        if isFixture {
            recoveryUncertain = false
            message = "Fixture preview: BitLocker unlocking does not contact the helper."
        }
        client.onConnectionEnded = { [weak self] in
            self?.handshake = nil
            self?.targets = []
            self?.selectedIdentity = nil
            self?.verifiedMounts.removeAll()
            self?.availability = .unavailable(.helperUnavailable)
        }
    }

    nonisolated static func == (lhs: BitLockerUnlockModel, rhs: BitLockerUnlockModel) -> Bool { lhs === rhs }
    var selectedTarget: DiskSnapshot? { targets.first { $0.identity == selectedIdentity } }
    var blocksDiskOperations: Bool {
        isBusy || recoveryUncertain || receipts.contains { !$0.refusedBeforeAdmission && !Self.released($0.status?.phase) }
    }
    var blocksCopy: Bool {
        isBusy || recoveryUncertain || receipts.contains { !$0.refusedBeforeAdmission && !Self.released($0.status?.phase) && $0.status?.phase != .mounted }
    }
    var canEnterCredential: Bool {
        !isFixture && !stopping && !isBusy && !blocksDiskOperations &&
        !otherOperationPending() && availability == .available && selectedTarget != nil
    }
    var canUnlock: Bool { canEnterCredential && !isRefreshing }
    var availabilityMessage: LocalizedStringResource {
        switch availability {
        case .available: "Read-only BitLocker access is available."
        case .unavailable(.helperUnavailable): "The matching helper must be connected before BitLocker access is available."
        case .unavailable(.providerNotInstalled): "The BitLocker provider is not installed."
        case .unavailable(.providerNotQualified): "The installed BitLocker provider has not passed its required qualification."
        case .unavailable(.hostUnsupported): "BitLocker access is unavailable on this host."
        }
    }

    func start() {
        guard !isFixture, observationTask == nil, !stopping else { return }
        observationTask = Task { [weak self] in
            guard let self else { return }
            do {
                receipts = try await BitLockerReceiptStore.load()
                guard receipts.allSatisfy({ $0.status == nil || ($0.status?.requestID == $0.id && $0.status?.target == $0.target) }) else {
                    throw HelperFailure.persistenceFailure
                }
                recoveryUncertain = false
            } catch {
                message = "Saved unlock requests could not be read safely. New requests are blocked."
                return
            }
            while !Task.isCancelled && !stopping {
                if !isBusy { await refreshOnce() }
                do { try await Task.sleep(for: .seconds(3)) } catch { break }
            }
        }
    }

    func refresh() {
        guard !isFixture, !isBusy, !isRefreshing, !stopping else { return }
        actionTask = Task { [weak self] in await self?.refreshOnce() }
    }

    private func refreshOnce() async {
        guard !isFixture, !isRefreshing, !isBusy, !stopping else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        availability = await service.availability()
        do {
            if handshake == nil || client.sessionID == nil { handshake = try await client.connect() }
            guard let handshake,
                  case .catalog(let snapshot) = try await client.request(.catalog),
                  snapshot.observationsCurrent, snapshot.protectionComplete,
                  snapshot.disks.allSatisfy({ $0.identity.helperEpoch == handshake.helperEpoch }) else {
                throw HelperFailure.targetChanged
            }
            guard !stopping, !Task.isCancelled else { return }
            targets = snapshot.disks.filter {
                $0.kind == .partition && $0.volume?.filesystem == .bitlocker && $0.volume?.mount == nil &&
                EligibilityPolicy.evaluateMount(target: $0.identity, access: .readOnly, in: snapshot).isEligible
            }
            if selectedTarget == nil { selectedIdentity = nil }
            for receipt in receipts where !receipt.refusedBeforeAdmission && !Self.released(receipt.status?.phase) {
                if let status = try await service.status(requestID: receipt.id) { try await accept(status) }
            }
            for status in try await service.listStatuses() { try await accept(status) }
            verifiedMounts.removeAll()
            for receipt in receipts where receipt.status?.phase == .mounted || receipt.status?.phase == .outcomeUnknown {
                guard let mount = receipt.status?.mount, await HelperMountObservation.isCurrentExisting(mount) else { continue }
                verifiedMounts.insert(receipt.id)
            }
        } catch {
            targets = []
            selectedIdentity = nil
            verifiedMounts.removeAll()
            message = "The current volume or request status could not be confirmed. Refresh to reconcile; unlock requests are never repeated automatically."
        }
    }

    /// Called once with a validated transient credential. This model never stores it in observable state.
    func unlock(credential: BitLockerCredential) {
        guard canUnlock, let target = selectedTarget else { return }
        run {
            var receipt = SavedBitLockerUnlock(requestID: UUID(), target: target.identity,
                displayName: target.displayName, createdAt: Date())
            try await BitLockerReceiptStore.save(receipt, createOnly: true)
            self.receipts.insert(receipt, at: 0)
            guard !self.stopping, !self.otherOperationPending(), self.selectedTarget?.identity == target.identity else {
                receipt.refusedBeforeAdmission = true
                try await self.recordRefusal(receipt)
                throw BitLockerAccessError.attachmentChanged
            }
            do {
                self.pendingAdmissions.insert(receipt.id)
                let status = try await self.service.unlockReadOnly(requestID: receipt.id, target: target.identity, credential: credential)
                try await self.accept(status)
            } catch {
                if let refusal = error as? BitLockerAccessError, refusal != .outcomeUnknown {
                    // The service guarantees typed errors other than uncertainty precede admission.
                    receipt.refusedBeforeAdmission = true
                    try await self.recordRefusal(receipt)
                } else if let status = try? await self.service.status(requestID: receipt.id) {
                    try await self.accept(status)
                }
                throw error
            }
        }
    }

    func canUnmount(_ receipt: SavedBitLockerUnlock) -> Bool {
        !isFixture && !stopping && !isBusy && !isRefreshing && !otherOperationPending() &&
        (receipt.status?.phase == .mounted || receipt.status?.phase == .outcomeUnknown) && verifiedMounts.contains(receipt.id)
    }

    func unmount(_ id: UUID) {
        guard let receipt = receipts.first(where: { $0.id == id }), canUnmount(receipt), let status = receipt.status else { return }
        run {
            self.verifiedMounts.remove(id)
            let latest = try await self.service.unmount(operationID: status.operationID)
            try await self.accept(latest)
        }
    }

    func canEject(_ receipt: SavedBitLockerUnlock) -> Bool {
        !isFixture && !stopping && !isBusy && !isRefreshing && !otherOperationPending() &&
        receipt.status?.canEject == true &&
        (receipt.status?.phase == .unmounted || canUnmount(receipt))
    }

    func eject(_ id: UUID) {
        guard let receipt = receipts.first(where: { $0.id == id }), canEject(receipt), let status = receipt.status else { return }
        run {
            self.verifiedMounts.remove(id)
            let latest = try await self.service.eject(operationID: status.operationID)
            try await self.accept(latest)
        }
    }

    func canOpen(_ receipt: SavedBitLockerUnlock) -> Bool {
        !isFixture && !stopping && !isBusy && !isRefreshing && !receipt.refusedBeforeAdmission &&
            receipt.status?.phase == .mounted && receipt.status?.requestID == receipt.id &&
            receipt.status?.target == receipt.target && verifiedMounts.contains(receipt.id)
    }

    func openInFinder(_ id: UUID) {
        guard let receipt = receipts.first(where: { $0.id == id }), canOpen(receipt), let mount = receipt.status?.mount else { return }
        run {
            guard let current = try await self.service.status(requestID: id), current.phase == .mounted,
                  current.requestID == id, current.operationID == receipt.status?.operationID,
                  current.target == receipt.target, current.mount == mount, mount.accessMode == .readOnly,
                  await HelperMountObservation.isCurrentExisting(mount), !Task.isCancelled, !self.stopping,
                  self.verifiedMounts.contains(id), self.receipts.contains(where: { $0.id == id && $0.status == receipt.status })
            else { throw BitLockerAccessError.attachmentChanged }
            guard self.finderMountOpener.openVerified(mount) else {
                throw BitLockerAccessError.unavailable
            }
        }
    }

    private func accept(_ status: BitLockerAccessStatus) async throws {
        if let mount = status.mount {
            guard mount.disk == status.target, mount.accessMode == .readOnly else { throw BitLockerAccessError.attachmentChanged }
        }
        let index = receipts.firstIndex { $0.id == status.requestID }
        var receipt: SavedBitLockerUnlock
        if let index {
            receipt = receipts[index]
            guard !receipt.refusedBeforeAdmission, receipt.target == status.target,
                  receipt.status == nil || receipt.status?.operationID == status.operationID else {
                throw BitLockerAccessError.attachmentChanged
            }
            if receipt.status == status { return }
        } else {
            guard receipts.count < 256 else { throw HelperFailure.limitExceeded }
            receipt = SavedBitLockerUnlock(requestID: status.requestID, target: status.target,
                displayName: status.target.bsdName, createdAt: Date())
        }
        receipt.status = status
        try await BitLockerReceiptStore.save(receipt)
        if let index { receipts[index] = receipt } else { receipts.insert(receipt, at: 0) }
        if status.phase != .preparing && status.phase != .outcomeUnknown { pendingAdmissions.remove(receipt.id) }
    }

    private func recordRefusal(_ receipt: SavedBitLockerUnlock) async throws {
        try await BitLockerReceiptStore.save(receipt)
        if let index = receipts.firstIndex(where: { $0.id == receipt.id }) { receipts[index] = receipt }
        pendingAdmissions.remove(receipt.id)
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !isBusy, !stopping else { return }
        isBusy = true
        message = nil
        actionTask = Task { [weak self] in
            guard let self else { return }
            do { try await action() } catch { message = Self.message(for: error) }
            isBusy = false
            actionTask = nil
            if !stopping { await refreshOnce() }
        }
    }

    func stop() async {
        stopping = true
        observationTask?.cancel()
        await observationTask?.value
        await actionTask?.value
        // Keep native authorization alive through the helper's deferred admission check.
        for _ in 0..<90 {
            let pending = receipts.filter { pendingAdmissions.contains($0.id) }
            guard !pending.isEmpty else { break }
            do {
                for receipt in pending {
                    guard let status = try await service.status(requestID: receipt.id) else { continue }
                    try await accept(status)
                }
                if !pendingAdmissions.isEmpty {
                    try await Task.sleep(for: .seconds(1))
                }
            } catch { break }
        }
        client.disconnect()
        verifiedMounts.removeAll()
    }

    static func released(_ phase: BitLockerAccessStatus.Phase?) -> Bool {
        phase == .unmounted || phase == .ejected || phase == .externallyRemoved || phase == .failedBeforeMount
    }

    static func title(_ phase: BitLockerAccessStatus.Phase?) -> LocalizedStringResource {
        switch phase {
        case nil, .outcomeUnknown: "Unlock outcome unknown — refresh to reconcile"
        case .preparing: "Checking encrypted volume"
        case .unlocking: "Unlocking read-only"
        case .mounted: "Mounted read-only"
        case .unmounting: "Unmounting"
        case .unmounted: "Unmounted — eject the device before disconnecting"
        case .ejecting: "Ejecting whole device"
        case .ejected: "Device ejected"
        case .externallyRemoved: "Removed outside TernDrive"
        case .failedBeforeMount: "Unlock refused before mounting"
        }
    }

    static func message(for error: any Error) -> LocalizedStringResource {
        switch error as? BitLockerAccessError {
        case .invalidPassword: "Enter a password of at most 1,024 UTF-8 bytes."
        case .invalidRecoveryPassword: "Enter the eight six-digit groups of your BitLocker recovery password."
        case .incorrectCredential: "The credential did not unlock this volume. Check the recorded result before trying again."
        case .unsupportedVolume: "This BitLocker volume uses an unsupported layout or protector."
        case .unavailable: "The qualified BitLocker provider or helper is unavailable."
        case .unsafeAttachment, .attachmentChanged: "The volume changed or is not an eligible external target. Refresh its identity."
        case .busy: "Another operation is using the device. Wait for it to finish."
        default: "The unlock result could not be confirmed. Refresh its recorded status; TernDrive will not repeat it automatically."
        }
    }
}
