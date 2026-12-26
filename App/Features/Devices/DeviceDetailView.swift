import DiskDiscovery
import DiskDomain
import Observation
import RecoveryKit
import SwiftUI

/// Model that probes selected volumes asynchronously using pure Swift clean-room FATBootSectorProbe.
/// Zero external tool / subprocess dependencies (no diskutil, no 7zz).
@MainActor
@Observable
public final class DeviceDetailModel: Equatable {
    nonisolated public static func == (lhs: DeviceDetailModel, rhs: DeviceDetailModel) -> Bool {
        lhs === rhs
    }

    public private(set) var probedVolume: FATBootSectorProbe.ProbedVolume?
    public private(set) var isProbing: Bool = false
    public private(set) var probeError: String?
    public private(set) var isElevatedHelperRequired: Bool = false
    public private(set) var lastProbedTarget: String?

    public init() {}

    /// Asynchronously inspects the selected device and volume using clean-room FATBootSectorProbe.
    func probe(device: DevicePresentation, volume: VolumePresentation?) {
        let locator: String
        let kind: FilesystemKind?
        if let volume {
            locator = volume.id
            kind = volume.filesystemKind
        } else if device.volumes.count == 1, let first = device.volumes.first {
            locator = first.id
            kind = first.filesystemKind
        } else {
            locator = device.locator
            kind = nil
        }

        // Only probe if filesystem is a FAT or exFAT variant
        if let kind, !kind.isFATVariant {
            self.probedVolume = nil
            self.probeError = nil
            self.isElevatedHelperRequired = false
            self.isProbing = false
            self.lastProbedTarget = locator
            return
        }

        let partitionSize: UInt64 = device.sizeBytes.map { UInt64(max(0, $0)) } ?? 0
        self.lastProbedTarget = locator
        self.isProbing = true
        self.probeError = nil
        self.isElevatedHelperRequired = false

        Task { [weak self] in
            let result = await Self.performProbe(locator: locator, partitionSizeBytes: partitionSize)
            guard let self, self.lastProbedTarget == locator else { return }
            self.isProbing = false
            switch result {
            case .success(let probed):
                self.probedVolume = probed
                if probed == nil {
                    self.probeError = "Boot sector signatures or BPB/VBR geometry could not be validated."
                }
            case .permissionDenied:
                self.probedVolume = nil
                self.isElevatedHelperRequired = true
                self.probeError = "Direct character-device read requires elevated privileges. Volume identified from system catalog; attach as disk image or use helper for raw sector inspection."
            case .failure(let message):
                self.probedVolume = nil
                self.probeError = message
            }
        }
    }

    /// Directly probes an in-memory boot sector (for fixtures and tests).
    public func probe(bootSector: Data, partitionSizeBytes: UInt64 = 0) {
        self.isProbing = false
        self.lastProbedTarget = "memory"
        self.probedVolume = FATBootSectorProbe.inspect(bootSector, partitionSizeBytes: partitionSizeBytes)
        if self.probedVolume == nil {
            self.probeError = "Boot sector signatures or BPB/VBR geometry could not be validated."
        } else {
            self.probeError = nil
        }
        self.isElevatedHelperRequired = false
    }

    /// Directly probes a file URL (for disk images or fixtures).
    public func probe(fileURL: URL, partitionSizeBytes: UInt64 = 0) async {
        self.isProbing = true
        self.lastProbedTarget = fileURL.path
        let result = await Self.performProbe(url: fileURL, partitionSizeBytes: partitionSizeBytes)
        self.isProbing = false
        switch result {
        case .success(let probed):
            self.probedVolume = probed
            if probed == nil {
                self.probeError = "Boot sector signatures or BPB/VBR geometry could not be validated."
            } else {
                self.probeError = nil
            }
        case .permissionDenied:
            self.probedVolume = nil
            self.isElevatedHelperRequired = true
            self.probeError = "Direct character-device read requires elevated privileges. Volume identified from system catalog; attach as disk image or use helper for raw sector inspection."
        case .failure(let message):
            self.probedVolume = nil
            self.probeError = message
        }
    }

    private enum ProbeResult: Sendable {
        case success(FATBootSectorProbe.ProbedVolume?)
        case permissionDenied
        case failure(String)
    }

    private static func performProbe(locator: String, partitionSizeBytes: UInt64) async -> ProbeResult {
        await Task.detached {
            let candidates: [String]
            if locator.hasPrefix("/") {
                candidates = [locator]
            } else {
                candidates = ["/dev/r\(locator)", "/dev/\(locator)"]
            }

            var lastErrno: Int32 = 0
            for path in candidates {
                let fd = open(path, O_RDONLY)
                if fd >= 0 {
                    defer { close(fd) }
                    let probed = FATBootSectorProbe.inspect(fd: fd, partitionSizeBytes: partitionSizeBytes)
                    return .success(probed)
                } else {
                    lastErrno = errno
                }
            }

            if lastErrno == EACCES || lastErrno == EPERM {
                return .permissionDenied
            }
            return .failure("Unable to access storage device at \(locator) (errno \(lastErrno)).")
        }.value
    }

    private static func performProbe(url: URL, partitionSizeBytes: UInt64) async -> ProbeResult {
        await Task.detached {
            let fd = open(url.path, O_RDONLY)
            if fd >= 0 {
                defer { close(fd) }
                let probed = FATBootSectorProbe.inspect(fd: fd, partitionSizeBytes: partitionSizeBytes)
                return .success(probed)
            }
            let err = errno
            if err == EACCES || err == EPERM {
                return .permissionDenied
            }
            return .failure("Unable to access file at \(url.path) (errno \(err)).")
        }.value
    }
}

