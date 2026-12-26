import CryptoKit
import Darwin
import Foundation
import FilesystemProviders
import DiskDomain

/// An observed worker outcome; only `unmounted` permits releasing the executor's media leases.
public enum FreshNTFSMountState: String, Sendable, Codable {
    case mountedWritable, mountedReadOnly, unmounted, resourcesReleased, outcomeUnknown
}

/// Helper-local mount evidence, never authority supplied by an IPC caller.
public struct FreshNTFSMountStatus: Sendable {
    public let token: String
    public var opaqueToken: String { token }
    public let state: FreshNTFSMountState
    public let processID: Int32
    public let mountpoint: String
    public let filesystemID: String?
    public let userID: UInt32
    public let diagnostics: String
    public let diagnosticsTruncated: Bool
    public let exitCode: Int32?
    public let signal: Int32?
}

/// Failures before a child exists, or rejection of a token that this owner never issued.
public enum FreshNTFSMountError: Error, Sendable {
    case busy, invalidUser, invalidDescriptor, untrustedLauncher, unknownToken
    case systemCall(operation: String, code: Int32)
}

/// Supervises the fixed privilege-dropping launcher beyond any GUI connection's lifetime.
/// The executor must retain its whole-media and partition leases until normal unmount succeeds.
public actor FreshNTFSMountWorker {
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.mount-worker", qos: .utility)
    private nonisolated let unmountQueue = DispatchQueue(label: "personal.macntfs.mount-unmount", qos: .utility)
    nonisolated public var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private static let launcher = "/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local8/libexec/ntfs-worker-launcher"
    private static let launcherSHA256 = "0291f044e15e42a7d9b3415c81aeb088f34e2080f02a7dde46531ecf873c08cb"
    private var sessions: [String: Session] = [:]

    public init() {}

    /// Test-only ownership injection for harmless child processes and pipe EOF fixtures.
    /// No production request accepts these handles, paths, or process identifiers.
    init(fixtureProcessID: Int32, outputDescriptor: Int32, retainedDescriptor: Int32,
         mountPath: String, filesystemID: String? = nil, unidentifiedMountObserved: Bool = false,
         observedAnyMount: Bool = false) {
        var session = Session(token: "fixture", path: mountPath, userID: getuid(), pid: fixtureProcessID,
                              retainedDescriptor: retainedDescriptor, outputDescriptor: outputDescriptor)
        session.filesystemID = filesystemID
        session.unidentifiedMountObserved = unidentifiedMountObserved
        session.observedAnyMount = observedAnyMount
        if observedAnyMount, filesystemID != nil { session.mountIdentity = Data("fixture-only".utf8) }
        sessions["fixture"] = session
    }

    /// Checks the fixed protected mount installation without opening media or spawning a process.
    /// Call before committing a fresh-format plan and again immediately before its first mutation.
    public func validateInstallation() throws {
        guard getuid() == 0, geteuid() == 0 else { throw FreshNTFSMountError.untrustedLauncher }
        let provider = "/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local8"
        let bridge = "/Library/Filesystems/macfuse.fs/Contents"
        let artifacts: [(String, String, Bool)] = [
            (Self.launcher, Self.launcherSHA256, false),
            (provider + "/bin/ntfs-3g", "11ac46330fb9a38613bf422f6493780c52696ffeb622146ed40467b0d25cc8bc", false),
            (provider + "/lib/libfuse.2.dylib", "e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655", false),
            (bridge + "/Frameworks/MFMount.framework/Versions/A/MFMount", "e63b1a477d2ae0df65aec1d09707108476d9e4adbe2004f9f6aba9cd1c276fa6", false),
            (bridge + "/Frameworks/MFMount.framework/Versions/A/Frameworks/libswiftCompatibilitySpan.dylib", "25a7269c3e5ce5e7094ff3169acfb6eaf1770be882e50fd442cf38a2e825776b", false),
            (bridge + "/Resources/mount_macfuse", "36231a75f70f76faefbe5582e19972d724a238e0b5ad74827c353d7a79631088", true),
        ]
        for (path, digest, setuid) in artifacts {
            try verifyArtifact(path, digest: digest, kind: .executable(setuid: setuid))
        }
        try verifyArtifact("/Library/Application Support/TernDrive/TernDrive.app/Contents/Resources/NTFS.icns",
                           digest: "104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd",
                           kind: .volumeIcon)
    }

    /// Duplicates an independently admitted writable block descriptor and verifies the resulting mount.
    /// Cancellation after spawn never signals the child or relinquishes its descriptor.
    public func launch(userID: UInt32, deviceDescriptor: Int32, label: NTFSMountLabel) async throws -> FreshNTFSMountStatus {
        try await launchAdmitted(userID: userID, deviceDescriptor: deviceDescriptor, label: label,
                                 configuration: nil, inspectionDescriptor: nil, secretPipeDescriptor: nil, issuedToken: nil)
    }

    /// Existing-volume mode requires its separately reviewed protected provider configuration.
    public func launchExisting(userID: UInt32, deviceDescriptor: Int32, inspectionDescriptor: Int32? = nil,
                               secretPipeDescriptor: Int32? = nil,
                               label: NTFSMountLabel, configuration: ExistingMountProviderConfiguration,
                               operationID: UUID) async throws -> FreshNTFSMountStatus {
        try await launchAdmitted(userID: userID, deviceDescriptor: deviceDescriptor, label: label,
                                 configuration: configuration, inspectionDescriptor: inspectionDescriptor,
                                 secretPipeDescriptor: secretPipeDescriptor,
                                 issuedToken: operationID.uuidString.replacingOccurrences(of: "-", with: "").lowercased())
    }

    public func validateExistingInstallation(_ configuration: ExistingMountProviderConfiguration) throws {
        guard getuid() == 0, geteuid() == 0, configuration.qualified,
              !configuration.dependencies.isEmpty else { throw FreshNTFSMountError.untrustedLauncher }
        guard case .executable(setuid: false) = configuration.launcher.kind else { throw FreshNTFSMountError.untrustedLauncher }
        for artifact in [configuration.launcher] + configuration.dependencies {
            guard artifact.path.hasPrefix("/Library/"), !artifact.path.contains("/../"),
                  artifact.sha256.utf8.count == 64 else { throw FreshNTFSMountError.untrustedLauncher }
            let kind: ArtifactKind
            switch artifact.kind {
            case .executable(let setuid): kind = .executable(setuid: setuid)
            case .volumeIcon: kind = .volumeIcon
            }
            try verifyArtifact(artifact.path, digest: artifact.sha256, kind: kind)
        }
    }

    /// Switches only a positively observed native NTFS read-only mount, by filesystem ID.
    /// The executor independently retains and revalidates its whole-media identity pin.
    public func unmountNativeReadOnly(_ expected: MountIdentity) async throws {
        guard expected.accessMode == .readOnly,
              let observed = try Self.observedMount(path: expected.mountPath),
              !observed.writable, observed.filesystemID == expected.filesystemID,
              observed.type == "ntfs", observed.source == "/dev/" + expected.disk.bsdName else {
            throw FreshNTFSMountError.invalidDescriptor
        }
        let result: (code: Int32, error: Int32) = await withCheckedContinuation { continuation in
            unmountQueue.async {
                guard let current = try? Self.observedMount(path: expected.mountPath), current == observed else {
                    continuation.resume(returning: (-1, ESTALE)); return
                }
                continuation.resume(returning: Self.unmountByFilesystemID(observed))
            }
        }
        guard result.code == 0 else { throw FreshNTFSMountError.systemCall(operation: "normal native unmount", code: result.error) }
        guard try Self.mountAbsent(path: expected.mountPath, filesystemID: expected.filesystemID) else {
            throw FreshNTFSMountError.invalidDescriptor
        }
    }

    private func launchAdmitted(userID: UInt32, deviceDescriptor: Int32, label: NTFSMountLabel,
                                configuration: ExistingMountProviderConfiguration?,
                                inspectionDescriptor: Int32?, secretPipeDescriptor: Int32?,
                                issuedToken: String?) async throws -> FreshNTFSMountStatus {
        try Task.checkCancellation()
        guard !sessions.values.contains(where: { $0.retainedDescriptor >= 0 }) else { throw FreshNTFSMountError.busy }
        if let configuration { try validateExistingInstallation(configuration) } else { try validateInstallation() }
        let access = configuration?.backend.access ?? .readWrite
        let group = try primaryGroup(for: userID)
        var device = stat()
        let flags = fcntl(deviceDescriptor, F_GETFL)
        guard deviceDescriptor > STDERR_FILENO, fstat(deviceDescriptor, &device) == 0,
              device.st_mode & S_IFMT == S_IFBLK, flags >= 0,
              flags & O_ACCMODE == (access == .readWrite ? O_RDWR : O_RDONLY) else {
            throw FreshNTFSMountError.invalidDescriptor
        }
        if configuration?.backend == .ntfsReadWrite, configuration?.requiresIndependentReadOnlyDescriptor == true {
            guard let inspectionDescriptor else { throw FreshNTFSMountError.invalidDescriptor }
            var inspected = stat()
            let inspectedFlags = fcntl(inspectionDescriptor, F_GETFL)
            guard inspectedFlags >= 0, inspectedFlags & O_ACCMODE == O_RDONLY,
                  fstat(inspectionDescriptor, &inspected) == 0, inspected.st_mode & S_IFMT == S_IFBLK,
                  inspected.st_rdev == device.st_rdev, inspected.st_dev == device.st_dev,
                  inspected.st_ino == device.st_ino else { throw FreshNTFSMountError.invalidDescriptor }
        } else if inspectionDescriptor != nil { throw FreshNTFSMountError.invalidDescriptor }
        if configuration?.backend == .bitlockerReadOnly {
            guard let secretPipeDescriptor, secretPipeDescriptor > STDERR_FILENO,
                  secretPipeDescriptor != deviceDescriptor else { throw FreshNTFSMountError.invalidDescriptor }
            var secretPipe = stat()
            let secretFlags = fcntl(secretPipeDescriptor, F_GETFL)
            guard secretFlags >= 0, secretFlags & O_ACCMODE == O_RDONLY,
                  fstat(secretPipeDescriptor, &secretPipe) == 0, secretPipe.st_mode & S_IFMT == S_IFIFO else {
                throw FreshNTFSMountError.invalidDescriptor
            }
        } else if secretPipeDescriptor != nil { throw FreshNTFSMountError.invalidDescriptor }
        let held = fcntl(deviceDescriptor, F_DUPFD_CLOEXEC, 10)
        guard held >= 0 else { throw FreshNTFSMountError.systemCall(operation: "duplicate admitted device", code: errno) }
        var ownedDescriptor = held
        defer { if ownedDescriptor >= 0 { close(ownedDescriptor) } }
        var duplicate = stat()
        guard fstat(held, &duplicate) == 0, duplicate.st_dev == device.st_dev,
              duplicate.st_ino == device.st_ino, duplicate.st_rdev == device.st_rdev else {
            throw FreshNTFSMountError.invalidDescriptor
        }
        let token = issuedToken ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        guard sessions[token] == nil else { throw FreshNTFSMountError.unknownToken }
        let path = "/Volumes/TernDrive/" + token
        let inspectionCopy = inspectionDescriptor.map { fcntl($0, F_DUPFD_CLOEXEC, 10) }
        defer { if let inspectionCopy, inspectionCopy >= 0 { close(inspectionCopy) } }
        if let inspectionCopy, inspectionCopy < 0 { throw FreshNTFSMountError.invalidDescriptor }
        let secretCopy = secretPipeDescriptor.map { fcntl($0, F_DUPFD_CLOEXEC, 10) }
        defer { if let secretCopy, secretCopy >= 0 { close(secretCopy) } }
        if let secretCopy, secretCopy < 0 { throw FreshNTFSMountError.invalidDescriptor }
        let child = try spawn(userID: userID, groupID: group, token: token, descriptor: held, label: label,
                              configuration: configuration, inspectionDescriptor: inspectionCopy,
                              secretPipeDescriptor: secretCopy)
        sessions[token] = Session(token: token, path: path, userID: userID, pid: child.pid,
                                  retainedDescriptor: held, outputDescriptor: child.output, expectedAccess: access,
                                  cleansMountDirectory: configuration != nil)
        ownedDescriptor = -1
        // This task owns supervision, not the request task or XPC connection. It holds self alive.
        Task { await self.supervise(token) }
        for _ in 0..<150 {
            refresh(token)
            guard let session = sessions[token] else { throw FreshNTFSMountError.unknownToken }
            if session.state == .mountedWritable || session.state == .mountedReadOnly || session.waitStatus != nil || session.waitFailed {
                return session.status
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return sessions[token]!.status
    }

    /// Unmounts only this instance's observed mount without force, then confirms a clean child exit.
    /// Busy, substituted, disappeared, or otherwise uncertain instances retain their descriptor.
    public func normalUnmount(token: String) async throws -> FreshNTFSMountStatus {
        guard var session = sessions[token] else { throw FreshNTFSMountError.unknownToken }
        if session.state == .unmounted { return session.status }
        guard !session.unmountInProgress else { return session.status }
        session.unmountInProgress = true
        sessions[token] = session
        defer {
            if var current = sessions[token] { current.unmountInProgress = false; sessions[token] = current }
        }
        refresh(token)
        session = sessions[token]!
        do {
            if let observed = try Self.observedMount(path: session.path) {
                guard observed.belongs(to: session), let identity = session.mountIdentity,
                      identity == observed.identity else { return uncertain(token, "Mount identity changed; no unmount attempted.") }
                let path = session.path
                let result: (code: Int32, error: Int32) = await withCheckedContinuation { continuation in
                    unmountQueue.async {
                        // Recheck on the syscall queue as well, after any dispatch delay.
                        guard let current = try? Self.observedMount(path: path), current == observed else {
                            continuation.resume(returning: (-1, ESTALE))
                            return
                        }
                        continuation.resume(returning: Self.unmountByFilesystemID(observed))
                    }
                }
                guard result.code == 0 else {
                    return uncertain(token, "Normal unmount refused (errno=\(result.error)); worker retained.")
                }
                sessions[token]!.normalUnmountSucceeded = true
            } else if !session.normalUnmountSucceeded {
                return try reconcileExternalUnmount(token: token)
            }
        } catch {
            return uncertain(token, "Mount observation failed; no unmount attempted.")
        }
        for _ in 0..<150 {
            refresh(token)
            let current = sessions[token]!
            if current.state == .unmounted || current.waitFailed || current.waitStatus != nil { return current.status }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return uncertain(token, "Unmount completed but worker exit is not yet confirmed; descriptor retained.")
    }

    /// Refreshes OS evidence for a helper-issued token without replaying a mount or unmount.
    public func status(token: String) async -> FreshNTFSMountStatus? {
        guard sessions[token] != nil else { return nil }
        refresh(token)
        return sessions[token]?.status
    }

    /// Observes a completed external normal unmount without claiming this helper requested it or ejected media.
    /// A disappeared path alone, live child, abnormal exit or incomplete diagnostic stream retains ownership.
    public func reconcileExternalUnmount(token: String) throws -> FreshNTFSMountStatus {
        guard sessions[token] != nil else { throw FreshNTFSMountError.unknownToken }
        refresh(token)
        guard var session = sessions[token] else { throw FreshNTFSMountError.unknownToken }
        if session.state == .unmounted { return session.status }
        guard session.observedAnyMount, !session.unidentifiedMountObserved, session.mountIdentity != nil,
              let filesystemID = session.filesystemID, !filesystemID.isEmpty,
              session.waitStatus == 0, !session.waitFailed, !session.ioFailed, session.outputDescriptor < 0 else {
            return uncertain(token, "External unmount is unconfirmed; original worker ownership retained.")
        }
        for _ in 0..<2 {
            guard try Self.mountAbsent(path: session.path, filesystemID: filesystemID) else {
                return uncertain(token, "A mount still matches the original path or filesystem ID; ownership retained.")
            }
        }
        if session.retainedDescriptor >= 0 { close(session.retainedDescriptor) }
        session.retainedDescriptor = -1
        session.state = .unmounted
        removeEmptyMountDirectory(&session)
        session.append("\nExternal unmount observed: original mount absent, clean worker exit and diagnostic EOF. No whole-device eject claim.")
        sessions[token] = session
        return session.status
    }

    /// Reconciles a failed startup without replaying it or signaling any process.
    /// Only a reaped child, completed diagnostic stream and an absent mount that
    /// was never observed permit releasing this supervisor's descriptor duplicate.
    /// The caller still owns the media leases and must separately reconcile them.
    public func reconcileFailedStartup(token: String) async throws -> FreshNTFSMountStatus {
        guard sessions[token] != nil else { throw FreshNTFSMountError.unknownToken }
        refresh(token)
        guard var session = sessions[token] else { throw FreshNTFSMountError.unknownToken }
        if session.state == .unmounted { return session.status }
        guard !session.unmountInProgress, !session.observedAnyMount, session.mountIdentity == nil,
              session.waitStatus != nil, !session.waitFailed, !session.ioFailed,
              session.outputDescriptor < 0 else {
            return uncertain(token, "Failed startup is not fully reconciled; descriptor retained.")
        }
        guard try Self.observedMount(path: session.path) == nil else {
            return uncertain(token, "Mount present during startup reconciliation; descriptor retained.")
        }
        if session.retainedDescriptor >= 0 { close(session.retainedDescriptor) }
        session.retainedDescriptor = -1
        session.state = .unmounted
        removeEmptyMountDirectory(&session)
        session.append("\nFailed startup reconciled: child reaped, diagnostic EOF, no mount observed or present. No mount retry performed.")
        sessions[token] = session
        return session.status
    }

    /// Settles a supervisor after an external disappearance, without claiming clean unmount.
    /// The executor must additionally prove its original media terminated before releasing leases.
    public func reconcileExternalRemoval(token: String) throws -> FreshNTFSMountStatus {
        guard sessions[token] != nil else { throw FreshNTFSMountError.unknownToken }
        refresh(token)
        guard var session = sessions[token] else { throw FreshNTFSMountError.unknownToken }
        guard !session.unmountInProgress, !session.unidentifiedMountObserved,
              !session.observedAnyMount || session.filesystemID != nil,
              session.waitStatus != nil, !session.waitFailed,
              !session.ioFailed, session.outputDescriptor < 0 else {
            return uncertain(token, "External removal is uncertain: child reaping or diagnostic EOF is unconfirmed.")
        }
        // A filesystem can survive at a different path. The original fsid and protected path
        // must both be absent from complete successful mount-table observations.
        for _ in 0..<2 {
            guard try Self.mountAbsent(path: session.path, filesystemID: session.filesystemID) else {
                return uncertain(token, "A mount still matches the owned path or filesystem identity; resources retained.")
            }
        }
        if session.retainedDescriptor >= 0 { close(session.retainedDescriptor) }
        session.retainedDescriptor = -1
        session.state = .resourcesReleased
        removeEmptyMountDirectory(&session)
        session.append("\nExternal removal reconciled: owned child reaped, diagnostic EOF, original mount absent. No clean-eject claim.")
        sessions[token] = session
        return session.status
    }

    private func supervise(_ token: String) async {
        while let session = sessions[token], session.retainedDescriptor >= 0 {
            refresh(token)
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func refresh(_ token: String) {
        guard var session = sessions[token], session.retainedDescriptor >= 0 else { return }
        drain(&session)
        if session.waitStatus == nil && !session.waitFailed {
            var status: Int32 = 0
            let result = waitpid(session.pid, &status, WNOHANG)
            if result == session.pid { session.waitStatus = status }
            else if result < 0 && errno != EINTR {
                session.waitFailed = true
                session.append("\nWorker wait failed (errno=\(errno)); descriptor retained.")
            }
        }
        do {
            // Observe after waitpid: a successful mount can race the worker's exit.
            if let observed = try Self.observedMount(path: session.path) {
                session.observedAnyMount = true
                if observed.belongs(to: session), session.mountIdentity == nil || session.mountIdentity == observed.identity {
                    session.mountIdentity = observed.identity
                    session.filesystemID = observed.filesystemID
                    if observed.writable == (session.expectedAccess == .readWrite),
                       session.waitStatus == nil, !session.waitFailed, !session.ioFailed {
                        session.state = observed.writable ? .mountedWritable : .mountedReadOnly
                    } else { session.state = .outcomeUnknown }
                } else {
                    session.unidentifiedMountObserved = true
                    session.state = .outcomeUnknown
                }
            } else if session.normalUnmountSucceeded, session.waitStatus == 0, !session.waitFailed,
                      !session.ioFailed, session.outputDescriptor < 0 {
                close(session.retainedDescriptor)
                session.retainedDescriptor = -1
                session.state = .unmounted
                removeEmptyMountDirectory(&session)
            } else { session.state = .outcomeUnknown }
        } catch { session.state = .outcomeUnknown }
        sessions[token] = session
    }

    private func uncertain(_ token: String, _ detail: String) -> FreshNTFSMountStatus {
        sessions[token]!.state = .outcomeUnknown
        sessions[token]!.append("\n" + detail)
        return sessions[token]!.status
    }

    /// Only a fresh helper-issued token under root-controlled ancestors can be removed, and only empty.
    /// A directory cleanup failure never turns into recursive deletion or a worker signal.
    private func removeEmptyMountDirectory(_ session: inout Session) {
        guard session.cleansMountDirectory, session.retainedDescriptor < 0,
              session.waitStatus != nil, session.outputDescriptor < 0,
              session.token.count == 32, session.token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              session.path == "/Volumes/TernDrive/" + session.token else { return }
        var parent = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { return }
        defer { close(parent) }
        for component in ["Volumes", "TernDrive"] {
            let next = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return }
            close(parent); parent = next
            var info = stat()
            guard fstat(parent, &info) == 0, info.st_uid == 0, info.st_mode & 0o022 == 0,
                  let acl = acl_get_fd_np(parent, ACL_TYPE_EXTENDED) else { return }
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            var entry: acl_entry_t?
            errno = 0
            // Directory namespace ACLs must be absent; permissions alone cannot prove root-only naming.
            guard acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1, errno == EINVAL else { return }
        }
        var before = stat()
        if fstatat(parent, session.token, &before, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno != ENOENT { session.append("\nEmpty mount-directory observation failed; left in place.") }
            return
        }
        guard before.st_mode & S_IFMT == S_IFDIR, before.st_uid == session.userID,
              before.st_mode & 0o077 == 0 else { return }
        let child = openat(parent, session.token, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { return }
        defer { close(child) }
        var held = stat(), current = stat()
        guard fstat(child, &held) == 0, fstatat(parent, session.token, &current, AT_SYMLINK_NOFOLLOW) == 0,
              held.st_dev == before.st_dev, held.st_ino == before.st_ino,
              current.st_dev == before.st_dev, current.st_ino == before.st_ino else { return }
        if unlinkat(parent, session.token, AT_REMOVEDIR) != 0 {
            session.append("\nEmpty mount-directory cleanup refused; directory left in place.")
        }
    }

    private func primaryGroup(for userID: UInt32) throws -> UInt32 {
        guard userID > 0, userID < UInt32.max else { throw FreshNTFSMountError.invalidUser }
        var entry = passwd(), result: UnsafeMutablePointer<passwd>?
        var bytes = [CChar](repeating: 0, count: 65_536)
        let error = getpwuid_r(userID, &entry, &bytes, bytes.count, &result)
        guard error == 0, result != nil, entry.pw_uid == userID, entry.pw_gid < UInt32.max else {
            throw FreshNTFSMountError.invalidUser
        }
        return entry.pw_gid
    }

    private func spawn(userID: UInt32, groupID: UInt32, token: String, descriptor: Int32,
                       label: NTFSMountLabel, configuration: ExistingMountProviderConfiguration? = nil,
                       inspectionDescriptor: Int32? = nil,
                       secretPipeDescriptor: Int32? = nil) throws -> (pid: Int32, output: Int32) {
        var pipeDescriptors = [Int32](repeating: -1, count: 2)
        guard pipe(&pipeDescriptors) == 0 else { throw FreshNTFSMountError.systemCall(operation: "pipe", code: errno) }
        let reader = fcntl(pipeDescriptors[0], F_DUPFD_CLOEXEC, 10)
        let writer = fcntl(pipeDescriptors[1], F_DUPFD_CLOEXEC, 10)
        let pipeError = errno
        close(pipeDescriptors[0]); close(pipeDescriptors[1])
        guard reader >= 0, writer >= 0 else {
            if reader >= 0 { close(reader) }; if writer >= 0 { close(writer) }
            throw FreshNTFSMountError.systemCall(operation: "duplicate pipe", code: pipeError)
        }
        var parentReader = reader
        defer { if parentReader >= 0 { close(parentReader) }; close(writer) }
        guard fcntl(reader, F_SETFL, O_NONBLOCK) == 0 else {
            throw FreshNTFSMountError.systemCall(operation: "nonblocking diagnostics", code: errno)
        }
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        let actionsResult = posix_spawn_file_actions_init(&actions)
        guard actionsResult == 0 else { throw FreshNTFSMountError.systemCall(operation: "spawn actions", code: actionsResult) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let attributesResult = posix_spawnattr_init(&attributes)
        guard attributesResult == 0 else { throw FreshNTFSMountError.systemCall(operation: "spawn attributes", code: attributesResult) }
        defer { posix_spawnattr_destroy(&attributes) }
        var settings = [
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0),
            posix_spawn_file_actions_adddup2(&actions, descriptor, 3),
            posix_spawn_file_actions_adddup2(&actions, writer, STDOUT_FILENO),
            posix_spawn_file_actions_adddup2(&actions, writer, STDERR_FILENO),
            posix_spawn_file_actions_addclose(&actions, descriptor),
            posix_spawn_file_actions_addclose(&actions, reader),
            posix_spawn_file_actions_addclose(&actions, writer),
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)),
            posix_spawnattr_setpgroup(&attributes, 0),
        ]
        if let inspectionDescriptor {
            settings.append(posix_spawn_file_actions_adddup2(&actions, inspectionDescriptor, 4))
            settings.append(posix_spawn_file_actions_addclose(&actions, inspectionDescriptor))
        }
        if let secretPipeDescriptor {
            settings.append(posix_spawn_file_actions_adddup2(&actions, secretPipeDescriptor, 4))
            settings.append(posix_spawn_file_actions_addclose(&actions, secretPipeDescriptor))
        }
        guard let error = settings.first(where: { $0 != 0 }) else {
            let launcher = configuration?.launcher.path ?? Self.launcher
            var arguments = [launcher, configuration?.backend.command ?? "mount-kernel"]
            if configuration?.backend == .extReadOnly { arguments.append("ext") }
            if configuration?.backend == .btrfsReadOnly { arguments.append("btrfs") }
            arguments.append(contentsOf: [String(userID), String(groupID), token])
            if configuration?.backend.usesLabel ?? true { arguments.append(label.rawValue) }
            let environment = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C", "TMPDIR=/tmp"]
            let argv = arguments.map { strdup($0) } + [nil]
            let envp = environment.map { strdup($0) } + [nil]
            defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
            guard argv.dropLast().allSatisfy({ $0 != nil }), envp.dropLast().allSatisfy({ $0 != nil }) else {
                throw FreshNTFSMountError.systemCall(operation: "spawn arguments", code: ENOMEM)
            }
            var pid: pid_t = 0
            let error = argv.withUnsafeBufferPointer { argv in
                envp.withUnsafeBufferPointer { envp in
                    posix_spawn(&pid, launcher, &actions, &attributes, argv.baseAddress!, envp.baseAddress!)
                }
            }
            guard error == 0 else { throw FreshNTFSMountError.systemCall(operation: "spawn launcher", code: error) }
            parentReader = -1
            return (pid, reader)
        }
        throw FreshNTFSMountError.systemCall(operation: "configure spawn", code: error)
    }

    private enum ArtifactKind {
        case executable(setuid: Bool)
        case volumeIcon

        func accepts(_ info: stat) -> Bool {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return false }
            switch self {
            case .executable(let setuid):
                return info.st_mode & 0o6000 == (setuid ? 0o4000 : 0) &&
                    info.st_mode & 0o100 != 0 && info.st_size <= 67_108_864
            case .volumeIcon:
                return info.st_mode & 0o7111 == 0 && info.st_size <= 2_097_152
            }
        }
    }

    private func verifyArtifact(_ path: String, digest: String, kind: ArtifactKind) throws {
        var directory = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw FreshNTFSMountError.untrustedLauncher }
        defer { close(directory) }
        let components = path.split(separator: "/")
        for (index, component) in components.enumerated() {
            let last = index == components.count - 1
            let next = openat(directory, String(component), O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (last ? 0 : O_DIRECTORY))
            guard next >= 0 else { throw FreshNTFSMountError.untrustedLauncher }
            close(directory); directory = next
            var info = stat()
            guard let security = filesec_init() else { throw FreshNTFSMountError.untrustedLauncher }
            defer { filesec_free(security) }
            guard fstatx_np(directory, &info, security) == 0, info.st_uid == 0, info.st_mode & 0o022 == 0,
                  !last || kind.accepts(info) else {
                throw FreshNTFSMountError.untrustedLauncher
            }
            var hasACL: Int32 = 0
            guard filesec_query_property(security, FILESEC_ACL, &hasACL) == 0 else { throw FreshNTFSMountError.untrustedLauncher }
            if hasACL != 0 {
                var acl: acl_t?
                guard filesec_get_property(security, FILESEC_ACL, &acl) == 0, let acl else { throw FreshNTFSMountError.untrustedLauncher }
                defer { acl_free(UnsafeMutableRawPointer(acl)) }
                var entry: acl_entry_t?, count = 0
                var index = Int32(ACL_FIRST_ENTRY.rawValue)
                while true {
                    errno = 0
                    let result = acl_get_entry(acl, index, &entry)
                    if result == -1 && errno == EINVAL { break }
                    var tag = ACL_UNDEFINED_TAG
                    guard result == 0, let entry, count < 128, acl_get_tag_type(entry, &tag) == 0,
                          tag == ACL_EXTENDED_DENY else { throw FreshNTFSMountError.untrustedLauncher }
                    count += 1; index = Int32(ACL_NEXT_ENTRY.rawValue)
                }
            }
        }
        var hash = SHA256(), bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(directory, &bytes, bytes.count)
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; throw FreshNTFSMountError.untrustedLauncher }
            bytes.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                }
            }
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest else {
            throw FreshNTFSMountError.untrustedLauncher
        }
    }

    private nonisolated static func observedMount(path: String) throws -> Mount? {
        var pointer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&pointer, MNT_NOWAIT)
        guard count > 0, let pointer else { throw FreshNTFSMountError.systemCall(operation: "mount table", code: errno) }
        defer { free(pointer) }
        let matches = (0..<Int(count)).compactMap { index -> Mount? in
            let value = Mount(pointer[index])
            return value.path == path ? value : nil
        }
        guard matches.count <= 1 else { throw FreshNTFSMountError.invalidDescriptor }
        guard let mount = matches.first else { return nil }
        // A root open of an owner-only FUSE mount can be denied. Query the OS table again
        // without opening the filesystem, using an independent caller-owned buffer.
        var current: UnsafeMutablePointer<statfs>?
        let currentCount = getmntinfo_r_np(&current, MNT_NOWAIT)
        guard currentCount > 0, let current else {
            throw FreshNTFSMountError.systemCall(operation: "mount identity", code: errno)
        }
        defer { free(current) }
        let currentMatches = (0..<Int(currentCount)).map { Mount(current[$0]) }.filter { $0.path == path }
        guard currentMatches == [mount] else { throw FreshNTFSMountError.invalidDescriptor }
        return mount
    }

    private nonisolated static func mountAbsent(path: String, filesystemID: String?) throws -> Bool {
        var pointer: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&pointer, MNT_NOWAIT)
        guard count > 0, let pointer else { throw FreshNTFSMountError.systemCall(operation: "mount table", code: errno) }
        defer { free(pointer) }
        return !(0..<Int(count)).contains { index in
            let mount = Mount(pointer[index])
            return mount.path == path || (filesystemID != nil && mount.filesystemID == filesystemID)
        }
    }

    /// The public ctlbyfsid selector takes a kernel mount reference before unmounting.
    /// Never fall back to a pathname when this interface is absent or refuses the request.
    private nonisolated static func unmountByFilesystemID(_ mount: Mount) -> (code: Int32, error: Int32) {
        var mib = [Int32](repeating: 0, count: Int(CTL_MAXNAME))
        var count = mib.count - 1
        guard sysctlnametomib("vfs.generic.ctlbyfsid", &mib, &count) == 0 else { return (-1, errno) }
        guard count > 0, count < mib.count else { return (-1, EINVAL) }
        mib[count] = VFS_CTL_UMOUNT
        var flags: Int32 = 0
        var request = vfsidctl()
        request.vc_vers = VFS_CTL_VERS1
        request.vc_fsid.val = (mount.fsid0, mount.fsid1)
        request.vc_len = MemoryLayout<Int32>.size
        return withUnsafeMutablePointer(to: &flags) { flagsPointer in
            request.vc_ptr = UnsafeMutableRawPointer(flagsPointer)
            return withUnsafeMutablePointer(to: &request) { requestPointer in
                mib.withUnsafeMutableBufferPointer { name in
                    let code = sysctl(name.baseAddress, UInt32(count + 1), nil, nil,
                                      requestPointer, MemoryLayout<vfsidctl>.size)
                    return (code, code == 0 ? 0 : errno)
                }
            }
        }
    }

    private func drain(_ session: inout Session) {
        guard session.outputDescriptor >= 0 else { return }
        var bytes = [UInt8](repeating: 0, count: 4096)
        // Bound each sweep as well as retained bytes; a noisy child cannot monopolize supervision.
        for _ in 0..<32 {
            let count = read(session.outputDescriptor, &bytes, bytes.count)
            if count > 0 { session.append(Data(bytes.prefix(count))) }
            else if count == 0 { close(session.outputDescriptor); session.outputDescriptor = -1; return }
            else if errno == EINTR { continue }
            else if errno == EAGAIN || errno == EWOULDBLOCK { return }
            else { session.ioFailed = true; return }
        }
    }

    private struct Mount: Equatable, Sendable {
        let path: String, source: String, type: String, identity: Data
        let filesystemID: String
        let fsid0: Int32, fsid1: Int32
        let owner: UInt32
        let writable: Bool
        let restricted: Bool
        init(_ information: statfs) {
            var value = information
            func text<T>(_ tuple: inout T) -> String {
                withUnsafeBytes(of: &tuple) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            }
            path = text(&value.f_mntonname); source = text(&value.f_mntfromname); type = text(&value.f_fstypename)
            identity = withUnsafeBytes(of: &value.f_fsid) { Data($0) }
            filesystemID = "\(value.f_fsid.val.0):\(value.f_fsid.val.1)"
            fsid0 = value.f_fsid.val.0; fsid1 = value.f_fsid.val.1
            owner = value.f_owner; writable = value.f_flags & UInt32(MNT_RDONLY) == 0
            let required = UInt32(MNT_NOSUID | MNT_NODEV | MNT_NOEXEC)
            restricted = value.f_flags & required == required
        }
        func belongs(to session: Session) -> Bool {
            path == session.path && source == "/dev/fd/3" && type == "macfuse" && owner == session.userID && restricted
        }
    }

    private struct Session {
        let token: String, path: String
        let userID: UInt32
        let pid: Int32
        var retainedDescriptor: Int32
        var outputDescriptor: Int32
        var expectedAccess: MountAccessMode = .readWrite
        var cleansMountDirectory = false
        var state: FreshNTFSMountState = .outcomeUnknown
        var mountIdentity: Data?
        var observedAnyMount = false
        var unidentifiedMountObserved = false
        var filesystemID: String?
        var waitStatus: Int32?
        var waitFailed = false, ioFailed = false, normalUnmountSucceeded = false, unmountInProgress = false
        var diagnostics = Data()
        var truncated = false
        mutating func append(_ text: String) { append(Data(text.utf8)) }
        mutating func append(_ data: Data) {
            let count = min(data.count, max(0, 65_536 - diagnostics.count))
            diagnostics.append(data.prefix(count)); if count < data.count { truncated = true }
        }
        var status: FreshNTFSMountStatus {
            let signal = waitStatus.map { $0 & 0x7f }
            return .init(token: token, state: state, processID: pid, mountpoint: path, filesystemID: filesystemID, userID: userID,
                         diagnostics: String(decoding: diagnostics, as: UTF8.self), diagnosticsTruncated: truncated,
                         exitCode: signal == 0 ? waitStatus.map { ($0 >> 8) & 0xff } : nil,
                         signal: signal.flatMap { $0 == 0 ? nil : $0 })
        }
    }
}
