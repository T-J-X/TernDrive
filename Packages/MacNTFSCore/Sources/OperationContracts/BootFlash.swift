import Foundation
#if os(macOS)
import CryptoKit
#endif
import DiskDomain
import BootMediaKit

/// The helper's whole-device review, bound to one inspected source and attachment.
public struct BootFlashPlan: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let requestID: UUID
    public let clientSessionID: UUID
    public let helperEpoch: UUID
    public let target: DiskIdentity
    public let affectedIdentities: [DiskIdentity]
    public let geometry: DiskGeometry
    public let topologyRevision: UInt64
    public let image: BootImageDescriptor
    /// Linux images retain their embedded layout; only obsolete target-end metadata is cleared.
    public let trailingClearByteCount: UInt64
    public let createdAt: Date
    public let expiresAt: Date
    public var digest: String

    public init(id: UUID = UUID(), requestID: UUID, clientSessionID: UUID, helperEpoch: UUID,
                target: DiskIdentity, affectedIdentities: [DiskIdentity], geometry: DiskGeometry,
                topologyRevision: UInt64, image: BootImageDescriptor, trailingClearByteCount: UInt64,
                createdAt: Date, expiresAt: Date, digest: String = "") {
        self.id = id; self.requestID = requestID; self.clientSessionID = clientSessionID
        self.helperEpoch = helperEpoch; self.target = target; self.affectedIdentities = affectedIdentities
        self.geometry = geometry; self.topologyRevision = topologyRevision; self.image = image
        self.trailingClearByteCount = trailingClearByteCount
        self.createdAt = createdAt; self.expiresAt = expiresAt; self.digest = digest
    }

    #if os(macOS)
    public func canonicalDigest() throws -> String {
        var value = self; value.digest = ""
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(value)).map { String(format: "%02x", $0) }.joined()
    }
    #endif
}

/// Accepted flash attempts remain queryable across app disconnects and helper restarts.
public struct BootFlashStatus: Codable, Equatable, Sendable, Identifiable {
    public enum Phase: String, Codable, Sendable {
        case accepted, unmounting, writing, verifying, ejecting
        case ejected, cancelledBeforeWrite, failedBeforeWrite, failedAfterWrite, outcomeUnknown
        public var isTerminal: Bool {
            switch self {
            case .ejected, .cancelledBeforeWrite, .failedBeforeWrite, .failedAfterWrite, .outcomeUnknown: true
            default: false
            }
        }
    }
    public let id: UUID
    public let requestID: UUID
    public let planID: UUID
    public let planDigest: String
    public let target: DiskIdentity
    public var phase: Phase
    public var completedBytes: UInt64
    public let totalBytes: UInt64
    public var mutationMayHaveBegun: Bool
    public var failure: HelperFailure?
    public var resourcesReleased: Bool

    public init(id: UUID = UUID(), requestID: UUID, planID: UUID, planDigest: String, target: DiskIdentity,
                phase: Phase = .accepted, completedBytes: UInt64 = 0, totalBytes: UInt64,
                mutationMayHaveBegun: Bool = false, failure: HelperFailure? = nil, resourcesReleased: Bool = false) {
        self.id = id; self.requestID = requestID; self.planID = planID; self.planDigest = planDigest
        self.target = target; self.phase = phase; self.completedBytes = completedBytes; self.totalBytes = totalBytes
        self.mutationMayHaveBegun = mutationMayHaveBegun; self.failure = failure; self.resourcesReleased = resourcesReleased
    }
}

/// Unknown or pending is never permission to repeat a destructive commit.
public enum BootFlashLookup: Codable, Sendable {
    case pending
    case rejected(HelperFailure)
    case operation(BootFlashStatus)
    case unknown
}

/// These are writer capabilities; ISO inspection supplies firmware/architecture details separately.
public struct BootFlashAvailability: Codable, Equatable, Sendable {
    public let available: Bool
    public let supportedKinds: [BootImageKind]
    public init(available: Bool, supportedKinds: [BootImageKind]) {
        self.available = available; self.supportedKinds = supportedKinds
    }
}
