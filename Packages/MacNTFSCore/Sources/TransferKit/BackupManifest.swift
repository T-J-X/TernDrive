import DiskDomain
import Foundation

/// Schema 2 stores the POSIX file type, not the permission bits.
struct BackupNode: Codable, Equatable {
    static let directory: UInt16 = 0o040000
    static let regularFile: UInt16 = 0o100000

    let device: Int32
    let inode: UInt64
    let kind: UInt16

    func samePersistentNode(as other: BackupNode) -> Bool { inode == other.inode && kind == other.kind }
}

struct BackupSourceRoot: Codable, Equatable {
    let path: String
    let node: BackupNode

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.node == rhs.node && lhs.path.utf8.elementsEqual(rhs.path.utf8)
    }
}

struct BackupHeader: Codable, Equatable {
    let jobID: UUID
    let destinationPath: String
    let destinationNode: BackupNode
    let filesystemID: String
    let backupNode: BackupNode
    let sources: [BackupSourceRoot]
    let mount: MountIdentity
    let volumeIdentity: BackupVolumeIdentity?
    let markerSHA256: String
    let markerNode: BackupNode

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.jobID == rhs.jobID && lhs.destinationPath.utf8.elementsEqual(rhs.destinationPath.utf8) &&
            lhs.destinationNode == rhs.destinationNode && lhs.filesystemID == rhs.filesystemID &&
            lhs.backupNode == rhs.backupNode && lhs.sources == rhs.sources && lhs.mount == rhs.mount &&
            lhs.volumeIdentity == rhs.volumeIdentity && lhs.markerSHA256 == rhs.markerSHA256 && lhs.markerNode == rhs.markerNode
    }

    func permitsReconnection(to other: BackupHeader) -> Bool {
        jobID == other.jobID && sources == other.sources && volumeIdentity != nil && volumeIdentity == other.volumeIdentity
            && markerSHA256 == other.markerSHA256 && markerNode.samePersistentNode(as: other.markerNode)
            && destinationNode.samePersistentNode(as: other.destinationNode) && backupNode.samePersistentNode(as: other.backupNode)
    }

    fileprivate var isValid: Bool {
        func absolute(_ path: String) -> Bool {
            path.utf8.first == 47 && !path.utf8.contains(0) &&
                !path.unicodeScalars.split(separator: "/").contains { String($0) == ".." }
        }
        return (1...32).contains(sources.count) &&
            sources.allSatisfy { absolute($0.path) && $0.node.kind == BackupNode.directory } &&
            Set(sources.map { Data($0.path.utf8) }).count == sources.count &&
            absolute(destinationPath) && absolute(mount.mountPath) && mount.accessMode == .readWrite &&
            !filesystemID.isEmpty && !mount.filesystemID.isEmpty && volumeIdentity?.hasDurableIdentity != false &&
            destinationNode.kind == BackupNode.directory && backupNode.kind == BackupNode.directory &&
            markerNode.kind == BackupNode.regularFile && BackupManifest.isDigest(markerSHA256)
    }
}

struct BackupEntry: Codable {
    let key: String
    let destination: String
    let destinationNode: BackupNode
    let sha256: String
    let bytes: UInt64

    fileprivate func isValid(sourceCount: Int) -> Bool {
        guard key.utf8.count <= 1_023, destinationNode.kind == BackupNode.regularFile,
              bytes <= UInt64(Int64.max), BackupManifest.isDigest(sha256),
              let parts = try? TransferDestinationPolicy.native.validatedComponents(of: destination),
              parts.count >= 3, let run = UUID(uuidString: parts[0]),
              let source = Int(parts[1].dropFirst("source-".count)), (1...sourceCount).contains(source),
              parts[1].utf8.elementsEqual("source-\(source)".utf8) else { return false }
        return destination.utf8.elementsEqual((run.uuidString + "/" + key).utf8)
    }

    func matchesFile(_ node: BackupNode, size: UInt64?) -> Bool {
        bytes == size && destinationNode.samePersistentNode(as: node)
    }
}

struct BackupManifestLine: Codable {
    let schema: Int
    let header: BackupHeader?
    let entry: BackupEntry?
    var rebound: BackupHeader? = nil
}

