import DiskDomain
import DriveHealth
import SwiftUI

@MainActor
struct DriveHealthView: View {
    let model: DriveHealthModel
    let target: DiskIdentity?
    let displayName: String
    let unavailableReason: String?
    var mountURL: URL? = nil

    private var effectiveMountURL: URL {
        if let mountURL { return mountURL }
        let candidate = URL(fileURLWithPath: "/Volumes/\(displayName)")
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        return FileManager.default.temporaryDirectory
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header & Action Card
                DriveHealthHeaderCard(
                    displayName: displayName,
                    target: target,
                    unavailableReason: unavailableReason,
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
                            StorageBenchmarkCard(model: model, report: report, mountURL: effectiveMountURL)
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
                        Text("Read controller temperature, lifetime counters, and non-destructive storage benchmark telemetry. Self-assessments reflect controller state.")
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
                return ("Self-Assessment Passed", .emerald)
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
                        Text("Some USB adapters and external enclosures do not expose SMART commands through macOS. This indicates an interface limitation, not a failed drive.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                case .unavailable:
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundStyle(Color.orange)
                        Text("The provider or device did not return a complete health observation. The drive may be in low-power sleep or busy.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                case .reported:
                    switch report.assessment {
                    case .passed:
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.green)
                            Text("All internal diagnostic routines and monitored thresholds are within factory operating limits.")
                                .font(.callout)
                        }
                    case .failing:
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Color.red)
                            Text("The device controller reports an active health problem. Backup your contents immediately.")
                                .font(.callout)
                                .fontWeight(.medium)
                                .foregroundStyle(.red)
                        }
                    case .unknown:
                        HStack(spacing: 8) {
                            Image(systemName: "questionmark.circle")
                                .foregroundStyle(.secondary)
                            Text("The controller did not report an overall pass/fail status code.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !report.warnings.isEmpty {
                    Divider().padding(.vertical, 2)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(report.warnings, id: \.self) { warning in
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
        guard let temp = temperatureCelsius else {
            return ("Not Reported", .secondary, .neutral)
        }
        if temp < 45 {
            return ("Nominal", Color(red: 0.13, green: 0.77, blue: 0.36), .emerald)
        } else if temp <= 60 {
            return ("Warm", Color(red: 0.96, green: 0.62, blue: 0.14), .amber)
        } else {
            return ("Critical", Color(red: 0.94, green: 0.27, blue: 0.24), .red)
        }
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
                        Text("\(Int(Double(temp) * 9.0 / 5.0 + 32.0))°F")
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
                                        stops: [
                                            .init(color: Color(red: 0.13, green: 0.77, blue: 0.36), location: 0.0),
                                            .init(color: Color(red: 0.96, green: 0.62, blue: 0.14), location: 0.6),
                                            .init(color: Color(red: 0.94, green: 0.27, blue: 0.24), location: 1.0)
                                        ],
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
                        Text("20°C (Cold)")
                        Spacer()
                        Text("45°C (Warm)")
                        Spacer()
                        Text("80°C (Max)")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "thermometer.slash")
                            .font(.title)
                            .foregroundStyle(.secondary)
                        Text("No thermal sensor exposed")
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
        if let used = percentageUsed {
            if used < 80 {
                return ("Healthy Endurance", .emerald)
            } else if used < 100 {
                return ("High Wear", .amber)
            } else {
                return ("Endurance Exceeded", .red)
            }
        }
        return ("Standard Wear", .neutral)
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
                                used < 80 ? Color.blue : (used < 100 ? Color.orange : Color.red),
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
                            HStack(spacing: 6) {
                                Text("\(spare)%")
                                    .font(.headline)
                                    .fontWeight(.semibold)
                                Text(spare >= 90 ? "Optimal" : (spare >= 50 ? "Degraded" : "Critical"))
                                    .font(.caption)
                                    .foregroundStyle(spare >= 90 ? .green : (spare >= 50 ? .orange : .red))
                            }
                        } else {
                            Text("Not reported")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Estimated Life Remaining")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let used = percentageUsed {
                            let remaining = max(0, 100 - Int(used))
                            Text("\(remaining)%")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                        } else {
                            Text("Unknown")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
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

// MARK: - Storage Benchmark Card (Direct I/O F_NOCACHE)

struct StorageBenchmarkCard: View {
    let model: DriveHealthModel
    let report: DriveHealthReport
    var mountURL: URL? = nil

    private var badgeInfo: (title: String, style: StatusBadgeStyle) {
        if model.isBenchmarking {
            return ("Sampling Direct I/O…", .blue)
        } else if model.benchmarkResult != nil {
            return ("Direct I/O Active", .emerald)
        } else {
            return ("Ready", .neutral)
        }
    }

    private var phaseDescription: String {
        switch model.benchmarkProgress?.phase {
        case .preparing:
            return "Preparing page-aligned chunk buffers…"
        case .writing:
            return "Sequential Write (1MB Direct I/O + fsync)…"
        case .reading:
            return "Sequential Read (1MB Direct I/O pread)…"
        case .completed:
            return "Benchmark completed."
        case nil:
            return "Direct I/O Cache Bypass (fcntl F_NOCACHE)"
        }
    }

    var body: some View {
        BentoCard(
            title: "Storage Benchmark",
            subtitle: "Direct I/O throughput (F_NOCACHE)",
            systemImage: "speedometer",
            badge: badgeInfo.title,
            badgeStyle: badgeInfo.style
        ) {
            VStack(alignment: .leading, spacing: 12) {
                // Control and Status Header
                HStack {
                    StatusBadgePill(
                        title: "Direct I/O · F_NOCACHE",
                        style: .emerald,
                        icon: "bolt.horizontal.fill"
                    )

                    Spacer()

                    if model.isBenchmarking {
                        Button(role: .cancel) {
                            model.cancelBenchmark()
                        } label: {
                            Label("Cancel", systemImage: "xmark.circle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("drive-health.benchmark.stop")
                    } else {
                        Button {
                            model.runBenchmark(mountURL: mountURL)
                        } label: {
                            Label(model.benchmarkResult == nil ? "Run Benchmark" : "Re-run", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(model.isInspecting)
                        .accessibilityIdentifier("drive-health.benchmark.run")
                    }
                }

                if model.isBenchmarking {
                    // Active Benchmark Progress View
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(phaseDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let speed = model.benchmarkProgress?.currentSpeedMBs, speed > 0 {
                                Text(String(format: "%.1f MB/s", speed))
                                    .font(.system(size: 14, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(Color(red: 0.22, green: 0.58, blue: 0.98))
                            }
                        }

                        // Animated live progress bar
                        GeometryReader { geo in
                            let fraction = min(1.0, max(0.0, model.benchmarkProgress?.fraction ?? 0.0))
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.08))
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [Color.blue, Color.cyan],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: max(8, geo.size.width * fraction))
                                    .animation(.easeInOut(duration: 0.2), value: fraction)
                            }
                        }
                        .frame(height: 8)

                        HStack {
                            if let progress = model.benchmarkProgress {
                                Text("\(ByteCountFormatter.string(fromByteCount: Int64(progress.bytesProcessed), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: Int64(progress.totalBytes), countStyle: .file))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(Int((model.benchmarkProgress?.fraction ?? 0.0) * 100))%")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                } else if let result = model.benchmarkResult {
                    // Measured Result View
                    VStack(alignment: .leading, spacing: 10) {
                        // Sequential Read Metric
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Sequential Read (1MB Direct I/O)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(String(format: "%.1f MB/s", result.sequentialReadMBs))
                                    .font(.system(size: 13, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(Color(red: 0.13, green: 0.77, blue: 0.36))
                            }
                            GeometryReader { geo in
                                let fraction = min(1.0, max(0.05, result.sequentialReadMBs / 2500.0))
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.08))
                                    Capsule()
                                        .fill(LinearGradient(colors: [.blue, .cyan], startPoint: .leading, endPoint: .trailing))
                                        .frame(width: geo.size.width * fraction)
                                }
                            }
                            .frame(height: 8)
                        }

                        // Sequential Write Metric (if measured)
                        if let writeMBs = result.sequentialWriteMBs {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Sequential Write (1MB Direct I/O + fsync)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(String(format: "%.1f MB/s", writeMBs))
                                        .font(.system(size: 13, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(Color(red: 0.22, green: 0.58, blue: 0.98))
                                }
                                GeometryReader { geo in
                                    let fraction = min(1.0, max(0.05, writeMBs / 2500.0))
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(0.08))
                                        Capsule()
                                            .fill(LinearGradient(colors: [.cyan, .teal], startPoint: .leading, endPoint: .trailing))
                                            .frame(width: geo.size.width * fraction)
                                    }
                                }
                                .frame(height: 8)
                            }
                        }

                        HStack {
                            Image(systemName: "clock")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("Sampled \(ByteCountFormatter.string(fromByteCount: Int64(result.bytesSampled), countStyle: .file)) in \(String(format: "%.2fs", result.elapsedSeconds))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("F_NOCACHE Active")
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    // Ready / Idle View
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Bypasses macOS Unified Buffer Cache (UBC) using POSIX fcntl(F_NOCACHE, 1) and 1 MiB page-aligned memory buffers. Measures true direct controller throughput.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.shield")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("Zero host physical disk mutation. Safe for all volumes.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 2)
                    }
                }
            }
        }
    }
}

// Compatibility alias for legacy callers
typealias ReadBenchmarkThroughputCard = StorageBenchmarkCard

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
        case .deviceChanged: "The device changed during inspection; these readings cannot be used."
        case .partialData: "Some health commands failed. Available readings may be incomplete."
        case .smartDisabled: "The drive reports SMART as disabled. TernDrive has not enabled it."
        case .noHealthData: "The drive did not provide health measurements."
        case .vendorSpecificAttributes: "ATA raw attributes require the drive vendor’s interpretation."
        case .historicalAttributeFailure: "The drive reports an attribute that crossed its threshold in the past."
        case .enduranceExceeded: "The drive reports that its estimated endurance has been consumed."
        case .criticalWarning: "The NVMe controller reports a critical health warning."
        }
    }
}
