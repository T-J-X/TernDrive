import DiskDomain
import Foundation

/// Completed file throughput in binary MiB/s. Property spellings are retained for compatibility.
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
    case targetChanged
    case sampleTooLarge
    case insufficientSpace
    case cacheControlUnavailable
    case cleanupFailed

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
        case .targetChanged:
            return "The selected volume changed. Refresh the drive and review its volume again."
        case .sampleTooLarge:
            return "Choose a storage sample no larger than 1 GiB."
        case .insufficientSpace:
            return "The volume needs enough available space for the complete scratch file."
        case .cacheControlUnavailable:
            return "The filesystem did not accept the requested cache setting."
        case .cleanupFailed:
            return "The scratch name could not be safely removed. Check the reviewed volume for an empty temporary file."
        case .targetTooSmall:
            return "Benchmark target does not contain sufficient data to sample."
        }
    }
}

/// A reviewed volume is tied to a single physical drive in the helper's namespace.
/// No caller can construct a target from a display name, mount path or URL alone.
public struct StorageBenchmarkTarget: Sendable, Equatable, Identifiable {
    public static let sampleBytes: UInt64 = 64 * 1_024 * 1_024
    public let physical: DiskIdentity
    public let mount: MountIdentity
    public let filesystem: FilesystemKind
    public var id: UUID { mount.mountID }
    private let inspectedHardware: InspectedHardware
    private let ancestry: [Node]

    private struct Node: Equatable, Sendable {
        let identity: DiskIdentity
        let kind: DiskKind
        let geometry: DiskGeometry?
        let extent: PartitionExtent?
        let partitionUUID: String?
        let volumeUUID: String?
        let encryption: VolumeEncryption?
    }

    public static func choices(for target: DiskIdentity, in catalog: CatalogSnapshot,
                               userID: UInt32) throws -> [Self] {
        guard userID != 0, catalog.disks.count <= 4_096,
              EligibilityPolicy.evaluateEject(target: target, in: catalog).isEligible else {
            throw StorageBenchmarkError.targetChanged
        }
        let drive = try DriveHealthPolicy.admit(target, in: catalog)
        guard drive.isWritable == true else { throw StorageBenchmarkError.invalidLocation }
        let mounts = catalog.disks.compactMap { $0.volume?.mount }
        return catalog.disks.compactMap { disk -> Self? in
            guard let volume = disk.volume, let mount = volume.mount,
                  mount.disk == disk.identity, mount.ownerUserID == userID,
                  [.apfs, .hfsPlusJournaled].contains(volume.filesystem),
                  volume.health == .clean || volume.health == .unknown, volume.encryption == .none,
                  let free = volume.freeBytes, free >= sampleBytes,
                  validPath(mount.mountPath), validID(mount.filesystemID),
                  mounts.count(where: { $0.mountID == mount.mountID || $0.filesystemID == mount.filesystemID ||
                      $0.mountPath == mount.mountPath }) == 1 else { return nil }
            let decision = CopyDestinationPolicy.evaluate(mount: mount, in: catalog)
            guard decision.isEligible, decision.physicalDiskID == target.attachmentID else { return nil }
            var lineage = [Node]()
            var current = disk
            while true {
                guard lineage.count < 8, current.identity.helperEpoch == target.helperEpoch,
                      current.identity.generation > 0, current.isInternal != true, current.isWritable != false,
                      let registry = current.identity.registryEntryID, registry != 0,
                      catalog.disks.count(where: { $0.identity.bsdName == current.identity.bsdName ||
                          $0.identity.registryEntryID == registry }) == 1 else { return nil }
                lineage.append(.init(identity: current.identity, kind: current.kind, geometry: current.geometry,
                                     extent: current.partitionExtent, partitionUUID: current.partitionUUID,
                                     volumeUUID: current.volume?.uuid, encryption: current.volume?.encryption))
                if current.identity == target { break }
                guard current.parentIDs.count == 1, let parent = catalog.disk(id: current.parentIDs[0]) else { return nil }
                current = parent
            }
            return StorageBenchmarkTarget(physical: target, mount: mount, filesystem: volume.filesystem,
                                          inspectedHardware: InspectedHardware(drive), ancestry: lineage)
        }
    }

    public func revalidate(in catalog: CatalogSnapshot, userID: UInt32) throws {
        guard try Self.choices(for: physical, in: catalog, userID: userID).contains(self) else {
            throw StorageBenchmarkError.targetChanged
        }
    }

    private static func validPath(_ path: String) -> Bool {
        guard path.hasPrefix("/Volumes/"), path.utf8.count < 1_024,
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        let name = path.dropFirst("/Volumes/".count)
        return !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(47)
    }

    private static func validID(_ id: String) -> Bool {
        let pair = id.split(separator: ":", omittingEmptySubsequences: false)
        guard pair.count == 2, let first = Int32(pair[0]), let second = Int32(pair[1]) else { return false }
        return (first != 0 || second != 0) && id == "\(first):\(second)"
    }

    /// Compare fstatfs on the retained volume handle with the exact reviewed mount.
    func validate(_ observation: BenchmarkFilesystem, userID: UInt32, needsSpace: Bool) throws {
        guard userID != 0, mount.ownerUserID == userID,
              observation.owner == userID, observation.local, !observation.readOnly,
              observation.path.utf8.elementsEqual(mount.mountPath.utf8),
              observation.source == "/dev/" + mount.disk.bsdName,
              observation.filesystemID == mount.filesystemID,
              observation.type == (filesystem == .apfs ? "apfs" : "hfs")
        else { throw StorageBenchmarkError.targetChanged }
        if needsSpace { try observation.requireSpace(Self.sampleBytes) }
    }
}

