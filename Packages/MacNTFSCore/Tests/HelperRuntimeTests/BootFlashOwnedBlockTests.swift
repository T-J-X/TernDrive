import BootMediaKit
import CryptoKit
import Darwin
import DiskArbitration
import DiskDomain
import FilesystemProviders
import Foundation
import IOKit
import NativeDeviceIO
import Testing
@testable import HelperRuntime

/// No path/device input exists. This test creates every byte it can mutate.
@Suite("Boot writer owned block qualification", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["TERNDRIVE_BOOT_OWNED_BLOCK_PROOF"] == "1"))
struct BootFlashOwnedBlockTests {
    @Test func ownedBlockWriteReadbackAndConsumingEject() async throws {
        let report: BootBlockProofReport = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue(label: "TernDrive.BootBlockProof", qos: .utility).async {
                continuation.resume(with: Result { try BootBlockProof().run() })
            }
        }
        #expect(report.written && report.verified && report.sourceUnchanged)
        #expect(report.ejected && report.terminationObserved && report.normalCleanup)
    }
}

private struct BootBlockProofReport: Codable, Sendable {
    var directory: String
    var sourceSHA256 = ""
    var sourceSHA256After = ""
    var registryID: UInt64 = 0
    var bsdName = ""
    var targetDevice: Int32 = 0
    var targetInode: UInt64 = 0
    var targetBytes: Int64 = 0
    var attachEvidence = ""
    var lastCommandEvidence = ""
    var written = false, verified = false, sourceUnchanged = false
    var ejected = false, terminationObserved = false, normalCleanup = false
    var physicalDeviceTouched = false
    var stage = "created"
    var failure: String?
}

private final class BootBlockProof {
    static let imageBytes: UInt64 = 512 * 1_024 * 1_024
    private let directory: URL
    private var report: BootBlockProofReport
    private var targetIdentity: stat?
    private var target: URL { directory.appending(path: "owned-target.img") }
    private var source: URL { directory.appending(path: "owned-source.img") }
    private var whole: NativeDeviceLease?

    init() throws {
        guard getuid() >= 501, geteuid() == getuid() else { throw BootMediaError.fileIO }
        var fs = statfs()
        guard statfs("/private/tmp", &fs) == 0,
              UInt64(fs.f_bavail) * UInt64(fs.f_bsize) >= 13 * 1_024 * 1_024 * 1_024 else { throw BootMediaError.insufficientSpace }
        directory = URL(fileURLWithPath: "/private/tmp/TernDriveBootFlashProof-" + UUID().uuidString, isDirectory: true)
        guard mkdir(directory.path, 0o700) == 0 else { throw BootMediaError.fileIO }
        report = .init(directory: directory.path)
        print("Owned boot-writer evidence: \(directory.path)/report.json")
    }

