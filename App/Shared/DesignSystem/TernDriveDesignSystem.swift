import SwiftUI
import DiskDomain
import OperationContracts

// MARK: - Status Badge Style & Pill

public enum StatusBadgeStyle: Sendable, Equatable {
    case emerald
    case amber
    case blue
    case neutral
    case red

    public var foregroundColor: Color {
        switch self {
        case .emerald: Color(red: 0.13, green: 0.77, blue: 0.36)
        case .amber: Color(red: 0.96, green: 0.62, blue: 0.14)
        case .blue: Color(red: 0.22, green: 0.58, blue: 0.98)
        case .neutral: Color.secondary
        case .red: Color(red: 0.94, green: 0.27, blue: 0.24)
        }
    }

    public var backgroundColor: Color {
        foregroundColor.opacity(0.14)
    }

    public var borderColor: Color {
        foregroundColor.opacity(0.32)
    }
}

public struct StatusBadgePill: View {
    public let title: String
    public let style: StatusBadgeStyle
    public var icon: String?

    public init(title: String, style: StatusBadgeStyle, icon: String? = nil) {
        self.title = title
        self.style = style
        self.icon = icon
    }

    public var body: some View {
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
            } else {
                Circle()
                    .fill(style.foregroundColor)
                    .frame(width: 6, height: 6)
            }
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .lineLimit(1)
        }
        .foregroundStyle(style.foregroundColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(style.backgroundColor, in: Capsule())
        .overlay(Capsule().strokeBorder(style.borderColor, lineWidth: 0.8))
    }
}

// MARK: - Filesystem Badge View

public struct FilesystemBadgeView: View {
    public let kind: FilesystemKind?

    public init(kind: FilesystemKind?) {
        self.kind = kind
    }

    public var labelText: String {
        switch kind {
        case .ntfs: "NTFS"
        case .apfs, .apfsCaseSensitive, .apfsEncrypted: "APFS"
        case .exfat: "exFAT"
        case .fat32: "FAT32"
        case .fat12: "FAT12"
        case .fat16: "FAT16"
        case .hfsPlusJournaled, .hfsPlusCaseSensitive: "HFS+"
        case .ext4: "ext4"
        case .ext2: "ext2"
        case .ext3: "ext3"
        case .btrfs: "Btrfs"
        case .bitlocker: "BitLocker"
        case .other, .unknown, nil: "Disk"
        }
    }

    public var badgeColor: Color {
        switch kind {
        case .ntfs: Color(red: 0.12, green: 0.38, blue: 0.78)
        case .apfs, .apfsCaseSensitive, .apfsEncrypted: Color(red: 0.38, green: 0.42, blue: 0.50)
        case .exfat: Color(red: 0.08, green: 0.55, blue: 0.52)
        case .fat32, .fat12, .fat16: Color(red: 0.10, green: 0.60, blue: 0.45)
        case .hfsPlusJournaled, .hfsPlusCaseSensitive: Color(red: 0.42, green: 0.35, blue: 0.60)
        case .ext2, .ext3, .ext4: Color(red: 0.50, green: 0.25, blue: 0.65)
        case .btrfs: Color(red: 0.35, green: 0.20, blue: 0.55)
        case .bitlocker: Color(red: 0.65, green: 0.38, blue: 0.10)
        case .other, .unknown, nil: Color.secondary
        }
    }

    public var body: some View {
        Text(verbatim: labelText)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(badgeColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(badgeColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(badgeColor.opacity(0.3), lineWidth: 0.8))
    }
}

// MARK: - Segmented Capacity Bar

public struct SegmentedCapacityBar: View {
    public let usedBytes: Int64
    public let totalBytes: Int64
    public let reservedBytes: Int64
    public var barHeight: CGFloat = 10
    public var showLegend: Bool = true

    public init(usedBytes: Int64, totalBytes: Int64, reservedBytes: Int64 = 0, barHeight: CGFloat = 10, showLegend: Bool = true) {
        self.usedBytes = max(0, usedBytes)
        self.totalBytes = max(0, totalBytes)
        self.reservedBytes = max(0, reservedBytes)
        self.barHeight = barHeight
        self.showLegend = showLegend
    }

    private var availableBytes: Int64 {
        max(0, totalBytes - usedBytes - reservedBytes)
    }

