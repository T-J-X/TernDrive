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

    public func validate(name: String, relativePath: String, byteCount: UInt64?) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.contains("\0"), name.utf8.count <= 255,
              relativePath.utf8.count <= maximumRelativePathBytes else {
            throw TransferFailure.invalidName
        }
        if let limit = maximumFileBytes, let byteCount, byteCount > limit {
            throw TransferFailure.fileTooLarge(limit: limit)
        }
        if windowsCompatibleNames {
            let forbidden = CharacterSet(charactersIn: "<>:\"\\|?*").union(.controlCharacters)
            let stem = name.split(separator: ".", omittingEmptySubsequences: false)[0].uppercased()
            let reserved = ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"]
                + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] }
                + ["COM¹", "COM²", "COM³", "LPT¹", "LPT²", "LPT³"]
            guard name.rangeOfCharacter(from: forbidden) == nil, !name.hasSuffix("."),
                  !name.hasSuffix(" "), !reserved.contains(stem), name.utf16.count <= 255 else {
                throw TransferFailure.invalidName
            }
        }
    }

    func collisionKey(_ name: String) -> String {
        let normalized = name.precomposedStringWithCanonicalMapping
        return caseSensitiveNames ? normalized : normalized.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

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