struct DeviceDetailView: View {
    let device: DevicePresentation
    let volume: VolumePresentation?
    var model: DeviceDetailModel? = nil
    let isFixture: Bool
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

    @State private var internalModel = DeviceDetailModel()

    private var detailModel: DeviceDetailModel {
        model ?? internalModel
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

    private var telemetryTargetVolume: VolumePresentation? {
        if let volume { return volume }
        if device.volumes.count == 1 { return device.volumes.first }
        return nil
    }

    private var shouldShowFATTelemetry: Bool {
        if detailModel.probedVolume != nil { return true }
        if let vol = telemetryTargetVolume {
            return vol.filesystemKind.isFATVariant
        }
        return false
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
                    BentoCard(title: "File Operations & Transfer", systemImage: "doc.on.doc", badge: volume != nil ? "Volume Active" : nil, badgeStyle: .blue) {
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
                    BentoCard(title: "Safety & Admission Policy", systemImage: "lock.shield", badge: device.isProtected ? "Protected" : "Eligible", badgeStyle: device.isProtected ? .amber : .emerald) {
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
                                Text("You can copy to an already mounted native volume. For an NTFS mount created by TernDrive, open Disk Operations for its copy, Finder, and eject controls.")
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

                // PartitionDoctor Live Diagnostic Card
                if volume == nil {
                    let deviceURL: URL? = device.locator.hasPrefix("/") ? URL(fileURLWithPath: device.locator) : URL(fileURLWithPath: "/dev/\(device.locator)")
                    PartitionDoctorCard(sourceImage: deviceURL, deviceName: device.name, allowRepair: !device.isProtected)
                        .accessibilityIdentifier("device.partition-doctor")
                }

                // Dedicated FAT / exFAT Boot Sector Telemetry Card
                if shouldShowFATTelemetry, let targetVol = telemetryTargetVolume {
                    FATBootSectorTelemetryCard(model: detailModel, volume: targetVol)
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
                        LabeledContent("Protection Enforcement", value: device.isProtected ? "Protected (Internal or macOS system disk)" : "External storage (Operations admitted)")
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
        .task(id: volume?.id ?? device.id) {
            detailModel.probe(device: device, volume: volume)
        }
        .accessibilityIdentifier("device.details")
    }
}

// MARK: - FAT / exFAT Boot Sector Telemetry Card

struct FATBootSectorTelemetryCard: View {
    let model: DeviceDetailModel
    let volume: VolumePresentation

    var body: some View {
        if let probed = model.probedVolume {
            switch probed {
            case .fat32(let fat32):
                BentoCard(
                    title: "FAT32 Boot Sector Telemetry",
                    subtitle: "Clean-room native Swift BPB binary parser (Zero subprocesses)",
                    systemImage: "speedometer",
                    badge: "FAT32 BPB Verified",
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
                                LabeledContent("Volume State") {
                                    StatusBadgePill(title: "Clean / Active", style: .emerald)
                                }
                            }
                        }
                        .font(.callout)
                        .textSelection(.enabled)
                    }
                }

            case .exfat(let exfat):
                BentoCard(
                    title: "exFAT Boot Sector Telemetry",
                    subtitle: "Clean-room native Swift VBR binary parser (Zero subprocesses)",
                    systemImage: "speedometer",
                    badge: exfat.isClean ? "exFAT VBR Verified · Clean" : "exFAT VBR Verified · Active / Dirty",
                    badgeStyle: exfat.isClean ? .emerald : .amber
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
                                LabeledContent("Volume State") {
                                    HStack(spacing: 6) {
                                        Text(String(format: "0x%04X", exfat.volumeFlags))
                                            .font(.caption.monospaced())
                                        StatusBadgePill(title: exfat.isClean ? "Clean" : "Active / Dirty", style: exfat.isClean ? .emerald : .amber)
                                    }
                                }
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
                                LabeledContent("Allocation Status", value: exfat.percentInUse == 0xFF ? "Not reported" : "\(exfat.percentInUse)% in use")
                            }
                        }
                        .font(.callout)
                        .textSelection(.enabled)
                    }
                }

            case .fat12(let bps, let cs, let clusters), .fat16(let bps, let cs, let clusters):
                BentoCard(
                    title: "\(volume.filesystem) Boot Sector Telemetry",
                    subtitle: "Clean-room native Swift BPB parser (Zero subprocesses)",
                    systemImage: "speedometer",
                    badge: "BPB Verified",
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
        } else if model.isProbing {
            BentoCard(
                title: "\(volume.filesystem) Boot Sector Telemetry",
                subtitle: "Clean-room native Swift BPB/VBR telemetry",
                systemImage: "speedometer",
                badge: "Probing",
                badgeStyle: .blue
            ) {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Probing boot sector BPB/VBR via pure Swift parser…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        } else {
            BentoCard(
                title: "\(volume.filesystem) Boot Sector Telemetry",
                subtitle: "Clean-room native Swift BPB/VBR telemetry",
                systemImage: "speedometer",
                badge: model.isElevatedHelperRequired ? "Elevated Privilege Required" : "Catalog Observation",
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
                        Text(model.probeError ?? "Direct character-device read requires elevated privileges. Volume identified from system catalog; attach as disk image or use helper for raw sector inspection.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

extension FilesystemKind {
    var isFATVariant: Bool {
        switch self {
        case .fat12, .fat16, .fat32, .exfat:
            return true
        default:
            return false
        }
    }
}

