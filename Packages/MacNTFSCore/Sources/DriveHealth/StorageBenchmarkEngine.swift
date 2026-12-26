import Darwin
import DiskDomain
import Foundation

/// Ordinary-user file I/O only. The app reviews a helper-issued volume and
/// revalidates it on both sides of sampling. No pathname is reopened for readback.
public enum StorageBenchmarkEngine: Sendable {
    public static let standardChunkSize = BenchmarkSample.chunkSize
    public static let memoryPageAlignment = 4_096
    public static let defaultSampleBytes = StorageBenchmarkTarget.sampleBytes

    public static func allocateAlignedBuffer(
        size: Int = standardChunkSize, alignment: Int = memoryPageAlignment
    ) throws -> UnsafeMutableRawPointer {
        guard size > 0, alignment >= MemoryLayout<UnsafeRawPointer>.size, alignment.nonzeroBitCount == 1 else {
            throw StorageBenchmarkError.memoryAllocationFailed(EINVAL)
        }
        var pointer: UnsafeMutableRawPointer?
        let error = posix_memalign(&pointer, alignment, size)
        guard error == 0, let pointer else { throw StorageBenchmarkError.memoryAllocationFailed(error) }
        return pointer
    }

    public static func deallocateAlignedBuffer(_ pointer: UnsafeMutableRawPointer) { free(pointer) }

    @discardableResult
    public static func enableDirectIO(fd: Int32) -> Bool {
        Darwin.fcntl(fd, F_NOCACHE, 1) == 0
    }

    /// The sole app-facing write entry point. A path or a health report alone
    /// cannot select a directory. Refresh the same helper identity after opening
    /// the mount and again before accepting any measured result.
    @concurrent public static func run(
        reviewed target: StorageBenchmarkTarget,
        refresh: @Sendable () async throws -> CatalogSnapshot,
        progress: @Sendable (StorageBenchmarkProgress) -> Void = { _ in }
    ) async throws -> StorageBenchmarkResult {
        let sample = try BenchmarkSample(bytes: defaultSampleBytes, mode: .writeThenRead)
        try admitProcess()
        let volume = URL(fileURLWithPath: target.mount.mountPath, isDirectory: true)
        let directory = try openDirectory(BenchmarkSample.components(volume))
        defer { close(directory) }
        try target.validate(filesystem(directory), userID: getuid(), needsSpace: true)
        let result = try await target.withCurrentMount(userID: getuid(), refresh: refresh) {
            try scratch(in: directory, target: target, sample: sample, progress: progress)
        }
        try target.validate(filesystem(directory), userID: getuid(), needsSpace: false)
        try Task.checkCancellation()
        announceCompletion(result, progress: progress)
        return result
    }

    /// Read an explicitly supplied, regular local file. Never open a raw device,
    /// a FIFO or a symlink. A short source may be sampled up to its original EOF.
    @concurrent public static func benchmarkRead(
        fileURL: URL, sampleBytes: UInt64 = defaultSampleBytes,
        progress: @Sendable (StorageBenchmarkProgress) -> Void = { _ in }
    ) async throws -> (speedMBs: Double, elapsedSeconds: Double, bytesRead: UInt64) {
        _ = try BenchmarkSample(bytes: sampleBytes, mode: .read)
        try admitProcess()
        var parts = try BenchmarkSample.components(fileURL)
        let name = parts.removeLast()
        let parent = try openDirectory(parts, forRead: true)
        defer { close(parent) }
        var initial = stat()
        guard fstatat(parent, name, &initial, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw StorageBenchmarkError.fileOpenFailed(errno)
        }
        guard initial.st_mode & S_IFMT == S_IFREG, initial.st_nlink == 1 else {
            throw StorageBenchmarkError.invalidLocation
        }
        guard initial.st_size > 0 else { throw StorageBenchmarkError.targetTooSmall }
        let sample = try BenchmarkSample(bytes: min(sampleBytes, UInt64(initial.st_size)), mode: .read)
        try Task.checkCancellation()
        let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw StorageBenchmarkError.fileOpenFailed(errno) }
        defer { close(fd) }

