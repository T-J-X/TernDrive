import DiskDomain
import Foundation
import Synchronization

/// Live discovery admission shared with the user-context worker. Removing a mount revokes its jobs.
public final class TransferMountRegistry: Sendable {
    private let mounts = Mutex<Set<MountIdentity>>([])

    public init() {}

    public func update(_ currentMounts: [MountIdentity]) {
        mounts.withLock { $0 = Set(currentMounts) }
    }

    public func contains(_ mount: MountIdentity) -> Bool {
        mounts.withLock { $0.contains(mount) }
    }
}

/// Explicit conflict choices. Replacement is intentionally unavailable without compare-and-replace.
public enum TransferConflictPolicy: String, Codable, Sendable {
    case ask, skip, keepBoth
}

/// POSIX separators are ASCII scalars. A following combining mark can hide a separator
/// from Character-based splitting, leaving multiple components in one no-follow lookup.
enum TransferPath {
    static func isComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(0) && !name.unicodeScalars.contains("/")
    }

    static func relativeComponents(_ path: String) -> [String]? {
        let parts = path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return !parts.isEmpty && parts.allSatisfy(isComponent) ? parts : nil
    }

    static func directoryComponents(_ url: URL) throws -> [String] {
        let path = url.path.unicodeScalars
        guard url.isFileURL, (url.host ?? "").isEmpty, url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil, path.first == "/",
              !url.absoluteString.lowercased().contains("%00"),
              !url.absoluteString.lowercased().contains("%2f") else { throw TransferFailure.invalidPath }
        let parts = path.split(separator: "/").map(String.init).filter { $0 != "." }
        guard parts.first?.lowercased() != "dev", parts.allSatisfy(isComponent) else { throw TransferFailure.invalidPath }
        return parts
    }
}

/// Conservative name rules; FAT32/exFAT always apply Windows portability and their size limits.
public struct TransferDestinationPolicy: Sendable, Equatable {
    public let windowsCompatibleNames: Bool
    public let caseSensitiveNames: Bool
    public let maximumFileBytes: UInt64?
    public let maximumRelativePathBytes: Int

    public init(windowsCompatibleNames: Bool = false, caseSensitiveNames: Bool = false,
                maximumFileBytes: UInt64? = nil, maximumRelativePathBytes: Int = 1_023) {
        self.windowsCompatibleNames = windowsCompatibleNames
        self.caseSensitiveNames = caseSensitiveNames
        self.maximumFileBytes = maximumFileBytes
        self.maximumRelativePathBytes = max(1, min(1_023, maximumRelativePathBytes))
    }

    public static let native = Self()
    public static let fat32 = Self(windowsCompatibleNames: true, maximumFileBytes: 4_294_967_295)