/// In-memory view of the newline-committed schema 2 journal. Only the worker
/// opens, locks, truncates or syncs it. Every append uses the replay rules.
struct BackupManifest {
    static let maximumBytes = 32 * 1_024 * 1_024
    static let maximumKeys = 100_000
    private let byteLimit: Int
    private let keyLimit: Int
    private(set) var committedBytes = 0
    private(set) var header: BackupHeader?
    // String keys would conflate canonically equivalent but byte-distinct POSIX names.
    private var latest: [Data: BackupEntry] = [:]

    init(byteLimit: Int = maximumBytes, keyLimit: Int = maximumKeys) {
        self.byteLimit = max(0, min(byteLimit, Self.maximumBytes))
        self.keyLimit = max(0, min(keyLimit, Self.maximumKeys))
    }

    fileprivate static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func decode(_ bytes: Data, byteLimit: Int = maximumBytes, keyLimit: Int = maximumKeys) throws -> Self {
        var result = Self(byteLimit: byteLimit, keyLimit: keyLimit)
        guard bytes.count <= result.byteLimit else { throw BackupFailure.manifestTooLarge }
        let decoder = JSONDecoder()
        var start = bytes.startIndex
        // Stream the records without materializing an array of every line. A torn
        // final record is ignored only after a fully validated, committed header.
        while let end = bytes[start...].firstIndex(of: 10) {
            let line = bytes[start..<end]
            guard !line.isEmpty, !line.contains(0), String(validating: line, as: UTF8.self) != nil,
                  let record = try? decoder.decode(BackupManifestLine.self, from: line) else {
                throw BackupFailure.invalidManifest
            }
            try result.validate(record)
            result.commit(record, length: line.count + 1)
            start = bytes.index(after: end)
        }
        guard bytes.isEmpty || result.header != nil else { throw BackupFailure.invalidManifest }
        return result
    }

    func previous(for key: String, sha256: String, bytes: UInt64) -> BackupEntry? {
        guard let entry = latest[Data(key.utf8)], entry.sha256 == sha256, entry.bytes == bytes else { return nil }
        return entry
    }

    /// The final inode is unknown before publication. Reserve enough JSON bytes
    /// for the longest decimal device and inode so that the version will fit.
    func checkCapacity(key: String, destination: String, sha256: String, bytes: UInt64) throws {
        let node = BackupNode(device: .min, inode: .max, kind: BackupNode.regularFile)
        let entry = BackupEntry(key: key, destination: destination, destinationNode: node, sha256: sha256, bytes: bytes)
        _ = try encoded(.init(schema: 2, header: nil, entry: entry))
    }

    mutating func append(_ record: BackupManifestLine, persist: (Data) throws -> Void) throws {
        let bytes = try encoded(record)
        try persist(bytes)
        commit(record, length: bytes.count)
    }

    /// The last sync and progress callback can both outlive the paths just
    /// checked. Neither one is proof that the receipt is still usable.
    func finish(validate: () throws -> Void, flush: () throws -> Void, notify: () -> Void) throws {
        guard header != nil else { throw BackupFailure.invalidManifest }
        try validate()
        try flush()
        try validate()
        notify()
        try validate()
    }

    private func encoded(_ record: BackupManifestLine) throws -> Data {
        try validate(record)
        var bytes = try JSONEncoder().encode(record)
        bytes.append(10)
        guard bytes.count <= byteLimit - committedBytes else { throw BackupFailure.manifestTooLarge }
        return bytes
    }

    private func validate(_ record: BackupManifestLine) throws {
        guard record.schema == 2 else { throw BackupFailure.invalidManifest }
        switch (record.header, record.rebound, record.entry) {
        case (let first?, nil, nil):
            guard header == nil, first.isValid else { throw BackupFailure.invalidManifest }
        case (nil, let next?, nil):
            guard let header, next.isValid, header.permitsReconnection(to: next) else {
                throw BackupFailure.invalidManifest
            }
        case (nil, nil, let entry?):
            guard let header, entry.isValid(sourceCount: header.sources.count) else { throw BackupFailure.invalidManifest }
            guard latest.count < keyLimit || latest[Data(entry.key.utf8)] != nil else { throw BackupFailure.tooManyItems }
        default:
            throw BackupFailure.invalidManifest
        }
    }

    private mutating func commit(_ record: BackupManifestLine, length: Int) {
        if let entry = record.entry { latest[Data(entry.key.utf8)] = entry }
        if let next = record.header ?? record.rebound { header = next }
        committedBytes += length
    }
}
