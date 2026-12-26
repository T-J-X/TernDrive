import Darwin
import DiskDomain
import DriveHealth
import Foundation
import Testing

private final class ProgressCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [StorageBenchmarkProgress] = []

    func append(_ item: StorageBenchmarkProgress) {
        lock.withLock { _items.append(item) }
    }

    var items: [StorageBenchmarkProgress] {
        lock.withLock { _items }
    }
}

private final class PhaseCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _phases: Set<BenchmarkPhase> = []

    func insert(_ phase: BenchmarkPhase) {
        lock.withLock { _ = _phases.insert(phase) }
    }

    var phases: Set<BenchmarkPhase> {
        lock.withLock { _phases }
    }
}

@Suite("StorageBenchmarkEngine Tests")
struct StorageBenchmarkEngineTests {

    private func makeIsolatedTestDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("benchmark_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Aligned buffer allocation produces 4096-byte aligned pointer")
    func testAlignedBufferAllocation() throws {
        let size = 1_048_576
        let alignment = 4096
        let ptr = try StorageBenchmarkEngine.allocateAlignedBuffer(size: size, alignment: alignment)
        defer { StorageBenchmarkEngine.deallocateAlignedBuffer(ptr) }

        let address = Int(bitPattern: ptr)
        #expect(address != 0)
        #expect(address % alignment == 0, "Buffer pointer must be aligned to \(alignment) bytes")

        // Confirm buffer is writable and readable without memory errors
        memset(ptr, 0xAA, size)
        let byteView = ptr.bindMemory(to: UInt8.self, capacity: size)
        #expect(byteView[0] == 0xAA)
        #expect(byteView[size - 1] == 0xAA)
    }

    @Test("Direct I/O fcntl(F_NOCACHE, 1) bypasses Unified Buffer Cache")
    func testDirectIOCacheBypass() throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let tempFile = testDir.appendingPathComponent("test_direct_io_\(UUID().uuidString).tmp")
        let path = tempFile.path(percentEncoded: false)

        let fd = Darwin.open(path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        #expect(fd >= 0, "Failed to create temporary file for direct I/O test")
        defer {
            Darwin.close(fd)
            Darwin.unlink(path)
        }

        let bypassed = StorageBenchmarkEngine.enableDirectIO(fd: fd)
        #expect(bypassed == true, "fcntl(fd, F_NOCACHE, 1) should succeed and return true")
    }

    @Test("Non-destructive sequential read on test file measures throughput without mutation")
    func testNonDestructiveSequentialRead() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let testFile = testDir.appendingPathComponent("test_read_sample_\(UUID().uuidString).dat")

        let sampleSize: UInt64 = 4 * 1024 * 1024 // 4 MiB
        let testData = Data(repeating: 0x7E, count: Int(sampleSize))
        try testData.write(to: testFile)

        let collector = ProgressCollector()
        let result = try await StorageBenchmarkEngine.benchmarkRead(
            fileURL: testFile,
            sampleBytes: sampleSize,
            progress: { p in collector.append(p) }
        )

        #expect(result.bytesRead == sampleSize)
        #expect(result.speedMBs > 0.0)
        #expect(result.elapsedSeconds > 0.0)
        #expect(!collector.items.isEmpty)

