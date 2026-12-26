#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation

/// Clean-room file carver in Swift for identifying and recovering files from unallocated or damaged image sectors.
///
/// Attribution & References:
/// - Christophe GRENIER and the PhotoRec / TestDisk open-source project (CGSecurity)
/// - ISO/IEC 10918-1 (JPEG specification), W3C Portable Network Graphics (PNG) Specification (Second Edition),
///   Adobe PDF Reference 1.7, PKWARE ZIP File Format Specification, SQLite Database File Format.
public enum ParallelFileCarver {

    public enum CarvedFileKind: String, Sendable, CaseIterable {
        case jpeg = "jpg"
        case png = "png"
        case pdf = "pdf"
        case zip = "zip"
        case sqlite = "sqlite"
        case mp4 = "mp4"

        public var mimeType: String {
            switch self {
            case .jpeg: "image/jpeg"
            case .png: "image/png"
            case .pdf: "application/pdf"
            case .zip: "application/zip"
            case .sqlite: "application/x-sqlite3"
            case .mp4: "video/mp4"
            }
        }
    }

    public struct CarvedCandidate: Sendable, Equatable {
        public let kind: CarvedFileKind
        public let offsetInSource: UInt64
        public let byteCount: UInt64
        public let data: Data

        public init(kind: CarvedFileKind, offsetInSource: UInt64, byteCount: UInt64, data: Data) {
            self.kind = kind
            self.offsetInSource = offsetInSource
            self.byteCount = byteCount
            self.data = data
        }
    }

    /// Scans a byte buffer for file signatures and returns validated carved candidates.
    /// - Parameters:
    ///   - buffer: The raw disk or image bytes to scan.
    ///   - baseOffset: The logical starting offset of this buffer on the source image.
    ///   - maximumFileBytes: Upper bound on individual candidate file size (default: 64 MiB).
    ///   - sectorAlignment: Alignment boundary to search for file starts (typically 512 bytes).
    /// Scans a byte buffer for file signatures and returns validated carved candidates.
    /// - Parameters:
    ///   - buffer: The raw disk or image bytes to scan.
    ///   - baseOffset: The logical starting offset of this buffer on the source image.
    ///   - maximumFileBytes: Upper bound on individual candidate file size (default: 64 MiB).
    ///   - sectorAlignment: Alignment boundary to search for file starts (typically 512 bytes).
    ///   - allowedKinds: Optional set of signature kinds to carve; nil admits all supported kinds.
    public static func carve(
        in buffer: Data,
        baseOffset: UInt64 = 0,
        maximumFileBytes: UInt64 = 67_108_864,
        sectorAlignment: Int = 512,
        allowedKinds: Set<CarvedFileKind>? = nil
    ) -> [CarvedCandidate] {
        (try? carveChunk(
            buffer: buffer,
            chunkStart: baseOffset,
            fd: -1,
            totalBytes: baseOffset + UInt64(buffer.count),
            maximumFileBytes: maximumFileBytes,
            sectorAlignment: sectorAlignment,
            allowedKinds: allowedKinds
        )) ?? []
    }

    /// Reads exactly `count` bytes from `fd` at logical offset `offset`, retrying on EINTR.
    /// Returns fewer than `count` bytes only if end of file is reached.
    public static func preadFully(fd: Int32, offset: UInt64, count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var buffer = Data(count: count)
        var totalRead = 0
        while totalRead < count {
            let toRead = count - totalRead
            let bytes = buffer.withUnsafeMutableBytes { raw in
                pread(fd, raw.baseAddress!.advanced(by: totalRead), toRead, off_t(offset + UInt64(totalRead)))
            }
            if bytes < 0 {
                if errno == EINTR { continue }
                throw RecoveryFailure.io(errno)
            }
            if bytes == 0 {
                buffer.removeSubrange(totalRead..<count)
                break
            }
            totalRead += bytes
        }
        return buffer
    }

