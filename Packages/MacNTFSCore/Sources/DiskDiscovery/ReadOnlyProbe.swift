#if os(macOS)
import Darwin
import DiskArbitration
#endif

import DiskDomain
import Foundation
#if os(macOS)
import IOKit
import NativeDeviceIO

/// Runs synchronous OS inspection on its own serial dispatch executor, never a Swift cooperative thread.
final class DiscoveryExecutor: SerialExecutor {
    let queue = DispatchQueue(label: "local.macntfs.discovery.io", qos: .utility)

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedSerialExecutor()
        queue.async { job.runSynchronously(on: executor) }
    }
}
#endif

enum ProbeError: Error, Sendable, Equatable {
    case unavailable, cancelled, timedOut, excessiveOutput, commandFailed(Int32), malformedPropertyList
}

#if os(macOS)
/// Closed read-only command vocabulary. There is deliberately no executable/argument injection surface.
enum InspectionCommand {
    case disks, apfs, info(String), backupDestinations, backupStatus, images

    var invocation: (String, [String]) {
        switch self {
        case .disks: ("/usr/sbin/diskutil", ["list", "-plist"])
        case .apfs: ("/usr/sbin/diskutil", ["apfs", "list", "-plist"])
        case .info(let name): ("/usr/sbin/diskutil", ["info", "-plist", name])
        case .backupDestinations: ("/usr/bin/tmutil", ["destinationinfo", "-X"])
        case .backupStatus: ("/usr/bin/tmutil", ["status", "-X"])
        case .images: ("/usr/bin/hdiutil", ["info", "-plist"])
        }
    }

    func read(until deadline: ContinuousClock.Instant) throws -> Data {
        if case .info(let name) = self, !DiscoveryParser.isBSDName(name) { throw ProbeError.unavailable }
        let (path, arguments) = invocation
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        return try InspectionProcessReader.read(process, until: deadline)
    }
}

/// Internal pipe/child lifetime boundary. Production callers use only InspectionCommand's closed vocabulary.
/// This reader must never supervise a formatter, mount worker, or other mutating child.
enum InspectionProcessReader {
    static func read(_ process: Process, until deadline: ContinuousClock.Instant) throws -> Data {
        guard !Task.isCancelled else { throw ProbeError.cancelled }
        guard ContinuousClock.now < deadline else { throw ProbeError.timedOut }
        process.environment = ["LC_ALL": "C", "LANG": "C"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        defer { output.fileHandleForWriting.closeFile(); output.fileHandleForReading.closeFile() }
        try process.run()
        output.fileHandleForWriting.closeFile()
        // Every error after launch drains this owned, read-only child before returning.
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        let descriptor = output.fileHandleForReading.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw ProbeError.unavailable
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var reachedEOF = false
        while !reachedEOF || process.isRunning {
            guard !Task.isCancelled else { throw ProbeError.cancelled }
            if ContinuousClock.now >= deadline || data.count > 8 * 1_024 * 1_024 {
                throw data.count > 8 * 1_024 * 1_024 ? ProbeError.excessiveOutput : ProbeError.timedOut
            }
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count > 0 { data.append(contentsOf: buffer.prefix(count)) }
            else if count == 0 { reachedEOF = true }
            else if errno != EAGAIN && errno != EINTR {
                throw ProbeError.unavailable
            }
            if count <= 0 {
                var item = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                _ = poll(&item, 1, 25)
                if reachedEOF && process.isRunning { Thread.sleep(forTimeInterval: 0.01) }
            }
        }
        guard !Task.isCancelled else { throw ProbeError.cancelled }
        // EOF alone is insufficient: the loop also observes isRunning == false. Foundation
        // then permits terminationStatus. A second waitUntilExit needlessly polls this run loop.
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw ProbeError.commandFailed(process.terminationStatus)
        }
        return data
    }
}
#endif

