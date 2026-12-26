import Foundation
import Security
import OperationContracts
import LocalTrust

/// Proves a pre-main failure using an explicit legacy build or the signed startup-receipt contract.
/// An unreachable operational daemon never qualifies merely because its XPC connection failed.
actor UnstartedHelperRecovery {
    static let shared = UnstartedHelperRecovery()
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.unstarted-recovery", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    func verify(helperRequirement: String) async throws {
        let digest = try await HelperStartupReceipt.shared.installedHelperDigest()
        try await verifyStartupState(digest: digest, helperRequirement: helperRequirement)
        let job = try fixedRead("/bin/launchctl", ["print", "system/personal.macntfs.helper"])
        let processes = try fixedRead("/bin/ps", ["-axo", "comm="])
        guard UnstartedHelperObservation.matches(job: job, processes: processes) else {
            throw HelperFailure.operationBusy
        }
        try await verifyStartupState(digest: digest, helperRequirement: helperRequirement)
    }

    private func verifyStartupState(digest: String, helperRequirement: String) async throws {
        let legacyBuilds: Set<String> = [
            "364a0bb1c960356e593a544cfe8008ff398631de6f8511b7f58a627a1fb12553",
            "77d7ff06a7e9b69fcab6bcd76319475353af4e3532bec0e46264c5bb6b055ba6",
        ]
        if legacyBuilds.contains(digest) {
            // These exact old builds must migrate this rule before exposing their XPC listener.
            try verifyLegacyRight()
            guard try await HelperStartupReceipt.shared.hasNoStartupReceipt(expectedHelperSHA256: digest) else {
                throw HelperFailure.operationBusy
            }
        } else {
            guard try await HelperStartupReceipt.shared.currentBuildNeverStarted(
                helperRequirement: helperRequirement, expectedHelperSHA256: digest
            ) else { throw HelperFailure.operationBusy }
        }
    }

    private func verifyLegacyRight() throws {
        var definition: CFDictionary?
        guard AuthorizationRightGet(HelperProtocolIdentity.formatRight, &definition) == errAuthorizationSuccess,
              let rule = definition as? [String: Any], rule["class"] as? String == "rule",
              rule["identifier"] as? String == "personal.macntfs.helper",
              rule["rule"] as? [String] == [kAuthorizationRuleAuthenticateAsAdmin],
              rule["k-of-n"] == nil, rule["mechanisms"] == nil else { throw HelperFailure.operationBusy }
    }

    private func fixedRead(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments; process.environment = ["LANG": "C", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var bytes = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 65_536), !chunk.isEmpty {
            guard bytes.count + chunk.count <= 2_097_152 else {
                process.terminate(); process.waitUntilExit(); throw HelperFailure.limitExceeded
            }
            bytes.append(chunk)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw HelperFailure.serviceUnavailable }
        return String(decoding: bytes, as: UTF8.self)
    }
}