        func validate() throws {
            var descriptor = stat(), entry = stat()
            guard fstat(fd, &descriptor) == 0, fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                  descriptor.st_mode & S_IFMT == S_IFREG, descriptor.st_nlink == 1,
                  descriptor.st_dev == initial.st_dev, descriptor.st_ino == initial.st_ino,
                  entry.st_dev == descriptor.st_dev, entry.st_ino == descriptor.st_ino,
                  descriptor.st_size == initial.st_size,
                  descriptor.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec,
                  descriptor.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec,
                  descriptor.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec,
                  descriptor.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec,
                  try filesystem(fd).local else { throw StorageBenchmarkError.targetChanged }
        }
        try validate()
        guard enableDirectIO(fd: fd) else { throw StorageBenchmarkError.cacheControlUnavailable }
        let buffer = try allocateAlignedBuffer(size: sample.bufferSize)
        defer { deallocateAlignedBuffer(buffer) }
        let measurement = try read(fd, buffer: buffer, sample: sample, progress: progress)
        try validate()
        try Task.checkCancellation()
        return (measurement.speed, measurement.elapsed, sample.bytes)
    }

    /// Package-internal support for the existing self-owned directory fixtures.
    /// The app cannot use these URL-only overloads for a selected drive.
    @concurrent package static func benchmarkWrite(
        toDirectory mountURL: URL, sampleBytes: UInt64 = defaultSampleBytes,
        progress: @Sendable (StorageBenchmarkProgress) -> Void = { _ in }
    ) async throws -> (speedMBs: Double, elapsedSeconds: Double, bytesWritten: UInt64) {
        let sample = try BenchmarkSample(bytes: sampleBytes, mode: .write)
        try admitProcess()
        let directory = try openDirectory(BenchmarkSample.components(mountURL))
        defer { close(directory) }
        let result = try scratch(in: directory, target: nil, sample: sample, progress: progress)
        guard let speed = result.sequentialWriteMBs else { throw StorageBenchmarkError.writeFailed(EIO) }
        return (speed, result.elapsedSeconds, sample.bytes)
    }

    @concurrent package static func run(
        mountURL: URL? = nil, fileURL: URL? = nil, sampleBytes: UInt64 = defaultSampleBytes,
        progress: @Sendable (StorageBenchmarkProgress) -> Void = { _ in }
    ) async throws -> StorageBenchmarkResult {
        let result: StorageBenchmarkResult
        switch (mountURL, fileURL) {
        case (let directoryURL?, nil):
            let sample = try BenchmarkSample(bytes: sampleBytes, mode: .writeThenRead)
            try admitProcess()
            let directory = try openDirectory(BenchmarkSample.components(directoryURL))
            defer { close(directory) }
            result = try scratch(in: directory, target: nil, sample: sample, progress: progress)
        case (nil, let file?):
            let read = try await benchmarkRead(fileURL: file, sampleBytes: sampleBytes, progress: progress)
            result = .init(sequentialReadMBs: read.speedMBs, bytesSampled: read.bytesRead, elapsedSeconds: read.elapsedSeconds)
        default:
            throw StorageBenchmarkError.invalidLocation
        }
        try Task.checkCancellation()
        announceCompletion(result, progress: progress)
        return result
    }

    private static func admitProcess() throws {
        try Task.checkCancellation()
        guard getuid() != 0, getuid() == geteuid() else { throw StorageBenchmarkError.invalidLocation }
    }

    private static func openDirectory(_ parts: [String], forRead: Bool = false) throws -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open("/", flags)
        guard fd >= 0 else { throw StorageBenchmarkError.fileOpenFailed(errno) }
        for part in parts {
            let next = openat(fd, part, flags)
            let error = errno
            close(fd)
            guard next >= 0 else {
                if forRead { throw StorageBenchmarkError.fileOpenFailed(error) }
                throw StorageBenchmarkError.invalidLocation
            }
            fd = next
        }
        return fd
    }

    private static func filesystem(_ fd: Int32) throws -> BenchmarkFilesystem {
        var fs = statfs()
        guard fstatfs(fd, &fs) == 0 else { throw StorageBenchmarkError.targetChanged }
        func string<T>(_ value: T) throws -> String {
            try withUnsafeBytes(of: value) { bytes in
                guard let end = bytes.firstIndex(of: 0),
                      let text = String(bytes: bytes.prefix(end), encoding: .utf8) else {
                    throw StorageBenchmarkError.targetChanged
                }
                return text
            }
        }
        return try BenchmarkFilesystem(owner: fs.f_owner, local: fs.f_flags & UInt32(MNT_LOCAL) != 0,
            readOnly: fs.f_flags & UInt32(MNT_RDONLY) != 0, path: string(fs.f_mntonname),
            source: string(fs.f_mntfromname), filesystemID: "\(fs.f_fsid.val.0):\(fs.f_fsid.val.1)",
            type: string(fs.f_fstypename), availableBlocks: fs.f_bavail, blockSize: UInt64(fs.f_bsize))
    }

    /// Drop the exclusive scratch name before writing a byte. On refusal never
    /// unlink by full path or make a second attempt against a replacement name.
    private static func anonymousFile(in directory: Int32) throws -> Int32 {
        let name = ".terndrive-benchmark-\(UUID().uuidString).tmp"
        let fd = openat(directory, name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw StorageBenchmarkError.fileOpenFailed(errno) }
        var parent = stat(), opened = stat(), entry = stat()
        guard fstat(directory, &parent) == 0, fstat(fd, &opened) == 0,
              fstatat(directory, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              BenchmarkScratchFile.mayUnlink(opened: opened, named: entry, directory: parent, owner: getuid()),
              unlinkat(directory, name, 0) == 0, fstat(fd, &opened) == 0, opened.st_nlink == 0 else {
            close(fd)
            throw StorageBenchmarkError.cleanupFailed
        }
        return fd
    }

    private static func scratch(
        in directory: Int32, target: StorageBenchmarkTarget?, sample: BenchmarkSample,
        progress: @Sendable (StorageBenchmarkProgress) -> Void
    ) throws -> StorageBenchmarkResult {
        let volume = try filesystem(directory)
        guard volume.local, !volume.readOnly else { throw StorageBenchmarkError.invalidLocation }
        try volume.requireSpace(sample.bytes)
        try target?.validate(volume, userID: getuid(), needsSpace: true)
        progress(.init(phase: .preparing, currentSpeedMBs: 0, fraction: 0, bytesProcessed: 0, totalBytes: sample.total))
        try Task.checkCancellation()
        let fd = try anonymousFile(in: directory)
        defer { close(fd) }
        guard enableDirectIO(fd: fd) else { throw StorageBenchmarkError.cacheControlUnavailable }
        let buffer = try allocateAlignedBuffer(size: sample.bufferSize)
        defer { deallocateAlignedBuffer(buffer) }
        memset(buffer, 0x5A, sample.bufferSize)
        try target?.validate(filesystem(fd), userID: getuid(), needsSpace: true)
        let written = try sample.transfer(phase: .writing, progress: progress, perform: { length, offset in
            let count = pwrite(fd, buffer, length, off_t(offset))
            guard count >= 0 else { throw StorageBenchmarkError.writeFailed(errno) }
            guard count > 0 else { throw StorageBenchmarkError.writeFailed(ENOSPC) }
            return count
        }, flush: {
            guard fsync(fd) == 0 else { throw StorageBenchmarkError.writeFailed(errno) }
        })
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_nlink == 0, info.st_size == sample.bytes else {
            throw StorageBenchmarkError.targetChanged
        }
        try target?.validate(filesystem(fd), userID: getuid(), needsSpace: false)
        if sample.mode == .write {
            return .init(sequentialReadMBs: 0, sequentialWriteMBs: written.speed, bytesSampled: sample.bytes,
                         elapsedSeconds: written.elapsed)
        }
        let measured = try read(fd, buffer: buffer, sample: sample, progress: progress)
        try target?.validate(filesystem(fd), userID: getuid(), needsSpace: false)
        try Task.checkCancellation()
        return .init(sequentialReadMBs: measured.speed, sequentialWriteMBs: written.speed,
                     bytesSampled: sample.total, elapsedSeconds: written.elapsed + measured.elapsed)
    }

    private static func read(_ fd: Int32, buffer: UnsafeMutableRawPointer, sample: BenchmarkSample,
                             progress: @Sendable (StorageBenchmarkProgress) -> Void) throws -> (speed: Double, elapsed: Double) {
        try sample.transfer(phase: .reading, progress: progress) { length, offset in
            let count = pread(fd, buffer, length, off_t(offset))
            guard count >= 0 else { throw StorageBenchmarkError.readFailed(errno) }
            return count
        }
    }

    private static func announceCompletion(_ result: StorageBenchmarkResult, progress: (StorageBenchmarkProgress) -> Void) {
        progress(.init(phase: .completed, currentSpeedMBs: result.sequentialReadMBs, fraction: 1,
                       bytesProcessed: result.bytesSampled, totalBytes: result.bytesSampled))
    }
}
