import Foundation
import Synchronization
import Testing
@testable import RecoveryKit

struct RecoverySQLiteHeaderChecks {
    private typealias Hit = ParallelFileCarver.CarvedCandidate
    private static let base: UInt64 = 0x1_0000_2000

    private final class Reader: Sendable {
        struct OutOfRange: Error {}
        let bytes: Data
        let short: Bool
        private let furthest = Mutex(0)
        var end: Int { furthest.withLock { $0 } }

        init(_ bytes: Data, short: Bool = false) {
            self.bytes = bytes
            self.short = short
        }

        func read(_ offset: UInt64, _ count: Int) throws -> Data {
            guard offset >= base, let start = Int(exactly: offset - base), count > 0,
                  start <= bytes.count, count <= bytes.count - start else { throw OutOfRange() }
            furthest.withLock { $0 = max($0, start + count) }
            let first = bytes.startIndex + start
            return bytes.subdata(in: first..<(first + count - (short ? 1 : 0)))
        }
    }

    private func database(pages: Int = 1) -> Data {
        var bytes = Data(repeating: 0, count: pages * 512)
        bytes.replaceSubrange(0..<16, with: "SQLite format 3\0".utf8)
        bytes[16] = 2
        withUnsafeBytes(of: UInt32(pages).bigEndian) { bytes.replaceSubrange(28..<32, with: $0) }
        bytes[bytes.count - 1] = 0x7b
        return bytes
    }

    private func scan(_ prefix: Data, _ reader: Reader, limit: UInt64 = .max) throws -> [Hit] {
        let slice = (Data(repeating: 0, count: 17) + prefix).dropFirst(17)
        return try ParallelFileCarver.carveChunk(buffer: slice, chunkStart: Self.base,
            totalBytes: Self.base + UInt64(reader.bytes.count), maximumFileBytes: limit,
            allowedKinds: [.sqlite], read: { try reader.read($0, $1) })
    }

    @Test func completeMagicCanExtendEveryPartialHeaderWithMatchingZeroCounters() throws {
        let db = database()
        let hit = Hit(kind: .sqlite, offsetInSource: Self.base, byteCount: 512, data: db)
        for size in 16..<100 {
            let reader = Reader(db)
            #expect(try scan(db.prefix(size), reader, limit: 512) == [hit])
            #expect(reader.end == 512)
        }
    }

    @Test func matchingNonzeroCountersUseTheFullBigEndianPageCount() throws {
        var db = database(pages: 258)
        let counter: [UInt8] = [0x81, 2, 3, 0xfe]
        db.replaceSubrange(24..<28, with: counter)
        db.replaceSubrange(92..<96, with: counter)
        let count = UInt64(db.count)
        let hit = Hit(kind: .sqlite, offsetInSource: Self.base, byteCount: count, data: db)
        #expect(ParallelFileCarver.carveSQLite(in: db, start: 0, maxBytes: count) == db)
        #expect(try scan(db.prefix(31), Reader(db), limit: count) == [hit])
    }

    @Test func stalePageCountsCannotAuthorizePayloadReadsOrBufferedHits() throws {
        for index in [24, 25, 26, 27, 92, 93, 94, 95] {
            var db = database()
            if index >= 92 {
                db[27] = 0x7f
                db[95] = 0x7f
            }
            db[index] ^= 1
            #expect(ParallelFileCarver.carveSQLite(in: db, start: 0, maxBytes: .max) == nil)
            for size in [16, 99, 100, 512] {
                let reader = Reader(db)
                #expect(try scan(db.prefix(size), reader).isEmpty)
                #expect(reader.end <= 100)
            }
        }
    }

    @Test func shortSourcesAndOutOfBudgetHeadersNeverReadPayload() throws {
        let db = database()
        let incompleteMagic = Reader(db)
        #expect(try scan(db.prefix(15), incompleteMagic).isEmpty)
        #expect(incompleteMagic.end == 0)
        for length in [16, 99, 100, 511] {
            let reader = Reader(db.prefix(length))
            #expect(try scan(db.prefix(16), reader).isEmpty)
            #expect(reader.end <= min(100, length))
        }
        for cap: UInt64 in [0, 99, 100, 511] {
            let reader = Reader(db)
            #expect(try scan(db.prefix(16), reader, limit: cap).isEmpty)
            #expect(reader.end <= min(100, Int(cap)))
        }
        for fill: UInt8 in [0, 0xff] {
            var invalid = db
            invalid.replaceSubrange(28..<32, with: Data(repeating: fill, count: 4))
            let reader = Reader(invalid)
            #expect(try scan(invalid.prefix(16), reader).isEmpty)
            #expect(reader.end <= 100)
        }
    }

    @Test func changedPrefixAndShortHeaderRepliesFailBeforePayload() {
        let db = database()
        var changed = db
        changed[98] ^= 1
        for reader in [Reader(changed), Reader(db, short: true)] {
            #expect(throws: RecoveryFailure.sourceChanged) { try scan(db.prefix(99), reader) }
            #expect(reader.end > 0 && reader.end <= 100)
        }
    }
}
