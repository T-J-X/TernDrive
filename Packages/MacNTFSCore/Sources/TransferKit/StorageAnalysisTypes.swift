import Foundation
#if canImport(Darwin)
import Darwin
#endif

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
}

struct StorageFingerprint: Sendable, Equatable {
    let node: StorageNode
    let size: Int64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int
    let kind: UInt16
}

#if canImport(Darwin)
extension StorageNode {
    init(_ value: stat) { device = value.st_dev; inode = value.st_ino }
}

extension StorageFingerprint {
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
#endif

/// An observed regular file. Its identity must be revalidated before Finder access.
public struct StorageFile: Sendable, Identifiable, Equatable {
    public var id: String { "\(fingerprint.node.device):\(fingerprint.node.inode)" }
    public let url: URL
    public let bytes: UInt64
    public let allocatedBytes: UInt64
    let fingerprint: StorageFingerprint
    let rootURL: URL
    let rootNode: StorageNode
    let filesystem: FilesystemIdentity

    public func matchesLocation(_ candidate: URL) -> Bool {
        url.isFileURL && candidate.isFileURL && url.absoluteString.utf8.elementsEqual(candidate.absoluteString.utf8)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.url.absoluteString.utf8.elementsEqual(rhs.url.absoluteString.utf8) &&
            lhs.rootURL.absoluteString.utf8.elementsEqual(rhs.rootURL.absoluteString.utf8) &&
            lhs.fingerprint == rhs.fingerprint && lhs.rootNode == rhs.rootNode && lhs.filesystem == rhs.filesystem &&
            lhs.bytes == rhs.bytes && lhs.allocatedBytes == rhs.allocatedBytes
    }
}

/// Directory totals count distinct file inodes once across the selected roots.
public struct StorageFolder: Sendable, Identifiable {
    public var id: String { url.absoluteString }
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

    /// Progress closures hop back to the main actor independently. A delayed update
    /// must never replace newer cumulative counts from the same run.
    public func follows(_ previous: Self?) -> Bool {
        guard examinedEntries >= 0, uniqueFiles >= 0, hashedFiles >= 0,
              hashedFiles <= uniqueFiles, uniqueFiles <= examinedEntries else { return false }
        guard let previous else { return true }
        return examinedEntries >= previous.examinedEntries && uniqueFiles >= previous.uniqueFiles &&
            bytes >= previous.bytes && hashedFiles >= previous.hashedFiles
    }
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
    public private(set) var cancelled: Bool
    public let reachedEntryLimit: Bool
    // Capture the run's choice independently of subsequent changes to the scan controls.
    public let duplicateCheckRequested: Bool
    public let duplicatePathLimitReached: Bool
    public var partial: Bool { cancelled || reachedEntryLimit || issueCount > 0 || duplicatePathLimitReached }
    public var duplicateReview: StorageDuplicateReview {
        StorageDuplicateReview(requested: duplicateCheckRequested, partial: partial,
                               retainedGroups: duplicateGroups.count, omittedGroups: omittedDuplicateGroups)
    }

    /// Cancellation may arrive after the worker's last check but before the main actor accepts its report.
    public func recordingCancellation() -> Self {
        var updated = self
        updated.cancelled = true
        return updated
    }

    public func contains(_ file: StorageFile) -> Bool {
        largestFiles.contains(file) || duplicateGroups.contains { $0.files.contains(file) }
    }
}

public enum StorageAnalysisFailure: Error, Sendable, Equatable {
    case noSources, tooManyRoots, rootFilesystemNotAllowed, sourceChanged, crossedFilesystem, entryLimit, invalidSize
}

/// Darwin reports st_blocks in 512-byte units, independent of the logical sector size.
struct StorageSize: Equatable, Sendable {
    let logical: UInt64
    let allocated: UInt64

    static let zero = StorageSize(logical: 0, allocated: 0)

    private init(logical: UInt64, allocated: UInt64) {
        self.logical = logical
        self.allocated = allocated
    }

    init(bytes: Int64, blocks: Int64) throws {
        guard let logical = UInt64(exactly: bytes), let blocks = UInt64(exactly: blocks) else {
            throw StorageAnalysisFailure.invalidSize
        }
        let allocated = blocks.multipliedReportingOverflow(by: 512)
        guard !allocated.overflow else { throw StorageAnalysisFailure.invalidSize }
        self.init(logical: logical, allocated: allocated.partialValue)
    }

    func adding(_ other: Self) throws -> Self {
        let logical = self.logical.addingReportingOverflow(other.logical)
        let allocated = self.allocated.addingReportingOverflow(other.allocated)
        guard !logical.overflow, !allocated.overflow else { throw StorageAnalysisFailure.invalidSize }
        return Self(logical: logical.partialValue, allocated: allocated.partialValue)
    }
}

struct StorageAnalysisCheckpoint: Sendable {
    enum Kind: Sendable { case beforeHash, afterHash, beforeCompare }
    let kind: Kind
    let url: URL
}
typealias StorageAnalysisCheckpointHandler = @Sendable (StorageAnalysisCheckpoint) throws -> Void