struct MediaObservation: Sendable {
    var registryID: UInt64?
    var wholeBSDName: String?
    var isWhole: Bool?
    var physicalBlockSize: UInt32?
    var sizeBytes: UInt64?
    var baseBytes: UInt64?
    var deviceVendor: String?
    var deviceModel: String?
    var probedFilesystem: FilesystemKind?
    var hasConflictingFilesystemSignatures = false
    // Retain an unconfirmed signature for encryption and contradiction checks only.
    var unconfirmedFilesystem: FilesystemKind?
    var descriptorLogicalSectorSize: UInt32?
    var observedSignature: FilesystemKind? { probedFilesystem ?? unconfirmedFilesystem }

    mutating func record(_ evidence: BoundedFilesystemProbe.Evidence) {
        probedFilesystem = evidence.filesystem
        hasConflictingFilesystemSignatures = evidence.conflicting
        unconfirmedFilesystem = evidence.unconfirmed
        descriptorLogicalSectorSize = evidence.logicalSectorSize
    }
}

/// Fixed-range signature composition. Conflicting recognizable headers never choose a filesystem.
enum BoundedFilesystemProbe {
    struct Evidence: Sendable {
        var filesystem: FilesystemKind?
        var conflicting = false
        var unconfirmed: FilesystemKind?
        var logicalSectorSize: UInt32?
    }

    /// A byte-only classification. Descriptor observations must also check geometry and complete samples.
    static func recognize(prefix: Data?, btrfsSuperblock: Data?, partitionSize: UInt64) -> (filesystem: FilesystemKind?, conflicting: Bool) {
        let matches = signatures(prefix: prefix, btrfsSuperblock: btrfsSuperblock, partitionSize: partitionSize)
        return (matches.count == 1 ? matches[0].kind : nil, matches.count > 1)
    }

    /// Only observed layout, never evidence of volume health, mount eligibility or write access.
    static func observe(prefix: Data?, btrfsSuperblock: Data?, partitionSize: UInt64, logicalSectorSize: UInt32) -> Evidence {
        let matches = signatures(prefix: prefix, btrfsSuperblock: btrfsSuperblock, partitionSize: partitionSize)
        // A sector mismatch cannot turn a collision into a single trusted signature.
        if matches.count > 1 {
            return Evidence(conflicting: true, unconfirmed: matches.contains { $0.kind == .bitlocker } ? .bitlocker : nil,
                            logicalSectorSize: logicalSectorSize)
        }
        guard let match = matches.first else { return Evidence(logicalSectorSize: logicalSectorSize) }
        guard [512, 1024, 2048, 4096].contains(logicalSectorSize),
              partitionSize >= 4096, partitionSize.isMultiple(of: UInt64(logicalSectorSize)),
              prefix?.count == 4096, partitionSize < 65536 + 4096 || btrfsSuperblock?.count == 4096,
              match.unit.accepts(logicalSectorSize) else {
            return Evidence(unconfirmed: match.kind, logicalSectorSize: logicalSectorSize)
        }
        return Evidence(filesystem: match.kind, logicalSectorSize: logicalSectorSize)
    }

    private enum AddressUnit {
        case sector(UInt32), block(UInt32)

        func accepts(_ logical: UInt32) -> Bool {
            switch self {
            case .sector(let bytes): bytes == logical
            case .block(let bytes): bytes.isMultiple(of: logical)
            }
        }
    }

    private static func signatures(prefix: Data?, btrfsSuperblock: Data?, partitionSize: UInt64)
        -> [(kind: FilesystemKind, unit: AddressUnit)] {
        guard partitionSize > 0 else { return [] }
        var matches: [(FilesystemKind, AddressUnit)] = []
        if let prefix, prefix.count == 4096 {
            let boot = prefix.prefix(512)
            if let fat = FATBootSectorProbe.inspect(boot, partitionSizeBytes: partitionSize) {
                matches.append((fat.filesystemKind, .sector(fat.bytesPerSector)))
            }
            if let ext = LinuxSuperblockProbe.inspectExt(prefix.dropFirst(1024).prefix(1024), partitionSize: partitionSize) {
                matches.append((ext.kind, .block(ext.blockSize)))
            }
            if let sector = BitLockerBootSectorProbe.sectorSizeIfRecognized(prefix, partitionSize: partitionSize) {
                matches.append((.bitlocker, .sector(sector)))
            }
            if let ntfs = NTFSBootSectorProbe.inspect(boot, partitionSizeBytes: partitionSize) {
                matches.append((.ntfs, .sector(UInt32(ntfs.bytesPerSector))))
            }
        }
        if let btrfsSuperblock,
           let sector = LinuxSuperblockProbe.btrfsSectorSize(btrfsSuperblock, partitionSize: partitionSize) {
            matches.append((.btrfs, .block(sector)))
        }
        return matches
    }
}

