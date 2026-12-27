import DiskDomain
import DriveHealth
import SwiftUI

@MainActor
struct DriveHealthView: View {
    let model: DriveHealthModel
    let target: DiskIdentity?
    let displayName: String
    let unavailableReason: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header & Action Card
                DriveHealthHeaderCard(
                    displayName: displayName,
                    target: target,
                    unavailableReason: model.blocksDiskOperations ? "Finish the volume test before inspecting health again." : unavailableReason,
                    isInspecting: model.isInspecting,
                    onInspect: {
                        if let target { model.inspect(target) }
                    }
                )

                if model.isInspecting {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Reading device health and controller telemetry…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.38),
                                        Color.white.opacity(0.12),
                                        Color.clear,
                                        Color.white.opacity(0.10)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1
                            )
                    )
                    .shadow(color: Color.black.opacity(0.06), radius: 8, x: 0, y: 3)
                }

                if let message = model.message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }

                if let report = model.report, report.target == target {
                    // Assessment Summary Card
                    DriveHealthSummaryCard(report: report)

                    if report.outcome == .reported {
                        // 2-Column Bento Grid for Visual Gauges
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 480), spacing: 16)], spacing: 16) {
                            TemperatureGaugeCard(temperatureCelsius: report.temperatureCelsius)
                            WearLevelCard(percentageUsed: report.percentageUsed, availableSparePercent: report.availableSparePercent)
                            PowerOnHoursCard(powerOnHours: report.powerOnHours, powerCycleCount: report.powerCycleCount)
                            StorageBenchmarkCard(model: model, report: report)
                        }
                    }

                    // Collapsible Technical Telemetry for Raw SMART Attributes
                    if !report.attributes.isEmpty {
                        TechnicalTelemetryDisclosure(title: "Vendor SMART Attributes (\(report.attributes.count) reported)") {
                            DriveHealthAttributesTable(attributes: report.attributes)
                        }
                    }

                    HStack {
                        Image(systemName: "clock")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("Observed: \(report.observedAt, format: .dateTime.year().month().day().hour().minute().second()) · Provider v\(report.providerVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                }
            }
            .padding(28)
            .frame(maxWidth: 960, alignment: .leading)
        }
        .navigationTitle("Drive Health")
        .onChange(of: target, initial: true) { _, selection in model.select(selection) }
        .onDisappear { model.cancelBenchmark() }
        .accessibilityIdentifier("drive-health.view")
    }
}

// MARK: - Header Card

private struct DriveHealthHeaderCard: View {
    let displayName: String
    let target: DiskIdentity?
    let unavailableReason: String?
    let isInspecting: Bool
    let onInspect: () -> Void

