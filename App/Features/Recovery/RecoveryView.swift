import DiskDomain
import QuickLook
import RecoveryKit
import SwiftUI
import UniformTypeIdentifiers

private typealias RecoveryKind = ParallelFileCarver.CarvedFileKind

private extension ParallelFileCarver.CarvedFileKind {
    var recoveryTitle: String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .pdf: "PDF"
        case .mp4: "MP4 / MOV"
        case .zip: "ZIP / Office"
        case .sqlite: "SQLite"
        }
    }

    var recoveryIcon: String {
        switch self {
        case .jpeg, .png: "photo.fill"
        case .pdf: "doc.richtext.fill"
        case .mp4: "film.fill"
        case .zip: "doc.zipper"
        case .sqlite: "cylinder.split.1x2.fill"
        }
    }

    var recoveryBadge: StatusBadgeStyle {
        switch self {
        case .jpeg, .png: .emerald
        case .pdf: .red
        case .mp4: .blue
        case .zip, .sqlite: .amber
        }
    }
}

struct RecoveryView: View {
    @Bindable var model: RecoveryModel
    var historicalKey: ActivityRecordKey?

    // Signature Filters
    @State private var selectedSignatures = Set(RecoveryKind.allCases)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header Card
                RecoveryHeaderCard(providerAvailable: model.providerAvailable)

                // 2-Column Bento Grid for Source & Destination
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340, maximum: 520), spacing: 16)], spacing: 16) {
                    RecoverySourcePicker(model: model)
                    RecoveryDestinationPicker(model: model)
                }

                // File Signature Filters Card
                FileSignatureFilterCard(selectedSignatures: $selectedSignatures)
                    .disabled(model.isRunning)

                // PartitionDoctor Card
                PartitionDoctorCard(model: model)

                // Scan Action Bar
                HStack(spacing: 12) {
                    Button {
                        model.start(signatures: selectedSignatures)
                    } label: {
                        Label("Scan Image Read-Only", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!model.canStart || selectedSignatures.isEmpty)
                    .accessibilityIdentifier("recovery.start")

                    Button("Check Scanner") {
                        Task { await model.refreshAvailability() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.isRunning || model.isCheckingProvider)

                    if model.isCheckingProvider {
                        ProgressView()
                            .controlSize(.small)
                    }

                    Spacer()
                }

                // Scan Progress Panel
                if model.isRunning {
                    RecoveryProgressPanel(progress: model.progress, cancelling: model.isCancelling, cancel: model.cancel)
                }

                // Scan Results Panel
                if let receipt = model.receipt, !model.isRunning {
                    RecoveryResultPanel(receipt: receipt, model: model)
                        .id(receipt.jobID)
                }

                if let message = model.message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }

                RecoveryHistoryView(model: model.recoveryHistory)
            }
            .padding(28)
            .frame(maxWidth: 920, alignment: .leading)
        }
        .navigationTitle("Recover Files")
        .task { await model.refreshAvailability() }
        .onChange(of: historicalKey, initial: true) { _, key in
            if key?.family == .recovery { model.recoveryHistory.focus(key?.runID) }
        }
        .accessibilityIdentifier("recovery.view")
    }
}

// MARK: - Header Card

private struct RecoveryHeaderCard: View {
    let providerAvailable: Bool

    var body: some View {
        GlassSurfaceCard(cornerRadius: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "lifepreserver.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.orange, Color.red],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Disk Recovery & Partition Doctor")
                                .font(.title2)
                                .fontWeight(.bold)
                            Spacer()
                            StatusBadgePill(
                                title: providerAvailable ? "Scanner Ready" : "Scanner Unavailable",
                                style: providerAvailable ? .emerald : .amber
                            )
                        }
                        Text("Scanning and partition checks are read-only. Repair writes to the selected image only after you confirm.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: providerAvailable ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundStyle(providerAvailable ? Color.green : Color.orange)
                    Text(providerAvailable ? "The built-in scanner is available." : "The built-in scanner is unavailable in this session.")
                        .font(.caption)
                        .fontWeight(.medium)
                }
                .accessibilityIdentifier("recovery.provider-status")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Source Picker Card

private struct RecoverySourcePicker: View {
    @Bindable var model: RecoveryModel