struct ObservedImageBacking: Sendable {
    var entityBSDNames: [String]
    var backingBSDName: String?
}

struct ObservedMount: Sendable, Equatable {
    var bsdName: String
    var path: String
    var filesystemID: String
    var readOnly: Bool
    var owner: UInt32
    var freeBytes: UInt64?

    /// Treat an incomplete local observation as unavailable. Substituting a
    /// replacement character or dropping a mounted device could select a
    /// different path or misrepresent a mounted partition as unmounted.
    static func absolutePath(_ bytes: some Collection<UInt8>) throws -> String {
        guard bytes.first == UInt8(ascii: "/"), let end = bytes.firstIndex(of: 0),
              let path = String(validating: bytes[..<end], as: UTF8.self) else { throw ProbeError.unavailable }
        return path
    }

    static func deviceName(_ bytes: some Collection<UInt8>) throws -> String? {
        guard bytes.starts(with: "/dev/".utf8) else { return nil }
        let source = try absolutePath(bytes)
        let name = String(source.unicodeScalars.dropFirst(5))
        guard name.utf8.starts(with: "disk".utf8) else { return nil }
        guard DiscoveryParser.isBSDName(name) else { throw ProbeError.unavailable }
        return name
    }
}

struct ProbeResult: Sendable {
    var records: [DiscoveredDisk]
    var protectionComplete: Bool
    var diagnostics: [String]
    var observationsCurrent = true

    static func failed(_ description: String) -> Self {
        .init(records: [], protectionComplete: false, diagnostics: [description], observationsCurrent: false)
    }
}

protocol CatalogProbe: Sendable {
    func read() async -> ProbeResult
    func readHeader(_ request: BootInspectionRequest) async -> InspectedBootHeader?
}

extension CatalogProbe {
    func readHeader(_ request: BootInspectionRequest) async -> InspectedBootHeader? { nil }
}

