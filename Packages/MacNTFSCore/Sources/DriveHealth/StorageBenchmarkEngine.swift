import Darwin
import DiskDomain
import Foundation

/// Result of a completed direct unbuffered storage benchmark.
public struct StorageBenchmarkResult: Sendable, Equatable, Codable {
    public let sequentialReadMBs: Double
    public let sequentialWriteMBs: Double?
    public let bytesSampled: UInt64
    public let elapsedSeconds: Double
    public let timestamp: Date

    public init(
        sequentialReadMBs: Double,
        sequentialWriteMBs: Double? = nil,
        bytesSampled: UInt64,
        elapsedSeconds: Double,
        timestamp: Date = Date()
    ) {
        self.sequentialReadMBs = sequentialReadMBs
        self.sequentialWriteMBs = sequentialWriteMBs
        self.bytesSampled = bytesSampled
        self.elapsedSeconds = elapsedSeconds
        self.timestamp = timestamp
    }
}

/// Operational phase of a storage benchmark execution.
public enum BenchmarkPhase: String, Sendable, Codable, CaseIterable {
    case preparing
    case reading
    case writing
    case completed
}

/// Real-time progress observation emitted during benchmark sampling.
public struct StorageBenchmarkProgress: Sendable, Equatable {
    public let phase: BenchmarkPhase
    public let currentSpeedMBs: Double
    public let fraction: Double
    public let bytesProcessed: UInt64
    public let totalBytes: UInt64

    public init(
        phase: BenchmarkPhase,
        currentSpeedMBs: Double,
        fraction: Double,
        bytesProcessed: UInt64,
        totalBytes: UInt64
    ) {
        self.phase = phase
        self.currentSpeedMBs = currentSpeedMBs
        self.fraction = fraction
        self.bytesProcessed = bytesProcessed
        self.totalBytes = totalBytes
    }
}

/// Specific, presentation-safe errors during storage benchmarking.
public enum StorageBenchmarkError: Error, Sendable, Equatable, LocalizedError {
    case invalidLocation
    case fileOpenFailed(Int32)
    case memoryAllocationFailed(Int32)
    case readFailed(Int32)
    case writeFailed(Int32)
    case cancelled
    case targetTooSmall

    public var errorDescription: String? {
        switch self {
        case .invalidLocation:
            return "No valid mount directory or readable file was provided for storage benchmarking."
        case .fileOpenFailed(let code):
            return "Failed to open benchmark target (POSIX error \(code))."
        case .memoryAllocationFailed(let code):
            return "Failed to allocate page-aligned benchmark memory buffer (error \(code))."
        case .readFailed(let code):
            return "Read benchmark failed (POSIX error \(code))."
        case .writeFailed(let code):
            return "Write benchmark failed (POSIX error \(code))."
        case .cancelled:
            return "Storage benchmark was cancelled."
        case .targetTooSmall:
            return "Benchmark target does not contain sufficient data to sample."
        }
    }
}

/// Direct I/O Pure Swift storage benchmark engine.
///
/// Bypasses the macOS Unified Buffer Cache (UBC) using POSIX `fcntl(fd, F_NOCACHE, 1)`
/// and page-aligned 1 MiB chunk buffers allocated via `posix_memalign`.
///
/// Safety Invariants:
/// - Strictly zero writes to raw block devices or partition tables.
/// - Writes exclusively use temporary files (`.terndrive-benchmark-<UUID>.tmp`) on mounted directories
///   with immediate `defer { close(fd); unlink(tempPath) }` cleanup.
/// - Sequential reads use non-destructive `pread` with zero mutation risk.
public enum StorageBenchmarkEngine: Sendable {
    /// Default buffer chunk size: 1 MiB (1,048,576 bytes).
    public static let standardChunkSize: Int = 1_048_576

    /// Page alignment boundary for direct I/O: 4,096 bytes.
    public static let memoryPageAlignment: Int = 4096

    /// Default sample size: 64 MiB (67,108,864 bytes).
    public static let defaultSampleBytes: UInt64 = 67_108_864