struct BenchmarkFilesystem: Sendable {
    let owner: UInt32
    let local: Bool
    let readOnly: Bool
    let path: String
    let source: String
    let filesystemID: String
    let type: String
    let availableBlocks: UInt64
    let blockSize: UInt64

    func requireSpace(_ bytes: UInt64) throws {
        let (available, overflow) = availableBlocks.multipliedReportingOverflow(by: blockSize)
        guard !overflow, available >= bytes else { throw StorageBenchmarkError.insufficientSpace }
    }
}

/// All offsets, allocation sizes and two-pass counters are bounded before any I/O.
struct BenchmarkSample: Sendable {
    enum Mode: Sendable { case read, write, writeThenRead }
    static let maximumBytes: UInt64 = 1_024 * 1_024 * 1_024
    static let chunkSize = 1_048_576
    let mode: Mode
    let bytes: UInt64
    var total: UInt64 { mode == .writeThenRead ? 2 * bytes : bytes }
    var bufferSize: Int { Int(min(bytes, UInt64(Self.chunkSize))) }

    init(bytes: UInt64, mode: Mode) throws {
        guard bytes > 0 else { throw StorageBenchmarkError.targetTooSmall }
        guard bytes <= Self.maximumBytes else { throw StorageBenchmarkError.sampleTooLarge }
        self.mode = mode
        self.bytes = bytes
    }

    static func components(_ url: URL) throws -> [String] {
        let path = url.path(percentEncoded: false)
        guard url.isFileURL, (url.host ?? "").isEmpty, url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, path.utf8.first == 47, !path.utf8.contains(0) else {
            throw StorageBenchmarkError.invalidLocation
        }
        let parts = path.unicodeScalars.split(separator: "/").map(String.init)
        guard !parts.isEmpty, parts.first?.lowercased() != "dev", !parts.contains("."), !parts.contains("..")
        else { throw StorageBenchmarkError.invalidLocation }
        return parts
    }

    /// The operation and flush are injected so cancellation, short I/O and count handling
    /// can be exercised without opening a filesystem, allocating a sample or timing a device.
    func transfer(phase: BenchmarkPhase, progress: (StorageBenchmarkProgress) -> Void,
                  perform: (_ length: Int, _ offset: Int64) throws -> Int,
                  flush: () throws -> Void = {}) throws -> (speed: Double, elapsed: Double) {
        guard phase == .reading && mode != .write || phase == .writing && mode != .read else {
            throw StorageBenchmarkError.invalidLocation
        }
        try Task.checkCancellation()
        let previous: UInt64 = phase == .reading && mode == .writeThenRead ? bytes : 0
        let clock = ContinuousClock(), start = clock.now
        var done: UInt64 = 0

        func measurement() -> (speed: Double, elapsed: Double) {
            let duration = (clock.now - start).components
            let seconds = max(1e-9, Double(duration.seconds) + Double(duration.attoseconds) / 1e18)
            return ((Double(done) / 1_048_576) / seconds, seconds)
        }
        while done < bytes {
            try Task.checkCancellation()
            let size = Int(min(UInt64(bufferSize), bytes - done))
            let count = try perform(size, Int64(done))
            try Task.checkCancellation()
            guard count > 0, count <= size else {
                if phase == .reading && count == 0 { throw StorageBenchmarkError.targetTooSmall }
                throw phase == .reading ? StorageBenchmarkError.readFailed(EIO) : StorageBenchmarkError.writeFailed(EIO)
            }
            done += UInt64(count)
            let processed = done + previous
            progress(.init(phase: phase, currentSpeedMBs: measurement().speed,
                           fraction: Double(processed) / Double(total), bytesProcessed: processed, totalBytes: total))
        }
        try Task.checkCancellation()
        if phase == .writing { try flush() }
        try Task.checkCancellation()
        return measurement()
    }
}

extension StorageBenchmarkTarget {
    /// A new helper snapshot is required after retaining the directory and again
    /// after sampling. A replacement cannot inherit a result or a prior approval.
    func withCurrentMount<T: Sendable>(
        userID: UInt32, refresh: @Sendable () async throws -> CatalogSnapshot,
        operation: @Sendable () throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        try revalidate(in: await refresh(), userID: userID)
        try Task.checkCancellation()
        let value = try operation()
        try Task.checkCancellation()
        try revalidate(in: await refresh(), userID: userID)
        try Task.checkCancellation()
        return value
    }
}

/// Compare the new empty file with the direct child observed through the
/// retained directory. Never clean up by name after writing any sample data.
enum BenchmarkScratchFile {
    static func mayUnlink(opened: stat, named: stat, directory: stat, owner: UInt32) -> Bool {
        guard owner != 0, directory.st_mode & S_IFMT == S_IFDIR,
              opened.st_dev == directory.st_dev, opened.st_dev == named.st_dev,
              opened.st_ino != 0, opened.st_ino == named.st_ino else { return false }
        for file in [opened, named] {
            guard file.st_mode & S_IFMT == S_IFREG, file.st_mode & 0o077 == 0,
                  file.st_uid == owner, file.st_nlink == 1, file.st_size == 0 else { return false }
        }
        return true
    }
}
