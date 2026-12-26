import SwiftUI
import TransferKit
import UniformTypeIdentifiers

struct StorageAnalysisView: View {
    @Bindable var model: StorageAnalysisModel
    var historicalKey: ActivityRecordKey?

    @State private var filterQuery: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                StorageAnalysisIntroduction()

                if let historicalKey, historicalKey.family == .analysis, historicalKey.runID != model.currentRunID {
                    Text("This Activity entry is historical. Any scan or report below belongs to the current app session, not that older entry. Historical reports are not restored here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("storageAnalysis.historical-focus")
                }

                if let runID = model.currentRunID {
                    HStack(spacing: 6) {
                        Image(systemName: "number.circle")
                            .foregroundStyle(.secondary)
                        Text("Current-session analysis: \(runID.uuidString)")
                            .font(.caption)
                            .monospaced()
                            .textSelection(.enabled)
                    }
                    .accessibilityIdentifier("storageAnalysis.current-run")
                }

                StorageAnalysisControls(model: model)

                if model.isRunning {
                    StorageScanProgress(progress: model.progress, cancelling: model.isCancelling, cancel: model.cancel)
                }

                if let report = model.report {
                    // Upgraded Summary Metrics Card
                    StorageScanSummary(report: report)

                    // Real-Time Search & Filter Bar
                    StorageAnalysisSearchBar(query: $filterQuery)

                    // Largest Files with Proportional Bars
                    StorageLargestFiles(
                        files: report.largestFiles,
                        totalBytes: report.totalBytes,
                        filter: filterQuery,
                        canReveal: model.canReveal,
                        reveal: model.reveal
                    )

                    // Largest Folders with Proportional Bars
                    StorageLargestFolders(
                        folders: report.largestFolders,
                        totalBytes: report.totalBytes,
                        filter: filterQuery
                    )

                    // Duplicate Groups
                    StorageDuplicateResults(
                        groups: report.duplicateGroups,
                        omittedGroups: report.omittedDuplicateGroups,
                        filter: filterQuery,
                        canReveal: model.canReveal,
                        reveal: model.reveal
                    )

                    if report.issueCount > 0 {
                        StorageScanIssues(issues: report.issues, count: report.issueCount)
                    }
                }

                if model.isRevealing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Checking the observed file before opening Finder…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let error = model.errorMessage {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("storageAnalysis.error")
                }
            }
            .padding(28)
            .frame(maxWidth: 1_000, alignment: .leading)
        }
        .navigationTitle("Storage Analysis")
        .fileImporter(
            isPresented: $model.isChoosingFolders,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: true,
            onCompletion: model.acceptFolders
        )
        .accessibilityIdentifier("storageAnalysis.view")
    }
}

// MARK: - Introduction Card

