import Darwin
import DiskDomain
import DriveHealth
import Foundation
import Testing

@Suite("StorageBenchmarkEngine Device Safety & Error Handling Challenge Tests")
struct StorageBenchmarkEngineDeviceSafetyChallengeTests {

    private func makeIsolatedTestDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("benchmark_safety_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Raw /dev/ Block Device Rejection

    @Test("benchmarkWrite explicitly rejects all raw /dev/ device paths without mutation")
    func testRawDevPathRejectionForWrite() async {
        let rawDevNodes = [
            "/dev/disk0",
            "/dev/rdisk0",
            "/dev/disk1",
            "/dev/rdisk1",
            "/dev/disk0s1",
            "/dev/disk0s2",
            "/dev/null",
            "/dev/zero",
            "/dev/random",
            "/dev/console",
            "/dev/"
        ]

        for path in rawDevNodes {
            let url = URL(fileURLWithPath: path)

            // 1. Verify benchmarkWrite throws invalidLocation
            await #expect(throws: StorageBenchmarkError.invalidLocation) {
                try await StorageBenchmarkEngine.benchmarkWrite(toDirectory: url, sampleBytes: 1024)
            }

            // 2. Verify run() with mountURL throws invalidLocation
            await #expect(throws: StorageBenchmarkError.invalidLocation) {
                try await StorageBenchmarkEngine.run(mountURL: url, sampleBytes: 1024)
            }
        }
    }

    // MARK: - 2. Non-existent Directories

    @Test("benchmarkWrite fails gracefully on non-existent directories")
    func testNonExistentDirectoryHandling() async {
        let missingURL = URL(fileURLWithPath: "/private/tmp/terndrive_missing_directory_\(UUID().uuidString)")

        await #expect(throws: StorageBenchmarkError.invalidLocation) {
            try await StorageBenchmarkEngine.benchmarkWrite(toDirectory: missingURL, sampleBytes: 1024)
        }

        await #expect(throws: StorageBenchmarkError.invalidLocation) {
            try await StorageBenchmarkEngine.run(mountURL: missingURL, sampleBytes: 1024)
        }
    }

    // MARK: - 3. Non-directory Target (File passed as directory)

    @Test("benchmarkWrite rejects regular file passed as mount directory")
    func testRegularFilePassedAsDirectory() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer { try? FileManager.default.removeItem(at: testDir) }

        let regularFile = testDir.appendingPathComponent("dummy_file.txt")
        try "test data".write(to: regularFile, atomically: true, encoding: .utf8)

        await #expect(throws: StorageBenchmarkError.invalidLocation) {
            try await StorageBenchmarkEngine.benchmarkWrite(toDirectory: regularFile, sampleBytes: 1024)
        }

        await #expect(throws: StorageBenchmarkError.invalidLocation) {
            try await StorageBenchmarkEngine.run(mountURL: regularFile, sampleBytes: 1024)
        }
    }

    // MARK: - 4. Non-writable Directory (Permissions Denied)

    @Test("benchmarkWrite fails gracefully without crash on non-writable (chmod 0500) directory")
    func testNonWritableDirectoryHandling() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer {
            // Restore write permissions for cleanup
            _ = Darwin.chmod(testDir.appendingPathComponent("locked_dir").path(percentEncoded: false), 0o700)
            try? FileManager.default.removeItem(at: testDir)
        }

        let lockedDir = testDir.appendingPathComponent("locked_dir")
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)

        let chmodRes = Darwin.chmod(lockedDir.path(percentEncoded: false), 0o500)
        #expect(chmodRes == 0)

        // Must throw fileOpenFailed with EACCES (errno 13)
        await #expect(throws: StorageBenchmarkError.fileOpenFailed(EACCES)) {
            try await StorageBenchmarkEngine.benchmarkWrite(toDirectory: lockedDir, sampleBytes: 1024)
        }

        await #expect(throws: StorageBenchmarkError.fileOpenFailed(EACCES)) {
            try await StorageBenchmarkEngine.run(mountURL: lockedDir, sampleBytes: 1024)
        }
    }

    // MARK: - 5. Non-existent & Unreadable Read Targets

    @Test("benchmarkRead fails gracefully on non-existent file")
    func testNonExistentReadTargetHandling() async {
        let missingFile = URL(fileURLWithPath: "/private/tmp/terndrive_missing_read_\(UUID().uuidString).dat")

        await #expect(throws: StorageBenchmarkError.fileOpenFailed(ENOENT)) {
            try await StorageBenchmarkEngine.benchmarkRead(fileURL: missingFile, sampleBytes: 1024)
        }
    }

    @Test("benchmarkRead fails gracefully on unreadable (chmod 0000) file")
    func testUnreadableReadTargetHandling() async throws {
        let testDir = try makeIsolatedTestDirectory()
        defer {
            _ = Darwin.chmod(testDir.appendingPathComponent("unreadable.dat").path(percentEncoded: false), 0o600)
            try? FileManager.default.removeItem(at: testDir)
        }

        let unreadableFile = testDir.appendingPathComponent("unreadable.dat")
        try "unreadable sample".write(to: unreadableFile, atomically: true, encoding: .utf8)

        let chmodRes = Darwin.chmod(unreadableFile.path(percentEncoded: false), 0o000)
        #expect(chmodRes == 0)

        await #expect(throws: StorageBenchmarkError.fileOpenFailed(EACCES)) {
            try await StorageBenchmarkEngine.benchmarkRead(fileURL: unreadableFile, sampleBytes: 1024)
        }
    }
}
