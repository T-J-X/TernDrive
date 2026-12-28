import Foundation
import Testing
@testable import RecoveryKit

/// Synthetic ISO base media boxes exercise framing only, without decoding video.
struct RecoveryMP4BoundaryChecks {
    private func box(_ type: String, _ payload: Data, extended: Bool = false) -> Data {
        let size = payload.count + (extended ? 16 : 8)
        var bytes = Data()
        withUnsafeBytes(of: UInt32(extended ? 1 : size).bigEndian) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: type.utf8)
        if extended {
            withUnsafeBytes(of: UInt64(size).bigEndian) { bytes.append(contentsOf: $0) }
        }
        bytes.append(payload)
        return bytes
    }

    private func fileType(extended: Bool = false) -> Data {
        box("ftyp", Data("isom".utf8) + Data(repeating: 0, count: 4), extended: extended)
    }

    private func movie(extended: Bool) -> Data {
        let header = fileType(extended: extended)
        let metadata = box("moov", Data(repeating: 1, count: 56))
        let body = Data(repeating: 2, count: 512 - header.count - metadata.count - 8)
        let media = box("mdat", body)
        return extended ? header + media + metadata : header + metadata + media
    }

    @Test(arguments: [512, 600, 1024])
    func adjacentAlignedMoviesRetainIndependentExtents(_ limit: Int) throws {
        let first = movie(extended: false)
        let second = movie(extended: true)
        let slice = (Data(repeating: 0, count: 525) + first + second).dropFirst(13)
        let hits = try ParallelFileCarver.carveChunk(buffer: slice, chunkStart: 4096,
            maximumFileBytes: UInt64(limit), allowedKinds: [.mp4])
        #expect(hits.map(\.offsetInSource) == [4608, 5120])
        #expect(hits.map(\.data) == [first, second])
        #expect(hits.map(\.byteCount) == [512, 512])
    }

    @Test(arguments: [0, 1, 7, 8, 12, 15, 16, 23, 24, 32, 511, 512])
    func partialNextHeaderOrPayloadCannotInvalidateTheFirstMovie(_ available: Int) {
        let first = movie(extended: false)
        let next = movie(extended: true).prefix(available)
        let slice = (Data(repeating: 0, count: 19) + first + next).dropFirst(8)
        #expect(ParallelFileCarver.carveMP4(in: slice, start: 11, maxBytes: .max) == first)
    }

    @Test func incompletePrefixCannotBorrowTheNextMoviesMedia() {
        let prefix = fileType() + box("free", Data(repeating: 0, count: 488))
        let next = movie(extended: false)
        let bytes = prefix + next
        #expect(ParallelFileCarver.carveMP4(in: bytes, start: 0, maxBytes: .max) == nil)
        let hits = ParallelFileCarver.carve(in: bytes, allowedKinds: [.mp4])
        #expect(hits.map(\.offsetInSource) == [512])
        #expect(hits.map(\.data) == [next])
    }

    @Test func payloadMarkersAndFragmentBoundariesRemainInsideOneMovie() {
        let metadata = box("moov", Data(repeating: 3, count: 56))
        let fragment = box("moof", Data(repeating: 4, count: 16))
        let embedded = box("mdat", fileType() + metadata, extended: true)
        let segment = box("styp", Data("isom0000".utf8)) + fragment + embedded
        let first = fileType() + metadata + segment + segment + box("free", Data(repeating: 0, count: 9))
        let next = movie(extended: false)
        let hits = ParallelFileCarver.carve(in: first + next, sectorAlignment: 1, allowedKinds: [.mp4])
        #expect(hits.map(\.offsetInSource) == [0, UInt64(first.count)])
        #expect(hits.map(\.data) == [first, next])
    }

    @Test func existingMetadataOnlyCandidateEndsAtNextFileType() {
        let first = fileType() + box("moov", Data(repeating: 5, count: 56))
        let next = movie(extended: false)
        #expect(ParallelFileCarver.carveMP4(in: first + next, start: 0, maxBytes: .max) == first)
        #expect(ParallelFileCarver.carveMP4(in: first + next, start: first.count, maxBytes: .max) == next)
    }
}