private struct StorageAnalysisIntroduction: View {
    var body: some View {
        GlassSurfaceCard(cornerRadius: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "chart.pie.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.purple, Color.indigo],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Visual Storage Analyzer")
                            .font(.title2)
                            .fontWeight(.bold)
                        Text("Inspect storage capacity breakdown across directory trees, calculate proportional consumption, and identify duplicate files via SHA-256 byte comparison.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("Symbolic links are skipped; hard-linked files count once. Scans remain strictly confined to the chosen filesystem and never delete or modify files.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Controls Card

private struct StorageAnalysisControls: View {
    @Bindable var model: StorageAnalysisModel

    var body: some View {
        BentoCard(
            title: "Scan Scope & Options",
            subtitle: "Select directories to scan",
            systemImage: "folder.badge.gearshape"
        ) {
            VStack(alignment: .leading, spacing: 14) {
                if model.roots.isEmpty {
                    Text("No folders selected")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.roots, id: \.absoluteString) { root in
                            HStack(spacing: 8) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(.blue)
                                Text(root.path)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }

                HStack(spacing: 12) {
                    Button("Choose Folders…") { model.isChoosingFolders = true }
                        .buttonStyle(.bordered)
                        .disabled(!model.canChooseFolders)
                        .accessibilityIdentifier("storageAnalysis.choose")

                    Button(action: model.start) {
                        Label("Analyze Storage", systemImage: "chart.bar.xaxis")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canAnalyze)
                    .accessibilityIdentifier("storageAnalysis.start")

                    Spacer()
                }

                Divider()

                HStack(spacing: 24) {
                    Toggle("Include hidden files and folders", isOn: $model.includeHidden)
                    Toggle("Check for duplicate files (SHA-256)", isOn: $model.findDuplicates)
                }
                .font(.subheadline)

                Text("Scans halt at 100,000 entries or 128 folder levels. Permission failures are listed; elevated access is never requested.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(model.isRunning || model.isRevealing || model.isClosing)
    }
}

// MARK: - Progress Panel

private struct StorageScanProgress: View {
    let progress: StorageAnalysisProgress?
    let cancelling: Bool
    let cancel: () -> Void

    var body: some View {
        BentoCard(
            title: cancelling ? "Cancelling Analysis…" : "Scanning Storage Hierarchy…",
            subtitle: "Traversing directories and calculating sizes",
            systemImage: "waveform.path.ecg"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let progress {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(progress.phase)
                                .font(.headline)
                            Spacer()
                            Text("\(progress.uniqueFiles) files · \(Int64(clamping: progress.bytes), format: .byteCount(style: .file))")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                        }

                        Text(progress.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)

                        ProgressView()
                            .tint(.purple)

                        Text("\(progress.hashedFiles) checksum comparisons evaluated")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView(cancelling ? "Finishing current read…" : "Analyzing…")
                }

                Button("Cancel Analysis", action: cancel)
                    .buttonStyle(.bordered)
                    .disabled(cancelling)
                    .accessibilityIdentifier("storageAnalysis.cancel")
            }
        }
        .accessibilityIdentifier("storageAnalysis.progress")
    }
}

// MARK: - Search Bar

private struct StorageAnalysisSearchBar: View {
    @Binding var query: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Filter files and folders by name or path…", text: $query)
                .textFieldStyle(.plain)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.35),
                            Color.white.opacity(0.10),
                            Color.clear,
                            Color.white.opacity(0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 2)
    }
}

// MARK: - Summary BentoCard Metrics

private struct StorageScanSummary: View {
    let report: StorageAnalysisReport

    var body: some View {
        BentoCard(
            title: report.partial ? "Partial Scan Results" : "Storage Analysis Summary",
            subtitle: "\(report.fileCount) distinct files analyzed",
            systemImage: "chart.pie",
            badge: report.partial ? "Partial" : "Complete",
            badgeStyle: report.partial ? .amber : .emerald
        ) {
            VStack(alignment: .leading, spacing: 14) {
                // Multi-Column Metric Pills
                HStack(spacing: 16) {
                    MetricBox(
                        title: "Logical Size",
                        value: ByteCountFormatter.string(fromByteCount: Int64(clamping: report.totalBytes), countStyle: .file),
                        subtitle: "\(report.fileCount) items"
                    )
                    MetricBox(
                        title: "Allocated Space",
                        value: ByteCountFormatter.string(fromByteCount: Int64(clamping: report.allocatedBytes), countStyle: .file),
                        subtitle: "On-disk extents"
                    )
                    MetricBox(
                        title: "Duplicate Groups",
                        value: "\(report.duplicateGroups.count)",
                        subtitle: "Identical files"
                    )
                }

                if report.cancelled {
                    Text("The scan was cancelled; these are the files inspected up to cancellation.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if report.reachedEntryLimit {
                    Text("The 100,000 entry limit was reached. Choose a smaller subdirectory for exhaustive results.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                HStack {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(report.skippedSymbolicLinks) symlinks skipped · \(report.skippedHardLinks) hard links deduped · \(report.overlappingRoots) overlapping paths merged")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct MetricBox: View {
    let title: String
    let value: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline)
                .fontWeight(.bold)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Largest Files with Proportional Bars

private struct StorageLargestFiles: View {
    let files: [StorageFile]
    let totalBytes: UInt64
    let filter: String
    let canReveal: Bool
    let reveal: (StorageFile) -> Void

    private var filteredFiles: [StorageFile] {
        if filter.isEmpty { return files }
        return files.filter {
            $0.url.lastPathComponent.localizedCaseInsensitiveContains(filter) ||
            $0.url.path.localizedCaseInsensitiveContains(filter)
        }
    }

    var body: some View {
        BentoCard(
            title: "Largest Files",
            subtitle: "Showing \(filteredFiles.count) of \(files.count) items with proportional size",
            systemImage: "doc.text.magnifyingglass"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if filteredFiles.isEmpty {
                    Text("No matching files found.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(filteredFiles) { file in
                            StorageFileRow(
                                file: file,
                                totalBytes: totalBytes,
                                canReveal: canReveal,
                                reveal: reveal
                            )
                            if file.id != filteredFiles.last?.id {
                                Divider().opacity(0.5)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct StorageFileRow: View {
    let file: StorageFile
    let totalBytes: UInt64
    let canReveal: Bool
    let reveal: (StorageFile) -> Void

    private var fraction: Double {
        totalBytes > 0 ? min(1.0, Double(file.bytes) / Double(totalBytes)) : 0.0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "doc.fill")
                    .font(.callout)
                    .foregroundStyle(.blue)

                VStack(alignment: .leading, spacing: 2) {
                    Text(file.url.lastPathComponent)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(file.url.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(Int64(clamping: file.bytes), format: .byteCount(style: .file))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                    Text(String(format: "%.1f%%", fraction * 100))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Button("Show in Finder") {
                    reveal(file)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canReveal)
                .accessibilityLabel("Show \(file.url.lastPathComponent) in Finder")
            }

            // Proportional Horizontal Bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.06))
                    Capsule()
                        .fill(LinearGradient(colors: [.blue, .cyan], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(height: 5)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Largest Folders with Proportional Bars

private struct StorageLargestFolders: View {
    let folders: [StorageFolder]
    let totalBytes: UInt64
    let filter: String

    private var filteredFolders: [StorageFolder] {
        if filter.isEmpty { return folders }
        return folders.filter { $0.url.path.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        BentoCard(
            title: "Largest Directories",
            subtitle: "Showing \(filteredFolders.count) of \(folders.count) folders",
            systemImage: "folder.fill"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if filteredFolders.isEmpty {
                    Text("No matching folders found.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(filteredFolders) { folder in
                            StorageFolderRow(folder: folder, totalBytes: totalBytes)
                            if folder.id != filteredFolders.last?.id {
                                Divider().opacity(0.5)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct StorageFolderRow: View {
    let folder: StorageFolder
    let totalBytes: UInt64

    private var fraction: Double {
        totalBytes > 0 ? min(1.0, Double(folder.bytes) / Double(totalBytes)) : 0.0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "folder.fill")
                    .font(.callout)
                    .foregroundStyle(.purple)

                Text(folder.url.path)
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(Int64(clamping: folder.bytes), format: .byteCount(style: .file))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                    Text(String(format: "%.1f%%", fraction * 100))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            // Proportional Horizontal Bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.06))
                    Capsule()
                        .fill(LinearGradient(colors: [.purple, .indigo], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(height: 5)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Duplicate Results

private struct StorageDuplicateResults: View {
    let groups: [StorageDuplicateGroup]
    let omittedGroups: Int
    let filter: String
    let canReveal: Bool
    let reveal: (StorageFile) -> Void

    var body: some View {
        BentoCard(
            title: "Duplicate Files for Review",
            subtitle: "\(groups.count) verified duplicate clusters",
            systemImage: "doc.on.doc"
        ) {
            LazyVStack(alignment: .leading, spacing: 14) {
                if groups.isEmpty {
                    Text("No duplicate file groups detected in scanned directories.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(groups) { group in
                        DisclosureGroup("\(group.files.count + group.omittedFiles) identical copies · \(Int64(clamping: group.bytesPerFile), format: .byteCount(style: .file)) each") {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(group.files) { file in
                                    StorageFileRow(
                                        file: file,
                                        totalBytes: group.bytesPerFile,
                                        canReveal: canReveal,
                                        reveal: reveal
                                    )
                                }
                                if group.omittedFiles > 0 {
                                    Text("\(group.omittedFiles) additional copies omitted; scan a narrower folder to inspect all paths.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.top, 8)
                        }
                    }
                }

                if omittedGroups > 0 {
                    Text("\(omittedGroups) additional groups omitted. Select a smaller scope to inspect them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("Review candidate paths before manually removing files in Finder. TernDrive never deletes files automatically.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Scan Issues

private struct StorageScanIssues: View {
    let issues: [StorageAnalysisIssue]
    let count: Int

    var body: some View {
        TechnicalTelemetryDisclosure(title: "\(count) Scan Issues & Permission Warnings") {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(issues) { issue in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.path)
                            .font(.caption)
                            .fontWeight(.medium)
                            .textSelection(.enabled)
                        Text(issue.message)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    Divider()
                }
            }
        }
    }
}
