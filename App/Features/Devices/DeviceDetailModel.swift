import DiskDiscovery
import DiskDomain
import Foundation
import Observation

/// Display state only. The catalog owns every device observation and rejects
/// obsolete attachment identities before and after the asynchronous read.
@MainActor @Observable
final class DeviceDetailModel {
    private var observation: FATInspectionRequest?
    private var generation = UUID()
    private var header: FATBootSectorProbe.ProbedVolume?
    private(set) var isProbing = false

    func value(for request: FATInspectionRequest?) -> FATBootSectorProbe.ProbedVolume? {
        guard let request, observation == request else { return nil }
        return header
    }

    func probe(_ request: FATInspectionRequest?,
               read: @MainActor (FATInspectionRequest) async -> FATBootSectorProbe.ProbedVolume?) async {
        let token = UUID()
        generation = token
        observation = request
        header = nil
        isProbing = false
        guard let request, !Task.isCancelled else { return }
        isProbing = true
        let result = await read(request)
        guard generation == token else { return }
        isProbing = false
        guard !Task.isCancelled else { return }
        header = result
    }
}

extension FilesystemKind {
    var isFATVariant: Bool {
        switch self {
        case .fat12, .fat16, .fat32, .exfat: true
        default: false
        }
    }
}
