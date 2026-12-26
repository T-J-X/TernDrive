import BitLockerAccess
import Foundation
import Testing

@Suite struct BitLockerCredentialTests {
    @Test func boundedPasswordFrameAndRedaction() throws {
        let credential = try BitLockerCredential(kind: .password, text: "fixture-only-π")
        let frame = credential.transientTransportFrame()
        #expect(frame.prefix(6) == Data([0x42, 0x44, 0x45, 0x31, 1, 0]))
        #expect(try BitLockerCredential(transientTransportFrame: frame).transientTransportFrame() == frame)
        #expect(!String(describing: credential).contains("fixture-only"))
        #expect(!String(reflecting: credential).contains("fixture-only"))
        #expect(Mirror(reflecting: credential).children.count == 1)
    }

    @Test func recoveryGroupsValidateDivisibilityAndRange() throws {
        let text = Array(repeating: "000011", count: 8).joined(separator: "-")
        let credential = try BitLockerCredential(kind: .recoveryPassword, text: text)
        #expect(credential.transientTransportFrame().count == 63)
        #expect(try BitLockerCredential(transientTransportFrame: credential.transientTransportFrame()).kind == .recoveryPassword)
        #expect(throws: BitLockerAccessError.invalidRecoveryPassword) {
            try BitLockerCredential(kind: .recoveryPassword, text: text.replacingOccurrences(of: "000011", with: "000012"))
        }
        #expect(throws: BitLockerAccessError.invalidRecoveryPassword) {
            try BitLockerCredential(kind: .recoveryPassword, text: Array(repeating: "999999", count: 8).joined(separator: "-"))
        }
    }

    @Test(arguments: ["", "a\0b", String(repeating: "x", count: 1025)])
    func rejectsInvalidPassword(_ text: String) {
        #expect(throws: BitLockerAccessError.invalidPassword) {
            try BitLockerCredential(kind: .password, text: text)
        }
    }

    @Test func rejectsMalformedAndTrailingTransportBytes() throws {
        let good = try BitLockerCredential(kind: .password, text: "fixture-only").transientTransportFrame()
        var mutations: [Data] = [good.dropLast(), good + Data([0]), Data(repeating: 0, count: 1033)]
        for offset in [0, 4, 5, 6, 7] {
            var bad = good
            bad[offset] ^= 0x7f
            mutations.append(bad)
        }
        var invalidUTF8 = good
        invalidUTF8[8] = 0xff
        mutations.append(invalidUTF8)
        for frame in mutations {
            #expect(throws: BitLockerAccessError.invalidPassword) {
                try BitLockerCredential(transientTransportFrame: frame)
            }
        }
    }
}
