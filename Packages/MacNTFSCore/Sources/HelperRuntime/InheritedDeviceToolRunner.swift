import Foundation
import Darwin
import Security
import CryptoKit
import DiskDomain

/// Closed finite tools used by a helper-owned plan. No caller supplies an executable or flags.
enum InheritedDeviceCommand: Sendable {
    case inspectGPT
    case quickFormatNTFS(label: String, sectorSize: UInt32, startSector: UInt64, sectorCount: UInt64)
    case inspectNTFS

    var executable: String {
        switch self {
        case .inspectGPT: "/usr/sbin/gpt"
        case .quickFormatNTFS: "/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local8/sbin/mkntfs"
        case .inspectNTFS: "/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local8/bin/ntfsinfo"
        }
    }

    func arguments() throws -> [String] {
        let device = "/dev/fd/3"
        switch self {
        case .inspectGPT: return ["-r", "show", device]
        case let .quickFormatNTFS(label, sectorSize, start, count):
            guard LabelPolicy.validate(label, for: .ntfs).isEmpty, [UInt32(512), 4096].contains(sectorSize),
                  start <= UInt64(UInt32.max), count > 0, count <= UInt64(Int64.max) else { throw HelperToolError.invalidCommand }
            return ["--quick", "--sector-size", String(sectorSize), "--partition-start", String(start), "--heads", "0", "--sectors-per-track", "0", "--label", label, device, String(count)]
        case .inspectNTFS: return ["--mft", "/dev/fd/3"]
        }
    }
}

enum HelperToolError: Error, Sendable {
    case invalidCommand, untrustedExecutable, invalidDeviceDescriptor, systemCall(Int32), outputFailure
}

struct HelperToolResult: Sendable {
    let exitCode: Int32?
    let signal: Int32?
    let standardOutput: Data
    let standardError: Data
    let outputTruncated: Bool
}

/// Finite children retain only a duplicated admitted device FD and bounded pipe output.
/// Blocking spawn/poll/wait work runs on a dedicated executor. No cancellation/timeout kills exist.
actor InheritedDeviceToolRunner {
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.device-tool", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Preflight the frozen artifact before any earlier layout mutation can start.
    func validate(_ command: InheritedDeviceCommand, expectedBinarySHA256: String) throws {
        guard geteuid() == 0 else { throw HelperToolError.untrustedExecutable }
        _ = try command.arguments()
        try verifyProtectedExecutable(command.executable, expectedSHA256: expectedBinarySHA256)
    }

    /// Expected digest must originate in the helper's protected, independently validated provider manifest.
    /// The owning executor retains/revalidates the NativeDeviceLease; this function never resolves a disk name.
    func run(_ command: InheritedDeviceCommand, deviceDescriptor: Int32, expectedBinarySHA256: String) throws -> HelperToolResult {
        guard geteuid() == 0 else { throw HelperToolError.untrustedExecutable }
        var device = stat()
        let requiresBlock: Bool
        switch command { case .quickFormatNTFS, .inspectNTFS: requiresBlock = true; default: requiresBlock = false }
        guard fstat(deviceDescriptor, &device) == 0,
              device.st_mode & S_IFMT == (requiresBlock ? S_IFBLK : S_IFCHR) else {
            throw HelperToolError.invalidDeviceDescriptor
        }
        let path = command.executable
        try verifyProtectedExecutable(path, expectedSHA256: expectedBinarySHA256)
        let arguments = [path] + (try command.arguments())
        var output = [Int32](repeating: -1, count: 2)
        var error = [Int32](repeating: -1, count: 2)
        guard pipe(&output) == 0 else { throw HelperToolError.systemCall(errno) }
        guard pipe(&error) == 0 else { close(output[0]); close(output[1]); throw HelperToolError.systemCall(errno) }
        var parentOutput = output[0], parentError = error[0]
        defer {
            if parentOutput >= 0 { close(parentOutput) }
            if parentError >= 0 { close(parentError) }
        }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0, posix_spawnattr_init(&attributes) == 0 else {
            close(output[1]); close(error[1]); throw HelperToolError.systemCall(ENOMEM)
        }
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        // CLOEXEC_DEFAULT closes all other descriptors, including pipe read ends. Explicit close
        // actions for a read end numbered 3 would incorrectly close the newly duplicated device.
        let settings = [
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0),
            posix_spawn_file_actions_adddup2(&actions, deviceDescriptor, 3),
            posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO),
            posix_spawn_file_actions_adddup2(&actions, error[1], STDERR_FILENO),
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)),
            posix_spawnattr_setpgroup(&attributes, 0),
        ]
        guard settings.allSatisfy({ $0 == 0 }) else {
            close(output[1]); close(error[1]); throw HelperToolError.systemCall(EINVAL)
        }
        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { $0.withCString { strdup($0) } } + [nil]
        let environmentValues: [String] = ["LANG=C", "LC_ALL=C"]
        let environment: [UnsafeMutablePointer<CChar>?] = environmentValues.map { $0.withCString { strdup($0) } } + [nil]
        defer {
            for item in argv { free(item) }
            for item in environment { free(item) }
        }
        var pid: pid_t = 0
        let spawned = argv.withUnsafeBufferPointer { arguments in
            environment.withUnsafeBufferPointer { environment in
                posix_spawn(&pid, path, &actions, &attributes, arguments.baseAddress!, environment.baseAddress!)
            }
        }
        close(output[1]); close(error[1])
        guard spawned == 0 else { throw HelperToolError.systemCall(spawned) }
        _ = fcntl(parentOutput, F_SETFL, O_NONBLOCK)
        _ = fcntl(parentError, F_SETFL, O_NONBLOCK)
        var stdout = Data(), stderr = Data(), truncated = false
        var status: Int32 = 0
        var exited = false
        var ioFailed = false
        while !exited || parentOutput >= 0 || parentError >= 0 {
            if !exited {
                let waited = waitpid(pid, &status, WNOHANG)
                if waited == pid { exited = true }
                else if waited < 0 && errno != EINTR { ioFailed = true; exited = true }
            }
            var descriptors = [pollfd(fd: parentOutput, events: Int16(POLLIN | POLLHUP), revents: 0),
                               pollfd(fd: parentError, events: Int16(POLLIN | POLLHUP), revents: 0)]
            _ = poll(&descriptors, nfds_t(descriptors.count), 100)
            drain(&parentOutput, into: &stdout, truncated: &truncated, failed: &ioFailed)
            drain(&parentError, into: &stderr, truncated: &truncated, failed: &ioFailed)
        }
        guard !ioFailed else { throw HelperToolError.outputFailure }
        let signal = status & 0x7f
        return .init(exitCode: signal == 0 ? (status >> 8) & 0xff : nil,
                     signal: signal == 0 ? nil : signal, standardOutput: stdout, standardError: stderr, outputTruncated: truncated)
    }
}

