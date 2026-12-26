import BootMediaKit
import CryptoKit
import Darwin
import DiskDiscovery
import DiskDomain
import FilesystemProviders
import Foundation
import NativeDeviceIO
import OperationContracts

/// Writes only helper-reviewed image ranges through a retained exclusive whole-device lease.
/// The coordinator persists the irreversible boundary before calling `write`.
public actor BootFlashExecutor: BootFlashExecuting {
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.boot-flash", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let observe: @Sendable () async throws -> CatalogSnapshot
    private let arbitration = HelperDiskArbitrationOperations()
    private enum Phase { case preparing, prepared, writing, written, verifying, verified, ejecting, failed }
    private var phase: Phase?
    private var retainedPlan: BootFlashPlan?
    private var retainedSource: BootFlashSource?
    private var whole: NativeDeviceLease?

    public init(observe: @escaping @Sendable () async throws -> CatalogSnapshot) {
        self.observe = observe
    }

    public func validateSource(_ source: BootFlashSource, image: BootImageDescriptor,
                               geometry: DiskGeometry) throws {
        guard GeometryPolicy.validate(geometry).isEmpty, geometry.logicalSectorSize == 512,
              source.byteCount == image.logicalByteCount else { throw HelperFailure.planMismatch }
        try source.revalidate()
        try BootImageValidator.validate(fd: source.descriptor, descriptor: image,
            targetByteCount: geometry.sizeBytes, logicalSectorSize: geometry.logicalSectorSize)
        try source.revalidate()
    }

    public func prepare(_ plan: BootFlashPlan, source: BootFlashSource) async throws {
        guard geteuid() == 0, phase == nil, whole == nil else { throw HelperFailure.operationBusy }
        guard plan.digest == (try plan.canonicalDigest()), plan.expiresAt > Date(),
              plan.helperEpoch == plan.target.helperEpoch else { throw HelperFailure.planMismatch }
        try BootFlashRangeWriter.validateLayout(image: plan.image, targetBytes: plan.geometry.sizeBytes,
                                               trailingClearBytes: plan.trailingClearByteCount)
        try validateSource(source, image: plan.image, geometry: plan.geometry)
        retainedPlan = plan; retainedSource = source; phase = .preparing
        do {
            let initial = try await observe()
            try Self.validateTarget(plan, catalog: initial, requireUnmounted: false)
            try Self.requireSeparateSource(source, plan: plan, catalog: initial)
            whole = try NativeDeviceLease(identity: plan.target, geometry: plan.geometry,
                                          role: .wholeDisk, access: .readOnlyIdentityPin)
            switch await arbitration.unmountWhole(plan.target) {
            case .unmounted: break
            case .identityChanged: throw HelperFailure.targetChanged
            case .refused, .outcomeUnknown: throw HelperFailure.operationBusy
            }
            try whole?.revalidate(); try source.revalidate()
            let current = try await observe()
            try Self.validateTarget(plan, catalog: current, requireUnmounted: true)
            try Self.requireSeparateSource(source, plan: plan, catalog: current)
            // Exclusive whole access can retire partition nodes. Validate all
            // affected descendants before acquiring it, then independently
            // rebind the exclusive lease to the same attachment and geometry.
            whole?.close(); whole = nil
            whole = try NativeDeviceLease(identity: plan.target, geometry: plan.geometry,
                                          role: .wholeDisk, access: .exclusiveMutation)
            try whole?.revalidate(); try source.revalidate()
            phase = .prepared
        } catch {
            phase = .failed
            throw error
        }
    }

    public func write(_ plan: BootFlashPlan, source: BootFlashSource,
                      progress: @escaping @Sendable (UInt64) async -> Void) async throws {
        guard retainedPlan == plan, retainedSource === source, phase == .prepared,
              let lease = whole, lease.access == .exclusiveMutation else { throw HelperFailure.planMismatch }
        phase = .writing
        do {
            try lease.revalidate()
            try validateSource(source, image: plan.image, geometry: plan.geometry)
            // Source hashing may take time; recheck the review deadline at the actual write boundary.
            guard plan.expiresAt > Date() else { throw HelperFailure.planExpired }
            let descriptor = try lease.duplicateDescriptor()
            defer { Darwin.close(descriptor) }
            let writer = try BootFlashRangeWriter(source: source.descriptor, target: descriptor,
                image: plan.image, targetBytes: plan.geometry.sizeBytes,
                trailingClearBytes: plan.trailingClearByteCount)
            // Cancellation after the durable write boundary cannot replay or
            // interrupt this raw copy. Identity/I/O failures still stop it.
            while let completed = try writer.step(revalidate: {
                try source.revalidate(); try lease.revalidate()
            }) {
                await progress(completed)
            }
            try Self.synchronize(descriptor)
            try source.revalidate(); try lease.revalidate()
            phase = .written
        } catch {
            phase = .failed
            throw error
        }
    }

    public func verify(_ plan: BootFlashPlan, source: BootFlashSource) throws {
        guard retainedPlan == plan, retainedSource === source, phase == .written,
              let lease = whole else { throw HelperFailure.planMismatch }
        phase = .verifying
        do {
            let descriptor = try lease.duplicateDescriptor()
            defer { Darwin.close(descriptor) }
            try Self.synchronize(descriptor)
            try BootFlashRangeWriter.verify(target: descriptor, image: plan.image,
                targetBytes: plan.geometry.sizeBytes, trailingClearBytes: plan.trailingClearByteCount,
                revalidate: { try source.revalidate(); try lease.revalidate() })
            phase = .verified
        } catch {
            phase = .failed
            throw error
        }
    }

    public func eject(_ plan: BootFlashPlan) throws {
        guard retainedPlan == plan, phase == .verified, let lease = whole else {
            throw HelperFailure.planMismatch
        }
        phase = .ejecting
        do {
            let descriptor = try lease.duplicateDescriptor()
            do { try Self.synchronize(descriptor) }
            catch { Darwin.close(descriptor); throw error }
            Darwin.close(descriptor)
            try lease.ejectAndClose()
            whole = nil; retainedSource = nil; retainedPlan = nil; phase = nil
        } catch {
            // The consuming lease remains closed after an eject failure. Never
            // reopen a BSD locator or retry ejection from this uncertain state.
            phase = .failed
            throw error
        }
    }

    public func release(_ plan: BootFlashPlan) async throws {
        guard retainedPlan == plan else {
            if retainedPlan == nil { return }
            throw HelperFailure.planMismatch
        }
        guard phase != .preparing, phase != .writing, phase != .verifying, phase != .ejecting,
              !(await arbitration.hasPendingOSRequest()) else { throw HelperFailure.operationBusy }
        whole?.close(); whole = nil; retainedSource = nil; retainedPlan = nil; phase = nil
    }

    public func hasRetainedResources() -> Bool { retainedPlan != nil || whole != nil || retainedSource != nil }

    private static func synchronize(_ descriptor: Int32) throws {
        guard fsync(descriptor) == 0 else { throw BootMediaError.fileIO }
        guard MacNTFSSynchronizeDevice(descriptor) == 0 else { throw BootMediaError.fileIO }
    }

    static func validateTarget(_ plan: BootFlashPlan, catalog: CatalogSnapshot,
                               requireUnmounted: Bool) throws {
        let decision = EligibilityPolicy.evaluate(target: plan.target, scope: .wholeDisk, in: catalog)
        guard catalog.observationsCurrent, catalog.protectionComplete,
              decision.isEligible, let disk = catalog.disk(id: plan.target.attachmentID),
              disk.kind == .physical, disk.identity == plan.target, disk.geometry == plan.geometry,
              GeometryPolicy.validate(plan.geometry).isEmpty, plan.geometry.logicalSectorSize == 512,
              Set(decision.affectedIdentities) == Set(plan.affectedIdentities),
              Set(plan.affectedIdentities).count == plan.affectedIdentities.count,
              plan.affectedIdentities.contains(plan.target) else { throw HelperFailure.targetChanged }
        if requireUnmounted {
            guard plan.affectedIdentities.allSatisfy({ identity in
                catalog.disk(id: identity.attachmentID)?.volume?.mount == nil
            }) else { throw HelperFailure.operationBusy }
        } else {
            guard catalog.revision == plan.topologyRevision else { throw HelperFailure.targetChanged }
        }
    }

    static func requireSeparateSource(_ source: BootFlashSource, plan: BootFlashPlan,
                                      catalog: CatalogSnapshot) throws {
        try source.revalidate()
        var filesystem = statfs()
        guard fstatfs(source.descriptor, &filesystem) == 0 else { throw BootMediaError.fileIO }
        let sourceID = "\(filesystem.f_fsid.val.0):\(filesystem.f_fsid.val.1)"
        guard !plan.affectedIdentities.contains(where: { identity in
            catalog.disk(id: identity.attachmentID)?.volume?.mount?.filesystemID == sourceID
        }) else { throw HelperFailure.planMismatch }
    }
}

