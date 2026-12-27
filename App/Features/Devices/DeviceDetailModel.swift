import DiskDiscovery
import DiskDomain
import Foundation
import Observation

/// Display state only. The catalog owns every device observation and rejects
/// obsolete attachment identities before and after the asynchronous read.
@MainActor @Observable
final class DeviceDetailModel {
    private var observation: BootInspectionRequest?
    private var generation = UUID()
    private var header: InspectedBootHeader?
    private(set) var isProbing = false

    /// SwiftUI can render a new selection before its task starts. Avoid
    /// presenting that interval as an unsuccessful verification.
    func isAwaitingResult(for request: BootInspectionRequest?) -> Bool {
        guard let request else { return false }
        return observation != request || isProbing
    }

    func value(for request: BootInspectionRequest?) -> InspectedBootHeader? {
        guard let request, observation == request else { return nil }
        return header
    }

    func probe(_ request: BootInspectionRequest?,
               read: @MainActor (BootInspectionRequest) async -> InspectedBootHeader?) async {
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
        guard !Task.isCancelled, let result, request.accepts(result) else { return }
        header = result
    }
}

extension FilesystemKind {
    var supportsBootInspection: Bool { isFATVariant || self == .ntfs }

    var isFATVariant: Bool {
        switch self {
        case .fat12, .fat16, .fat32, .exfat: true
        default: false
        }
    }
}
