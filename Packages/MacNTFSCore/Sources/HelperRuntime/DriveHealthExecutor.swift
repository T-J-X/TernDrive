import CryptoKit
import Darwin
import DiskDomain
import DriveHealth
import FilesystemProviders
import Foundation
import OperationContracts

/// Frozen helper-owned provider identity; neither path nor digest is accepted from an XPC caller.
public struct DriveHealthProviderConfiguration: Sendable {
    public static let executable = "/Library/Application Support/TernDrive/Providers/drive-health-7.5-local1/bin/terndrive-health-readonly"
    public let expectedSHA256: String
    public let qualified: Bool
    public init(expectedSHA256: String, qualified: Bool) {
        self.expectedSHA256 = expectedSHA256; self.qualified = qualified
    }
}

/// Owns one finite read-only inspector and its original device pin until reaping and output settlement.
public actor DriveHealthExecutor {
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.drive-health", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let configuration: DriveHealthProviderConfiguration?
    private let observe: @Sendable () async throws -> CatalogSnapshot
    private var inspecting = false

    public init(configuration: DriveHealthProviderConfiguration?,
                observe: @escaping @Sendable () async throws -> CatalogSnapshot) {
        self.configuration = configuration; self.observe = observe
    }

    /// The parent coordinator reserves against mutation/maintenance across this whole call.
    public func inspect(target: DiskIdentity) async throws -> DriveHealthReport {
        guard !inspecting else { throw HelperFailure.operationBusy }
        inspecting = true
        defer { inspecting = false }
        let original = try DriveHealthPolicy.admit(target, in: await observe())
        guard let configuration, configuration.qualified else {
            return try unavailable(target, .providerUnavailable)
        }
        guard getuid() == 0, geteuid() == 0, let geometry = original.geometry,
              let registry = target.registryEntryID else { throw HelperFailure.providerUnqualified }
        do { try verifyHealthExecutable(configuration.expectedSHA256) }
        catch { return try unavailable(target, .providerUnavailable) }
        try Task.checkCancellation()
        let pin = try NativeDeviceLease(identity: target, geometry: geometry, role: .wholeDisk,
                                         access: .readOnlyIdentityPin, nodeKind: .block)
        defer { pin.close() }
        let descriptor = try pin.duplicateDescriptor()
        defer { close(descriptor) }
        try pin.revalidate()
        try DriveHealthPolicy.revalidate(original, in: await observe())
        // Once spawned, presentation cancellation cannot relinquish this device pin early.
        let output = try runHealthInspector(descriptor: descriptor, registry: registry)
        try pin.revalidate()
        try DriveHealthPolicy.revalidate(original, in: await observe())
        guard !output.timedOut, !output.truncated, !output.ioFailed, let exitCode = output.exitCode else {
            return try unavailable(target, .partialData)
        }
        guard exitCode != 77 else { return try unavailable(target, .deviceChanged) }
        do { return try SmartHealthDecoder.decode(output.stdout, processExitCode: exitCode, target: target) }
        catch { return try unavailable(target, .partialData) }
    }

    private func unavailable(_ target: DiskIdentity, _ warning: DriveHealthWarning) throws -> DriveHealthReport {
        try .init(target: target, providerVersion: "smartmontools 7.5 / TernDrive health1", outcome: .unavailable,
                  warnings: [warning])
    }
}

private struct HealthProcessOutput {
    let stdout: Data
    let exitCode: Int32?
    let timedOut: Bool
    let truncated: Bool
    let ioFailed: Bool
}

