import DiskDiscovery
import DiskDomain
import SwiftUI

struct DeviceDetailView: View {
    let device: DevicePresentation
    let volume: VolumePresentation?
    let isFixture: Bool
    let inspection: FATInspectionRequest?
    let readHeader: @MainActor (FATInspectionRequest) async -> FATBootSectorProbe.ProbedVolume?
    let openRecovery: () -> Void
    let canEject: Bool
    let canReviewFormat: Bool
    let reviewFormat: () -> Void
    let reviewEject: () -> Void
    let removeFixture: () -> Void
    let canMountReadOnly: Bool
    let canMountWritable: Bool
    let canUnmount: Bool
    let nativeOperationUnavailableReason: String?
    let reviewVolumeOperation: (VolumeOperationKind) -> Void
    let copyReadiness: CopyReadiness
    let existingMountAvailability: LocalizedStringResource
    let formatAvailability: LocalizedStringResource
    let checkExistingVolumes: () -> Void
    let canMountExisting: Bool
    let mountExisting: () -> Void
    let chooseSources: () -> Void
    let canOpenFinder: Bool
    let openFinder: () -> Void
    let finderMessage: LocalizedStringResource?
    let selectVolume: (String) -> Void

    @State private var detailModel = DeviceDetailModel()
    @State private var inspectingVolumeID: String?

    private var activeInspection: FATInspectionRequest? {
        guard !isFixture, let volume, volume.id == inspectingVolumeID else { return nil }
        return inspection
    }

    private var statusTitle: String {
        if let volume {
            if volume.mountPath == nil {
                return "Unmounted"
            } else if volume.isReadOnly {
                return "Read-Only"
            } else {
                return "Mounted Read-Write"
            }
        } else {
            if device.isProtected {
                return "Protected Storage"
            } else if device.volumes.contains(where: { $0.mountPath != nil }) {
                return "Volumes Mounted"
            } else {
                return "Unmounted"
            }
        }
    }