private func drain(_ descriptor: inout Int32, into output: inout Data, truncated: inout Bool, failed: inout Bool) {
    guard descriptor >= 0 else { return }
    var bytes = [UInt8](repeating: 0, count: 8192)
    while true {
        let count = read(descriptor, &bytes, bytes.count)
        if count > 0 {
            let retained = min(count, max(0, 65_536 - output.count))
            output.append(contentsOf: bytes.prefix(retained))
            if retained < count { truncated = true }
        } else if count == 0 { close(descriptor); descriptor = -1; return }
        else if errno == EINTR { continue }
        else if errno == EAGAIN || errno == EWOULDBLOCK { return }
        else { failed = true; close(descriptor); descriptor = -1; return }
    }
}

private func verifyProtectedExecutable(_ path: String, expectedSHA256: String) throws {
    guard expectedSHA256.count == 64, expectedSHA256.allSatisfy({ $0.isHexDigit }) else { throw HelperToolError.untrustedExecutable }
    let components = path.split(separator: "/").map(String.init)
    var current = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard current >= 0 else { throw HelperToolError.untrustedExecutable }
    defer { close(current) }
    for (index, component) in components.enumerated() {
        let next = openat(current, component, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (index == components.count - 1 ? 0 : O_DIRECTORY))
        guard next >= 0 else { throw HelperToolError.untrustedExecutable }
        close(current); current = next
        var info = stat()
        guard fstat(current, &info) == 0, info.st_uid == 0, info.st_mode & 0o022 == 0 else { throw HelperToolError.untrustedExecutable }
        if let acl = acl_get_fd_np(current, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            var entry: acl_entry_t?
            guard acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1, entry == nil else {
                throw HelperToolError.untrustedExecutable
            }
        } else if errno != ENOENT { throw HelperToolError.untrustedExecutable }
    }
    var info = stat()
    guard fstat(current, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_mode & 0o111 != 0, info.st_size > 0, info.st_size <= 64 * 1024 * 1024 else { throw HelperToolError.untrustedExecutable }
    var hash = SHA256()
    var bytes = [UInt8](repeating: 0, count: 65_536)
    while true {
        let count = read(current, &bytes, bytes.count)
        if count == 0 { break }
        if count < 0 { if errno == EINTR { continue }; throw HelperToolError.untrustedExecutable }
        bytes.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
            }
        }
    }
    let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
    guard digest.caseInsensitiveCompare(expectedSHA256) == .orderedSame else { throw HelperToolError.untrustedExecutable }
}
