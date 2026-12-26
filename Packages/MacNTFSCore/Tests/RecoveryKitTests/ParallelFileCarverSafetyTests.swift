#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import RecoveryKit
import Synchronization
import Testing

@Suite("ParallelFileCarver scan integrity")
struct ParallelFileCarverSafetyTests {
    private func withImage(_ bytes: Data, _ body: (URL, Int32) async throws -> Void) async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "carve-\(UUID()).img")
        try bytes.write(to: file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file) }
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw RecoveryFailure.io(errno) }
        defer { close(descriptor) }
        try await body(file, descriptor)
        let after = try Data(contentsOf: file)
        #expect(after == bytes)
    }

    private var jpeg: Data {
        Data([0xff, 0xd8, 0xff]) + Data(repeating: 0x31, count: 123) + Data([0xff, 0xd9])
    }

    private var sqlite: Data {
        var db = Data(repeating: 0, count: 512)
        db.replaceSubrange(0..<16, with: "SQLite format 3\0".utf8)
        db[16] = 2
        db[31] = 1
        return db
    }

    @Test func prematureEOFDoesNotFinishScan() async throws {
        try await withImage(sqlite.prefix(100)) { _, fd in
            let partialRead = try ParallelFileCarver.preadFully(fd: fd, offset: 0, count: 512)
            #expect(partialRead.count == 100)
            #expect(throws: RecoveryFailure.sourceChanged) {
                try ParallelFileCarver.carveChunk(buffer: partialRead, chunkStart: 0, fd: fd, totalBytes: 512)
            }
            await #expect(throws: RecoveryFailure.sourceChanged) {
                try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: 512)
            }
        }
    }

    @Test func extensionRefusesInconsistentBytesAndPropagatesReadFailure() async throws {
        try await withImage(Data(repeating: 0, count: 512)) { url, fd in
            #expect(throws: RecoveryFailure.sourceChanged) {
                try ParallelFileCarver.carveChunk(buffer: sqlite.prefix(100), chunkStart: 0, fd: fd, totalBytes: 512)
            }
            let writeOnly = open(url.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
            guard writeOnly >= 0 else { throw RecoveryFailure.io(errno) }
            defer { close(writeOnly) }
            #expect(throws: RecoveryFailure.io(EBADF)) {
                try ParallelFileCarver.carveChunk(buffer: jpeg.prefix(64), chunkStart: 0, fd: writeOnly, totalBytes: 512)
            }
        }
    }

    @Test func chunkStridePreservesSourceSectorGrid() async throws {
        var image = Data(repeating: 0, count: 4096)
        for start in [1536, 3072] { image.replaceSubrange(start..<(start + jpeg.count), with: jpeg) }
        try await withImage(image) { _, fd in
            let hits = try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: 4096,
                chunkSize: 1024, overlapSize: 21, allowedKinds: [.jpeg])
            #expect(hits.map(\.offsetInSource) == [1536, 3072])
            #expect(hits.allSatisfy { $0.data == jpeg })
        }
    }

    @Test func splitSQLiteHeaderCanBeReadWithoutUserOverlap() async throws {
        let image = Data(repeating: 0, count: 126) + sqlite
        try await withImage(image) { _, fd in
            let hits = try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: UInt64(image.count),
                chunkSize: 128, overlapSize: 0, sectorAlignment: 2, allowedKinds: [.sqlite])
            #expect(hits.map(\.offsetInSource) == [126])
            #expect(hits.first?.data == sqlite)
        }
    }

    @Test func progressCountsOverlapOnlyOnce() async throws {
        let observations = Mutex<[UInt64]>([])
        try await withImage(Data(repeating: 0, count: 2048)) { _, fd in
            _ = try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: 2048,
                chunkSize: 1024, overlapSize: 512, progress: { step in
                    observations.withLock { $0.append(step.bytesRead) }
                })
        }
        let values = observations.withLock { $0 }
        #expect(values.first == 0 && values.last == 2048)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func cancelBetweenCandidatesStopsSameChunk() async throws {
        let received = Mutex<[UInt64]>([])
        let image = jpeg + Data(repeating: 0, count: 512 - jpeg.count) + jpeg
        try await withImage(image) { _, fd in
            await #expect(throws: RecoveryFailure.cancelled) {
                try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: UInt64(image.count),
                    cancellation: { received.withLock { !$0.isEmpty } },
                    bufferResults: false, onCandidate: { hit in
                        received.withLock { $0.append(hit.offsetInSource) }
                    })
            }
            #expect(received.withLock { $0 } == [0])
        }
    }

    @Test func invalidRangesAndStridesFailBeforeAllocationOrIteration() async throws {
        let bytes = jpeg
        #expect(ParallelFileCarver.carve(in: bytes, baseOffset: .max).isEmpty)
        #expect(throws: RecoveryFailure.sourceUnsupported) {
            try ParallelFileCarver.carveChunk(buffer: bytes, chunkStart: .max)
        }
        #expect(throws: RecoveryFailure.sourceUnsupported) {
            try ParallelFileCarver.carveChunk(buffer: bytes, chunkStart: 512, totalBytes: 600)
        }
        for stride in [0, -1, Int.min] {
            #expect(throws: RecoveryFailure.io(EINVAL)) {
                try ParallelFileCarver.carveChunk(buffer: bytes, chunkStart: 0, sectorAlignment: stride)
            }
        }
        let firstOnly = try ParallelFileCarver.carveChunk(buffer: bytes, chunkStart: 0, sectorAlignment: .max)
        #expect(firstOnly.map(\.data) == [bytes])
        try await withImage(bytes) { _, fd in
            #expect(throws: RecoveryFailure.io(EOVERFLOW)) {
                try ParallelFileCarver.preadFully(fd: fd, offset: .max, count: 10)
            }
            #expect(throws: RecoveryFailure.io(EOVERFLOW)) {
                try ParallelFileCarver.preadFully(fd: fd, offset: 0, count: .max)
            }
            #expect(throws: RecoveryFailure.io(EINVAL)) {
                try ParallelFileCarver.preadFully(fd: fd, offset: 0, count: -1)
            }
            await #expect(throws: RecoveryFailure.sourceUnsupported) {
                try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: .max)
            }
            for (width, overlap, stride) in [(0, 0, 1), (512, -1, 1), (512, 0, 0), (512, 0, Int.max), (Int.max, 0, 512)] {
                await #expect(throws: RecoveryFailure.io(EINVAL)) {
                    try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: UInt64(bytes.count),
                        chunkSize: width, overlapSize: overlap, sectorAlignment: stride)
                }
            }
        }
    }

    @Test func handlersGuardStartsSlicesAndLargeByteLimits() throws {
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 0]) + Data("IEND".utf8) + Data(repeating: 0, count: 4)
        let pdf = Data("%PDF-1.6\nstartxref\n0\n%%EOF\n".utf8)
        let archive = Data([80, 75, 3, 4]) + Data(repeating: 0, count: 26) + Data([80, 75, 5, 6]) + Data(repeating: 0, count: 18)
        let ftyp = Data([0, 0, 0, 16]) + Data("ftypisom".utf8) + Data(repeating: 0, count: 4)
        let moov = Data([0, 0, 0, 64]) + Data("moov".utf8) + Data(repeating: 0, count: 56)
        let mdat = Data([0, 0, 0, 16]) + Data("mdat".utf8) + Data(repeating: 0, count: 8)
        let mp4 = ftyp + moov + mdat
        typealias Handler = (Data, Int, UInt64) -> Data?
        let cases: [(Data, Handler)] = [
            (jpeg, ParallelFileCarver.carveJPEG), (png, ParallelFileCarver.carvePNG),
            (pdf, ParallelFileCarver.carvePDF), (archive, ParallelFileCarver.carveZIP),
            (sqlite, ParallelFileCarver.carveSQLite), (mp4, ParallelFileCarver.carveMP4)
        ]
        for (sample, parse) in cases {
            let slice = (Data(repeating: 0, count: 24) + sample).dropFirst(7)
            #expect(parse(slice, 17, .max) == sample)
            #expect(parse(slice, 17, UInt64(sample.count - 2)) == nil)
            for start in [Int.min, -1, slice.count, Int.max] {
                #expect(parse(slice, start, 128) == nil)
            }
            let hits = try ParallelFileCarver.carveChunk(buffer: slice, chunkStart: 1024, maximumFileBytes: .max,
                                                         sectorAlignment: 17)
            #expect(hits.map(\.offsetInSource) == [1041])
            #expect(hits.first?.data == sample)
        }
        let box = Data([0, 0, 0, 1]) + Data("mdat".utf8) + Data([0x7f] + Array(repeating: 0xff, count: 7))
        #expect(ParallelFileCarver.carveMP4(in: ftyp + box, start: 0, maxBytes: .max) == nil)
    }

    @Test func streamingMetadataAndWriterErrorsAreIndependent() async throws {
        let sample = jpeg
        let image = sample + Data(repeating: 0, count: 512 - sample.count) + sample
        try await withImage(image) { _, fd in
            let observed = Mutex<[Data]>([])
            let metadata = try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: UInt64(image.count),
                allowedKinds: [.jpeg], bufferResults: false, onCandidate: { hit in
                    observed.withLock { $0.append(hit.data) }
                })
            #expect(observed.withLock { $0 } == [sample, sample])
            #expect(metadata.map(\.offsetInSource) == [0, 512])
            #expect(metadata.allSatisfy { $0.data.isEmpty && $0.byteCount == sample.count })
            await #expect(throws: RecoveryFailure.outputLimit) {
                try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: UInt64(image.count),
                    bufferResults: false, onCandidate: { _ in throw RecoveryFailure.outputLimit })
            }
            await #expect(throws: RecoveryFailure.cancelled) {
                try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: UInt64(image.count),
                    cancellation: { true })
            }
        }
    }

    @Test func scanDoesNotReadPastRequestedCandidateLimit() async throws {
        let image = Data(repeating: 0, count: 512) + sqlite + jpeg
        try await withImage(image) { _, fd in
            let hits = try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: UInt64(image.count),
                chunkSize: 256, overlapSize: 0, maximumFileBytes: 128, sectorAlignment: 64)
            #expect(hits.map(\.offsetInSource) == [1024])
            #expect(hits.first?.data == jpeg)
            let limited = try await ParallelFileCarver.carveStream(fromDescriptor: fd, totalBytes: UInt64(image.count),
                chunkSize: 256, overlapSize: 0, maximumFileBytes: 127, sectorAlignment: 64)
            #expect(limited.isEmpty)
        }
    }

    @Test func adjacentPDFsRemainIndependentWithIncrementalUpdates() {
        let document = Data("%PDF-1.7\nfirst\n%%EOF\nupdate\n%%EOF\n".utf8)
        let image = document + Data(repeating: 0, count: 512 - document.count) + document
        let found = ParallelFileCarver.carve(in: image, allowedKinds: [.pdf])
        #expect(found.map(\.offsetInSource) == [0, 512])
        #expect(found.map(\.data) == [document, document])
    }

    @Test func candidateCountIsBoundedBeforeEmission() throws {
        let archive = Data([80, 75, 3, 4]) + Data(repeating: 0, count: 26) + Data([80, 75, 5, 6]) + Data(repeating: 0, count: 18)
        var image = Data()
        for _ in 0...RecoveryLimits.maximumCandidateFiles { image.append(archive) }
        #expect(throws: RecoveryFailure.outputLimit) {
            try ParallelFileCarver.carveChunk(buffer: image, chunkStart: 0, sectorAlignment: archive.count, allowedKinds: [.zip])
        }
    }
}
