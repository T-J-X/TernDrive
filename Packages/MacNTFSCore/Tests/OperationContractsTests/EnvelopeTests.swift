import Testing
import Foundation
import DiskDomain
@testable import OperationContracts

struct EnvelopeTests {
    @Test func requestRoundTrip() throws {
        let request = HelperRequest(body: .handshake(versions: [HelperProtocolIdentity.version]))
        let result = try StrictEnvelope.decode(HelperRequest.self, from: StrictEnvelope.encode(request))
        #expect(result.requestID == request.requestID)
    }

    @Test(arguments: ["{\"a\":1,\"a\":2}", "{\"a\":1,\"\\u0061\":2}", "{\"a\":{\"b\":1,\"b\":2}}"])
    func duplicateKeysRejected(_ json: String) {
        #expect(throws: EnvelopeError.duplicateField) { try StrictEnvelope.validate(Data(json.utf8)) }
    }

    @Test func unknownNestedFieldRejected() throws {
        let request = HelperRequest(body: .handshake(versions: [HelperProtocolIdentity.version]))
        let data = try StrictEnvelope.encode(request)
        let versions = "\"versions\":[\(HelperProtocolIdentity.version)]"
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: versions, with: versions + ",\"executable\":\"/bin/sh\"")
        #expect(throws: EnvelopeError.unknownOrNoncanonicalField) {
            try StrictEnvelope.decode(HelperRequest.self, from: Data(text.utf8))
        }
    }

    @Test func oversizedDepthCollectionAndStringsRejected() {
        #expect(throws: EnvelopeError.oversized) { try StrictEnvelope.validate(Data(repeating: 32, count: 65_537)) }
        let nesting = String(repeating: "[", count: 18) + "0" + String(repeating: "]", count: 18)
        #expect(throws: EnvelopeError.excessiveNesting) { try StrictEnvelope.validate(Data(nesting.utf8)) }
        let array = "[" + Array(repeating: "0", count: 257).joined(separator: ",") + "]"
        #expect(throws: EnvelopeError.excessiveCollection) { try StrictEnvelope.validate(Data(array.utf8)) }
        let string = "\"" + String(repeating: "x", count: 4097) + "\""
        #expect(throws: EnvelopeError.excessiveString) { try StrictEnvelope.validate(Data(string.utf8)) }
    }

    @Test func malformedAndUnknownEnumRejected() {
        for text in ["{} trailing", "{\"a\":}", "[1,]", "\"unterminated"] {
            #expect(throws: (any Error).self) { try StrictEnvelope.validate(Data(text.utf8)) }
        }
        #expect(throws: (any Error).self) { try StrictEnvelope.decode(HelperFailure.self, from: Data("\"runShell\"".utf8)) }
    }

    @Test func signingRequirementsRejectBroadOrWrongPeers() {
        let hash = String(repeating: "a", count: 40)
        #expect(PeerSigningPolicy.isSpecific("identifier \"personal.macntfs.app\" and certificate leaf = H\"\(hash)\"", peer: .application))
        #expect(PeerSigningPolicy.isSpecific("identifier \"personal.macntfs.helper\" and cdhash H\"\(hash)\"", peer: .helper))
        for requirement in ["true", "anchor apple generic", "identifier \"personal.macntfs.app\"", "identifier \"personal.macntfs.helper\" and cdhash H\"\(hash)\" or true"] {
            #expect(!PeerSigningPolicy.isSpecific(requirement, peer: .helper))
        }
        #expect(!PeerSigningPolicy.isSpecific("identifier \"personal.macntfs.app\" and cdhash H\"\(hash)\"", peer: .helper))
    }

    @Test func protectedCatalogRoundTripsUnorderedReasons() throws {
        let disk = DiskSnapshot(identity: .init(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "disk1"),
            displayName: "Protected", kind: .physical, protectionReasons: [.internalMedia, .startup, .system, .recovery, .activeBackup])
        for _ in 0..<200 {
            let value = CatalogSnapshot(revision: 1, disks: [disk])
            let decoded = try StrictEnvelope.decode(CatalogSnapshot.self, from: StrictEnvelope.encode(value))
            #expect(decoded == value)
        }
    }
}
