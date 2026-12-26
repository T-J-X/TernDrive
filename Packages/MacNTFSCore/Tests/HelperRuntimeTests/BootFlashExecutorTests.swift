import BootMediaKit
import CryptoKit
import Darwin
import DiskDomain
import Foundation
import OperationContracts
import Testing
@testable import HelperRuntime

private func flashHash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// Every writable descriptor comes from this test's freshly created directory.
private final class FlashFiles {
    let directory: URL
    let sourceURL: URL
    let targetURL: URL
    let source: Int32
    let target: Int32
    init(sourceBytes: Data, targetBytes: Data) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("boot-flash-executor-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        sourceURL = directory.appendingPathComponent("source.img")
        targetURL = directory.appendingPathComponent("destination.img")
        try sourceBytes.write(to: sourceURL, options: .withoutOverwriting)
        try targetBytes.write(to: targetURL, options: .withoutOverwriting)
        source = open(sourceURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        target = open(targetURL.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        guard source >= 0, target >= 0 else { throw BootMediaError.fileIO }
    }
    deinit {
        close(source); close(target)
        try? FileManager.default.removeItem(at: directory)
    }
    func seal() throws -> BootFlashSource { try .init(duplicating: source, owner: getuid()) }
}

private func linuxImage(_ data: Data) -> BootImageDescriptor {
    .init(kind: .linuxHybrid, logicalByteCount: UInt64(data.count),
          ranges: [.init(offset: 0, byteCount: UInt64(data.count), sha256: flashHash(data))],
          sourceISOHash: flashHash(data))
}

private struct FlashCatalog {
    let epoch = UUID(), wholeID = UUID(), partitionID = UUID()
    let geometry = DiskGeometry(sizeBytes: 1_073_741_824, logicalSectorSize: 512, physicalSectorSize: 512)
    var target: DiskIdentity { .init(helperEpoch: epoch, attachmentID: wholeID, generation: 1, bsdName: "disk99", registryEntryID: 99) }
    var partition: DiskIdentity { .init(helperEpoch: epoch, attachmentID: partitionID, generation: 1, bsdName: "disk99s1", registryEntryID: 100) }
    func plan(affected: [DiskIdentity]? = nil) -> BootFlashPlan {
        .init(requestID: UUID(), clientSessionID: UUID(), helperEpoch: epoch, target: target,
              affectedIdentities: affected ?? [target, partition], geometry: geometry, topologyRevision: 1,
              image: linuxImage(Data(repeating: 0x6a, count: 512)), trailingClearByteCount: 1_048_576,
              createdAt: Date(), expiresAt: Date().addingTimeInterval(60))
    }
    func snapshot(revision: UInt64 = 1, current: Bool = true, complete: Bool = true,
                  protected: Bool = false, internalMedia: Bool = false, kind: DiskKind = .physical,
                  geometry: DiskGeometry? = nil, replacement: Bool = false, filesystemID: String? = nil) -> CatalogSnapshot {
        let mount: MountIdentity? = filesystemID.map {
            .init(mountID: UUID(), generation: 1, disk: partition, filesystemID: $0,
                  mountPath: "/Volumes/OwnedFixture", accessMode: .readWrite)
        }
        let wholeIdentity = replacement ? DiskIdentity(helperEpoch: epoch, attachmentID: wholeID,
            generation: 2, bsdName: "disk99", registryEntryID: 101) : target
        return .init(revision: revision, disks: [
            .init(identity: wholeIdentity, displayName: "Fake whole", kind: kind, geometry: geometry ?? self.geometry,
                  isInternal: internalMedia, isWritable: true, partitionScheme: .gpt, topologyComplete: true),
            .init(identity: partition, displayName: "Fake partition", kind: .partition, parentIDs: [wholeID],
                  geometry: .init(sizeBytes: 536_870_912, logicalSectorSize: 512, physicalSectorSize: 512),
                  partitionExtent: .init(startBytes: 1_048_576, lengthBytes: 536_870_912, typeIdentifier: "Microsoft Basic Data"),
                  volume: .init(filesystem: .exfat, mount: mount),
                  protectionReasons: protected ? [.startup] : [], topologyComplete: true)
        ], protectionComplete: complete, observationsCurrent: current)
    }
}

@Suite("Boot flash executor: owned files and pure admission")
struct BootFlashExecutorTests {
    @Test func linuxCopyVerifiesMultipleChunksAndOnlyClearsReviewedEnd() throws {
        let source = Data((0..<(BootFlashRangeWriter.chunkBytes + 512)).map { UInt8(truncatingIfNeeded: $0) })
        let targetBytes = source.count + 2 * 1_048_576
        let files = try FlashFiles(sourceBytes: source, targetBytes: Data(repeating: 0xa5, count: targetBytes))
        let image = linuxImage(source), seal = try files.seal()
        let writer = try BootFlashRangeWriter(source: files.source, target: files.target, image: image,
            targetBytes: UInt64(targetBytes), trailingClearBytes: 1_048_576)
        var progress: [UInt64] = []
        while let completed = try writer.step(revalidate: { try seal.revalidate() }) { progress.append(completed) }
        #expect(progress == [UInt64(BootFlashRangeWriter.chunkBytes), UInt64(source.count), UInt64(source.count + 1_048_576)])
        try BootFlashRangeWriter.verify(target: files.target, image: image, targetBytes: UInt64(targetBytes),
            trailingClearBytes: 1_048_576, revalidate: { try seal.revalidate() })
        let actual = try Data(contentsOf: files.targetURL)
        #expect(actual.prefix(source.count) == source)
        #expect(actual[source.count..<(targetBytes - 1_048_576)].allSatisfy { $0 == 0xa5 })
        #expect(actual.suffix(1_048_576).allSatisfy { $0 == 0 })
        #expect(try Data(contentsOf: files.sourceURL) == source)
    }

    @Test(arguments: [0, 512, 1_048_576]) func trailingClearCannotOverlapSource(extra: Int) throws {
        let source = Data(repeating: 0x63, count: 1024)
        let files = try FlashFiles(sourceBytes: source, targetBytes: Data(repeating: 0xcc, count: source.count + extra))
        let image = linuxImage(source)
        let writer = try BootFlashRangeWriter(source: files.source, target: files.target, image: image,
            targetBytes: UInt64(source.count + extra), trailingClearBytes: UInt64(extra))
        while try writer.step(revalidate: {}) != nil {}
        let actual = try Data(contentsOf: files.targetURL)
        #expect(actual.prefix(source.count) == source)
        #expect(actual.dropFirst(source.count).allSatisfy { $0 == 0 })
    }

    @Test func windowsRangeEnginePreservesSkippedUnallocatedMiddle() throws {
        // Tests the range engine only; BootImageValidator separately proves GPT/FAT allocation.
        let bytes = 65_536, prefix = 1024, tail = 33 * 512
        var source = Data(repeating: 0, count: bytes)
        source.replaceSubrange(0..<prefix, with: Data(repeating: 0x12, count: prefix))
        source.replaceSubrange((bytes-tail)..<bytes, with: Data(repeating: 0x34, count: tail))
        let image = BootImageDescriptor(kind: .windowsUEFIGPT, logicalByteCount: UInt64(bytes), ranges: [
            .init(offset: 0, byteCount: UInt64(prefix), sha256: flashHash(Data(source.prefix(prefix)))),
            .init(offset: UInt64(bytes-tail), byteCount: UInt64(tail), sha256: flashHash(Data(source.suffix(tail))))
        ], sourceISOHash: flashHash(source))
        let files = try FlashFiles(sourceBytes: source, targetBytes: Data(repeating: 0xa5, count: bytes))
        let writer = try BootFlashRangeWriter(source: files.source, target: files.target, image: image,
            targetBytes: UInt64(bytes), trailingClearBytes: 0)
        while try writer.step(revalidate: {}) != nil {}
        try BootFlashRangeWriter.verify(target: files.target, image: image, targetBytes: UInt64(bytes),
            trailingClearBytes: 0, revalidate: {})
        let actual = try Data(contentsOf: files.targetURL)
        #expect(actual.prefix(prefix) == source.prefix(prefix))
        #expect(actual.suffix(tail) == source.suffix(tail))
        #expect(actual[prefix..<(bytes-tail)].allSatisfy { $0 == 0xa5 })
        #expect(throws: BootMediaError.invalidLayout) {
            try BootFlashRangeWriter.validateLayout(image: image, targetBytes: UInt64(bytes + 512), trailingClearBytes: 0)
        }
    }

    @Test func windowsMBRRangeEngineWritesPrefixAndClearsTrailingBackupGPTRegion() throws {
        let bytes = 2 * 1_048_576, prefix = (2048 + 64) * 512
        var source = Data(repeating: 0, count: bytes)
        source.replaceSubrange(0..<prefix, with: Data(repeating: 0x56, count: prefix))
        let image = BootImageDescriptor(kind: .windowsMBR, logicalByteCount: UInt64(bytes), ranges: [
            .init(offset: 0, byteCount: UInt64(prefix), sha256: flashHash(Data(source.prefix(prefix))))
        ], sourceISOHash: flashHash(source))
        let clearBytes = image.expectedTrailingClearByteCount(targetBytes: UInt64(bytes))
        #expect(clearBytes == UInt64(bytes - prefix))
        let files = try FlashFiles(sourceBytes: source, targetBytes: Data(repeating: 0xa5, count: bytes))
        let writer = try BootFlashRangeWriter(source: files.source, target: files.target, image: image,
            targetBytes: UInt64(bytes), trailingClearBytes: clearBytes)
        while try writer.step(revalidate: {}) != nil {}
        try BootFlashRangeWriter.verify(target: files.target, image: image, targetBytes: UInt64(bytes),
            trailingClearBytes: clearBytes, revalidate: {})
        let actual = try Data(contentsOf: files.targetURL)
        #expect(actual.prefix(prefix) == source.prefix(prefix))
        #expect(actual.suffix(Int(clearBytes)).allSatisfy { $0 == 0 })
    }

    @Test func malformedRangeAndTailPlansRefuseBeforeWriting() throws {
        let data = Data(repeating: 0, count: 1024), image = linuxImage(data)
        for (target, clear): (UInt64, UInt64) in [(512, 0), (1025, 0), (2048, 0), (2048, 2048), (UInt64.max, 0)] {
            #expect(throws: BootMediaError.invalidLayout) {
                try BootFlashRangeWriter.validateLayout(image: image, targetBytes: target, trailingClearBytes: clear)
            }
        }
        let bad = BootImageDescriptor(kind: .linuxHybrid, logicalByteCount: 1024,
            ranges: [.init(offset: 512, byteCount: 1024, sha256: flashHash(data))], sourceISOHash: flashHash(data))
        #expect(throws: BootMediaError.invalidLayout) {
            try BootFlashRangeWriter.validateLayout(image: bad, targetBytes: 1024, trailingClearBytes: 0)
        }
    }

    @Test func sourceMutationStopsWithoutReplayOrTargetWrite() throws {
        let original = Data(repeating: 0x61, count: 1024)
        let files = try FlashFiles(sourceBytes: original, targetBytes: Data(repeating: 0xa5, count: 1024))
        let seal = try files.seal(), image = linuxImage(original)
        let writer = try BootFlashRangeWriter(source: files.source, target: files.target, image: image,
            targetBytes: 1024, trailingClearBytes: 0)
        let mutator = open(files.sourceURL.path, O_WRONLY | O_NOFOLLOW)
        #expect(mutator >= 0); defer { close(mutator) }
        #expect(ftruncate(mutator, 512) == 0)
        #expect(throws: HelperFailure.planMismatch) { try writer.step(revalidate: { try seal.revalidate() }) }
        #expect(throws: BootMediaError.fileIO) { try writer.step(revalidate: {}) }
        #expect(try Data(contentsOf: files.targetURL) == Data(repeating: 0xa5, count: 1024))
    }

    @Test func staleHashAndReadbackCorruptionAreFailures() throws {
        let source = Data(repeating: 0x61, count: 1024)
        let files = try FlashFiles(sourceBytes: source, targetBytes: Data(repeating: 0, count: 2048))
        let writer = try BootFlashRangeWriter(source: files.source, target: files.target,
            image: linuxImage(Data(repeating: 0x62, count: 1024)), targetBytes: 2048, trailingClearBytes: 1024)
        #expect(throws: BootMediaError.sourceChanged) { try writer.step(revalidate: {}) }
        #expect(throws: BootMediaError.fileIO) { try writer.step(revalidate: {}) }
        let valid = try BootFlashRangeWriter(source: files.source, target: files.target,
            image: linuxImage(source), targetBytes: 2048, trailingClearBytes: 1024)
        while try valid.step(revalidate: {}) != nil {}
        var byte: UInt8 = 0x33
        #expect(pwrite(files.target, &byte, 1, 100) == 1)
        #expect(throws: BootMediaError.fileIO) {
            try BootFlashRangeWriter.verify(target: files.target, image: linuxImage(source), targetBytes: 2048,
                trailingClearBytes: 1024, revalidate: {})
        }
        byte = 0x61; #expect(pwrite(files.target, &byte, 1, 100) == 1)
        byte = 0x33; #expect(pwrite(files.target, &byte, 1, 2047) == 1)
        #expect(throws: BootMediaError.fileIO) {
            try BootFlashRangeWriter.verify(target: files.target, image: linuxImage(source), targetBytes: 2048,
                trailingClearBytes: 1024, revalidate: {})
        }
    }

    @Test func descriptorAccessSizeAndAliasRefusals() throws {
        let source = Data(repeating: 0x61, count: 1024), image = linuxImage(source)
        let files = try FlashFiles(sourceBytes: source, targetBytes: source)
        let alias = open(files.sourceURL.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        #expect(alias >= 0); defer { close(alias) }
        for target in [files.source, alias, -1] {
            #expect(throws: BootMediaError.fileIO) {
                try BootFlashRangeWriter(source: files.source, target: target, image: image,
                    targetBytes: 1024, trailingClearBytes: 0)
            }
        }
        #expect(throws: BootMediaError.fileIO) {
            try BootFlashRangeWriter(source: files.target, target: files.target, image: image,
                targetBytes: 1024, trailingClearBytes: 0)
        }
        #expect(throws: BootMediaError.fileIO) {
            try BootFlashRangeWriter(source: files.source, target: files.target, image: image,
                targetBytes: 2048, trailingClearBytes: 1024)
        }
    }

    @Test func targetAdmissionRefusesReplacementProtectionStalenessAndScopeChanges() throws {
        let fixture = FlashCatalog(), plan = fixture.plan()
        try BootFlashExecutor.validateTarget(plan, catalog: fixture.snapshot(), requireUnmounted: false)
        try BootFlashExecutor.validateTarget(plan, catalog: fixture.snapshot(revision: 2), requireUnmounted: true)
        for catalog in [fixture.snapshot(revision: 2), fixture.snapshot(current: false), fixture.snapshot(complete: false),
            fixture.snapshot(protected: true), fixture.snapshot(internalMedia: true), fixture.snapshot(kind: .virtual),
            fixture.snapshot(replacement: true), fixture.snapshot(geometry: .init(sizeBytes: 2_147_483_648, logicalSectorSize: 512, physicalSectorSize: 512))] {
            #expect(throws: HelperFailure.targetChanged) {
                try BootFlashExecutor.validateTarget(plan, catalog: catalog, requireUnmounted: false)
            }
        }
        for affected in [[fixture.target], [fixture.target, fixture.partition, fixture.partition]] {
            #expect(throws: HelperFailure.targetChanged) {
                try BootFlashExecutor.validateTarget(fixture.plan(affected: affected), catalog: fixture.snapshot(), requireUnmounted: false)
            }
        }
        #expect(throws: HelperFailure.operationBusy) {
            try BootFlashExecutor.validateTarget(plan, catalog: fixture.snapshot(filesystemID: "1:2"), requireUnmounted: true)
        }
    }

    @Test func sourceOnAffectedMountedFilesystemIsRefusedBeforeUnmount() throws {
        let data = Data(repeating: 0, count: 1024), files = try FlashFiles(sourceBytes: data, targetBytes: data)
        let source = try files.seal(), fixture = FlashCatalog()
        var value = statfs(); #expect(fstatfs(source.descriptor, &value) == 0)
        let fsid = "\(value.f_fsid.val.0):\(value.f_fsid.val.1)"
        #expect(throws: HelperFailure.planMismatch) {
            try BootFlashExecutor.requireSeparateSource(source, plan: fixture.plan(), catalog: fixture.snapshot(filesystemID: fsid))
        }
        try BootFlashExecutor.requireSeparateSource(source, plan: fixture.plan(), catalog: fixture.snapshot(filesystemID: "other:fixture"))
    }

    @Test func publicExecutorRefusesUnpreparedActionsAndInvalidImageWithoutMediaAccess() async throws {
        let data = Data(repeating: 0, count: 1024), files = try FlashFiles(sourceBytes: data, targetBytes: data)
        let source = try files.seal(), fixture = FlashCatalog(), plan = fixture.plan()
        let executor = BootFlashExecutor(observe: { Issue.record("No device observation is permitted by this test"); return fixture.snapshot() })
        await #expect(throws: BootMediaError.unsupportedMedia) {
            try await executor.validateSource(source, image: linuxImage(data), geometry: fixture.geometry)
        }
        await #expect(throws: HelperFailure.planMismatch) { try await executor.write(plan, source: source, progress: { _ in }) }
        await #expect(throws: HelperFailure.planMismatch) { try await executor.verify(plan, source: source) }
        await #expect(throws: HelperFailure.planMismatch) { try await executor.eject(plan) }
        try await executor.release(plan)
        #expect(await !executor.hasRetainedResources())
        #expect(try Data(contentsOf: files.targetURL) == data)
    }
}
