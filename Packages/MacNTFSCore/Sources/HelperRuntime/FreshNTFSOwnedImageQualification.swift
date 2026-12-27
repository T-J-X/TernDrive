import Darwin
import DiskArbitration
import DiskDomain
import FilesystemProviders
import Foundation
import IOKit
import OperationContracts

/// Internal opt-in qualification: creates its own root-owned fixture and accepts no device/path input.
public actor FreshNTFSOwnedImageQualification {
    private nonisolated let worker = DispatchSerialQueue(label: "personal.macntfs.owned-image-qualification", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { worker.asUnownedSerialExecutor() }
    private let configuration: FreshNTFSConfiguration
    private let existingProvider: ExistingMountProviderConfiguration?
    private let tools = InheritedDeviceToolRunner()
    private let mountWorker = FreshNTFSMountWorker()
    private var running = false
    // An uncertain child owns these resources until a separate, explicit reconciliation.
    // Returning a failed report must never release the storage beneath a live worker.
    private struct RetainedFixture {
        var whole: NativeDeviceLease?
        let partition: NativeDeviceLease?
        let imageDescriptor: Int32
        let image: URL
        let directory: URL
        let fileIdentity: stat
        let attachment: DiskIdentity?
        let nonce: String
        var status: FreshNTFSMountStatus?
    }
    private var retainedFixture: RetainedFixture?
    public init(configuration: FreshNTFSConfiguration, existingProvider: ExistingMountProviderConfiguration? = nil) {
        self.configuration = configuration
        self.existingProvider = existingProvider
    }

    public func run(userID: UInt32) async throws -> Data {
        guard configuration.hostIsQualified else { throw HelperFailure.providerUnqualified }
        guard geteuid() == 0, userID >= 501, !running, retainedFixture == nil else { throw HelperToolError.untrustedExecutable }
        running = true
        defer { running = false }
        try await mountWorker.validateInstallation()
        if let existingProvider {
            guard existingProvider.backend == .ntfsReadWrite,
                  !existingProvider.requiresIndependentReadOnlyDescriptor else { throw HelperFailure.providerUnqualified }
            try await mountWorker.validateExistingInstallation(existingProvider)
        }
        let base = "/Library/Application Support/TernDrive"
        let parentFD = open(base, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parentFD >= 0 else { throw HelperToolError.untrustedExecutable }
        defer { close(parentFD) }
        var root = stat()
        guard fstat(parentFD, &root) == 0, root.st_uid == 0, root.st_mode & 0o022 == 0 else { throw HelperToolError.untrustedExecutable }
        try noExtendedACL(parentFD)
        if mkdirat(parentFD, "Qualification", 0o700) != 0, errno != EEXIST { throw HelperToolError.systemCall(errno) }
        let qualificationFD = openat(parentFD, "Qualification", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard qualificationFD >= 0 else { throw HelperToolError.untrustedExecutable }
        defer { close(qualificationFD) }
        guard fstat(qualificationFD, &root) == 0, root.st_uid == 0, root.st_mode & 0o777 == 0o700 else { throw HelperToolError.untrustedExecutable }
        try noExtendedACL(qualificationFD)
        let nonce = UUID().uuidString
        guard mkdirat(qualificationFD, nonce, 0o700) == 0 else { throw HelperToolError.systemCall(errno) }
        let directory = URL(fileURLWithPath: base).appendingPathComponent("Qualification/" + nonce)
        let directoryFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryFD >= 0 else { throw HelperToolError.untrustedExecutable }
        defer { close(directoryFD) }
        try noExtendedACL(directoryFD)
        let image = directory.appendingPathComponent("owned.dmg")
        var stage = "createOwnedFile"
        var whole: NativeDeviceLease?, partition: NativeDeviceLease?
        var attachment: DiskIdentity?
        var imageFD: Int32 = -1
        var fileIdentity = stat()
        var cleanup = false
        var workerMayExist = false
        var workerStatus: FreshNTFSMountStatus?
        var wholeTermination: OwnedMediaTermination?
        var partitionTermination: OwnedMediaTermination?
        var retainedDescriptor: Int32 = -1
        var wholeTerminationWithTerminalDescriptor = false
        var nativeExtendedAttributesObserved = false
        var existingWritableRemountObserved = false
        var existingNativeExtendedAttributesObserved = false
        defer {
            if retainedDescriptor >= 0 { close(retainedDescriptor) }
            if workerMayExist {
                retainedFixture = RetainedFixture(whole: whole, partition: partition, imageDescriptor: imageFD,
                    image: image, directory: directory, fileIdentity: fileIdentity, attachment: attachment,
                    nonce: nonce, status: workerStatus)
            } else {
                partition?.close(); whole?.close()
                if imageFD >= 0 { close(imageFD) }
            }
        }
        do {
            _ = try system(["create", "-size", "512m", "-layout", "GPTSPUD", "-fs", "ExFAT",
                            "-volname", "TernFixture", "-type", "UDIF", image.path], directory: directory)
            imageFD = open(image.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            guard imageFD >= 0, fchmod(imageFD, 0o600) == 0, fstat(imageFD, &fileIdentity) == 0,
                  fileIdentity.st_uid == 0, fileIdentity.st_mode & S_IFMT == S_IFREG, fileIdentity.st_nlink == 1 else {
                throw HelperToolError.untrustedExecutable
            }
            let attached = try plist(system(["attach", "-nomount", "-noverify", "-noautofsck", "-plist", image.path], directory: directory))
            let matches = (attached["system-entities"] as? [[String: Any]] ?? []).filter { $0["content-hint"] as? String == "GUID_partition_scheme" }
            guard matches.count == 1, let locator = matches[0]["dev-entry"] as? String,
                  locator.range(of: #"^/dev/disk[0-9]+\z"#, options: .regularExpression) != nil else { throw HelperToolError.invalidDeviceDescriptor }
            let name = String(locator.dropFirst(5)), epoch = UUID()
            let target = try identity(name, epoch: epoch, whole: true)
            attachment = target
            try association(image: image, original: fileIdentity, device: locator, directory: directory)
            let geometry = DiskGeometry(sizeBytes: 536_870_912, logicalSectorSize: 512, physicalSectorSize: 512)
            let layout = try FreshNTFSPlanning.layout(for: geometry)
            let extent = layout.partitions[0]
            let format = InheritedDeviceCommand.quickFormatNTFS(label: "TernFixture", sectorSize: 512,
                startSector: extent.startBytes / 512, sectorCount: extent.lengthBytes / 512)
            try await tools.validate(format, expectedBinarySHA256: configuration.mkntfsSHA256)
            try await tools.validate(.inspectNTFS, expectedBinarySHA256: configuration.ntfsinfoSHA256)
            try await tools.validate(.inspectGPT, expectedBinarySHA256: configuration.gptSHA256)
            try await mountWorker.validateInstallation()
            whole = try NativeDeviceLease(identity: target, geometry: geometry, role: .wholeDisk, access: .exclusiveMutation)
            guard let writer = whole else { throw HelperToolError.invalidDeviceDescriptor }
            wholeTermination = try OwnedMediaTermination(identity: target)
            stage = "journalCommitted"
            let marker = try JSONSerialization.data(withJSONObject: ["schema": 1, "nonce": nonce,
                "imageInode": fileIdentity.st_ino, "registryID": target.registryEntryID ?? 0,
                "firstDestructiveCall": "fixed GPT descriptor writer", "scope": "this-generated-image-only"])
            let markerFD = openat(directoryFD, "committed.json", O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard markerFD >= 0 else { throw HelperToolError.systemCall(errno) }
            let markerHandle = FileHandle(fileDescriptor: markerFD, closeOnDealloc: true)
            try markerHandle.write(contentsOf: marker)
            try markerHandle.synchronize()
            try markerHandle.close()
            guard fsync(directoryFD) == 0 else { throw HelperToolError.systemCall(errno) }
            stage = "writeFixedGPT"
            try writer.writeFreshGPT(layout)
            stage = "independentGPTInspection"
            _ = try await run(.inspectGPT, lease: writer, digest: configuration.gptSHA256)
            writer.close(); whole = nil
            whole = try NativeDeviceLease(identity: target, geometry: geometry, role: .wholeDisk, access: .readOnlyIdentityPin)
            stage = "partitionReprobe"
            var child: DiskIdentity?
            for _ in 0..<25 {
                if let observed = try? identity(name + "s1", epoch: epoch, whole: false) { child = observed; break }
                try await Task.sleep(for: .milliseconds(200))
            }
            guard let child else { throw HelperToolError.invalidDeviceDescriptor }
            let partitionGeometry = DiskGeometry(sizeBytes: extent.lengthBytes, logicalSectorSize: 512, physicalSectorSize: 512)
            partition = try NativeDeviceLease(identity: child, geometry: partitionGeometry,
                role: .partition(parent: target, extent: extent), access: .exclusiveMutation, nodeKind: .block)
            guard let partition else { throw HelperToolError.invalidDeviceDescriptor }
            partitionTermination = try OwnedMediaTermination(identity: child)
            stage = "formatNTFS"
            try await run(format, lease: partition, digest: configuration.mkntfsSHA256)
            stage = "verifyNTFS"
            let boot = try partition.readBootSector()
            let sectors = (0..<8).reduce(UInt64(0)) { $0 | UInt64(boot[40 + $1]) << (8 * $1) }
            guard Array(boot[3..<11]) == Array("NTFS    ".utf8), sectors == extent.lengthBytes / 512 - 1 else { throw HelperToolError.outputFailure }
            let verification = try await run(.inspectNTFS, lease: partition, digest: configuration.ntfsinfoSHA256)
            let text = String(decoding: verification.standardOutput, as: UTF8.self)
            let fields = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            func field(_ key: String) -> String? {
                let matches = fields.filter { $0.hasPrefix(key + ":") }
                guard matches.count == 1 else { return nil }
                return String(matches[0].dropFirst(key.count + 1)).trimmingCharacters(in: .whitespaces)
            }
            guard field("Volume Flags") == "0x0000", field("Volume Name") == "TernFixture", field("Sector Size") == "512" else {
                throw HelperToolError.outputFailure
            }
            stage = "mountAsAuthenticatedUser"
            let mountDescriptor = try partition.duplicateDescriptor()
            let mounted: FreshNTFSMountStatus
            workerMayExist = true
            do {
                mounted = try await mountWorker.launch(userID: userID, deviceDescriptor: mountDescriptor,
                                                       label: NTFSMountLabel("TernFixture"))
                workerStatus = mounted
                close(mountDescriptor)
            } catch {
                // launch throws only before spawn; after spawn it returns an owned status.
                close(mountDescriptor)
                workerMayExist = false
                throw error
            }
            if mounted.state == .unmounted { workerMayExist = false }
            guard mounted.state == .mountedWritable, mounted.userID == userID,
                  mounted.filesystemID != nil else { throw HelperToolError.outputFailure }
            nativeExtendedAttributesObserved = Self.hasNativeExtendedAttributes(mounted)
            try whole?.revalidate()
            try partition.revalidate()
            stage = "normalUserMountUnmount"
            let unmounted = try await mountWorker.normalUnmount(token: mounted.token)
            workerStatus = unmounted
            guard unmounted.state == .unmounted else { throw HelperToolError.outputFailure }
            workerMayExist = false
            guard let wholeObserver = wholeTermination, let partitionObserver = partitionTermination,
                  !wholeObserver.terminationObserved, !partitionObserver.terminationObserved else {
                throw HelperToolError.outputFailure
            }
            if let existingProvider {
                // This is the same generated fixture after a clean ordinary-user mount/unmount.
                // Exercise the distinct protected launcher and its pre-write existing-volume guard.
                stage = "remountThroughExistingVolumeProvider"
                try whole?.revalidate(); try partition.revalidate()
                let descriptor = try partition.duplicateDescriptor()
                workerMayExist = true
                let remounted: FreshNTFSMountStatus
                do {
                    remounted = try await mountWorker.launchExisting(userID: userID, deviceDescriptor: descriptor,
                        label: NTFSMountLabel("TernFixture"), configuration: existingProvider, operationID: UUID())
                    close(descriptor)
                } catch {
                    close(descriptor); workerMayExist = false; throw error
                }
                workerStatus = remounted
                if remounted.state == .unmounted { workerMayExist = false }
                guard remounted.state == .mountedWritable, remounted.userID == userID,
                      remounted.filesystemID != nil else {
                    throw HelperToolError.outputFailure
                }
                existingWritableRemountObserved = true
                existingNativeExtendedAttributesObserved = Self.hasNativeExtendedAttributes(remounted)
                stage = "normalExistingVolumeUnmount"
                let released = try await mountWorker.normalUnmount(token: remounted.token)
                workerStatus = released
                guard released.state == .unmounted else { throw HelperToolError.outputFailure }
                workerMayExist = false
                try whole?.revalidate(); try partition.revalidate()
            }
            partition.close()
            // Terminal eject uses the retained descriptor, consuming it even on failure.
            stage = "terminalEject"
            try association(image: image, original: fileIdentity, device: locator, directory: directory)
            try whole?.revalidate()
            whole?.close(); whole = nil
            // Match the production terminal transition: an unmounted partition driver can
            // keep a read-pin eject busy, while an exclusive whole open retires that driver.
            whole = try NativeDeviceLease(identity: target, geometry: geometry,
                                          role: .wholeDisk, access: .exclusiveMutation)
            guard let terminal = whole else { throw HelperToolError.invalidDeviceDescriptor }
            retainedDescriptor = try terminal.duplicateDescriptor()
            var retainedIdentity = stat()
            guard fstat(retainedDescriptor, &retainedIdentity) == 0 else { throw HelperToolError.outputFailure }
            try terminal.ejectAndClose()
            // Opening the exclusive whole lease retires the partition driver. Ejection
            // then terminates the whole media while this terminal descriptor stays open.
            // This does not simulate unplugging with the original partition lease held.
            stage = "observeTerminationWithTerminalWholeDescriptor"
            for _ in 0..<50 {
                if wholeObserver.terminationObserved && partitionObserver.terminationObserved { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            var stillRetained = stat()
            wholeTerminationWithTerminalDescriptor = wholeObserver.terminationObserved &&
                fstat(retainedDescriptor, &stillRetained) == 0 &&
                stillRetained.st_dev == retainedIdentity.st_dev &&
                stillRetained.st_ino == retainedIdentity.st_ino &&
                stillRetained.st_rdev == retainedIdentity.st_rdev
            close(retainedDescriptor); retainedDescriptor = -1
            let info = try plist(system(["info", "-plist"], directory: directory))
            guard !(info["images"] as? [[String: Any]] ?? []).contains(where: { $0["image-path"] as? String == image.path }) else { throw HelperToolError.outputFailure }
            guard unlinkat(directoryFD, "owned.dmg", 0) == 0 else { throw HelperToolError.systemCall(errno) }
            cleanup = true
            guard wholeTerminationWithTerminalDescriptor, partitionObserver.terminationObserved else {
                throw HelperToolError.outputFailure
            }
            stage = "verifyNativeExtendedAttributes"
            guard nativeExtendedAttributesObserved,
                  existingProvider == nil || existingNativeExtendedAttributesObserved else { throw HelperToolError.outputFailure }
            stage = "verified"
        } catch {
            return try report(["schema": 1, "passed": false, "stage": stage,
                "fixtureNonce": nonce, "physicalDeviceTouched": false, "normalCleanup": cleanup,
                "workerMayExist": workerMayExist, "registryID": attachment?.registryEntryID ?? 0,
                "wholeTerminationObserved": wholeTermination?.terminationObserved ?? false,
                "partitionTerminationObserved": partitionTermination?.terminationObserved ?? false,
                "wholeTerminationWithTerminalDescriptor": wholeTerminationWithTerminalDescriptor,
                "nativeExtendedAttributesObserved": nativeExtendedAttributesObserved,
                "existingWritableRemountObserved": existingWritableRemountObserved,
                "existingNativeExtendedAttributesObserved": existingNativeExtendedAttributesObserved,
                "existingProviderDigest": existingProvider?.build.digest ?? "none",
                "failure": String(String(describing: error).prefix(160))], status: workerStatus)
        }
        return try JSONSerialization.data(withJSONObject: ["schema": 1, "passed": true, "stage": stage,
            "fixtureNonce": nonce, "physicalDeviceTouched": false, "normalCleanup": cleanup,
            "workerMayExist": false, "registryID": attachment?.registryEntryID ?? 0,
            "wholeTerminationObserved": wholeTermination?.terminationObserved ?? false,
            "partitionTerminationObserved": partitionTermination?.terminationObserved ?? false,
            "wholeTerminationWithTerminalDescriptor": wholeTerminationWithTerminalDescriptor,
            "nativeExtendedAttributesObserved": nativeExtendedAttributesObserved,
            "existingWritableRemountObserved": existingWritableRemountObserved,
            "existingNativeExtendedAttributesObserved": existingNativeExtendedAttributesObserved,
            "existingProviderDigest": existingProvider?.build.digest ?? "none",
            "verified": "root-owned-image-GPT-NTFS-user-writable-mount-normal-unmount-worker-exit-exclusive-descriptor-eject-whole-termination-and-partition-retirement"])
    }

    /// Observe the actual mounted capability; still complete normal cleanup before reporting refusal.
    private static func hasNativeExtendedAttributes(_ mounted: FreshNTFSMountStatus) -> Bool {
        func matchesMount(_ filesystem: statfs) -> Bool {
            var path = filesystem.f_mntonname
            var type = filesystem.f_fstypename
            return "\(filesystem.f_fsid.val.0):\(filesystem.f_fsid.val.1)" == mounted.filesystemID
                && filesystem.f_owner == mounted.userID
                && filesystem.f_flags & UInt32(MNT_RDONLY) == 0
                && withUnsafeBytes(of: &path, { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }) == mounted.mountpoint
                && withUnsafeBytes(of: &type, { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }) == "macfuse"
        }
        var before = statfs()
        guard statfs(mounted.mountpoint, &before) == 0, matchesMount(before) else { return false }
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = UInt32(ATTR_VOL_INFO) | UInt32(ATTR_VOL_CAPABILITIES)
        var words = [UInt32](repeating: 0, count: 9)
        let index = Int(VOL_CAPABILITIES_INTERFACES)
        let mask = UInt32(VOL_CAP_INT_EXTENDED_ATTR)
        // A volume-only query uses VFS_GETATTR without opening the owner's FUSE directory as root.
        // The protected token path and retained leases remain owned throughout this observation.
        guard getattrlist(mounted.mountpoint, &attributes, &words,
                          words.count * MemoryLayout<UInt32>.size, UInt32(FSOPT_NOFOLLOW)) == 0,
              words[0] == 36, words[5 + index] & mask != 0, words[1 + index] & mask != 0 else { return false }
        var after = statfs()
        return statfs(mounted.mountpoint, &after) == 0 && matchesMount(after)
    }

    /// Explicit cleanup of this actor's retained fixture; never retries formatting or mounting.
    public func reconcile() async throws -> Data {
        guard geteuid() == 0, !running, var fixture = retainedFixture,
              let token = fixture.status?.token, let target = fixture.attachment else {
            throw HelperToolError.invalidDeviceDescriptor
        }
        running = true
        var cleanup = false
        var workerMayExist = true
        var failure: String?
        defer {
            running = false
            if cleanup { retainedFixture = nil }
            else { retainedFixture = fixture }
        }
        do {
            let status = try await mountWorker.reconcileFailedStartup(token: token)
            fixture.status = status
            guard status.state == .unmounted else { throw HelperToolError.outputFailure }
            workerMayExist = false
            let locator = "/dev/" + target.bsdName
            try association(image: fixture.image, original: fixture.fileIdentity,
                            device: locator, directory: fixture.directory)
            fixture.partition?.close()
            try fixture.whole?.revalidate()
            fixture.whole?.close(); fixture.whole = nil
            let geometry = DiskGeometry(sizeBytes: 536_870_912, logicalSectorSize: 512, physicalSectorSize: 512)
            let terminal = try NativeDeviceLease(identity: target, geometry: geometry,
                role: .wholeDisk, access: .exclusiveMutation)
            // DKIOCEJECT consumes the descriptor on success or failure. Never reuse it.
            try terminal.ejectAndClose()
            let info = try plist(system(["info", "-plist"], directory: fixture.directory))
            guard !(info["images"] as? [[String: Any]] ?? []).contains(where: {
                $0["image-path"] as? String == fixture.image.path
            }) else { throw HelperToolError.outputFailure }
            let directoryFD = open(fixture.directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directoryFD >= 0 else { throw HelperToolError.untrustedExecutable }
            defer { close(directoryFD) }
            try noExtendedACL(directoryFD)
            var directoryInfo = stat(), file = stat()
            guard fstat(directoryFD, &directoryInfo) == 0, directoryInfo.st_uid == 0,
                  directoryInfo.st_mode & 0o777 == 0o700,
                  fstatat(directoryFD, "owned.dmg", &file, AT_SYMLINK_NOFOLLOW) == 0,
                  file.st_dev == fixture.fileIdentity.st_dev, file.st_ino == fixture.fileIdentity.st_ino,
                  file.st_uid == 0, file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1,
                  unlinkat(directoryFD, "owned.dmg", 0) == 0 else { throw HelperToolError.invalidDeviceDescriptor }
            close(fixture.imageDescriptor)
            cleanup = true
        } catch { failure = String(String(describing: error).prefix(160)) }
        var fields: [String: Any] = ["schema": 1, "passed": false, "stage": "reconcileFailedStartup",
            "fixtureNonce": fixture.nonce, "physicalDeviceTouched": false,
            "normalCleanup": cleanup, "workerMayExist": workerMayExist,
            "registryID": target.registryEntryID ?? 0]
        if let failure { fields["failure"] = failure }
        return try report(fields, status: fixture.status)
    }

    private func report(_ fields: [String: Any], status: FreshNTFSMountStatus?) throws -> Data {
        var fields = fields
        if let status {
            fields["workerToken"] = status.token
            fields["workerState"] = String(describing: status.state)
            fields["workerPID"] = status.processID
            fields["workerDiagnostics"] = String(status.diagnostics.prefix(256))
            fields["workerDiagnosticsTruncated"] = status.diagnosticsTruncated || status.diagnostics.count > 256
            if let exitCode = status.exitCode { fields["workerExitCode"] = exitCode }
            if let signal = status.signal { fields["workerSignal"] = signal }
        }
        var encoded = try JSONSerialization.data(withJSONObject: fields)
        if encoded.count > 3000 {
            fields.removeValue(forKey: "workerDiagnostics")
            fields["workerDiagnosticsTruncated"] = true
            encoded = try JSONSerialization.data(withJSONObject: fields)
        }
        guard encoded.count <= 3000 else { throw HelperToolError.outputFailure }
        return encoded
    }

    @discardableResult private func run(_ command: InheritedDeviceCommand, lease: NativeDeviceLease, digest: String) async throws -> HelperToolResult {
        let fd = try lease.duplicateDescriptor()
        defer { close(fd) }
        let result = try await tools.run(command, deviceDescriptor: fd, expectedBinarySHA256: digest)
        guard result.exitCode == 0, result.signal == nil, !result.outputTruncated else { throw HelperToolError.outputFailure }
        try lease.revalidate()
        return result
    }

    private func identity(_ name: String, epoch: UUID, whole: Bool) throws -> DiskIdentity {
        guard let session = DASessionCreate(kCFAllocatorDefault), let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, name),
              let description = DADiskCopyDescription(disk) as? [String: Any],
              description[kDADiskDescriptionMediaWholeKey as String] as? Bool == whole,
              description[kDADiskDescriptionDeviceProtocolKey as String] as? String == "Virtual Interface",
              description[kDADiskDescriptionDeviceModelKey as String] as? String == "Disk Image" else { throw HelperToolError.invalidDeviceDescriptor }
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { throw HelperToolError.invalidDeviceDescriptor }
        defer { IOObjectRelease(media) }
        var registry: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(media, &registry) == KERN_SUCCESS else { throw HelperToolError.invalidDeviceDescriptor }
        return DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1, bsdName: name, registryEntryID: registry)
    }

    private func association(image: URL, original: stat, device: String, directory: URL) throws {
        var current = stat()
        guard lstat(image.path, &current) == 0, current.st_uid == 0, current.st_mode & S_IFMT == S_IFREG,
              current.st_ino == original.st_ino, current.st_dev == original.st_dev, current.st_nlink == 1 else { throw HelperToolError.invalidDeviceDescriptor }
        let info = try plist(system(["info", "-plist"], directory: directory))
        let matches = (info["images"] as? [[String: Any]] ?? []).filter { $0["image-path"] as? String == image.path }
        guard matches.count == 1, (matches[0]["owner-uid"] as? NSNumber)?.uint32Value == 0,
              matches[0]["writeable"] as? Bool == true,
              (matches[0]["system-entities"] as? [[String: Any]] ?? []).contains(where: { $0["dev-entry"] as? String == device }) else {
            throw HelperToolError.invalidDeviceDescriptor
        }
    }

    private func plist(_ data: Data) throws -> [String: Any] {
        guard let value = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { throw HelperToolError.outputFailure }
        return value
    }

    private func noExtendedACL(_ descriptor: Int32) throws {
        if let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            var entry: acl_entry_t?
            guard acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1, entry == nil else {
                throw HelperToolError.untrustedExecutable
            }
        } else if errno != ENOENT { throw HelperToolError.untrustedExecutable }
    }

    private func system(_ arguments: [String], directory: URL) throws -> Data {
        let log = directory.appendingPathComponent(UUID().uuidString + ".log")
        let fd = open(log.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw HelperToolError.systemCall(errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments; process.environment = ["LANG": "C", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = handle; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit(); try handle.close()
        defer { try? FileManager.default.removeItem(at: log) }
        guard process.terminationStatus == 0 else { throw HelperToolError.systemCall(process.terminationStatus) }
        let attributes = try FileManager.default.attributesOfItem(atPath: log.path)
        guard (attributes[.size] as? NSNumber)?.uint64Value ?? UInt64.max <= 8_388_608 else { throw HelperToolError.outputFailure }
        return try Data(contentsOf: log)
    }
}
