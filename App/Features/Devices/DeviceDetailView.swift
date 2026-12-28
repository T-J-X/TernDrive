import DiskDiscovery
import DiskDomain
import SwiftUI

struct DeviceDetailView: View {
    let device: DevicePresentation
    let volume: VolumePresentation?
    let isFixture: Bool
    let inspection: BootInspectionRequest?
    let readHeader: @MainActor (BootInspectionRequest) async -> InspectedBootHeader?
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
    @State private var optedIn: BootInspectionRequest?

    private var activeInspection: BootInspectionRequest? {
        guard !isFixture, volume?.filesystemKind.supportsBootInspection == true,
              let inspection, optedIn?.hasSameTarget(as: inspection) == true
        else { return nil }
        return inspection
    }

    private var fatHeader: FATBootSectorProbe.ProbedVolume? {
        guard case .fat(let header) = detailModel.value(for: activeInspection) else { return nil }
        return header
    }

    private var ntfsHeader: NTFSBootSectorProbe.Geometry? {
        guard case .ntfs(let header) = detailModel.value(for: activeInspection) else { return nil }
        return header
    }

    private var statusTitle: String {
        if let volume {
            if volume.access == .unresolved { return volume.accessDescription }
            if volume.mountPath == nil {
                return "Unmounted"
            } else if volume.isReadOnly {
                return "Read-Only"
            } else {
                return "Writable mount observed"
            }
        } else {
            if device.isProtected {
                return "Protected Storage"
            } else if device.mountStatusUnknown {
                return String(localized: "Status unknown")
            } else if device.volumes.contains(where: { $0.mountPath != nil }) {
                return "Volumes Mounted"
            } else {
                return "Unmounted"
            }
        }
    }

