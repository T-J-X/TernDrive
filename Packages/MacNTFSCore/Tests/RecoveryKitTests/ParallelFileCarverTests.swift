#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import RecoveryKit
import Synchronization
import Testing

@Test func testCarveJPEG() {
    var raw = Data(repeating: 0xAA, count: 512) // Pre-padding (sector 0)

    // Synthetic JPEG starting at sector 1 (offset 512)
    var jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0]) // SOI + APP0 marker
    jpeg.append(Data(repeating: 0x42, count: 200)) // Image payload
    jpeg.append(contentsOf: [0xFF, 0xD9]) // EOI marker

    raw.append(jpeg)
    raw.append(Data(repeating: 0xBB, count: 512)) // Post-padding

    let candidates = ParallelFileCarver.carve(in: raw, baseOffset: 10_000, maximumFileBytes: 1_000_000, sectorAlignment: 512)
    #expect(candidates.count == 1)
    #expect(candidates[0].kind == .jpeg)
    #expect(candidates[0].offsetInSource == 10_512)
    #expect(candidates[0].byteCount == UInt64(jpeg.count))
    #expect(candidates[0].data == jpeg)
}

@Test func testCarvePNG() {
    var raw = Data(repeating: 0x00, count: 512) // Sector 0

    // Synthetic PNG starting at sector 1
    var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) // Magic
    // IHDR chunk: length 13, type IHDR, 13 data bytes, 4 crc bytes
    png.append(contentsOf: [0x00, 0x00, 0x00, 0x0D])
    png.append(Data("IHDR".utf8))
    png.append(Data(repeating: 0x10, count: 13))
    png.append(contentsOf: [0xAA, 0xBB, 0xCC, 0xDD])
    // IEND chunk: length 0, type IEND, 4 crc bytes
    png.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
    png.append(Data("IEND".utf8))
    png.append(contentsOf: [0xAE, 0x42, 0x60, 0x82])

    raw.append(png)
    raw.append(Data(repeating: 0xFF, count: 512))

    let candidates = ParallelFileCarver.carve(in: raw, baseOffset: 0, sectorAlignment: 512)
    #expect(candidates.count == 1)
    #expect(candidates[0].kind == .png)
    #expect(candidates[0].offsetInSource == 512)
    #expect(candidates[0].byteCount == UInt64(png.count))
    #expect(candidates[0].data == png)
}

@Test func testCarvePDF() {
    var raw = Data(repeating: 0xCC, count: 512)

    var pdf = Data("%PDF-1.7\n".utf8)
    pdf.append(Data("1 0 obj << /Type /Catalog >> endobj\n".utf8))
    pdf.append(Data("%%EOF\n".utf8))

    raw.append(pdf)
    raw.append(Data(repeating: 0x00, count: 512))

    let candidates = ParallelFileCarver.carve(in: raw, baseOffset: 0, sectorAlignment: 512)
    #expect(candidates.count == 1)
    #expect(candidates[0].kind == .pdf)
    #expect(candidates[0].offsetInSource == 512)
    #expect(candidates[0].data == pdf)
}

@Test func testCarveZIP() {
    var raw = Data(repeating: 0x00, count: 512)

    // ZIP local file header
    var zip = Data([0x50, 0x4B, 0x03, 0x04])
    zip.append(Data(repeating: 0x00, count: 26)) // Local header rest
    zip.append(Data("Hello TernDrive".utf8))

    // End of central directory record (22 bytes, comment length 0)
    zip.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
    zip.append(Data(repeating: 0x00, count: 18)) // Rest of EOCD (comment length = 0)

    raw.append(zip)
    raw.append(Data(repeating: 0xEE, count: 512))

    let candidates = ParallelFileCarver.carve(in: raw, baseOffset: 2048, sectorAlignment: 512)
    #expect(candidates.count == 1)
    #expect(candidates[0].kind == .zip)
    #expect(candidates[0].offsetInSource == 2048 + 512)
    #expect(candidates[0].byteCount == UInt64(zip.count))
    #expect(candidates[0].data == zip)
}