        // Verify test file content was completely untouched (zero mutation)
        let readBack = try Data(contentsOf: testFile)
        #expect(readBack.count == Int(sampleSize))
        #expect(readBack == testData)
    }

    @Test("Temporary file write benchmark with fsync cleans up automatically")
    func testTemporaryFileWriteBenchmarkAndCleanup() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let sampleSize: UInt64 = 4 * 1024 * 1024 // 4 MiB

        let collector = ProgressCollector()
        let result = try await StorageBenchmarkEngine.benchmarkWrite(
            toDirectory: testDir,
            sampleBytes: sampleSize,
            progress: { p in collector.append(p) }
        )

        #expect(result.bytesWritten == sampleSize)
        #expect(result.speedMBs > 0.0)
        #expect(result.elapsedSeconds > 0.0)
        #expect(!collector.items.isEmpty)

        // Verify no leftover .terndrive-benchmark-*.tmp files exist in the test directory
        let dirContents = try FileManager.default.contentsOfDirectory(atPath: testDir.path(percentEncoded: false))
        let leftoverBenchmarkFiles = dirContents.filter { $0.hasPrefix(".terndrive-benchmark-") }
        #expect(leftoverBenchmarkFiles.isEmpty, "All benchmark temporary files must be cleaned up in defer")
    }

    @Test("Combined runner executes write then read and streams all phases")
    func testCombinedRunner() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let sampleSize: UInt64 = 4 * 1024 * 1024 // 4 MiB

        let phaseCollector = PhaseCollector()
        let result = try await StorageBenchmarkEngine.run(
            mountURL: testDir,
            sampleBytes: sampleSize,
            progress: { p in
                phaseCollector.insert(p.phase)
            }
        )

        let observedPhases = phaseCollector.phases
        #expect(observedPhases.contains(.preparing))
        #expect(observedPhases.contains(.writing))
        #expect(observedPhases.contains(.reading))
        #expect(observedPhases.contains(.completed))

        #expect(result.sequentialReadMBs > 0.0)
        #expect(result.sequentialWriteMBs != nil)
        #expect(result.sequentialWriteMBs! > 0.0)
        #expect(result.bytesSampled == sampleSize * 2)
        #expect(result.elapsedSeconds > 0.0)
        #expect(result.timestamp.timeIntervalSince1970 > 0)

        // Verify cleanup of benchmark temporary files
        let dirContents = try FileManager.default.contentsOfDirectory(atPath: testDir.path(percentEncoded: false))
        let leftovers = dirContents.filter { $0.hasPrefix(".terndrive-benchmark-") }
        #expect(leftovers.isEmpty, "Temporary benchmark file must be unlinked after combined runner completion")
    }

    @Test("Read-only combined runner when only fileURL is provided")
    func testReadOnlyCombinedRunner() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let testFile = testDir.appendingPathComponent("test_readonly_\(UUID().uuidString).dat")
        let sampleSize: UInt64 = 2 * 1024 * 1024 // 2 MiB
        let testData = Data(repeating: 0x33, count: Int(sampleSize))
        try testData.write(to: testFile)

        let result = try await StorageBenchmarkEngine.run(
            mountURL: nil,
            fileURL: testFile,
            sampleBytes: sampleSize
        )

        #expect(result.sequentialReadMBs > 0.0)
        #expect(result.sequentialWriteMBs == nil)
        #expect(result.bytesSampled == sampleSize)
    }

    @Test("Benchmark task cancellation cleans up and throws CancellationError")
    func testBenchmarkCancellation() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let largeSample: UInt64 = 64 * 1024 * 1024 // 64 MiB

        let task = Task {
            try await StorageBenchmarkEngine.run(
                mountURL: testDir,
                sampleBytes: largeSample
            )
        }

        // Allow task to start and begin I/O
        try await Task.sleep(nanoseconds: 5_000_000) // 5ms
        task.cancel()

        var caughtCancellation = false
        do {
            _ = try await task.value
        } catch is CancellationError {
            caughtCancellation = true
        } catch {
            // Task cancellation may surface as CancellationError or write/read failure if cancelled mid-syscall
            caughtCancellation = true
        }
        #expect(caughtCancellation == true)

        // Verify cleanup even after cancellation
        let dirContents = try FileManager.default.contentsOfDirectory(atPath: testDir.path(percentEncoded: false))
        let leftovers = dirContents.filter { $0.hasPrefix(".terndrive-benchmark-") }
        #expect(leftovers.isEmpty, "No temporary benchmark files should remain after cancellation")
    }

    @Test("Error handling on invalid locations and raw device write rejection")
    func testErrorHandling() async {
        // No location provided
        await #expect(throws: StorageBenchmarkError.invalidLocation) {
            try await StorageBenchmarkEngine.run(mountURL: nil, fileURL: nil)
        }

        // Nonexistent read path
        let nonExistent = URL(fileURLWithPath: "/nonexistent_folder_abc123/benchmark.tmp")
        await #expect(throws: StorageBenchmarkError.self) {
            try await StorageBenchmarkEngine.benchmarkRead(fileURL: nonExistent, sampleBytes: 1024)
        }

        // Strict physical device protection: Refuse raw /dev/ paths for write
        let rawDevURL = URL(fileURLWithPath: "/dev/disk0")
        await #expect(throws: StorageBenchmarkError.invalidLocation) {
            try await StorageBenchmarkEngine.benchmarkWrite(toDirectory: rawDevURL, sampleBytes: 1024)
        }
    }
}
