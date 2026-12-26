import Darwin
import DiskArbitration
import DiskDomain
import Foundation
import FilesystemProviders
import IOKit
import Testing
@testable import DiskDiscovery

private enum OwnedEjectFixtureError: Error {
    case rootUser, invalidImage, invalidAttachment(String), commandFailed(Int32), oversizedOutput
}

/// The fixture has no initializer accepting a target path, device name, or an existing attachment.
private actor OwnedEjectFixture {
    nonisolated let executor = DiscoveryExecutor()
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }
    private let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("macntfs-da-eject-" + UUID().uuidString, isDirectory: true)
    private var image: URL?
    private var fileDescriptor: Int32 = -1
    private var inode: ino_t = 0
    private var fileDevice: dev_t = 0
    private var identity: DiskIdentity?
    private var observedVolumeIdentity: DiskIdentity?

    deinit { if fileDescriptor >= 0 { close(fileDescriptor) } }

    func create() throws -> DiskIdentity {
        guard geteuid() != 0 else { throw OwnedEjectFixtureError.rootUser }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let image = directory.appendingPathComponent(UUID().uuidString + ".dmg")
        self.image = image
        // hdiutil formats only this newly generated FILE; no destructive /dev/diskN command exists here.
        _ = try run("/usr/bin/hdiutil", ["create", "-size", "512m", "-layout", "GPTSPUD", "-fs", "ExFAT",
                                          "-volname", "DAEJECT", "-type", "UDIF", image.path])
        fileDescriptor = open(image.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        var status = stat()
        guard fileDescriptor >= 0, fchmod(fileDescriptor, 0o600) == 0, fstat(fileDescriptor, &status) == 0 else { throw OwnedEjectFixtureError.invalidImage }
        inode = status.st_ino
        fileDevice = status.st_dev
        try validateFile()
        let attached = try plist(run("/usr/bin/hdiutil", ["attach", "-noverify", "-noautofsck", "-plist", image.path]))
        let entities = attached["system-entities"] as? [[String: Any]] ?? []
        let whole = entities.filter { $0["content-hint"] as? String == "GUID_partition_scheme" }
        guard whole.count == 1, let path = whole[0]["dev-entry"] as? String,
              path.range(of: #"^/dev/disk[0-9]+$"#, options: .regularExpression) != nil,
              entities.contains(where: { ($0["mount-point"] as? String)?.isEmpty == false }) else {
            throw OwnedEjectFixtureError.invalidAttachment("Attach must return one GPT whole image and a mounted descendant: \(entities)")
        }
        let name = String(path.dropFirst(5))
        let registry = try registryIdentity(name)
        let identity = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1,
                                    bsdName: name, registryEntryID: registry)
        self.identity = identity
        let mounted = entities.filter { ($0["mount-point"] as? String)?.isEmpty == false }
        guard mounted.count == 1, let volumePath = mounted[0]["dev-entry"] as? String,
              volumePath.range(of: #"^/dev/disk[0-9]+s[0-9]+$"#, options: .regularExpression) != nil else {
            throw OwnedEjectFixtureError.invalidAttachment("Expected one ordinary mounted ExFAT partition")
        }
        let volumeName = String(volumePath.dropFirst(5))
        observedVolumeIdentity = DiskIdentity(helperEpoch: identity.helperEpoch, attachmentID: UUID(), generation: 2,
                                              bsdName: volumeName, registryEntryID: try registryIdentity(volumeName, whole: false))
        try revalidate()
        return identity
    }

    func volumeIdentity() throws -> DiskIdentity {
        try revalidate()
        guard let observedVolumeIdentity,
              try registryIdentity(observedVolumeIdentity.bsdName, whole: false) == observedVolumeIdentity.registryEntryID else {
            throw OwnedEjectFixtureError.invalidAttachment("Owned volume attachment changed")
        }
        return observedVolumeIdentity
    }

    func volumeAccess() throws -> MountAccessMode? {
        let volume = try volumeIdentity()
        guard let image else { throw OwnedEjectFixtureError.invalidImage }
        let info = try plist(run("/usr/bin/hdiutil", ["info", "-plist"]))
        let entry = (info["images"] as? [[String: Any]] ?? []).first { $0["image-path"] as? String == image.path }
        let entity = (entry?["system-entities"] as? [[String: Any]] ?? []).first { $0["dev-entry"] as? String == "/dev/" + volume.bsdName }
        guard let path = entity?["mount-point"] as? String, !path.isEmpty else { return nil }
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw OwnedEjectFixtureError.invalidAttachment("Could not open observed mount") }
        defer { close(descriptor) }
        var mount = statfs()
        guard fstatfs(descriptor, &mount) == 0 else { throw OwnedEjectFixtureError.invalidAttachment("No mount observation") }
        let source = withUnsafeBytes(of: mount.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard source == "/dev/" + volume.bsdName else { throw OwnedEjectFixtureError.invalidAttachment("Mount path was replaced") }
        return mount.f_flags & UInt32(MNT_RDONLY) == 0 ? .readWrite : .readOnly
    }

    func revalidate() throws {
        try validateFile()
        guard let image, let identity else { throw OwnedEjectFixtureError.invalidAttachment("No owned attachment") }
        let info = try plist(run("/usr/bin/hdiutil", ["info", "-plist"]))
        let matches = (info["images"] as? [[String: Any]] ?? []).filter { $0["image-path"] as? String == image.path }
        guard matches.count == 1, matches[0]["writeable"] as? Bool == true,
              (matches[0]["owner-uid"] as? NSNumber)?.uint32Value == getuid(),
              (matches[0]["system-entities"] as? [[String: Any]] ?? []).contains(where: { $0["dev-entry"] as? String == "/dev/" + identity.bsdName }),
              try registryIdentity(identity.bsdName) == identity.registryEntryID else {
            throw OwnedEjectFixtureError.invalidAttachment("Current image association differs: \(matches)")
        }
    }

    func assertNoMountedDescendants() throws {
        try revalidate()
        guard let image else { throw OwnedEjectFixtureError.invalidImage }
        let info = try plist(run("/usr/bin/hdiutil", ["info", "-plist"]))
        let entry = (info["images"] as? [[String: Any]] ?? []).first { $0["image-path"] as? String == image.path }
        guard let entry,
              !(entry["system-entities"] as? [[String: Any]] ?? []).contains(where: { ($0["mount-point"] as? String)?.isEmpty == false }) else {
            throw OwnedEjectFixtureError.invalidAttachment("A fixture descendant remains mounted")
        }
    }

    func exerciseNativeDescriptorLease() throws {
        try assertNoMountedDescendants()
        guard let identity else { throw OwnedEjectFixtureError.invalidImage }
        let volume = try volumeIdentity()
        let wholeGeometry = DiskGeometry(sizeBytes: 536_870_912, logicalSectorSize: 512, physicalSectorSize: 512)
        let extent = PartitionExtent(startBytes: 1_048_576, lengthBytes: 534_773_760, typeIdentifier: "Microsoft Basic Data")
        let geometry = DiskGeometry(sizeBytes: extent.lengthBytes, logicalSectorSize: 512, physicalSectorSize: 512)
        let parent = try NativeDeviceLease(identity: identity, geometry: wholeGeometry, role: .wholeDisk, access: .readOnlyIdentityPin)
        defer { parent.close() }
        let partition = try NativeDeviceLease(identity: volume, geometry: geometry,
            role: .partition(parent: identity, extent: extent), access: .exclusiveMutation)
        defer { partition.close() }
        #expect(try partition.readBootSector().count == 512)
        let duplicate = try partition.duplicateDescriptor()
        defer { close(duplicate) }
        var descriptorStat = stat()
        #expect(fstat(duplicate, &descriptorStat) == 0)
        #expect(descriptorStat.st_mode & S_IFMT == S_IFCHR)
        let competing = open("/dev/r" + volume.bsdName, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        if competing >= 0 { close(competing) }
        #expect(competing == -1)
        #expect(errno == EBUSY)
        try parent.revalidate()
        try partition.revalidate()
        let wrong = DiskIdentity(helperEpoch: identity.helperEpoch, attachmentID: identity.attachmentID,
            generation: identity.generation, bsdName: identity.bsdName, registryEntryID: 0)
        #expect(throws: NativeDeviceLeaseError.identityChanged) {
            _ = try NativeDeviceLease(identity: wrong, geometry: wholeGeometry, role: .wholeDisk, access: .readOnlyIdentityPin)
        }
        partition.close()
        #expect(throws: NativeDeviceLeaseError.closed) { try partition.revalidate() }
    }

    func finishAfterOSEject() throws {
        try validateFile()
        guard let image else { throw OwnedEjectFixtureError.invalidImage }
        let info = try plist(run("/usr/bin/hdiutil", ["info", "-plist"]))
        guard !(info["images"] as? [[String: Any]] ?? []).contains(where: { $0["image-path"] as? String == image.path }) else {
            throw OwnedEjectFixtureError.invalidAttachment("Fixture association remains after OS eject")
        }
        close(fileDescriptor)
        fileDescriptor = -1
        try FileManager.default.removeItem(at: image)
        try FileManager.default.removeItem(at: directory)
    }

    func retainedPath() -> String { image?.path ?? directory.path }

    func terminalDescriptorEject() throws {
        try assertNoMountedDescendants()
        guard let identity else { throw OwnedEjectFixtureError.invalidImage }
        let lease = try NativeDeviceLease(identity: identity,
            geometry: DiskGeometry(sizeBytes: 536_870_912, logicalSectorSize: 512, physicalSectorSize: 512),
            role: .wholeDisk, access: .readOnlyIdentityPin)
        try lease.ejectAndClose()
        #expect(throws: NativeDeviceLeaseError.closed) { try lease.revalidate() }
    }

    func writeAndIndependentlyInspectFixedGPT() throws {
        try assertNoMountedDescendants()
        guard let identity else { throw OwnedEjectFixtureError.invalidImage }
        let geometry = DiskGeometry(sizeBytes: 536_870_912, logicalSectorSize: 512, physicalSectorSize: 512)
        let extent = PartitionExtent(startBytes: 1_048_576, lengthBytes: 534_773_760,
                                     typeIdentifier: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")
        let writer = try NativeDeviceLease(identity: identity, geometry: geometry, role: .wholeDisk, access: .exclusiveMutation)
        do { try writer.writeFreshGPT(WholeDiskLayout(geometry: geometry, scheme: .gpt, partitions: [extent])) }
        catch { writer.close(); throw error }
        writer.close()
        let pin = try NativeDeviceLease(identity: identity, geometry: geometry, role: .wholeDisk, access: .readOnlyIdentityPin)
        defer { pin.close() }
        try revalidate()
        let text = String(decoding: try run("/usr/sbin/gpt", ["-r", "show", "/dev/" + identity.bsdName]), as: UTF8.self)
        #expect(text.contains("Pri GPT header"))
        #expect(text.contains("Sec GPT header"))
        #expect(text.contains("GPT part - EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"))
        let name = identity.bsdName + "s1"
        let childID = try registryIdentity(name, whole: false)
        let child = DiskIdentity(helperEpoch: identity.helperEpoch, attachmentID: UUID(), generation: 3,
                                 bsdName: name, registryEntryID: childID)
        let readback = try NativeDeviceLease(identity: child,
            geometry: DiskGeometry(sizeBytes: extent.lengthBytes, logicalSectorSize: 512, physicalSectorSize: 512),
            role: .partition(parent: identity, extent: extent), access: .readOnlyIdentityPin)
        defer { readback.close() }
        try readback.revalidate()
        observedVolumeIdentity = child
        print("FIXED GPT INDEPENDENT APPLE READBACK:\n" + text)
    }

    private func validateFile() throws {
        guard let image else { throw OwnedEjectFixtureError.invalidImage }
        var current = stat()
        guard lstat(image.path, &current) == 0, current.st_mode & S_IFMT == S_IFREG,
              current.st_ino == inode, current.st_dev == fileDevice, current.st_nlink == 1,
              current.st_uid == getuid(), current.st_mode & 0o077 == 0 else { throw OwnedEjectFixtureError.invalidImage }
    }

    private func registryIdentity(_ name: String, whole: Bool = true) throws -> UInt64 {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, name),
              let description = DADiskCopyDescription(disk) as? [String: Any] else {
            throw OwnedEjectFixtureError.invalidAttachment("Missing Disk Arbitration description")
        }
        guard description[kDADiskDescriptionMediaWholeKey as String] as? Bool == whole,
              description[kDADiskDescriptionDeviceProtocolKey as String] as? String == "Virtual Interface",
              description[kDADiskDescriptionDeviceModelKey as String] as? String == "Disk Image" else {
            throw OwnedEjectFixtureError.invalidAttachment("Fixture is not whole Disk Image media: \(description)")
        }
        let media = DADiskCopyIOMedia(disk)
        guard media != IO_OBJECT_NULL else { throw OwnedEjectFixtureError.invalidAttachment("No IOMedia") }
        defer { IOObjectRelease(media) }
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS, id != 0 else {
            throw OwnedEjectFixtureError.invalidAttachment("No IOMedia registry ID")
        }
        return id
    }

    private func plist(_ data: Data) throws -> [String: Any] {
        guard let value = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw OwnedEjectFixtureError.invalidAttachment("Expected a plist dictionary")
        }
        return value
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> Data {
        let output = directory.appendingPathComponent(UUID().uuidString + ".log")
        let descriptor = open(output.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw OwnedEjectFixtureError.invalidImage }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["LANG": "C", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try handle.close()
        defer { try? FileManager.default.removeItem(at: output) }
        guard process.terminationStatus == 0 else { throw OwnedEjectFixtureError.commandFailed(process.terminationStatus) }
        let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
        guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= 8_388_608 else {
            throw OwnedEjectFixtureError.oversizedOutput
        }
        return try Data(contentsOf: output)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACNTFS_RUN_OWNED_IMAGE_EJECT"] == "1"))
func ownedImageTerminalDescriptorEject() async throws {
    let fixture = OwnedEjectFixture()
    let backend = DiskArbitrationEjectBackend()
    let identity = try await fixture.create()
    try #require(await backend.unmountWhole(identity) == .succeeded)
    do {
        try await fixture.terminalDescriptorEject()
        try await fixture.finishAfterOSEject()
        print("OWNED IMAGE TERMINAL DESCRIPTOR EJECT PASSED: normal unmount; held descriptor DKIOCEJECT; consumed lease; image association absent")
    } catch {
        print("Terminal descriptor eject fixture retained: \(await fixture.retainedPath())")
        throw error
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACNTFS_RUN_OWNED_IMAGE_EJECT"] == "1"))
func ownedImageFixedGPTAndTerminalEject() async throws {
    let fixture = OwnedEjectFixture()
    let backend = DiskArbitrationEjectBackend()
    let identity = try await fixture.create()
    try #require(await backend.unmountWhole(identity) == .succeeded)
    do {
        try await fixture.writeAndIndependentlyInspectFixedGPT()
        try #require(await backend.unmountWhole(identity) == .succeeded)
        try await Task.sleep(for: .milliseconds(500))
        try await fixture.terminalDescriptorEject()
        try await fixture.finishAfterOSEject()
        print("OWNED IMAGE FIXED GPT PASSED: exclusive descriptor write; cache sync; independent Apple GPT header/backup/table readback; exact IOMedia extent; normal unmount; terminal descriptor eject")
    } catch {
        print("Fixed GPT fixture retained: \(await fixture.retainedPath())")
        throw error
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACNTFS_RUN_OWNED_IMAGE_EJECT"] == "1"))
func ownedImageNormalDiskArbitrationEject() async throws {
    let fixture = OwnedEjectFixture()
    let backend = DiskArbitrationEjectBackend()
    do {
        let identity = try await fixture.create()
        let wrong = DiskIdentity(helperEpoch: identity.helperEpoch, attachmentID: identity.attachmentID, generation: identity.generation,
                                 bsdName: identity.bsdName, registryEntryID: 0)
        #expect(await backend.ejectWhole(wrong) == .identityChanged)
        try await fixture.revalidate()
        let volume = try await fixture.volumeIdentity()
        try #require(try await fixture.volumeAccess() == .readWrite)
        try #require(await backend.unmountVolume(volume) == .succeeded)
        try #require(try await fixture.volumeAccess() == nil)
        try #require(await backend.mountVolume(volume, access: .readOnly) == .succeeded)
        try #require(try await fixture.volumeAccess() == .readOnly)
        try #require(await backend.unmountVolume(volume) == .succeeded)
        try #require(try await fixture.volumeAccess() == nil)
        try #require(await backend.mountVolume(volume, access: .readWrite) == .succeeded)
        try #require(try await fixture.volumeAccess() == .readWrite)
        try #require(await backend.unmountWhole(identity) == .succeeded)
        try await fixture.assertNoMountedDescendants()
        try await fixture.exerciseNativeDescriptorLease()
        try #require(await backend.ejectWhole(identity) == .succeeded)
        #expect(await !backend.hasPendingOSRequest())
        try await fixture.finishAfterOSEject()
        print("OWNED IMAGE DA MOUNT/EJECT PASSED: ExFAT; read-only and read-write mount flags independently verified; normal partition/whole unmount; identity mismatch refused; OS eject callback; image association absent; owned file cleanup")
    } catch {
        // No device-name cleanup fallback: uncertain attachments remain available for diagnosis.
        print("Owned image eject fixture retained without forced cleanup: \(await fixture.retainedPath())")
        throw error
    }
}
