import DiskDomain
import Foundation

/// Supported user-supplied protectors; this vocabulary never authorizes writes.
public enum BitLockerCredentialKind: UInt8, Codable, Sendable, CaseIterable {
    case password = 1
    case recoveryPassword = 2
}

/// Bounded transient secret. Deliberately has no Codable conformance or revealing description.
/// UI strings and transport copies must be discarded promptly; Swift does not guarantee zeroization.
public struct BitLockerCredential: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let kind: BitLockerCredentialKind
    private let bytes: Data

    /// Validates a password or eight six-digit recovery groups, without retaining invalid input.
    public init(kind: BitLockerCredentialKind, text: String) throws {
        guard (1...1024).contains(text.utf8.count) else { throw BitLockerAccessError.invalidPassword }
        let input: String
        switch kind {
        case .password:
            input = text
        case .recoveryPassword:
            let digits = text.filter { $0 != "-" && $0 != " " }
            guard digits.utf8.count == 48, digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw BitLockerAccessError.invalidRecoveryPassword
            }
            let values = Array(digits.utf8)
            var groups: [String] = []
            for offset in stride(from: 0, to: 48, by: 6) {
                let group = String(decoding: values[offset..<(offset + 6)], as: UTF8.self)
                guard let number = UInt32(group), number <= 720_885, number.isMultiple(of: 11) else {
                    throw BitLockerAccessError.invalidRecoveryPassword
                }
                groups.append(group)
            }
            input = groups.joined(separator: "-")
        }
        let value = Data(input.utf8)
        guard (1...1024).contains(value.count), !value.contains(0) else {
            throw BitLockerAccessError.invalidPassword
        }
        self.kind = kind
        bytes = value
    }

    /// Validates a bounded, exact credential frame received outside any journaled request envelope.
    public init(transientTransportFrame frame: Data) throws {
        guard (9...1032).contains(frame.count) else { throw BitLockerAccessError.invalidPassword }
        guard frame.prefix(4).elementsEqual([0x42, 0x44, 0x45, 0x31]), frame[5] == 0,
              let kind = BitLockerCredentialKind(rawValue: frame[4]),
              Int(frame[6]) * 256 + Int(frame[7]) == frame.count - 8,
              kind != .recoveryPassword || frame.count == 63,
              let text = String(data: frame.dropFirst(8), encoding: .utf8) else {
            throw BitLockerAccessError.invalidPassword
        }
        try self.init(kind: kind, text: text)
        guard transientTransportFrame() == frame else { throw BitLockerAccessError.invalidPassword }
    }

    /// The sole transport frame: BDE1, protector byte, zero reserved byte, big-endian length, UTF-8.
    /// Pass separately over authenticated XPC straight into the worker's private pipe; never journal it.
    public func transientTransportFrame() -> Data {
        var frame = Data([0x42, 0x44, 0x45, 0x31, kind.rawValue, 0,
                          UInt8(bytes.count >> 8), UInt8(bytes.count & 0xff)])
        frame.append(bytes)
        return frame
    }

    public var description: String { "BitLockerCredential(<redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["kind": kind]) }
}

/// User-facing errors contain categories only, never credentials or parser error backtraces.
public enum BitLockerAccessError: String, Error, Codable, Sendable, Equatable {
    case invalidPassword, invalidRecoveryPassword, incorrectCredential, unsupportedVolume
    case unavailable, unsafeAttachment, attachmentChanged, busy, outcomeUnknown
}

/// Readiness comes from the authenticated helper's installed provider closure.
public enum BitLockerUnavailableReason: String, Codable, Sendable {
    case helperUnavailable, providerNotInstalled, providerNotQualified, hostUnsupported
}

/// Availability is a bounded value; arbitrary provider output cannot enter UI or persistence.
public enum BitLockerAccessAvailability: Codable, Sendable, Equatable {
    case available
    case unavailable(BitLockerUnavailableReason)
}

/// A nonsecret operation snapshot suitable for persistence and reconnect.
public struct BitLockerAccessStatus: Codable, Sendable, Equatable {
    public enum Phase: String, Codable, Sendable {
        case preparing, unlocking, mounted, unmounting, unmounted, ejecting, ejected, externallyRemoved
        case failedBeforeMount, outcomeUnknown
    }
    public let operationID: UUID
    public let requestID: UUID
    public let target: DiskIdentity
    public let phase: Phase
    public let mount: MountIdentity?
    public let failure: BitLockerAccessError?
    /// Current helper-owned executor context, never inferred from a historical phase.
    public let canEject: Bool

    public init(operationID: UUID, requestID: UUID, target: DiskIdentity, phase: Phase, mount: MountIdentity? = nil,
                failure: BitLockerAccessError? = nil, canEject: Bool = false) {
        self.operationID = operationID
        self.requestID = requestID
        self.target = target
        self.phase = phase
        self.mount = mount
        self.failure = failure
        self.canEject = canEject
    }
}

/// Authenticated helper boundary. Device identity is helper-issued; no paths or commands are accepted.
/// Implementations keep credential bytes out of request hashes, logs, errors and durable state.
public protocol BitLockerAccessServicing: Sendable {
    func availability() async -> BitLockerAccessAvailability
    func unlockReadOnly(requestID: UUID, target: DiskIdentity,
                        credential: BitLockerCredential) async throws -> BitLockerAccessStatus
    func status(requestID: UUID) async throws -> BitLockerAccessStatus?
    func listStatuses() async throws -> [BitLockerAccessStatus]
    func unmount(operationID: UUID) async throws -> BitLockerAccessStatus
    func eject(operationID: UUID) async throws -> BitLockerAccessStatus
    func stop() async
}

public extension BitLockerAccessServicing {
    /// Stateless test services need no connection teardown.
    func stop() async {}
}
