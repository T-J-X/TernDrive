import Foundation
import Testing
@testable import RecoveryKit

/// Each direct parser starts with a fresh cursor. The worker shares its
/// extension window across the same aligned starts in nonzero-based slices.
struct RecoveryMarkerSearchChecks {
    private struct Format {
        let kind: ParallelFileCarver.CarvedFileKind
        let header: Data
        let parse: (Data, Int, UInt64) -> Data?
    }

    private let pdf = Format(kind: .pdf, header: Data("%PDF-1.7\n".utf8), parse: ParallelFileCarver.carvePDF)
    private let zip = Format(kind: .zip, header: Data([80, 75, 3, 4]), parse: ParallelFileCarver.carveZIP)
    private let jpeg = Format(kind: .jpeg, header: Data([0xff, 0xd8, 0xff]), parse: ParallelFileCarver.carveJPEG)
    private let cap = 2048

    private func eocd(comment: Int = 0) -> Data {
        var record = Data([80, 75, 5, 6]) + Data(repeating: 0, count: 16)
        record.append(contentsOf: [UInt8(truncatingIfNeeded: comment), UInt8(comment >> 8)])
        record.append(Data(repeating: 0x61, count: comment))
        return record
    }

    private func compare(_ starts: [Format], marker: Data, at position: Int, expected: Range<Int>) throws {
        let base: UInt64 = 12_288
        let limit = UInt64(cap)
        var bytes = Data(repeating: 0x31, count: 4096)
        for (i, format) in starts.enumerated() {
            let offset = i * 512
            bytes.replaceSubrange(offset..<(offset + format.header.count), with: format.header)
        }
        bytes.replaceSubrange(position..<(position + marker.count), with: marker)
        let full = (Data(repeating: 0, count: 17) + bytes).dropFirst(17)
        let initial = full.prefix(starts.count * 512)

        // Every successful candidate in these fixtures extends past the final
        // header. A complete initial candidate wins over any cached lookahead.
        var reference: ParallelFileCarver.CarvedCandidate?
        for (i, format) in starts.enumerated() {
            let offset = i * 512
            if let data = format.parse(initial, offset, limit) ?? format.parse(full, offset, limit) {
                reference = .init(kind: format.kind, offsetInSource: base + UInt64(offset),
                                  byteCount: UInt64(data.count), data: data)
                break
            }
        }
        let hit = try #require(reference)
        #expect(hit.offsetInSource == base + UInt64(expected.lowerBound))
        #expect(hit.data == bytes.subdata(in: expected))

        let actual = try ParallelFileCarver.carveChunk(buffer: initial, chunkStart: base,
            totalBytes: base + UInt64(full.count), maximumFileBytes: limit,
            allowedKinds: Set(starts.map(\.kind)), read: { offset, count in
                guard offset >= base, let start = Int(exactly: offset - base), count > 0,
                      start <= full.count, count <= full.count - start else { throw RecoveryFailure.sourceChanged }
                return full.dropFirst(start).prefix(count)
            })
        #expect(actual == [hit])
    }

    @Test(arguments: 1...7)
    func pdfMarkerAndLineEndingAtTheCandidateLimit(_ beforeLimit: Int) throws {
        let marker = Data("%%EOF\r\n".utf8)
        let position = cap - beforeLimit
        // Five bytes are enough to finish the first document. Otherwise the
        // second start must recover the complete marker and the complete CRLF.
        let expected = beforeLimit < 5 ? 512..<(position + marker.count) : 0..<cap
        try compare([pdf, pdf], marker: marker, at: position, expected: expected)
    }

    @Test(arguments: 1...21)
    func splitZipFixedRecordCanFinishAtTheNextStart(_ beforeLimit: Int) throws {
        let position = cap - beforeLimit
        try compare([zip, zip], marker: eocd(), at: position, expected: 512..<(position + 22))
    }

    @Test(arguments: [0, 1, 127, 255, 256, 257])
    func zipCommentIsReconsideredUntilComplete(_ available: Int) throws {
        let marker = eocd(comment: 257)
        let position = cap - 22 - available
        let start = available == 257 ? 0 : 512
        try compare([zip, zip], marker: marker, at: position, expected: start..<(position + marker.count))
    }

    @Test func failedSearchesCannotHideAMarkerOfAnotherFormat() throws {
        try compare([pdf, zip, jpeg], marker: Data([0xff, 0xd9]), at: 1792, expected: 1024..<1794)
        try compare([zip, jpeg, pdf], marker: Data("%%EOF\n".utf8), at: 1792, expected: 1024..<1798)
        try compare([jpeg, pdf, zip], marker: eocd(), at: 1792, expected: 1024..<1814)
    }

    @Test func earlierMissDoesNotExtendAnAlreadyCompleteInitialPDF() throws {
        let marker = Data("%%EOF\n".utf8) + Data(repeating: 0x41, count: 256) + Data("%%EOF\n".utf8)
        try compare([zip, pdf], marker: marker, at: 900, expected: 512..<906)
    }
}
