import Darwin
import Foundation
import Testing
@testable import DiskDiscovery

private actor InspectionFixture {
    nonisolated let executor = DiscoveryExecutor()
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    func read(_ process: Process, budget: Duration = .seconds(3)) throws -> Data {
        try InspectionProcessReader.read(process, until: .now.advanced(by: budget))
    }
}

/// Fixed programs exercise only an ordinary-user child and its private stdout pipe.
private func inspectionChild(_ program: String) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-c", program]
    return process
}

private func expectChildReaped(_ process: Process) {
    #expect(!process.isRunning)
    var status: Int32 = 0
    let result = waitpid(process.processIdentifier, &status, WNOHANG)
    #expect(result == -1)
    #expect(errno == ECHILD)
}

@Test func inspectionDrainsOutputBeforeReturningSuccess() async throws {
    let process = inspectionChild("import os; os.write(1, b'x' * 131072)")
    let data = try await InspectionFixture().read(process)
    #expect(data == Data(repeating: 120, count: 131_072))
    expectChildReaped(process)
}

@Test func inspectionReportsNonzeroExit() async {
    let process = inspectionChild("import sys; sys.exit(23)")
    await #expect(throws: ProbeError.commandFailed(23)) { try await InspectionFixture().read(process) }
    expectChildReaped(process)
}

@Test func inspectionReportsSignalExit() async {
    let process = inspectionChild("import os, signal; os.kill(os.getpid(), signal.SIGTERM)")
    await #expect(throws: ProbeError.commandFailed(SIGTERM)) { try await InspectionFixture().read(process) }
    expectChildReaped(process)
}

@Test func inspectionDoesNotConfuseEOFWithProcessExit() async {
    let process = inspectionChild("import os, sys, time; os.close(1); time.sleep(0.2); sys.exit(23)")
    let started = ContinuousClock.now
    await #expect(throws: ProbeError.commandFailed(23)) { try await InspectionFixture().read(process) }
    #expect(started.duration(to: .now) >= .milliseconds(200))
    expectChildReaped(process)
}

@Test func inspectionTimeoutKillsAndReapsItsReadOnlyChild() async {
    let process = inspectionChild("import time; time.sleep(30)")
    await #expect(throws: ProbeError.timedOut) {
        try await InspectionFixture().read(process, budget: .milliseconds(200))
    }
    expectChildReaped(process)
}

@Test func inspectionCancellationKillsAndReapsItsReadOnlyChild() async throws {
    let process = inspectionChild("import time; time.sleep(30)")
    let reader = InspectionFixture()
    let task = Task { try await reader.read(process) }
    defer { task.cancel() }
    for _ in 0..<200 {
        if process.isRunning { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(process.isRunning)
    let cancelled = ContinuousClock.now
    task.cancel()
    await #expect(throws: ProbeError.cancelled) { try await task.value }
    #expect(cancelled.duration(to: .now) < .seconds(1))
    expectChildReaped(process)
}

@Test func inspectionAlreadyCancelledDoesNotLaunchChild() async {
    let process = inspectionChild("import sys; sys.exit(99)")
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await InspectionFixture().read(process)
    }
    await #expect(throws: ProbeError.cancelled) { try await task.value }
    #expect(!process.isRunning)
}

@Test func inspectionOutputBudgetStopsAndReapsChild() async {
    let process = inspectionChild("import os, time; os.write(1, b'x' * 10000000); time.sleep(30)")
    await #expect(throws: ProbeError.excessiveOutput) { try await InspectionFixture().read(process) }
    expectChildReaped(process)
}
