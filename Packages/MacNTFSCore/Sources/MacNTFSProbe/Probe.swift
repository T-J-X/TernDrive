import Darwin
import DiskDiscovery
import DiskDomain
import Foundation
import TransferKit

/// Read-only live smoke test and an opt-in, self-created user-file benchmark.
/// There is no raw-device, mount, or formatting interface in this executable.
@main
struct MacNTFSProbe {
    static func main() async {
        do {
            guard CommandLine.arguments.count == 2 else { throw ProbeFailure.usage }
            switch CommandLine.arguments[1] {
            case "discover": try await discover()
            case "benchmark-owned-files": try await benchmark()
            default: throw ProbeFailure.usage
            }
        } catch {
            print("Probe failed: \(error)")
            exit(1)
        }
    }

    static func discover() async throws {
        let catalog = DiskCatalog()
        let started = ContinuousClock.now
        let snapshot = await catalog.refresh()
        let elapsed = started.duration(to: .now)
        await catalog.stop()
        let result = DiscoveryResult(
            observationSeconds: seconds(elapsed), nodeCount: snapshot.disks.count,
            physicalCount: snapshot.disks.count { $0.kind == .physical },
            mountedCount: snapshot.disks.count { $0.volume?.mount != nil },
            protectedCount: snapshot.disks.count { !$0.protectionReasons.isEmpty },
            topologyIncompleteCount: snapshot.disks.count { !$0.topologyComplete },
            protectionComplete: snapshot.protectionComplete)
        try printJSON(result)
    }

    static func benchmark() async throws {
        let fixture = try await FixtureIO.run { try OwnedFixture.create() }
        do {
            let registry = TransferMountRegistry()
            let identity = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1,
                                        bsdName: "owned-directory-fixture")
            let mount = try await FixtureIO.run { try fixture.mountIdentity(disk: identity) }
            registry.update([mount])
            let coordinator = TransferCoordinator(receiptDirectory: fixture.receipts, mountRegistry: registry)
            var trials: [BenchmarkTrial] = []
            for verify in [false, true] {
                let destination = verify ? fixture.verified : fixture.copied
                let capture = try await coordinator.captureDestination(at: destination, mount: mount)
                let plan = TransferPlan(sources: [fixture.source], destination: capture, verifyBytes: verify)
                let started = ContinuousClock.now
                let receipt = try await coordinator.copy(plan)
                let elapsed = seconds(started.duration(to: .now))
                guard receipt.failedItems == 0, !receipt.cancelled, receipt.copiedFiles == 257,
                      receipt.bytesCopied == 68_157_440 else { throw ProbeFailure.incompleteCopy }
                trials.append(BenchmarkTrial(name: verify ? "TransferKit with SHA-256" : "TransferKit",
                    seconds: elapsed, files: receipt.copiedFiles, bytes: receipt.bytesCopied))
            }
            let baseline = try await FixtureIO.run { try fixture.baseline() }
            trials.append(baseline)
            try printJSON(BenchmarkResult(scope: "Owned temporary files on this host filesystem; warm sequential single trials. Synthetic fixture mount registry; no removable-device or NTFS qualification.", trials: trials))
            try await FixtureIO.run { try fixture.remove() }
        } catch {
            try? await FixtureIO.run { try fixture.remove() }
            throw error
        }
    }

    static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

private enum ProbeFailure: Error {
    case usage, incompleteCopy, baselineFailed, changedFixture
}

private struct DiscoveryResult: Codable {
    let observationSeconds: Double
    let nodeCount: Int
    let physicalCount: Int
    let mountedCount: Int
    let protectedCount: Int
    let topologyIncompleteCount: Int
    let protectionComplete: Bool
}

private struct BenchmarkTrial: Codable, Sendable {
    let name: String
    let seconds: Double
    let files: Int
    let bytes: UInt64
}

private struct BenchmarkResult: Codable {
    let scope: String
    let trials: [BenchmarkTrial]
}

private enum FixtureIO {
    static let queue = DispatchQueue(label: "MacNTFS.Probe.FixtureIO", qos: .utility)

    static func run<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: operation)) }
        }
    }
}

private struct OwnedFixture: Sendable {
    let root: URL
    let nonce: String
    var source: URL { root.appendingPathComponent("source", isDirectory: true) }
    var copied: URL { root.appendingPathComponent("copied", isDirectory: true) }
    var verified: URL { root.appendingPathComponent("verified", isDirectory: true) }
    var receipts: URL { root.appendingPathComponent("receipts", isDirectory: true) }

    static func create() throws -> Self {
        let nonce = UUID().uuidString
        guard let canonical = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw ProbeFailure.changedFixture }
        let temporaryRoot = String(cString: canonical)
        free(canonical)
        let root = URL(fileURLWithPath: temporaryRoot, isDirectory: true)
            .appendingPathComponent("MacNTFS-owned-benchmark-\(nonce)", isDirectory: true)
        let fixture = Self(root: root, nonce: nonce)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        try Data(nonce.utf8).write(to: root.appendingPathComponent("owner"), options: .withoutOverwriting)
        for directory in [fixture.source, fixture.copied, fixture.verified, fixture.receipts] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let largeFile = fixture.source.appendingPathComponent("corpus.bin")
        FileManager.default.createFile(atPath: largeFile.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let handle = try FileHandle(forWritingTo: largeFile)
        defer { try? handle.close() }
        let chunk = Data((0..<1_048_576).map { UInt8(truncatingIfNeeded: ($0 &* 73) ^ ($0 >> 9)) })
        for _ in 0..<64 { try handle.write(contentsOf: chunk) }
        try handle.synchronize()
        for index in 0..<256 {
            try chunk.prefix(4_096).write(to: fixture.source.appendingPathComponent("item-\(index).bin"), options: .withoutOverwriting)
        }
        return fixture
    }

    func baseline() throws -> BenchmarkTrial {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cp")
        process.arguments = ["-R", source.path, root.appendingPathComponent("baseline").path]
        process.environment = ["LANG": "C", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let started = ContinuousClock.now
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ProbeFailure.baselineFailed }
        return BenchmarkTrial(name: "/bin/cp -R (may use APFS cloning)", seconds: MacNTFSProbe.seconds(started.duration(to: .now)), files: 257, bytes: 68_157_440)
    }

    func mountIdentity(disk: DiskIdentity) throws -> MountIdentity {
        var info = statfs()
        guard statfs(root.path, &info) == 0 else { throw ProbeFailure.changedFixture }
        var mountedName = info.f_mntonname
        let mountedPath = withUnsafeBytes(of: &mountedName) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return MountIdentity(mountID: UUID(), generation: 1, disk: disk,
            filesystemID: "\(info.f_fsid.val.0):\(info.f_fsid.val.1)", mountPath: mountedPath,
            accessMode: .readWrite, ownerUserID: getuid())
    }

    func remove() throws {
        let marker = try String(contentsOf: root.appendingPathComponent("owner"), encoding: .utf8)
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        guard marker == nonce, attributes[.type] as? FileAttributeType == .typeDirectory,
              attributes[.ownerAccountID] as? UInt32 == getuid() else { throw ProbeFailure.changedFixture }
        try FileManager.default.removeItem(at: root)
    }
}