    func run() throws -> BootBlockProofReport {
        defer { whole?.close() }
        do {
            report.stage = "createOwnedImages"
            try createImages()
            let sourceFD = open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard sourceFD >= 0 else { throw BootMediaError.fileIO }
            let pin: BootFlashSource
            do { pin = try BootFlashSource(duplicating: sourceFD, owner: getuid()); close(sourceFD) }
            catch { close(sourceFD); throw error }
            report.sourceSHA256 = try hash(pin.descriptor)
            report.stage = "attachOwnRawImage"
            try saveReport()
            let attachBytes = try command(["attach", "-nomount", "-noverify", "-noautofsck", "-plist",
                                           "-imagekey", "diskimage-class=CRawDiskImage", target.path])
            report.attachEvidence = report.lastCommandEvidence
            try saveReport()
            let attached = try plist(attachBytes)
            let nodes = (attached["system-entities"] as? [[String: Any]] ?? []).compactMap { $0["dev-entry"] as? String }
            guard nodes.count == 1, let locator = nodes.first,
                  locator.range(of: #"^/dev/disk[0-9]+$"#, options: .regularExpression) != nil else { throw BootMediaError.invalidLayout }
            report.bsdName = String(locator.dropFirst(5)); try saveReport()
            try association()
            let identity = try diskImageIdentity(report.bsdName)
            report.registryID = identity.registryEntryID ?? 0
            let geometry = DiskGeometry(sizeBytes: Self.imageBytes, logicalSectorSize: 512, physicalSectorSize: 512)
            whole = try NativeDeviceLease(identity: identity, geometry: geometry, role: .wholeDisk, access: .exclusiveMutation)
            guard let lease = whole else { throw BootMediaError.fileIO }
            let observer = try OwnedMediaTermination(identity: identity)
            var descriptor = try lease.duplicateDescriptor()
            defer { if descriptor >= 0 { close(descriptor) } }
            let image = BootImageDescriptor(kind: .linuxHybrid, logicalByteCount: Self.imageBytes,
                ranges: [.init(offset: 0, byteCount: Self.imageBytes, sha256: report.sourceSHA256)],
                sourceISOHash: report.sourceSHA256)
            // These bytes test the real raw range writer, not ISO/firmware bootability.
            report.stage = "durableFixtureIntentBeforeWrite"
            try durableIntent(identity: identity, digest: report.sourceSHA256)
            try association(); try pin.revalidate(); try lease.revalidate()
            let writer = try BootFlashRangeWriter(source: pin.descriptor, target: descriptor, image: image,
                                                  targetBytes: Self.imageBytes, trailingClearBytes: 0)
            report.stage = "writeThroughExclusiveWholeDescriptor"
            while try writer.step(revalidate: { try pin.revalidate(); try lease.revalidate() }) != nil {}
            report.written = true
            try synchronize(descriptor)
            report.stage = "verifyEveryWrittenByte"
            try BootFlashRangeWriter.verify(target: descriptor, image: image, targetBytes: Self.imageBytes,
                trailingClearBytes: 0, revalidate: { try pin.revalidate(); try lease.revalidate() })
            report.verified = true
            report.sourceSHA256After = try hash(pin.descriptor)
            report.sourceUnchanged = report.sourceSHA256After == report.sourceSHA256
            guard report.sourceUnchanged else { throw BootMediaError.sourceChanged }
            report.stage = "consumeExclusiveWholeLeaseForEject"
            try association(); try synchronize(descriptor)
            close(descriptor); descriptor = -1
            try lease.ejectAndClose()
            report.ejected = true
            for _ in 0..<50 {
                if observer.terminationObserved { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            report.terminationObserved = observer.terminationObserved
            guard report.terminationObserved else { throw BootMediaError.fileIO }
            let images = try plist(command(["info", "-plist"]))["images"] as? [[String: Any]] ?? []
            guard !images.contains(where: { $0["image-path"] as? String == target.path }) else { throw BootMediaError.fileIO }
            report.normalCleanup = true
            report.stage = "complete"
            try saveReport()
            return report
        } catch {
            whole?.close(); whole = nil
            report.failure = String(describing: error)
            // No mutation/eject retry. A failure preserves its exact association and report for inspection.
            try? saveReport()
            throw error
        }
    }

    private func createImages() throws {
        let sourceFD = open(source.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard sourceFD >= 0 else { throw BootMediaError.fileIO }; defer { close(sourceFD) }
        let chunk = Data((0..<(4 * 1_024 * 1_024)).map { UInt8(truncatingIfNeeded: ($0 % 251) + 1) })
        var offset: UInt64 = 0
        while offset < Self.imageBytes {
            try chunk.withUnsafeBytes { bytes in
                guard pwrite(sourceFD, bytes.baseAddress, bytes.count, off_t(offset)) == bytes.count else { throw BootMediaError.fileIO }
            }
            offset += UInt64(chunk.count)
        }
        guard fsync(sourceFD) == 0 else { throw BootMediaError.fileIO }
        let targetFD = open(target.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard targetFD >= 0 else { throw BootMediaError.fileIO }; defer { close(targetFD) }
        guard ftruncate(targetFD, off_t(Self.imageBytes)) == 0, fsync(targetFD) == 0 else { throw BootMediaError.fileIO }
        var metadata = stat(); guard fstat(targetFD, &metadata) == 0 else { throw BootMediaError.fileIO }
        targetIdentity = metadata
        report.targetDevice = metadata.st_dev; report.targetInode = metadata.st_ino; report.targetBytes = metadata.st_size
        try saveReport()
    }

    private func hash(_ fd: Int32) throws -> String {
        var hasher = SHA256(), offset: UInt64 = 0, buffer = [UInt8](repeating: 0, count: 4 * 1_024 * 1_024)
        while offset < Self.imageBytes {
            guard pread(fd, &buffer, buffer.count, off_t(offset)) == buffer.count else { throw BootMediaError.fileIO }
            buffer.withUnsafeBytes { raw in hasher.update(bufferPointer: raw) }; offset += UInt64(buffer.count)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func synchronize(_ fd: Int32) throws {
        guard fsync(fd) == 0, MacNTFSSynchronizeDevice(fd) == 0 else { throw BootMediaError.fileIO }
    }

    private func association() throws {
        guard let original = targetIdentity else { throw BootMediaError.fileIO }
        var current = stat()
        guard lstat(target.path, &current) == 0, current.st_uid == getuid(), current.st_mode & S_IFMT == S_IFREG,
              current.st_nlink == 1, current.st_size == Self.imageBytes,
              current.st_dev == original.st_dev, current.st_ino == original.st_ino else { throw BootMediaError.sourceChanged }
        let images = try plist(command(["info", "-plist"]))["images"] as? [[String: Any]] ?? []
        let matches = images.filter { $0["image-path"] as? String == target.path }
        guard matches.count == 1, (matches[0]["owner-uid"] as? NSNumber)?.uint32Value == getuid(),
              matches[0]["writeable"] as? Bool == true,
              (matches[0]["system-entities"] as? [[String: Any]] ?? []).contains(where: { $0["dev-entry"] as? String == "/dev/" + report.bsdName }) else {
            throw BootMediaError.sourceChanged
        }
    }

    private func diskImageIdentity(_ name: String) throws -> DiskIdentity {
        guard let session = DASessionCreate(kCFAllocatorDefault), let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, name),
              let description = DADiskCopyDescription(disk) as? [String: Any],
              description[kDADiskDescriptionMediaWholeKey as String] as? Bool == true,
              (description[kDADiskDescriptionMediaSizeKey as String] as? NSNumber)?.uint64Value == Self.imageBytes,
              description[kDADiskDescriptionDeviceProtocolKey as String] as? String == "Virtual Interface",
              description[kDADiskDescriptionDeviceModelKey as String] as? String == "Disk Image" else { throw BootMediaError.invalidLayout }
        let media = DADiskCopyIOMedia(disk); guard media != 0 else { throw BootMediaError.fileIO }
        defer { IOObjectRelease(media) }
        var registry: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(media, &registry) == KERN_SUCCESS else { throw BootMediaError.fileIO }
        return .init(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: name, registryEntryID: registry)
    }

    private func durableIntent(identity: DiskIdentity, digest: String) throws {
        let bytes = try JSONSerialization.data(withJSONObject: ["schema": 1, "scope": "only-generated-512MiB-owned-image",
            "registryID": identity.registryEntryID ?? 0, "sourceSHA256": digest, "targetInode": targetIdentity?.st_ino ?? 0,
            "firstWrite": "BootFlashRangeWriter.step", "physicalDeviceTouched": false], options: [.sortedKeys])
        let fd = open(directory.appending(path: "intent.json").path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BootMediaError.fileIO }; defer { close(fd) }
        try bytes.withUnsafeBytes { guard write(fd, $0.baseAddress, $0.count) == $0.count else { throw BootMediaError.fileIO } }
        guard fsync(fd) == 0 else { throw BootMediaError.fileIO }
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw BootMediaError.fileIO }; defer { close(parent) }
        guard fsync(parent) == 0 else { throw BootMediaError.fileIO }
    }

    private func saveReport() throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(report).write(to: directory.appending(path: "report.json"), options: .atomic)
    }

    private func plist(_ data: Data) throws -> [String: Any] {
        guard let value = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { throw BootMediaError.fileIO }
        return value
    }

    private func command(_ arguments: [String]) throws -> Data {
        let log = directory.appending(path: UUID().uuidString + ".plist")
        let fd = open(log.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BootMediaError.fileIO }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        report.lastCommandEvidence = log.lastPathComponent
        try saveReport()
        let child = Process(); child.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        child.arguments = arguments; child.environment = ["LC_ALL": "C", "LANG": "C"]
        child.standardInput = FileHandle.nullDevice; child.standardOutput = handle; child.standardError = FileHandle.nullDevice
        try child.run(); child.waitUntilExit(); try handle.close()
        guard child.terminationStatus == 0 else { throw BootMediaError.processFailed }
        let metadata = try FileManager.default.attributesOfItem(atPath: log.path)
        guard (metadata[.size] as? NSNumber)?.uint64Value ?? UInt64.max <= 8 * 1_024 * 1_024 else { throw BootMediaError.fileIO }
        return try Data(contentsOf: log)
    }
}