    var body: some View {
        GlassSurfaceCard(cornerRadius: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    Image(systemName: "heart.text.clipboard.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.pink, Color.red],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Drive Health & Telemetry")
                                .font(.title2)
                                .fontWeight(.bold)
                            Spacer()
                        }
                        Text(displayName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                        Text("Check controller temperature and lifetime counters. A separate file test measures read and write speeds.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if let unavailableReason {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text(unavailableReason)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Button(action: onInspect) {
                        Label("Inspect Health", systemImage: "stethoscope")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(target == nil || unavailableReason != nil || isInspecting)
                    .accessibilityIdentifier("drive-health.inspect")

                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Summary Card

private struct DriveHealthSummaryCard: View {
    let report: DriveHealthReport

    var summaryBadge: (title: String, style: StatusBadgeStyle) {
        switch report.outcome {
        case .unsupported:
            return ("Unsupported Interface", .neutral)
        case .unavailable:
            return ("Unavailable", .amber)
        case .reported:
            switch report.assessment {
            case .passed:
                if !report.hasHealthWarnings { return ("Self-Assessment Passed", .emerald) }
                return (String(localized: "Passed with Warnings"), .amber)
            case .failing:
                return ("Health Warning", .red)
            case .unknown:
                return ("Status Unknown", .neutral)
            }
        }
    }

    var body: some View {
        BentoCard(
            title: "Hardware Assessment",
            subtitle: "Reported by \(report.deviceProtocol.rawValue.uppercased()) controller",
            systemImage: "shield.checkerboard",
            badge: summaryBadge.title,
            badgeStyle: summaryBadge.style
        ) {
            VStack(alignment: .leading, spacing: 10) {
                switch report.outcome {
                case .unsupported:
                    HStack(spacing: 8) {
                        Image(systemName: "questionmark.circle")
                            .foregroundStyle(.secondary)
                        Text("This connection cannot provide a SMART assessment. Check whether the USB adapter or enclosure supports SMART.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                case .unavailable:
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(Color.orange)
                        Text("The provider or device did not return a complete health observation.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                case .reported:
                    switch report.assessment {
                    case .passed:
                        HStack(spacing: 8) {
                            Image(systemName: report.hasHealthWarnings ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(report.hasHealthWarnings ? Color.orange : Color.green)
                            Text("The controller reported a passing self-assessment at the last check. Keep your backups current.")
                                .font(.callout)
                        }
                    case .failing:
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Color.red)
                            Text("The controller reported a health problem. Back up important files before further use.")
                                .font(.callout)
                                .fontWeight(.medium)
                                .foregroundStyle(.red)
                        }
                    case .unknown:
                        HStack(spacing: 8) {
                            Image(systemName: "questionmark.circle")
                                .foregroundStyle(.secondary)
                            Text("The available data could not confirm the overall health of this drive.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                let warnings = report.displayWarnings
                if !warnings.isEmpty {
                    Divider().padding(.vertical, 2)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(warnings, id: \.self) { warning in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.circle")
                                    .font(.caption)
                                    .foregroundStyle(warning == .criticalWarning || warning == .enduranceExceeded ? Color.red : Color.orange)
                                Text(warning.message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Temperature Gauge Card

private struct TemperatureGaugeCard: View {
    let temperatureCelsius: Int?

    private var statusInfo: (label: String, color: Color, style: StatusBadgeStyle) {
        temperatureCelsius == nil ? ("Not Reported", .secondary, .neutral) : ("Reported", .blue, .blue)
    }

    private var normalizedProgress: Double {
        guard let temp = temperatureCelsius else { return 0.0 }
        // Map 20°C...80°C to 0.0...1.0
        let clamped = min(80, max(20, temp))
        return Double(clamped - 20) / 60.0
    }

    var body: some View {
        BentoCard(
            title: "Operating Temperature",
            subtitle: "Thermal controller telemetry",
            systemImage: "thermometer.medium",
            badge: statusInfo.label,
            badgeStyle: statusInfo.style
        ) {
            VStack(alignment: .center, spacing: 12) {
                if let temp = temperatureCelsius {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(temp)")
                            .font(.system(size: 38, weight: .bold, design: .rounded))
                            .foregroundStyle(statusInfo.color)
                        Text("°C")
                            .font(.title3)
                            .fontWeight(.medium)
                            .foregroundStyle(.secondary)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text("\(Int((Double(temp) * 9.0 / 5.0 + 32.0).rounded()))°F")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    // Visual Temperature Arc / Gradient Bar
                    GeometryReader { geo in
                        let width = geo.size.width
                        ZStack(alignment: .leading) {
                            // Background track
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                                .frame(height: 12)

                            // Multi-segment gradient fill
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [.blue, .cyan],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(14, width * normalizedProgress), height: 12)

                            // Pointer indicator circle
                            Circle()
                                .fill(Color.white)
                                .shadow(radius: 2)
                                .frame(width: 16, height: 16)
                                .offset(x: max(0, min(width - 16, width * normalizedProgress - 8)))
                        }
                    }
                    .frame(height: 16)

                    HStack {
                        Text("20°C")
                        Spacer()
                        Text("50°C")
                        Spacer()
                        Text("80°C")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "thermometer.slash")
                            .font(.title)
                            .foregroundStyle(.secondary)
                        Text("Temperature not reported")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
            }
            .padding(.top, 4)
        }
    }
}

// MARK: - Wear Level & Endurance Card

private struct WearLevelCard: View {
    let percentageUsed: UInt8?
    let availableSparePercent: UInt8?

    private var wearBadge: (label: String, style: StatusBadgeStyle) {
        guard let used = percentageUsed else { return ("Not Reported", .neutral) }
        return used >= 100 ? ("Endurance Used", .amber) : ("Reported", .blue)
    }

    var body: some View {
        BentoCard(
            title: "Endurance & Spares",
            subtitle: "Flash memory health",
            systemImage: "gauge.with.needle",
            badge: wearBadge.label,
            badgeStyle: wearBadge.style
        ) {
            HStack(spacing: 20) {
                // Circular Ring for Percentage Used
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.08), lineWidth: 9)
                        .frame(width: 72, height: 72)

                    if let used = percentageUsed {
                        let fraction = min(1.0, Double(used) / 100.0)
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(
                                used < 100 ? Color.blue : Color.orange,
                                style: StrokeStyle(lineWidth: 9, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .frame(width: 72, height: 72)

                        VStack(spacing: 1) {
                            Text("\(used)%")
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                            Text("used")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("N/A")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Available Spare")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let spare = availableSparePercent {
                            Text("\(spare)%")
                                .font(.headline)
                                .fontWeight(.semibold)
                        } else {
                            Text("Not reported")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text("The drive estimates how much of its rated endurance has been used. Remaining service life is unknown.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
        }
    }
}

// MARK: - Power On Hours & Lifetime Card

private struct PowerOnHoursCard: View {
    let powerOnHours: UInt64?
    let powerCycleCount: UInt64?

    private var uptimeFormatted: String {
        guard let hours = powerOnHours else { return "Not reported" }
        let days = hours / 24
        let remainingHours = hours % 24
        if days >= 365 {
            let years = Double(days) / 365.25
            return String(format: "%.1f years (%llu days)", years, days)
        } else if days > 0 {
            return "\(days) days, \(remainingHours) hrs"
        } else {
            return "\(hours) hours"
        }
    }

    var body: some View {
        BentoCard(
            title: "Power & Uptime",
            subtitle: "Lifetime operating metrics",
            systemImage: "clock.arrow.circlepath"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Total Power-On Time")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let hours = powerOnHours {
                            Text("\(hours, format: .number) hours")
                                .font(.title3)
                                .fontWeight(.semibold)
                            Text(uptimeFormatted)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Not reported")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Power Cycles")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let cycles = powerCycleCount {
                            Text("\(cycles, format: .number) cycles")
                                .font(.headline)
                                .fontWeight(.medium)
                        } else {
                            Text("Not reported")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
            }
            .padding(.top, 2)
        }
    }
}

// MARK: - Storage Benchmark

@MainActor
private struct StorageBenchmarkCard: View {
    let model: DriveHealthModel
    let report: DriveHealthReport

    private var badgeInfo: (title: String, style: StatusBadgeStyle) {
        if model.isCancellingBenchmark { return ("Stopping", .amber) }
        if model.isReviewingBenchmark { return ("Checking", .blue) }
        if model.isBenchmarking { return ("Sampling", .blue) }
        if model.benchmarkResult != nil { return ("Measured", .emerald) }
        if !model.canReviewBenchmark { return ("Unavailable", .neutral) }
        if !model.approvals.isEmpty { return ("Review", .amber) }
        return ("Optional", .neutral)
    }

    private var phaseDescription: String {
        if model.isCancellingBenchmark { return "Waiting for file access to finish…" }
        if model.isReviewingBenchmark { return "Checking mounted volumes…" }
        switch model.benchmarkProgress?.phase {
        case .preparing: return "Rechecking this volume…"
        case .writing: return "Writing the scratch file…"
        case .reading: return "Reading the same file…"
        case .completed, nil: return "Confirming the result…"
        }
    }

    var body: some View {
        BentoCard(
            title: "Storage Benchmark",
            subtitle: "Sequential file throughput",
            systemImage: "speedometer",
            badge: badgeInfo.title,
            badgeStyle: badgeInfo.style
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if model.blocksDiskOperations {
                    Text(phaseDescription)
                        .font(.callout)
                    if let progress = model.benchmarkProgress {
                        ProgressView(value: progress.fraction)
                            .accessibilityLabel("Storage sample progress")
                        let done = ByteCountFormatter.string(fromByteCount: Int64(clamping: progress.bytesProcessed), countStyle: .file)
                        let total = ByteCountFormatter.string(fromByteCount: Int64(clamping: progress.totalBytes), countStyle: .file)
                        Text("\(done) of \(total)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if progress.currentSpeedMBs > 0 {
                            Text(String(format: "%.1f MiB/s", progress.currentSpeedMBs))
                                .font(.headline.monospacedDigit())
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Button(role: .cancel) {
                        model.cancelBenchmark()
                    } label: {
                        Label("Stop", systemImage: "xmark.circle")
                    }
                    .disabled(model.isCancellingBenchmark)
                    .accessibilityIdentifier("drive-health.benchmark.stop")
                } else if !model.approvals.isEmpty {
                    Text("Choose a volume on this drive. The test creates a temporary file, writes 64 MiB, then reads it back. Stop other file operations first.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(model.approvals) { approval in
                        Divider()
                        Text(approval.target.mount.mountPath)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        Text(approval.target.mount.disk.bsdName)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Button("Write and Read 64 MiB", systemImage: "play.fill") {
                            model.startBenchmark(approval)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canReviewBenchmark)
                        .accessibilityLabel("Write and read 64 MiB on \(approval.target.mount.mountPath)")
                        .accessibilityIdentifier("drive-health.benchmark.confirm.\(approval.target.mount.disk.bsdName)")
                    }
                    Button("Cancel", role: .cancel) { model.cancelBenchmark() }
                        .accessibilityIdentifier("drive-health.benchmark.cancel-review")
                } else {
                    if let result = model.benchmarkResult, let target = model.measuredTarget,
                       target.physical == report.target, let write = result.sequentialWriteMBs {
                        Text(target.mount.mountPath)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                        LabeledContent("Write", value: String(format: "%.1f MiB/s", write))
                        LabeledContent("Read", value: String(format: "%.1f MiB/s", result.sequentialReadMBs))
                        Text("64 MiB each way · \(result.timestamp, format: .dateTime.hour().minute().second())")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("The file used F_NOCACHE. Drive and bridge caches can still affect measurements.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let message = model.benchmarkMessage {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("drive-health.benchmark.message")
                    } else if !model.canReviewBenchmark {
                        Text("A scratch test requires a passing health check without active warnings and an idle drive.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Review writable volumes on the selected drive before starting a 64 MiB file test.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Button("Review Volumes…", systemImage: "externaldrive") {
                        model.reviewBenchmark(for: report.target)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!model.canReviewBenchmark)
                    .accessibilityIdentifier("drive-health.benchmark.run")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Attributes Table

private struct DriveHealthAttributesTable: View {
    let attributes: [DriveHealthAttribute]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Raw vendor attribute values are uncalibrated and defined by the device manufacturer.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            ForEach(attributes) { attribute in
                HStack {
                    Text("\(attribute.identifier) · \(attribute.name)")
                        .font(.caption)
                        .textSelection(.enabled)
                    Spacer()
                    if let value = attribute.rawValue {
                        Text(value, format: .number)
                            .font(.caption)
                            .monospacedDigit()
                    }
                    if attribute.failure == .current {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .accessibilityLabel("Current attribute failure")
                    }
                }
                .padding(.vertical, 2)
                Divider()
            }
        }
    }
}

// MARK: - Warning String Helper

private extension DriveHealthWarning {
    var message: LocalizedStringResource {
        switch self {
        case .providerUnavailable: "The reviewed health provider is not installed or ready."
        case .bridgeUnsupported: "This drive or connection does not expose a supported SMART interface."
        case .deviceChanged: "The device changed during inspection. Refresh the drive and inspect it again."
        case .partialData: "Some health readings are incomplete or inconsistent."
        case .smartDisabled: "The drive reports SMART as disabled. TernDrive has not enabled it."
        case .noHealthData: "The drive did not provide health measurements."
        case .vendorSpecificAttributes: "ATA raw attributes require the drive vendor’s interpretation."
        case .historicalAttributeFailure: "The drive reports an attribute that crossed its threshold in the past."
        case .enduranceExceeded: "The drive reports that its estimated endurance has been consumed."
        case .criticalWarning: "The NVMe controller reports a critical health warning."
        }
    }
}