/// A timeout may stop this closed read-only inspector; it never applies to a formatter or mount worker.
private func runHealthInspector(descriptor: Int32, registry: UInt64) throws -> HealthProcessOutput {
    var metadata = stat()
    let flags = fcntl(descriptor, F_GETFL)
    guard flags >= 0, flags & O_ACCMODE == O_RDONLY, fstat(descriptor, &metadata) == 0,
          metadata.st_mode & S_IFMT == S_IFBLK else { throw HelperFailure.targetChanged }
    let source = fcntl(descriptor, F_DUPFD_CLOEXEC, 10)
    guard source >= 0 else { throw HelperFailure.serviceUnavailable }
    defer { close(source) }
    var output = [Int32](repeating: -1, count: 2), errors = [Int32](repeating: -1, count: 2)
    guard pipe(&output) == 0 else { throw HelperFailure.serviceUnavailable }
    guard pipe(&errors) == 0 else { close(output[0]); close(output[1]); throw HelperFailure.serviceUnavailable }
    var outputFD = output[0], errorFD = errors[0]
    var writeOutput = output[1], writeError = errors[1]
    defer {
        for fd in [outputFD, errorFD, writeOutput, writeError] where fd >= 0 { close(fd) }
    }
    // Even if launchd inherited closed standard descriptors, no dup source may be fd 0...3.
    // Otherwise source -> 3 could overwrite a pipe writer used by a later stdout dup action.
    let safeOutput = fcntl(writeOutput, F_DUPFD_CLOEXEC, 10)
    guard safeOutput >= 0 else { throw HelperFailure.serviceUnavailable }
    close(writeOutput); writeOutput = safeOutput
    let safeError = fcntl(writeError, F_DUPFD_CLOEXEC, 10)
    guard safeError >= 0 else { throw HelperFailure.serviceUnavailable }
    close(writeError); writeError = safeError
    // Establish nonblocking reads before a child exists; failure cannot strand a live inspector.
    guard fcntl(outputFD, F_SETFL, O_NONBLOCK) == 0, fcntl(errorFD, F_SETFL, O_NONBLOCK) == 0 else {
        throw HelperFailure.serviceUnavailable
    }
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    guard posix_spawn_file_actions_init(&actions) == 0 else { throw HelperFailure.serviceUnavailable }
    defer { posix_spawn_file_actions_destroy(&actions) }
    guard posix_spawnattr_init(&attributes) == 0 else { throw HelperFailure.serviceUnavailable }
    defer { posix_spawnattr_destroy(&attributes) }
    let settings = [
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0),
        posix_spawn_file_actions_adddup2(&actions, source, 3),
        posix_spawn_file_actions_adddup2(&actions, writeOutput, STDOUT_FILENO),
        posix_spawn_file_actions_adddup2(&actions, writeError, STDERR_FILENO),
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)),
        posix_spawnattr_setpgroup(&attributes, 0)
    ]
    guard settings.allSatisfy({ $0 == 0 }) else { throw HelperFailure.serviceUnavailable }
    let path = DriveHealthProviderConfiguration.executable
    let argv: [UnsafeMutablePointer<CChar>?] = [path, "inspect", String(registry)].map { $0.withCString { strdup($0) } } + [nil]
    let environment: [UnsafeMutablePointer<CChar>?] = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LANG=C", "LC_ALL=C", "TZ=UTC"]
        .map { $0.withCString { strdup($0) } } + [nil]
    defer { for value in argv + environment { free(value) } }
    guard argv.dropLast().allSatisfy({ $0 != nil }), environment.dropLast().allSatisfy({ $0 != nil }) else {
        throw HelperFailure.serviceUnavailable
    }
    var pid: pid_t = 0
    let result = argv.withUnsafeBufferPointer { arguments in
        environment.withUnsafeBufferPointer { env in
            posix_spawn(&pid, path, &actions, &attributes, arguments.baseAddress!, env.baseAddress!)
        }
    }
    close(writeOutput); writeOutput = -1
    close(writeError); writeError = -1
    guard result == 0 else { throw HelperFailure.serviceUnavailable }
    let started = ContinuousClock.now
    var stdout = Data(), stderr = Data(), truncated = false, ioFailed = false
    var status: Int32 = 0, exited = false, timedOut = false, killed = false
    while !exited || outputFD >= 0 || errorFD >= 0 {
        if !exited {
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid { exited = true }
            else if waited < 0, errno != EINTR { ioFailed = true; exited = true }
        }
        let elapsed = started.duration(to: .now)
        if !exited, elapsed >= .seconds(30), !timedOut { _ = kill(pid, SIGTERM); timedOut = true }
        if !exited, elapsed >= .seconds(31), !killed { _ = kill(pid, SIGKILL); killed = true }
        if exited, elapsed >= .seconds(32), outputFD >= 0 || errorFD >= 0 {
            ioFailed = true
            if outputFD >= 0 { close(outputFD); outputFD = -1 }
            if errorFD >= 0 { close(errorFD); errorFD = -1 }
            break
        }
        var descriptors = [pollfd(fd: outputFD, events: Int16(POLLIN | POLLHUP), revents: 0),
                           pollfd(fd: errorFD, events: Int16(POLLIN | POLLHUP), revents: 0)]
        _ = poll(&descriptors, nfds_t(descriptors.count), 50)
        drainHealth(&outputFD, into: &stdout, limit: SmartHealthDecoder.maximumOutputBytes,
                    truncated: &truncated, failed: &ioFailed)
        drainHealth(&errorFD, into: &stderr, limit: 16_384, truncated: &truncated, failed: &ioFailed)
    }
    // Never return or persist raw diagnostics, which can contain device serials.
    return .init(stdout: stdout, exitCode: !ioFailed && status & 0x7f == 0 ? (status >> 8) & 0xff : nil,
                 timedOut: timedOut, truncated: truncated, ioFailed: ioFailed)
}