/// Internal bounded byte engine. Tests use only newly owned regular descriptors;
/// production obtains the destination exclusively from NativeDeviceLease.
final class BootFlashRangeWriter {
    static let chunkBytes = 4 * 1_024 * 1_024
    private let source: Int32, target: Int32
    private let image: BootImageDescriptor
    private let targetBytes: UInt64, trailingClearBytes: UInt64
    private var rangeIndex = 0
    private var rangeDone: UInt64 = 0, cleared: UInt64 = 0, completed: UInt64 = 0
    private var hasher = SHA256()
    private var failed = false

    init(source: Int32, target: Int32, image: BootImageDescriptor,
         targetBytes: UInt64, trailingClearBytes: UInt64) throws {
        try Self.validateLayout(image: image, targetBytes: targetBytes, trailingClearBytes: trailingClearBytes)
        guard source != target, fcntl(source, F_GETFL) & O_ACCMODE == O_RDONLY,
              fcntl(target, F_GETFL) & O_ACCMODE == O_RDWR else { throw BootMediaError.fileIO }
        var sourceStat = stat(), targetStat = stat()
        guard fstat(source, &sourceStat) == 0, fstat(target, &targetStat) == 0,
              sourceStat.st_mode & S_IFMT == S_IFREG, sourceStat.st_size == image.logicalByteCount,
              sourceStat.st_dev != targetStat.st_dev || sourceStat.st_ino != targetStat.st_ino,
              targetStat.st_mode & S_IFMT != S_IFREG || targetStat.st_size == targetBytes else {
            throw BootMediaError.fileIO
        }
        self.source = source; self.target = target; self.image = image
        self.targetBytes = targetBytes; self.trailingClearBytes = trailingClearBytes
    }