    /// Scans an in-memory chunk buffer, optionally reading contiguous sector runs from `fd`
    /// via `pread` when candidate lengths exceed the chunk boundary up to `maximumFileBytes`.
    public static func carveChunk(
        buffer: Data,
        chunkStart: UInt64,
        fd: Int32 = -1,
        totalBytes: UInt64 = 0,
        maximumFileBytes: UInt64 = 67_108_864,
        sectorAlignment: Int = 512,
        allowedKinds: Set<CarvedFileKind>? = nil
    ) throws -> [CarvedCandidate] {
        var candidates: [CarvedCandidate] = []
        let count = buffer.count
        guard count >= 16 else { return candidates }

        func isAllowed(_ kind: CarvedFileKind) -> Bool {
            allowedKinds == nil || allowedKinds!.contains(kind)
        }

        var offset = 0
        while offset + 16 <= count {
            let absoluteOffset = chunkStart + UInt64(offset)

            // JPEG: SOI 0xFF 0xD8 0xFF
            if isAllowed(.jpeg), offset + 4 <= count,
               buffer[buffer.startIndex + offset] == 0xFF,
               buffer[buffer.startIndex + offset + 1] == 0xD8,
               buffer[buffer.startIndex + offset + 2] == 0xFF {
                if let jpeg = carveJPEG(in: buffer, start: offset, maxBytes: maximumFileBytes) {
                    candidates.append(CarvedCandidate(kind: .jpeg, offsetInSource: absoluteOffset,
                                                     byteCount: UInt64(jpeg.count), data: jpeg))
                    let advance = max(sectorAlignment, ((jpeg.count + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                    offset += advance
                    continue
                } else if fd >= 0 {
                    let available = min(maximumFileBytes, totalBytes > absoluteOffset ? totalBytes - absoluteOffset : 0)
                    if available > UInt64(count - offset),
                       let extended = try? preadFully(fd: fd, offset: absoluteOffset, count: Int(available)) {
                        if let jpeg = carveJPEG(in: extended, start: 0, maxBytes: maximumFileBytes) {
                            candidates.append(CarvedCandidate(kind: .jpeg, offsetInSource: absoluteOffset,
                                                             byteCount: UInt64(jpeg.count), data: jpeg))
                            let advance = max(sectorAlignment, ((jpeg.count + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                            offset += advance
                            continue
                        }
                    }
                }
            }

            // PNG: 89 50 4E 47 0D 0A 1A 0A
            if isAllowed(.png), offset + 8 <= count,
               buffer[buffer.startIndex + offset] == 0x89,
               buffer[buffer.startIndex + offset + 1] == 0x50,
               buffer[buffer.startIndex + offset + 2] == 0x4E,
               buffer[buffer.startIndex + offset + 3] == 0x47,
               buffer[buffer.startIndex + offset + 4] == 0x0D,
               buffer[buffer.startIndex + offset + 5] == 0x0A,
               buffer[buffer.startIndex + offset + 6] == 0x1A,
               buffer[buffer.startIndex + offset + 7] == 0x0A {
                if let png = carvePNG(in: buffer, start: offset, maxBytes: maximumFileBytes) {
                    candidates.append(CarvedCandidate(kind: .png, offsetInSource: absoluteOffset,
                                                     byteCount: UInt64(png.count), data: png))
                    let advance = max(sectorAlignment, ((png.count + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                    offset += advance
                    continue
                } else if fd >= 0 {
                    let available = min(maximumFileBytes, totalBytes > absoluteOffset ? totalBytes - absoluteOffset : 0)
                    if available > UInt64(count - offset),
                       let extended = try? preadFully(fd: fd, offset: absoluteOffset, count: Int(available)) {
                        if let png = carvePNG(in: extended, start: 0, maxBytes: maximumFileBytes) {
                            candidates.append(CarvedCandidate(kind: .png, offsetInSource: absoluteOffset,
                                                             byteCount: UInt64(png.count), data: png))
                            let advance = max(sectorAlignment, ((png.count + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                            offset += advance
                            continue
                        }
                    }
                }
            }

            // PDF: %PDF-
            if isAllowed(.pdf), offset + 5 <= count,
               buffer[buffer.startIndex + offset] == 0x25,
               buffer[buffer.startIndex + offset + 1] == 0x50,
               buffer[buffer.startIndex + offset + 2] == 0x44,
               buffer[buffer.startIndex + offset + 3] == 0x46,
               buffer[buffer.startIndex + offset + 4] == 0x2D {
                if let pdf = carvePDF(in: buffer, start: offset, maxBytes: maximumFileBytes) {
                    candidates.append(CarvedCandidate(kind: .pdf, offsetInSource: absoluteOffset,
                                                     byteCount: UInt64(pdf.count), data: pdf))
                    let advance = max(sectorAlignment, ((pdf.count + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                    offset += advance
                    continue
                } else if fd >= 0 {
                    let available = min(maximumFileBytes, totalBytes > absoluteOffset ? totalBytes - absoluteOffset : 0)
                    if available > UInt64(count - offset),
                       let extended = try? preadFully(fd: fd, offset: absoluteOffset, count: Int(available)) {
                        if let pdf = carvePDF(in: extended, start: 0, maxBytes: maximumFileBytes) {
                            candidates.append(CarvedCandidate(kind: .pdf, offsetInSource: absoluteOffset,
                                                             byteCount: UInt64(pdf.count), data: pdf))
                            let advance = max(sectorAlignment, ((pdf.count + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                            offset += advance
                            continue
                        }
                    }
                }
            }

            // ZIP / DOCX: 50 4B 03 04
            if isAllowed(.zip), offset + 4 <= count,
               buffer[buffer.startIndex + offset] == 0x50,
               buffer[buffer.startIndex + offset + 1] == 0x4B,
               buffer[buffer.startIndex + offset + 2] == 0x03,
               buffer[buffer.startIndex + offset + 3] == 0x04 {
                if let zip = carveZIP(in: buffer, start: offset, maxBytes: maximumFileBytes) {
                    candidates.append(CarvedCandidate(kind: .zip, offsetInSource: absoluteOffset,
                                                     byteCount: UInt64(zip.count), data: zip))
                    let advance = max(sectorAlignment, ((zip.count + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                    offset += advance
                    continue
                } else if fd >= 0 {
                    let available = min(maximumFileBytes, totalBytes > absoluteOffset ? totalBytes - absoluteOffset : 0)
                    if available > UInt64(count - offset),
                       let extended = try? preadFully(fd: fd, offset: absoluteOffset, count: Int(available)) {
                        if let zip = carveZIP(in: extended, start: 0, maxBytes: maximumFileBytes) {
                            candidates.append(CarvedCandidate(kind: .zip, offsetInSource: absoluteOffset,
                                                             byteCount: UInt64(zip.count), data: zip))
                            let advance = max(sectorAlignment, ((zip.count + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                            offset += advance
                            continue
                        }
                    }
                }
            }

            // SQLite: "SQLite format 3\0"
            if isAllowed(.sqlite), offset + 100 <= count {
                let sqliteMagic: [UInt8] = [0x53, 0x51, 0x4C, 0x69, 0x74, 0x65, 0x20, 0x66, 0x6F, 0x72, 0x6D, 0x61, 0x74, 0x20, 0x33, 0x00]
                var matches = true
                for i in 0..<16 {
                    if buffer[buffer.startIndex + offset + i] != sqliteMagic[i] {
                        matches = false; break
                    }
                }
                if matches {
                    if let sqlite = carveSQLite(in: buffer, start: offset, maxBytes: maximumFileBytes) {
                        candidates.append(CarvedCandidate(kind: .sqlite, offsetInSource: absoluteOffset,
                                                         byteCount: UInt64(sqlite.count), data: sqlite))
                        let advance = max(sectorAlignment, ((sqlite.count + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                        offset += advance
                        continue
                    } else if fd >= 0 {
                        let rawPageSize = Int(buffer[buffer.startIndex + offset + 16]) << 8 | Int(buffer[buffer.startIndex + offset + 17])
                        let pageSize = rawPageSize == 1 ? 65536 : rawPageSize
                        if [512, 1024, 2048, 4096, 8192, 16384, 32768, 65536].contains(pageSize) {
                            let pageCount = Int(buffer[buffer.startIndex + offset + 28]) << 24 |
                                            Int(buffer[buffer.startIndex + offset + 29]) << 16 |
                                            Int(buffer[buffer.startIndex + offset + 30]) << 8 |
                                            Int(buffer[buffer.startIndex + offset + 31])
                            if pageCount > 0 {
                                let (totalDBBytes, overflow) = UInt64(pageCount).multipliedReportingOverflow(by: UInt64(pageSize))
                                if !overflow, totalDBBytes <= maximumFileBytes, absoluteOffset + totalDBBytes <= totalBytes {
                                    if let dbData = try? preadFully(fd: fd, offset: absoluteOffset, count: Int(totalDBBytes)) {
                                        candidates.append(CarvedCandidate(kind: .sqlite, offsetInSource: absoluteOffset,
                                                                         byteCount: totalDBBytes, data: dbData))
                                        let advance = max(sectorAlignment, ((Int(totalDBBytes) + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                                        offset += advance
                                        continue
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // MP4 / MOV: ftyp at offset 4..7
            if isAllowed(.mp4), offset + 12 <= count,
               buffer[buffer.startIndex + offset + 4] == 0x66,
               buffer[buffer.startIndex + offset + 5] == 0x74,
               buffer[buffer.startIndex + offset + 6] == 0x79,
               buffer[buffer.startIndex + offset + 7] == 0x70 {
                if let mp4 = carveMP4(in: buffer, start: offset, maxBytes: maximumFileBytes) {
                    candidates.append(CarvedCandidate(kind: .mp4, offsetInSource: absoluteOffset,
                                                     byteCount: UInt64(mp4.count), data: mp4))
                    let advance = max(sectorAlignment, ((mp4.count + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                    offset += advance
                    continue
                } else if fd >= 0 {
                    let available = min(maximumFileBytes, totalBytes > absoluteOffset ? totalBytes - absoluteOffset : 0)
                    if available > UInt64(count - offset),
                       let extended = try? preadFully(fd: fd, offset: absoluteOffset, count: Int(available)) {
                        if let mp4 = carveMP4(in: extended, start: 0, maxBytes: maximumFileBytes) {
                            candidates.append(CarvedCandidate(kind: .mp4, offsetInSource: absoluteOffset,
                                                             byteCount: UInt64(mp4.count), data: mp4))
                            let advance = max(sectorAlignment, ((mp4.count + sectorAlignment - 1) / sectorAlignment) * sectorAlignment)
                            offset += advance
                            continue
                        }
                    }
                }
            }

            offset += sectorAlignment
        }

        return candidates
    }

    private struct ChunkRange: Sendable {
        let index: Int
        let start: UInt64
        let length: Int
    }

    /// Streams an open file descriptor in 4 MiB chunks with 64 KiB boundary overlap, carving candidates concurrently.
    /// Deduplicates candidate starts via `Set<UInt64>` and handles large files spanning beyond chunk boundaries.
    public static func carveStream(
        fromDescriptor fd: Int32,
        totalBytes: UInt64,
        chunkSize: Int = 4_194_304,
        overlapSize: Int = 65_536,
        maximumFileBytes: UInt64 = 67_108_864,
        sectorAlignment: Int = 512,
        allowedKinds: Set<CarvedFileKind>? = nil,
        jobID: UUID = UUID(),
        cancellation: (@Sendable () -> Bool)? = nil,
        progress: (@Sendable (RecoveryProgress) -> Void)? = nil,
        bufferResults: Bool = true,
        onCandidate: (@Sendable (CarvedCandidate) throws -> Void)? = nil
    ) async throws -> [CarvedCandidate] {
        guard totalBytes > 0 else { return [] }

        let effectiveChunkSize = max(sectorAlignment * 2, chunkSize)
        let effectiveOverlap = min(effectiveChunkSize / 2, max(0, overlapSize))
        let step = effectiveChunkSize - effectiveOverlap
        guard step > 0 else { return [] }

        var chunkRanges: [ChunkRange] = []
        var currentStart: UInt64 = 0
        var index = 0
        while currentStart < totalBytes {
            let length = Int(min(UInt64(effectiveChunkSize), totalBytes - currentStart))
            chunkRanges.append(ChunkRange(index: index, start: currentStart, length: length))
            currentStart += UInt64(step)
            index += 1
        }

        progress?(RecoveryProgress(jobID: jobID, imageBytes: totalBytes, bytesRead: 0, phase: "Scanning file signatures", candidatesFound: 0))

        var discoveredOffsets = Set<UInt64>()
        var allCandidates: [CarvedCandidate] = []
        var bytesScanned: UInt64 = 0

        let concurrency = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
        let totalChunks = chunkRanges.count
        var nextChunkIndex = 0

        try await withThrowingTaskGroup(of: (Int, [CarvedCandidate], Int).self) { group in
            func submitNext() {
                if nextChunkIndex < totalChunks {
                    let chunk = chunkRanges[nextChunkIndex]
                    nextChunkIndex += 1
                    group.addTask {
                        if Task.isCancelled || (cancellation?() == true) {
                            throw RecoveryFailure.cancelled
                        }
                        let data = try preadFully(fd: fd, offset: chunk.start, count: chunk.length)
                        if Task.isCancelled || (cancellation?() == true) {
                            throw RecoveryFailure.cancelled
                        }
                        let candidates = try carveChunk(
                            buffer: data,
                            chunkStart: chunk.start,
                            fd: fd,
                            totalBytes: totalBytes,
                            maximumFileBytes: maximumFileBytes,
                            sectorAlignment: sectorAlignment,
                            allowedKinds: allowedKinds
                        )
                        return (chunk.index, candidates, data.count)
                    }
                }
            }

            for _ in 0..<concurrency {
                submitNext()
            }

            while let result = try await group.next() {
                if Task.isCancelled || (cancellation?() == true) {
                    group.cancelAll()
                    throw RecoveryFailure.cancelled
                }

                let (_, chunkCandidates, chunkBytes) = result
                bytesScanned += UInt64(chunkBytes)

                for candidate in chunkCandidates {
                    if !discoveredOffsets.contains(candidate.offsetInSource) {
                        discoveredOffsets.insert(candidate.offsetInSource)
                        if bufferResults {
                            allCandidates.append(candidate)
                        } else {
                            allCandidates.append(CarvedCandidate(
                                kind: candidate.kind,
                                offsetInSource: candidate.offsetInSource,
                                byteCount: candidate.byteCount,
                                data: Data()
                            ))
                        }
                        try onCandidate?(candidate)
                    }
                }

                let currentRead = min(totalBytes, bytesScanned)
                progress?(RecoveryProgress(
                    jobID: jobID,
                    imageBytes: totalBytes,
                    bytesRead: currentRead,
                    phase: "Scanning file signatures",
                    candidatesFound: discoveredOffsets.count
                ))

                submitNext()
            }
        }

        allCandidates.sort { $0.offsetInSource < $1.offsetInSource }
        return allCandidates
    }

    // MARK: - Format Handlers

    /// Carves a JPEG: SOI `0xFF 0xD8 0xFF`, scans until EOI `0xFF 0xD9`.
    public static func carveJPEG(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        guard start + 4 <= buffer.count else { return nil }
        guard buffer[buffer.startIndex + start] == 0xFF,
              buffer[buffer.startIndex + start + 1] == 0xD8,
              buffer[buffer.startIndex + start + 2] == 0xFF else { return nil }

        let limit = min(buffer.count, start + Int(min(maxBytes, UInt64(Int.max))))
        var idx = start + 3

        while idx + 1 < limit {
            if buffer[buffer.startIndex + idx] == 0xFF && buffer[buffer.startIndex + idx + 1] == 0xD9 {
                let length = (idx + 2) - start
                guard length >= 128 else { return nil }
                return buffer.subdata(in: (buffer.startIndex + start)..<(buffer.startIndex + start + length))
            }
            idx += 1
        }
        return nil
    }

    /// Carves a PNG: Magic `89 50 4E 47 0D 0A 1A 0A`, walks chunks until `IEND` + CRC.
    public static func carvePNG(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        guard start + 8 <= buffer.count else { return nil }
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        for i in 0..<8 {
            guard buffer[buffer.startIndex + start + i] == signature[i] else { return nil }
        }

        let limit = min(buffer.count, start + Int(min(maxBytes, UInt64(Int.max))))
        var offset = start + 8

        while offset + 8 <= limit {
            let chunkLen = Int(buffer[buffer.startIndex + offset]) << 24 |
                           Int(buffer[buffer.startIndex + offset + 1]) << 16 |
                           Int(buffer[buffer.startIndex + offset + 2]) << 8 |
                           Int(buffer[buffer.startIndex + offset + 3])
            guard chunkLen >= 0, offset + 8 + chunkLen + 4 <= limit else { return nil }

            let chunkType = String(decoding: buffer.subdata(in: (buffer.startIndex + offset + 4)..<(buffer.startIndex + offset + 8)), as: UTF8.self)
            offset += 8 + chunkLen + 4 // Header (8) + Data (chunkLen) + CRC (4)

            if chunkType == "IEND" {
                let totalLength = offset - start
                return buffer.subdata(in: (buffer.startIndex + start)..<(buffer.startIndex + start + totalLength))
            }
        }
        return nil
    }

    /// Carves a PDF: Starts with `%PDF-` (`25 50 44 46 2D`), scans for `%%EOF`.
    public static func carvePDF(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        guard start + 5 <= buffer.count else { return nil }
        guard buffer[buffer.startIndex + start] == 0x25,     // %
              buffer[buffer.startIndex + start + 1] == 0x50, // P
              buffer[buffer.startIndex + start + 2] == 0x44, // D
              buffer[buffer.startIndex + start + 3] == 0x46, // F
              buffer[buffer.startIndex + start + 4] == 0x2D else { return nil } // -

        let limit = min(buffer.count, start + Int(min(maxBytes, UInt64(Int.max))))
        var lastEOF: Int?
        var idx = start + 5

        while idx + 5 <= limit {
            if buffer[buffer.startIndex + idx] == 0x25 &&     // %
               buffer[buffer.startIndex + idx + 1] == 0x25 && // %
               buffer[buffer.startIndex + idx + 2] == 0x45 && // E
               buffer[buffer.startIndex + idx + 3] == 0x4F && // O
               buffer[buffer.startIndex + idx + 4] == 0x46 {  // F
                lastEOF = idx + 5
                // Consume trailing whitespace or newline if present
                if lastEOF! < limit && (buffer[buffer.startIndex + lastEOF!] == 0x0A || buffer[buffer.startIndex + lastEOF!] == 0x0D) {
                    lastEOF! += 1
                    if lastEOF! < limit && (buffer[buffer.startIndex + lastEOF!] == 0x0A || buffer[buffer.startIndex + lastEOF!] == 0x0D) {
                        lastEOF! += 1
                    }
                }
            }
            idx += 1
        }

        if let end = lastEOF {
            let length = end - start
            return buffer.subdata(in: (buffer.startIndex + start)..<(buffer.startIndex + start + length))
        }
        return nil
    }

    /// Carves a ZIP archive: Header `50 4B 03 04`, finds End of Central Directory `50 4B 05 06`.
    public static func carveZIP(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        guard start + 4 <= buffer.count else { return nil }
        guard buffer[buffer.startIndex + start] == 0x50,     // P
              buffer[buffer.startIndex + start + 1] == 0x4B, // K
              buffer[buffer.startIndex + start + 2] == 0x03,
              buffer[buffer.startIndex + start + 3] == 0x04 else { return nil }

        let limit = min(buffer.count, start + Int(min(maxBytes, UInt64(Int.max))))
        var idx = start + 4

        while idx + 22 <= limit {
            if buffer[buffer.startIndex + idx] == 0x50 &&
               buffer[buffer.startIndex + idx + 1] == 0x4B &&
               buffer[buffer.startIndex + idx + 2] == 0x05 &&
               buffer[buffer.startIndex + idx + 3] == 0x06 {
                // EOCD record found. Read comment length at offset 20 (2 bytes LE)
                let commentLen = Int(buffer[buffer.startIndex + idx + 20]) | (Int(buffer[buffer.startIndex + idx + 21]) << 8)
                let totalLen = (idx + 22 + commentLen) - start
                guard start + totalLen <= limit else { return nil }
                return buffer.subdata(in: (buffer.startIndex + start)..<(buffer.startIndex + start + totalLen))
            }
            idx += 1
        }
        return nil
    }

    /// Carves SQLite 3: Header `SQLite format 3\000` (16 bytes). Reads page size and page count.
    public static func carveSQLite(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        guard start + 100 <= buffer.count else { return nil }
        let signature = Array("SQLite format 3\0".utf8)
        for i in 0..<16 {
            guard buffer[buffer.startIndex + start + i] == signature[i] else { return nil }
        }

        // Page size at offset 16 (2 bytes, big-endian)
        let rawPageSize = Int(buffer[buffer.startIndex + start + 16]) << 8 | Int(buffer[buffer.startIndex + start + 17])
        let pageSize = rawPageSize == 1 ? 65536 : rawPageSize
        guard [512, 1024, 2048, 4096, 8192, 16384, 32768, 65536].contains(pageSize) else { return nil }

        // In-header database size in pages at offset 28 (4 bytes, big-endian)
        let pageCount = Int(buffer[buffer.startIndex + start + 28]) << 24 |
                        Int(buffer[buffer.startIndex + start + 29]) << 16 |
                        Int(buffer[buffer.startIndex + start + 30]) << 8 |
                        Int(buffer[buffer.startIndex + start + 31])
        guard pageCount > 0 else { return nil }

        let (totalBytes, overflow) = UInt64(pageCount).multipliedReportingOverflow(by: UInt64(pageSize))
        guard !overflow, totalBytes <= maxBytes, start + Int(totalBytes) <= buffer.count else { return nil }

        return buffer.subdata(in: (buffer.startIndex + start)..<(buffer.startIndex + start + Int(totalBytes)))
    }

    /// Carves an MP4 / MOV file: 4-byte box size + `ftyp` (offset 4..7). Walks top-level boxes.
    public static func carveMP4(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        guard start + 12 <= buffer.count else { return nil }
        guard buffer[buffer.startIndex + start + 4] == 0x66 && // f
              buffer[buffer.startIndex + start + 5] == 0x74 && // t
              buffer[buffer.startIndex + start + 6] == 0x79 && // y
              buffer[buffer.startIndex + start + 7] == 0x70 else { return nil } // p

        let limit = min(buffer.count, start + Int(min(maxBytes, UInt64(Int.max))))
        let maxLimit = start + Int(min(maxBytes, UInt64(Int.max)))
        var offset = start
        var totalLength = 0
        var hasMoov = false
        var hasMdat = false
        var hasMoof = false

        while offset + 8 <= limit {
            let b0 = Int(buffer[buffer.startIndex + offset])
            let b1 = Int(buffer[buffer.startIndex + offset + 1])
            let b2 = Int(buffer[buffer.startIndex + offset + 2])
            let b3 = Int(buffer[buffer.startIndex + offset + 3])
            let rawBoxSize = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3

            guard rawBoxSize >= 8 || rawBoxSize == 1 else { break }

            let typeBytes = buffer.subdata(in: (buffer.startIndex + offset + 4)..<(buffer.startIndex + offset + 8))
            guard typeBytes.allSatisfy({ (32...126).contains($0) }) else { break }
            let boxType = String(decoding: typeBytes, as: UTF8.self)

            var boxSize = rawBoxSize
            if boxSize == 1 {
                if offset + 16 <= limit {
                    var largeSize: UInt64 = 0
                    for i in 0..<8 {
                        largeSize = (largeSize << 8) | UInt64(buffer[buffer.startIndex + offset + 8 + i])
                    }
                    guard largeSize >= 16, largeSize <= UInt64(Int.max) else { break }
                    boxSize = Int(largeSize)
                } else if limit < maxLimit {
                    return nil
                } else {
                    break
                }
            }

            let boxEnd = UInt64(offset - start) + UInt64(boxSize)
            guard boxEnd <= maxBytes else { break }

            if offset + boxSize > limit {
                if limit < maxLimit {
                    // Box extends beyond available buffer, but fits within maxBytes.
                    // Signal incomplete container to allow preadFully to fetch extended stream.
                    return nil
                }
                break
            }

            offset += boxSize
            totalLength = offset - start

            if boxType == "moov" { hasMoov = true }
            if boxType == "mdat" { hasMdat = true }
            if boxType == "moof" { hasMoof = true }

            // After a terminal media/metadata box, inspect the next boundary
            if boxType == "moov" || boxType == "mdat" || boxType == "moof" {
                if offset >= limit {
                    if limit < maxLimit && (!hasMoov || (!hasMdat && !hasMoof)) {
                        return nil
                    }
                    break
                }
                if offset + 8 > limit {
                    if limit < maxLimit && (!hasMoov || (!hasMdat && !hasMoof)) {
                        return nil
                    }
                    break
                }
                let nextTypeBytes = buffer.subdata(in: (buffer.startIndex + offset + 4)..<(buffer.startIndex + offset + 8))
                if !nextTypeBytes.allSatisfy({ (32...126).contains($0) }) {
                    break
                }
            }
        }

        guard totalLength >= 64 else { return nil }
        guard hasMoov || hasMdat || hasMoof else { return nil }
        return buffer.subdata(in: (buffer.startIndex + start)..<(buffer.startIndex + start + totalLength))
    }
}