@Test func testCarveSQLite() {
    var raw = Data(repeating: 0x00, count: 512)

    // SQLite header: 100 bytes
    var sqliteHeader = Data(repeating: 0, count: 100)
    sqliteHeader.replaceSubrange(0..<16, with: Array("SQLite format 3\0".utf8))
    // Page size at offset 16: 4096 (0x1000)
    sqliteHeader[16] = 0x10; sqliteHeader[17] = 0x00
    // Page count at offset 28: 2 pages (8192 bytes total)
    sqliteHeader[28] = 0x00; sqliteHeader[29] = 0x00; sqliteHeader[30] = 0x00; sqliteHeader[31] = 0x02

    var sqliteDB = sqliteHeader
    sqliteDB.append(Data(repeating: 0x77, count: 8192 - 100))

    raw.append(sqliteDB)
    raw.append(Data(repeating: 0x99, count: 512))

    let candidates = ParallelFileCarver.carve(in: raw, baseOffset: 0, sectorAlignment: 512)
    #expect(candidates.count == 1)
    #expect(candidates[0].kind == .sqlite)
    #expect(candidates[0].offsetInSource == 512)
    #expect(candidates[0].byteCount == 8192)
    #expect(candidates[0].data == sqliteDB)
}

@Test func testCarveMP4() {
    var raw = Data(repeating: 0x00, count: 512) // Sector 0

    // Synthetic MP4 starting at sector 1 (offset 512)
    var mp4 = Data()
    // ftyp box: 16 bytes
    mp4.append(contentsOf: [0x00, 0x00, 0x00, 0x10])
    mp4.append(Data("ftypisom".utf8))
    mp4.append(contentsOf: [0x00, 0x00, 0x02, 0x00])
    // moov box: 64 bytes
    mp4.append(contentsOf: [0x00, 0x00, 0x00, 0x40])
    mp4.append(Data("moov".utf8))
    mp4.append(Data(repeating: 0x33, count: 56))

    raw.append(mp4)
    raw.append(Data(repeating: 0x55, count: 512))

    let candidates = ParallelFileCarver.carve(in: raw, baseOffset: 0, sectorAlignment: 512)
    #expect(candidates.count == 1)
    #expect(candidates[0].kind == .mp4)
    #expect(candidates[0].offsetInSource == 512)
    #expect(candidates[0].byteCount == UInt64(mp4.count))
    #expect(candidates[0].data == mp4)
}