    static func validateLayout(image: BootImageDescriptor, targetBytes: UInt64,
                               trailingClearBytes: UInt64) throws {
        try image.validate()
        guard targetBytes >= image.logicalByteCount, targetBytes <= UInt64(Int64.max),
              targetBytes % 512 == 0 else { throw BootMediaError.invalidLayout }
        let expected = image.expectedTrailingClearByteCount(targetBytes: targetBytes)
        guard trailingClearBytes == expected,
              !image.kind.requiresExactTargetCapacity || targetBytes == image.logicalByteCount else {
            throw BootMediaError.invalidLayout
        }
    }

    func step(revalidate: () throws -> Void) throws -> UInt64? {
        guard !failed else { throw BootMediaError.fileIO }
        do { return try copyNext(revalidate: revalidate) }
        catch { failed = true; throw error }
    }

    private func copyNext(revalidate: () throws -> Void) throws -> UInt64? {
        try revalidate()
        if rangeIndex < image.ranges.count {
            let range = image.ranges[rangeIndex]
            let count = Int(min(UInt64(Self.chunkBytes), range.byteCount-rangeDone))
            let offset = range.offset+rangeDone
            let data = try Self.read(source, offset: offset, count: count, limit: image.logicalByteCount)
            try revalidate()
            try Self.write(target, offset: offset, data: data, limit: targetBytes)
            data.withUnsafeBytes { raw in hasher.update(bufferPointer: raw) }
            rangeDone += UInt64(count); completed += UInt64(count)
            try revalidate()
            if rangeDone == range.byteCount {
                guard Self.digest(hasher) == range.sha256 else { throw BootMediaError.sourceChanged }
                rangeIndex += 1; rangeDone = 0; hasher = SHA256()
            }
            return completed
        }
        if cleared < trailingClearBytes {
            let count = Int(min(UInt64(Self.chunkBytes), trailingClearBytes-cleared))
            try Self.write(target, offset: targetBytes-trailingClearBytes+cleared,
                           data: Data(repeating: 0, count: count), limit: targetBytes)
            cleared += UInt64(count); completed += UInt64(count)
            try revalidate()
            return completed
        }
        return nil
    }

