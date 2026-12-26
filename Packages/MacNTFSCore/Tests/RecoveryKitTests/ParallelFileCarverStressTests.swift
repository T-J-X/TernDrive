#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import RecoveryKit
import Synchronization
import Testing

@Suite("ParallelFileCarver Empirical Stress & Boundary Tests")
struct ParallelFileCarverStressTests {

    // Helper to create an isolated temporary image file
    private func createTempImage(size: UInt64) throws -> (url: URL, dir: URL) {
        let tmpDir = FileManager.default.temporaryDirectory
            .appending(path: "TernDriveStress-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: false)

        let imageURL = tmpDir.appending(path: "stress.img")
        let fd = open(imageURL.path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(fd) }

        guard ftruncate(fd, off_t(size)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        return (imageURL, tmpDir)
    }

    private func writeAt(url: URL, data: Data, offset: UInt64) throws {
        let fd = open(url.path, O_WRONLY)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(fd) }

        try data.withUnsafeBytes { raw in
            var written = 0
            while written < raw.count {
                let n = pwrite(fd, raw.baseAddress!.advanced(by: written), raw.count - written, off_t(offset + UInt64(written)))
                guard n > 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                written += n
            }
        }
    }

    // MARK: - 1. Multi-Megabyte SQLite Database Crossing 4 MiB Chunk
    @Test("Carves multi-megabyte SQLite database spanning across 4 MiB chunk boundary")
    func testMultiMegabyteSQLite() async throws {
        let imageSize: UInt64 = 10 * 1024 * 1024 // 10 MiB
        let (imageURL, tmpDir) = try createTempImage(size: imageSize)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // SQLite DB of 6,144,000 bytes (~5.86 MiB): 1500 pages * 4096 bytes
        let pageSize: Int = 4096
        let pageCount: Int = 1500
        let totalDBBytes = pageSize * pageCount // 6_144_000

        var sqliteData = Data(repeating: 0x41, count: totalDBBytes)
        // Header (100 bytes)
        let magic = Array("SQLite format 3\0".utf8)
        sqliteData.replaceSubrange(0..<16, with: magic)
        // Page size at offset 16 (4096 = 0x1000)
        sqliteData[16] = 0x10; sqliteData[17] = 0x00
        // Page count at offset 28 (1500 = 0x000005DC)
        sqliteData[28] = 0x00; sqliteData[29] = 0x00
        sqliteData[30] = 0x05; sqliteData[31] = 0xDC

        let startOffset: UInt64 = 512
        try writeAt(url: imageURL, data: sqliteData, offset: startOffset)

        let fd = open(imageURL.path, O_RDONLY)
        #expect(fd >= 0)
        guard fd >= 0 else { return }
        defer { close(fd) }

        let candidates = try await ParallelFileCarver.carveStream(
            fromDescriptor: fd,
            totalBytes: imageSize,
            chunkSize: 4_194_304,
            overlapSize: 65_536,
            allowedKinds: [.sqlite]
        )

        #expect(candidates.count == 1)
        if let candidate = candidates.first {
            #expect(candidate.kind == .sqlite)
            #expect(candidate.offsetInSource == startOffset)
            #expect(candidate.byteCount == UInt64(totalDBBytes))
            #expect(candidate.data.count == totalDBBytes)
            #expect(candidate.data == sqliteData)
        }
    }

    // MARK: - 2. Multi-Megabyte MP4 File Crossing 4 MiB Chunk
    @Test("Carves multi-megabyte MP4 file (ftyp + moov + mdat) spanning across 4 MiB chunk boundary")
    func testMultiMegabyteMP4WithMoovBeforeMdat() async throws {
        let imageSize: UInt64 = 10 * 1024 * 1024 // 10 MiB
        let (imageURL, tmpDir) = try createTempImage(size: imageSize)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // MP4 structure:
        // 1. ftyp box: 32 bytes
        // 2. moov box: 1024 bytes
        // 3. mdat box: 5,000,000 bytes
        // Total size = 5,001,056 bytes (~4.77 MiB, crosses 4 MiB chunk boundary)
        var mp4 = Data()

        // ftyp box (32 bytes)
        let ftypSize: UInt32 = 32
        mp4.append(contentsOf: [UInt8((ftypSize >> 24) & 0xFF), UInt8((ftypSize >> 16) & 0xFF),
                                UInt8((ftypSize >> 8) & 0xFF), UInt8(ftypSize & 0xFF)])
        mp4.append(Data("ftypisom".utf8))
        mp4.append(Data(repeating: 0x00, count: 20))

        // moov box (1024 bytes)
        let moovSize: UInt32 = 1024
        mp4.append(contentsOf: [UInt8((moovSize >> 24) & 0xFF), UInt8((moovSize >> 16) & 0xFF),
                                UInt8((moovSize >> 8) & 0xFF), UInt8(moovSize & 0xFF)])
        mp4.append(Data("moov".utf8))
        mp4.append(Data(repeating: 0x22, count: 1016))

        // mdat box (5,000,000 bytes)
        let mdatSize: UInt32 = 5_000_000
        mp4.append(contentsOf: [UInt8((mdatSize >> 24) & 0xFF), UInt8((mdatSize >> 16) & 0xFF),
                                UInt8((mdatSize >> 8) & 0xFF), UInt8(mdatSize & 0xFF)])
        mp4.append(Data("mdat".utf8))
        mp4.append(Data(repeating: 0x77, count: 5_000_000 - 8))

        let totalExpectedMP4Size = mp4.count
        #expect(totalExpectedMP4Size == 5_001_056)

        let startOffset: UInt64 = 512
        try writeAt(url: imageURL, data: mp4, offset: startOffset)

        let fd = open(imageURL.path, O_RDONLY)
        #expect(fd >= 0)
        guard fd >= 0 else { return }
        defer { close(fd) }

        let candidates = try await ParallelFileCarver.carveStream(
            fromDescriptor: fd,
            totalBytes: imageSize,
            chunkSize: 4_194_304,
            overlapSize: 65_536,
            allowedKinds: [.mp4]
        )

        #expect(candidates.count == 1)
        if let candidate = candidates.first {
            #expect(candidate.kind == .mp4)
            #expect(candidate.offsetInSource == startOffset)
            #expect(candidate.byteCount == UInt64(totalExpectedMP4Size))
            #expect(candidate.data.count == totalExpectedMP4Size)
            #expect(candidate.data == mp4)
        }
    }

    @Test("Carves multi-megabyte MP4 file (ftyp + mdat + moov) spanning across 4 MiB chunk boundary")
    func testMultiMegabyteMP4WithMdatBeforeMoov() async throws {
        let imageSize: UInt64 = 10 * 1024 * 1024 // 10 MiB
        let (imageURL, tmpDir) = try createTempImage(size: imageSize)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // MP4 structure where mdat comes before moov:
        // 1. ftyp box: 32 bytes
        // 2. mdat box: 5,000,000 bytes
        // 3. moov box: 1024 bytes
        // Total size = 5,001,056 bytes
        var mp4 = Data()

        // ftyp box (32 bytes)
        let ftypSize: UInt32 = 32
        mp4.append(contentsOf: [UInt8((ftypSize >> 24) & 0xFF), UInt8((ftypSize >> 16) & 0xFF),
                                UInt8((ftypSize >> 8) & 0xFF), UInt8(ftypSize & 0xFF)])
        mp4.append(Data("ftypisom".utf8))
        mp4.append(Data(repeating: 0x00, count: 20))

        // mdat box (5,000,000 bytes)
        let mdatSize: UInt32 = 5_000_000
        mp4.append(contentsOf: [UInt8((mdatSize >> 24) & 0xFF), UInt8((mdatSize >> 16) & 0xFF),
                                UInt8((mdatSize >> 8) & 0xFF), UInt8(mdatSize & 0xFF)])
        mp4.append(Data("mdat".utf8))
        mp4.append(Data(repeating: 0x55, count: 5_000_000 - 8))

        // moov box (1024 bytes)
        let moovSize: UInt32 = 1024
        mp4.append(contentsOf: [UInt8((moovSize >> 24) & 0xFF), UInt8((moovSize >> 16) & 0xFF),
                                UInt8((moovSize >> 8) & 0xFF), UInt8(moovSize & 0xFF)])
        mp4.append(Data("moov".utf8))
        mp4.append(Data(repeating: 0x33, count: 1016))

        let totalExpectedMP4Size = mp4.count
        #expect(totalExpectedMP4Size == 5_001_056)

        let startOffset: UInt64 = 512
        try writeAt(url: imageURL, data: mp4, offset: startOffset)

        let fd = open(imageURL.path, O_RDONLY)
        #expect(fd >= 0)
        guard fd >= 0 else { return }
        defer { close(fd) }

        let candidates = try await ParallelFileCarver.carveStream(
            fromDescriptor: fd,
            totalBytes: imageSize,
            chunkSize: 4_194_304,
            overlapSize: 65_536,
            allowedKinds: [.mp4]
        )

        #expect(candidates.count == 1)
        if let candidate = candidates.first {
            #expect(candidate.kind == .mp4)
            #expect(candidate.offsetInSource == startOffset)
            #expect(candidate.byteCount == UInt64(totalExpectedMP4Size))
            #expect(candidate.data.count == totalExpectedMP4Size)
            #expect(candidate.data == mp4)
        }
    }

    // MARK: - 3. Multi-Megabyte MP4 with 64-Bit LargeSize Box
    @Test("Carves multi-megabyte MP4 file with 64-bit largesize mdat box spanning across 4 MiB chunk boundary")
    func testMultiMegabyteMP4With64BitLargeSize() async throws {
        let imageSize: UInt64 = 10 * 1024 * 1024 // 10 MiB
        let (imageURL, tmpDir) = try createTempImage(size: imageSize)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var mp4 = Data()

        // ftyp box (32 bytes)
        let ftypSize: UInt32 = 32
        mp4.append(contentsOf: [UInt8((ftypSize >> 24) & 0xFF), UInt8((ftypSize >> 16) & 0xFF),
                                UInt8((ftypSize >> 8) & 0xFF), UInt8(ftypSize & 0xFF)])
        mp4.append(Data("ftypisom".utf8))
        mp4.append(Data(repeating: 0x00, count: 20))

        // moov box (1024 bytes)
        let moovSize: UInt32 = 1024
        mp4.append(contentsOf: [UInt8((moovSize >> 24) & 0xFF), UInt8((moovSize >> 16) & 0xFF),
                                UInt8((moovSize >> 8) & 0xFF), UInt8(moovSize & 0xFF)])
        mp4.append(Data("moov".utf8))
        mp4.append(Data(repeating: 0x22, count: 1016))

        // mdat box using 64-bit largesize (5,000,000 bytes total)
        // rawBoxSize == 1 indicates 64-bit size follows
        let mdatTotalBytes: UInt64 = 5_000_000
        mp4.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        mp4.append(Data("mdat".utf8))
        for i in (0..<8).reversed() {
            mp4.append(UInt8((mdatTotalBytes >> (i * 8)) & 0xFF))
        }
        mp4.append(Data(repeating: 0x77, count: Int(mdatTotalBytes) - 16))

        let totalExpectedMP4Size = mp4.count
        #expect(totalExpectedMP4Size == 5_001_056)

        let startOffset: UInt64 = 512
        try writeAt(url: imageURL, data: mp4, offset: startOffset)

        let fd = open(imageURL.path, O_RDONLY)
        #expect(fd >= 0)
        guard fd >= 0 else { return }
        defer { close(fd) }

        let candidates = try await ParallelFileCarver.carveStream(
            fromDescriptor: fd,
            totalBytes: imageSize,
            chunkSize: 4_194_304,
            overlapSize: 65_536,
            allowedKinds: [.mp4]
        )

        #expect(candidates.count == 1)
        if let candidate = candidates.first {
            #expect(candidate.kind == .mp4)
            #expect(candidate.offsetInSource == startOffset)
            #expect(candidate.byteCount == UInt64(totalExpectedMP4Size))
            #expect(candidate.data.count == totalExpectedMP4Size)
            #expect(candidate.data == mp4)
        }
    }

    // MARK: - 4. Chunk Boundary with Various Overlap Offsets
    @Test("Carves files positioned at various offsets across 4 MiB chunk boundary and 64 KiB overlap")
    func testBoundaryCarvingAtVariousOffsets() async throws {
        let imageSize: UInt64 = 10 * 1024 * 1024 // 10 MiB
        let (imageURL, tmpDir) = try createTempImage(size: imageSize)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Helper to construct a synthetic valid PNG of a specified size
        func makePNG(size: Int) -> Data {
            var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            // IHDR
            png.append(contentsOf: [0x00, 0x00, 0x00, 0x0D])
            png.append(Data("IHDR".utf8))
            png.append(Data(repeating: 0x10, count: 13))
            png.append(contentsOf: [0x12, 0x34, 0x56, 0x78])

            // IDAT
            let idatLen = size - png.count - 12 - 12
            png.append(contentsOf: [UInt8((idatLen >> 24) & 0xFF), UInt8((idatLen >> 16) & 0xFF),
                                    UInt8((idatLen >> 8) & 0xFF), UInt8(idatLen & 0xFF)])
            png.append(Data("IDAT".utf8))
            png.append(Data(repeating: 0x66, count: idatLen))
            png.append(contentsOf: [0xAA, 0xBB, 0xCC, 0xDD])

            // IEND
            png.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
            png.append(Data("IEND".utf8))
            png.append(contentsOf: [0xAE, 0x42, 0x60, 0x82])
            return png
        }

        // Test positions relative to 4 MiB boundary (4_194_304) and overlap (4_128_768 .. 4_194_304):
        // Each file is placed at a non-overlapping sector-aligned offset:

        // File A: Starts well before overlap at 3.9 MiB (4_089_856), size 30 KiB (ends at 4_120_576 < 4_128_768)
        let offsetA: UInt64 = 4_089_856
        let pngA = makePNG(size: 30 * 1024)
        try writeAt(url: imageURL, data: pngA, offset: offsetA)

        // File B: Starts exactly at overlap start 4_128_768, size 70 KiB (crosses 4 MiB boundary, ends at 4_200_448)
        let offsetB: UInt64 = 4_128_768
        let pngB = makePNG(size: 70 * 1024)
        try writeAt(url: imageURL, data: pngB, offset: offsetB)

        // File C: Starts after File B at 4_202_496, size 20 KiB (ends at 4_222_976)
        let offsetC: UInt64 = 4_202_496
        let pngC = makePNG(size: 20 * 1024)
        try writeAt(url: imageURL, data: pngC, offset: offsetC)

        // File D: Starts at 4_227_072, size 20 KiB
        let offsetD: UInt64 = 4_227_072
        let pngD = makePNG(size: 20 * 1024)
        try writeAt(url: imageURL, data: pngD, offset: offsetD)

        let fd = open(imageURL.path, O_RDONLY)
        #expect(fd >= 0)
        guard fd >= 0 else { return }
        defer { close(fd) }

        let candidates = try await ParallelFileCarver.carveStream(
            fromDescriptor: fd,
            totalBytes: imageSize,
            chunkSize: 4_194_304,
            overlapSize: 65_536,
            allowedKinds: [.png]
        )

        #expect(candidates.count == 4)
        let offsets = candidates.map(\.offsetInSource)
        #expect(offsets == [offsetA, offsetB, offsetC, offsetD])

        if candidates.count == 4 {
            #expect(candidates[0].data == pngA)
            #expect(candidates[1].data == pngB)
            #expect(candidates[2].data == pngC)
            #expect(candidates[3].data == pngD)
        }
    }

    // MARK: - 4. Deduplication in 64 KiB Overlap Region
    @Test("Ensures multiple distinct file kinds in 64 KiB overlap are discovered once without duplicates")
    func testOverlapMultipleSignaturesDeduplication() async throws {
        let imageSize: UInt64 = 6 * 1024 * 1024 // 6 MiB
        let (imageURL, tmpDir) = try createTempImage(size: imageSize)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Overlap window is [4_128_768 .. 4_194_304) (65,536 bytes)
        // Place 3 different formats entirely inside this 64 KiB window, all 512-byte aligned:
        // 1. JPEG at 4_130_304 (8067 * 512)
        let jpegOffset: UInt64 = 4_130_304
        var jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
        jpeg.append(Data(repeating: 0x33, count: 500))
        jpeg.append(contentsOf: [0xFF, 0xD9])
        try writeAt(url: imageURL, data: jpeg, offset: jpegOffset)

        // 2. PDF at 4_150_272 (8106 * 512)
        let pdfOffset: UInt64 = 4_150_272
        let pdf = Data("%PDF-1.4\n1 0 obj <</Type/Catalog>> endobj\n%%EOF\n".utf8)
        try writeAt(url: imageURL, data: pdf, offset: pdfOffset)

        // 3. ZIP at 4_180_480 (8165 * 512)
        let zipOffset: UInt64 = 4_180_480
        var zip = Data([0x50, 0x4B, 0x03, 0x04])
        zip.append(Data(repeating: 0x00, count: 26))
        zip.append(Data("Payload".utf8))
        zip.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        zip.append(Data(repeating: 0x00, count: 18))
        try writeAt(url: imageURL, data: zip, offset: zipOffset)

        let fd = open(imageURL.path, O_RDONLY)
        #expect(fd >= 0)
        guard fd >= 0 else { return }
        defer { close(fd) }

        let emittedOffsets = Mutex<[UInt64]>([])
        let candidates = try await ParallelFileCarver.carveStream(
            fromDescriptor: fd,
            totalBytes: imageSize,
            chunkSize: 4_194_304,
            overlapSize: 65_536,
            allowedKinds: [.jpeg, .pdf, .zip],
            onCandidate: { candidate in
                emittedOffsets.withLock { $0.append(candidate.offsetInSource) }
            }
        )

        // Exactly 3 candidates, no duplicates
        #expect(candidates.count == 3)
        #expect(emittedOffsets.withLock { $0.count } == 3)
        let discovered = candidates.map(\.offsetInSource)
        #expect(discovered == [jpegOffset, pdfOffset, zipOffset])
    }

    // MARK: - 5. Corrupted & Truncated Files Graceful Handling
    @Test("Gracefully handles corrupted, malformed, and truncated file inputs without crashing or hanging")
    func testCorruptedAndTruncatedFilesResilience() async throws {
        // Test each corrupted/truncated case on a clean disk image
        let imageSize: UInt64 = 2 * 1024 * 1024 // 2 MiB

        // Case A: Truncated JPEG (SOI without any EOI on the entire image)
        do {
            let (imageURL, tmpDir) = try createTempImage(size: imageSize)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            var truncJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0])
            truncJPEG.append(Data(repeating: 0x88, count: 1000))
            try writeAt(url: imageURL, data: truncJPEG, offset: 512)

            let fd = open(imageURL.path, O_RDONLY)
            guard fd >= 0 else { return }
            defer { close(fd) }

            let candidates = try await ParallelFileCarver.carveStream(
                fromDescriptor: fd,
                totalBytes: imageSize,
                allowedKinds: [.jpeg]
            )
            #expect(candidates.isEmpty, "Truncated JPEG with no EOI must yield 0 candidates")
        }

