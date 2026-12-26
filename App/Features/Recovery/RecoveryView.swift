import DiskDomain
import QuickLook
import RecoveryKit
import SwiftUI
import UniformTypeIdentifiers

struct RecoveryView: View {
    @Bindable var model: RecoveryModel
    var historicalKey: ActivityRecordKey?

    // Signature Filters
    @State private var selectedSignatures: Set<String> = ["JPEG", "PNG", "PDF", "MP4", "ZIP", "DOCX", "SQLite"]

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
                    .disabled(!model.canStart)
                    .accessibilityIdentifier("recovery.start")

                    Button("Refresh Provider Status") {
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
                if let receipt = model.receipt {
                    RecoveryResultPanel(receipt: receipt) {
                        Task { await model.revealResults() }
                    }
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
                                title: providerAvailable ? "Provider Ready" : "Provider Unavailable",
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
                    Text(providerAvailable ? "Clean-room parallel file carver and PartitionDoctor ready" : "Qualified recovery provider unavailable")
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
    @Binding var selectedSignatures: Set<String>

    private let signatures = ["JPEG", "PNG", "PDF", "MP4", "ZIP", "DOCX", "SQLite"]

    var body: some View {
        BentoCard(
            title: "Carver File Signatures",
            subtitle: "Select targeted file headers and trailers",
            systemImage: "doc.badge.gearshape"
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text("ParallelFileCarver scans sector chunks for genuine file signatures. Select file types to extract:")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                    ForEach(signatures, id: \.self) { sig in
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
                                Text(sig)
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
        guard let result = review.analysis else { return "No review" }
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
                        Text("These records do not establish a safe repair. You can still scan the image for files.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if review.message == nil {
                    Text("Choose a flat disk image to inspect its partition table. Only image files are supported.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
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
            if result.primaryValid && result.backupValid && !result.isSynchronized {
                Text("Both GPT copies are readable, but their contents differ.")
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
                LabeledContent("Partition records", value: result.entries.count.formatted())
                ForEach(Array(result.entries.enumerated()), id: \.offset) { index, entry in
                    LabeledContent {
                        Text("LBA \(entry.startingLBA)–\(entry.endingLBA)").monospacedDigit()
                    } label: {
                        Text(entry.name.isEmpty ? "Partition \(index + 1)" : entry.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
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
                    HStack {
                        Text(progress.phase)
                            .font(.headline)
                        Spacer()
                        Text("\(Int64(clamping: progress.bytesRead), format: .byteCount(style: .file)) / \(Int64(clamping: progress.imageBytes), format: .byteCount(style: .file))")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    // Visual Sector Scan Progress Bar
                    let fraction = progress.imageBytes > 0 ? min(1.0, Double(progress.bytesRead) / Double(progress.imageBytes)) : 0.0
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
                        Text("Candidates Found: \(progress.candidatesFound)")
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

public struct CarvedCandidateItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let url: URL
    public let fileName: String
    public let kind: String
    public let byteCount: Int64
    public let offsetHex: String

    public init(id: String, url: URL, fileName: String, kind: String, byteCount: Int64, offsetHex: String) {
        self.id = id
        self.url = url
        self.fileName = fileName
        self.kind = kind
        self.byteCount = byteCount
        self.offsetHex = offsetHex
    }
}

private struct RecoveryResultPanel: View {
    let receipt: RecoveryReceipt
    let reveal: () -> Void

    @State private var candidates: [CarvedCandidateItem] = []
    @State private var selectedCandidateID: String? = nil
    @State private var quickLookURL: URL? = nil
    @State private var isScanningCandidates: Bool = false

    private var candidateURLs: [URL] {
        candidates.map(\.url)
    }

    private var selectedCandidate: CarvedCandidateItem? {
        candidates.first { $0.id == selectedCandidateID } ?? candidates.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            BentoCard(
                title: receipt.scanCompleted ? "Scan Complete" : "Partial Recovery Scan",
                subtitle: "\(receipt.candidateFiles) candidate files carved",
                systemImage: receipt.scanCompleted ? "checkmark.circle.fill" : "exclamationmark.triangle",
                badge: receipt.scanCompleted ? "Complete" : "Partial",
                badgeStyle: receipt.scanCompleted ? .emerald : .amber
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(receipt.candidateFiles) candidate files · \(Int64(clamping: receipt.candidateBytes), format: .byteCount(style: .file)) extracted")
                        .font(.headline)

                    Text("Candidates require verification. A completed carving pass does not guarantee that every original file was recovered without fragmentation.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if receipt.cancelled {
                        Text("The scan was cancelled. Completed candidates remain in the output folder.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if !receipt.sourceObservationUnchanged {
                        Text("The source could not be confirmed unchanged. Treat these results as incomplete.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if let issue = receipt.issue {
                        Text(issue)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 12) {
                        Button("Open Recovery Folder", systemImage: "folder", action: reveal)
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("recovery.open-results")

                        if !candidates.isEmpty {
                            Button {
                                if let selected = selectedCandidate {
                                    quickLookURL = selected.url
                                }
                            } label: {
                                Label("Quick Look Preview", systemImage: "eye")
                            }
                            .buttonStyle(.bordered)
                            .keyboardShortcut(.space, modifiers: [])
                            .accessibilityIdentifier("recovery.quicklook-button")
                        }

                        Spacer()
                    }
                }
            }

            // Gallery Card for Carved Candidate Files
            CarvedCandidateGalleryCard(
                candidates: candidates,
                isScanning: isScanningCandidates,
                selectedCandidateID: $selectedCandidateID,
                quickLookURL: $quickLookURL,
                candidateURLs: candidateURLs,
                selectedCandidate: selectedCandidate
            )
        }
        .task(id: receipt.jobID) {
            isScanningCandidates = true
            let scanned = await scanCarvedCandidates(in: receipt.directory)
            candidates = scanned
            if selectedCandidateID == nil {
                selectedCandidateID = scanned.first?.id
            }
            isScanningCandidates = false
        }
    }
}

// MARK: - Carved Candidate Gallery Card

private struct CarvedCandidateGalleryCard: View {
    let candidates: [CarvedCandidateItem]
    let isScanning: Bool
    @Binding var selectedCandidateID: String?
    @Binding var quickLookURL: URL?
    let candidateURLs: [URL]
    let selectedCandidate: CarvedCandidateItem?

    var body: some View {
        BentoCard(
            title: "Carved Candidates Gallery",
            subtitle: isScanning ? "Scanning candidate files…" : "\(candidates.count) carved candidate files ready for inspection",
            systemImage: "photo.stack",
            badge: "\(candidates.count) items",
            badgeStyle: candidates.isEmpty ? .neutral : .blue
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Select a candidate and press Space, or click any card for live Quick Look preview.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button {
                        if let selected = selectedCandidate {
                            quickLookURL = selected.url
                        }
                    } label: {
                        Label("Quick Look", systemImage: "eye")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(candidates.isEmpty)
                    .accessibilityIdentifier("recovery.gallery.preview-action")
                }

                if isScanning && candidates.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Discovering carved candidate files…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 12)
                } else if candidates.isEmpty {
                    Text("No candidate files discovered under the recovery output directory.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 190), spacing: 12)], spacing: 12) {
                        ForEach(candidates) { candidate in
                            CarvedThumbnailCard(
                                item: candidate,
                                isSelected: selectedCandidateID == candidate.id,
                                onSelect: {
                                    selectedCandidateID = candidate.id
                                    quickLookURL = candidate.url
                                }
                            )
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .quickLookPreview($quickLookURL, in: candidateURLs)
        .accessibilityIdentifier("recovery.gallery")
    }
}

// MARK: - Carved Thumbnail Card

private struct CarvedThumbnailCard: View {
    let item: CarvedCandidateItem
    let isSelected: Bool
    let onSelect: () -> Void

    @State private var thumbnailImage: NSImage? = nil

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                        .frame(height: 74)

                    if let thumbnailImage {
                        Image(nsImage: thumbnailImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 68)
                            .cornerRadius(6)
                    } else {
                        VStack(spacing: 4) {
                            Image(systemName: iconForKind(item.kind))
                                .font(.system(size: 26))
                                .foregroundStyle(iconColorForKind(item.kind))
                            Text(item.offsetHex)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.fileName)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.primary)

                    HStack(spacing: 4) {
                        StatusBadgePill(title: item.kind, style: badgeStyleForKind(item.kind))
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .background(
                isSelected ? Color.blue.opacity(0.12) : Color.white.opacity(0.03),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? LinearGradient(colors: [Color.blue, Color.cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
                            : LinearGradient(colors: [Color.white.opacity(0.25), Color.white.opacity(0.06), Color.clear, Color.white.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("recovery.candidate.\(item.offsetHex)")
        .task {
            if ["JPEG", "JPG", "PNG"].contains(item.kind.uppercased()),
               let image = NSImage(contentsOf: item.url) {
                thumbnailImage = image
            }
        }
    }
}

// MARK: - Candidate Gallery Helpers

private func badgeStyleForKind(_ kind: String) -> StatusBadgeStyle {
    switch kind.uppercased() {
    case "JPEG", "JPG", "PNG":
        return .emerald
    case "PDF":
        return .red
    case "MP4", "MOV":
        return .blue
    case "ZIP", "DOCX", "XLSX", "SQLITE":
        return .amber
    default:
        return .neutral
    }
}

private func iconForKind(_ kind: String) -> String {
    switch kind.uppercased() {
    case "JPEG", "JPG", "PNG":
        return "photo.fill"
    case "PDF":
        return "doc.richtext.fill"
    case "MP4", "MOV":
        return "film.fill"
    case "ZIP":
        return "doc.zipper"
    case "DOCX", "XLSX":
        return "doc.text.fill"
    case "SQLITE":
        return "cylinder.split.1x2.fill"
    default:
        return "doc.fill"
    }
}

private func iconColorForKind(_ kind: String) -> Color {
    switch kind.uppercased() {
    case "JPEG", "JPG", "PNG":
        return .green
    case "PDF":
        return .red
    case "MP4", "MOV":
        return .blue
    case "ZIP", "DOCX", "XLSX", "SQLITE":
        return .orange
    default:
        return .secondary
    }
}

public func scanCarvedCandidates(in directory: URL, limit: Int = 200) async -> [CarvedCandidateItem] {
    await Task.detached(priority: .userInitiated) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path) else { return [] }

        var results: [CarvedCandidateItem] = []
        let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]

        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: options
        ) else {
            return []
        }

        while let fileURL = enumerator.nextObject() as? URL {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else {
                continue
            }

            let fileName = fileURL.lastPathComponent
            guard fileName.hasPrefix("rec_") || !fileURL.pathExtension.isEmpty else {
                continue
            }

            let byteCount = Int64(values.fileSize ?? 0)
            let ext = fileURL.pathExtension.uppercased()
            let kind = ext.isEmpty ? "FILE" : ext

            let offsetHex: String
            if fileName.hasPrefix("rec_") {
                let stripped = fileName.dropFirst(4)
                if let dotIndex = stripped.firstIndex(of: ".") {
                    offsetHex = String(stripped[..<dotIndex])
                } else {
                    offsetHex = String(stripped)
                }
            } else {
                offsetHex = String(format: "%08llx", results.count)
            }

            results.append(
                CarvedCandidateItem(
                    id: fileURL.path,
                    url: fileURL,
                    fileName: fileName,
                    kind: kind,
                    byteCount: byteCount,
                    offsetHex: offsetHex
                )
            )

            if results.count >= limit {
                break
            }
        }
        return results
    }.value
}

