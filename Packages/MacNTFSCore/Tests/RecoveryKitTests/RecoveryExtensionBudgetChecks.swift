import Foundation
import Synchronization
import Testing
@testable import RecoveryKit

struct RecoveryExtensionBudgetChecks {
    private typealias Hit = ParallelFileCarver.CarvedCandidate
    private static let base: UInt64 = 0x1_0000_2000
    private static let owned = 4096, cap = 8192, alignment = 128
    private static let lastStart = owned - alignment

    /// The probe lies beyond the original buffer, within both the first
    /// failed search and the final SQLite candidate.
    private final class Reader: Sendable {
        struct OutOfRange: Error {}
        let source: Data
        private let changeOnReread: Bool
        private let totals = Mutex((bytes: 0, visits: 0, rejected: false))
        var bytes: Int { totals.withLock { $0.bytes } }
        var visits: Int { totals.withLock { $0.visits } }
        var rejected: Bool { totals.withLock { $0.rejected } }

        init(_ source: Data, changeOnReread: Bool = false) {
            self.source = source
            self.changeOnReread = changeOnReread
        }

        func read(_ offset: UInt64, _ count: Int) throws -> Data {
            guard offset >= base, let start = Int(exactly: offset - base),
                  count > 0, start <= source.count, count <= source.count - start else {
                totals.withLock { $0.rejected = true }
                throw OutOfRange()
            }
            let probe = owned + 257
            let change = totals.withLock { value in
                value.bytes += count
                guard (start..<(start + count)).contains(probe) else { return false }
                value.visits += 1
                return changeOnReread && value.visits == 2
            }
            let first = source.startIndex + start
            var data = source.subdata(in: first..<(first + count))
            if change { data[probe - start] ^= 1 }
            return data
        }
    }

    private func image(length: Int, databaseBytes: Int? = nil) -> Data {
        // Neither the 6144-byte PNG chunk nor the MP4 free box completes a file.
        let headers: [Data] = [
            Data([0xff, 0xd8, 0xff, 0xe0]),
            Data("%PDF-1.7\n".utf8),
            Data([80, 75, 3, 4]),
            Data([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 24, 0]) + Data("IDAT".utf8),
            Data([0, 0, 0, 16]) + Data("ftypisom".utf8) + Data(repeating: 0, count: 4)
                + Data([0, 0, 24, 0]) + Data("free".utf8)
        ]
        var bytes = Data(repeating: 0x31, count: length)
        // Distinguish misplaced suffixes without introducing any terminal markers.
        for index in Self.owned..<length { bytes[index] = 0x61 + UInt8(index % 23) }
        for start in stride(from: 0, to: Self.owned, by: Self.alignment) {
            let header = headers[(start / Self.alignment) % headers.count]
            bytes.replaceSubrange(start..<(start + header.count), with: header)
        }
        if let databaseBytes {
            var db = Data(repeating: 0, count: 100)
            db.replaceSubrange(0..<16, with: "SQLite format 3\0".utf8)
            db[16] = 2
            db[31] = UInt8(databaseBytes / 512)
            bytes.replaceSubrange(Self.lastStart..<(Self.lastStart + db.count), with: db)
        }
        return (Data(repeating: 7, count: 17) + bytes).dropFirst(17)
    }

    private func scan(_ reader: Reader) throws -> [Hit] {
        try ParallelFileCarver.carveChunk(buffer: reader.source.prefix(Self.owned),
            chunkStart: Self.base, totalBytes: Self.base + UInt64(reader.source.count),
            maximumFileBytes: UInt64(Self.cap), sectorAlignment: Self.alignment,
            allowedKinds: nil, fastCancellation: nil, read: { try reader.read($0, $1) })
    }

    @Test(arguments: [4103, 8759, 16384])
    func interleavedMissesShareOneReadBudget(_ length: Int) throws {
        let reader = Reader(image(length: length))
        #expect(try scan(reader).isEmpty)
        #expect(reader.bytes > 0 && reader.bytes <= Self.owned + Self.cap)
        #expect(!reader.rejected)
    }

    @Test(arguments: [1024, 8192])
    func laterCandidateCanEndInsideOrBeyondTheCachedRange(_ size: Int) throws {
        let source = image(length: Self.lastStart + size, databaseBytes: size)
        let reader = Reader(source)
        let expected = Hit(kind: .sqlite, offsetInSource: Self.base + UInt64(Self.lastStart),
                           byteCount: UInt64(size), data: Data(source.suffix(size)))
        #expect(try scan(reader) == [expected])
        #expect(reader.bytes <= Self.owned + Self.cap + size)
        #expect(reader.visits == 2 && !reader.rejected)
    }

    @Test func changedCachedPayloadFailsDuringFinalVerification() {
        let source = image(length: Self.lastStart + Self.cap, databaseBytes: Self.cap)
        let reader = Reader(source, changeOnReread: true)
        #expect(throws: RecoveryFailure.sourceChanged) { try scan(reader) }
        #expect(reader.visits == 2 && !reader.rejected)
        #expect(reader.bytes <= Self.owned + 2 * Self.cap)
    }

    @Test func aMissingLastByteCannotBeReadOrEmitted() throws {
        let reader = Reader(image(length: Self.lastStart + Self.cap - 1, databaseBytes: Self.cap))
        #expect(try scan(reader).isEmpty)
        #expect(!reader.rejected && reader.bytes <= Self.owned + Self.cap)
    }
}