        // Case B: Corrupted JPEG with EOI < 128 bytes
        do {
            let (imageURL, tmpDir) = try createTempImage(size: imageSize)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            var tinyJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0])
            tinyJPEG.append(Data(repeating: 0x11, count: 20))
            tinyJPEG.append(contentsOf: [0xFF, 0xD9])
            try writeAt(url: imageURL, data: tinyJPEG, offset: 512)

            let fd = open(imageURL.path, O_RDONLY)
            guard fd >= 0 else { return }
            defer { close(fd) }

            let candidates = try await ParallelFileCarver.carveStream(
                fromDescriptor: fd,
                totalBytes: imageSize,
                allowedKinds: [.jpeg]
            )
            #expect(candidates.isEmpty, "Tiny JPEG < 128 bytes must yield 0 candidates")
        }

        // Case C: Truncated PNG (Magic and IHDR but no IEND)
        do {
            let (imageURL, tmpDir) = try createTempImage(size: imageSize)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            var truncPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            truncPNG.append(contentsOf: [0x00, 0x00, 0x00, 0x0D])
            truncPNG.append(Data("IHDR".utf8))
            truncPNG.append(Data(repeating: 0x10, count: 13))
            truncPNG.append(contentsOf: [0x12, 0x34, 0x56, 0x78])
            truncPNG.append(Data(repeating: 0x99, count: 1000))
            try writeAt(url: imageURL, data: truncPNG, offset: 512)

            let fd = open(imageURL.path, O_RDONLY)
            guard fd >= 0 else { return }
            defer { close(fd) }

            let candidates = try await ParallelFileCarver.carveStream(
                fromDescriptor: fd,
                totalBytes: imageSize,
                allowedKinds: [.png]
            )
            #expect(candidates.isEmpty, "Truncated PNG with no IEND must yield 0 candidates")
        }

        // Case D: Truncated ZIP (Local header without EOCD)
        do {
            let (imageURL, tmpDir) = try createTempImage(size: imageSize)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            var truncZIP = Data([0x50, 0x4B, 0x03, 0x04])
            truncZIP.append(Data(repeating: 0x00, count: 26))
            truncZIP.append(Data(repeating: 0x55, count: 500))
            try writeAt(url: imageURL, data: truncZIP, offset: 512)

            let fd = open(imageURL.path, O_RDONLY)
            guard fd >= 0 else { return }
            defer { close(fd) }

            let candidates = try await ParallelFileCarver.carveStream(
                fromDescriptor: fd,
                totalBytes: imageSize,
                allowedKinds: [.zip]
            )
            #expect(candidates.isEmpty, "Truncated ZIP without EOCD must yield 0 candidates")
        }

        // Case E: Truncated SQLite (Header with pageCount = 100,000, but only 2 MiB total image)
        do {
            let (imageURL, tmpDir) = try createTempImage(size: imageSize)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            var truncSQLite = Data(repeating: 0, count: 100)
            truncSQLite.replaceSubrange(0..<16, with: Array("SQLite format 3\0".utf8))
            truncSQLite[16] = 0x10; truncSQLite[17] = 0x00 // 4096 page size
            truncSQLite[28] = 0x00; truncSQLite[29] = 0x01; truncSQLite[30] = 0x86; truncSQLite[31] = 0xA0 // 100,000 pages (~400 MB)
            try writeAt(url: imageURL, data: truncSQLite, offset: 512)

            let fd = open(imageURL.path, O_RDONLY)
            guard fd >= 0 else { return }
            defer { close(fd) }

            let candidates = try await ParallelFileCarver.carveStream(
                fromDescriptor: fd,
                totalBytes: imageSize,
                allowedKinds: [.sqlite]
            )
            #expect(candidates.isEmpty, "Truncated SQLite exceeding source size must yield 0 candidates")
        }

        // Case F: Truncated MP4 (ftyp box only, size 16 bytes, totalLength < 64)
        do {
            let (imageURL, tmpDir) = try createTempImage(size: imageSize)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            var truncMP4 = Data([0x00, 0x00, 0x00, 0x10])
            truncMP4.append(Data("ftypisom".utf8))
            truncMP4.append(contentsOf: [0x00, 0x00, 0x02, 0x00])
            try writeAt(url: imageURL, data: truncMP4, offset: 512)

            let fd = open(imageURL.path, O_RDONLY)
            guard fd >= 0 else { return }
            defer { close(fd) }

            let candidates = try await ParallelFileCarver.carveStream(
                fromDescriptor: fd,
                totalBytes: imageSize,
                allowedKinds: [.mp4]
            )
            #expect(candidates.isEmpty, "Truncated MP4 < 64 bytes must yield 0 candidates")
        }
    }

    // MARK: - 7. Adversarial Challenge Test: carveMP4 Infinite Loop on largeSize == 0
    @Test("Adversarial hang test: carveMP4 infinite loop when largeSize == 0")
    func testMalformedMP4LargeSizeZeroHang() async throws {
        let imageSize: UInt64 = 10 * 1024 * 1024
        let (imageURL, tmpDir) = try createTempImage(size: imageSize)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var malformedMP4 = Data([0x00, 0x00, 0x00, 0x20]) // 32-byte ftyp
        malformedMP4.append(Data("ftypisom".utf8))
        malformedMP4.append(Data(repeating: 0x00, count: 20))
        // Box with rawBoxSize == 1 (largesize) and largeSize == 0
        malformedMP4.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        malformedMP4.append(Data("free".utf8))
        malformedMP4.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]) // largeSize = 0
        try writeAt(url: imageURL, data: malformedMP4, offset: 512)

        let fd = open(imageURL.path, O_RDONLY)
        guard fd >= 0 else { return }
        defer { close(fd) }

        let candidates = try await ParallelFileCarver.carveStream(
            fromDescriptor: fd,
            totalBytes: imageSize,
            allowedKinds: [.mp4]
        )
        #expect(candidates.isEmpty, "Malformed MP4 with largeSize == 0 must not hang and yield 0 candidates")
    }
}

