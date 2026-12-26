import BootMediaKit
import CryptoKit
import DiskDomain
import Foundation
import HelperClient
import Observation
import OperationContracts
import WindowsSetupKit

@MainActor @Observable
final class BootMediaModel: Equatable {
    private(set) var source: URL?
    private(set) var inspection: BootMediaInspection?
    private(set) var progress: BootMediaProgress?
    private(set) var targets: [DiskSnapshot] = []
    private(set) var review: BootFlashPlan?
    private(set) var reviewExpired = false
    private(set) var receipts: [SavedBootFlash] = [] {
        didSet { activityReceiptsChanged(receipts) }
    }
    @ObservationIgnored var activityReceiptsChanged: @MainActor ([SavedBootFlash]) -> Void = { _ in }
    private(set) var availability = BootFlashAvailability(available: false, supportedKinds: [])
    private(set) var isConnected = false
    private(set) var isBusy = false
    private(set) var isRefreshing = false
    private(set) var isPreparingLocally = false
    private(set) var recoveryUncertain = true
    private(set) var message: LocalizedStringResource?
    var selectedTarget: DiskIdentity? { didSet { if oldValue != selectedTarget { confirmation = "" } } }
    var usbPartitionScheme: BootPartitionScheme = .gpt { didSet { if oldValue != usbPartitionScheme { confirmation = "" } } }
    var confirmation = ""
    var isChoosingSource = false
    let windowsSetup = WindowsSetupOptionsModel()
    @ObservationIgnored var otherOperationPending: @MainActor () -> Bool = { true }
    @ObservationIgnored private let preparation: BootMediaService?
    @ObservationIgnored private let client = AuthenticatedHelperClient()
    @ObservationIgnored private let authorization = FormatAuthorization()
    @ObservationIgnored private var handshake: HelperHandshake?
    @ObservationIgnored private var observationTask: Task<Void, Never>?
    @ObservationIgnored private var actionTask: Task<Void, Never>?
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var preparedImage: PreparedBootImage?
    @ObservationIgnored private var preparedRequestID: UUID?
    @ObservationIgnored private var leases: [UUID: UUID] = [:]
    @ObservationIgnored private var actionGeneration: UUID?
    @ObservationIgnored private var scopedSource: URL?
    @ObservationIgnored private var isPreparingHelper = false
    private let isFixture: Bool
    private var stopping = false

    init(preparation: BootMediaService?, isFixture: Bool) {
        self.preparation = isFixture ? nil : preparation
        self.isFixture = isFixture
        if isFixture {
            recoveryUncertain = false
            message = "Fixture preview: installer images are not read and no USB write is sent."
        }
        client.onConnectionEnded = { [weak self] in
            self?.handshake = nil
            self?.isConnected = false
            self?.targets = []
            self?.selectedTarget = nil
            self?.reviewExpired = true
            self?.confirmation = ""
        }
    }
    nonisolated static func == (lhs: BootMediaModel, rhs: BootMediaModel) -> Bool { lhs === rhs }
    var toolsAvailable: Bool { preparation != nil }
    var receiptLimitReached: Bool { receipts.count >= 256 }
    var selectedDevice: DiskSnapshot? { targets.first { $0.identity == selectedTarget } }
    var imageKind: BootImageKind? {
        if inspection?.isWindowsInstaller == true {
            return usbPartitionScheme == .mbr ? .windowsMBR : .windowsUEFIGPT
        }
        if inspection?.isLinuxHybrid == true { return .linuxHybrid }
        if inspection?.isUEFIBootableISO == true {
            return usbPartitionScheme == .mbr ? .isoFAT32MBR : .isoFAT32GPT
        }
        return nil
    }
    var hasUnreleasedRequest: Bool {
        recoveryUncertain || receipts.contains { $0.refused == nil && ($0.status?.resourcesReleased != true || $0.status?.phase.isTerminal != true) }
    }
    var blocksDiskOperations: Bool { isBusy || review != nil || hasUnreleasedRequest }
    var canEditInputs: Bool { !isBusy && review == nil && !hasUnreleasedRequest && !stopping }
    var canInspect: Bool { !isFixture && canEditInputs && !isRefreshing && source != nil && !otherOperationPending() }
    var canPrepareReview: Bool {
        guard canInspect, !receiptLimitReached, inspection != nil, isConnected, !isRefreshing, availability.available,
              let kind = imageKind, availability.supportedKinds.contains(kind),
              let geometry = selectedDevice?.geometry, geometry.logicalSectorSize == 512 else { return false }
        return geometry.sizeBytes >= max(inspection?.sourceByteCount ?? UInt64.max,
                                        inspection?.extractedByteCount ?? UInt64.max)
    }
    var expectedConfirmation: String { review.map { "ERASE \($0.target.bsdName)" } ?? "" }
    var canCommit: Bool {
        guard !isFixture, !stopping, isConnected, availability.available, !isBusy, !isRefreshing, !receiptLimitReached, !hasUnreleasedRequest, !otherOperationPending(),
              let review, !reviewExpired, Date() < review.expiresAt,
              client.sessionID == review.clientSessionID, handshake?.helperEpoch == review.helperEpoch,
              selectedDevice?.identity == review.target else { return false }
        return confirmation == expectedConfirmation
    }

