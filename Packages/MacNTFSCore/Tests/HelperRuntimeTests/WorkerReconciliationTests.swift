import Darwin
import Foundation
import Testing
@testable import HelperRuntime

/// Exercises real child reaping and pipe lifetime without mounting or opening any disk.
@Suite(.serialized)
struct WorkerReconciliationTests {
    @Test func livingOwnedChildPreventsReleaseThenDeadChildAndEOFSettle() async throws {
        let child = try ChildFixture.start()
        let worker = FreshNTFSMountWorker(fixtureProcessID: child.pid, outputDescriptor: child.output,
            retainedDescriptor: child.retained, mountPath: "/not-a-mount-\(UUID())")
        let live = try await worker.reconcileExternalRemoval(token: "fixture")
        #expect(live.state == .outcomeUnknown)
        #expect(fcntl(child.retained, F_GETFD) >= 0)
        close(child.input)
        try await awaitExit(worker)
        let settled = try await worker.reconcileExternalRemoval(token: "fixture")
        #expect(settled.state == .resourcesReleased)
        #expect(settled.state != .unmounted)
        #expect(fcntl(child.retained, F_GETFD) == -1)
        #expect(try await worker.reconcileExternalRemoval(token: "fixture").state == .resourcesReleased)
    }

    @Test func incompleteDiagnosticEOFRetainsOwnershipAfterChildExit() async throws {
        let child = try ChildFixture.start(holdDiagnosticWriter: true)
        let worker = FreshNTFSMountWorker(fixtureProcessID: child.pid, outputDescriptor: child.output,
            retainedDescriptor: child.retained, mountPath: "/not-a-mount-\(UUID())")
        close(child.input)
        try await awaitExit(worker)
        #expect(try await worker.reconcileExternalRemoval(token: "fixture").state == .outcomeUnknown)
        #expect(fcntl(child.retained, F_GETFD) >= 0)
        close(child.extraWriter)
        #expect(try await worker.reconcileExternalRemoval(token: "fixture").state == .resourcesReleased)
    }

    @Test func originalFilesystemAtDifferentPathRetainsOwnershipAfterExitAndEOF() async throws {
        var root = statfs()
        #expect(statfs("/", &root) == 0)
        let rootID = "\(root.f_fsid.val.0):\(root.f_fsid.val.1)"
        let child = try ChildFixture.start()
        let worker = FreshNTFSMountWorker(fixtureProcessID: child.pid, outputDescriptor: child.output,
            retainedDescriptor: child.retained, mountPath: "/not-a-mount-\(UUID())", filesystemID: rootID)
        close(child.input)
        try await awaitExit(worker)
        #expect(try await worker.reconcileExternalRemoval(token: "fixture").state == .outcomeUnknown)
        #expect(fcntl(child.retained, F_GETFD) >= 0)
        close(child.retained)
    }

    @Test func externalNormalUnmountRequiresKnownMountCleanExitAndDiagnosticEOF() async throws {
        let child = try ChildFixture.start(holdDiagnosticWriter: true)
        let worker = FreshNTFSMountWorker(fixtureProcessID: child.pid, outputDescriptor: child.output,
            retainedDescriptor: child.retained, mountPath: "/not-a-mount-\(UUID())",
            filesystemID: "absent-fixture-fsid", observedAnyMount: true)
        #expect(try await worker.reconcileExternalUnmount(token: "fixture").state == .outcomeUnknown)
        close(child.input)
        try await awaitExit(worker)
        #expect(try await worker.reconcileExternalUnmount(token: "fixture").state == .outcomeUnknown)
        #expect(fcntl(child.retained, F_GETFD) >= 0)
        close(child.extraWriter)
        let result = try await worker.normalUnmount(token: "fixture")
        #expect(result.state == .unmounted)
        #expect(fcntl(child.retained, F_GETFD) == -1)
        #expect(result.diagnostics.contains("No whole-device eject claim"))
    }

    @Test func externalUnmountCannotReleaseUnknownOrRelocatedFilesystem() async throws {
        var root = statfs()
        #expect(statfs("/", &root) == 0)
        for observed in [false, true] {
            let child = try ChildFixture.start()
            let worker = FreshNTFSMountWorker(fixtureProcessID: child.pid, outputDescriptor: child.output,
                retainedDescriptor: child.retained, mountPath: "/not-a-mount-\(UUID())",
                filesystemID: "\(root.f_fsid.val.0):\(root.f_fsid.val.1)", observedAnyMount: observed)
            close(child.input)
            try await awaitExit(worker)
            #expect(try await worker.reconcileExternalUnmount(token: "fixture").state == .outcomeUnknown)
            #expect(fcntl(child.retained, F_GETFD) >= 0)
            close(child.retained)
        }
    }

    private func awaitExit(_ worker: FreshNTFSMountWorker) async throws {
        for _ in 0..<100 {
            if let status = await worker.status(token: "fixture"), status.exitCode != nil || status.signal != nil { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Harmless fixture child did not exit")
        throw FreshNTFSMountError.busy
    }
}

private struct ChildFixture {
    let pid: Int32
    let input: Int32
    let output: Int32
    let retained: Int32
    let extraWriter: Int32

    static func start(holdDiagnosticWriter: Bool = false) throws -> Self {
        var input = [Int32](repeating: -1, count: 2), output = [Int32](repeating: -1, count: 2)
        guard pipe(&input) == 0, pipe(&output) == 0 else { throw FreshNTFSMountError.busy }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw FreshNTFSMountError.busy }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw FreshNTFSMountError.busy }
        defer { posix_spawnattr_destroy(&attributes) }
        let codes = [
            posix_spawn_file_actions_adddup2(&actions, input[0], STDIN_FILENO),
            posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO),
            posix_spawn_file_actions_adddup2(&actions, output[1], STDERR_FILENO),
            posix_spawn_file_actions_addclose(&actions, input[0]),
            posix_spawn_file_actions_addclose(&actions, input[1]),
            posix_spawn_file_actions_addclose(&actions, output[0]),
            posix_spawn_file_actions_addclose(&actions, output[1]),
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)),
        ]
        guard codes.allSatisfy({ $0 == 0 }) else { throw FreshNTFSMountError.busy }
        let argument = strdup("/bin/cat")
        defer { free(argument) }
        var argv = [argument, nil], environment: [UnsafeMutablePointer<CChar>?] = [nil], pid: pid_t = 0
        let result = argv.withUnsafeMutableBufferPointer { arguments in
            environment.withUnsafeMutableBufferPointer { environment in
                posix_spawn(&pid, "/bin/cat", &actions, &attributes, arguments.baseAddress!, environment.baseAddress!)
            }
        }
        close(input[0])
        if !holdDiagnosticWriter { close(output[1]) }
        guard result == 0, fcntl(output[0], F_SETFL, O_NONBLOCK) == 0 else { throw FreshNTFSMountError.busy }
        let retained = open("/dev/null", O_RDONLY | O_CLOEXEC)
        guard retained >= 0 else { throw FreshNTFSMountError.busy }
        return .init(pid: pid, input: input[1], output: output[0], retained: retained,
                     extraWriter: holdDiagnosticWriter ? output[1] : -1)
    }
}
