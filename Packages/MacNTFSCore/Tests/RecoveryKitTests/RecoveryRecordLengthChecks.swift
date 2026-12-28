import Foundation
import Synchronization
import Testing
@testable import RecoveryKit

/// Count only synthetic reader traffic. No descriptors or image files.
struct RecoveryRecordLengthChecks {
    private typealias Hit = ParallelFileCarver.CarvedCandidate
    private let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
    private let end = Data([0, 0, 0, 0]) + Data("IEND".utf8) + Data(repeating: 0, count: 4)

    @Test func impossibleLimitsDoNotReadPastTheGivenSignature() throws {
        let headers: [(ParallelFileCarver.CarvedFileKind, Data, UInt64)] = [
            (.jpeg, Data([255, 216, 255, 224]), 128),
            (.png, png, 20),
            (.pdf, Data("%PDF-".utf8), 10),
            (.zip, Data([80, 75, 3, 4]), 26),
            (.sqlite, Data("SQLite format 3\0".utf8), 512),
            (.mp4, Data([0, 0, 0, 16]) + Data("ftypisom".utf8), 64)
        ]
        for (kind, header, minimum) in headers {
            for (size, limit) in [(minimum - 1, minimum), (minimum, minimum - 1)] {
                let hits = try ParallelFileCarver.carveChunk(buffer: header, chunkStart: 0, totalBytes: size,
                    maximumFileBytes: limit, allowedKinds: [kind], read: { _, _ in throw RecoveryFailure.workerRefused })
                #expect(hits.isEmpty)
            }
        }
    }

    private func scan(_ bytes: Data, prefix: Int, limit: Int, through: Int) throws -> [Hit] {
        let original = (Data(repeating: 4, count: 11) + bytes).dropFirst(11)
        let requested = Mutex(0)
        let result = try ParallelFileCarver.carveChunk(buffer: original.prefix(prefix), chunkStart: 1024,
            totalBytes: 1024 + UInt64(bytes.count), maximumFileBytes: UInt64(limit),
            allowedKinds: [.png, .zip]) { offset, count in
                guard offset >= 1024, let start = Int(exactly: offset - 1024), count > 0,
                      start <= original.count, count <= original.count - start else {
                    throw RecoveryFailure.sourceChanged
                }
                requested.withLock { $0 = max($0, start + count) }
                return original.dropFirst(start).prefix(count)
            }
        #expect(requested.withLock { $0 } == through)
        return result
    }

    @Test func impossiblePNGChunkCannotHideAnAlignedLaterCandidate() throws {
        let valid = png + end
        for header in [Data([0, 0, 0, 1]) + Data("IEND".utf8),
                       Data([0, 0, 7, 232]) + Data("IDAT".utf8),
                       Data([255, 255, 255, 255]) + Data("IDAT".utf8)] {
            var bytes = Data(repeating: 0, count: 4096)
            bytes.replaceSubrange(0..<16, with: png + header)
            bytes.replaceSubrange(512..<(512 + valid.count), with: valid)
            // The second IDAT length fits only if the mandatory IEND is ignored.
            let hits = try scan(bytes, prefix: 1024, limit: 2048, through: 0)
            #expect(hits.map(\.offsetInSource) == [1536] && hits.first?.data == valid)
        }
    }

    @Test func incompleteEndCRCIsEligibleOnlyWhenTheEntireRecordCanFit() throws {
        let valid = png + end
        let result = try scan(valid, prefix: 17, limit: 20, through: 20)
        #expect(result.first?.data == valid)
        #expect(try scan(valid, prefix: 17, limit: 19, through: 0).isEmpty)
        #expect(try scan(valid.dropLast(), prefix: 17, limit: 20, through: 0).isEmpty)
    }

    @Test(arguments: [1, 13, 256])
    func completeZipEndRecordRequestsOnlyTheDeclaredComment(_ length: Int) throws {
        var archive = Data([80, 75, 3, 4]) + Data(repeating: 0, count: 26)
        archive.append(contentsOf: [80, 75, 5, 6])
        archive.append(Data(repeating: 0, count: 16))
        archive.append(contentsOf: [UInt8(length & 255), UInt8(length >> 8)])
        let prefix = archive.count
        archive.append(Data(repeating: 0x61, count: length))
        let source = archive + Data(repeating: 0, count: 1024)
        let result = try scan(source, prefix: prefix, limit: 1024, through: archive.count)
        #expect(result.count == 1 && result.first?.data == archive)
        #expect(try scan(source, prefix: prefix, limit: archive.count - 1, through: 0).isEmpty)
        #expect(try scan(archive.dropLast(), prefix: prefix, limit: 1024, through: 0).isEmpty)
    }
}