    /// Only the immediate child assigned by the helper can be offered in Finder or for copy.
    public static func isManagedNTFSMountPath(_ path: String) -> Bool {
        let prefix = "/Volumes/TernDrive/"
        guard path.hasPrefix(prefix) else { return false }
        let leaf = String(path.dropFirst(prefix.count))
        return leaf.utf8.count <= 255 && TransferPath.isComponent(leaf) &&
            !leaf.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    public func validate(name: String, relativePath: String, byteCount: UInt64?) throws {
        _ = try validatedComponents(of: relativePath, leaf: name, byteCount: byteCount)
    }

    private static let forbidden = CharacterSet(charactersIn: "<>:\"\\|?*").union(.controlCharacters)
    private static let reserved = Set(["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"]
        + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] }
        + ["COM¹", "COM²", "COM³", "LPT¹", "LPT²", "LPT³"])

    /// Validate the entire path before creating its first child. Preserve the exact leaf bytes
    /// even when two spellings would compare equal for conflict detection.
    func validatedComponents(of path: String, leaf: String? = nil, byteCount: UInt64? = nil) throws -> [String] {
        guard path.utf8.count <= maximumRelativePathBytes,
              let parts = TransferPath.relativeComponents(path),
              parts.allSatisfy({ $0.utf8.count <= 255 }) else { throw TransferFailure.invalidName }
        if let leaf, parts.last?.utf8.elementsEqual(leaf.utf8) != true { throw TransferFailure.invalidName }
        if let limit = maximumFileBytes, let byteCount, byteCount > limit {
            throw TransferFailure.fileTooLarge(limit: limit)
        }
        if windowsCompatibleNames {
            for name in parts {
                var stem = String(name.unicodeScalars.prefix { $0 != "." }).uppercased()
                while stem.last == " " { stem.removeLast() }
                guard name.rangeOfCharacter(from: Self.forbidden) == nil, name.unicodeScalars.last != ".",
                      name.unicodeScalars.last != " ", !Self.reserved.contains(stem), name.utf16.count <= 255 else {
                    throw TransferFailure.invalidName
                }
            }
        }
        return parts
    }

    /// Include the run ID in the size limit for paths read back from the backup manifest.
    func backupPath(runID: UUID, key: String, leaf: String, byteCount: UInt64) throws -> (relative: String, parent: String) {
        let path = runID.uuidString + "/" + key
        let parts = try validatedComponents(of: path, leaf: leaf, byteCount: byteCount)
        return (path, parts.dropLast().joined(separator: "/"))
    }

    func collisionKey(_ name: String) -> String {
        let normalized = name.precomposedStringWithCanonicalMapping
        return caseSensitiveNames ? normalized : normalized.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

#if !os(Linux) // Captured identities depend on the Darwin filesystem backend.
/// A captured directory identity; creation is only possible through the coordinator's checked capture.
public struct TransferDestination: Sendable {
    public let directory: URL
    public let mount: MountIdentity
    public let policy: TransferDestinationPolicy
    let identity: FileIdentity
    let filesystem: FilesystemIdentity
    let usesNativeCollisionLookup: Bool
    let publication: TransferPublication

    init(directory: URL, mount: MountIdentity, policy: TransferDestinationPolicy,
         identity: FileIdentity, filesystem: FilesystemIdentity, usesNativeCollisionLookup: Bool,
         publication: TransferPublication = .exclusiveRename) {
        self.directory = directory
        self.mount = mount
        self.policy = policy
        self.identity = identity
        self.filesystem = filesystem
        self.usesNativeCollisionLookup = usesNativeCollisionLookup
        self.publication = publication
    }
}

enum TransferPublication: Sendable { case exclusiveRename, exclusiveHardLink }

/// Immutable user-process input. All sources remain untouched; links are reported and skipped.
public struct TransferPlan: Sendable {
    public let id: UUID
    public let sources: [URL]
    public let destination: TransferDestination
    public let conflicts: TransferConflictPolicy
    public let verifyBytes: Bool

    public init(id: UUID = UUID(), sources: [URL], destination: TransferDestination,
                conflicts: TransferConflictPolicy = .ask, verifyBytes: Bool = false) {
        self.id = id
        self.sources = sources
        self.destination = destination
        self.conflicts = conflicts
        self.verifyBytes = verifyBytes
    }
}
#endif

public enum TransferFailure: Error, Codable, Sendable, Equatable {
    case cancelled, identityChanged, readOnlyDestination, unqualifiedFilesystem(String)
    case privilegedProcess, invalidName, invalidPath, nestedSourceAndDestination
    case fileTooLarge(limit: UInt64), conflict, sourceChanged, unsupportedFileType
    case noSpace, verificationFailed, io(operation: String, code: Int32), tooDeep
    case alreadyRunning, receiptUnavailable
    /// A new name was created but its final identity could not be established; never retry automatically.
    case publicationUncertain(path: String)
}

public enum TransferPhase: String, Codable, Sendable {
    case enumerating, copying, verifying, finalizing
}

/// Measured progress has no invented total or durability/eject promise.
public struct TransferProgress: Sendable {
    public let jobID: UUID
    public let phase: TransferPhase
    public let relativePath: String
    public let bytesCopied: UInt64
    public let completedFiles: Int
}

public enum TransferItemOutcome: String, Codable, Sendable {
    case copied, directoryCreated, skipped, conflict, failed, cancelled
}

/// A per-item record. The journal contains every record; the returned receipt retains a bounded suffix.
public struct TransferItemReceipt: Codable, Sendable {
    public let relativePath: String
    public let outcome: TransferItemOutcome
    public let bytesCopied: UInt64
    public let sha256: String?
    public let failure: TransferFailure?
    public let warnings: [String]
    /// Persisted names whose cleanup was refused; never interpret these as authorization after reconnect.
    public let remainingTemporaryPaths: [String]?
}

/// Copy completion does not assert hardware persistence or safe removal.
public struct TransferReceipt: Sendable {
    public let jobID: UUID
    public let destination: MountIdentity
    public let copiedFiles: Int
    public let skippedItems: Int
    public let failedItems: Int
    public let bytesCopied: UInt64
    public let cancelled: Bool
    public let recentItems: [TransferItemReceipt]
    public let itemCount: Int
    public let journalURL: URL
    public let cleanupDeferred: [String]
}