#if os(macOS)
actor ReadOnlyProbe: CatalogProbe {
    nonisolated let executor = DiscoveryExecutor()
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    func read() -> ProbeResult {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        do {
            let list = try InspectionCommand.disks.read(until: deadline)
            let names = try DiscoveryParser.diskNames(list)
            guard names.count <= 256, let session = DASessionCreate(kCFAllocatorDefault) else {
                return .failed("Disk catalog exceeds limits or Disk Arbitration is unavailable.")
            }
            var details: [String: Data] = [:]
            var media: [String: MediaObservation] = [:]
            for name in names {
                guard !Task.isCancelled else { throw ProbeError.cancelled }
                details[name] = try? InspectionCommand.info(name).read(until: deadline)
                guard !Task.isCancelled else { throw ProbeError.cancelled }
                media[name] = observeMedia(name, session: session)
                if let data = details[name], let info = try? DiscoveryParser.plist(data), let observation = media[name] {
                    let block = observeBlockMetadata(name, media: observation, session: session,
                        probeFilesystem: (info["FilesystemType"] == nil ||
                            (info["FilesystemType"] as? String)?.lowercased() == "bitlocker") &&
                            info["PartitionMapPartition"] as? Bool == true)
                    media[name]?.record(block.signatures)
                    if let physical = block.physicalSector { media[name]?.physicalBlockSize = physical }
                }
            }
            let apfs = try? InspectionCommand.apfs.read(until: deadline)
            let backupDestinations = try? InspectionCommand.backupDestinations.read(until: deadline)
            let backupStatus = try? InspectionCommand.backupStatus.read(until: deadline)
            let images = try? InspectionCommand.images.read(until: deadline)
            guard !Task.isCancelled else { throw ProbeError.cancelled }
            return try DiscoveryParser.parse(
                list: list,
                apfs: apfs,
                details: details,
                backupDestinations: backupDestinations,
                backupStatus: backupStatus,
                media: media,
                mounts: try mounts(),
                imageBackings: images.flatMap {
                    imageBackings($0, internalBSDNames: Set(details.compactMap { name, data in
                        (try? DiscoveryParser.plist(data)["Internal"] as? Bool) == true ? name : nil
                    }))
                },
                backupPreferences: protectedBackupPreferences()
            )
        } catch {
            return .failed("Read-only discovery failed: \(error).")
        }
    }

    func readHeader(_ request: BootInspectionRequest) async -> InspectedBootHeader? {
        guard !Task.isCancelled, let session = DASessionCreate(kCFAllocatorDefault) else { return nil }
        let name = request.partition.bsdName
        return observeBlockMetadata(name, media: observeMedia(name, session: session), session: session,
                                    probeFilesystem: true, inspection: request).header
    }

    private struct BlockMetadata {
        var signatures = BoundedFilesystemProbe.Evidence()
        var physicalSector: UInt32?
        var header: InspectedBootHeader?
    }

    /// Automatic probing stays root-only. For a selected partition an ordinary user
    /// may read only if the OS permits it and current registry observations agree.
    /// Holding the character-device fd pins the kernel minor during the observation.
    private func observeBlockMetadata(_ name: String, media: MediaObservation, session: DASession,
                                      probeFilesystem: Bool, inspection: BootInspectionRequest? = nil) -> BlockMetadata {
        let absent = BlockMetadata()
        func matchesSelection(_ observed: MediaObservation) -> Bool {
            guard let inspection else { return geteuid() == 0 }
            return name == inspection.partition.bsdName &&
                inspection.matches(partition: observed, whole: observeMedia(inspection.parent.bsdName, session: session))
        }
        guard !Task.isCancelled, DiscoveryParser.isBSDName(name), let expectedID = media.registryID,
              let size = media.sizeBytes, size >= 512, matchesSelection(media) else { return absent }
        let path = "/dev/r" + name
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return absent }
        defer { close(descriptor) }
        var opened = stat()
        var current = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_mode & S_IFMT == S_IFCHR,
              lstat(path, &current) == 0, current.st_mode & S_IFMT == S_IFCHR,
              opened.st_dev == current.st_dev, opened.st_rdev == current.st_rdev else { return absent }
        let before = observeMedia(name, session: session)
        guard matchesSelection(before), before.registryID == expectedID, before.sizeBytes == size,
              before.wholeBSDName == media.wholeBSDName else { return absent }
        var logical: UInt32 = 0, physical: UInt32 = 0, blocks: UInt64 = 0
        let status = MacNTFSReadDeviceGeometry(descriptor, &logical, &physical, &blocks)
        let (sizeFromIOCTL, overflow) = blocks.multipliedReportingOverflow(by: UInt64(logical))
        let qualifiedPhysical: UInt32? = status == 0 && !overflow && sizeFromIOCTL == size
            && [512, 1024, 2048, 4096].contains(logical) && [512, 1024, 2048, 4096].contains(physical)
            && physical >= logical && physical % logical == 0 ? physical : nil
        var result = BlockMetadata(physicalSector: qualifiedPhysical)
        // A named filesystem or a whole disk still has independent descriptor geometry.
        if qualifiedPhysical != nil { result.signatures.logicalSectorSize = logical }
        if let inspection {
            guard qualifiedPhysical != nil, inspection.accepts(logical: logical, physical: physical)
            else { return absent }
        }
        if probeFilesystem, media.isWhole == false, qualifiedPhysical != nil {
            // Raw-device reads obey the actual logical-sector alignment. Only fixed bounded
            // ranges are read; malformed metadata never controls an offset or allocation.
            func sample(_ offset: Int, _ count: Int) -> Data? {
                guard !Task.isCancelled, offset >= 0, count > 0, UInt64(offset) <= size,
                      UInt64(count) <= size - UInt64(offset) else { return nil }
                var buffer = [UInt8](repeating: 0, count: count)
                guard pread(descriptor, &buffer, count, off_t(offset)) == count else { return nil }
                return Data(buffer)
            }
            if let inspection {
                result.header = inspection.inspect(read: sample)
            } else {
                result.signatures = BoundedFilesystemProbe.observe(
                    prefix: sample(0, 4096), btrfsSuperblock: sample(65536, 4096),
                    partitionSize: size, logicalSectorSize: logical)
            }
        }
        let after = observeMedia(name, session: session)
        guard !Task.isCancelled, matchesSelection(after), after.registryID == expectedID, after.sizeBytes == size,
              after.wholeBSDName == media.wholeBSDName,
              lstat(path, &current) == 0, current.st_mode & S_IFMT == S_IFCHR, opened.st_dev == current.st_dev,
              opened.st_rdev == current.st_rdev else { return absent }
        return result
    }

    /// Only currently attached images are inspected; arbitrary offline image files are not scanned.
    private func imageBackings(_ data: Data, internalBSDNames: Set<String>) -> [ObservedImageBacking]? {
        guard let object = try? DiscoveryParser.plist(data), let images = object["images"] as? [[String: Any]],
              images.count <= 256 else { return nil }
        var results: [ObservedImageBacking] = []
        for image in images {
            guard let entities = image["system-entities"] as? [[String: Any]], entities.count <= 256 else { return nil }
            let names = entities.compactMap { $0["dev-entry"] as? String }.compactMap { path -> String? in
                guard path.hasPrefix("/dev/") else { return nil }
                let name = String(path.dropFirst(5))
                return DiscoveryParser.isBSDName(name) ? name : nil
            }
            guard !names.isEmpty else { return nil }
            var backingName: String?
            if let path = image["image-path"] as? String { backingName = protectedImageBacking(path) }
            if let observed = backingName, !internalBSDNames.contains(observed) { backingName = nil }
            results.append(.init(entityBSDNames: names, backingBSDName: backingName))
        }
        return results
    }

    /// hdiutil's image-path is a locator, not a retained vnode identity. User-writable paths
    /// can be renamed/replaced after attachment and therefore never establish backing ancestry.
    /// The current qualified subset is Apple's protected system-asset namespace, checked
    /// component-by-component with retained descriptors, no symlinks, and no ACL write grants.
    /// Root/system software is trusted here, as at the protected provider-installation boundary.
    private func protectedImageBacking(_ path: String) -> String? {
        guard path.hasPrefix("/System/Library/AssetsV2/"), path.utf8.count <= 4096, !path.utf8.contains(0) else { return nil }
        let components = path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard !components.isEmpty, components.count <= 64,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard protectedMetadata(descriptor, directory: true) else { return nil }
        // Apple's asset-download service owns installed asset contents on this host. Resolve
        // its dedicated system account instead of hard-coding a numeric UID or trusting any owner.
        var account = passwd()
        var accountPointer: UnsafeMutablePointer<passwd>?
        var accountBuffer = [CChar](repeating: 0, count: 16_384)
        let accountStatus = getpwnam_r("_nsurlsessiond", &account, &accountBuffer, accountBuffer.count, &accountPointer)
        let assetOwner: uid_t? = accountStatus == 0 && accountPointer != nil && account.pw_uid > 0 && account.pw_uid < 500
            ? account.pw_uid : nil
        for (index, component) in components.enumerated() {
            let isDirectory = index != components.count - 1
            let next = openat(descriptor, String(component), O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (isDirectory ? O_DIRECTORY : 0))
            guard next >= 0 else { return nil }
            close(descriptor); descriptor = next
            guard protectedMetadata(descriptor, directory: isDirectory, assetOwner: index >= 4 ? assetOwner : nil) else { return nil }
        }
        var observation = statfs()
        guard fstatfs(descriptor, &observation) == 0 else { return nil }
        return try? withUnsafeBytes(of: observation.f_mntfromname) { try ObservedMount.deviceName($0) }
    }

    private func protectedMetadata(_ descriptor: Int32, directory: Bool, assetOwner: uid_t? = nil) -> Bool {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_uid == 0 || metadata.st_uid == assetOwner,
              metadata.st_mode & 0o022 == 0,
              metadata.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else { return false }
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        return acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1 && entry == nil
    }

    /// Host-qualified supplemental Time Machine schema, not a portable API or ID/UUID guess.
    /// Unknown builds, metadata, permissions, or schema fall back to unresolved protection.
    private func protectedBackupPreferences() -> Data? {
        var build = [CChar](repeating: 0, count: 64)
        var buildLength = build.count
        guard sysctlbyname("kern.osversion", &build, &buildLength, nil, 0) == 0 else { return nil }
        let observedBuild = String(decoding: build.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        // Rechecked protected schema 6 / destination 23 and tmutil ID correlation on both builds.
        guard ["26A428", "26B5091g"].contains(observedBuild) else { return nil }
        let components = ["Library", "Preferences", "com.apple.TimeMachine.plist"]
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard protectedMetadata(descriptor, directory: true) else { return nil }
        for (index, component) in components.enumerated() {
            let directory = index < components.count - 1
            let next = openat(descriptor, component, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (directory ? O_DIRECTORY : 0))
            guard next >= 0 else { return nil }
            close(descriptor); descriptor = next
            guard protectedMetadata(descriptor, directory: directory) else { return nil }
        }
        var before = stat()
        guard fstat(descriptor, &before) == 0, before.st_size > 0, before.st_size <= 1_048_576 else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(before.st_size))
        guard pread(descriptor, &bytes, bytes.count, 0) == bytes.count else { return nil }
        var after = stat()
        guard fstat(descriptor, &after) == 0, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { return nil }
        return Data(bytes)
    }

    private func observeMedia(_ name: String, session: DASession) -> MediaObservation {
        guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, name) else {
            return .init()
        }
        let description = DADiskCopyDescription(disk) as? [String: Any]
        let whole = DADiskCopyWholeDisk(disk)
        let wholeName = whole.flatMap { DADiskGetBSDName($0).map { String(cString: $0) } }
        let media = DADiskCopyIOMedia(disk)
        var entryID: UInt64 = 0
        var physicalSize: UInt32?
        var sizeBytes: UInt64?
        var baseBytes: UInt64?
        if media != IO_OBJECT_NULL {
            defer { IOObjectRelease(media) }
            if IORegistryEntryGetRegistryEntryID(media, &entryID) != KERN_SUCCESS { entryID = 0 }
            sizeBytes = (IORegistryEntryCreateCFProperty(media, "Size" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.uint64Value
            baseBytes = (IORegistryEntryCreateCFProperty(media, "Base" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.uint64Value
            // An absent physical-sector observation stays absent; logical size is not a substitute.
            if let value = IORegistryEntrySearchCFProperty(media, kIOServicePlane, "Physical Block Size" as CFString,
                kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? NSNumber {
                physicalSize = UInt32(exactly: value.uint64Value)
            }
        }
        return .init(registryID: entryID == 0 ? nil : entryID, wholeBSDName: wholeName,
                     isWhole: description?[kDADiskDescriptionMediaWholeKey as String] as? Bool,
                     physicalBlockSize: physicalSize, sizeBytes: sizeBytes, baseBytes: baseBytes,
                     deviceVendor: description?[kDADiskDescriptionDeviceVendorKey as String] as? String,
                     deviceModel: description?[kDADiskDescriptionDeviceModelKey as String] as? String)
    }

    private func mounts() throws -> [ObservedMount] {
        var pointer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&pointer, MNT_NOWAIT)
        guard let pointer else { throw ProbeError.unavailable }
        defer { free(pointer) }
        guard count > 0, count <= 4_096 else { throw ProbeError.unavailable }
        return try UnsafeBufferPointer(start: pointer, count: Int(count)).compactMap { mount in
            guard let name = try withUnsafeBytes(of: mount.f_mntfromname, { try ObservedMount.deviceName($0) })
            else { return nil }
            let path = try withUnsafeBytes(of: mount.f_mntonname) { try ObservedMount.absolutePath($0) }
            let (bytes, overflow) = mount.f_bavail.multipliedReportingOverflow(by: UInt64(mount.f_bsize))
            return ObservedMount(bsdName: name, path: path,
                filesystemID: "\(mount.f_fsid.val.0):\(mount.f_fsid.val.1)",
                readOnly: mount.f_flags & UInt32(MNT_RDONLY) != 0, owner: mount.f_owner,
                freeBytes: overflow ? nil : bytes)
        }
    }
}
#endif
