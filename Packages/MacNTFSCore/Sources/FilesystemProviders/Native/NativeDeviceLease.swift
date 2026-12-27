import Darwin
import DiskDomain
import Foundation
import IOKit
import NativeDeviceIO

public enum NativeDeviceAccess: Sendable {
    case readOnlyIdentityPin
    case exclusiveMutation
}

public enum NativeDeviceNodeKind: Sendable { case raw, block }

public enum NativeMediaRole: Sendable {
    case wholeDisk
    case partition(parent: DiskIdentity, extent: PartitionExtent)
}

public enum NativeDeviceLeaseError: Error, Sendable, Equatable {
    case invalidIdentity
    case identityChanged
    case geometryChanged
    case closed
    case systemCall(operation: String, code: Int32)
}

/// Owns one raw-device open on a dedicated blocking-I/O worker. Deliberately not Sendable.
/// Admission, normal unmount, authorization and the durable commit marker belong to the helper.
/// O_EXLOCK supplies IOMedia exclusive access; an open descriptor retains its minor/anchor on removal.
/// Never use DKIOCFORMAT. Ejection is permitted only by the terminal consuming method below.
public final class NativeDeviceLease {
    public let identity: DiskIdentity
    public let geometry: DiskGeometry
    public let role: NativeMediaRole
    public let access: NativeDeviceAccess
    public let nodeKind: NativeDeviceNodeKind
    private var descriptor: Int32
    private var devicePath: String { "/dev/" + (nodeKind == .raw ? "r" : "") + identity.bsdName }
    private var deviceMode: mode_t { nodeKind == .raw ? S_IFCHR : S_IFBLK }

    public init(identity: DiskIdentity, geometry: DiskGeometry, role: NativeMediaRole,
                access: NativeDeviceAccess, nodeKind: NativeDeviceNodeKind = .raw) throws {
        guard identity.registryEntryID != nil,
              Self.isDeviceName(identity.bsdName, whole: { if case .wholeDisk = role { true } else { false } }()),
              geometry.sizeBytes > 0, geometry.logicalSectorSize > 0,
              geometry.physicalSectorSize != nil else { throw NativeDeviceLeaseError.invalidIdentity }
        if case let .partition(parent, extent) = role {
            guard parent.registryEntryID != nil, Self.isDeviceName(parent.bsdName, whole: true),
                  parent.helperEpoch == identity.helperEpoch,
                  identity.bsdName.hasPrefix(parent.bsdName + "s"),
                  extent.lengthBytes == geometry.sizeBytes,
                  extent.startBytes % UInt64(geometry.logicalSectorSize) == 0 else {
                throw NativeDeviceLeaseError.invalidIdentity
            }
        }
        self.identity = identity; self.geometry = geometry; self.role = role; self.access = access; self.nodeKind = nodeKind
        descriptor = -1
        let flags = O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK |
            (access == .exclusiveMutation ? O_RDWR | O_EXLOCK : O_RDONLY)
        descriptor = Darwin.open(devicePath, flags)
        guard descriptor >= 0 else { throw NativeDeviceLeaseError.systemCall(operation: "open", code: errno) }
        do {
            try revalidate()
            if nodeKind == .block, access == .exclusiveMutation {
                // IOMedia records O_EXLOCK's storage access at dkopen and retains it until dkclose.
                // Release only the separate vnode flock so NTFS-3G can take its own F_SETLK;
                // qualification verifies competing raw readers/writers still receive EBUSY.
                guard flock(descriptor, LOCK_UN) == 0 else {
                    throw NativeDeviceLeaseError.systemCall(operation: "advisory unlock", code: errno)
                }
                try revalidate()
            }
        }
        catch { Darwin.close(descriptor); descriptor = -1; throw error }
    }

    deinit { if descriptor >= 0 { Darwin.close(descriptor) } }

    public func close() {
        if descriptor >= 0 { Darwin.close(descriptor); descriptor = -1 }
    }

