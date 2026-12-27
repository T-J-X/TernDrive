import Foundation
import Synchronization
import Testing
@testable import RecoveryKit

/// Pure parser buffers. These samples model framing, not decoded file contents.
struct RecoveryScanCancellationChecks {
    typealias Kind = ParallelFileCarver.CarvedFileKind

    private final class Probe: Sendable {
        private let count = Mutex(0)
        private let stopAt: Int

        init(stopAt: Int = .max) { self.stopAt = stopAt }
        var calls: Int { count.withLock { $0 } }

        func poll() -> Bool {
            count.withLock { value in
                value += 1
                return value == stopAt
            }
        }
    }

    private func sample(_ kind: Kind) -> Data {
        let length = 4 * 65_536
        switch kind {
        case .jpeg:
            return Data([0xff, 0xd8, 0xff]) + Data(repeating: 1, count: length) + Data([0xff, 0xd9])
        case .pdf:
            return Data("%PDF-1.7\n".utf8) + Data(repeating: 65, count: length) + Data("\n%%EOF\n".utf8)
        case .zip:
            var bytes = Data([80, 75, 3, 4]) + Data(repeating: 0, count: length)
            bytes.append(contentsOf: [80, 75, 5, 6])
            bytes.append(Data(repeating: 0, count: 18))
            return bytes
        case .png:
            var bytes = Data([137, 80, 78, 71, 13, 10, 26, 10])
            let chunk = Data([0, 0, 0, 244]) + Data("IDAT".utf8) + Data(repeating: 0, count: 248)
            for _ in 0..<(length / 256) { bytes.append(chunk) }
            bytes.append(Data([0, 0, 0, 0]) + Data("IEND".utf8) + Data(repeating: 0, count: 4))
            return bytes
        case .mp4:
            var bytes = Data([0, 0, 0, 16]) + Data("ftypisom".utf8) + Data(repeating: 0, count: 4)
            let box = Data([0, 0, 1, 0]) + Data("free".utf8) + Data(repeating: 0, count: 248)
            for _ in 0..<(length / 256) { bytes.append(box) }
            for type in ["moov", "mdat"] {
                bytes.append(Data([0, 0, 0, 16]) + Data(type.utf8) + Data(repeating: 0, count: 8))
            }
            return bytes
        case .sqlite:
            var bytes = Data(repeating: 0, count: 512)
            bytes.replaceSubrange(0..<16, with: "SQLite format 3\0".utf8)
            bytes[16] = 2
            bytes[31] = 1
            return bytes
        }
    }

    @Test(arguments: Kind.allCases)
    func uninterruptedParsingPreservesDataAndOffsets(_ kind: Kind) throws {
        let bytes = sample(kind)
        let slice = (Data(repeating: 0, count: 525) + bytes).dropFirst(13)
        let probe = Probe()
        let hits = try ParallelFileCarver.carveChunk(buffer: slice, chunkStart: 4096,
            allowedKinds: [kind], fastCancellation: { probe.poll() })
        #expect(hits.count == 1)
        #expect(hits.first?.offsetInSource == 4608)
        #expect(hits.first?.data == bytes)
        #expect(hits.first?.kind == kind)
        #expect((2...10).contains(probe.calls))
        #expect(ParallelFileCarver.carve(in: slice, baseOffset: 4096, allowedKinds: [kind]) == hits)
    }

    @Test(arguments: [Kind.jpeg, .png, .pdf, .zip, .mp4])
    func aSingleLongParserObservesCancellationBeforeReturning(_ kind: Kind) {
        let slice = (Data(repeating: 0, count: 19) + sample(kind)).dropFirst(19)
        // One possible start. Without the inner polls the scan would finish
        // before reaching this probe, even with checks around parsing.
        let probe = Probe(stopAt: 5)
        #expect(throws: RecoveryFailure.cancelled) {
            try ParallelFileCarver.carveChunk(buffer: slice, chunkStart: 512,
                allowedKinds: [kind], fastCancellation: { probe.poll() })
        }
        #expect(probe.calls == 5)
    }

    @Test func repeatedUnterminatedHeadersPollBeforeTheNextOuterCheckpoint() throws {
        let sector = Data([0xff, 0xd8, 0xff]) + Data(repeating: 0, count: 509)
        var buffer = Data(repeating: 0, count: 11)
        for _ in 0..<24 { buffer.append(sector) }
        let slice = buffer.dropFirst(11)
        #expect(try ParallelFileCarver.carveChunk(buffer: slice, chunkStart: 0, allowedKinds: [.jpeg]).isEmpty)
        let probe = Probe(stopAt: 7)
        #expect(throws: RecoveryFailure.cancelled) {
            try ParallelFileCarver.carveChunk(buffer: slice, chunkStart: 0,
                allowedKinds: [.jpeg], fastCancellation: { probe.poll() })
        }
        #expect(probe.calls == 7)
    }

    @Test func comparisonOfExtendedBytesIsInterruptibleAndStillDetectsAChangedPrefix() throws {
        let prefix = Data(repeating: 7, count: 2 * 65_536 + 14).dropFirst(13)
        var extended = (Data([1, 2]) + prefix + Data([3])).dropFirst(2)
        try ParallelFileCarver.verifyPrefix(prefix, in: extended, poll: {})
        var polls = 0
        #expect(throws: RecoveryFailure.cancelled) {
            try ParallelFileCarver.verifyPrefix(prefix, in: extended) {
                polls += 1
                if polls == 2 { throw RecoveryFailure.cancelled }
            }
        }
        #expect(polls == 2)
        extended[extended.endIndex - 2] ^= 1
        #expect(throws: RecoveryFailure.sourceChanged) {
            try ParallelFileCarver.verifyPrefix(prefix, in: extended, poll: {})
        }
        #expect(throws: RecoveryFailure.sourceChanged) {
            try ParallelFileCarver.verifyPrefix(prefix, in: prefix.dropLast(), poll: {})
        }
    }
}
