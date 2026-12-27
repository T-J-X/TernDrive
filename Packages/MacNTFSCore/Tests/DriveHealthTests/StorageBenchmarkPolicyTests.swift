import DiskDomain
import Foundation
import Synchronization
import Testing
@testable import DriveHealth

/// Pure fixtures. No file, device, helper, cache setting or live benchmark is used.
@Suite("Reviewed benchmark target and byte handling")
struct StorageBenchmarkPolicyTests {
    private let epoch = UUID()
    private let diskID = UUID()
    private let partitionID = UUID()
    private let mountID = UUID()
    private let uid: UInt32 = 501
    private var disk: DiskIdentity {
        DiskIdentity(helperEpoch: epoch, attachmentID: diskID, generation: 7, bsdName: "disk17", registryEntryID: 711)
    }
    private var geometry: DiskGeometry {
        DiskGeometry(sizeBytes: 1_024 * 1_024 * 1_024, logicalSectorSize: 512, physicalSectorSize: 4_096)
    }
    private func snapshot(generation: UInt64 = 2, registry: UInt64 = 712, mountToken: UUID? = nil,
                          mountVersion: UInt64 = 1, protection: Bool = true, stale: Bool = false,
                          internalDrive: Bool = false, path: String = "/Volumes/Archive", id: String = "11:-3",
                          owner: UInt32? = 501, access: MountAccessMode = .readWrite, fs: FilesystemKind = .hfsPlusJournaled,
                          volumeEpoch: UUID? = nil, health: VolumeHealth = .unknown,
                          free: UInt64? = StorageBenchmarkTarget.sampleBytes, unrelated: Bool = false,
                          duplicate: Bool = false, protected: Bool = false,
                          name: String = "Drive", transport: String? = "USB", serial: String? = "fixture",
                          encryption: VolumeEncryption = .none) -> CatalogSnapshot {
        let parent = DiskSnapshot(identity: disk, displayName: name, kind: .physical, geometry: geometry,
                                  isInternal: internalDrive, isWritable: true, transport: transport,
                                  serialNumber: serial, topologyComplete: true)
        let node = DiskIdentity(helperEpoch: volumeEpoch ?? epoch, attachmentID: partitionID, generation: generation,
                                bsdName: "disk17s1", registryEntryID: registry)
        let mount = MountIdentity(mountID: mountToken ?? mountID, generation: mountVersion, disk: node, filesystemID: id,
                                  mountPath: path, accessMode: access, ownerUserID: owner)
        let volume = VolumeSnapshot(filesystem: fs, label: "Other name", mount: mount, freeBytes: free,
                                    health: health, encryption: encryption)
        let child = DiskSnapshot(identity: node, displayName: "Untitled", kind: .partition,
                                 parentIDs: [unrelated ? UUID() : diskID], geometry: geometry,
                                 isInternal: false, isWritable: true, volume: volume,
                                 protectionReasons: protected ? [.startup] : [], topologyComplete: true)
        var nodes = [parent, child]
        if duplicate {
            let other = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 2,
                                     bsdName: "disk17s2", registryEntryID: 713)
            nodes.append(.init(identity: other, displayName: "Same mount", kind: .partition, parentIDs: [diskID],
                               geometry: geometry, isInternal: false, isWritable: true, volume: volume, topologyComplete: true))
        }
        return CatalogSnapshot(revision: 2, disks: nodes, protectionComplete: protection, observationsCurrent: !stale)
    }

    private func chosen() throws -> StorageBenchmarkTarget {
        try #require(StorageBenchmarkTarget.choices(for: disk, in: snapshot(), userID: uid).first)
    }

    @Test func exactSelectionAndMountGenerationMatter() throws {
        let chosen = try chosen()
        #expect(chosen.mount.mountPath == "/Volumes/Archive")
        #expect(chosen.physical == disk)
        try chosen.revalidate(in: snapshot(free: 100 * 1_024 * 1_024), userID: uid)
        for replacement in [snapshot(generation: 3), snapshot(registry: 908), snapshot(mountToken: UUID()),
                            snapshot(mountVersion: 2), snapshot(path: "/Volumes/Archive 1"), snapshot(id: "22:-3"),
                            snapshot(volumeEpoch: UUID()), snapshot(fs: .apfs)] {
            #expect(throws: (any Error).self) { try chosen.revalidate(in: replacement, userID: uid) }
        }
    }

    @Test func refusesUnknownUnsafeOrAmbiguousDestinations() throws {
        for invalid in [snapshot(stale: true), snapshot(protection: false), snapshot(internalDrive: true),
                        snapshot(encryption: .unknown), snapshot(encryption: .encrypted),
                        snapshot(registry: 0), snapshot(mountVersion: 0), snapshot(id: "0:0"), snapshot(id: "name"),
                        snapshot(owner: nil), snapshot(owner: 502), snapshot(access: .readOnly),
                        snapshot(fs: .ntfs), snapshot(fs: .other), snapshot(health: .dirty), snapshot(health: .hibernated),
                        snapshot(free: 0), snapshot(free: nil), snapshot(unrelated: true), snapshot(duplicate: true),
                        snapshot(protected: true)] {
            let accepted = try? StorageBenchmarkTarget.choices(for: disk, in: invalid, userID: uid)
            #expect(accepted?.isEmpty != false)
        }
        for path in ["/", "/Volumes", "/Volumes/", "/Volumes/..", "/Volumes/A/B", "/Volumes/A/\u{301}B",
                     "/tmp/x", "/Volumes/x\n", "/dev/sample"] {
            #expect(try StorageBenchmarkTarget.choices(for: disk, in: snapshot(path: path), userID: uid).isEmpty)
        }
        #expect(throws: StorageBenchmarkError.targetChanged) {
            try StorageBenchmarkTarget.choices(for: disk, in: snapshot(owner: 0), userID: 0)
        }
    }

    @Test func descriptorRequiresTheReviewedFilesystemAndSpace() throws {
        let target = try chosen()
        func observed(owner: UInt32 = 501, local: Bool = true, readOnly: Bool = false,
                      path: String = "/Volumes/Archive", source: String = "/dev/disk17s1", id: String = "11:-3",
                      fs: String = "hfs", blocks: UInt64 = 16_384) -> BenchmarkFilesystem {
            BenchmarkFilesystem(owner: owner, local: local, readOnly: readOnly, path: path, source: source,
                                filesystemID: id, type: fs, availableBlocks: blocks, blockSize: 4_096)
        }
        try target.validate(observed(), userID: uid, needsSpace: true)
        for bad in [observed(owner: 502), observed(local: false), observed(readOnly: true), observed(path: "/"),
                    observed(source: "/dev/disk18s1"), observed(id: "0:0"), observed(fs: "apfs")] {
            #expect(throws: StorageBenchmarkError.targetChanged) {
                try target.validate(bad, userID: uid, needsSpace: true)
            }
        }
        for bad in [observed(blocks: 16_383), observed(blocks: UInt64.max)] {
            #expect(throws: StorageBenchmarkError.insufficientSpace) {
                try target.validate(bad, userID: uid, needsSpace: true)
            }
        }
    }

    @Test func inspectionAndReviewRequireTheSameHardwareObservation() async throws {
        let baseline = snapshot()
        let inspected = try DriveHealthPolicy.admit(disk, in: baseline)
        let reviewed = try chosen()
        let renamed = snapshot(free: 128 * 1_024 * 1_024, name: "Renamed")
        try DriveHealthPolicy.revalidate(inspected, in: renamed)
        try reviewed.revalidate(in: renamed, userID: uid)
        for changed in [snapshot(transport: "Thunderbolt"), snapshot(transport: nil),
                        snapshot(serial: "other"), snapshot(serial: nil)] {
            #expect(throws: DriveHealthError.targetChanged) {
                try DriveHealthPolicy.revalidate(inspected, in: changed)
            }
            for changeAt in [1, 2] {
                let reads = Mutex(0), calls = Mutex(0)
                let result = try? await reviewed.withCurrentMount(userID: uid, refresh: {
                    let index = reads.withLock { $0 += 1; return $0 }
                    return index == changeAt ? changed : baseline
                }, operation: {
                    calls.withLock { $0 += 1 }
                    return 42
                })
                #expect(result == nil)
                #expect(calls.withLock { $0 } == (changeAt == 1 ? 0 : 1))
            }
        }
    }

    @Test func canonicallyEquivalentSerialBytesCannotRebindAnObservation() throws {
        let initial = snapshot(serial: "unit-\u{e9}")
        let substituted = snapshot(serial: "unit-e\u{301}")
        let inspected = try DriveHealthPolicy.admit(disk, in: initial)
        let reviewed = try #require(StorageBenchmarkTarget.choices(for: disk, in: initial, userID: uid).first)
        #expect(throws: DriveHealthError.targetChanged) { try DriveHealthPolicy.revalidate(inspected, in: substituted) }
        #expect(throws: StorageBenchmarkError.targetChanged) { try reviewed.revalidate(in: substituted, userID: uid) }
    }

    @Test func staleSnapshotBeforeOrAfterTheOperationCannotReportSuccess() async throws {
        let target = try chosen()
        for failAt in [1, 2, 3] {
            let observations = Mutex(0), calls = Mutex(0)
            let result = try? await target.withCurrentMount(userID: uid, refresh: {
                let index = observations.withLock { $0 += 1; return $0 }
                return snapshot(mountVersion: index == failAt ? 3 : 1)
            }, operation: {
                calls.withLock { $0 += 1 }
                return 43
            })
            #expect(calls.withLock { $0 } == (failAt == 1 ? 0 : 1))
            #expect(result == (failAt == 3 ? 43 : nil))
        }
    }

    @Test func scratchCleanupRequiresTheOriginalSinglePrivateEmptyFile() {
        var directory = stat()
        directory.st_mode = mode_t(S_IFDIR)
        directory.st_dev = 37
        var file = stat()
        file.st_mode = mode_t(S_IFREG) | 0o600
        file.st_dev = directory.st_dev
        file.st_ino = 42
        file.st_nlink = 1
        file.st_uid = uid
        #expect(BenchmarkScratchFile.mayUnlink(opened: file, named: file, directory: directory, owner: uid))
        let mutations: [(inout stat) -> Void] = [
            { $0.st_dev += 1 }, { $0.st_ino += 1 }, { $0.st_uid += 1 }, { $0.st_nlink = 2 },
            { $0.st_size += 1 }, { $0.st_mode = mode_t(S_IFLNK) }, { $0.st_mode |= 0o044 },
        ]
        for change in mutations {
            var substitute = file
            change(&substitute)
            #expect(!BenchmarkScratchFile.mayUnlink(opened: file, named: substitute, directory: directory, owner: uid))
            #expect(!BenchmarkScratchFile.mayUnlink(opened: substitute, named: file, directory: directory, owner: uid))
        }
        directory.st_dev += 1
        #expect(!BenchmarkScratchFile.mayUnlink(opened: file, named: file, directory: directory, owner: uid))
    }

    @Test func locationChecksRunWithoutOpeningAnyPaths() throws {
        let native = URL(fileURLWithPath: "/Volumes/Data 1", isDirectory: true)
        #expect(try BenchmarkSample.components(native) == ["Volumes", "Data 1"])
        let combining = URL(fileURLWithPath: "/Volumes/Data/\u{301}file", isDirectory: false)
        #expect(try BenchmarkSample.components(combining) == ["Volumes", "Data", "\u{301}file"])
        for path in ["/", "/dev", "/dev/\u{301}file", "/DeV/test", "/Volumes/../dev/disk8", "/a/./b", "/x\0suffix"] {
            #expect(throws: StorageBenchmarkError.invalidLocation) {
                try BenchmarkSample.components(URL(fileURLWithPath: path, isDirectory: false))
            }
        }
        for raw in ["file://host/share", "https://example.invalid/file", "file:///Volumes/sample?query"] {
            let url = try #require(URL(string: raw))
            #expect(throws: StorageBenchmarkError.invalidLocation) { try BenchmarkSample.components(url) }
        }
    }

    @Test func zeroAndOverflowingByteCountsRefuseBeforeWork() throws {
        for mode in [BenchmarkSample.Mode.read, .write, .writeThenRead] {
            #expect(throws: StorageBenchmarkError.targetTooSmall) { try BenchmarkSample(bytes: 0, mode: mode) }
            for count in [BenchmarkSample.maximumBytes + 1, UInt64(Int64.max), UInt64.max] {
                #expect(throws: StorageBenchmarkError.sampleTooLarge) { try BenchmarkSample(bytes: count, mode: mode) }
            }
        }
    }

    @Test func shortOperationsAndOddTailCountTheExactBytes() throws {
        let size = UInt64(BenchmarkSample.chunkSize + 107)
        let plan = try BenchmarkSample(bytes: size, mode: .writeThenRead)
        var updates = [StorageBenchmarkProgress](), flushes = 0
        for phase in [BenchmarkPhase.writing, .reading] {
            var offsets = [Int64]()
            let output = try plan.transfer(phase: phase, progress: { updates.append($0) }, perform: { count, offset in
                offsets.append(offset)
                return offset == 0 ? count - 13 : count
            }, flush: { flushes += 1 })
            #expect(offsets == [0, Int64(BenchmarkSample.chunkSize - 13)])
            #expect(output.speed.isFinite)
        }
        #expect(flushes == 1)
        #expect(updates.allSatisfy { $0.totalBytes == 2 * size })
        #expect(updates[1].fraction == 0.5)
        #expect(updates.last?.fraction == 1)
        #expect(updates.last?.bytesProcessed == 2 * size)
    }

    @Test func shortReadOrFailureCannotFinishWithAPartialSample() throws {
        let plan = try BenchmarkSample(bytes: 100, mode: .writeThenRead)
        #expect(throws: StorageBenchmarkError.targetTooSmall) {
            try plan.transfer(phase: .reading, progress: { _ in }, perform: { _, offset in offset == 0 ? 1 : 0 })
        }
        #expect(throws: StorageBenchmarkError.writeFailed(EIO)) {
            try plan.transfer(phase: .writing, progress: { _ in }, perform: { _, _ in 0 })
        }
        #expect(throws: StorageBenchmarkError.readFailed(EIO)) {
            try plan.transfer(phase: .reading, progress: { _ in }, perform: { _, _ in Int.max })
        }
        #expect(throws: StorageBenchmarkError.writeFailed(ENOSPC)) {
            try plan.transfer(phase: .writing, progress: { _ in }, perform: { length, _ in length },
                              flush: { throw StorageBenchmarkError.writeFailed(ENOSPC) })
        }
    }

    @Test func cancellationEvenAfterLastProgressPreventsFlushAndCompletion() async throws {
        let plan = try BenchmarkSample(bytes: 8, mode: .write)
        let work = Task {
            try plan.transfer(phase: .writing, progress: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }, perform: { size, _ in size }, flush: { Issue.record("Unexpected flush") })
        }
        await #expect(throws: CancellationError.self) { try await work.value }
    }
}
