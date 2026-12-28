import DiskDomain
import Foundation
import Synchronization

/// A process-local capability for one uninterrupted registration. A caller
/// cannot construct, serialize or rebind it to a replacement attachment.
public struct TransferMountRegistration: Sendable, Hashable {
    public let mount: MountIdentity
    private let lifetime = UUID()

    fileprivate init(_ mount: MountIdentity) { self.mount = mount }

    public func isCurrent(in registry: TransferMountRegistry) -> Bool {
        registry.registration(for: mount) == self
    }

    /// Recheck each publication attempt, including keep-both retries. The
    /// source observation can suspend on filesystem I/O while the mount changes.
    func checkPublication(in registry: TransferMountRegistry,
                          sourceIsCurrent: () throws -> Bool,
                          validateDestination: () throws -> Void,
                          checkCancellation: () throws -> Void) throws {
        guard isCurrent(in: registry) else { throw TransferFailure.identityChanged }
        do {
            guard try sourceIsCurrent() else { throw TransferFailure.sourceChanged }
            guard isCurrent(in: registry) else { throw TransferFailure.identityChanged }
            try validateDestination()
            guard isCurrent(in: registry) else { throw TransferFailure.identityChanged }
            try checkCancellation()
        } catch {
            throw TransferFailure.observed(error, destinationCurrent: isCurrent(in: registry)) ?? error
        }
        guard isCurrent(in: registry) else { throw TransferFailure.identityChanged }
    }
}

/// Live discovery admission shared with the user-context worker. Removing a mount revokes its jobs.
public final class TransferMountRegistry: Sendable {
    private let registrations = Mutex<[MountIdentity: TransferMountRegistration]>([:])

    public init() {}

    public func update(_ currentMounts: [MountIdentity], revoking changed: Set<MountIdentity> = []) {
        // Count all claims before filtering. Even a rejected row can shadow another
        // mount by visible name, mount ID or filesystem ID.
        let paths = Dictionary(grouping: currentMounts, by: \.mountPath)
        let ids = Dictionary(grouping: currentMounts, by: \.mountID)
        let filesystems = Dictionary(grouping: currentMounts, by: \.filesystemID)
        let unique = currentMounts.filter {
            paths[$0.mountPath]?.count == 1 && ids[$0.mountID]?.count == 1 &&
                filesystems[$0.filesystemID]?.count == 1
        }
        registrations.withLock { previous in
            var next: [MountIdentity: TransferMountRegistration] = [:]
            next.reserveCapacity(unique.count)
            for mount in unique {
                let current = changed.contains(mount) ? nil : previous[mount]
                next[mount] = current ?? TransferMountRegistration(mount)
            }
            previous = next
        }
    }

    /// Stable while this exact mount is continuously and uniquely registered.
    /// Removal or ambiguity ends that registration even if the same mount returns.
    public func registration(for mount: MountIdentity) -> TransferMountRegistration? {
        registrations.withLock { $0[mount] }
    }

    public func contains(_ mount: MountIdentity) -> Bool {
        registration(for: mount) != nil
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
        guard let path = try? LocalFileURLSyntax.absolutePath(of: url) else { throw TransferFailure.invalidPath }
        let parts = path.unicodeScalars.split(separator: "/").map(String.init).filter { $0 != "." }
        guard parts.first?.lowercased() != "dev", parts.allSatisfy(isComponent) else { throw TransferFailure.invalidPath }
        return parts
    }

    /// The catalog supplies an absolute POSIX path, never a URL or a path relative to this process.
    static func mountDirectory(_ path: String) throws -> URL {
        guard path.unicodeScalars.first == "/" else { throw TransferFailure.invalidPath }
        let url = URL(filePath: path, directoryHint: .isDirectory)
        let components = try directoryComponents(url)
        guard ("/" + components.joined(separator: "/")).utf8.elementsEqual(path.utf8) else {
            throw TransferFailure.invalidPath
        }
        return url
    }

