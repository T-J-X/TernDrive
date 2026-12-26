import BootMediaKit
import Testing

@Test func verbatimHybridImageMustBindExactlyOneMatchingSourceDigest() throws {
    let digest = String(repeating: "a", count: 64)
    let range = BootImageRange(offset: 0, byteCount: 65_536, sha256: digest)
    let actual = BootImageDescriptor(kind: .linuxHybrid, logicalByteCount: 65_536, ranges: [range], sourceISOHash: digest)
    try actual.validate()
    let misidentified = BootImageDescriptor(kind: .linuxHybrid, logicalByteCount: 65_536, ranges: [range],
                                             sourceISOHash: String(repeating: "b", count: 64))
    #expect(throws: BootMediaError.invalidLayout) { try misidentified.validate() }
}
