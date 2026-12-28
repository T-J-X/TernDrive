import Foundation
import Synchronization
import Testing
@testable import RecoveryKit

/// Synthetic marker patterns and exact in-memory reads only.
struct RecoveryJPEGWindowChecks {
    typealias Kind = ParallelFileCarver.CarvedFileKind
    typealias Hit = ParallelFileCarver.CarvedCandidate

    private final class Reader: Sendable {
        struct OutOfRange: Error {}
        private let source: Data
        private let base: UInt64
        private let totals = Mutex((bytes: 0, calls: 0))
        var bytes: Int { totals.withLock { $0.bytes } }
        var calls: Int { totals.withLock { $0.calls } }

        init(_ source: Data, base: UInt64 = 0) {
            self.source = source
            self.base = base
        }

        func read(_ offset: UInt64, _ count: Int) throws -> Data {
            guard offset >= base, let start = Int(exactly: offset - base), count > 0,
                  start <= source.count, count <= source.count - start else { throw OutOfRange() }
            let first = source.startIndex + start
            let bytes = source.subdata(in: first..<(first + count))
            totals.withLock { $0.bytes += bytes.count; $0.calls += 1 }
            return bytes
        }
    }

    private func image(headers: Int = 8) -> Data {
        var bytes = Data(repeating: 0x31, count: 16_384)
        for sector in 0..<headers {
            let offset = sector * 512
            bytes.replaceSubrange(offset..<(offset + 4), with: [0xff, 0xd8, 0xff, 0xe0])
        }
        return bytes
    }

    private func scan(_ image: Data, base: UInt64 = 0, kinds: Set<Kind> = [.jpeg],
                      cancelled: (@Sendable () -> Bool)? = nil,
                      read: @escaping @Sendable (UInt64, Int) throws -> Data) throws -> [Hit] {
        // The buffer index, candidate-relative offset and source position are independent.
        let slice = (Data(repeating: 0x32, count: 23) + image.prefix(4096)).dropFirst(23)
        #expect(slice.startIndex == 23 && slice.count == 4096)
        return try ParallelFileCarver.carveChunk(buffer: slice, chunkStart: base,
            totalBytes: base + UInt64(image.count), maximumFileBytes: 8192, sectorAlignment: 512,
            allowedKinds: kinds, fastCancellation: cancelled, read: read)
    }

    @Test func repeatedMissingTerminatorsBoundTheTotalExtensionReads() throws {
        let source = image(), reader = Reader(source)
        let hits = try scan(source) { try reader.read($0, $1) }
        #expect(hits.isEmpty)
        // One full verification window and a single tail shared by the
        // remaining seven headers. A saved seam never needs a repeated read.
        #expect(reader.bytes > 0 && reader.bytes <= 8192 + 7 * 512)
        #expect(reader.calls <= 2)
    }

    @Test func aShortFirstTerminatorIsDefinitiveForEachHeader() throws {
        var source = image()
        for start in stride(from: 0, to: 4096, by: 512) {
            source.replaceSubrange((start + 125)..<(start + 127), with: [0xff, 0xd9])
        }
        // A later marker cannot make a 127-byte candidate eligible.
        source.replaceSubrange(5000..<5002, with: [0xff, 0xd9])
        let reader = Reader(source)
        let hits = try scan(source) { try reader.read($0, $1) }
        #expect(hits.isEmpty && reader.calls == 0)
    }

    @Test func aGroupedReadCannotMoveTheEndOfAnEarlierCandidate() throws {
        var source = image()
        // The first two starts can see at most 8192 and 8704 bytes respectively.
        // The third start is the first to have both bytes of the terminator.
        source.replaceSubrange(8703..<8705, with: [0xff, 0xd9])
        let reader = Reader(source)
        let hits = try scan(source) { try reader.read($0, $1) }
        #expect(hits == [Hit(kind: .jpeg, offsetInSource: 1024, byteCount: 7681,
                             data: source.subdata(in: 1024..<8705))])
        #expect(reader.calls <= 3)
    }

    @Test(arguments: [UInt64(0), UInt64(4096)])
    func markerAcrossTheFirstLimitBelongsOnlyToTheSecondStart(_ base: UInt64) throws {
        var source = image(headers: 2)
        source.replaceSubrange(8191..<8193, with: [0xff, 0xd9])
        let reader = Reader(source, base: base)
        let hits = try scan(source, base: base) { try reader.read($0, $1) }
        let expected = source.subdata(in: 512..<8193)
        #expect(hits == [Hit(kind: .jpeg, offsetInSource: base + 512, byteCount: 7681, data: expected)])
    }

    @Test func lastHeaderCanUseItsEntireLimitAfterSevenMisses() throws {
        var source = image()
        let start = 7 * 512, end = start + 8192
        source.replaceSubrange((end - 2)..<end, with: [0xff, 0xd9])
        let reader = Reader(source)
        let hits = try scan(source) { try reader.read($0, $1) }
        #expect(hits == [Hit(kind: .jpeg, offsetInSource: UInt64(start), byteCount: 8192,
                             data: source.subdata(in: start..<end))])
    }

    @Test func changedPrefixShortReplyAndUnderlyingErrorsNeverBecomeMisses() {
        var source = image(headers: 1)
        source.replaceSubrange(4600..<4602, with: [0xff, 0xd9])
        var changed = source
        changed[2048] ^= 1
        let replaced = Reader(changed), exact = Reader(source)
        #expect(throws: RecoveryFailure.sourceChanged) {
            try scan(source) { try replaced.read($0, $1) }
        }
        #expect(throws: RecoveryFailure.sourceChanged) {
            try scan(source) { try exact.read($0, $1).dropLast() }
        }
        #expect(throws: RecoveryFailure.io(5)) {
            try scan(source) { _, _ in throw RecoveryFailure.io(5) }
        }
    }

    @Test func cancellationBeforeOrAfterTheFirstReadStopsFurtherExtensions() {
        let source = image(), reader = Reader(source)
        #expect(throws: RecoveryFailure.cancelled) {
            try scan(source, cancelled: { true }) { try reader.read($0, $1) }
        }
        #expect(reader.calls == 0)
        #expect(throws: RecoveryFailure.cancelled) {
            try scan(source, cancelled: { reader.calls > 0 }) { try reader.read($0, $1) }
        }
        #expect(reader.calls == 1)
    }

    @Test func negativeJPEGSearchLeavesIndependentPDFDiscoveryIntact() throws {
        var source = image(headers: 1)
        let pdf = Data("%PDF-1.7\n".utf8) + Data(repeating: 0x41, count: 128) + Data("%%EOF".utf8)
        source.replaceSubrange(512..<(512 + pdf.count), with: pdf)
        let reader = Reader(source)
        let hits = try scan(source, kinds: [.jpeg, .pdf]) { try reader.read($0, $1) }
        #expect(reader.bytes > 0)
        #expect(hits == [Hit(kind: .pdf, offsetInSource: 512, byteCount: UInt64(pdf.count), data: pdf)])
        let filtered = try scan(source, kinds: [.pdf]) { _, _ in throw Reader.OutOfRange() }
        #expect(filtered == hits)
    }
}