    var body: some View {
        BentoCard(title: "Disk Image", subtitle: "Flat byte-for-byte image file", systemImage: "opticaldisc") {
            VStack(alignment: .leading, spacing: 10) {
                if let source = model.sourceImage {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.fill")
                            .foregroundStyle(.blue)
                        Text(source.lastPathComponent)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(source.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                } else {
                    Text("No disk image selected")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Button("Choose Disk Image…", action: model.requestImagePicker)
                    .buttonStyle(.bordered)
                    .disabled(!model.canChooseImage)
                    .accessibilityIdentifier("recovery.choose-image")

                Text("Supported input: flat .img, .dd, or .raw file. No physical raw device paths.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fileImporter(
            isPresented: Binding(get: { model.isChoosingImage }, set: model.setImagePickerPresented),
            allowedContentTypes: [.data],
            allowsMultipleSelection: false,
            onCompletion: model.acceptImage
        )
    }
}

// MARK: - Destination Picker Card

private struct RecoveryDestinationPicker: View {
    @Bindable var model: RecoveryModel

    var body: some View {
        BentoCard(title: "Recovery Destination", subtitle: "Safe output volume", systemImage: "folder.badge.plus") {
            VStack(alignment: .leading, spacing: 10) {
                if let directory = model.destinationDirectory {
                    HStack(spacing: 8) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.green)
                        Text(directory.lastPathComponent)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(directory.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                } else {
                    Text("No destination folder selected")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Button("Choose Destination Folder…") {
                    model.setDirectoryPickerPresented(true)
                }
                .buttonStyle(.bordered)
                .disabled(!model.canChooseOutput)
                .accessibilityIdentifier("recovery.choose-destination")

                if model.isCapturingOutput {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Verifying destination folder…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("Must be a separate volume (APFS/HFS+). Recovery creates a new directory.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if model.diskOperationBlocksCopy || model.existingMountBlocksCopy() || model.otherTransferBlocksRecovery() {
                    Text("Wait for disk operations, transfers, and backups to finish before recovering.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fileImporter(
            isPresented: Binding(get: { model.isChoosingDirectory }, set: model.setDirectoryPickerPresented),
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false,
            onCompletion: model.acceptDirectory
        )
    }
}

// MARK: - File Signature Filter Card

private struct FileSignatureFilterCard: View {
    @Binding var selectedSignatures: Set<RecoveryKind>

    var body: some View {
        BentoCard(
            title: "File Types",
            subtitle: "Select the formats to look for",
            systemImage: "doc.badge.gearshape"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text("ZIP and modern Office files share a signature. A match can still be incomplete.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 122), spacing: 8)], spacing: 8) {
                    ForEach(RecoveryKind.allCases, id: \.self) { sig in
                        Button {
                            if selectedSignatures.contains(sig) {
                                if selectedSignatures.count > 1 {
                                    selectedSignatures.remove(sig)
                                }
                            } else {
                                selectedSignatures.insert(sig)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: selectedSignatures.contains(sig) ? "checkmark.circle.fill" : "circle")
                                    .font(.caption2)
                                    .foregroundStyle(selectedSignatures.contains(sig) ? Color.blue : Color.secondary)
                                Text(sig.recoveryTitle)
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .foregroundStyle(selectedSignatures.contains(sig) ? Color.primary : Color.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity)
                            .background(
                                selectedSignatures.contains(sig) ? Color.blue.opacity(0.12) : Color.primary.opacity(0.04),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(selectedSignatures.contains(sig) ? Color.blue.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(sig.recoveryTitle)
                        .accessibilityValue(selectedSignatures.contains(sig) ? "Selected" : "Not selected")
                        .accessibilityIdentifier("recovery.type.\(sig.rawValue)")
                    }
                }
            }
        }
    }
}

// MARK: - PartitionDoctor Card

private struct PartitionDoctorCard: View {
    let model: RecoveryModel
    @State private var pendingRepair: PartitionReviewModel.Confirmation?

    private var review: PartitionReviewModel { model.partitionReview }

    private var badgeTitle: String {
        if review.isAnalyzing { return "Inspecting…" }
        if review.isRepairing { return "Repair in progress" }
        if review.hasError { return "Check image" }
        guard let result = review.analysis else { return model.reviewedScanSource == nil ? "No review" : "Scan only" }
        if result.conflictingCopies { return "Conflicting copies" }
        if result.isRepairable { return "Repair available" }
        if result.isSynchronized && result.mbrStatus == .validProtective { return "Copies match" }
        return "Review required"
    }

    private var badgeStyle: StatusBadgeStyle {
        if review.isBusy { return .blue }
        if review.hasError { return .red }
        guard let result = review.analysis else { return .neutral }
        return result.isSynchronized && result.mbrStatus == .validProtective ? .emerald : .amber
    }

    var body: some View {
        BentoCard(
            title: "Partition table", subtitle: "Protective MBR and both GPT copies in the selected image",
            systemImage: "stethoscope", badge: badgeTitle, badgeStyle: badgeStyle
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if review.isBusy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(review.isRepairing ? "Writing and checking the repaired copy…" : "Checking the image’s partition tables…")
                    }
                } else if let result = review.analysis {
                    status(result)
                    if let confirmation = review.confirmation {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(result.primaryValid
                                 ? "The primary table can rebuild the backup copy."
                                 : "The backup table can restore the primary copy.")
                            Text("Repair changes the selected image in place. Keep a separate, untouched copy first.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button(result.primaryValid ? "Rebuild Backup GPT…" : "Restore Primary GPT…") {
                                pendingRepair = confirmation
                            }
                            .disabled(!model.canReviewPartitionTable)
                            .accessibilityIdentifier("recovery.partition-repair")
                        }
                    } else if !result.isSynchronized || result.mbrStatus != .validProtective {
                        Text(model.reviewedScanSource == nil
                             ? "These records do not establish a safe repair."
                             : "These records do not establish a safe repair. You can still scan the image for files.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if review.message == nil {
                    Text("Choose a flat disk image to inspect its partition table. Only image files are supported.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let reason = review.scanUnavailableReason {
                    Label(reason, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("recovery.scan-unavailable")
                }
                if let message = review.message {
                    Label(message, systemImage: review.hasError ? "exclamationmark.triangle" : "checkmark.circle")
                        .foregroundStyle(review.hasError ? Color.red : Color.green)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("recovery.partition-repair-status")
                }
                if review.image != nil && !review.isBusy {
                    Button("Check Partition Table Again", systemImage: "arrow.clockwise", action: model.analyzePartitionTable)
                        .buttonStyle(.borderless)
                        .disabled(!model.canReviewPartitionTable)
                        .accessibilityIdentifier("recovery.partition-recheck")
                }
            }
        }
        .alert(item: $pendingRepair) { approval in
            Alert(title: Text("Repair “\(approval.image.lastPathComponent)”?"),
                  message: Text("This writes the partition table in \(approval.image.path). There is no undo. Continue only if you have an untouched copy."),
                  primaryButton: .destructive(Text("Repair Image")) { model.repairPartitionTable(approval) },
                  secondaryButton: .cancel())
        }
    }

    @ViewBuilder
    private func status(_ result: PartitionDoctor.GPTAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("MBR", value: result.mbrStatus.rawValue)
            LabeledContent("Primary GPT", value: result.primaryValid ? "Valid" : "Not verified")
            LabeledContent("Backup GPT", value: result.backupValid ? "Valid" : "Not verified")
            if result.conflictingCopies {
                Text("The GPT copies disagree. TernDrive cannot confirm a single partition layout.")
                    .foregroundStyle(.orange)
            }
        }
        .font(.callout)
        TechnicalTelemetryDisclosure(title: "Partition details") {
            VStack(alignment: .leading, spacing: 6) {
                if let primary = result.primaryHeader {
                    LabeledContent("Primary header", value: "LBA \(primary.currentLBA)")
                    LabeledContent("Primary table", value: "LBA \(primary.partitionEntriesLBA)")
                }
                if let backup = result.backupHeader {
                    LabeledContent("Backup header", value: "LBA \(backup.currentLBA)")
                    LabeledContent("Backup table", value: "LBA \(backup.partitionEntriesLBA)")
                }
                if let count = result.verifiedRecordCount {
                    LabeledContent("Partition records", value: count.formatted())
                    ForEach(result.entries.prefix(100), id: \.uniqueGUID) { entry in
                        LabeledContent {
                            Text("LBA \(entry.startingLBA)–\(entry.endingLBA)").monospacedDigit()
                        } label: {
                            Text(entry.name.isEmpty ? String(localized: "Unnamed partition") : entry.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    if count > 100 {
                        Text("Showing the first 100 partition records.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    LabeledContent("Partition records", value: result.conflictingCopies
                                   ? String(localized: "Conflicting copies") : String(localized: "Not verified"))
                }
            }
            .font(.caption)
            .textSelection(.enabled)
        }
    }
}

// MARK: - Progress Panel

private struct RecoveryProgressPanel: View {
    let progress: RecoveryProgress?
    let cancelling: Bool
    let cancel: () -> Void

    var body: some View {
        BentoCard(
            title: cancelling ? "Stopping Recovery…" : "Scanning Image Sectors…",
            subtitle: "Non-destructive parallel carver active",
            systemImage: "waveform.path.ecg"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let progress {
                    let scanned = min(progress.bytesRead, progress.imageBytes)
                    let candidates = min(RecoveryLimits.maximumCandidateFiles, max(0, progress.candidatesFound))
                    HStack {
                        Text(progress.phase)
                            .font(.headline)
                        Spacer()
                        Text("\(Int64(clamping: scanned), format: .byteCount(style: .file)) / \(Int64(clamping: progress.imageBytes), format: .byteCount(style: .file))")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    // Visual Sector Scan Progress Bar
                    let fraction = progress.imageBytes > 0 ? min(1.0, Double(scanned) / Double(progress.imageBytes)) : 0.0
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(LinearGradient(colors: [.orange, .red], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(8, geo.size.width * fraction))
                        }
                    }
                    .frame(height: 10)

                    HStack {
                        Text("LBA Scanning: Chunk boundary overlap 64 KiB")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("Candidates Found: \(candidates)")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(.blue)
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("\(Int(fraction * 100))% Scanned")
                            .font(.caption2)
                            .fontWeight(.semibold)
                    }
                } else {
                    ProgressView()
                }

                HStack {
                    Button("Cancel Recovery", action: cancel)
                        .buttonStyle(.bordered)
                        .disabled(cancelling)
                    Spacer()
                }
            }
        }
    }
}

// MARK: - Result Panel & Carved Candidates Gallery

private struct RecoveryResultPanel: View {
    let receipt: RecoveryReceipt
    let model: RecoveryModel

    private var gallery: RecoveryGalleryModel { model.gallery }
    private var complete: Bool {
        receipt.scanCompleted && !receipt.cancelled && receipt.sourceObservationUnchanged &&
            receipt.destinationObservationUnchanged && receipt.issue == nil
    }

    private var previewURL: Binding<URL?> {
        let shown = gallery.previewURL
        return Binding(
            get: { gallery.previewURL },
            set: { value in
                if value == nil, gallery.previewURL == shown { gallery.dismissPreview() }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            BentoCard(
                title: complete ? "Scan Complete" : "Partial Recovery Scan",
                subtitle: "\(receipt.candidateFiles) candidate files",
                systemImage: complete ? "checkmark.circle.fill" : "exclamationmark.triangle",
                badge: complete ? "Complete" : "Partial",
                badgeStyle: complete ? .emerald : .amber
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    if complete, let bytes = Int64(exactly: receipt.candidateBytes) {
                        Text("\(bytes, format: .byteCount(style: .file)) extracted")
                            .font(.headline)
                    } else {
                        Text("Recorded candidate bytes: \(receipt.candidateBytes.formatted())")
                            .font(.headline)
                    }
                    Text("Check each file before use. The scan can miss fragments and cannot recover the original file names or folders.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !receipt.sourceObservationUnchanged {
                        Text("The source could not be confirmed unchanged. Treat these results as incomplete.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if !receipt.destinationObservationUnchanged {
                        Text("The recorded counts do not confirm which candidates are still available. Choose a destination again before a new scan.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if let issue = receipt.issue {
                        Text(issue).font(.caption).foregroundStyle(.secondary)
                    } else if receipt.cancelled {
                        Text("The scan was cancelled. Completed files remain in the output folder.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    HStack(spacing: 12) {
                        Button("Open Recovery Folder", systemImage: "folder") {
                            Task { await model.revealResults(jobID: receipt.jobID) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canRevealResults)
                        .accessibilityIdentifier("recovery.open-results")

                        if complete && !gallery.candidates.isEmpty {
                            Button("Quick Look Preview", systemImage: "eye", action: gallery.previewSelection)
                                .buttonStyle(.bordered)
                                .keyboardShortcut(.space, modifiers: [])
                                .disabled(!gallery.canPreview)
                                .accessibilityIdentifier("recovery.quicklook-button")
                        }
                    }
                }
            }

            if complete && receipt.candidateFiles > 0 {
                CarvedCandidateGalleryCard(receipt: receipt, gallery: gallery)
            }
        }
        .quickLookPreview(previewURL)
        .onAppear {
            if complete && receipt.candidateFiles > 0 { gallery.show(jobID: receipt.jobID) }
        }
        .onDisappear { gallery.hide(jobID: receipt.jobID) }
    }
}

private struct CarvedCandidateGalleryCard: View {
    let receipt: RecoveryReceipt
    let gallery: RecoveryGalleryModel

    var body: some View {
        BentoCard(
            title: "Recovered Files",
            subtitle: gallery.isLoading ? "Checking output files…" :
                "Showing \(gallery.candidates.count) of \(receipt.candidateFiles) candidates",
            systemImage: "photo.stack",
            badge: "Up to 200",
            badgeStyle: gallery.candidates.isEmpty ? .neutral : .blue
        ) {
            VStack(alignment: .leading, spacing: 14) {
                if gallery.isLoading {
                    ProgressView("Checking the recorded files…").controlSize(.small)
                } else if let message = gallery.message {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                    Button("Check Again") { gallery.show(jobID: receipt.jobID) }
                        .disabled(gallery.isBusy)
                } else if !gallery.candidates.isEmpty {
                    HStack {
                        Text("Select a file, then press Space for Quick Look. Previews use a private temporary copy up to 16 MiB.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if gallery.isPreparingPreview { ProgressView().controlSize(.small) }
                        Button("Quick Look", systemImage: "eye", action: gallery.previewSelection)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!gallery.canPreview)
                            .accessibilityIdentifier("recovery.gallery.preview-action")
                    }
                    if gallery.selected?.canPreview == false {
                        Text("This file exceeds the preview limit. Open the recovery folder to inspect it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 12)], spacing: 12) {
                        ForEach(gallery.candidates) { candidate in
                            RecoveryCandidateCard(item: candidate, isSelected: gallery.selected == candidate) {
                                gallery.select(candidate)
                            }
                            .disabled(gallery.isBusy)
                        }
                    }
                } else {
                    Text("No verified previews available for this scan.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("recovery.gallery")
    }
}

private struct RecoveryCandidateCard: View {
    let item: RecoveryGallery.Candidate
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 5) {
                    Image(systemName: item.kind.recoveryIcon)
                        .font(.system(size: 26))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    Text(item.offsetHex).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 72)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                Text(item.fileName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    StatusBadgePill(title: item.kind.rawValue.uppercased(), style: item.kind.recoveryBadge)
                    Spacer()
                    Text(item.byteCount, format: .byteCount(style: .file))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03),
                        in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: isSelected ? 1.5 : 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityIdentifier("recovery.candidate.\(item.offsetHex)")
    }
}
