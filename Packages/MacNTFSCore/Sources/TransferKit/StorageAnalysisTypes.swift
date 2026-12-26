import Darwin
import Foundation

/// User-selected, read-only scan scope. Hidden entries are excluded unless explicitly included.
public struct StorageAnalysisOptions: Sendable {
    public let roots: [URL]
    public let includeHidden: Bool
    public let findDuplicates: Bool
    public let maximumEntries: Int
    public init(roots: [URL], includeHidden: Bool = false, findDuplicates: Bool = true, maximumEntries: Int = 100_000) {
        self.roots = roots
        self.includeHidden = includeHidden
        self.findDuplicates = findDuplicates
        self.maximumEntries = min(100_000, max(1, maximumEntries))
    }
}

struct StorageNode: Sendable, Hashable {
    let device: Int32
    let inode: UInt64
    init(_ value: stat) { device = value.st_dev; inode = value.st_ino }
}

struct StorageFingerprint: Sendable, Equatable {
    let node: StorageNode
    let size: Int64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int
    let kind: UInt16
    init(_ value: stat) {
        node = StorageNode(value)
        size = value.st_size
        modifiedSeconds = value.st_mtimespec.tv_sec
        modifiedNanoseconds = value.st_mtimespec.tv_nsec
        changedSeconds = value.st_ctimespec.tv_sec
        changedNanoseconds = value.st_ctimespec.tv_nsec
        kind = value.st_mode & UInt16(S_IFMT)
    }
}

/// An observed regular file. Its identity must be revalidated before Finder access.
public struct StorageFile: Sendable, Identifiable {
    public var id: String { "\(fingerprint.node.device):\(fingerprint.node.inode)" }
    public let url: URL
    public let bytes: UInt64
    public let allocatedBytes: UInt64
    let fingerprint: StorageFingerprint
    let rootURL: URL
    let rootNode: StorageNode
    let filesystem: FilesystemIdentity
}

/// Directory totals count distinct file inodes once across the selected roots.
public struct StorageFolder: Sendable, Identifiable {
    public var id: String { url.path }
    public let url: URL
    public let bytes: UInt64
    public let allocatedBytes: UInt64
    public let fileCount: Int
}

/// Equal-size files with matching SHA-256 and a completed byte-for-byte comparison.
public struct StorageDuplicateGroup: Sendable, Identifiable {
    public var id: String { sha256 + ":" + String(bytesPerFile) }
    public let sha256: String
    public let bytesPerFile: UInt64
    public let files: [StorageFile]
    public let omittedFiles: Int
    public var redundantLogicalBytes: UInt64 { bytesPerFile * UInt64(max(0, files.count + omittedFiles - 1)) }
}

public struct StorageAnalysisIssue: Sendable, Identifiable {
    public let id: UUID
    public let path: String
    public let message: String
    init(path: String, message: String) { id = UUID(); self.path = path; self.message = message }
}

public struct StorageAnalysisProgress: Sendable {
    public let phase: String
    public let path: String
    public let examinedEntries: Int
    public let uniqueFiles: Int
    public let bytes: UInt64
    public let hashedFiles: Int
}

/// A bounded read-only report. Partial scans never claim complete disk usage or all duplicates.
public struct StorageAnalysisReport: Sendable {
    public let roots: [URL]
    public let totalBytes: UInt64
    public let allocatedBytes: UInt64
    public let fileCount: Int
    public let examinedEntries: Int
    public let skippedSymbolicLinks: Int
    public let skippedHardLinks: Int
    public let overlappingRoots: Int
    public let largestFiles: [StorageFile]
    public let largestFolders: [StorageFolder]
    public let duplicateGroups: [StorageDuplicateGroup]
    public let omittedDuplicateGroups: Int
    public let issues: [StorageAnalysisIssue]
    public let issueCount: Int
    public let cancelled: Bool
    public let reachedEntryLimit: Bool
    public var partial: Bool { cancelled || reachedEntryLimit || issueCount > 0 }
}

public enum StorageAnalysisFailure: Error, Sendable, Equatable {
    case noSources, tooManyRoots, rootFilesystemNotAllowed, sourceChanged, crossedFilesystem, entryLimit
}

struct StorageAnalysisCheckpoint: Sendable {
    enum Kind: Sendable { case beforeHash, afterHash, beforeCompare }
    let kind: Kind
    let url: URL
}
typealias StorageAnalysisCheckpointHandler = @Sendable (StorageAnalysisCheckpoint) throws -> Void