    /// Check the original URL before Foundation can drop or lossily decode its final component.
    static func sourceEntry(_ url: URL) throws -> (parent: URL, name: String) {
        let parts = try directoryComponents(url)
        guard let name = parts.last, name.utf8.elementsEqual(url.lastPathComponent.utf8) else {
            throw TransferFailure.invalidPath
        }
        let parent = url.deletingLastPathComponent()
        guard try directoryComponents(parent).elementsEqual(parts.dropLast(), by: { $0.utf8.elementsEqual($1.utf8) })
        else { throw TransferFailure.invalidPath }
        return (parent, name)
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

/// Stored in a session receipt. Only the Darwin filesystem backend can capture a live identity.
struct FileIdentity: Sendable, Equatable {
    let device: Int32
    let inode: UInt64
    let kind: UInt16
}

struct FilesystemIdentity: Sendable, Equatable {
    let first: Int32
    let second: Int32
    let type: String
    var discoveryID: String { "\(first):\(second)" }
}

#if !os(Linux) // Captured identities depend on the Darwin filesystem backend.
/// A captured directory identity; creation is only possible through the coordinator's checked capture.
public struct TransferDestination: Sendable {
    public let directory: URL
    public let registration: TransferMountRegistration
    public var mount: MountIdentity { registration.mount }
    public let policy: TransferDestinationPolicy
    let identity: FileIdentity
    let filesystem: FilesystemIdentity
    let usesNativeCollisionLookup: Bool
    let publication: TransferPublication

    init(directory: URL, registration: TransferMountRegistration, policy: TransferDestinationPolicy,
         identity: FileIdentity, filesystem: FilesystemIdentity, usesNativeCollisionLookup: Bool,
         publication: TransferPublication = .exclusiveRename) {
        self.directory = directory
        self.registration = registration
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

    /// Revoking an attachment also cancels its task. Only a cancellation
    /// signal can be reclassified. A typed worker failure stays intact.
    public static func observed(_ error: any Error, destinationCurrent: Bool) -> Self? {
        let failure = error as? Self
        guard error is CancellationError || failure == .cancelled else { return failure }
        return destinationCurrent ? .cancelled : .identityChanged
    }
}

/// Count every byte accepted by the writer, including short writes before a
/// later interruption. Confirmed item totals advance only after publication.
enum TransferWriteLoop {
    static func run(count: Int, attempted: inout UInt64, write: (_ offset: Int, _ remaining: Int) throws -> Int) throws {
        guard count >= 0, UInt64(count) <= UInt64.max - attempted else {
            throw TransferFailure.io(operation: "write count overflow", code: EOVERFLOW)
        }
        var offset = 0
        while offset < count {
            let written = try write(offset, count - offset)
            guard written > 0, written <= count - offset else {
                throw TransferFailure.io(operation: "invalid write count", code: EIO)
            }
            attempted += UInt64(written)
            offset += written
        }
    }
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
    /// A delivery observation, separate from the worker's immutable item journal.
    public internal(set) var destinationChanged = false

    /// A saved journal suffix can omit items, but each omitted record can
    /// account for at most one missing outcome. Directory rows count as none.
    public static func acceptsTotals(copied: Int, skipped: Int, failed: Int, total: Int,
                                     retained: [(TransferItemOutcome, TransferFailure?)]) -> Bool {
        guard copied >= 0, skipped >= 0, failed >= 0, total >= retained.count else { return false }
        var copies = copied, skips = skipped, failures = failed
        for (outcome, failure) in retained {
            switch outcome {
            case .copied where failure == nil: copies -= 1
            case .skipped: skips -= 1
            case .copied, .failed, .conflict: failures -= 1
            case .directoryCreated, .cancelled: break
            }
        }
        let omitted = total - retained.count
        return copies >= 0 && skips >= 0 && failures >= 0 &&
            copies <= omitted && skips <= omitted - copies && failures <= omitted - copies - skips
    }

    /// Preserve partial evidence when delivery races destination withdrawal.
    /// Never promote a stale success or accept a result from another job.
    public func received(jobID: UUID, destination: MountIdentity, selectionCurrent: Bool) throws -> Self {
        guard matches(jobID: jobID, destination: destination, selectionCurrent: selectionCurrent)
        else { throw TransferFailure.identityChanged }
        var result = self
        if !selectionCurrent { result.destinationChanged = true }
        return result
    }

    /// A late partial result can still explain what was preserved. A fresh
    /// success requires the original job, destination and live selection.
    public func matches(jobID expectedID: UUID, destination expectedMount: MountIdentity,
                        selectionCurrent: Bool) -> Bool {
        jobID == expectedID && destination == expectedMount &&
            (selectionCurrent || cancelled || failedItems > 0 || skippedItems > 0)
    }
}