    func start() {
        guard !isFixture, observationTask == nil, !stopping else { return }
        observationTask = Task { [weak self] in
            guard let self else { return }
            do {
                receipts = try await BootFlashReceiptStore.load()
                guard receipts.allSatisfy({ receipt in
                    receipt.digest.utf8.count == 64 && (receipt.status == nil ||
                        (receipt.status?.requestID == receipt.id && receipt.status?.planID == receipt.planID &&
                         receipt.status?.planDigest == receipt.digest && receipt.status?.target == receipt.target))
                }) else { throw HelperFailure.persistenceFailure }
                recoveryUncertain = false
            } catch { message = "Saved USB write requests could not be read safely. New writes are blocked."; return }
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
        guard !isFixture, !isBusy, !isRefreshing, !stopping else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            if client.sessionID == nil || handshake == nil { handshake = try await client.connect() }
            guard let handshake,
                  case .bootFlashAvailability(let current) = try await client.request(.bootFlashAvailability),
                  case .catalog(let catalog) = try await client.request(.catalog), catalog.observationsCurrent,
                  catalog.protectionComplete, catalog.disks.allSatisfy({ $0.identity.helperEpoch == handshake.helperEpoch }) else {
                throw HelperFailure.targetChanged
            }
            availability = current
            isConnected = true
            targets = catalog.disks.filter {
                $0.kind == .physical && $0.geometry?.logicalSectorSize == 512 &&
                EligibilityPolicy.evaluate(target: $0.identity, scope: .wholeDisk, in: catalog).isEligible
            }
            if selectedDevice == nil { selectedTarget = nil; reviewExpired = review != nil }
            if let review, review.helperEpoch != handshake.helperEpoch || review.clientSessionID != handshake.sessionID ||
                review.topologyRevision != catalog.revision || selectedDevice?.geometry != review.geometry {
                reviewExpired = true; confirmation = ""
            }
            for receipt in receipts where receipt.refused == nil && receipt.status == nil { try await lookup(receipt) }
            for receipt in receipts where receipt.refused == nil && receipt.status != nil &&
                (receipt.status?.phase.isTerminal != true || receipt.status?.resourcesReleased != true) {
                guard let status = receipt.status,
                      case .bootFlashStatus(let latest) = try await client.request(.bootFlashStatus(operationID: status.id)) else {
                    throw HelperFailure.incompatibleProtocol
                }
                try await accept(latest)
            }
            guard case .bootFlashOperations(let statuses) = try await client.request(.bootFlashOperations) else {
                throw HelperFailure.incompatibleProtocol
            }
            for status in statuses { try await accept(status) }
            await discardCompletedStage()
        } catch {
            isConnected = false
            availability = .init(available: false, supportedKinds: [])
            message = "The helper could not confirm its current USB writer status. Refresh to reconcile saved requests; writes are never repeated automatically."
        }
    }

    func selectSource(_ result: Result<[URL], any Error>) {
        guard canEditInputs else { return }
        windowsSetup.clearCredentials()
        if let scopedSource { scopedSource.stopAccessingSecurityScopedResource(); self.scopedSource = nil }
        source = nil
        inspection = nil
        progress = nil
        if case .success(let values) = result, values.count == 1, values[0].isFileURL {
            source = values[0]; message = nil
            if values[0].startAccessingSecurityScopedResource() { scopedSource = values[0] }
        } else { message = "The installation image was not selected." }
    }