    static func verify(target: Int32, image: BootImageDescriptor, targetBytes: UInt64,
                       trailingClearBytes: UInt64, revalidate: () throws -> Void) throws {
        try validateLayout(image: image, targetBytes: targetBytes, trailingClearBytes: trailingClearBytes)
        for range in image.ranges {
            var hasher = SHA256(), done: UInt64 = 0
            while done < range.byteCount {
                try revalidate()
                let count = Int(min(UInt64(chunkBytes), range.byteCount-done))
                let chunk = try read(target, offset: range.offset+done, count: count, limit: targetBytes)
                chunk.withUnsafeBytes { raw in hasher.update(bufferPointer: raw) }
                done += UInt64(count)
            }
            guard digest(hasher) == range.sha256 else { throw BootMediaError.fileIO }
        }
        if trailingClearBytes > 0 {
            try revalidate()
            let data = try read(target, offset: targetBytes-trailingClearBytes,
                                count: Int(trailingClearBytes), limit: targetBytes)
            let isZero = data.withUnsafeBytes { raw -> Bool in
                let wordCount = raw.count / 8
                let words = raw.bindMemory(to: UInt64.self)
                for i in 0..<wordCount {
                    if words[i] != 0 { return false }
                }
                for i in (wordCount * 8)..<raw.count {
                    if raw[i] != 0 { return false }
                }
                return true
            }
            guard isZero else { throw BootMediaError.fileIO }
        }
        try revalidate()
    }

    private static func digest(_ hasher: SHA256) -> String {
        hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func read(_ fd: Int32, offset: UInt64, count: Int, limit: UInt64) throws -> Data {
        guard count > 0, count <= chunkBytes, offset <= limit, UInt64(count) <= limit-offset,
              limit <= UInt64(Int64.max) else { throw BootMediaError.invalidLayout }
        var data = Data(count: count), done = 0
        try data.withUnsafeMutableBytes { buffer in
            while done < count {
                let read = pread(fd, buffer.baseAddress!.advanced(by: done), count-done, off_t(offset)+off_t(done))
                if read < 0, errno == EINTR { continue }
                guard read > 0 else { throw BootMediaError.fileIO }
                done += read
            }
        }
        return data
    }

    private static func write(_ fd: Int32, offset: UInt64, data: Data, limit: UInt64) throws {
        guard !data.isEmpty, data.count <= chunkBytes, offset <= limit,
              UInt64(data.count) <= limit-offset, limit <= UInt64(Int64.max) else { throw BootMediaError.invalidLayout }
        try data.withUnsafeBytes { buffer in
            var done = 0
            while done < data.count {
                let written = pwrite(fd, buffer.baseAddress!.advanced(by: done), data.count-done, off_t(offset)+off_t(done))
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { throw BootMediaError.fileIO }
                done += written
            }
        }
    }
}
