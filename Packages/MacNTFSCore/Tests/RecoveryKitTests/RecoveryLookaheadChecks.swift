import Foundation
import Synchronization
import Testing
@testable import RecoveryKit

struct RecoveryLookaheadChecks {
    private typealias Kind = ParallelFileCarver.CarvedFileKind
    private typealias Hit = ParallelFileCarver.CarvedCandidate

    /// The first search sees the original boundary. Subsequent reads see
    /// a change strictly beyond the bytes of the original candidate.
    private final class Reader: Sendable {
        struct OutOfRange: Error {}
        let original: Data
        let later: Data
        let boundary: Int
        private let observed = Mutex(false)

        init(_ original: Data, _ later: Data, boundary: Int) {
            self.original = original
            self.later = later
            self.boundary = boundary
        }

        func read(_ offset: UInt64, _ count: Int) throws -> Data {
            guard let start = Int(exactly: offset), count > 0, start <= original.count,
                  count <= original.count - start, original.count == later.count else { throw OutOfRange() }
            let range = start..<(start + count)
            let changed = observed.withLock { seen in
                let wasSeen = seen
                if range.contains(boundary) { seen = true }
                return wasSeen
            }
            return (changed ? later : original).subdata(in: range)
        }
    }

    private func check(_ kind: Kind, original: Data, later: Data,
                       end: Int, boundary: Int, laterEnd: Int) throws {
        func scan(_ reader: Reader) throws -> [Hit] {
            try ParallelFileCarver.carveChunk(buffer: original.prefix(4096), chunkStart: 0,
                totalBytes: UInt64(original.count), maximumFileBytes: 8192, allowedKinds: [.jpeg, kind],
                read: { try reader.read($0, $1) })
        }
        func hit(_ bytes: Data, through stop: Int) -> Hit {
            Hit(kind: kind, offsetInSource: 512, byteCount: UInt64(stop - 512),
                data: bytes.subdata(in: 512..<stop))
        }

        #expect(original.prefix(end) == later.prefix(end))
        #expect(try scan(Reader(original, original, boundary: boundary)) == [hit(original, through: end)])
        let fresh = ParallelFileCarver.carve(in: later, maximumFileBytes: 8192, allowedKinds: [kind])
        #expect(fresh == [hit(later, through: laterEnd)])
        #expect(throws: RecoveryFailure.sourceChanged) {
            try scan(Reader(original, later, boundary: boundary))
        }
    }

    private func image() -> Data {
        var bytes = Data(repeating: 0, count: 8704)
        // A JPEG with no EOI primes the cache through byte 8191.
        bytes.replaceSubrange(0..<4, with: [0xff, 0xd8, 0xff, 0xe0])
        return bytes
    }

    @Test func laterPDFRevisionChangesTheCachedEndpoint() throws {
        var original = image()
        original.replaceSubrange(512..<521, with: "%PDF-1.7\n".utf8)
        original.replaceSubrange(5000..<5005, with: "%%EOF".utf8)
        var later = original
        later.replaceSubrange(6000..<6005, with: "%%EOF".utf8)
        try check(.pdf, original: original, later: later, end: 5005, boundary: 6000, laterEnd: 6005)
    }

    @Test func nextMovieBecomingAMediaBoxChangesTheCachedEndpoint() throws {
        var original = image()
        let fileType = Data([0, 0, 0, 16]) + Data("ftypisom0000".utf8)
        original.replaceSubrange(512..<528, with: fileType)
        original.replaceSubrange(528..<536, with: Data([0, 0, 0x11, 0x80]) + Data("mdat".utf8))
        original.replaceSubrange(5008..<5016, with: Data([0, 0, 0, 64]) + Data("moov".utf8))
        original.replaceSubrange(5072..<5088, with: fileType)
        var later = original
        later.replaceSubrange(5076..<5080, with: "mdat".utf8)
        try check(.mp4, original: original, later: later, end: 5072, boundary: 5076, laterEnd: 5088)
    }
}
