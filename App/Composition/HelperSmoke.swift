import Foundation
import HelperClient
import OperationContracts
import DiskDomain
import BootMediaKit
import CryptoKit
import Darwin

/// Explicit local setup modes plus one user-authorized, fixed-attachment operation.
/// No mode accepts caller-provided paths, disk names, labels, or options.
@MainActor
enum HelperSmoke {
    private static let reportQueue = DispatchQueue(label: "TernDrive.HelperSmokeReport", qos: .utility)
    private static let flags: Set<String> = ["--helper-register-smoke", "--helper-unregister-smoke", "--helper-recover-unstarted-smoke", "--helper-recover-owned-fixture-smoke", "--helper-recover-legacy-removal-smoke", "--helper-inspect-legacy-removal-smoke", "--helper-authorize-smoke", "--helper-smoke", "--helper-boot-filehandle-smoke", "--helper-qualify-owned-image", "--format-lexar-smoke", "--eject-lexar-smoke"]
    static var isRequested: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return FixtureLaunch(arguments: arguments).name == nil && !flags.isDisjoint(with: arguments)
    }

    static func runIfRequested(arguments: [String] = ProcessInfo.processInfo.arguments) async -> Bool {
        guard FixtureLaunch(arguments: arguments).name == nil else { return false }
        let registration = arguments.contains("--helper-register-smoke")
        let recoverUnstarted = arguments.contains("--helper-recover-unstarted-smoke")
        let recoverOwnedFixture = arguments.contains("--helper-recover-owned-fixture-smoke")
        let recoverLegacyRemoval = arguments.contains("--helper-recover-legacy-removal-smoke")
        let inspectLegacyRemoval = arguments.contains("--helper-inspect-legacy-removal-smoke")
        let unregistration = arguments.contains("--helper-unregister-smoke")
        let authorization = arguments.contains("--helper-authorize-smoke")
        let qualification = arguments.contains("--helper-qualify-owned-image")
        let bootFileHandle = arguments.contains("--helper-boot-filehandle-smoke")
        let lexar = arguments.contains("--format-lexar-smoke")
        let ejectLexar = arguments.contains("--eject-lexar-smoke")
        let requested = flags.intersection(arguments)
        guard !requested.isEmpty else { return false }
        var report = Report(mode: requested.sorted().joined(separator: ","))
        let client: AuthenticatedHelperClient
        if unregistration { client = .forMaintenance() }
        else if recoverOwnedFixture { client = .forKnownFailedFixture() }
        else { client = AuthenticatedHelperClient() }
        defer { client.disconnect() }
        do {
            guard requested.count == 1 else { throw HelperFailure.malformedRequest }
            let setup = HelperSetup()
            if recoverUnstarted {
                try await setup.unregisterKnownUnstartedBuild()
                report.setupState = setup.state.rawValue
                report.status = "known-unstarted-helper-registration-removed"
            } else if inspectLegacyRemoval {
                try await setup.inspectKnownExternallyRemovedBuild()
                report.setupState = setup.state.rawValue
                report.status = "legacy-post-reboot-maintenance-preflight-passed"
            } else if recoverLegacyRemoval {
                try await setup.unregisterKnownExternallyRemovedBuild()
                report.setupState = setup.state.rawValue
                report.status = "legacy-post-reboot-helper-registration-removed"
            } else if registration {
                try await setup.register()
                report.setupState = setup.state.rawValue
                report.status = "registration-request-completed"
            } else {
                report.setupState = setup.state.rawValue
                let handshake = try await client.connect()
                report.protocolVersion = handshake.version
                report.mutationAvailable = handshake.mutationAvailable
                if bootFileHandle {
                    try await inspectBootFileHandleTransport(client: client, handshake: handshake, report: &report)
                } else if recoverOwnedFixture {
                    try await setup.unregisterKnownFailedFixture(client: client)
                    report.setupState = setup.state.rawValue
                    report.status = "known-failed-owned-fixture-helper-registration-removed"
                } else if ejectLexar {
                    try await ejectFormattedLexar(client: client, report: &report)
                } else if lexar {
                    try await formatAuthorizedLexar(client: client, handshake: handshake, report: &report)
                } else if qualification {
                    try await qualifyOwnedImage(client: client, report: &report)
                } else if unregistration {
                    try await setup.unregister(client: client)
                    report.setupState = setup.state.rawValue
                    report.status = "quiescent-unregistration-request-completed"
                } else if authorization {
                    let broker = FormatAuthorization()
                    let lease = try await broker.requestFormatRight()
                    do {
                        let response = try await client.request(.checkFormatAuthorization(lease.externalForm))
                        guard case .authorizationVerified = response else { throw HelperFailure.incompatibleProtocol }
                        await broker.release(lease.id)
                    } catch {
                        await broker.release(lease.id)
                        throw error
                    }
                    report.status = "authenticated-root-scoped-authorization-passed"
                } else {
                    let response = try await client.request(.catalog)
                    guard case .catalog(let catalog) = response else { throw HelperFailure.incompatibleProtocol }
                    report.catalogRevision = catalog.revision
                    report.diskCount = catalog.disks.count
                    report.protectionComplete = catalog.protectionComplete
                    report.status = "authenticated-root-handshake-and-catalog-passed"
                }
            }
        } catch {
            report.status = report.commitRequestID == nil ? "failed" : "operation-outcome-unknown"
            report.failure = (error as? HelperFailure)?.rawValue ?? "unexpected-error"
            report.errorDomain = (error as NSError).domain
            report.errorCode = (error as NSError).code
        }
        do {
            let url = try await write(report)
            print("TernDrive helper diagnostic: \(url.path)")
        } catch {
            print("TernDrive helper diagnostic could not write its local report.")
        }
        return true
    }

    /// A nonexistent target stops before source parsing or target acquisition.
    /// No catalog target is selected, authorized, committed, attached or written.
    private static func inspectBootFileHandleTransport(client: AuthenticatedHelperClient,
                                                       handshake: HelperHandshake, report: inout Report) async throws {
        var result = BootFileHandleReport(helperEpoch: handshake.helperEpoch, sessionID: handshake.sessionID)
        report.bootFileHandle = result
        guard case let .bootFlashAvailability(availability) = try await client.request(.bootFlashAvailability) else {
            throw HelperFailure.incompatibleProtocol
        }
        guard availability.available, availability.supportedKinds.contains(.linuxHybrid) else {
            result.blocked = "boot-writer-unavailable"
            report.bootFileHandle = result
            report.status = "boot-filehandle-transport-blocked"
            return
        }
        let fixture = try await makeBootHandleFixture()
        result.fixtureDirectoryName = fixture.directoryName
        result.fixtureDevice = UInt64(UInt32(bitPattern: fixture.fileDevice))
        result.fixtureInode = UInt64(fixture.fileInode)
        result.fixtureSHA256Before = fixture.sha256
        let target = DiskIdentity(helperEpoch: handshake.helperEpoch, attachmentID: UUID(), generation: UInt64.max,
                                  bsdName: "terndrive-no-device-" + UUID().uuidString, registryEntryID: nil)
        result.syntheticTarget = target
        let image = BootImageDescriptor(kind: .linuxHybrid, logicalByteCount: 512,
            ranges: [.init(offset: 0, byteCount: 512, sha256: fixture.sha256)], sourceISOHash: fixture.sha256)
        do {
            do {
                _ = try await client.prepareBootFlash(target: target, image: image, source: fixture.readOnly,
                                                     requestID: result.readOnlyRequestID)
                throw HelperFailure.outcomeUnknown
            } catch let failure as HelperFailure {
                result.readOnlyRefusal = failure.rawValue
                if failure == .operationBusy || failure == .providerUnqualified {
                    result.blocked = failure.rawValue
                } else if failure != .targetChanged { throw failure }
            }
            if result.blocked == nil {
                do {
                    _ = try await client.prepareBootFlash(target: target, image: image, source: fixture.readWrite,
                                                         requestID: result.readWriteRequestID)
                    throw HelperFailure.outcomeUnknown
                } catch let failure as HelperFailure {
                    result.readWriteRefusal = failure.rawValue
                    guard failure == .malformedRequest else { throw failure }
                }
            }
        } catch {
            result.failure = (error as? HelperFailure)?.rawValue ?? "transport-error"
            // This also revokes any unexpected, uncommitted preparation.
            client.disconnect()
        }
        do {
            result.fixtureSHA256After = try await removeBootHandleFixture(fixture)
            result.fixtureUnchanged = result.fixtureSHA256After == result.fixtureSHA256Before
            result.fixtureRemoved = true
        } catch {
            result.failure = "fixture-cleanup-refused"
        }
        result.passed = result.blocked == nil && result.failure == nil &&
            result.readOnlyRefusal == HelperFailure.targetChanged.rawValue &&
            result.readWriteRefusal == HelperFailure.malformedRequest.rawValue &&
            result.fixtureUnchanged && result.fixtureRemoved
        report.bootFileHandle = result
        report.status = result.passed ? "boot-filehandle-transport-passed" :
            (result.blocked == nil ? "boot-filehandle-transport-failed" : "boot-filehandle-transport-blocked")
    }

    private struct BootHandleFixture: Sendable {
        let parent: FileHandle, directory: FileHandle, readOnly: FileHandle, readWrite: FileHandle
        let directoryName: String
        let directoryDevice: dev_t, directoryInode: ino_t
        let fileDevice: dev_t, fileInode: ino_t
        let sha256: String
    }

    private static func makeBootHandleFixture() async throws -> BootHandleFixture {
        try await withCheckedThrowingContinuation { continuation in
            reportQueue.async {
                continuation.resume(with: Result {
                    let parent = open(FileManager.default.temporaryDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard parent >= 0 else { throw HelperFailure.persistenceFailure }
                    var directory: Int32 = -1, writable: Int32 = -1, readable: Int32 = -1
                    var createdDirectory = false, createdFile = false, returned = false
                    let name = "TernDrive-boot-filehandle-" + UUID().uuidString
                    defer {
                        if !returned {
                            if readable >= 0 { close(readable) }
                            if writable >= 0 { close(writable) }
                            if createdFile && directory >= 0 { _ = unlinkat(directory, "source.bin", 0) }
                            if directory >= 0 { close(directory) }
                            if createdDirectory { _ = unlinkat(parent, name, AT_REMOVEDIR) }
                            close(parent)
                        }
                    }
                    var parentInfo = stat()
                    guard fstat(parent, &parentInfo) == 0, parentInfo.st_uid == getuid(),
                          parentInfo.st_mode & S_IFMT == S_IFDIR, parentInfo.st_mode & 0o022 == 0,
                          mkdirat(parent, name, 0o700) == 0 else { throw HelperFailure.persistenceFailure }
                    createdDirectory = true
                    directory = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    var directoryInfo = stat()
                    guard directory >= 0, fstat(directory, &directoryInfo) == 0,
                          directoryInfo.st_uid == getuid(), directoryInfo.st_mode & 0o777 == 0o700 else {
                        throw HelperFailure.persistenceFailure
                    }
                    writable = openat(directory, "source.bin", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                    guard writable >= 0 else { throw HelperFailure.persistenceFailure }
                    createdFile = true
                    let bytes = (0..<512).map { UInt8(truncatingIfNeeded: $0) }
                    try bytes.withUnsafeBytes { buffer in
                        var done = 0
                        while done < buffer.count {
                            let count = Darwin.write(writable, buffer.baseAddress!.advanced(by: done), buffer.count - done)
                            if count < 0 && errno == EINTR { continue }
                            guard count > 0 else { throw HelperFailure.persistenceFailure }
                            done += count
                        }
                    }
                    guard fsync(writable) == 0 else { throw HelperFailure.persistenceFailure }
                    readable = openat(directory, "source.bin", O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                    var rw = stat(), ro = stat()
                    guard readable >= 0, fstat(writable, &rw) == 0, fstat(readable, &ro) == 0,
                          rw.st_mode & S_IFMT == S_IFREG, rw.st_uid == getuid(), rw.st_nlink == 1,
                          rw.st_mode & 0o777 == 0o600, rw.st_size == 512,
                          rw.st_dev == ro.st_dev, rw.st_ino == ro.st_ino,
                          fcntl(readable, F_GETFL) & O_ACCMODE == O_RDONLY,
                          fcntl(writable, F_GETFL) & O_ACCMODE == O_RDWR else { throw HelperFailure.persistenceFailure }
                    let hash = SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
                    returned = true
                    return BootHandleFixture(parent: FileHandle(fileDescriptor: parent, closeOnDealloc: true),
                        directory: FileHandle(fileDescriptor: directory, closeOnDealloc: true),
                        readOnly: FileHandle(fileDescriptor: readable, closeOnDealloc: true),
                        readWrite: FileHandle(fileDescriptor: writable, closeOnDealloc: true), directoryName: name,
                        directoryDevice: directoryInfo.st_dev, directoryInode: directoryInfo.st_ino,
                        fileDevice: rw.st_dev, fileInode: rw.st_ino, sha256: hash)
                })
            }
        }
    }

    private static func removeBootHandleFixture(_ fixture: BootHandleFixture) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            reportQueue.async {
                continuation.resume(with: Result {
                    defer {
                        try? fixture.readOnly.close(); try? fixture.readWrite.close()
                        try? fixture.directory.close(); try? fixture.parent.close()
                    }
                    let directory = fixture.directory.fileDescriptor, parent = fixture.parent.fileDescriptor
                    var ownDirectory = stat(), namedDirectory = stat(), file = stat()
                    guard fstat(directory, &ownDirectory) == 0,
                          ownDirectory.st_dev == fixture.directoryDevice, ownDirectory.st_ino == fixture.directoryInode,
                          ownDirectory.st_uid == getuid(), ownDirectory.st_mode & 0o777 == 0o700,
                          fstatat(parent, fixture.directoryName, &namedDirectory, AT_SYMLINK_NOFOLLOW) == 0,
                          namedDirectory.st_dev == ownDirectory.st_dev, namedDirectory.st_ino == ownDirectory.st_ino,
                          fstatat(directory, "source.bin", &file, AT_SYMLINK_NOFOLLOW) == 0 else { throw HelperFailure.targetChanged }
                    for descriptor in [fixture.readOnly.fileDescriptor, fixture.readWrite.fileDescriptor] {
                        var observed = stat()
                        guard fstat(descriptor, &observed) == 0,
                              observed.st_dev == fixture.fileDevice, observed.st_ino == fixture.fileInode,
                              observed.st_mode & S_IFMT == S_IFREG, observed.st_uid == getuid(),
                              observed.st_size == 512, observed.st_nlink == 1,
                              file.st_dev == observed.st_dev, file.st_ino == observed.st_ino else { throw HelperFailure.targetChanged }
                    }
                    var bytes = [UInt8](repeating: 0, count: 512)
                    try bytes.withUnsafeMutableBytes { buffer in
                        var done = 0
                        while done < buffer.count {
                            let count = pread(fixture.readOnly.fileDescriptor, buffer.baseAddress!.advanced(by: done), buffer.count - done, off_t(done))
                            if count < 0 && errno == EINTR { continue }
                            guard count > 0 else { throw HelperFailure.persistenceFailure }
                            done += count
                        }
                    }
                    let hash = SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
                    guard hash == fixture.sha256 else { throw HelperFailure.planMismatch }
                    try fixture.readOnly.close(); try fixture.readWrite.close()
                    guard unlinkat(directory, "source.bin", 0) == 0,
                          unlinkat(parent, fixture.directoryName, AT_REMOVEDIR) == 0 else { throw HelperFailure.persistenceFailure }
                    return hash
                })
            }
        }
    }

    private struct BootFileHandleReport: Encodable, Sendable {
        let scope = "Authenticated NSFileHandle transport and descriptor access-mode refusal only; no image parser, boot, write, mount or physical-device qualification"
        let helperEpoch: UUID, sessionID: UUID
        let readOnlyRequestID = UUID(), readWriteRequestID = UUID()
        let catalogTargetSelected = false, authorizationRequested = false, commitRequested = false
        let mediaAttached = false, deviceWritten = false
        var syntheticTarget: DiskIdentity?
        var fixtureDirectoryName: String?
        var fixtureDevice: UInt64?, fixtureInode: UInt64?
        var fixtureSHA256Before: String?, fixtureSHA256After: String?
        var readOnlyRefusal: String?, readWriteRefusal: String?
        var fixtureUnchanged = false, fixtureRemoved = false, passed = false
        var blocked: String?, failure: String?
    }

    private static func ejectFormattedLexar(client: AuthenticatedHelperClient, report: inout Report) async throws {
        let prior = try await readLexarRecovery()
        guard let plan = prior.preparedPlan, let operation = prior.operation,
              plan.draft.target.registryEntryID == 4_294_971_072,
              plan.wholeDiskLayout?.geometry.sizeBytes == 124_623_257_600,
              plan.draft.scope == .wholeDisk, plan.draft.filesystem == .ntfs,
              plan.draft.scheme == .gpt, plan.draft.label == "LEXAR MEDIA" else { throw HelperFailure.targetChanged }
        guard case .status(let current) = try await client.request(.status(operationID: operation.operationID, afterSequence: 0)) else { throw HelperFailure.incompatibleProtocol }
        let digest = try PlanFingerprint.digest(plan)
        guard plan.digest == digest, current.planDigest == digest else { throw HelperFailure.planMismatch }
        report.preparedPlan = plan
        report.commitRequestID = prior.commitRequestID
        report.operation = current
        if current.phase == .ejectedOwned {
            report.status = "lexar-operation-was-already-ejected"
            return
        }
        guard current.phase == .mountedWritable, current.mount?.ownerUserID == getuid() else { throw HelperFailure.operationBusy }
        report.status = "lexar-normal-unmount-and-eject-request-about-to-send"
        _ = try await write(report)
        guard case .status(var status) = try await client.request(.unmountFreshlyFormatted(operationID: current.operationID)) else { throw HelperFailure.incompatibleProtocol }
        for _ in 0..<120 {
            report.operation = status
            report.status = status.phase == .ejectedOwned ? "lexar-ejected-safe-to-remove" : "lexar-eject-\(status.phase.rawValue)"
            _ = try await write(report)
            guard !status.phase.isTerminal else { return }
            try await Task.sleep(for: .seconds(1))
            guard case .status(let value) = try await client.request(.status(operationID: status.operationID, afterSequence: status.latestSequence)) else { throw HelperFailure.incompatibleProtocol }
            status = value
        }
        report.status = "lexar-eject-still-owned-by-helper"
    }

    private struct LexarRecovery: Decodable, Sendable {
        let preparedPlan: PreparedOperation?
        let operation: HelperOperationStatus?
        let commitRequestID: UUID?
    }

    private static func readLexarRecovery() async throws -> LexarRecovery {
        try await withCheckedThrowingContinuation { continuation in
            reportQueue.async {
                continuation.resume(with: Result {
                    let url = FileManager.default.temporaryDirectory.appending(path: "TernDrive-lexar-operation.json")
                    let data = try Data(contentsOf: url)
                    guard data.count <= 65_536 else { throw HelperFailure.limitExceeded }
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .deferredToDate
                    return try decoder.decode(LexarRecovery.self, from: data)
                })
            }
        }
    }

    private static func qualifyOwnedImage(client: AuthenticatedHelperClient, report: inout Report) async throws {
        let broker = FormatAuthorization()
        let lease = try await broker.requestFormatRight()
        let first: OwnedImageQualificationStatus
        do {
            guard case .ownedImageQualification(let value) = try await client.request(.beginOwnedImageQualification(authorization: lease.externalForm)) else { throw HelperFailure.incompatibleProtocol }
            first = value
            await broker.release(lease.id)
        } catch {
            await broker.release(lease.id)
            throw error
        }
        var status = first
        report.qualificationJobID = status.jobID
        for _ in 0..<120 {
            report.status = "owned-image-qualification-\(status.phase.rawValue)"
            report.qualificationReport = status.report
            _ = try await write(report)
            guard status.phase == .running else { return }
            try await Task.sleep(for: .seconds(1))
            guard case .ownedImageQualification(let value) = try await client.request(.ownedImageQualificationStatus(jobID: status.jobID)) else { throw HelperFailure.incompatibleProtocol }
            status = value
        }
        report.status = "owned-image-qualification-still-running-in-helper"
    }

    private static func formatAuthorizedLexar(client: AuthenticatedHelperClient, handshake: HelperHandshake, report: inout Report) async throws {
        guard try await !hasLexarCommitIntent() else { throw HelperFailure.operationBusy }
        guard handshake.mutationAvailable else { throw HelperFailure.providerUnqualified }
        guard case .catalog(let catalog) = try await client.request(.catalog) else { throw HelperFailure.incompatibleProtocol }
        let matches = catalog.disks.filter {
            $0.kind == .physical && $0.isInternal == false && $0.isWritable == true &&
            $0.displayName == "Lexar USB Flash Drive" && $0.transport == "USB" &&
            $0.geometry?.sizeBytes == 124_623_257_600 && $0.identity.registryEntryID == 4_294_971_072
        }
        guard matches.count == 1, let target = matches.first, catalog.observationsCurrent,
              target.identity.helperEpoch == handshake.helperEpoch else { throw HelperFailure.targetChanged }
        let decision = EligibilityPolicy.evaluate(target: target.identity, scope: .wholeDisk, in: catalog)
        guard decision.isEligible else { throw HelperFailure.targetChanged }
        let draft = FormatDraft(target: target.identity, scope: .wholeDisk, filesystem: .ntfs, scheme: .gpt, label: "LEXAR MEDIA")
        guard case .prepared(let plan) = try await client.request(.prepareFormat(draft)) else { throw HelperFailure.incompatibleProtocol }
        guard plan.draft == draft, plan.helperEpoch == handshake.helperEpoch,
              plan.clientSessionID == handshake.sessionID, plan.expiresAt > Date(), !plan.digest.isEmpty,
              Set(plan.affectedIdentities) == Set(decision.affectedIdentities),
              plan.partitionPreservation == nil, let layout = plan.wholeDiskLayout,
              layout.scheme == .gpt, layout.geometry == target.geometry else { throw HelperFailure.planMismatch }
        // The user confirmed this exact attachment, all partitions, GPT/NTFS and label in the active task.
        // Persist the helper-issued reviewed plan before obtaining the right or sending a commit once.
        report.preparedPlan = plan
        report.status = "authorized-lexar-plan-prepared"
        _ = try await write(report)
        let broker = FormatAuthorization()
        let lease = try await broker.requestFormatRight()
        do {
            guard plan.expiresAt > Date() else { throw HelperFailure.planExpired }
            let requestID = UUID()
            report.commitRequestID = requestID
            report.status = "lexar-commit-request-about-to-send"
            try await saveLexarCommitIntent(report)
            _ = try await write(report)
            guard case .status(var status) = try await client.request(.commit(planID: plan.id, digest: plan.digest, authorization: lease.externalForm), requestID: requestID) else { throw HelperFailure.incompatibleProtocol }
            var mountRequested = false
            for _ in 0..<900 {
                report.operation = status
                report.status = "lexar-format-\(status.phase.rawValue)"
                _ = try await write(report)
                if status.phase == .succeeded && !mountRequested {
                    mountRequested = true
                    report.status = "lexar-formatted-requesting-writable-mount"
                    _ = try await write(report)
                    guard case .status(let value) = try await client.request(.mountFreshlyFormatted(operationID: status.operationID, authorization: lease.externalForm)) else { throw HelperFailure.incompatibleProtocol }
                    status = value
                    continue
                }
                if status.phase.isTerminal {
                    if status.phase == .mountedWritable {
                        guard status.mount?.accessMode == .readWrite, status.mount?.ownerUserID == getuid() else { throw HelperFailure.outcomeUnknown }
                        report.status = "lexar-formatted-and-mounted-writable"
                    }
                    await broker.release(lease.id)
                    return
                }
                try await Task.sleep(for: .seconds(1))
                guard case .status(let value) = try await client.request(.status(operationID: status.operationID, afterSequence: status.latestSequence)) else { throw HelperFailure.incompatibleProtocol }
                status = value
            }
            report.status = "lexar-operation-still-owned-by-helper"
            await broker.release(lease.id)
        } catch {
            await broker.release(lease.id)
            throw error
        }
    }

    private static func hasLexarCommitIntent() async throws -> Bool {
        await withCheckedContinuation { continuation in
            reportQueue.async {
                continuation.resume(returning: FileManager.default.fileExists(atPath: FileManager.default.temporaryDirectory.appending(path: "TernDrive-lexar-commit-intent.json").path))
            }
        }
    }

    private static func saveLexarCommitIntent(_ report: Report) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            reportQueue.async {
                continuation.resume(with: Result {
                    let url = FileManager.default.temporaryDirectory.appending(path: "TernDrive-lexar-commit-intent.json")
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    encoder.dateEncodingStrategy = .deferredToDate
                    // A second launch must recover this attempt; it never automatically submits another erase.
                    try encoder.encode(report).write(to: url, options: .withoutOverwriting)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                })
            }
        }
    }

    private static func write(_ report: Report) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            reportQueue.async {
                continuation.resume(with: Result {
                    let url = FileManager.default.temporaryDirectory.appending(path: "TernDrive-helper-smoke.json")
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    // Plan digests include subsecond dates; preserve the protocol's exact representation.
                    encoder.dateEncodingStrategy = report.preparedPlan == nil ? .iso8601 : .deferredToDate
                    let data = try encoder.encode(report)
                    try data.write(to: url, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    if report.preparedPlan != nil && (report.mode == "--format-lexar-smoke" || report.mode == "--eject-lexar-smoke") {
                        let recovery = FileManager.default.temporaryDirectory.appending(path: "TernDrive-lexar-operation.json")
                        try data.write(to: recovery, options: .atomic)
                        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: recovery.path)
                    }
                    return url
                })
            }
        }
    }

    private struct Report: Encodable, Sendable {
        let invocationID = UUID()
        let observedAt = Date()
        let mode: String
        var status = "started"
        var setupState: String?
        var protocolVersion: Int?
        var mutationAvailable: Bool?
        var catalogRevision: UInt64?
        var diskCount: Int?
        var protectionComplete: Bool?
        var failure: String?
        var errorDomain: String?
        var errorCode: Int?
        var qualificationJobID: UUID?
        var qualificationReport: Data?
        var preparedPlan: PreparedOperation?
        var commitRequestID: UUID?
        var operation: HelperOperationStatus?
        var bootFileHandle: BootFileHandleReport?
    }
}