    /// Allocates a page-aligned memory buffer suitable for direct unbuffered I/O.
    public static func allocateAlignedBuffer(
        size: Int = standardChunkSize,
        alignment: Int = memoryPageAlignment
    ) throws -> UnsafeMutableRawPointer {
        var ptr: UnsafeMutableRawPointer?
        let err = posix_memalign(&ptr, alignment, size)
        guard err == 0, let allocated = ptr else {
            throw StorageBenchmarkError.memoryAllocationFailed(err)
        }
        return allocated
    }

    /// Safely deallocates a memory buffer previously allocated by `allocateAlignedBuffer`.
    public static func deallocateAlignedBuffer(_ ptr: UnsafeMutableRawPointer) {
        free(ptr)
    }

    /// Enables direct unbuffered I/O on an open file descriptor by disabling the Darwin UBC cache.
    @discardableResult
    public static func enableDirectIO(fd: Int32) -> Bool {
        Darwin.fcntl(fd, F_NOCACHE, 1) == 0
    }

    /// Measures non-destructive sequential read throughput from a file or device descriptor.
    ///
    /// - Parameters:
    ///   - fileURL: Target file or block device URL to sample.
    ///   - sampleBytes: Number of bytes to read sequentially.
    ///   - progress: Callback streaming real-time throughput metrics.
    /// - Returns: Tuple of measured speed in MB/s, elapsed seconds, and actual bytes read.
    public static func benchmarkRead(
        fileURL: URL,
        sampleBytes: UInt64 = defaultSampleBytes,
        progress: @Sendable (StorageBenchmarkProgress) -> Void = { _ in }
    ) async throws -> (speedMBs: Double, elapsedSeconds: Double, bytesRead: UInt64) {
        let path = fileURL.path(percentEncoded: false)
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            throw StorageBenchmarkError.fileOpenFailed(errno)
        }
        defer { Darwin.close(fd) }

        _ = enableDirectIO(fd: fd)

        let bufferSize = min(standardChunkSize, Int(min(sampleBytes, UInt64(standardChunkSize))))
        let buffer = try allocateAlignedBuffer(size: bufferSize, alignment: memoryPageAlignment)
        defer { deallocateAlignedBuffer(buffer) }

        progress(StorageBenchmarkProgress(
            phase: .reading,
            currentSpeedMBs: 0.0,
            fraction: 0.0,
            bytesProcessed: 0,
            totalBytes: sampleBytes
        ))

        let clock = ContinuousClock()
        let start = clock.now
        var totalBytesRead: UInt64 = 0

        while totalBytesRead < sampleBytes {
            try Task.checkCancellation()

            let toRead = Int(min(UInt64(bufferSize), sampleBytes - totalBytesRead))
            let count = Darwin.pread(fd, buffer, toRead, off_t(totalBytesRead))

            if count < 0 {
                throw StorageBenchmarkError.readFailed(errno)
            }
            if count == 0 {
                // End of file encountered before reaching sampleBytes
                break
            }

            totalBytesRead += UInt64(count)

            let elapsed = clock.now - start
            let elapsedSec = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let currentSpeed = elapsedSec > 0 ? (Double(totalBytesRead) / 1_048_576.0) / max(elapsedSec, 1e-6) : 0.0
            let fraction = Double(totalBytesRead) / Double(sampleBytes)

            progress(StorageBenchmarkProgress(
                phase: .reading,
                currentSpeedMBs: currentSpeed,
                fraction: min(1.0, fraction),
                bytesProcessed: totalBytesRead,
                totalBytes: sampleBytes
            ))
        }

        guard totalBytesRead > 0 else {
            throw StorageBenchmarkError.targetTooSmall
        }

        let totalDuration = clock.now - start
        let totalElapsedSec = Double(totalDuration.components.seconds) + Double(totalDuration.components.attoseconds) / 1e18
        let finalSpeedMBs = totalElapsedSec > 0 ? (Double(totalBytesRead) / 1_048_576.0) / max(totalElapsedSec, 1e-6) : 0.0

