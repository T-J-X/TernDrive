import CryptoKit
import Darwin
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
        let expected: Set<String> = [
            "364a0bb1c960356e593a544cfe8008ff398631de6f8511b7f58a627a1fb12553",
            "77d7ff06a7e9b69fcab6bcd76319475353af4e3532bec0e46264c5bb6b055ba6",
        ]
        var current = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { throw HelperFailure.serviceUnavailable }
        defer { close(current) }
        let parts = PersonalInstallation.helperPath.split(separator: "/")
        for (index, component) in parts.enumerated() {
            let next = openat(current, String(component), O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (index == parts.count - 1 ? 0 : O_DIRECTORY))
            guard next >= 0 else { throw HelperFailure.serviceUnavailable }
            close(current); current = next
            var info = stat()
            guard fstat(current, &info) == 0, info.st_uid == 0, info.st_mode & 0o022 == 0 else {
                throw HelperFailure.serviceUnavailable
            }
        }
        var info = stat()
        guard fstat(current, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0,
              info.st_size < 128 * 1024 * 1024 else { throw HelperFailure.serviceUnavailable }
        var hash = SHA256(), bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(current, &bytes, bytes.count)
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; throw HelperFailure.serviceUnavailable }
            bytes.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                }
            }
        }
        let legacy = expected.contains(hash.finalize().map({ String(format: "%02x", $0) }).joined())
        if legacy {
            // These exact old builds must migrate this rule before exposing their XPC listener.
            try verifyLegacyRight()
        } else {
            guard try await HelperStartupReceipt.shared.currentBuildNeverStarted(helperRequirement: helperRequirement) else {
                throw HelperFailure.operationBusy
            }
        }
        let job = try fixedRead("/bin/launchctl", ["print", "system/personal.macntfs.helper"])
        guard job.contains("last exit code = 78: EX_CONFIG"), job.contains("active count = 0"),
              job.range(of: #"(?m)^\s*pid\s*="#, options: .regularExpression) == nil,
              !job.contains("state = running") else { throw HelperFailure.operationBusy }
        let processes = try fixedRead("/bin/ps", ["-axo", "comm="])
        guard !processes.split(separator: "\n").contains(where: { line in
            let value = line.trimmingCharacters(in: .whitespaces)
            return value.hasSuffix("/MacNTFSHelper") || value.hasSuffix("/ntfs-3g") || value.hasSuffix("/ntfs-worker-launcher")
        }) else { throw HelperFailure.operationBusy }
        if legacy { try verifyLegacyRight() }
        else {
            guard try await HelperStartupReceipt.shared.currentBuildNeverStarted(helperRequirement: helperRequirement) else {
                throw HelperFailure.operationBusy
            }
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
