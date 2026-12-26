import Foundation
#if os(macOS)
import CryptoKit
#endif

/// Fixed bounds shared by both ends of the authenticated transport.
public enum TransportLimits {
    public static let messageBytes = 65_536
    public static let stringBytes = 4_096
    public static let collectionCount = 256
    public static let nestingDepth = 16
    public static let eventWindow = 128
    public static let connections = 8
    public static let pendingPlans = 16
    public static let requestsPerMinute = 120
    public static let outstandingRequests = 4
}

/// A payload failed the wire contract before admission.
public enum EnvelopeError: Error, Equatable, Sendable {
    case oversized, malformed, duplicateField, excessiveNesting, excessiveCollection, excessiveString
    case unknownOrNoncanonicalField
}

/// Bounded JSON with duplicate rejection and exact schema round-trip validation.
/// Unknown fields at any depth are rejected instead of Codable's usual ignore behavior.
public enum StrictEnvelope {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        try validate(data)
        return data
    }

    public static func decode<T: Codable>(_ type: T.Type, from data: Data) throws -> T {
        try validate(data)
        let result = try JSONDecoder().decode(type, from: data)
        let encoded = try encode(result)
        let source = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        let canonical = try JSONSerialization.jsonObject(with: encoded, options: [.fragmentsAllowed])
        guard sameSchema(source, canonical) else { throw EnvelopeError.unknownOrNoncanonicalField }
        return result
    }

    #if os(macOS)
    public static func digest<T: Encodable>(_ value: T) throws -> String {
        SHA256.hash(data: try encode(value)).map { String(format: "%02x", $0) }.joined()
    }
    #endif

    public static func validate(_ data: Data) throws {
        guard data.count <= TransportLimits.messageBytes else { throw EnvelopeError.oversized }
        var scanner = JSONScanner(bytes: Array(data))
        try scanner.value(depth: 0)
        scanner.whitespace()
        guard scanner.offset == scanner.bytes.count else { throw EnvelopeError.malformed }
    }

    private static func sameSchema(_ source: Any, _ encoded: Any) -> Bool {
        if let source = source as? [String: Any], let encoded = encoded as? [String: Any] {
            return Set(source.keys) == Set(encoded.keys) && source.allSatisfy { key, value in
                encoded[key].map { sameSchema(value, $0) } ?? false
            }
        }
        if let source = source as? [Any], let encoded = encoded as? [Any] {
            return source.count == encoded.count && zip(source, encoded).allSatisfy(sameSchema)
        }
        // Codable has already validated scalar types and enum cases. Comparing scalar equality
        // would incorrectly demand that Set<Enum> retain its arbitrary wire-array ordering.
        return !(source is [String: Any]) && !(source is [Any]) && !(encoded is [String: Any]) && !(encoded is [Any])
    }
}

private struct JSONScanner {
    let bytes: [UInt8]
    var offset = 0

    mutating func whitespace() {
        while offset < bytes.count, [9, 10, 13, 32].contains(bytes[offset]) { offset += 1 }
    }

    mutating func consume(_ byte: UInt8) throws {
        whitespace()
        guard offset < bytes.count, bytes[offset] == byte else { throw EnvelopeError.malformed }
        offset += 1
    }

    mutating func string() throws -> String {
        whitespace()
        let start = offset
        try consume(34)
        var escaped = false
        while offset < bytes.count {
            let byte = bytes[offset]
            offset += 1
            if !escaped && byte == 34 {
                guard offset - start <= TransportLimits.stringBytes * 6 + 2 else { throw EnvelopeError.excessiveString }
                let data = Data(bytes[start..<offset])
                guard let value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? String else {
                    throw EnvelopeError.malformed
                }
                guard value.utf8.count <= TransportLimits.stringBytes else { throw EnvelopeError.excessiveString }
                return value
            }
            if !escaped && byte == 92 { escaped = true } else { escaped = false }
        }
        throw EnvelopeError.malformed
    }

    mutating func value(depth: Int) throws {
        guard depth <= TransportLimits.nestingDepth else { throw EnvelopeError.excessiveNesting }
        whitespace()
        guard offset < bytes.count else { throw EnvelopeError.malformed }
        switch bytes[offset] {
        case 34: _ = try string()
        case 123:
            offset += 1
            whitespace()
            if offset < bytes.count, bytes[offset] == 125 { offset += 1; return }
            var keys = Set<String>()
            while true {
                let key = try string()
                guard keys.insert(key).inserted else { throw EnvelopeError.duplicateField }
                guard keys.count <= TransportLimits.collectionCount else { throw EnvelopeError.excessiveCollection }
                try consume(58)
                try value(depth: depth + 1)
                whitespace()
                guard offset < bytes.count else { throw EnvelopeError.malformed }
                if bytes[offset] == 125 { offset += 1; return }
                try consume(44)
            }
        case 91:
            offset += 1
            whitespace()
            if offset < bytes.count, bytes[offset] == 93 { offset += 1; return }
            var count = 0
            while true {
                count += 1
                guard count <= TransportLimits.collectionCount else { throw EnvelopeError.excessiveCollection }
                try value(depth: depth + 1)
                whitespace()
                guard offset < bytes.count else { throw EnvelopeError.malformed }
                if bytes[offset] == 93 { offset += 1; return }
                try consume(44)
            }
        default:
            let start = offset
            while offset < bytes.count, ![9, 10, 13, 32, 44, 93, 125].contains(bytes[offset]) { offset += 1 }
            guard start < offset else { throw EnvelopeError.malformed }
            _ = try JSONSerialization.jsonObject(with: Data(bytes[start..<offset]), options: [.fragmentsAllowed])
        }
    }
}
