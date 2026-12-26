import Darwin
import Foundation

enum ProofMode: String, Codable, Sendable {
    case smallProof, copyBaseline, guardPrecleanup, guardSettlement

    var argument: String {
        switch self {
        case .smallProof: "--small-proof"
        case .copyBaseline: "--copy-baseline"
        case .guardPrecleanup: "--guard-precleanup"
        case .guardSettlement: "--guard-settlement"
        }
    }
    var isGuard: Bool { self == .guardPrecleanup || self == .guardSettlement }
    var outputName: String {
        switch self {
        case .smallProof: "small-proof.log"
        case .copyBaseline: "baseline.log"
        case .guardPrecleanup: "guard-precleanup.log"
        case .guardSettlement: "guard-settlement.log"
        }
    }
    var maximumFileBytes: Int64 { self == .copyBaseline ? 1_073_741_824 : 16_777_216 }
    var maximumJournalBytes: Int { self == .copyBaseline ? 16_777_216 : 1_048_576 }
    var maximumJournalRecords: Int { self == .copyBaseline ? 10_000 : 64 }
    var maximumInventoryEntries: Int { self == .copyBaseline ? 10_016 : 256 }
    var maximumEvidenceBytes: Int { self == .copyBaseline ? 268_435_456 : 16_777_216 }
    var maximumEventBytes: Int { self == .copyBaseline ? 16_777_216 : 1_048_576 }
    var repetitions: Int { self == .copyBaseline ? 3 : 1 }
    var workloads: [(name: String, count: Int, bytes: Int)] {
        if isGuard { return [("guard1x4KiB", 1, 4_096)] }
        return self == .smallProof ? [("64x4KiB", 64, 4_096), ("1x16MiB", 1, 16_777_216)]
            : [("10000x4KiB", 10_000, 4_096), ("1x1GiB", 1, 1_073_741_824)]
    }

    func footprint(count: Int, bytes: Int) throws -> UInt64 {
        try requireProof(workloads.contains { $0.count == count && $0.bytes == bytes }, "workload outside closed mode")
        if self != .copyBaseline { return PrivateFixture.plannedFixtureBytes }
        return 3 * UInt64(count) * UInt64(bytes) + UInt64(maximumJournalBytes) + 536_870_912
    }
}

struct EvidenceSink: Sendable {
    let mode: ProofMode
    let filePath: String
    let rootPath: String
    let rootIdentity: FixtureIdentity
    let fileIdentity: FixtureIdentity

    static func capture(mode: ProofMode) throws -> EvidenceSink {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(STDOUT_FILENO, F_GETPATH, &buffer) == 0 else { throw ProofFailure.system("private evidence descriptor path", errno) }
        let filePath = String(cString: buffer)
        let rootURL = URL(fileURLWithPath: filePath).deletingLastPathComponent()
        let parent = rootURL.deletingLastPathComponent().path
        let allowedPrefix = mode == .smallProof ? "polish-perf-core-a-" : "polish-perf-core-b-"
        let allowedFile = mode.outputName
        try requireProof(parent == PrivateFixture.repository + "/.build"
                         && rootURL.lastPathComponent.hasPrefix(allowedPrefix)
                         && URL(fileURLWithPath: filePath).lastPathComponent == allowedFile, "evidence outside fixed private runner namespace")
        let root = try PrivateFixture.directory(rootURL.path)
        defer { close(root) }
        let rootInfo = try PrivateFixture.info(root)
        let fileInfo = try PrivateFixture.info(STDOUT_FILENO)
        try PrivateFixture.validateRegular(fileInfo, mode: mode)
        try requireProof(rootInfo.st_uid == getuid() && rootInfo.st_mode & 0o777 == 0o700
                         && fileInfo.st_size == 0 && fileInfo.st_mode & 0o777 == 0o600
                         && FixtureIdentity(try PrivateFixture.entry(root, allowedFile)) == FixtureIdentity(fileInfo), "new private evidence identity/mode mismatch")
        return .init(mode: mode, filePath: filePath, rootPath: rootURL.path,
                     rootIdentity: FixtureIdentity(rootInfo), fileIdentity: FixtureIdentity(fileInfo))
    }

