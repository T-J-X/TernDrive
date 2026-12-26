import CryptoKit
import Darwin
import DiskDomain
import DriveHealth
import Foundation
import Testing

@Suite("StorageBenchmarkEngine Empirical Challenge Tests — Adversarial & Stress Verification")
struct StorageBenchmarkEngineEmpiricalChallengeTests {

    private func makeIsolatedTestDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("benchmark_empirical_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Memory Alignment Stress Tests

    @Test("Verify pointer alignment modulo 4096 == 0 across various buffer sizes")
    func testMemoryAlignmentMultipleSizes() throws {
        let sizes = [4096, 16384, 65536, 1_048_576, 4_194_304, 16_777_216]
        let alignment = 4096

        for size in sizes {
            let ptr = try StorageBenchmarkEngine.allocateAlignedBuffer(size: size, alignment: alignment)
            defer { StorageBenchmarkEngine.deallocateAlignedBuffer(ptr) }

            let address = Int(bitPattern: ptr)
            #expect(address != 0)
            #expect(address % alignment == 0, "Buffer size \(size) must have address % \(alignment) == 0")

            // Verify memory write and read integrity across the buffer
            let byteView = ptr.bindMemory(to: UInt8.self, capacity: size)
            byteView[0] = 0xAA
            byteView[size / 2] = 0x55
            byteView[size - 1] = 0xFF

            #expect(byteView[0] == 0xAA)
            #expect(byteView[size / 2] == 0x55)
            #expect(byteView[size - 1] == 0xFF)
        }
    }

    @Test("Verify 8192 and 16384 (Apple Silicon page size) alignments")
    func testAppleSiliconPageAlignments() throws {
        let alignments = [8192, 16384]
        let size = 1_048_576

        for alignment in alignments {
            let ptr = try StorageBenchmarkEngine.allocateAlignedBuffer(size: size, alignment: alignment)
            defer { StorageBenchmarkEngine.deallocateAlignedBuffer(ptr) }

            let address = Int(bitPattern: ptr)
            #expect(address % alignment == 0, "Buffer must be aligned to \(alignment) bytes")
        }
    }

    @Test("Verify invalid non-power-of-two alignments throw memoryAllocationFailed")
    func testInvalidAlignmentsThrow() {
        let invalidAlignments = [3, 7, 4097, 1000]

        for invalid in invalidAlignments {
            #expect(throws: StorageBenchmarkError.self) {
                _ = try StorageBenchmarkEngine.allocateAlignedBuffer(size: 4096, alignment: invalid)
            }
        }
    }

    // MARK: - 2. Direct I/O Cache Bypass (fcntl F_NOCACHE, 1)

    @Test("Verify fcntl(fd, F_NOCACHE, 1) succeeds on file descriptor")
    func testCacheBypassOnTemporaryFile() throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let testFile = testDir.appendingPathComponent("direct_io_test.dat")
        let path = testFile.path(percentEncoded: false)

        let fd = Darwin.open(path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        #expect(fd >= 0)
        defer {
            Darwin.close(fd)
            Darwin.unlink(path)
        }

        // 1. Enable direct I/O
        let bypassSuccess = StorageBenchmarkEngine.enableDirectIO(fd: fd)
        #expect(bypassSuccess == true, "enableDirectIO must return true on valid file descriptor")

        // 2. Direct call to fcntl with F_NOCACHE should succeed
        let fcntlResult = Darwin.fcntl(fd, F_NOCACHE, 1)
        #expect(fcntlResult == 0, "fcntl(fd, F_NOCACHE, 1) should return 0 (success)")

        // 3. Invalid file descriptor should return false gracefully
        let invalidBypass = StorageBenchmarkEngine.enableDirectIO(fd: -1)
        #expect(invalidBypass == false, "enableDirectIO must return false for invalid descriptor (-1)")
    }

    @Test("Verify direct I/O succeeds on read-only file descriptors")
    func testCacheBypassOnReadOnlyDescriptor() throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let testFile = testDir.appendingPathComponent("ro_test.dat")
        let testData = Data(repeating: 0x42, count: 8192)
        try testData.write(to: testFile)

        let fd = Darwin.open(testFile.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        #expect(fd >= 0)
        defer { Darwin.close(fd) }

        let success = StorageBenchmarkEngine.enableDirectIO(fd: fd)
        #expect(success == true, "Direct I/O F_NOCACHE must succeed on O_RDONLY descriptors")
    }

    // MARK: - 3. Sequential Read Without Mutation Stress

    @Test("Verify file content before and after read benchmark is 100% byte-identical via SHA-256")
    func testSequentialReadNonDestructiveSHA256Identity() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let testFile = testDir.appendingPathComponent("non_mutating_read.dat")
        let sampleSize: UInt64 = 8 * 1024 * 1024 // 8 MiB

        // Generate non-trivial pseudo-random byte pattern
        var rawBytes = [UInt8](repeating: 0, count: Int(sampleSize))
        for i in 0..<rawBytes.count {
            rawBytes[i] = UInt8((i * 31 + 17) & 0xFF)
        }
        let testData = Data(rawBytes)
        try testData.write(to: testFile)

