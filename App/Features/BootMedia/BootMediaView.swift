import BootMediaKit
import DiskDomain
import OperationContracts
import SwiftUI
import UniformTypeIdentifiers

struct BootMediaView: View {
    @Bindable var model: BootMediaModel

    private var currentStep: Int {
        if model.review != nil { return 3 }
        if model.inspection != nil { return 2 }
        return 1
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header & Readiness
                BootMediaHeader(model: model)

                // 3-Step Wizard Progression Indicator
                BootMediaWizardProgress(
                    currentStep: currentStep,
                    hasInspection: model.inspection != nil,
                    hasTarget: model.selectedTarget != nil,
                    hasReview: model.review != nil
                )

                // STEP 1: ISO Inspection Card
                BootMediaStep1Card(model: model)

                // STEP 2: Target USB Verification Card
                BootMediaStep2Card(model: model)

                // STEP 3: Unattended / WIM Provisioning Summary Card
                BootMediaStep3Card(model: model)

                if model.receiptLimitReached {
                    Text("The saved USB request limit has been reached. New writes are blocked to preserve all recorded outcomes; existing requests can still be reconciled.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("boot-media.receipt-limit")
                }

                if model.isBusy {
                    BootMediaPreparationProgress(model: model)
                }

                if let message = model.message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }

                if !model.receipts.isEmpty {
                    Text("Recorded USB Writes")
                        .font(.title2)
                        .fontWeight(.bold)
                        .padding(.top, 8)
                    ForEach(model.receipts) { receipt in
                        BootMediaReceiptRow(model: model, receipt: receipt)
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 960, alignment: .leading)
        }
        .navigationTitle("Bootable USB")
        .accessibilityIdentifier("boot-media.view")
        .onDisappear { model.windowsSetup.clearCredentials() }
    }
}

// MARK: - Header & Tools Status

private struct BootMediaHeader: View {
    let model: BootMediaModel

