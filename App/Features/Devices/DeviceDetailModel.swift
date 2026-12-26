import DiskDiscovery
import DiskDomain
import Foundation
import Observation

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

extension FilesystemKind {
    public var isFATVariant: Bool {
        switch self {
        case .fat12, .fat16, .fat32, .exfat:
            return true
        default:
            return false
        }
    }
}