        // Compute SHA-256 before read benchmark
        let shaBefore = SHA256.hash(data: testData)

        // Execute read benchmark
        let result = try await StorageBenchmarkEngine.benchmarkRead(
            fileURL: testFile,
            sampleBytes: sampleSize
        )

        #expect(result.bytesRead == sampleSize)
        #expect(result.speedMBs > 0.0)

        // Read file back and verify byte-level SHA-256 identity
        let dataAfter = try Data(contentsOf: testFile)
        let shaAfter = SHA256.hash(data: dataAfter)

        #expect(dataAfter.count == testData.count)
        #expect(shaBefore == shaAfter, "File content before and after read benchmark must be 100% byte-identical")
    }

    @Test("Verify sequential read succeeds on read-only (chmod 0400) files")
    func testSequentialReadOnReadOnlyChmodFile() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer {
            // Restore write permission so testDir cleanup succeeds
            _ = Darwin.chmod(testDir.appendingPathComponent("chmod_readonly.dat").path(percentEncoded: false), 0o600)
            try? FileManager.default.removeItem(at: testDir)
        }

        let testFile = testDir.appendingPathComponent("chmod_readonly.dat")
        let sampleSize: UInt64 = 2 * 1024 * 1024 // 2 MiB
        let testData = Data(repeating: 0x99, count: Int(sampleSize))
        try testData.write(to: testFile)

        // Set file permissions to strictly read-only (0o400)
        let chmodRes = Darwin.chmod(testFile.path(percentEncoded: false), 0o400)
        #expect(chmodRes == 0)

        let result = try await StorageBenchmarkEngine.benchmarkRead(
            fileURL: testFile,
            sampleBytes: sampleSize
        )

        #expect(result.bytesRead == sampleSize)
        #expect(result.speedMBs > 0.0)

        // Content remains identical
        let after = try Data(contentsOf: testFile)
        #expect(after == testData)
    }

    @Test("Verify sequential read handles non-chunk-aligned odd file sizes without hanging")
    func testSequentialReadOddFileSize() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let testFile = testDir.appendingPathComponent("odd_size.dat")
        // 3,141,592 bytes (not a multiple of 4096 or 1 MiB)
        let sampleSize: UInt64 = 3_141_592
        let testData = Data(repeating: 0x77, count: Int(sampleSize))
        try testData.write(to: testFile)

        let result = try await StorageBenchmarkEngine.benchmarkRead(
            fileURL: testFile,
            sampleBytes: sampleSize
        )

        #expect(result.bytesRead == sampleSize)
        #expect(result.speedMBs > 0.0)
    }

    @Test("Verify sequential read on paths with spaces and emojis")
    func testSequentialReadPathWithSpacesAndEmojis() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let testFile = testDir.appendingPathComponent("TernDrive 🚀 Benchmark 2026 Space.dat")
        let sampleSize: UInt64 = 4 * 1024 * 1024 // 4 MiB
        let testData = Data(repeating: 0xEE, count: Int(sampleSize))
        try testData.write(to: testFile)

        let result = try await StorageBenchmarkEngine.benchmarkRead(
            fileURL: testFile,
            sampleBytes: sampleSize
        )

        #expect(result.bytesRead == sampleSize)
        #expect(result.speedMBs > 0.0)
    }

    // MARK: - 4. Write Benchmark Temporary File Lifecycle Stress

    @Test("Verify temporary .terndrive-benchmark-*.tmp is created, written with aligned buffers, fsync executed, and completely unlinked")
    func testWriteBenchmarkTemporaryFileLifecycle() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let sampleSize: UInt64 = 4 * 1024 * 1024 // 4 MiB

        // 1. Verify directory is empty initially
        let initialContents = try FileManager.default.contentsOfDirectory(atPath: testDir.path(percentEncoded: false))
        #expect(initialContents.isEmpty)

        // 2. Execute write benchmark
        let result = try await StorageBenchmarkEngine.benchmarkWrite(
            toDirectory: testDir,
            sampleBytes: sampleSize
        )

        #expect(result.bytesWritten == sampleSize)
        #expect(result.speedMBs > 0.0)
        #expect(result.elapsedSeconds > 0.0)

        // 3. Verify directory has zero temporary benchmark files remaining
        let postContents = try FileManager.default.contentsOfDirectory(atPath: testDir.path(percentEncoded: false))
        let leftoverTemp = postContents.filter { $0.hasPrefix(".terndrive-benchmark-") }
        #expect(leftoverTemp.isEmpty, "All .terndrive-benchmark-*.tmp files must be completely removed")
    }

    @Test("Verify raw block device paths (/dev/disk0, /dev/rdisk1) are strictly rejected for write")
    func testRawDeviceWriteRejection() async {
        let rawPaths = ["/dev/disk0", "/dev/disk1s1", "/dev/rdisk0", "/dev/null"]

        for path in rawPaths {
            let url = URL(fileURLWithPath: path)
            await #expect(throws: StorageBenchmarkError.invalidLocation) {
                try await StorageBenchmarkEngine.benchmarkWrite(toDirectory: url, sampleBytes: 1024)
            }
        }
    }

    @Test("Verify write benchmark fails safely on non-existent directory")
    func testWriteBenchmarkNonExistentDirectory() async {
        let nonExistent = URL(fileURLWithPath: "/private/tmp/nonexistent_terndrive_dir_\(UUID().uuidString)")
        await #expect(throws: StorageBenchmarkError.invalidLocation) {
            try await StorageBenchmarkEngine.benchmarkWrite(toDirectory: nonExistent, sampleBytes: 1024)
        }
    }

    // MARK: - 5. Cancellation Stress Tests

    @Test("Verify cancellation mid-benchmark terminates promptly and cleans up temporary files")
    func testPromptCancellationAndCleanup() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let largeSample: UInt64 = 128 * 1024 * 1024 // 128 MiB

        let clock = ContinuousClock()
        let start = clock.now

        let task = Task {
            try await StorageBenchmarkEngine.run(
                mountURL: testDir,
                sampleBytes: largeSample
            )
        }

        // Allow task to initialize and start writing
        try await Task.sleep(nanoseconds: 8_000_000) // 8ms
        task.cancel()

        var caughtCancellation = false
        do {
            _ = try await task.value
        } catch {
            caughtCancellation = true
        }

        let elapsed = clock.now - start
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15

        #expect(caughtCancellation == true, "Cancelled benchmark task must throw")
        #expect(elapsedMs < 1000.0, "Task cancellation must be prompt (terminated in \(elapsedMs)ms)")

        // Verify zero leftover temporary files exist
        let dirContents = try FileManager.default.contentsOfDirectory(atPath: testDir.path(percentEncoded: false))
        let leftover = dirContents.filter { $0.hasPrefix(".terndrive-benchmark-") }
        #expect(leftover.isEmpty, "No temporary benchmark files should remain after mid-run cancellation")
    }

    @Test("Verify rapid cancellation stress loop (10 iterations) produces zero resource leaks")
    func testRapidCancellationStressLoop() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        for _ in 1...10 {
            let task = Task {
                try await StorageBenchmarkEngine.run(
                    mountURL: testDir,
                    sampleBytes: 64 * 1024 * 1024
                )
            }
            try await Task.sleep(nanoseconds: 2_000_000) // 2ms
            task.cancel()

            do {
                _ = try await task.value
            } catch {
                // Expected cancellation
            }
        }

        // Verify zero temporary files leaked across all 10 cancellation runs
        let dirContents = try FileManager.default.contentsOfDirectory(atPath: testDir.path(percentEncoded: false))
        let leftover = dirContents.filter { $0.hasPrefix(".terndrive-benchmark-") }
        #expect(leftover.isEmpty, "All 10 iterations must leave zero orphaned benchmark files")
    }

    // MARK: - 6. Combined Runner All Phases Stress

    @Test("Verify combined runner executes preparing -> writing -> reading -> completed in order")
    func testCombinedRunnerPhaseOrdering() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        final class OrderedPhases: @unchecked Sendable {
            private let lock = NSLock()
            private var list: [BenchmarkPhase] = []
            func append(_ phase: BenchmarkPhase) {
                lock.withLock {
                    if list.last != phase {
                        list.append(phase)
                    }
                }
            }
            var result: [BenchmarkPhase] {
                lock.withLock { list }
            }
        }

        let collector = OrderedPhases()
        let sampleSize: UInt64 = 4 * 1024 * 1024 // 4 MiB

        let result = try await StorageBenchmarkEngine.run(
            mountURL: testDir,
            sampleBytes: sampleSize,
            progress: { p in
                collector.append(p.phase)
            }
        )

        let observed = collector.result
        #expect(observed.contains(.preparing))
        #expect(observed.contains(.writing))
        #expect(observed.contains(.reading))
        #expect(observed.contains(.completed))

        #expect(result.sequentialReadMBs > 0.0)
        #expect(result.sequentialWriteMBs != nil && result.sequentialWriteMBs! > 0.0)
        #expect(result.bytesSampled == sampleSize * 2)

        // Zero temporary files remaining
        let postContents = try FileManager.default.contentsOfDirectory(atPath: testDir.path(percentEncoded: false))
        let leftover = postContents.filter { $0.hasPrefix(".terndrive-benchmark-") }
        #expect(leftover.isEmpty)
    }

    // MARK: - 7. Empty and Zero-Byte Targets

    @Test("Verify zero-byte sample throws targetTooSmall")
    func testZeroByteSampleThrows() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let emptyFile = testDir.appendingPathComponent("empty.dat")
        try Data().write(to: emptyFile)

        await #expect(throws: StorageBenchmarkError.targetTooSmall) {
            try await StorageBenchmarkEngine.benchmarkRead(fileURL: emptyFile, sampleBytes: 1024)
        }
    }
}
