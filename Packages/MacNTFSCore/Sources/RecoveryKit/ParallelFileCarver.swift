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

        /// Lower bounds of the individual parsers, including their terminators.
        fileprivate var minimumBytes: UInt64 {
            switch self {
            case .jpeg: 128
            case .png: 20
            case .pdf: 10
            case .zip: 26
            case .sqlite: 512
            case .mp4: 64
            }
        }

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

    /// Scan relative to the first byte of this buffer. baseOffset labels results.
    public static func carve(
        in buffer: Data,
        baseOffset: UInt64 = 0,
        maximumFileBytes: UInt64 = 67_108_864,
        sectorAlignment: Int = 512,
        allowedKinds: Set<CarvedFileKind>? = nil
    ) -> [CarvedCandidate] {
        (try? carveChunk(buffer: buffer, chunkStart: baseOffset, maximumFileBytes: maximumFileBytes,
                         sectorAlignment: sectorAlignment, allowedKinds: allowedKinds, fastCancellation: nil)) ?? []
    }

    private static func checkCancellation(_ cancellation: (@Sendable () -> Bool)?) throws {
        if Task.isCancelled || cancellation?() == true { throw RecoveryFailure.cancelled }
    }

    /// Read up to count bytes. Only EOF may return fewer. A scan requires all requested bytes.
    public static func preadFully(fd: Int32, offset: UInt64, count: Int) throws -> Data {
        try read(fd: fd, offset: offset, count: count, requireFull: false, cancellation: nil)
    }

    private static func read(
        fd: Int32, offset: UInt64, count: Int, requireFull: Bool, cancellation: (@Sendable () -> Bool)?
    ) throws -> Data {
        guard count >= 0 else { throw RecoveryFailure.io(EINVAL) }
        guard let position = off_t(exactly: offset), count <= off_t.max - position,
              UInt64(count) <= RecoveryLimits.maximumFileBytes else { throw RecoveryFailure.io(EOVERFLOW) }
        var buffer = Data()
        var totalRead = 0
        while totalRead < count {
            try checkCancellation(cancellation)
            // Avoid a single untrusted allocation before a short read or bad descriptor.
            let toRead = min(4_194_304, count - totalRead)
            buffer.count = totalRead + toRead
            let (bytes, error) = buffer.withUnsafeMutableBytes { raw in
                let result = pread(fd, raw.baseAddress!.advanced(by: totalRead), toRead, position + off_t(totalRead))
                return (result, errno)
            }
            if bytes < 0 {
                if error == EINTR { continue }
                throw RecoveryFailure.io(error)
            }
            if bytes == 0 {
                if requireFull { throw RecoveryFailure.sourceChanged }
                buffer.count = totalRead
                break
            }
            totalRead += bytes
        }
        return buffer
    }

    /// A standalone chunk owns every start in the buffer. An optional descriptor supplies
    /// contiguous bytes beyond its end, up to the file and caller's candidate limits.
    public static func carveChunk(
        buffer: Data,
        chunkStart: UInt64,
        fd: Int32 = -1,
        totalBytes: UInt64 = 0,
        maximumFileBytes: UInt64 = 67_108_864,
        sectorAlignment: Int = 512,
        allowedKinds: Set<CarvedFileKind>? = nil
    ) throws -> [CarvedCandidate] {
        try scan(buffer: buffer, start: chunkStart, owned: buffer.count, reader: extensionReader(fd, nil),
                 totalBytes: totalBytes,
                 maximumFileBytes: maximumFileBytes, alignment: sectorAlignment, allowedKinds: allowedKinds,
                 cancellation: nil, fastCancellation: nil)
    }

    /// Buffer-only scan using the same interruptible parser as the streaming workers.
    static func carveChunk(
        buffer: Data, chunkStart: UInt64, maximumFileBytes: UInt64 = 67_108_864,
        sectorAlignment: Int = 512, allowedKinds: Set<CarvedFileKind>? = nil,
        fastCancellation: (@Sendable () -> Bool)?
    ) throws -> [CarvedCandidate] {
        try scan(buffer: buffer, start: chunkStart, owned: buffer.count, reader: nil, totalBytes: 0,
                 maximumFileBytes: maximumFileBytes, alignment: sectorAlignment, allowedKinds: allowedKinds,
                 cancellation: nil, fastCancellation: fastCancellation)
    }

    typealias ExtensionRead = @Sendable (_ offset: UInt64, _ count: Int) throws -> Data

    private static func extensionReader(_ fd: Int32, _ cancellation: (@Sendable () -> Bool)?) -> ExtensionRead? {
        guard fd >= 0 else { return nil }
        return { offset, count in
            try read(fd: fd, offset: offset, count: count, requireFull: true, cancellation: cancellation)
        }
    }

    /// The same worker as descriptor scans, with an injectable exact byte source.
    static func carveChunk(
        buffer: Data, chunkStart: UInt64, totalBytes: UInt64, maximumFileBytes: UInt64 = 67_108_864,
        sectorAlignment: Int = 512, allowedKinds: Set<CarvedFileKind>? = nil,
        fastCancellation: (@Sendable () -> Bool)? = nil, read: @escaping ExtensionRead
    ) throws -> [CarvedCandidate] {
        guard totalBytes > 0 else { throw RecoveryFailure.sourceUnsupported }
        return try scan(buffer: buffer, start: chunkStart, owned: buffer.count, reader: read, totalBytes: totalBytes,
                        maximumFileBytes: maximumFileBytes, alignment: sectorAlignment, allowedKinds: allowedKinds,
                        cancellation: nil, fastCancellation: fastCancellation)
    }

    private static func scan(
        buffer: Data, start: UInt64, owned: Int, reader: ExtensionRead?, totalBytes: UInt64,
        maximumFileBytes: UInt64, alignment: Int, allowedKinds: Set<CarvedFileKind>?,
        cancellation: (@Sendable () -> Bool)?, fastCancellation: (@Sendable () -> Bool)?
    ) throws -> [CarvedCandidate] {
        guard alignment > 0 else { throw RecoveryFailure.io(EINVAL) }
        let (end, overflow) = start.addingReportingOverflow(UInt64(buffer.count))
        guard !overflow, totalBytes == 0 || end <= totalBytes else { throw RecoveryFailure.sourceUnsupported }
        let limit = min(maximumFileBytes, RecoveryLimits.maximumFileBytes)
        var candidates: [CarvedCandidate] = []
        var window = buffer
        var markers = MarkerSearch()
        var offset = 0
        var lastCheck = 0
        while offset < owned, buffer.count - offset >= 4 {
            if offset == 0 || offset - lastCheck >= 262_144 {
                try checkCancellation(fastCancellation)
                try checkCancellation(cancellation)
                lastCheck = offset
            }
            let absolute = start + UInt64(offset)
            var length = 1
            if let kind = signature(in: buffer, offset: offset, allowed: allowedKinds),
               let data = try recover(kind, buffer: buffer, offset: offset, absolute: absolute, reader: reader,
                                      window: &window, markers: &markers, owned: owned, alignment: alignment,
                                      totalBytes: totalBytes, limit: limit,
                                      fastCancellation: fastCancellation) {
                guard candidates.count < RecoveryLimits.maximumCandidateFiles else { throw RecoveryFailure.outputLimit }
                length = data.count
                candidates.append(CarvedCandidate(kind: kind, offsetInSource: absolute,
                                                   byteCount: UInt64(length), data: data))
            }
            // Advance by whole sectors only after proving the next offset is representable.
            let sectors = (length - 1) / alignment + 1
            guard sectors <= (owned - offset - 1) / alignment else { break }
            offset += sectors * alignment
        }
        try checkCancellation(fastCancellation)
        return candidates
    }

    private static let sqliteMagic = Data("SQLite format 3\0".utf8)
    private static let pngMagic = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])

    private static func signature(in buffer: Data, offset: Int, allowed: Set<CarvedFileKind>?) -> CarvedFileKind? {
        func accepts(_ kind: CarvedFileKind) -> Bool { allowed?.contains(kind) ?? true }
        let i = buffer.startIndex + offset
        switch buffer[i] {
        case 0xff where accepts(.jpeg) && buffer[i + 1] == 0xd8 && buffer[i + 2] == 0xff: return .jpeg
        case 0x89 where accepts(.png) && buffer[i...].starts(with: pngMagic): return .png
        case 0x25 where accepts(.pdf) && buffer[i...].starts(with: "%PDF-".utf8): return .pdf
        case 0x50 where accepts(.zip) && buffer[i...].starts(with: [0x50, 0x4b, 3, 4]): return .zip
        case 0x53 where accepts(.sqlite) && buffer[i...].starts(with: sqliteMagic): return .sqlite
        default: break
        }
        if accepts(.mp4), buffer.count - offset >= 12, buffer[i + 4] == 0x66,
           buffer[i + 5] == 0x74, buffer[i + 6] == 0x79, buffer[i + 7] == 0x70 { return .mp4 }
        return nil
    }

    // Progress through a parser can exceed progress through candidate starts
    // by orders of magnitude. Never call the storage validator in these loops.
    private static let parserInterval = 65_536

    static func verifyPrefix(_ prefix: Data, in extended: Data, poll: () throws -> Void) throws {
        guard prefix.count <= extended.count else { throw RecoveryFailure.sourceChanged }
        var offset = 0
        while offset < prefix.count {
            try poll()
            let count = min(parserInterval, prefix.count - offset)
            guard prefix.dropFirst(offset).prefix(count).elementsEqual(extended.dropFirst(offset).prefix(count))
            else { throw RecoveryFailure.sourceChanged }
            offset += count
        }
    }

    /// Worker-local offsets of the first possible terminator. A miss advances
    /// only the matching parser. Retain enough bytes to recognize a split record.
    private struct MarkerSearch {
        var jpeg = 0
        var pdf = 0
        var zip = 0

        func searched(_ kind: CarvedFileKind, through end: Int) -> Bool {
            switch kind {
            case .jpeg: jpeg >= end - 1
            case .pdf: pdf >= end - 4
            case .zip: zip >= end - 21
            default: false
            }
        }
    }

    private static func recover(
        _ kind: CarvedFileKind, buffer: Data, offset: Int, absolute: UInt64, reader: ExtensionRead?,
        window: inout Data, markers: inout MarkerSearch, owned: Int, alignment: Int,
        totalBytes: UInt64, limit: UInt64,
        fastCancellation: (@Sendable () -> Bool)?
    ) throws -> Data? {
        func poll() throws { try checkCancellation(fastCancellation) }
        var terminal = false
        var archiveLength: Int?
        let available = totalBytes > 0 ? min(limit, totalBytes - absolute) : limit
        guard available >= kind.minimumBytes else { return nil }
        func parse(_ source: Data, at start: Int) throws -> Data? {
            try poll()
            let data: Data? = switch kind {
            case .jpeg: try carveJPEG(in: source, start: start, maxBytes: limit,
                                      next: &markers.jpeg, terminal: &terminal, poll: poll)
            case .png: try carvePNG(in: source, start: start, maxBytes: available, terminal: &terminal, poll: poll)
            case .pdf: try carvePDF(in: source, start: start, maxBytes: limit, next: &markers.pdf, poll: poll)
            case .zip: try carveZIP(in: source, start: start, maxBytes: limit, next: &markers.zip,
                                   archiveLength: &archiveLength, poll: poll)
            case .sqlite: carveSQLite(in: source, start: start, maxBytes: limit)
            case .mp4: try carveMP4(in: source, start: start, maxBytes: limit, poll: poll)
            }
            try poll()
            return data
        }

        if let complete = try parse(buffer, at: offset) { return complete }
        guard !terminal, let reader, totalBytes > absolute else { return nil }
        let prefixLength = buffer.count - offset
        guard available > UInt64(prefixLength) else { return nil }
        func exact(_ position: UInt64, _ count: Int) throws -> Data {
            try poll()
            let bytes = try reader(position, count)
            guard bytes.count == count else { throw RecoveryFailure.sourceChanged }
            try poll()
            return bytes
        }

        // Starts move forward. Every later prefix is a subset of the first
        // checked prefix. Extend this worker's window only at its far end.
        // Even mixed signatures can request at most owned + limit bytes on misses.
        func extend(to length: Int) throws {
            let known = window.count - offset
            guard length > known else { return }
            if window.count == buffer.count {
                let first = try exact(absolute, length)
                try verifyPrefix(buffer.dropFirst(offset), in: first, poll: poll)
                if offset == 0 { window = first }
                else { window.append(first.dropFirst(prefixLength)) }
            } else {
                // Consecutive failed headers would otherwise issue a separate
                // read and storage check for each following sector. Group at
                // most 64 KiB of actual same-kind starts owned by this worker.
                // Each parser still sees its own limit and the exact image end.
                var span = 0
                if length == limit, archiveLength == nil, markers.searched(kind, through: window.count) {
                    let availableStarts = min(owned - 1, buffer.count - 4) - offset
                    let range = min(parserInterval, availableStarts, known)
                    while alignment <= range - span,
                          signature(in: buffer, offset: offset + span + alignment, allowed: nil) == kind {
                        span += alignment
                    }
                }
                let through = Int(min(UInt64(length + span), totalBytes - absolute))
                let tail = try exact(absolute + UInt64(known), through - known)
                window.append(tail)
            }
        }

        var length = Int(available)
        if kind == .sqlite {
            // A standalone chunk may end just after the 16-byte magic. Only
            // extend to the fixed header until that header proves the length.
            guard length >= 100 else { return nil }
            try extend(to: 100)
            guard let bytes = sqliteLength(in: window, start: offset), bytes <= available else { return nil }
            length = Int(bytes)
        } else if let archiveLength {
            guard archiveLength <= length else { return nil }
            length = archiveLength
        }
        let reused = window.count > buffer.count
        try extend(to: length)
        guard let candidate = try parse(window, at: offset) else { return nil }
        if reused {
            // PDF revisions and MP4 box boundaries can depend on bytes past
            // the returned extent. Recheck their complete bounded input.
            let observed = kind == .pdf || kind == .mp4 ? length : candidate.count
            var position = 0
            while position < observed {
                let count = min(1_048_576, observed - position)
                let confirmed = try exact(absolute + UInt64(position), count)
                let expected = window.dropFirst(offset + position).prefix(count)
                try verifyPrefix(expected, in: confirmed, poll: poll)
                position += count
            }
        }
        return candidate
    }

    // Bound per-task input buffers independently of caller-supplied geometry.
    private static let maximumChunkSize = 64 * 1024 * 1024

    /// Read an ordinary image in parallel. A chunk owns a disjoint, sector-aligned range
    /// of possible starts. Overlap supplies lookahead only and never counts toward progress.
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
        try await carveStream(fromDescriptor: fd, totalBytes: totalBytes, chunkSize: chunkSize,
                              overlapSize: overlapSize, maximumFileBytes: maximumFileBytes,
                              sectorAlignment: sectorAlignment, allowedKinds: allowedKinds, jobID: jobID,
                              cancellation: cancellation, fastCancellation: nil, progress: progress,
                              bufferResults: bufferResults, onCandidate: onCandidate)
    }

    /// The fast callback must only consult in-memory state. Task cancellation
    /// also interrupts parser loops when no additional callback is supplied.
    static func carveStream(
        fromDescriptor fd: Int32,
        totalBytes: UInt64,
        chunkSize: Int = 4_194_304,
        overlapSize: Int = 65_536,
        maximumFileBytes: UInt64 = 67_108_864,
        sectorAlignment: Int = 512,
        allowedKinds: Set<CarvedFileKind>? = nil,
        jobID: UUID = UUID(),
        cancellation: (@Sendable () -> Bool)? = nil,
        fastCancellation: (@Sendable () -> Bool)?,
        progress: (@Sendable (RecoveryProgress) -> Void)? = nil,
        bufferResults: Bool = true,
        onCandidate: (@Sendable (CarvedCandidate) throws -> Void)? = nil
    ) async throws -> [CarvedCandidate] {
        try checkCancellation(cancellation)
        guard totalBytes > 0 else { return [] }
        guard totalBytes <= RecoveryLimits.maximumImageBytes else { throw RecoveryFailure.sourceUnsupported }
        guard chunkSize > 0, overlapSize >= 0, sectorAlignment > 0,
              chunkSize <= maximumChunkSize, sectorAlignment <= maximumChunkSize / 2 else { throw RecoveryFailure.io(EINVAL) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw RecoveryFailure.io(errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw RecoveryFailure.sourceUnsupported }
        guard info.st_size >= totalBytes else { throw RecoveryFailure.sourceChanged }

        let width = max(2 * sectorAlignment, chunkSize)
        let overlap = min(width / 2, overlapSize)
        let step = (width - overlap) / sectorAlignment * sectorAlignment
        // The last owned sector must expose a complete SQLite header, even with zero overlap.
        let window = max(width, step + max(0, 100 - sectorAlignment))
        var nextStart: UInt64 = 0
        var scanned: UInt64 = 0
        var results: [CarvedCandidate] = []
        func report() {
            progress?(RecoveryProgress(jobID: jobID, imageBytes: totalBytes, bytesRead: scanned,
                                       phase: "Scanning file signatures", candidatesFound: results.count))
        }
        report()
        try await withThrowingTaskGroup(of: (Int, [CarvedCandidate]).self) { group in
            func submitNext() {
                guard nextStart < totalBytes else { return }
                let start = nextStart
                let remaining = totalBytes - start
                let length = Int(min(UInt64(window), remaining))
                let owned = UInt64(length) == remaining ? length : step
                nextStart += UInt64(owned)
                group.addTask {
                    let bytes = try read(fd: fd, offset: start, count: length, requireFull: true,
                                         cancellation: cancellation)
                    let hits = try scan(buffer: bytes, start: start, owned: owned,
                                        reader: extensionReader(fd, cancellation), totalBytes: totalBytes,
                                        maximumFileBytes: maximumFileBytes, alignment: sectorAlignment,
                                        allowedKinds: allowedKinds, cancellation: cancellation,
                                        fastCancellation: fastCancellation)
                    return (owned, hits)
                }
            }

            for _ in 0..<min(8, max(2, ProcessInfo.processInfo.activeProcessorCount)) { submitNext() }
            while let (owned, hits) = try await group.next() {
                try checkCancellation(cancellation)
                for candidate in hits {
                    try checkCancellation(cancellation)
                    guard results.count < RecoveryLimits.maximumCandidateFiles else { throw RecoveryFailure.outputLimit }
                    try onCandidate?(candidate)
                    results.append(bufferResults ? candidate : CarvedCandidate(
                        kind: candidate.kind, offsetInSource: candidate.offsetInSource,
                        byteCount: candidate.byteCount, data: Data()))
                }
                try checkCancellation(cancellation)
                scanned += UInt64(owned)
                report()
                submitNext()
            }
        }
        try checkCancellation(cancellation)
        results.sort { $0.offsetInSource < $1.offsetInSource }
        return results
    }

    // MARK: - Format Handlers

    /// Carves a JPEG: SOI `0xFF 0xD8 0xFF`, scans until EOI `0xFF 0xD9`.
    public static func carveJPEG(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        var next = 0, terminal = false
        return carveJPEG(in: buffer, start: start, maxBytes: maxBytes, next: &next, terminal: &terminal, poll: {})
    }

    private static func carveJPEG(
        in buffer: Data, start: Int, maxBytes: UInt64, next: inout Int, terminal: inout Bool, poll: () throws -> Void
    ) rethrows -> Data? {
        guard start >= 0, start <= buffer.count - 4 else { return nil }
        guard buffer[buffer.startIndex + start] == 0xFF,
              buffer[buffer.startIndex + start + 1] == 0xD8,
              buffer[buffer.startIndex + start + 2] == 0xFF else { return nil }

        let limit = start + Int(min(maxBytes, UInt64(buffer.count - start)))
        var idx = max(start + 3, next)

        var lastPoll = idx
        while idx + 1 < limit {
            if idx - lastPoll >= parserInterval { try poll(); lastPoll = idx }
            if buffer[buffer.startIndex + idx] == 0xFF && buffer[buffer.startIndex + idx + 1] == 0xD9 {
                let length = (idx + 2) - start
                guard length >= 128 else { terminal = true; return nil }
                return buffer.subdata(in: (buffer.startIndex + start)..<(buffer.startIndex + start + length))
            }
            idx += 1
        }
        next = idx
        return nil
    }

    /// Carves a PNG: Magic `89 50 4E 47 0D 0A 1A 0A`, walks chunks until `IEND` + CRC.
    public static func carvePNG(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        var terminal = false
        return carvePNG(in: buffer, start: start, maxBytes: maxBytes, terminal: &terminal, poll: {})
    }

    private static func carvePNG(
        in buffer: Data, start: Int, maxBytes: UInt64, terminal: inout Bool, poll: () throws -> Void
    ) rethrows -> Data? {
        guard start >= 0, start <= buffer.count - 8 else { return nil }
        guard buffer[(buffer.startIndex + start)...].starts(with: pngMagic) else { return nil }

        let limit = start + Int(min(maxBytes, UInt64(buffer.count - start)))
        var offset = start + 8

        var lastPoll = start
        while offset + 8 <= limit {
            if offset - lastPoll >= parserInterval { try poll(); lastPoll = offset }
            let chunkLen = Int(buffer[buffer.startIndex + offset]) << 24 |
                           Int(buffer[buffer.startIndex + offset + 1]) << 16 |
                           Int(buffer[buffer.startIndex + offset + 2]) << 8 |
                           Int(buffer[buffer.startIndex + offset + 3])
            let isEnd = buffer[(buffer.startIndex + offset + 4)...].starts(with: "IEND".utf8)
            // A nonterminal chunk also needs room for IEND. A short local
            // prefix can be extended, an impossible declared length cannot.
            let required = UInt64(chunkLen) + (isEnd ? 12 : 24)
            guard chunkLen <= Int32.max, !isEnd || chunkLen == 0,
                  required <= maxBytes - UInt64(offset - start) else { terminal = true; return nil }
            guard chunkLen <= limit - offset - 12 else { return nil }
            offset += 8 + chunkLen + 4 // Header (8) + Data (chunkLen) + CRC (4)

            if isEnd {
                let totalLength = offset - start
                return buffer.subdata(in: (buffer.startIndex + start)..<(buffer.startIndex + start + totalLength))
            }
        }
        return nil
    }

    /// Carves a PDF: Starts with `%PDF-` (`25 50 44 46 2D`), scans for `%%EOF`.
    public static func carvePDF(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        var next = 0
        return carvePDF(in: buffer, start: start, maxBytes: maxBytes, next: &next, poll: {})
    }

    private static func carvePDF(
        in buffer: Data, start: Int, maxBytes: UInt64, next: inout Int, poll: () throws -> Void
    ) rethrows -> Data? {
        guard start >= 0, start <= buffer.count - 5 else { return nil }
        guard buffer[buffer.startIndex + start] == 0x25,     // %
              buffer[buffer.startIndex + start + 1] == 0x50, // P
              buffer[buffer.startIndex + start + 2] == 0x44, // D
              buffer[buffer.startIndex + start + 3] == 0x46, // F
              buffer[buffer.startIndex + start + 4] == 0x2D else { return nil } // -

        let limit = start + Int(min(maxBytes, UInt64(buffer.count - start)))
        var lastEOF: Int?
        var idx = max(start + 5, next)

        var lastPoll = idx
        while idx + 5 <= limit {
            if idx - lastPoll >= parserInterval { try poll(); lastPoll = idx }
            // Preserve incremental updates in one document, without merging the next PDF.
            if lastEOF != nil, buffer[buffer.startIndex + idx] == 0x25,
               buffer[(buffer.startIndex + idx)...].starts(with: "%PDF-".utf8) { break }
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
        next = idx
        return nil
    }

    /// Carves a ZIP archive: Header `50 4B 03 04`, finds End of Central Directory `50 4B 05 06`.
    public static func carveZIP(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        var next = 0
        var archiveLength: Int?
        return carveZIP(in: buffer, start: start, maxBytes: maxBytes,
                        next: &next, archiveLength: &archiveLength, poll: {})
    }

    private static func carveZIP(
        in buffer: Data, start: Int, maxBytes: UInt64, next: inout Int, archiveLength: inout Int?,
        poll: () throws -> Void
    ) rethrows -> Data? {
        guard start >= 0, start <= buffer.count - 4 else { return nil }
        guard buffer[buffer.startIndex + start] == 0x50,     // P
              buffer[buffer.startIndex + start + 1] == 0x4B, // K
              buffer[buffer.startIndex + start + 2] == 0x03,
              buffer[buffer.startIndex + start + 3] == 0x04 else { return nil }

        let limit = start + Int(min(maxBytes, UInt64(buffer.count - start)))
        var idx = max(start + 4, next)

        var lastPoll = idx
        while idx + 22 <= limit {
            if idx - lastPoll >= parserInterval { try poll(); lastPoll = idx }
            if buffer[buffer.startIndex + idx] == 0x50 &&
               buffer[buffer.startIndex + idx + 1] == 0x4B &&
               buffer[buffer.startIndex + idx + 2] == 0x05 &&
               buffer[buffer.startIndex + idx + 3] == 0x06 {
                // EOCD record found. Read comment length at offset 20 (2 bytes LE)
                let commentLen = Int(buffer[buffer.startIndex + idx + 20]) | (Int(buffer[buffer.startIndex + idx + 21]) << 8)
                let totalLen = (idx + 22 + commentLen) - start
                guard start + totalLen <= limit else {
                    next = idx
                    archiveLength = totalLen
                    return nil
                }
                return buffer.subdata(in: (buffer.startIndex + start)..<(buffer.startIndex + start + totalLen))
            }
            idx += 1
        }
        next = idx
        return nil
    }

    /// Carves SQLite 3: Header `SQLite format 3\000` (16 bytes). Reads page size and page count.
    public static func carveSQLite(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        guard let length = sqliteLength(in: buffer, start: start),
              length <= maxBytes, length <= UInt64(buffer.count - start) else { return nil }
        let first = buffer.startIndex + start
        return buffer.subdata(in: first..<(first + Int(length)))
    }

    private static func sqliteLength(in buffer: Data, start: Int) -> UInt64? {
        guard start >= 0, start <= buffer.count - 100,
              buffer[(buffer.startIndex + start)...].starts(with: sqliteMagic) else { return nil }

        // Page size at offset 16 (2 bytes, big-endian)
        let rawPageSize = Int(buffer[buffer.startIndex + start + 16]) << 8 | Int(buffer[buffer.startIndex + start + 17])
        let pageSize = rawPageSize == 1 ? 65536 : rawPageSize
        guard [512, 1024, 2048, 4096, 8192, 16384, 32768, 65536].contains(pageSize) else { return nil }

        // SQLite's in-header size is current only when the file change counter
        // matches the version-valid-for number. A carved fragment has no
        // independent file length with which to reconstruct a stale count.
        let first = buffer.startIndex + start
        guard buffer[(first + 24)..<(first + 28)].elementsEqual(buffer[(first + 92)..<(first + 96)])
        else { return nil }

        // In-header database size in pages at offset 28 (4 bytes, big-endian)
        let pageCount = Int(buffer[buffer.startIndex + start + 28]) << 24 |
                        Int(buffer[buffer.startIndex + start + 29]) << 16 |
                        Int(buffer[buffer.startIndex + start + 30]) << 8 |
                        Int(buffer[buffer.startIndex + start + 31])
        guard pageCount > 0 else { return nil }

        // The page count is 32 bits and page size is at most 2^16 bytes.
        return UInt64(pageCount) * UInt64(pageSize)
    }

    /// Carves an MP4 / MOV file: 4-byte box size + `ftyp` (offset 4..7). Walks top-level boxes.
    public static func carveMP4(in buffer: Data, start: Int, maxBytes: UInt64) -> Data? {
        carveMP4(in: buffer, start: start, maxBytes: maxBytes, poll: {})
    }

    private static func carveMP4(
        in buffer: Data, start: Int, maxBytes: UInt64, poll: () throws -> Void
    ) rethrows -> Data? {
        guard start >= 0, start <= buffer.count - 12 else { return nil }
        guard buffer[buffer.startIndex + start + 4] == 0x66 && // f
              buffer[buffer.startIndex + start + 5] == 0x74 && // t
              buffer[buffer.startIndex + start + 6] == 0x79 && // y
              buffer[buffer.startIndex + start + 7] == 0x70 else { return nil } // p

        let limit = start + Int(min(maxBytes, UInt64(buffer.count - start)))
        let canExtend = UInt64(buffer.count - start) < maxBytes
        var offset = start
        var totalLength = 0
        var hasMoov = false
        var hasMdat = false
        var hasMoof = false

        var lastPoll = start
        while offset + 8 <= limit {
            if offset - lastPoll >= parserInterval { try poll(); lastPoll = offset }
            let b0 = Int(buffer[buffer.startIndex + offset])
            let b1 = Int(buffer[buffer.startIndex + offset + 1])
            let b2 = Int(buffer[buffer.startIndex + offset + 2])
            let b3 = Int(buffer[buffer.startIndex + offset + 3])
            let rawBoxSize = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3

            guard rawBoxSize >= 8 || rawBoxSize == 1 else { break }

            let typeBytes = buffer.subdata(in: (buffer.startIndex + offset + 4)..<(buffer.startIndex + offset + 8))
            guard typeBytes.allSatisfy({ (32...126).contains($0) }) else { break }
            let boxType = String(decoding: typeBytes, as: UTF8.self)

            // A new top-level file type starts a different movie. Its size
            // and payload may be outside this window or this candidate's cap.
            if offset != start, boxType == "ftyp" { break }
            let mediaBox = boxType == "moov" || boxType == "mdat" || boxType == "moof"
            var boxSize = rawBoxSize
            if boxSize == 1 {
                if offset + 16 <= limit {
                    var largeSize: UInt64 = 0
                    for i in 0..<8 {
                        largeSize = (largeSize << 8) | UInt64(buffer[buffer.startIndex + offset + 8 + i])
                    }
                    guard largeSize >= 16, largeSize <= UInt64(Int.max) else { return nil }
                    boxSize = Int(largeSize)
                } else {
                    return nil
                }
            }

            // A declared media box beyond the candidate limit is not a complete file.
            guard UInt64(boxSize) <= maxBytes - UInt64(offset - start) else {
                if mediaBox { return nil }
                break
            }

            if boxSize > limit - offset {
                if canExtend {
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
            if mediaBox {
                if offset >= limit {
                    if canExtend && (!hasMoov || (!hasMdat && !hasMoof)) {
                        return nil
                    }
                    break
                }
                if offset + 8 > limit {
                    if canExtend && (!hasMoov || (!hasMdat && !hasMoof)) {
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