    private var statusStyle: StatusBadgeStyle {
        if let volume {
            if volume.mountPath == nil {
                return .neutral
            } else if volume.isReadOnly {
                return .amber
            } else {
                return .emerald
            }
        } else {
            if device.isProtected {
                return .amber
            } else if device.volumes.contains(where: { $0.mountPath != nil }) {
                return .emerald
            } else {
                return .neutral
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Hardware Header Card
                HeroDriveHeaderCard(
                    name: volume?.name ?? device.name,
                    locator: device.locator,
                    isProtected: device.isProtected,
                    filesystemKind: volume?.filesystemKind ?? (device.volumes.count == 1 ? device.volumes.first?.filesystemKind : nil),
                    transport: device.transport,
                    sizeBytes: device.sizeBytes,
                    freeBytes: nil,
                    statusTitle: statusTitle,
                    statusStyle: statusStyle,
                    canMountWritable: canMountWritable,
                    canMountReadOnly: canMountReadOnly,
                    canUnmount: canUnmount,
                    canOpenFinder: volume != nil && canOpenFinder,
                    canCopyFiles: volume != nil && copyReadiness.canChooseSources,
                    canReviewFormat: canReviewFormat,
                    canEject: canEject,
                    onMountWritable: volume != nil ? { reviewVolumeOperation(.mountWritable) } : nil,
                    onMountReadOnly: volume != nil ? { reviewVolumeOperation(.mountReadOnly) } : nil,
                    onUnmount: volume != nil ? { reviewVolumeOperation(.unmount) } : nil,
                    onOpenFinder: volume != nil ? openFinder : nil,
                    onCopyFiles: volume != nil ? chooseSources : nil,
                    onReviewFormat: reviewFormat,
                    onReviewEject: reviewEject,
                    finderMessage: volume != nil ? finderMessage : nil
                )

                // Adaptive 2-Column Bento Grid
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 540), spacing: 16)], alignment: .leading, spacing: 16) {
                    // Card 1: Capability & Operations
                    BentoCard(title: "File Operations & Transfer", systemImage: "doc.on.doc", badge: volume != nil ? "Volume selected" : nil, badgeStyle: .blue) {
                        VStack(alignment: .leading, spacing: 12) {
                            if volume != nil {
                                Text(copyReadiness.message)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("device.copy-readiness")
                            }

                            if let volume, [.ntfs, .ext2, .ext3, .ext4, .btrfs].contains(volume.filesystemKind) {
                                HStack(spacing: 8) {
                                    if canMountExisting {
                                        Button(volume.filesystemKind == .ntfs ? "Mount Writable" : "Mount Read-Only",
                                               systemImage: "bolt.fill", action: mountExisting)
                                            .buttonStyle(.borderedProminent)
                                            .accessibilityIdentifier("device.mount-existing-direct")
                                    }
                                    Button("Check Existing Volumes…", action: checkExistingVolumes)
                                        .buttonStyle(.bordered)
                                        .accessibilityIdentifier("device.check-existing-volumes")
                                }
                                .controlSize(.small)
                            }

                            Divider()

                            VStack(spacing: 8) {
                                LabeledContent("Access Mode", value: volume?.mountPath == nil ? "Not mounted" : volume?.isReadOnly == true ? "Read-only" : "Writable mount observed")
                                if let mount = volume?.mountPath {
                                    LabeledContent("Mount Point", value: mount)
                                }
                            }
                            .font(.callout)
                            .textSelection(.enabled)
                        }
                    }

                    // Card 2: Hardware Specifications
                    BentoCard(title: "Hardware Specifications", systemImage: "internaldrive", badge: device.transport ?? "Bus", badgeStyle: .neutral) {
                        VStack(spacing: 8) {
                            LabeledContent("Hardware Name", value: device.name)
                            LabeledContent("Device Locator", value: device.locator)
                            if let bytes = device.sizeBytes {
                                LabeledContent("Physical Capacity") { Text(bytes, format: .byteCount(style: .file)) }
                            } else {
                                LabeledContent("Physical Capacity", value: String(localized: "Unknown"))
                            }
                            LabeledContent("Interface Transport", value: device.transport ?? String(localized: "Unknown"))
                            if let volume {
                                LabeledContent("Volume Label", value: volume.name)
                                LabeledContent("Filesystem Format", value: volume.filesystem)
                            }
                        }
                        .font(.callout)
                        .textSelection(.enabled)
                    }

                    // Card 3: Operation Availability & Safety Policy
                    BentoCard(title: "Safety & Admission Policy", systemImage: "lock.shield", badge: device.isProtected ? "Protected" : (device.restriction == nil ? "External" : "Restricted"),
                              badgeStyle: device.isProtected || device.restriction != nil ? .amber : .neutral) {
                        VStack(alignment: .leading, spacing: 8) {
                            if let restriction = device.restriction {
                                Text(restriction)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            Text(formatAvailability)
                                .font(.callout)
                                .accessibilityIdentifier("device.format-readiness")
                            if let nativeOperationUnavailableReason {
                                Text(nativeOperationUnavailableReason)
                                    .font(.callout)
                                Text("Check copy availability for the selected volume. For an NTFS mount created by TernDrive, open Disk Operations for its copy, Finder, and eject controls.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(canEject ? "Normal eject is available. TernDrive will finish or cancel its copies before asking macOS to unmount and eject this device."
                                     : "Eject is unavailable until the selected physical device and its protection checks are fully validated.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let volume, [.ntfs, .ext2, .ext3, .ext4, .btrfs].contains(volume.filesystemKind) {
                                Text(existingMountAvailability)
                                    .font(.callout)
                                    .accessibilityIdentifier("device.existing-mount-readiness")
                            } else if volume == nil {
                                Text("Select a volume in the sidebar to mount or unmount it.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if volume?.mountPath != nil {
                                Text("To change mount access, unmount the volume first. Unmounting does not eject the whole device.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("device.operation-unavailable")
                    }

                    // Card 4: Volume Partitions (when volume == nil and device has volumes)
                    if !device.volumes.isEmpty && volume == nil {
                        BentoCard(title: "Volume Partitions", systemImage: "square.stack.3d.up", badge: "\(device.volumes.count) Volumes", badgeStyle: .neutral) {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(device.volumes) { vol in
                                    Button { selectVolume(vol.id) } label: {
                                        HStack(spacing: 10) {
                                            FilesystemDriveIcon(filesystem: vol.filesystemKind, size: 24)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(vol.name)
                                                    .font(.body.weight(.medium))
                                                    .lineLimit(1)
                                                Text(vol.filesystem)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            FilesystemBadgeView(kind: vol.filesystemKind)
                                            if vol.isReadOnly {
                                                Text("Read-only")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Image(systemName: "chevron.forward")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(8)
                                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Select volume \(vol.name)")
                                    .accessibilityValue(Text(vol.filesystem))
                                }
                            }
                        }
                    }
                }

                if volume == nil {
                    BentoCard(title: "Partition table", systemImage: "externaldrive") {
                        Text("To inspect or repair a partition table, open a copy of a disk image in Recover Files. This view never changes the drive.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Recover Files", action: openRecovery)
                    }
                    .accessibilityIdentifier("device.partition-doctor")
                }

                if let volume, volume.filesystemKind.isFATVariant {
                    VStack(alignment: .leading, spacing: 8) {
                        if !isFixture, inspection != nil {
                            Toggle("Read the boot sector when this volume refreshes", isOn: Binding(
                                get: { inspectingVolumeID == volume.id },
                                set: { inspectingVolumeID = $0 ? volume.id : nil }
                            ))
                            .accessibilityIdentifier("device.fat-inspect")
                        }
                        FATBootSectorTelemetryCard(
                            volume: volume, header: detailModel.value(for: activeInspection),
                            isProbing: activeInspection != nil && detailModel.isProbing,
                            requested: activeInspection != nil, isFixture: isFixture
                        )
                    }
                    .accessibilityIdentifier("device.fat-telemetry")
                }

                // Progressive Technical Telemetry Disclosure
                TechnicalTelemetryDisclosure(title: "Technical Telemetry & Safety Audit") {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("BSD Disk Locator", value: device.locator)
                        LabeledContent("Device Identifier", value: device.id)
                        if let transport = device.transport {
                            LabeledContent("Physical Bus Transport", value: transport)
                        }
                        if let bytes = device.sizeBytes {
                            LabeledContent("Raw Capacity Metric", value: "\(bytes) bytes (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))")
                        }
                        LabeledContent("Protection Enforcement", value: device.isProtected ? "Protected storage" : "External storage (each operation requires checks)")
                        if let volume {
                            LabeledContent("Selected Volume ID", value: volume.id)
                            LabeledContent("Filesystem Enum Kind", value: String(describing: volume.filesystemKind))
                            LabeledContent("Observed Mount Path", value: volume.mountPath ?? "None")
                        }
                    }
                }

                if isFixture {
                    Button("Simulate Device Removal", action: removeFixture)
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("fixture.remove-device")
                }
            }
            .padding(24)
            .frame(maxWidth: 880, alignment: .leading)
        }
        .navigationTitle(volume?.name ?? device.name)
        .id(volume?.id ?? device.id)
        .onChange(of: volume?.id) { inspectingVolumeID = nil }
        .onDisappear { inspectingVolumeID = nil }
        .task(id: activeInspection) {
            guard !Task.isCancelled else { return }
            await detailModel.probe(activeInspection, read: readHeader)
        }
        .accessibilityIdentifier("device.details")
    }
}

// MARK: - FAT / exFAT Boot Sector Telemetry Card

struct FATBootSectorTelemetryCard: View {
    let volume: VolumePresentation
    let header: FATBootSectorProbe.ProbedVolume?
    let isProbing: Bool
    let requested: Bool
    let isFixture: Bool

    private func flags(_ header: FATBootSectorProbe.ExFATGeometry) -> String {
        var warnings: [String] = []
        if header.hasMediaFailure { warnings.append("Media failure") }
        if header.isDirty { warnings.append("Dirty volume") }
        if header.hasUnknownFlags { warnings.append("Unknown flags") }
        return warnings.isEmpty ? "No warning flags" : warnings.joined(separator: ", ")
    }

    var body: some View {
        if let probed = header {
            switch probed {
            case .fat32(let fat32):
                BentoCard(
                    title: "FAT32 Boot Sector Telemetry",
                    subtitle: "Geometry from this partition’s boot sector.",
                    systemImage: "speedometer",
                    badge: "Header read",
                    badgeStyle: .emerald
                ) {
                    VStack(alignment: .leading, spacing: 14) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 400), spacing: 16)], alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Cluster & Sector Geometry")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                LabeledContent("Cluster Sizing") {
                                    Text("\(ByteCountFormatter.string(fromByteCount: Int64(fat32.clusterSizeBytes), countStyle: .file)) (\(fat32.clusterSizeBytes) bytes)")
                                }
                                LabeledContent("Bytes Per Sector", value: "\(fat32.bytesPerSector) bytes")
                                LabeledContent("Sectors Per Cluster", value: "\(fat32.sectorsPerCluster) sectors")
                                LabeledContent("Total Data Clusters", value: "\(fat32.clusterCount.formatted()) clusters")
                                LabeledContent("Total Sector Count", value: "\(fat32.totalSectors.formatted()) sectors")
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Table & Volume Layout")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                LabeledContent("Root Cluster", value: "Cluster \(fat32.rootCluster)")
                                LabeledContent("Reserved Sectors", value: "\(fat32.reservedSectors) sectors")
                                LabeledContent("FAT Copies", value: "\(fat32.numberOfFATs) tables (\(fat32.sectorsPerFAT.formatted()) sectors/table)")
                                LabeledContent("Volume Serial", value: String(format: "%04X-%04X", fat32.volumeSerialNumber >> 16, fat32.volumeSerialNumber & 0xFFFF))
                                LabeledContent("Volume Label", value: fat32.volumeLabel.isEmpty ? "NO NAME" : fat32.volumeLabel)
                                LabeledContent("Volume health", value: "Not assessed")
                            }
                        }
                        .font(.callout)
                        .textSelection(.enabled)
                    }
                }

            case .exfat(let exfat):
                BentoCard(
                    title: "exFAT Boot Sector Telemetry",
                    subtitle: "Boot-sector flags alone cannot confirm volume health.",
                    systemImage: "speedometer",
                    badge: exfat.isClean ? "Header read" : "Check flags",
                    badgeStyle: exfat.hasMediaFailure ? .red : (exfat.isClean ? .neutral : .amber)
                ) {
                    VStack(alignment: .leading, spacing: 14) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 400), spacing: 16)], alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Cluster & Sector Geometry")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                LabeledContent("Cluster Sizing") {
                                    Text("\(ByteCountFormatter.string(fromByteCount: Int64(exfat.clusterSizeBytes), countStyle: .file)) (\(exfat.clusterSizeBytes) bytes)")
                                }
                                LabeledContent("Bytes Per Sector", value: "\(exfat.bytesPerSector) bytes (2^\(exfat.bytesPerSectorShift))")
                                LabeledContent("Sectors Per Cluster", value: "\(exfat.sectorsPerCluster) sectors (2^\(exfat.sectorsPerClusterShift))")
                                LabeledContent("Cluster Count", value: "\(exfat.clusterCount.formatted()) clusters")
                                LabeledContent("Active FAT", value: "\(Int(exfat.activeFATIndex) + 1) of \(exfat.numberOfFATs)")
                                LabeledContent("Volume flags", value: String(format: "0x%04X", exfat.volumeFlags))
                                Text(flags(exfat))
                                    .foregroundStyle(exfat.hasMediaFailure ? Color.red : (exfat.isClean ? Color.secondary : Color.orange))
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Table & Heap Offsets")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                LabeledContent("Root Directory Cluster", value: "Cluster \(exfat.firstClusterOfRootDir)")
                                LabeledContent("FAT Offset", value: "Sector \(exfat.fatOffsetSectors.formatted()) (\(exfat.fatLengthSectors.formatted()) sectors)")
                                LabeledContent("Cluster Heap Offset", value: "Sector \(exfat.clusterHeapOffsetSectors.formatted())")
                                LabeledContent("Volume Serial", value: String(format: "%04X-%04X", exfat.volumeSerialNumber >> 16, exfat.volumeSerialNumber & 0xFFFF))
                                LabeledContent("Revision & Tables", value: "v\(String(format: "%d.%02d", exfat.filesystemRevision >> 8, exfat.filesystemRevision & 0xFF)) · \(exfat.numberOfFATs) FAT")
                                LabeledContent("Allocation Status", value: exfat.reportedUsagePercent.map { "\($0)% in use" } ?? "Not reported")
                            }
                        }
                        .font(.callout)
                        .textSelection(.enabled)
                    }
                }

            case .fat12(let bps, let cs, let clusters), .fat16(let bps, let cs, let clusters):
                BentoCard(
                    title: "\(volume.filesystem) Boot Sector Telemetry",
                    subtitle: "Geometry from this partition’s boot sector.",
                    systemImage: "speedometer",
                    badge: "Header read",
                    badgeStyle: .emerald
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Cluster Sizing") {
                            Text("\(ByteCountFormatter.string(fromByteCount: Int64(cs), countStyle: .file)) (\(cs) bytes)")
                        }
                        LabeledContent("Bytes Per Sector", value: "\(bps) bytes")
                        LabeledContent("Cluster Count", value: "\(clusters.formatted()) clusters")
                    }
                    .font(.callout)
                    .textSelection(.enabled)
                }
            }
        } else if isProbing {
            BentoCard(
                title: "\(volume.filesystem) Boot Sector Telemetry",
                subtitle: "Read-only volume information.",
                systemImage: "speedometer",
                badge: "Probing",
                badgeStyle: .blue
            ) {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Reading the selected partition’s boot sector…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        } else {
            BentoCard(
                title: "\(volume.filesystem) Boot Sector Telemetry",
                subtitle: "Read-only volume information.",
                systemImage: "speedometer",
                badge: "From catalog",
                badgeStyle: .neutral
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(spacing: 8) {
                        LabeledContent("Identified Filesystem", value: volume.filesystem)
                        LabeledContent("Volume Name", value: volume.name)
                        if let mountPath = volume.mountPath {
                            LabeledContent("Mount Point", value: mountPath)
                        }
                    }
                    .font(.callout)
                    .textSelection(.enabled)

                    Divider()

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text(isFixture ? "The preview uses sample data and never opens a device." :
                             (requested ? "A matching header could not be read. Only catalog information is shown." :
                                "Boot-sector details require a current, eligible partition and read access."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