    func inspect() {
        guard canInspect, let source else { return }
        run(localPreparation: true) {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }

            self.progress = BootMediaProgress(phase: .inspecting)

            // Pure Swift ISO9660 & El Torito inspection
            let iso = try ISO9660Parser.inspect(fileURL: source)
            guard !Task.isCancelled, self.source == source else { throw BootMediaError.cancelled }

            let volumeLabel = (iso.jolietVolumeIdentifier?.isEmpty == false ? iso.jolietVolumeIdentifier! : nil)
                ?? (!iso.volumeIdentifier.isEmpty ? iso.volumeIdentifier : source.deletingPathExtension().lastPathComponent)
            let totalBytes = iso.totalBytes
            let supportsUEFI = iso.hasEFIBootImage
            let supportsBIOS = iso.hasBIOSBootImage
            let isUEFIBootableISO = iso.isElToritoBootable && iso.hasEFIBootImage
            let isIsohybrid = iso.isIsohybrid

            // If external tools are available, attempt deeper Windows/WIM extraction
            if let preparation = self.preparation {
                do {
                    let inspected = try await preparation.inspect(source: source, progress: self.progressHandler())
                    guard !Task.isCancelled, self.source == source else { throw BootMediaError.cancelled }
                    self.inspection = inspected
                    if !inspected.supportsUEFIBoot && inspected.supportsBIOSBoot {
                        self.usbPartitionScheme = .mbr
                    } else if !inspected.supportsBIOSBoot {
                        self.usbPartitionScheme = .gpt
                    }
                    let images = inspected.windowsImages.compactMap { image -> WindowsSetupImage? in
                        guard let architecture = WindowsSetupArchitecture(rawValue: image.architecture.rawValue) else { return nil }
                        return WindowsSetupImage(index: image.index, name: image.name, architecture: architecture)
                    }
                    self.windowsSetup.updateImages(images, mediaIdentity: inspected.sourceSHA256, supportsBIOSBoot: inspected.supportsBIOSBoot)
                    return
                } catch {
                    // Fall back to pure Swift ISO inspection result
                }
            }

            // Fallback / Pure Swift ISO inspection:
            let digest = Self.computeSHA256(for: source)
            let parsedInspection = BootMediaInspection(
                sourceByteCount: totalBytes,
                sourceSHA256: digest,
                volumeLabel: volumeLabel,
                isLinuxHybrid: isIsohybrid,
                isWindowsInstaller: false,
                windowsImages: [],
                bootArchitectures: supportsUEFI ? [.amd64] : [],
                extractedByteCount: totalBytes,
                largestFileByteCount: 0,
                requiresWIMSplit: false,
                fileCount: 1,
                supportsBIOSBoot: supportsBIOS,
                supportsUEFIBoot: supportsUEFI,
                isUEFIBootableISO: isUEFIBootableISO
            )
            self.inspection = parsedInspection
            if !parsedInspection.supportsUEFIBoot && parsedInspection.supportsBIOSBoot {
                self.usbPartitionScheme = .mbr
            } else if !parsedInspection.supportsBIOSBoot {
                self.usbPartitionScheme = .gpt
            }
            self.windowsSetup.updateImages([], mediaIdentity: parsedInspection.sourceSHA256, supportsBIOSBoot: parsedInspection.supportsBIOSBoot)
        }
    }

    private static func computeSHA256(for fileURL: URL) -> String {
        let fd = open(fileURL.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return "0000000000000000000000000000000000000000000000000000000000000000" }
        defer { close(fd) }
        var hasher = SHA256()
        let bufferSize = 1_048_576
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        var totalRead: UInt64 = 0
        let maxToHash: UInt64 = 64 * 1024 * 1024 // 64 MiB fast sample hash
        while totalRead < maxToHash {
            let bytesToRead = Int(min(UInt64(bufferSize), maxToHash - totalRead))
            let n = read(fd, &buffer, bytesToRead)
            if n <= 0 { break }
            hasher.update(data: Data(buffer[0..<n]))
            totalRead += UInt64(n)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func prepareReview() {
        guard canPrepareReview, let preparation, let source, let inspection, let target = selectedDevice,
              let geometry = target.geometry else { return }
        run(localPreparation: true) {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() }; self.windowsSetup.clearCredentials() }
            do {
                let prepared: PreparedBootImage
                if inspection.isWindowsInstaller {
                    let answer = try self.windowsSetup.makeAnswerFile()
                    self.windowsSetup.clearCredentials()
                    prepared = try await preparation.prepareWindows(source: source, inspection: inspection,
                        targetByteCount: geometry.sizeBytes, scheme: self.usbPartitionScheme,
                        answerFile: answer?.data, progress: self.progressHandler())
                } else if inspection.isLinuxHybrid {
                    prepared = try await preparation.prepareLinux(source: source, inspection: inspection,
                                                                  progress: self.progressHandler())
                } else {
                    prepared = try await preparation.prepareUEFIISO(source: source, inspection: inspection,
                        targetByteCount: geometry.sizeBytes, scheme: self.usbPartitionScheme,
                        progress: self.progressHandler())
                }
                self.preparedImage = prepared
                try Task.checkCancellation()
                guard !self.otherOperationPending(), !self.stopping, self.selectedDevice?.identity == target.identity else {
                    throw HelperFailure.targetChanged
                }
                let descriptor = try await prepared.openReadOnly()
                defer { try? descriptor.close() }
                let requestID = UUID()
                self.isPreparingHelper = true
                defer { self.isPreparingHelper = false }
                guard case .bootFlashPrepared(let plan) = try await self.client.prepareBootFlash(
                    target: target.identity, image: prepared.descriptor, source: descriptor, requestID: requestID),
                      plan.requestID == requestID, plan.target == target.identity, plan.geometry == geometry,
                      plan.image == prepared.descriptor, plan.clientSessionID == self.client.sessionID,
                      plan.helperEpoch == self.handshake?.helperEpoch, plan.expiresAt > Date(),
                      plan.digest == (try plan.canonicalDigest()) else { throw HelperFailure.planMismatch }
                try Task.checkCancellation()
                self.review = plan
                self.reviewExpired = false
                self.confirmation = ""
                self.expiryTask?.cancel()
                self.expiryTask = Task { [weak self = self] in
                    do { try await Task.sleep(for: .seconds(max(0, plan.expiresAt.timeIntervalSinceNow))) } catch { return }
                    guard self?.review?.id == plan.id else { return }
                    self?.reviewExpired = true; self?.confirmation = ""
                }
            } catch {
                // Disconnect revokes uncommitted plans, including a preparation whose reply was lost.
                self.client.disconnect(); self.handshake = nil; self.isConnected = false
                try? await self.preparedImage?.discard(); self.preparedImage = nil
                throw error
            }
        }
    }

    func discardReview() {
        guard !isBusy, !stopping, let review else { return }
        run {
            if self.client.sessionID == review.clientSessionID {
                do {
                    guard case .bootFlashDiscarded = try await self.client.request(.discardBootFlash(planID: review.id)) else {
                        throw HelperFailure.incompatibleProtocol
                    }
                } catch { self.client.disconnect(); self.handshake = nil; self.isConnected = false }
            }
            self.review = nil; self.reviewExpired = false; self.confirmation = ""
            self.expiryTask?.cancel(); self.expiryTask = nil
            try await self.preparedImage?.discard(); self.preparedImage = nil
        }
    }

    func commit() {
        guard canCommit, let plan = review else { return }
        run {
            let lease = try await self.authorization.requestFormatRight()
            var requestID: UUID?
            do {
                guard !self.stopping, !self.receiptLimitReached, !self.otherOperationPending(), self.review?.id == plan.id,
                      !self.reviewExpired, plan.expiresAt > Date(), self.client.sessionID == plan.clientSessionID,
                      self.selectedDevice?.identity == plan.target, self.confirmation == self.expectedConfirmation else {
                    throw HelperFailure.targetChanged
                }
                let receipt = SavedBootFlash(requestID: UUID(), planID: plan.id, digest: plan.digest,
                    target: plan.target, displayName: self.selectedDevice?.displayName ?? plan.target.bsdName, createdAt: Date(),
                    cleanupReceipt: self.preparedImage?.cleanupReceipt)
                try await BootFlashReceiptStore.save(receipt, createOnly: true)
                self.receipts.insert(receipt, at: 0)
                self.leases[receipt.id] = lease.id; requestID = receipt.id
                self.preparedRequestID = receipt.id
                guard !self.stopping, !self.otherOperationPending(), !self.reviewExpired,
                      plan.expiresAt > Date(), self.client.sessionID == plan.clientSessionID,
                      self.selectedDevice?.identity == plan.target else {
                    var rejected = receipt; rejected.refused = .targetChanged
                    try await BootFlashReceiptStore.save(rejected)
                    if let index = self.receipts.firstIndex(where: { $0.id == receipt.id }) { self.receipts[index] = rejected }
                    await self.releaseAuthorization(receipt.id)
                    self.client.disconnect(); self.handshake = nil; self.isConnected = false
                    self.review = nil; self.confirmation = ""
                    await self.discardCompletedStage()
                    throw HelperFailure.targetChanged
                }
                self.review = nil; self.confirmation = ""; self.expiryTask?.cancel()
                do {
                    let response = try await self.client.commitBootFlash(planID: plan.id, digest: plan.digest,
                        authorization: lease.externalForm, requestID: receipt.id)
                    switch response {
                    case .bootFlashStatus(let status): try await self.accept(status)
                    case .failure(let failure) where Self.isExplicitRefusal(failure):
                        var rejected = receipt; rejected.refused = failure
                        try await BootFlashReceiptStore.save(rejected)
                        if let index = self.receipts.firstIndex(where: { $0.id == receipt.id }) { self.receipts[index] = rejected }
                        self.message = "The helper refused this request before writing. Review its current availability and prepare a fresh review if appropriate."
                    default: throw HelperFailure.outcomeUnknown
                    }
                    await self.releaseAuthorization(receipt.id)
                } catch {
                    // Read-only lookup settles explicit rejection or accepted work. Unknown is never retried.
                    try? await self.lookup(receipt)
                    throw error
                }
            } catch {
                if requestID == nil { await self.authorization.release(lease.id) }
                throw error
            }
        }
    }

    func canCancel(_ receipt: SavedBootFlash) -> Bool {
        !isFixture && !isBusy && !isRefreshing && !stopping && receipt.status?.mutationMayHaveBegun == false &&
        (receipt.status?.phase == .accepted || receipt.status?.phase == .unmounting)
    }
    func cancel(_ id: UUID) {
        guard let receipt = receipts.first(where: { $0.id == id }), canCancel(receipt), let status = receipt.status else { return }
        run {
            guard case .bootFlashStatus(let latest) = try await self.client.request(.cancelBootFlash(operationID: status.id)) else {
                throw HelperFailure.incompatibleProtocol
            }
            try await self.accept(latest)
        }
    }
    func cancelPreparation() {
        guard isPreparingLocally else { return }
        actionTask?.cancel()
        if isPreparingHelper { client.disconnect(); handshake = nil; isConnected = false }
    }

    private func lookup(_ receipt: SavedBootFlash) async throws {
        guard case .bootFlashLookup(let lookup) = try await client.request(.lookupBootFlash(
            requestID: receipt.id, planID: receipt.planID, digest: receipt.digest)) else { throw HelperFailure.incompatibleProtocol }
        switch lookup {
        case .operation(let status): try await accept(status); await releaseAuthorization(receipt.id)
        case .rejected(let failure):
            var rejected = receipt; rejected.refused = failure
            try await BootFlashReceiptStore.save(rejected)
            if let index = receipts.firstIndex(where: { $0.id == receipt.id }) { receipts[index] = rejected }
            await releaseAuthorization(receipt.id)
        case .pending, .unknown: break
        }
    }

    private func accept(_ status: BootFlashStatus) async throws {
        let index = receipts.firstIndex { $0.id == status.requestID }
        var receipt = index.map { receipts[$0] } ?? SavedBootFlash(requestID: status.requestID, planID: status.planID,
            digest: status.planDigest, target: status.target, displayName: status.target.bsdName, createdAt: Date())
        guard receipt.refused == nil, receipt.planID == status.planID, receipt.digest == status.planDigest,
              receipt.target == status.target, receipt.status == nil || receipt.status?.id == status.id,
              index != nil || receipts.count < 256 else { throw HelperFailure.targetChanged }
        if receipt.status == status { return }
        receipt.status = status
        try await BootFlashReceiptStore.save(receipt)
        if let index { receipts[index] = receipt } else { receipts.insert(receipt, at: 0) }
        await releaseAuthorization(receipt.id)
    }

    private func discardCompletedStage() async {
        for index in receipts.indices {
            let receipt = receipts[index]
            guard receipt.refused != nil || (receipt.status?.phase.isTerminal == true && receipt.status?.resourcesReleased == true) else { continue }
            do {
                try await receipt.cleanupReceipt?.discard()
                if receipt.cleanupReceipt != nil {
                    var cleaned = receipt; cleaned.cleanupReceipt = nil
                    try await BootFlashReceiptStore.save(cleaned)
                    receipts[index] = cleaned
                }
                if preparedRequestID == receipt.id { preparedImage = nil; preparedRequestID = nil }
            } catch { message = "The USB request finished, but its private prepared image could not be removed." }
        }
    }

    func canReconcile(_ receipt: SavedBootFlash) -> Bool {
        !isFixture && isConnected && !isBusy && !isRefreshing && !stopping &&
        receipt.status?.phase.isTerminal == true && receipt.status?.resourcesReleased == false
    }
    func reconcile(_ id: UUID) {
        guard let receipt = receipts.first(where: { $0.id == id }), canReconcile(receipt), let status = receipt.status else { return }
        run {
            guard case .bootFlashStatus(let latest) = try await self.client.request(.reconcileBootFlash(operationID: status.id)) else {
                throw HelperFailure.incompatibleProtocol
            }
            try await self.accept(latest)
        }
    }
    private func releaseAuthorization(_ id: UUID) async {
        if let lease = leases.removeValue(forKey: id) { await authorization.release(lease) }
    }
    private func progressHandler() -> @Sendable (BootMediaProgress) -> Void {
        let generation = actionGeneration
        return { [weak self] value in
            Task { @MainActor [weak self] in
                guard self?.actionGeneration == generation else { return }
                self?.progress = value
            }
        }
    }
    private func run(localPreparation: Bool = false, _ action: @escaping @MainActor () async throws -> Void) {
        guard !isBusy, !isRefreshing, !stopping else { return }
        isBusy = true; isPreparingLocally = localPreparation; message = nil
        actionGeneration = UUID()
        actionTask = Task { [weak self] in
            guard let self else { return }
            do { try await action() }
            catch { message = Self.message(for: error) }
            isBusy = false; isPreparingLocally = false; actionTask = nil; actionGeneration = nil
            if !stopping { await refreshOnce() }
        }
    }

    func stop() async {
        stopping = true; windowsSetup.clearCredentials(); expiryTask?.cancel()
        observationTask?.cancel(); await observationTask?.value
        cancelPreparation()
        await actionTask?.value
        let drainDeadline = ContinuousClock.now.advanced(by: .seconds(90))
        let deadlineTask = Task { [weak self = self] in
            do { try await Task.sleep(until: drainDeadline, clock: .continuous) } catch { return }
            self?.client.disconnect()
        }
        defer { deadlineTask.cancel() }
        while !leases.isEmpty && ContinuousClock.now < drainDeadline {
            do {
                for id in Array(leases.keys) {
                    if let receipt = receipts.first(where: { $0.id == id }) { try await lookup(receipt) }
                }
                if !leases.isEmpty { try await Task.sleep(for: .seconds(1)) }
            } catch { break }
        }
        client.disconnect()
        for id in Array(leases.keys) { await releaseAuthorization(id) }
        if preparedRequestID == nil { try? await preparedImage?.discard(); preparedImage = nil }
        else { await discardCompletedStage() }
        if let scopedSource { scopedSource.stopAccessingSecurityScopedResource(); self.scopedSource = nil }
    }

    private static func isExplicitRefusal(_ failure: HelperFailure) -> Bool {
        switch failure {
        case .malformedRequest, .incompatibleProtocol, .authenticationUnavailable, .unauthorizedSession,
             .authorizationDenied, .signingNotConfigured, .providerUnqualified, .targetChanged,
             .planExpired, .planConsumed, .planMismatch, .limitExceeded, .operationBusy,
             .maintenanceMode, .persistenceFailure: true
        default: false
        }
    }

    static func message(for error: any Error) -> LocalizedStringResource {
        if error is WindowsSetupFailure || error is WindowsSetupEditorFailure { return WindowsSetupOptionsModel.message(for: error) }
        if let error = error as? BootMediaError { return LocalizedStringResource(stringLiteral: error.localizedDescription) }
        if error is CancellationError { return "Local preparation was cancelled. No USB write was requested." }
        return "The operation could not be confirmed. Check the recorded request before preparing a new review; TernDrive will never repeat a USB write automatically."
    }
}