private func drainHealth(_ descriptor: inout Int32, into data: inout Data, limit: Int,
                         truncated: inout Bool, failed: inout Bool) {
    guard descriptor >= 0 else { return }
    var buffer = [UInt8](repeating: 0, count: 8192)
    // Bounded work per iteration leaves the timeout/reap loop responsive to a noisy child.
    for _ in 0..<16 {
        let count = read(descriptor, &buffer, buffer.count)
        if count > 0 {
            let retained = min(count, max(0, limit - data.count))
            data.append(contentsOf: buffer.prefix(retained))
            truncated = truncated || retained != count
        } else if count == 0 { close(descriptor); descriptor = -1; return }
        else if errno == EINTR { continue }
        else if errno == EAGAIN || errno == EWOULDBLOCK { return }
        else { failed = true; close(descriptor); descriptor = -1; return }
    }
}

private func verifyHealthExecutable(_ expected: String) throws {
    guard expected.utf8.count == 64, expected.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
        throw HelperFailure.providerUnqualified
    }
    let components = DriveHealthProviderConfiguration.executable.split(separator: "/").map(String.init)
    var current = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard current >= 0 else { throw HelperFailure.providerUnqualified }
    defer { close(current) }
    for (index, name) in components.enumerated() {
        let last = index == components.count - 1
        let next = openat(current, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (last ? 0 : O_DIRECTORY))
        guard next >= 0 else { throw HelperFailure.providerUnqualified }
        close(current); current = next
        var info = stat()
        guard fstat(current, &info) == 0, info.st_uid == 0, info.st_mode & 0o022 == 0,
              !last || (info.st_mode & S_IFMT == S_IFREG && info.st_mode & 0o111 != 0 &&
                         info.st_mode & 0o6000 == 0 && info.st_size > 0 && info.st_size <= 64 * 1024 * 1024) else {
            throw HelperFailure.providerUnqualified
        }
        if let acl = acl_get_fd_np(current, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            var entry: acl_entry_t?
            var result = acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry)
            while result == 0 {
                guard let active = entry else { throw HelperFailure.providerUnqualified }
                var tag = ACL_UNDEFINED_TAG
                guard acl_get_tag_type(active, &tag) == 0, tag == ACL_EXTENDED_DENY else { throw HelperFailure.providerUnqualified }
                result = acl_get_entry(acl, Int32(ACL_NEXT_ENTRY.rawValue), &entry)
            }
            guard result == -1 else { throw HelperFailure.providerUnqualified }
        } else if errno != ENOENT { throw HelperFailure.providerUnqualified }
    }
    var hash = SHA256(), total = 0
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
        let count = read(current, &buffer, buffer.count)
        if count == 0 { break }
        if count < 0 { if errno == EINTR { continue }; throw HelperFailure.providerUnqualified }
        total += count
        guard total <= 64 * 1024 * 1024 else { throw HelperFailure.providerUnqualified }
        buffer.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
            }
        }
    }
    guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == expected else { throw HelperFailure.providerUnqualified }
}