    private var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, Double(usedBytes) / Double(totalBytes))
    }

    private var reservedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0 - usedFraction, Double(reservedBytes) / Double(totalBytes))
    }

    private var availableFraction: Double {
        max(0, 1.0 - usedFraction - reservedFraction)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let width = geo.size.width
                HStack(spacing: 2) {
                    if totalBytes > 0 {
                        if usedFraction > 0.001 {
                            RoundedRectangle(cornerRadius: barHeight / 2, style: .continuous)
                                .fill(LinearGradient(colors: [Color.blue, Color.cyan], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(4, width * usedFraction - (reservedFraction > 0.001 ? 2 : 0)))
                        }
                        if reservedFraction > 0.001 {
                            RoundedRectangle(cornerRadius: barHeight / 2, style: .continuous)
                                .fill(Color.purple.opacity(0.85))
                                .frame(width: max(4, width * reservedFraction - 2))
                        }
                        if availableFraction > 0.001 {
                            RoundedRectangle(cornerRadius: barHeight / 2, style: .continuous)
                                .fill(Color.primary.opacity(0.10))
                        }
                    } else {
                        RoundedRectangle(cornerRadius: barHeight / 2, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    }
                }
            }
            .frame(height: barHeight)
            .clipShape(Capsule())

            if showLegend && totalBytes > 0 {
                HStack(spacing: 12) {
                    CapacityLegendItem(color: Color.blue, label: "Used: \(ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file)) (\(Int(usedFraction * 100))%)")
                    if reservedBytes > 0 {
                        CapacityLegendItem(color: Color.purple, label: "System: \(ByteCountFormatter.string(fromByteCount: reservedBytes, countStyle: .file))")
                    }
                    CapacityLegendItem(color: Color.secondary.opacity(0.6), label: "Free: \(ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file))")
                    Spacer()
                    Text("Total: \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .font(.caption2)
            }
        }
    }
}

private struct CapacityLegendItem: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Glass Surface Card

public struct GlassSurfaceCard<Content: View>: View {
    public let cornerRadius: CGFloat
    @ViewBuilder public let content: () -> Content

    public init(cornerRadius: CGFloat = 16, @ViewBuilder content: @escaping () -> Content) {
        self.cornerRadius = cornerRadius
        self.content = content
    }

    public var body: some View {
        content()
            .padding(18)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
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
            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}

// MARK: - Bento Card

public struct BentoCard<Content: View>: View {
    public let title: String?
    public let subtitle: String?
    public let icon: String?
    public let systemImage: String?
    public let badge: String?
    public let badgeStyle: StatusBadgeStyle?
    @ViewBuilder public let content: () -> Content

    public init(
        title: String? = nil,
        subtitle: String? = nil,
        icon: String? = nil,
        systemImage: String? = nil,
        badge: String? = nil,
        badgeStyle: StatusBadgeStyle? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon ?? systemImage
        self.systemImage = systemImage ?? icon
        self.badge = badge
        self.badgeStyle = badgeStyle
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || subtitle != nil || icon != nil || badge != nil {
                HStack(alignment: .center, spacing: 8) {
                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    if let title {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(title)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundStyle(.primary)
                            if let subtitle {
                                Text(subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer()
                    if let badge {
                        StatusBadgePill(title: badge, style: badgeStyle ?? .neutral)
                    }
                }
                Divider()
                    .opacity(0.5)
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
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
        .shadow(color: Color.black.opacity(0.06), radius: 8, x: 0, y: 3)
    }
}

// MARK: - Technical Telemetry Disclosure

public struct TechnicalTelemetryDisclosure<Content: View>: View {
    public let title: String
    public var isExpanded: Binding<Bool>?
    @ViewBuilder public let content: () -> Content

    public init(
        title: String = "Technical Telemetry & Safety Audit",
        isExpanded: Binding<Bool>? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.isExpanded = isExpanded
        self.content = content
    }

    public var body: some View {
        Group {
            if let isExpanded {
                DisclosureGroup(isExpanded: isExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        content()
                    }
                    .padding(.top, 8)
                    .font(.caption)
                    .textSelection(.enabled)
                } label: {
                    Label(title, systemImage: "cpu")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            } else {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        content()
                    }
                    .padding(.top, 8)
                    .font(.caption)
                    .textSelection(.enabled)
                } label: {
                    Label(title, systemImage: "cpu")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.8)
        )
    }
}

// MARK: - Hero Drive Header Card

public struct HeroDriveHeaderCard: View {
    public let name: String
    public let locator: String
    public let isProtected: Bool
    public let filesystemKind: FilesystemKind?
    public let transport: String?
    public let sizeBytes: Int64?
    public let freeBytes: Int64?
    public let statusTitle: String
    public let statusStyle: StatusBadgeStyle
    public let canMountWritable: Bool
    public let canMountReadOnly: Bool
    public let canUnmount: Bool
    public let canOpenFinder: Bool
    public let canCopyFiles: Bool
    public let canReviewFormat: Bool
    public let canEject: Bool
    public let onMountWritable: (() -> Void)?
    public let onMountReadOnly: (() -> Void)?
    public let onUnmount: (() -> Void)?
    public let onOpenFinder: (() -> Void)?
    public let onCopyFiles: (() -> Void)?
    public let onReviewFormat: (() -> Void)?
    public let onReviewEject: (() -> Void)?
    public let finderMessage: LocalizedStringResource?

    public init(
        name: String,
        locator: String,
        isProtected: Bool = false,
        filesystemKind: FilesystemKind? = nil,
        transport: String? = nil,
        sizeBytes: Int64? = nil,
        freeBytes: Int64? = nil,
        statusTitle: String,
        statusStyle: StatusBadgeStyle,
        canMountWritable: Bool = false,
        canMountReadOnly: Bool = false,
        canUnmount: Bool = false,
        canOpenFinder: Bool = false,
        canCopyFiles: Bool = false,
        canReviewFormat: Bool = false,
        canEject: Bool = false,
        onMountWritable: (() -> Void)? = nil,
        onMountReadOnly: (() -> Void)? = nil,
        onUnmount: (() -> Void)? = nil,
        onOpenFinder: (() -> Void)? = nil,
        onCopyFiles: (() -> Void)? = nil,
        onReviewFormat: (() -> Void)? = nil,
        onReviewEject: (() -> Void)? = nil,
        finderMessage: LocalizedStringResource? = nil
    ) {
        self.name = name
        self.locator = locator
        self.isProtected = isProtected
        self.filesystemKind = filesystemKind
        self.transport = transport
        self.sizeBytes = sizeBytes
        self.freeBytes = freeBytes
        self.statusTitle = statusTitle
        self.statusStyle = statusStyle
        self.canMountWritable = canMountWritable
        self.canMountReadOnly = canMountReadOnly
        self.canUnmount = canUnmount
        self.canOpenFinder = canOpenFinder
        self.canCopyFiles = canCopyFiles
        self.canReviewFormat = canReviewFormat
        self.canEject = canEject
        self.onMountWritable = onMountWritable
        self.onMountReadOnly = onMountReadOnly
        self.onUnmount = onUnmount
        self.onOpenFinder = onOpenFinder
        self.onCopyFiles = onCopyFiles
        self.onReviewFormat = onReviewFormat
        self.onReviewEject = onReviewEject
        self.finderMessage = finderMessage
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Top Row: Drive Artwork + Titles + Badges
            HStack(alignment: .top, spacing: 16) {
                FilesystemDriveIcon(filesystem: filesystemKind, isProtected: isProtected, size: 48)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(name)
                            .font(.title2)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)

                        if isProtected {
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        FilesystemBadgeView(kind: filesystemKind)

                        Spacer()

                        StatusBadgePill(title: statusTitle, style: statusStyle)
                    }

                    HStack(spacing: 8) {
                        Text(locator)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)

                        if let transport {
                            Text("•")
                                .foregroundStyle(.tertiary)
                            Text(transport)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        if let size = sizeBytes {
                            Text("•")
                                .foregroundStyle(.tertiary)
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // Capacity Bar
            if let total = sizeBytes, total > 0 {
                let used = freeBytes != nil ? max(0, total - (freeBytes ?? 0)) : total
                SegmentedCapacityBar(usedBytes: used, totalBytes: total, barHeight: 10, showLegend: freeBytes != nil)
            }

            // Quick Actions Bar
            HStack(spacing: 10) {
                if canMountWritable, let onMountWritable {
                    Button(action: onMountWritable) {
                        Label("Mount Writable", systemImage: "bolt.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("device.mount-writable")
                } else if canMountReadOnly, let onMountReadOnly {
                    Button(action: onMountReadOnly) {
                        Label("Mount Read-only", systemImage: "externaldrive.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("device.mount-read-only")
                } else if canUnmount, let onUnmount {
                    Button(action: onUnmount) {
                        Label("Unmount Volume", systemImage: "eject.circle")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("device.unmount")
                }

                if let onOpenFinder {
                    Button(action: onOpenFinder) {
                        Label("Open in Finder", systemImage: "folder")
                    }
                    .disabled(!canOpenFinder)
                    .accessibilityIdentifier("device.open-finder")
                }

                if let onCopyFiles {
                    Button(action: onCopyFiles) {
                        Label("Copy Files…", systemImage: "doc.on.doc")
                    }
                    .disabled(!canCopyFiles)
                    .accessibilityIdentifier("device.copy-to-volume")
                }

                if let onReviewFormat {
                    Button(action: onReviewFormat) {
                        Label("Review Format…", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(!canReviewFormat)
                    .accessibilityIdentifier("device.review-format")
                }

                Spacer()

                if let onReviewEject {
                    Button(action: onReviewEject) {
                        Label("Eject Device…", systemImage: "eject")
                    }
                    .disabled(!canEject)
                    .accessibilityIdentifier("device.eject")
                }
            }
            .controlSize(.regular)

            if let finderMessage {
                Text(finderMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("device.finder-error")
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.45),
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
        .shadow(color: Color.black.opacity(0.08), radius: 12, x: 0, y: 4)
    }
}

// MARK: - Glass Background View Modifier

public struct GlassBackgroundModifier: ViewModifier {
    public let cornerRadius: CGFloat

    public init(cornerRadius: CGFloat = 16) {
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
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
}

public extension View {
    func glassCardSurface(cornerRadius: CGFloat = 16) -> some View {
        modifier(GlassBackgroundModifier(cornerRadius: cornerRadius))
    }
}