@Test func testChunkBoundaryOverlapCarving() async throws {
    let tmpDir = FileManager.default.temporaryDirectory.appending(path: "TernDriveCarveOverlap-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let imageURL = tmpDir.appending(path: "test_overlap.img")
    let totalBytes: UInt64 = 5 * 1024 * 1024 // 5 MiB

    let fdCreate = open(imageURL.path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
    #expect(fdCreate >= 0)
    guard fdCreate >= 0 else { return }
    #expect(ftruncate(fdCreate, off_t(totalBytes)) == 0)

    // Build a valid synthetic PNG: size 20,480 bytes
    var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let ihdrPayload = Data(repeating: 0x10, count: 13)
    png.append(contentsOf: [0x00, 0x00, 0x00, 0x0D])
    png.append(Data("IHDR".utf8))
    png.append(ihdrPayload)
    png.append(contentsOf: [0xAA, 0xBB, 0xCC, 0xDD])

    // IDAT chunk to fill up to ~20,450 bytes
    let idatPayloadSize = 20_480 - png.count - 12 - 12 // subtract IEND chunk
    png.append(contentsOf: [UInt8((idatPayloadSize >> 24) & 0xFF), UInt8((idatPayloadSize >> 16) & 0xFF),
                            UInt8((idatPayloadSize >> 8) & 0xFF), UInt8(idatPayloadSize & 0xFF)])
    png.append(Data("IDAT".utf8))
    png.append(Data(repeating: 0x7E, count: idatPayloadSize))
    png.append(contentsOf: [0x11, 0x22, 0x33, 0x44])

    // IEND chunk
    png.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
    png.append(Data("IEND".utf8))
    png.append(contentsOf: [0xAE, 0x42, 0x60, 0x82])

    // Offset starts 10,240 bytes before the 4 MiB boundary (4_194_304)
    // 4_194_304 - 10_240 = 4_184_064
    let targetOffset: UInt64 = 4_184_064
    #expect(targetOffset % 512 == 0)

    png.withUnsafeBytes { raw in
        let written = pwrite(fdCreate, raw.baseAddress, raw.count, off_t(targetOffset))
        #expect(written == raw.count)
    }
    close(fdCreate)

    // Now open read-only and carve stream
    let fdRead = open(imageURL.path, O_RDONLY)
    #expect(fdRead >= 0)
    guard fdRead >= 0 else { return }
    defer { close(fdRead) }

    let candidates = try await ParallelFileCarver.carveStream(
        fromDescriptor: fdRead,
        totalBytes: totalBytes,
        chunkSize: 4_194_304,
        overlapSize: 65_536,
        allowedKinds: [.png]
    )

    #expect(candidates.count == 1)
    if let first = candidates.first {
        #expect(first.kind == .png)
        #expect(first.offsetInSource == targetOffset)
        #expect(first.byteCount == UInt64(png.count))
        #expect(first.data == png)
    }
}

@Test func testDeduplicationAndCandidateEmission() async throws {
    let tmpDir = FileManager.default.temporaryDirectory.appending(path: "TernDriveCarveDedup-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let imageURL = tmpDir.appending(path: "test_dedup.img")
    let totalBytes: UInt64 = 5 * 1024 * 1024 // 5 MiB

    let fdCreate = open(imageURL.path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
    #expect(fdCreate >= 0)
    guard fdCreate >= 0 else { return }
    #expect(ftruncate(fdCreate, off_t(totalBytes)) == 0)

    // Create a 1 KB JPEG located at offset 4_150_272 (inside the 64 KiB overlap between chunk 0 and chunk 1)
    // 4_128_768 <= 4_150_272 < 4_194_304. 4_150_272 % 512 == 0
    let targetOffset: UInt64 = 4_150_272
    var jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0])
    jpeg.append(Data(repeating: 0x5A, count: 500))
    jpeg.append(contentsOf: [0xFF, 0xD9])

    jpeg.withUnsafeBytes { raw in
        let written = pwrite(fdCreate, raw.baseAddress, raw.count, off_t(targetOffset))
        #expect(written == raw.count)
    }
    close(fdCreate)

    let fdRead = open(imageURL.path, O_RDONLY)
    #expect(fdRead >= 0)
    guard fdRead >= 0 else { return }
    defer { close(fdRead) }

    // Test carving with deduplication
    let emittedCandidates = Mutex<[ParallelFileCarver.CarvedCandidate]>([])
    let candidates = try await ParallelFileCarver.carveStream(
        fromDescriptor: fdRead,
        totalBytes: totalBytes,
        chunkSize: 4_194_304,
        overlapSize: 65_536,
        allowedKinds: [.jpeg],
        onCandidate: { candidate in
            emittedCandidates.withLock { $0.append(candidate) }
        }
    )

    // Verify deduplication: exactly 1 candidate returned despite being in overlap
    #expect(candidates.count == 1)
    #expect(emittedCandidates.withLock { $0.count } == 1)
    #expect(candidates[0].offsetInSource == targetOffset)
    #expect(candidates[0].data == jpeg)

    // Now test candidate file emission into recovered.1 subdirectory
    let outputDir = tmpDir.appending(path: "output", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: false)
    let outputFD = open(outputDir.path, O_RDONLY | O_DIRECTORY)
    #expect(outputFD >= 0)
    defer { close(outputFD) }

    // Subdirectory recovered.1
    #expect(mkdirat(outputFD, "recovered.1", 0o700) == 0)
    let subFD = openat(outputFD, "recovered.1", O_RDONLY | O_DIRECTORY)
    #expect(subFD >= 0)
    defer { close(subFD) }

    let hexOffset = String(format: "%08llx", targetOffset)
    let fileName = "rec_\(hexOffset).jpg"
    let fileFD = openat(subFD, fileName, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    #expect(fileFD >= 0)
    candidates[0].data.withUnsafeBytes { raw in
        let written = write(fileFD, raw.baseAddress, raw.count)
        #expect(written == raw.count)
    }
    close(fileFD)

    // Verify candidate file exists on disk with 0o600 permissions
    let candidatePath = outputDir.appending(path: "recovered.1/\(fileName)")
    #expect(FileManager.default.fileExists(atPath: candidatePath.path))
    let attrs = try FileManager.default.attributesOfItem(atPath: candidatePath.path)
    let permissions = (attrs[.posixPermissions] as? NSNumber)?.intValue
    #expect(permissions == 0o600)
    let diskData = try Data(contentsOf: candidatePath)
    #expect(diskData == jpeg)
}
