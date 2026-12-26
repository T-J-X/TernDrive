import CryptoKit
import Darwin
import Foundation
import LocalTrust
import OperationContracts

/// One observed, never-physical qualification failure. The operator independently verified the
/// protected production journal contained zero operations at 21:47:49 UTC on 26 September 2026.
/// This is not a general bypass of the daemon's quiescence protocol.
actor OwnedFixtureMaintenanceRecovery {
    static let shared = OwnedFixtureMaintenanceRecovery()
    static let expectedHelperSHA256 = "77d7ff06a7e9b69fcab6bcd76319475353af4e3532bec0e46264c5bb6b055ba6"
    static let jobID = UUID(uuidString: "3DA9C0F5-8837-4252-8202-C41D65F6951A")!
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.fixture-recovery", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    func verify(report: Data) throws {
        struct Report: Decodable {
            let fixtureNonce: String
            let physicalDeviceTouched: Bool
            let passed: Bool
            let workerMayExist: Bool
            let stage: String
            let registryID: UInt64
        }
        let observed = try JSONDecoder().decode(Report.self, from: report)
        guard observed.fixtureNonce == "94AFE0B7-1C71-4D3E-960E-9E26DD0DBBCA",
              !observed.physicalDeviceTouched, !observed.passed, observed.workerMayExist,
              observed.stage == "mountAsAuthenticatedUser", observed.registryID == 4_295_013_458 else {
            throw HelperFailure.operationBusy
        }
        try verifyFrozenHelper()
        try verifyNoWorkersOrMounts()
        try verifyFrozenHelper()
    }

    private func verifyFrozenHelper() throws {
        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw HelperFailure.serviceUnavailable }
        defer { close(descriptor) }
        let parts = PersonalInstallation.helperPath.split(separator: "/")
        for (index, part) in parts.enumerated() {
            let next = openat(descriptor, String(part), O_RDONLY | O_NOFOLLOW | O_CLOEXEC | (index == parts.count - 1 ? 0 : O_DIRECTORY))
            guard next >= 0 else { throw HelperFailure.serviceUnavailable }
            close(descriptor); descriptor = next
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_uid == 0, info.st_mode & 0o022 == 0 else {
                throw HelperFailure.serviceUnavailable
            }
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size < 128 * 1024 * 1024 else { throw HelperFailure.serviceUnavailable }
        var hash = SHA256(), bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(descriptor, &bytes, bytes.count)
            if count == 0 { break }
            if count < 0 { if errno == EINTR { continue }; throw HelperFailure.serviceUnavailable }
            bytes.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                }
            }
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined()
                == Self.expectedHelperSHA256 else {
            throw HelperFailure.serviceUnavailable
        }
    }

    private func verifyNoWorkersOrMounts() throws {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "comm="]
        process.environment = ["LANG": "C", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        var output = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65_536), !chunk.isEmpty {
            guard output.count + chunk.count <= 2_097_152 else {
                process.terminate(); process.waitUntilExit(); throw HelperFailure.limitExceeded
            }
            output.append(chunk)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw HelperFailure.serviceUnavailable }
        guard !String(decoding: output, as: UTF8.self).split(separator: "\n").contains(where: { line in
            let command = line.trimmingCharacters(in: .whitespaces)
            return command.hasSuffix("/ntfs-3g") || command.hasSuffix("/ntfs-worker-launcher")
                || command.hasSuffix("/mount_macfuse")
        }) else { throw HelperFailure.operationBusy }
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard count > 0, let mounts else { throw HelperFailure.serviceUnavailable }
        defer { free(mounts) }
        for index in 0..<Int(count) {
            var item = mounts[index]
            let path = withUnsafeBytes(of: &item.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard path != "/Volumes/TernDrive", !path.hasPrefix("/Volumes/TernDrive/") else {
                throw HelperFailure.operationBusy
            }
        }
    }
}