        return (speedMBs: finalSpeedMBs, elapsedSeconds: totalElapsedSec, bytesRead: totalBytesRead)
    }

    /// Measures non-destructive sequential write throughput on a mounted directory.
    ///
    /// Creates a dedicated `.terndrive-benchmark-<UUID>.tmp` file, streams aligned 1 MiB chunk writes,
    /// flushes to disk via `fsync`, measures elapsed time, and guarantees immediate deletion in `defer`.
    ///
    /// - Parameters:
    ///   - mountURL: Directory URL of a mounted volume to benchmark.
    ///   - sampleBytes: Number of bytes to write.
    ///   - progress: Callback streaming real-time throughput metrics.
    /// - Returns: Tuple of measured speed in MB/s, elapsed seconds, and bytes written.
    public static func benchmarkWrite(
        toDirectory mountURL: URL,
        sampleBytes: UInt64 = defaultSampleBytes,
        progress: @Sendable (StorageBenchmarkProgress) -> Void = { _ in }
    ) async throws -> (speedMBs: Double, elapsedSeconds: Double, bytesWritten: UInt64) {
        let directoryPath = mountURL.path(percentEncoded: false)

        // Strict physical device protection: Refuse raw block devices or device nodes
        guard !directoryPath.hasPrefix("/dev/") else {
            throw StorageBenchmarkError.invalidLocation
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directoryPath, isDirectory: &isDir), isDir.boolValue else {
            throw StorageBenchmarkError.invalidLocation
        }

        let tempName = ".terndrive-benchmark-\(UUID().uuidString).tmp"
        let tempFileURL = mountURL.appendingPathComponent(tempName)
        let tempPath = tempFileURL.path(percentEncoded: false)

        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw StorageBenchmarkError.fileOpenFailed(errno)
        }

        // Guaranteed cleanup of temporary file and descriptor
        var openFD: Int32? = fd
        defer {
            if let f = openFD {
                Darwin.close(f)
            }
            Darwin.unlink(tempPath)
        }

        _ = enableDirectIO(fd: fd)

        let bufferSize = min(standardChunkSize, Int(min(sampleBytes, UInt64(standardChunkSize))))
        let buffer = try allocateAlignedBuffer(size: bufferSize, alignment: memoryPageAlignment)
        defer { deallocateAlignedBuffer(buffer) }

        // Fill buffer with a non-zero test pattern to prevent inline filesystem compression
        memset(buffer, 0x5A, bufferSize)

        progress(StorageBenchmarkProgress(
            phase: .writing,
            currentSpeedMBs: 0.0,
            fraction: 0.0,
            bytesProcessed: 0,
            totalBytes: sampleBytes
        ))

        let clock = ContinuousClock()
        let start = clock.now
        var totalBytesWritten: UInt64 = 0

        while totalBytesWritten < sampleBytes {
            try Task.checkCancellation()

            let toWrite = Int(min(UInt64(bufferSize), sampleBytes - totalBytesWritten))
            let count = Darwin.pwrite(fd, buffer, toWrite, off_t(totalBytesWritten))

            if count < 0 {
                throw StorageBenchmarkError.writeFailed(errno)
            }
            if count == 0 {
                throw StorageBenchmarkError.writeFailed(ENOSPC)
            }

            totalBytesWritten += UInt64(count)

            let elapsed = clock.now - start
            let elapsedSec = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let currentSpeed = elapsedSec > 0 ? (Double(totalBytesWritten) / 1_048_576.0) / max(elapsedSec, 1e-6) : 0.0
            let fraction = Double(totalBytesWritten) / Double(sampleBytes)

            progress(StorageBenchmarkProgress(
                phase: .writing,
                currentSpeedMBs: currentSpeed,
                fraction: min(1.0, fraction),
                bytesProcessed: totalBytesWritten,
                totalBytes: sampleBytes
            ))
        }

        // Force physical storage flush before stopping the timer
        guard Darwin.fsync(fd) == 0 else {
            throw StorageBenchmarkError.writeFailed(errno)
        }

        let totalDuration = clock.now - start
        let totalElapsedSec = Double(totalDuration.components.seconds) + Double(totalDuration.components.attoseconds) / 1e18
        let finalSpeedMBs = totalElapsedSec > 0 ? (Double(totalBytesWritten) / 1_048_576.0) / max(totalElapsedSec, 1e-6) : 0.0

        Darwin.close(fd)
        openFD = nil

        return (speedMBs: finalSpeedMBs, elapsedSeconds: totalElapsedSec, bytesWritten: totalBytesWritten)
    }

    /// Combined sequential benchmark orchestrator.
    ///
    /// - If `mountURL` is provided:
    ///   Performs a non-destructive write benchmark creating a `.terndrive-benchmark-<UUID>.tmp` file,
    ///   flushes with `fsync`, benchmarks read performance from that file using Direct I/O, and
    ///   immediately unlinks the temporary file in `defer`.
    /// - If only `fileURL` is provided:
    ///   Performs a strictly non-destructive sequential read benchmark.
    ///
    /// - Parameters:
    ///   - mountURL: Directory URL of a mounted volume to benchmark write and read.
    ///   - fileURL: Optional file URL for read-only benchmarking.
    ///   - sampleBytes: Number of bytes to sample (default: 64 MiB).
    ///   - progress: Callback streaming real-time throughput metrics.
    /// - Returns: Complete `StorageBenchmarkResult` with verified Direct I/O metrics.
    public static func run(
        mountURL: URL? = nil,
        fileURL: URL? = nil,
        sampleBytes: UInt64 = defaultSampleBytes,
        progress: @Sendable (StorageBenchmarkProgress) -> Void = { _ in }
    ) async throws -> StorageBenchmarkResult {
        guard mountURL != nil || fileURL != nil else {
            throw StorageBenchmarkError.invalidLocation
        }

        let clock = ContinuousClock()
        let start = clock.now

        progress(StorageBenchmarkProgress(
            phase: .preparing,
            currentSpeedMBs: 0.0,
            fraction: 0.0,
            bytesProcessed: 0,
            totalBytes: sampleBytes
        ))

        // Case 1: mountURL is available -> Run Write + Read on the mounted filesystem
        if let mountURL {
            let directoryPath = mountURL.path(percentEncoded: false)
            guard !directoryPath.hasPrefix("/dev/") else {
                throw StorageBenchmarkError.invalidLocation
            }

            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directoryPath, isDirectory: &isDir), isDir.boolValue else {
                throw StorageBenchmarkError.invalidLocation
            }

            let tempName = ".terndrive-benchmark-\(UUID().uuidString).tmp"
            let tempFileURL = mountURL.appendingPathComponent(tempName)
            let tempPath = tempFileURL.path(percentEncoded: false)

            let writeFD = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard writeFD >= 0 else {
                throw StorageBenchmarkError.fileOpenFailed(errno)
            }

            var openWriteFD: Int32? = writeFD
            var openReadFD: Int32?
            defer {
                if let fd = openWriteFD { Darwin.close(fd) }
                if let fd = openReadFD { Darwin.close(fd) }
                Darwin.unlink(tempPath)
            }

            _ = enableDirectIO(fd: writeFD)

            let bufferSize = min(standardChunkSize, Int(min(sampleBytes, UInt64(standardChunkSize))))
            let buffer = try allocateAlignedBuffer(size: bufferSize, alignment: memoryPageAlignment)
            defer { deallocateAlignedBuffer(buffer) }

            memset(buffer, 0x5A, bufferSize)

            // 1. Write Phase
            let writeStart = clock.now
            var totalWritten: UInt64 = 0

            while totalWritten < sampleBytes {
                try Task.checkCancellation()

                let toWrite = Int(min(UInt64(bufferSize), sampleBytes - totalWritten))
                let count = Darwin.pwrite(writeFD, buffer, toWrite, off_t(totalWritten))

                if count < 0 {
                    throw StorageBenchmarkError.writeFailed(errno)
                }
                if count == 0 {
                    throw StorageBenchmarkError.writeFailed(ENOSPC)
                }

                totalWritten += UInt64(count)

                let elapsed = clock.now - writeStart
                let elapsedSec = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                let speed = elapsedSec > 0 ? (Double(totalWritten) / 1_048_576.0) / max(elapsedSec, 1e-6) : 0.0
                let fraction = (Double(totalWritten) / Double(sampleBytes)) * 0.5

                progress(StorageBenchmarkProgress(
                    phase: .writing,
                    currentSpeedMBs: speed,
                    fraction: min(0.5, fraction),
                    bytesProcessed: totalWritten,
                    totalBytes: sampleBytes * 2
                ))
            }

            guard Darwin.fsync(writeFD) == 0 else {
                throw StorageBenchmarkError.writeFailed(errno)
            }

            let writeDuration = clock.now - writeStart
            let writeElapsedSec = Double(writeDuration.components.seconds) + Double(writeDuration.components.attoseconds) / 1e18
            let writeSpeedMBs = writeElapsedSec > 0 ? (Double(totalWritten) / 1_048_576.0) / max(writeElapsedSec, 1e-6) : 0.0

            Darwin.close(writeFD)
            openWriteFD = nil

            // 2. Read Phase (From the temporary benchmark file or fileURL if provided)
            let readTargetURL = fileURL ?? tempFileURL
            let readPath = readTargetURL.path(percentEncoded: false)

            let readFD = Darwin.open(readPath, O_RDONLY | O_CLOEXEC)
            guard readFD >= 0 else {
                throw StorageBenchmarkError.fileOpenFailed(errno)
            }
            openReadFD = readFD

            _ = enableDirectIO(fd: readFD)

            let readStart = clock.now
            var totalRead: UInt64 = 0

            while totalRead < sampleBytes {
                try Task.checkCancellation()

                let toRead = Int(min(UInt64(bufferSize), sampleBytes - totalRead))
                let count = Darwin.pread(readFD, buffer, toRead, off_t(totalRead))

                if count < 0 {
                    throw StorageBenchmarkError.readFailed(errno)
                }
                if count == 0 {
                    break
                }

                totalRead += UInt64(count)

                let elapsed = clock.now - readStart
                let elapsedSec = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                let speed = elapsedSec > 0 ? (Double(totalRead) / 1_048_576.0) / max(elapsedSec, 1e-6) : 0.0
                let fraction = 0.5 + (Double(totalRead) / Double(sampleBytes)) * 0.5

                progress(StorageBenchmarkProgress(
                    phase: .reading,
                    currentSpeedMBs: speed,
                    fraction: min(1.0, fraction),
                    bytesProcessed: totalWritten + totalRead,
                    totalBytes: sampleBytes * 2
                ))
            }

            Darwin.close(readFD)
            openReadFD = nil

            guard totalRead > 0 else {
                throw StorageBenchmarkError.targetTooSmall
            }

            let readDuration = clock.now - readStart
            let readElapsedSec = Double(readDuration.components.seconds) + Double(readDuration.components.attoseconds) / 1e18
            let readSpeedMBs = readElapsedSec > 0 ? (Double(totalRead) / 1_048_576.0) / max(readElapsedSec, 1e-6) : 0.0

            let totalDuration = clock.now - start
            let totalElapsedSec = Double(totalDuration.components.seconds) + Double(totalDuration.components.attoseconds) / 1e18

            progress(StorageBenchmarkProgress(
                phase: .completed,
                currentSpeedMBs: readSpeedMBs,
                fraction: 1.0,
                bytesProcessed: totalWritten + totalRead,
                totalBytes: sampleBytes * 2
            ))

            return StorageBenchmarkResult(
                sequentialReadMBs: readSpeedMBs,
                sequentialWriteMBs: writeSpeedMBs,
                bytesSampled: totalWritten + totalRead,
                elapsedSeconds: totalElapsedSec,
                timestamp: Date()
            )
        }

        // Case 2: Only fileURL is provided -> Strictly Read Benchmark
        if let fileURL {
            let readResult = try await benchmarkRead(
                fileURL: fileURL,
                sampleBytes: sampleBytes,
                progress: progress
            )

            progress(StorageBenchmarkProgress(
                phase: .completed,
                currentSpeedMBs: readResult.speedMBs,
                fraction: 1.0,
                bytesProcessed: readResult.bytesRead,
                totalBytes: sampleBytes
            ))

            return StorageBenchmarkResult(
                sequentialReadMBs: readResult.speedMBs,
                sequentialWriteMBs: nil,
                bytesSampled: readResult.bytesRead,
                elapsedSeconds: readResult.elapsedSeconds,
                timestamp: Date()
            )
        }

        throw StorageBenchmarkError.invalidLocation
    }
}