    var body: some View {
        GlassSurfaceCard(cornerRadius: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    Image(systemName: "externaldrive.badge.plus")
                        .font(.system(size: 32))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.blue, Color.cyan],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Bootable USB Studio")
                                .font(.title2)
                                .fontWeight(.bold)
                            Spacer()
                        }
                        Text("Create Windows 11 installation media with UEFI FAT32 WIM-splitting, unattended provisioning, or extract hybrid Linux ISOs.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 16) {
                    HStack(spacing: 6) {
                        Image(systemName: model.toolsAvailable ? "checkmark.circle.fill" : "info.circle.fill")
                            .foregroundStyle(model.toolsAvailable ? Color.green : Color.orange)
                        Text(model.toolsAvailable ? "Image tools available" : "Qualified image preparation tools unavailable")
                            .font(.caption)
                            .fontWeight(.medium)
                    }
                    .accessibilityIdentifier("boot-media.preparation-status")

                    HStack(spacing: 6) {
                        Image(systemName: (model.isConnected && model.availability.available) ? "checkmark.circle.fill" : "info.circle.fill")
                            .foregroundStyle((model.isConnected && model.availability.available) ? Color.green : Color.orange)
                        Text((model.isConnected && model.availability.available) ? "USB writer ready" : "USB writer unavailable")
                            .font(.caption)
                            .fontWeight(.medium)
                    }
                    .accessibilityIdentifier("boot-media.writer-status")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Step Progression Indicator

private struct BootMediaWizardProgress: View {
    let currentStep: Int
    let hasInspection: Bool
    let hasTarget: Bool
    let hasReview: Bool

    var body: some View {
        HStack(spacing: 8) {
            WizardStepPill(
                stepNumber: 1,
                title: "1. ISO Inspection",
                isComplete: hasInspection,
                isActive: currentStep == 1
            )

            Rectangle()
                .fill(hasInspection ? Color.blue : Color.primary.opacity(0.1))
                .frame(height: 2)

            WizardStepPill(
                stepNumber: 2,
                title: "2. Target USB",
                isComplete: hasTarget && hasReview,
                isActive: currentStep == 2
            )

            Rectangle()
                .fill(hasReview ? Color.blue : Color.primary.opacity(0.1))
                .frame(height: 2)

            WizardStepPill(
                stepNumber: 3,
                title: "3. Provision & Commit",
                isComplete: false,
                isActive: currentStep == 3
            )
        }
        .padding(.vertical, 4)
    }
}

private struct WizardStepPill: View {
    let stepNumber: Int
    let title: String
    let isComplete: Bool
    let isActive: Bool

    var body: some View {
        HStack(spacing: 6) {
            if isComplete {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
            } else {
                Circle()
                    .fill(isActive ? Color.blue : Color.primary.opacity(0.2))
                    .frame(width: 14, height: 14)
                    .overlay(
                        Text("\(stepNumber)")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(isActive ? Color.white : Color.secondary)
                    )
            }
            Text(title)
                .font(.system(size: 11, weight: isActive ? .bold : .medium, design: .rounded))
                .foregroundStyle(isActive ? Color.primary : Color.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            isActive ? Color.blue.opacity(0.16) : Color.white.opacity(0.06),
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: isActive
                            ? [Color.blue.opacity(0.6), Color.blue.opacity(0.2)]
                            : [Color.white.opacity(0.35), Color.white.opacity(0.08), Color.clear, Color.white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
    }
}

// MARK: - Step 1: ISO Inspection Card

private struct BootMediaStep1Card: View {
    @Bindable var model: BootMediaModel

    var body: some View {
        BentoCard(
            title: "Step 1: Installation Image & Inspection",
            subtitle: "Select and inspect ISO or hybrid disk image",
            systemImage: "opticaldisc",
            badge: model.inspection != nil ? "Inspected" : model.assessment?.preview != nil ? "Preview only" : "Select ISO",
            badgeStyle: model.inspection != nil ? .emerald : .neutral
        ) {
            VStack(alignment: .leading, spacing: 14) {
                // Source Image Selection Row
                HStack(spacing: 12) {
                    if let source = model.source {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.fill")
                                .foregroundStyle(.blue)
                            Text(source.lastPathComponent)
                                .font(.headline)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    } else {
                        Text("No ISO image selected")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Choose ISO or Hybrid Image…") {
                        model.isChoosingSource = true
                    }
                    .buttonStyle(.bordered)
                    .disabled(!model.canEditInputs)
                    .accessibilityIdentifier("boot-media.choose-image")

                    Button(action: model.inspect) {
                        Label("Inspect Image", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canInspect)
                    .accessibilityIdentifier("boot-media.inspect")
                }

                if let preview = model.assessment?.preview {
                    Divider().padding(.vertical, 2)
                    VStack(alignment: .leading, spacing: 8) {
                        Label("ISO metadata only", systemImage: "info.circle").font(.headline)
                        Text(preview.metadata.jolietVolumeIdentifier ?? preview.metadata.volumeIdentifier)
                            .font(.subheadline)
                            .lineLimit(2)
                        Text("\(Int64(clamping: preview.metadata.totalBytes), format: .byteCount(style: .file)) · \(preview.metadata.sectorSize) bytes per sector")
                            .font(.caption.monospacedDigit())
                        if preview.metadata.hasEFIBootImage || preview.metadata.hasBIOSBootImage {
                            Text(preview.metadata.hasEFIBootImage && preview.metadata.hasBIOSBootImage
                                ? "The catalog lists EFI and BIOS images."
                                : preview.metadata.hasEFIBootImage ? "The catalog lists an EFI image." : "The catalog lists a BIOS image.")
                        }
                        Text(preview.reason.localizedDescription)
                            .foregroundStyle(.secondary)
                        Text("A complete source inspection is required before you can prepare an erase review.")
                            .foregroundStyle(.orange)
                    }
                    .font(.caption)
                    .accessibilityIdentifier("boot-media.metadata-preview")
                }

                // Inspection Results
                if let inspection = model.inspection {
                    Divider().padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(inspection.volumeLabel)
                                .font(.headline)
                                .fontWeight(.semibold)
                            Spacer()
                            Text(Int64(clamping: inspection.sourceByteCount), format: .byteCount(style: .file))
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        // Raw hybrid layout does not establish a particular OS or CPU.
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading, spacing: 8) {
                            if inspection.isWindowsInstaller {
                                StatusBadgePill(title: "Windows Installer", style: .blue, icon: "desktopcomputer")

                                if inspection.supportsBIOSBoot && inspection.supportsUEFIBoot {
                                    StatusBadgePill(title: "UEFI + BIOS (Hybrid)", style: .emerald, icon: "gearshape.2")
                                } else if inspection.supportsUEFIBoot {
                                    StatusBadgePill(title: "UEFI Only", style: .blue, icon: "cpu")
                                } else if inspection.supportsBIOSBoot {
                                    StatusBadgePill(title: "BIOS Only", style: .amber, icon: "gearshape")
                                }

                                if inspection.requiresWIMSplit {
                                    StatusBadgePill(title: "Split for FAT32", style: .amber, icon: "scissors")
                                } else {
                                    StatusBadgePill(title: "No WIM split needed", style: .emerald, icon: "checkmark")
                                }
                            } else if inspection.isLinuxHybrid {
                                StatusBadgePill(title: "Raw hybrid image", style: .blue, icon: "externaldrive")
                            } else if inspection.isUEFIBootableISO {
                                StatusBadgePill(title: "UEFI loader found", style: .blue, icon: "cpu")
                            }
                        }

                        if inspection.isWindowsInstaller {
                            ForEach(inspection.windowsImages) { image in
                                HStack(spacing: 8) {
                                    Text("\(image.index).")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(image.name)
                                        .font(.caption)
                                        .fontWeight(.medium)
                                    Spacer()
                                    Text(image.architecture.rawValue)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                            }

                            if inspection.requiresWIMSplit {
                                Text("The installation file exceeds the FAT32 file limit. Preparation will split it into smaller .swm files.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Text("SHA-256: \(inspection.sourceSHA256)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .fileImporter(
            isPresented: $model.isChoosingSource,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false,
            onCompletion: model.selectSource
        )
    }
}

// MARK: - Step 2: Target USB Verification Card

private struct BootMediaStep2Card: View {
    @Bindable var model: BootMediaModel

    var body: some View {
        BentoCard(
            title: "Step 2: Target USB Verification",
            subtitle: "Select destination drive and partition scheme",
            systemImage: "externaldrive.badge.checkmark",
            badge: model.selectedTarget != nil ? "Drive Selected" : "Pending",
            badgeStyle: model.selectedTarget != nil ? .emerald : .neutral
        ) {
            VStack(alignment: .leading, spacing: 14) {
                // Device Picker
                VStack(alignment: .leading, spacing: 6) {
                    Text("Target USB Device")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Picker("Erase Entire Device", selection: $model.selectedTarget) {
                        Text("Choose an eligible external device").tag(nil as DiskIdentity?)
                        ForEach(model.targets) { disk in
                            Text("\(disk.displayName) · \(disk.identity.bsdName) · \(Int64(clamping: disk.geometry?.sizeBytes ?? 0), format: .byteCount(style: .file))")
                                .tag(Optional(disk.identity))
                        }
                    }
                    .disabled(model.inspection == nil || !model.canEditInputs || model.isRefreshing)
                    .accessibilityIdentifier("boot-media.target")
                }

                // Partition Scheme Selector
                if model.inspection?.isLinuxHybrid != true {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Target Partition Scheme")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Picker("USB Partition Scheme", selection: $model.usbPartitionScheme) {
                            if model.inspection?.supportsUEFIBoot != false {
                                Text("GPT · UEFI").tag(BootPartitionScheme.gpt)
                            }
                            if model.inspection?.isWindowsInstaller == true && model.inspection?.supportsBIOSBoot == true {
                                Text("MBR · Legacy BIOS").tag(BootPartitionScheme.mbr)
                            } else {
                                Text("MBR · UEFI Loader Only").tag(BootPartitionScheme.mbr)
                            }
                        }
                        .disabled(model.inspection == nil || !model.canEditInputs || model.isRefreshing)
                        .accessibilityIdentifier("boot-media.partition-scheme")
                    }
                }

                // Review Preparation Action
                HStack {
                    Button(action: model.refresh) {
                        Label("Refresh Devices", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.isBusy || model.isRefreshing)

                    Spacer()

                    Button("Prepare Erase Review…", action: model.prepareReview)
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canPrepareReview)
                        .accessibilityIdentifier("boot-media.prepare")
                }

                Text("Preparation verifies the image locally. The USB drive stays unchanged until you confirm the erase.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Step 3: Unattended & Provisioning Summary Card

private struct BootMediaStep3Card: View {
    @Bindable var model: BootMediaModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Windows Setup Options (if applicable)
            if let inspection = model.inspection, inspection.isWindowsInstaller {
                BentoCard(
                    title: "Windows 11 Unattended Setup Options",
                    subtitle: "Bypass hardware checks and local provisioning",
                    systemImage: "wrench.and.screwdriver"
                ) {
                    WindowsSetupOptionsView(model: model.windowsSetup)
                        .padding(4)
                }
                .disabled(!model.canEditInputs)
            }

            // Review & Commit Card
            if let review = model.review {
                BootMediaReview(model: model, plan: review)
            }
        }
    }
}

// MARK: - Review & Destructive Confirmation

private struct BootMediaReview: View {
    @Bindable var model: BootMediaModel
    let plan: BootFlashPlan

    var body: some View {
        BentoCard(
            title: "Step 3: Review Whole-Device Erase",
            subtitle: "Confirm destructive partition erase and installer write",
            systemImage: "exclamationmark.triangle.fill",
            badge: "Destructive",
            badgeStyle: .red
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Label("All existing contents on this device will be destroyed.", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.red)

                VStack(alignment: .leading, spacing: 6) {
                    Text("\(model.selectedDevice?.displayName ?? plan.target.bsdName) · \(plan.target.bsdName) · \(Int64(clamping: plan.geometry.sizeBytes), format: .byteCount(style: .file))")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    Text("Affected device nodes: \(plan.affectedIdentities.map(\.bsdName).formatted(.list(type: .and)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(reviewOutputDescription(plan.image.kind))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.35), Color.white.opacity(0.08), Color.clear, Color.white.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )

                if model.reviewExpired {
                    Text("This review expired or the device connection changed. Discard it and prepare a new review.")
                        .font(.callout)
                        .foregroundStyle(.orange)
                } else {
                    Text("Review expires \(plan.expiresAt, format: .dateTime.hour().minute().second()).")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Type \(model.expectedConfirmation) to authorize whole-device erase:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Type \(model.expectedConfirmation) to confirm", text: $model.confirmation)
                            .textFieldStyle(.roundedBorder)
                            .disabled(model.isBusy)
                            .accessibilityIdentifier("boot-media.confirmation")
                    }
                }

                HStack {
                    Button("Erase Device and Write Installer", role: .destructive, action: model.commit)
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canCommit)
                        .accessibilityIdentifier("boot-media.commit")

                    Button("Discard Review", action: model.discardReview)
                        .buttonStyle(.bordered)
                        .disabled(model.isBusy)

                    Spacer()
                }
            }
        }
    }

    private func reviewOutputDescription(_ kind: BootImageKind) -> LocalizedStringResource {
        switch kind {
        case .windowsUEFIGPT: "Output: Windows UEFI installer with GPT and FAT32."
        case .windowsMBR: "Output: Windows BIOS / UEFI-CSM installer with MBR and FAT32."
        case .isoFAT32GPT: "Output: UEFI bootable ISO files in a GPT FAT32 partition."
        case .isoFAT32MBR: "Output: UEFI bootable ISO files in an MBR FAT32 partition."
        case .linuxHybrid: "Output: Linux hybrid image with its embedded layout."
        }
    }
}

// MARK: - Preparation Progress

private struct BootMediaPreparationProgress: View {
    let model: BootMediaModel

    var body: some View {
        BentoCard(
            title: model.isPreparingLocally ? "Preparing Bootable Image…" : "Writing to External Device…",
            subtitle: "Partitioning and layout preparation",
            systemImage: "gearshape.arrow.triangle.2.circlepath"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                if let progress = model.progress, model.isPreparingLocally {
                    HStack {
                        Text(title(progress.phase))
                            .font(.headline)
                        Spacer()
                        if progress.totalBytes > 0 {
                            Text("\(Int64(clamping: progress.completedBytes), format: .byteCount(style: .file)) / \(Int64(clamping: progress.totalBytes), format: .byteCount(style: .file))")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    if progress.totalBytes > 0 {
                        ProgressView(value: Double(progress.completedBytes), total: Double(progress.totalBytes))
                            .tint(.blue)
                    } else {
                        ProgressView()
                    }
                } else {
                    ProgressView(model.isPreparingLocally ? "Preparing or inspecting the installation image…" : "Waiting for the helper…")
                }

                if model.isPreparingLocally {
                    Button("Cancel Local Preparation", action: model.cancelPreparation)
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private func title(_ phase: BootMediaProgress.Phase) -> LocalizedStringResource {
        switch phase {
        case .inspecting: "Inspecting image"
        case .hashing: "Hashing source bytes"
        case .extracting: "Extracting installation files"
        case .splittingWIM: "Splitting the Windows installation image into .swm parts"
        case .assembling: "Building installer layout"
        case .verifying: "Verifying prepared image"
        }
    }
}

// MARK: - Recorded Writes Receipt Row

private struct BootMediaReceiptRow: View {
    let model: BootMediaModel
    let receipt: SavedBootFlash

    var body: some View {
        BentoCard(
            title: receipt.displayName,
            subtitle: receipt.refused == nil ? title(receipt.status?.phase).key : "Write refused before admission",
            systemImage: "checkmark.circle"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                if let status = receipt.status {
                    if !status.phase.isTerminal && status.totalBytes > 0 {
                        ProgressView(value: Double(status.completedBytes), total: Double(status.totalBytes))
                    }
                    if status.phase == .failedAfterWrite {
                        Text("The device may contain a partial installer. It is not ready to boot.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if status.phase == .outcomeUnknown {
                        Text("The write outcome is uncertain. This request will never be sent again automatically.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if status.phase.isTerminal && !status.resourcesReleased {
                        Text("The helper still owns operation resources. Recheck before starting another disk operation.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Recheck Operation Resources") {
                            model.reconcile(receipt.id)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!model.canReconcile(receipt))
                    }
                    if model.canCancel(receipt) {
                        Button("Cancel Before Writing") {
                            model.cancel(receipt.id)
                        }
                        .buttonStyle(.bordered)
                    }
                    if status.mutationMayHaveBegun && !status.phase.isTerminal {
                        Text("Writing has begun. Keep the device connected; cancellation is unavailable at this stage.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if receipt.refused == nil {
                    Text("Waiting to reconcile the saved request. Refresh checks its status without repeating the write.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func title(_ phase: BootFlashStatus.Phase?) -> LocalizedStringResource {
        switch phase {
        case .accepted: "Write accepted"
        case .unmounting: "Unmounting affected volumes"
        case .writing: "Writing installer"
        case .verifying: "Verifying written bytes"
        case .ejecting: "Ejecting device"
        case .ejected: "Installer written, verified, and ejected"
        case .cancelledBeforeWrite: "Cancelled before writing"
        case .failedBeforeWrite: "Write did not begin"
        case .failedAfterWrite: "Write failed after it began"
        case .outcomeUnknown: "Write outcome unknown"
        case nil: "Request outcome pending"
        }
    }
}