    private var statusStyle: StatusBadgeStyle {
        if let volume {
            if volume.access == .unresolved { return .amber }
            if volume.mountPath == nil {
                return .neutral
            } else if volume.isReadOnly {
                return .amber
            } else {
                return copyReadiness.canChooseSources ? .emerald : .neutral
            }
        } else {
            if device.isProtected || device.mountStatusUnknown {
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
                    if let volume {
                        BentoCard(title: "File Operations & Transfer", systemImage: "doc.on.doc", badge: "Volume selected", badgeStyle: .blue) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(copyReadiness.message)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("device.copy-readiness")

                                if [.ntfs, .ext2, .ext3, .ext4, .btrfs].contains(volume.filesystemKind) {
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
                                    LabeledContent("Access Mode") {
                                        Text(volume.accessDescription)
                                            .accessibilityIdentifier("device.volume-access")
                                    }
                                    if let mount = volume.mountPath {
                                        LabeledContent("Mount Point", value: mount)
                                    }
                                }
                                .font(.callout)
                                .textSelection(.enabled)
                            }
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
                                Text("For NTFS controls, open Existing Volumes for an existing drive or Disk Operations for a drive you just formatted.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(canEject ? "Normal eject is available. TernDrive will finish or cancel its copies before asking macOS to unmount and eject this device."
                                     : "Eject is unavailable until the selected physical device and its protection checks are fully validated.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if volume?.access == .unresolved {
                                Text("Refresh devices to check whether this volume is mounted.")
                                    .font(.callout)
                                    .accessibilityIdentifier("device.mount-unknown")
                            } else if let volume, [.ntfs, .ext2, .ext3, .ext4, .btrfs].contains(volume.filesystemKind) {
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
                                            if vol.mountPath == nil || vol.isReadOnly {
                                                Text(vol.accessDescription)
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
                                    .accessibilityValue(Text("\(vol.filesystem), \(vol.accessDescription)"))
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

                if let volume, volume.filesystemKind.supportsBootInspection {
                    let ntfs = volume.filesystemKind == .ntfs
                    VStack(alignment: .leading, spacing: 8) {
                        if !isFixture, let inspection {
                            Toggle(isOn: Binding(
                                get: { activeInspection != nil },
                                set: { optedIn = $0 ? inspection : nil }
                            )) {
                                if volume.filesystemKind == .exfat {
                                    Text("Check both exFAT boot regions when this volume refreshes")
                                } else if ntfs {
                                    Text("Inspect the NTFS boot sector when this volume refreshes")
                                } else {
                                    Text("Read the boot sector when this volume refreshes")
                                }
                            }
                            .accessibilityIdentifier(ntfs ? "device.ntfs-inspect" : "device.fat-inspect")
                        }
                        if ntfs {
                            NTFSBootSectorCard(
                                header: ntfsHeader, isProbing: detailModel.isAwaitingResult(for: activeInspection),
                                requested: activeInspection != nil, isFixture: isFixture, isEligible: inspection != nil
                            )
                        } else {
                            FATBootSectorTelemetryCard(
                                volume: volume, header: fatHeader,
                                isProbing: detailModel.isAwaitingResult(for: activeInspection),
                                requested: activeInspection != nil, isFixture: isFixture
                            )
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier(ntfs ? "device.ntfs-telemetry" : "device.fat-telemetry")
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
                            LabeledContent("Observed Mount Path", value: volume.mountPath ?? volume.accessDescription)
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
        .onChange(of: volume?.id) { optedIn = nil }
        .onChange(of: volume?.filesystemKind) { optedIn = nil }
        .onChange(of: inspection) {
            // A catalog refresh can temporarily invalidate every request.
            if let inspection, optedIn?.hasSameTarget(as: inspection) == false { optedIn = nil }
        }
        .onDisappear { optedIn = nil }
        .task(id: activeInspection) {
            guard !Task.isCancelled else { return }
            await detailModel.probe(activeInspection, read: readHeader)
        }
        .accessibilityIdentifier("device.details")
    }
}

/// Display only the bounded boot-sector fields. Do not disclose the serial,
/// follow file-table pointers or present these values as a health check.
private struct NTFSBootSectorCard: View {
    let header: NTFSBootSectorProbe.Geometry?
    let isProbing: Bool
    let requested: Bool
    let isFixture: Bool
    let isEligible: Bool

    var body: some View {
        BentoCard(title: "NTFS boot sector", systemImage: "doc.text.magnifyingglass",
                  badge: isProbing ? "Checking" : header == nil ? "From catalog" : "Header read",
                  badgeStyle: isProbing ? .blue : .neutral) {
            VStack(alignment: .leading, spacing: 10) {
                if let header {
                    VStack(spacing: 8) {
                        LabeledContent("Bytes per sector", value: header.bytesPerSector.formatted())
                        LabeledContent("Bytes per cluster", value: header.clusterSizeBytes.formatted())
                        LabeledContent("Bytes per file record", value: header.fileRecordSizeBytes.formatted())
                        LabeledContent("Bytes per index buffer", value: header.indexBufferSizeBytes.formatted())
                    }
                    .textSelection(.enabled)
                    .accessibilityIdentifier("device.ntfs-geometry")
                    Divider()
                    Text("These sizes come from the boot sector. File records and volume health were not checked. Write access is unchanged.")
                } else if isProbing {
                    ProgressView("Checking the selected NTFS partition…")
                        .controlSize(.small)
                } else if isFixture {
                    Text("The preview uses sample data and never opens a device.")
                        .accessibilityIdentifier("device.ntfs-preview")
                } else if requested {
                    Text("A matching NTFS header could not be verified. Only catalog information is shown.")
                } else if isEligible {
                    Text("This read-only check uses two 4 KiB samples. macOS may restrict access to the partition.")
                } else {
                    Text("Boot-sector details require a current, eligible partition and read access.")
                }
            }
            .font(.callout)
        }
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
                    subtitle: "Both boot checksums passed. They exclude flags and usage. Volume health remains unknown.",
                    systemImage: "speedometer",
                    badge: exfat.isClean ? "Regions checked" : "Check flags",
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
                    Text(volume.filesystemKind == .exfat ? "Checking both exFAT boot regions…" :
                         "Reading the selected partition’s boot sector…")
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
                badge: requested && volume.filesystemKind == .exfat ? "Unverified" : "From catalog",
                badgeStyle: requested && volume.filesystemKind == .exfat ? .amber : .neutral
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
                        Group {
                            if isFixture {
                                Text("The preview uses sample data and never opens a device.")
                            } else if requested && volume.filesystemKind == .exfat {
                                Text("The two exFAT boot regions could not be verified. Only catalog information is shown.")
                            } else if requested {
                                Text("A matching header could not be read. Only catalog information is shown.")
                            } else {
                                Text("Boot-sector details require a current, eligible partition and read access.")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
