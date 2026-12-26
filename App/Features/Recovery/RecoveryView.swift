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
                PartitionDoctorCard(sourceImage: model.sourceImage)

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
                        Text("Scan flat disk images for orphaned file candidates and analyze GPT/MBR partition tables. Recovery operates in read-only mode and never mutates the source.")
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
        BentoCard(title: "Read-Only Disk Image", subtitle: "Flat byte-for-byte image file", systemImage: "opticaldisc") {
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

struct PartitionDoctorCard: View {
    let sourceImage: URL?
    var deviceName: String? = nil
    var allowRepair: Bool = true

    @State private var analysis: PartitionDoctor.GPTAnalysis?
    @State private var isAnalyzing = false
    @State private var isRepairing = false
    @State private var statusMessage: String?
    @State private var isErrorMessage = false

    private var badgeTitle: String {
        guard sourceImage != nil else { return "Standby" }
        if isAnalyzing { return "Analyzing…" }
        guard let analysis else { return "No Table" }
        if analysis.isRepairable { return "Repairable" }
        if analysis.isSynchronized { return "Synchronized" }
        return "Corrupted"
    }

    private var badgeStyle: StatusBadgeStyle {
        guard sourceImage != nil else { return .neutral }
        if isAnalyzing { return .blue }
        guard let analysis else { return .neutral }
        if analysis.isRepairable { return .amber }
        if analysis.isSynchronized { return .emerald }
        return .amber
    }

    var body: some View {
        BentoCard(
            title: "PartitionDoctor Diagnostic",
            subtitle: deviceName.map { "\($0) · MBR / GPT Header & Backup Integrity" } ?? "MBR / GPT Header & Backup Table Integrity",
            systemImage: "stethoscope",
            badge: badgeTitle,
            badgeStyle: badgeStyle
        ) {
            VStack(alignment: .leading, spacing: 14) {
                if let sourceImage {
                    if isAnalyzing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Inspecting LBA 0 (MBR), Primary GPT, and Backup GPT tables…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else if let analysis {
                        // 1. Live Status Badge Pills
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 220), spacing: 8)], spacing: 8) {
                            StatusBadgePill(
                                title: "MBR: \(analysis.mbrStatus.rawValue)",
                                style: analysis.mbrStatus == .validProtective ? .emerald : (analysis.mbrStatus == .hybrid ? .amber : .neutral)
                            )
                            StatusBadgePill(
                                title: analysis.primaryValid ? "Primary: Valid (CRC OK)" : "Primary: Corrupted",
                                style: analysis.primaryValid ? .emerald : .red
                            )
                            StatusBadgePill(
                                title: analysis.backupValid ? "Backup: Valid (CRC OK)" : "Backup: Corrupted",
                                style: analysis.backupValid ? .emerald : .red
                            )
                            StatusBadgePill(
                                title: analysis.isSynchronized ? "Synchronized" : "Desynchronized",
                                style: analysis.isSynchronized ? .emerald : .amber
                            )
                        }

                        // 2. Dual Table Telemetry
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Circle().fill(analysis.primaryValid ? Color.green : Color.red).frame(width: 8, height: 8)
                                    Text("Primary GPT (LBA 1)")
                                        .font(.caption.bold())
                                }
                                Text("Signature: \(analysis.primaryHeader?.signature ?? "EFI PART (Corrupt)")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text("Header CRC32: \(analysis.primaryHeader != nil ? "Valid" : "Invalid")")
                                    .font(.caption2)
                                    .foregroundStyle(analysis.primaryValid ? Color.secondary : Color.red)
                                if let primary = analysis.primaryHeader {
                                    Text("Entries CRC: \(String(format: "0x%08X", primary.entriesCRC))")
                                        .font(.caption2)
                                        .monospaced()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Circle().fill(analysis.backupValid ? Color.green : Color.red).frame(width: 8, height: 8)
                                    Text("Backup GPT (LBA End)")
                                        .font(.caption.bold())
                                }
                                Text("Signature: \(analysis.backupHeader?.signature ?? "EFI PART (Corrupt)")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text("Header CRC32: \(analysis.backupValid ? "Valid" : "Invalid")")
                                    .font(.caption2)
                                    .foregroundStyle(analysis.backupValid ? Color.secondary : Color.red)
                                if let backup = analysis.backupHeader {
                                    Text("Entries CRC: \(String(format: "0x%08X", backup.entriesCRC))")
                                        .font(.caption2)
                                        .monospaced()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }

                        // 3. Partition Table List
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Partition Records (\(analysis.entries.count))")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)

                            if analysis.entries.isEmpty {
                                Text("No active GPT partition records found in parsed tables.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(Array(analysis.entries.enumerated()), id: \.offset) { _, entry in
                                    HStack(spacing: 8) {
                                        Image(systemName: "internaldrive")
                                            .font(.caption)
                                            .foregroundStyle(.blue)
                                        Text(entry.name.isEmpty ? "Basic Data Partition" : entry.name)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                        Spacer()
                                        Text("LBA \(entry.startingLBA)–\(entry.endingLBA)")
                                            .font(.caption2)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(entry.sectorCount * 512), countStyle: .file))
                                            .font(.caption2.bold())
                                            .monospacedDigit()
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                            }
                        }

                        // 4. Interactive 1-Click Repair Action
                        if analysis.isRepairable {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "wrench.and.screwdriver.fill")
                                        .foregroundStyle(.orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Partition Table Desynchronization Detected")
                                            .font(.caption.bold())
                                            .foregroundStyle(.orange)
                                        Text(
                                            !analysis.primaryValid && analysis.backupValid
                                                ? "Primary GPT header is corrupted. The backup partition table at LBA End is intact and can restore primary partition geometries."
                                                : "Backup GPT header is corrupted or missing. The primary partition table at LBA 1 is intact and can rebuild the backup table."
                                        )
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    }
                                }

                                HStack(spacing: 12) {
                                    if allowRepair {
                                        Button {
                                            Task { await performRepair() }
                                        } label: {
                                            Label(
                                                !analysis.primaryValid && analysis.backupValid
                                                    ? "1-Click Restore Primary GPT from Backup"
                                                    : "1-Click Rebuild Backup GPT from Primary",
                                                systemImage: "bolt.shield.fill"
                                            )
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.orange)
                                        .disabled(isRepairing)
                                        .accessibilityIdentifier("recovery.partition-repair")

                                        if isRepairing {
                                            HStack(spacing: 6) {
                                                ProgressView().controlSize(.small)
                                                Text("Writing in-place sector repair and verifying CRC32…")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    } else {
                                        HStack(spacing: 6) {
                                            Image(systemName: "lock.shield.fill")
                                                .foregroundStyle(.orange)
                                            Text("Protected disk: in-place repair disabled to protect system storage.")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.orange.opacity(0.3), lineWidth: 1)
                            )
                        }

                        // 5. Status / Confirmation Message
                        if let statusMessage {
                            HStack(spacing: 6) {
                                Image(systemName: isErrorMessage ? "xmark.circle.fill" : "checkmark.circle.fill")
                                    .foregroundStyle(isErrorMessage ? Color.red : Color.green)
                                Text(statusMessage)
                                    .font(.caption)
                                    .foregroundStyle(isErrorMessage ? Color.red : Color.green)
                            }
                            .accessibilityIdentifier("recovery.partition-repair-status")
                        }

                        // Re-verify Action
                        HStack {
                            Spacer()
                            Button {
                                Task { await analyzeTarget() }
                            } label: {
                                Label("Re-verify Partition Table", systemImage: "arrow.clockwise")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .disabled(isAnalyzing || isRepairing)
                        }
                    } else {
                        Text("PartitionDoctor could not read a recognized GPT or MBR structure from this source.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    // Standby State
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Select a disk image above to run dynamic PartitionDoctor diagnostics.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 12) {
                            HStack(spacing: 6) {
                                Circle().fill(Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                                Text("LBA 0 MBR: Standby")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 6) {
                                Circle().fill(Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                                Text("Primary GPT: Standby")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 6) {
                                Circle().fill(Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                                Text("Backup GPT: Standby")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(8)
                        .background(Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
        .task(id: sourceImage) {
            await analyzeTarget()
        }
    }

    private func analyzeTarget() async {
        guard let sourceImage else {
            analysis = nil
            statusMessage = nil
            return
        }
        isAnalyzing = true
        statusMessage = nil
        isErrorMessage = false
        do {
            let result = try PartitionDoctor.analyze(fileURL: sourceImage)
            analysis = result
        } catch {
            analysis = nil
            statusMessage = "Partition analysis: \(error.localizedDescription)"
            isErrorMessage = true
        }
        isAnalyzing = false
    }

    private func performRepair() async {
        guard let sourceImage, let current = analysis, current.isRepairable else { return }
        isRepairing = true
        statusMessage = nil
        isErrorMessage = false
        do {
            let updated = try PartitionDoctor.repair(fileURL: sourceImage)
            analysis = updated
            statusMessage = "Partition table successfully repaired in-place and verified (CRC32 OK)."
            isErrorMessage = false
        } catch {
            statusMessage = "Partition repair failed: \(error.localizedDescription)"
            isErrorMessage = true
        }
        isRepairing = false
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