    func allocatedBytes() throws -> UInt64 {
        let root = try PrivateFixture.directory(rootPath)
        defer { close(root) }
        let file = try PrivateFixture.info(STDOUT_FILENO)
        try PrivateFixture.validateRegular(file, mode: mode)
        try requireProof(FixtureIdentity(try PrivateFixture.info(root)) == rootIdentity
                         && FixtureIdentity(file) == fileIdentity
                         && FixtureIdentity(try PrivateFixture.entry(root, URL(fileURLWithPath: filePath).lastPathComponent)) == fileIdentity
                         && file.st_size <= mode.maximumEvidenceBytes && file.st_blocks >= 0, "private evidence replaced or bound exceeded")
        var entries = 0
        return try retainedAllocation(root, depth: 0, entries: &entries)
    }

    private func retainedAllocation(_ directory: Int32, depth: Int, entries: inout Int) throws -> UInt64 {
        try requireProof(depth <= 32, "owned evidence inventory depth exceeded")
        let initial = try PrivateFixture.info(directory)
        try requireProof(initial.st_uid == getuid() && initial.st_blocks >= 0, "owned evidence inventory identity invalid")
        var total = UInt64(initial.st_blocks) * 512
        for name in try PrivateFixture.names(directory, mode: .copyBaseline).sorted() {
            entries += 1
            try requireProof(entries <= 10_016, "owned evidence inventory entry bound exceeded")
            let observed = try PrivateFixture.entry(directory, name)
            let identity = FixtureIdentity(observed)
            try requireProof(observed.st_uid == getuid() && observed.st_blocks >= 0, "unowned evidence entry")
            let allocated: UInt64
            if identity.kind == UInt16(S_IFDIR) {
                let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw ProofFailure.system("owned evidence directory open", errno) }
                do {
                    try requireProof(FixtureIdentity(try PrivateFixture.info(child)) == identity, "evidence child directory replaced")
                    allocated = try retainedAllocation(child, depth: depth + 1, entries: &entries)
                    close(child)
                } catch { close(child); throw error }
            } else {
                try requireProof(identity.kind == UInt16(S_IFREG) || identity.kind == UInt16(S_IFLNK), "special evidence entry refused")
                allocated = UInt64(observed.st_blocks) * 512
            }
            try requireProof(FixtureIdentity(try PrivateFixture.entry(directory, name)) == identity, "evidence inventory entry replaced")
            let sum = total.addingReportingOverflow(allocated)
            try requireProof(!sum.overflow, "owned evidence allocation overflow")
            total = sum.partialValue
        }
        try requireProof(FixtureIdentity(try PrivateFixture.info(directory)) == FixtureIdentity(initial), "evidence inventory directory replaced")
        return total
    }

    func emit<Value: Encodable>(_ value: Value, simulateWriteFailure: Bool = false) throws -> String {
        _ = try allocatedBytes()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value) + Data([10])
        try requireProof(data.count <= mode.maximumEventBytes, "evidence event bound exceeded")
        let current = try PrivateFixture.info(STDOUT_FILENO)
        try requireProof(current.st_size + Int64(data.count) <= mode.maximumEvidenceBytes, "evidence file bound exceeded")
        if simulateWriteFailure { throw ProofFailure.refused("injected_owned_output_boundary_failure_no_actual_filesystem_fault") }
        try PrivateFixture.writeAll(STDOUT_FILENO, Array(data))
        guard fsync(STDOUT_FILENO) == 0 else { throw ProofFailure.system("evidence fsync", errno) }
        let root = try PrivateFixture.directory(rootPath)
        defer { close(root) }
        guard fsync(root) == 0 else { throw ProofFailure.system("evidence directory fsync", errno) }
        _ = try allocatedBytes()
        return PrivateFixture.digest(data)
    }
}