    /// Caller has drained transfers/workers and normally unmounted descendants. No force fallback.
    /// DKIOCEJECT can orphan the kernel minor even on failure, so this consumes the lease in all cases.
    public func ejectAndClose() throws {
        defer { close() }
        guard case .wholeDisk = role else { throw NativeDeviceLeaseError.invalidIdentity }
        try revalidate()
        let consumed = descriptor
        descriptor = -1
        defer { Darwin.close(consumed) }
        let error = MacNTFSEjectDevice(consumed)
        guard error == 0 else { throw NativeDeviceLeaseError.systemCall(operation: "eject", code: error) }
    }

    /// Writes only the fixed, reviewed single-partition GPT schema through this exclusive whole FD.
    /// The helper must durably journal commitment before calling. There is no arbitrary-offset API.
    public func writeFreshGPT(_ layout: WholeDiskLayout) throws {
        guard case .wholeDisk = role, access == .exclusiveMutation, nodeKind == .raw,
              layout.geometry == geometry else { throw NativeDeviceLeaseError.invalidIdentity }
        let metadata = try NativeGPTEncoder.encode(layout: layout)
        // Whole-disk erase must not republish a surviving old filesystem before mkntfs starts.
        // Clear only fixed bounded signature regions of the reviewed new extent; this is not secure erase.
        guard let extent = layout.partitions.first, extent.lengthBytes >= 2_097_152 else {
            throw NativeDeviceLeaseError.geometryChanged
        }
        let erased = Data(repeating: 0, count: 1_048_576)
        let blocks = [NativeGPTBlock(offsetBytes: extent.startBytes, data: erased),
                      NativeGPTBlock(offsetBytes: extent.startBytes + extent.lengthBytes - 1_048_576, data: erased)] + metadata
        try revalidate()
        for block in blocks {
            let end = block.offsetBytes.addingReportingOverflow(UInt64(block.data.count))
            guard !end.overflow, end.partialValue <= geometry.sizeBytes,
                  block.offsetBytes <= UInt64(Int64.max), end.partialValue <= UInt64(Int64.max) else {
                throw NativeDeviceLeaseError.geometryChanged
            }
            try revalidate()
            try block.data.withUnsafeBytes { bytes in
                var written = 0
                while written < bytes.count {
                    let result = pwrite(descriptor, bytes.baseAddress?.advanced(by: written), bytes.count - written,
                                        off_t(block.offsetBytes) + off_t(written))
                    if result < 0, errno == EINTR { continue }
                    guard result > 0 else {
                        throw NativeDeviceLeaseError.systemCall(operation: "GPT write", code: result < 0 ? errno : EIO)
                    }
                    written += result
                }
            }
        }
        guard fsync(descriptor) == 0 else { throw NativeDeviceLeaseError.systemCall(operation: "GPT fsync", code: errno) }
        let flushed = MacNTFSSynchronizeDevice(descriptor)
        guard flushed == 0 else { throw NativeDeviceLeaseError.systemCall(operation: "GPT cache sync", code: flushed) }
        for block in blocks {
            var actual = Data(count: block.data.count)
            let count = actual.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, $0.count, off_t(block.offsetBytes)) }
            guard count == block.data.count, actual == block.data else {
                throw NativeDeviceLeaseError.systemCall(operation: "GPT readback", code: EIO)
            }
        }
        try revalidate()
    }

    /// The caller owns the duplicate, keeps it until the child exits, and passes only fixed fd 3 to the child.
    public func duplicateDescriptor() throws -> Int32 {
        try revalidate()
        let duplicate = fcntl(descriptor, F_DUPFD_CLOEXEC, 3)
        guard duplicate >= 0 else { throw NativeDeviceLeaseError.systemCall(operation: "duplicate", code: errno) }
        return duplicate
    }

    /// Fixed-size read used for positive filesystem recognition, never a caller-controlled raw read API.
    public func readBootSector() throws -> Data {
        try revalidate()
        let count = min(Int(geometry.logicalSectorSize), 4096)
        guard count >= 512 else { throw NativeDeviceLeaseError.geometryChanged }
        var bytes = Data(count: count)
        let result = bytes.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, count, 0) }
        guard result == count else {
            throw NativeDeviceLeaseError.systemCall(operation: "boot-sector read", code: result < 0 ? errno : EIO)
        }
        try revalidate()
        return bytes
    }

    /// Checks both the pinned descriptor and the current IOMedia object after the open, before use.
    public func revalidate() throws {
        guard descriptor >= 0 else { throw NativeDeviceLeaseError.closed }
        var held = stat()
        guard fstat(descriptor, &held) == 0 else {
            throw NativeDeviceLeaseError.systemCall(operation: "fstat", code: errno)
        }
        guard held.st_mode & S_IFMT == deviceMode else { throw NativeDeviceLeaseError.identityChanged }
        var current = stat()
        guard lstat(devicePath, &current) == 0,
              current.st_mode & S_IFMT == deviceMode, current.st_rdev == held.st_rdev else {
            throw NativeDeviceLeaseError.identityChanged
        }
        var logical: UInt32 = 0, physical: UInt32 = 0, count: UInt64 = 0
        let error = MacNTFSReadDeviceGeometry(descriptor, &logical, &physical, &count)
        guard error == 0 else { throw NativeDeviceLeaseError.systemCall(operation: "geometry", code: error) }
        let size = count.multipliedReportingOverflow(by: UInt64(logical))
        guard !size.overflow, size.partialValue == geometry.sizeBytes,
              logical == geometry.logicalSectorSize, physical == geometry.physicalSectorSize else {
            throw NativeDeviceLeaseError.geometryChanged
        }
        let media = try Self.media(named: identity.bsdName)
        defer { IOObjectRelease(media) }
        guard Self.registryID(media) == identity.registryEntryID,
              Self.number(media, "Size") == geometry.sizeBytes else { throw NativeDeviceLeaseError.identityChanged }
        if access == .exclusiveMutation, Self.boolean(media, "Writable") != true {
            throw NativeDeviceLeaseError.identityChanged
        }
        switch role {
        case .wholeDisk:
            guard Self.boolean(media, "Whole") == true else { throw NativeDeviceLeaseError.identityChanged }
        case let .partition(parent, extent):
            guard Self.boolean(media, "Whole") == false,
                  Self.number(media, "Base") == extent.startBytes,
                  try Self.wholeAncestor(of: media) == parent.registryEntryID else {
                throw NativeDeviceLeaseError.identityChanged
            }
            let parentMedia = try Self.media(named: parent.bsdName)
            defer { IOObjectRelease(parentMedia) }
            guard Self.registryID(parentMedia) == parent.registryEntryID else {
                throw NativeDeviceLeaseError.identityChanged
            }
        }
    }

    private static func isDeviceName(_ value: String, whole: Bool) -> Bool {
        let pattern = whole ? #"^disk[0-9]+\z"# : #"^disk[0-9]+s[0-9]+\z"#
        return value.utf8.count <= 32 && value.range(of: pattern, options: .regularExpression) != nil
    }

    private static func media(named name: String) throws -> io_service_t {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, name) else {
            throw NativeDeviceLeaseError.identityChanged
        }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            throw NativeDeviceLeaseError.identityChanged
        }
        defer { IOObjectRelease(iterator) }
        let first = IOIteratorNext(iterator), second = IOIteratorNext(iterator)
        if second != 0 { IOObjectRelease(second) }
        guard first != 0, second == 0, IOObjectConformsTo(first, "IOMedia") != 0 else {
            if first != 0 { IOObjectRelease(first) }
            throw NativeDeviceLeaseError.identityChanged
        }
        return first
    }

    private static func registryID(_ media: io_registry_entry_t) -> UInt64? {
        var value: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(media, &value) == KERN_SUCCESS ? value : nil
    }

    private static func number(_ media: io_registry_entry_t, _ key: String) -> UInt64? {
        (IORegistryEntryCreateCFProperty(media, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.uint64Value
    }

    private static func boolean(_ media: io_registry_entry_t, _ key: String) -> Bool? {
        (IORegistryEntryCreateCFProperty(media, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.boolValue
    }

    private static func wholeAncestor(of media: io_registry_entry_t) throws -> UInt64? {
        var current = media
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }
        for _ in 0..<64 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else {
                throw NativeDeviceLeaseError.identityChanged
            }
            IOObjectRelease(current); current = parent
            if IOObjectConformsTo(current, "IOMedia") != 0, boolean(current, "Whole") == true {
                return registryID(current)
            }
        }
        throw NativeDeviceLeaseError.identityChanged
    }
}
