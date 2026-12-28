import CryptoKit
import Darwin
import Foundation

private struct TransferAbort: Error {
    let failure: TransferFailure
    let relativePath: String
}

private enum CollisionSearch: Error { case found }

/// Entire lifetime, including descriptor destruction, stays on TransferCoordinator.ioQueue.
final class TransferWorker {
    /// A backup has already reviewed exactly one regular file. Never expand a
    /// replacement directory or publish bytes different from that review.
    struct BackupSource {
        let parent: FileIdentity
        let file: stat
        let sha256: String
    }

    private let backupSource: BackupSource?
    private let plan: TransferPlan
    private let registry: TransferMountRegistry
    private let receiptDirectory: URL
    private let cancellation: TransferCancellation
    private let progress: @Sendable (TransferProgress) -> Void
    private let checkpoint: TransferCheckpointHandler
    private var root: Int32 = -1
    private var journal: Int32 = -1
    private var journalURL: URL
    private var recentItems: [TransferItemReceipt] = []
    private var itemCount = 0
    private var copiedFiles = 0
    private var skippedItems = 0
    private var failedItems = 0
    private var bytesCopied: UInt64 = 0
    private var wasCancelled = false
    private var cleanupDeferred: [String] = []
    private var lastProgress = ContinuousClock.now
    private let itemEncoder = JSONEncoder()

    init(plan: TransferPlan, registry: TransferMountRegistry, receiptDirectory: URL,
         cancellation: TransferCancellation, progress: @escaping @Sendable (TransferProgress) -> Void,
         checkpoint: @escaping TransferCheckpointHandler, backupSource: BackupSource? = nil) {
        self.plan = plan
        self.backupSource = backupSource
        self.registry = registry
        self.receiptDirectory = receiptDirectory
        self.cancellation = cancellation
        self.progress = progress
        self.checkpoint = checkpoint
        journalURL = receiptDirectory.appending(path: "\(plan.id.uuidString).jsonl", directoryHint: .notDirectory)
    }

    func run() throws -> TransferReceipt {
        guard getuid() != 0, geteuid() == getuid() else { throw TransferFailure.privilegedProcess }
        try checkRegistration()
        root = try TransferFS.directory(plan.destination.directory)
        defer { close(root) }
        try validate(parent: root, relativeParent: "")
        _ = try TransferPath.directoryComponents(receiptDirectory)
        try FileManager.default.createDirectory(at: receiptDirectory, withIntermediateDirectories: true)
        let receiptRoot = try TransferFS.directory(receiptDirectory)
        defer { close(receiptRoot) }
        journal = openat(receiptRoot, journalURL.lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard journal >= 0 else { throw TransferFailure.receiptUnavailable }
        defer { close(journal) }

        for (index, source) in plan.sources.enumerated() {
            // A rejected URL may decode to the name of a different, valid file.
            var sourceLabel = "Source \(index + 1)"
            do {
                try checkRegistration()
                try cancellation.check()
                let (parentURL, name) = try TransferPath.sourceEntry(source)
                sourceLabel = name
                let sourceParent = try TransferFS.directory(parentURL)
                defer { close(sourceParent) }
                try validateBackupSource(parent: sourceParent, name: name)
                // Conservatively reject either nesting direction, including a single source in the destination tree.
                guard try !TransferFS.isAncestor(root, of: sourceParent) else { throw TransferFailure.nestedSourceAndDestination }
                if let info = try TransferFS.entry(sourceParent, name), FileIdentity(info).kind == S_IFDIR {
                    let sourceDirectory = openat(sourceParent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard sourceDirectory >= 0 else { throw TransferFS.failure("open source directory") }
                    defer { close(sourceDirectory) }
                    guard try !TransferFS.isAncestor(sourceDirectory, of: root) else { throw TransferFailure.nestedSourceAndDestination }
                }
                try process(sourceParent: sourceParent, sourceName: name, destinationParent: root,
                            destinationName: name, relativeParent: "", depth: 0)
            } catch {
                let abort = error as? TransferAbort
                let reason: any Error = abort?.failure ?? error
                let failure = TransferFailure.observed(reason, destinationCurrent: plan.destination.registration.isCurrent(in: registry))
                    ?? .io(operation: "source admission", code: EIO)
                if failure == .receiptUnavailable { throw failure }
                try record(path: abort?.relativePath ?? sourceLabel,
                           outcome: failure == .cancelled ? .cancelled : .failed, failure: failure)
                if failure == .cancelled { wasCancelled = true; break }
                if failure == .identityChanged { break }
                if case .publicationUncertain = failure { break }
            }
        }
        guard fsync(journal) == 0 else { throw TransferFailure.receiptUnavailable }
        return TransferReceipt(jobID: plan.id, destination: plan.destination.mount, copiedFiles: copiedFiles,
                               skippedItems: skippedItems, failedItems: failedItems, bytesCopied: bytesCopied,
                               cancelled: wasCancelled, recentItems: recentItems, itemCount: itemCount,
                               journalURL: journalURL, cleanupDeferred: cleanupDeferred)
    }

    private func checkRegistration() throws {
        guard plan.destination.registration.isCurrent(in: registry) else { throw TransferFailure.identityChanged }
    }

    private func validateBackupSource(parent: Int32, name: String) throws {
        guard let backupSource else { return }
        guard plan.sources.count == 1, let source = plan.sources.first, plan.verifyBytes else {
            throw TransferFailure.sourceChanged
        }
        let selected = try TransferPath.sourceEntry(source)
        guard selected.name.utf8.elementsEqual(name.utf8),
              FileIdentity(try TransferFS.info(parent)) == backupSource.parent else { throw TransferFailure.sourceChanged }
        let current = try TransferFS.directory(selected.parent)
        defer { close(current) }
        guard FileIdentity(try TransferFS.info(current)) == backupSource.parent,
              let named = try TransferFS.entry(current, name), named.st_nlink == 1,
              FileIdentity(named).kind == S_IFREG, TransferFS.sameContentObservation(backupSource.file, named)
        else { throw TransferFailure.sourceChanged }
    }

    private func validate(parent: Int32, relativeParent: String, checkCancellation: Bool = true) throws {
        try checkRegistration()
        if checkCancellation { try cancellation.check() }
        guard getuid() != 0, geteuid() == getuid() else {
            throw TransferFailure.identityChanged
        }
        let reopened: Int32
        do { reopened = try TransferFS.directory(plan.destination.directory) }
        catch { throw TransferFailure.identityChanged }
        defer { close(reopened) }
        guard FileIdentity(try TransferFS.info(root)) == plan.destination.identity,
              FileIdentity(try TransferFS.info(reopened)) == plan.destination.identity,
              FilesystemIdentity(try TransferFS.filesystem(root)) == plan.destination.filesystem,
              FilesystemIdentity(try TransferFS.filesystem(parent)) == plan.destination.filesystem else {
            throw TransferFailure.identityChanged
        }
        var current = dup(root)
        guard current >= 0 else { throw TransferFS.failure("dup destination") }
        defer { close(current) }
        guard let parts = relativeParent.isEmpty ? [] : TransferPath.relativeComponents(relativeParent) else {
            throw TransferFailure.identityChanged
        }
        for component in parts {
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw TransferFailure.identityChanged }
            close(current)
            current = next
        }
        guard FileIdentity(try TransferFS.info(current)) == FileIdentity(try TransferFS.info(parent)) else {
            throw TransferFailure.identityChanged
        }
        try checkRegistration()
    }

    private func process(sourceParent: Int32, sourceName: String, destinationParent: Int32,
                         destinationName: String, relativeParent: String, depth: Int) throws {
        let path = joined(relativeParent, destinationName)
        do {
            try validate(parent: destinationParent, relativeParent: relativeParent)
            guard depth <= 128 else { throw TransferFailure.tooDeep }
            guard let initial = try TransferFS.entry(sourceParent, sourceName) else { throw TransferFailure.sourceChanged }
            let kind = FileIdentity(initial).kind
            if let backupSource {
                guard depth == 0, kind == S_IFREG, initial.st_nlink == 1,
                      TransferFS.sameContentObservation(backupSource.file, initial) else { throw TransferFailure.sourceChanged }
            }
            try plan.destination.policy.validate(name: destinationName, relativePath: path,
                                                  byteCount: kind == S_IFREG ? UInt64(max(0, initial.st_size)) : nil)
            emit(.enumerating, path: path, force: false)
            if kind == S_IFLNK || (kind == S_IFREG && initial.st_nlink > 1) {
                try record(path: path, outcome: .skipped, warnings: ["Symbolic and hard links are not followed or preserved."])
                return
            }
            guard kind == S_IFREG || kind == S_IFDIR else { throw TransferFailure.unsupportedFileType }
            guard let chosen = try chooseName(destinationName, in: destinationParent, relativeParent: relativeParent) else {
                try record(path: path, outcome: .skipped)
                return
            }
            if kind == S_IFDIR {
                try copyDirectory(sourceParent: sourceParent, sourceName: sourceName, initial: initial,
                                  destinationParent: destinationParent, destinationName: chosen,
                                  relativeParent: relativeParent, depth: depth)
            } else {
                try copyFile(sourceParent: sourceParent, sourceName: sourceName, initial: initial,
                             destinationParent: destinationParent, destinationName: chosen, relativeParent: relativeParent)
            }
        } catch {
            if let abort = error as? TransferAbort { throw abort }
            let failure = TransferFailure.observed(error, destinationCurrent: plan.destination.registration.isCurrent(in: registry))
                ?? .io(operation: "copy item", code: EIO)
            if failure == .cancelled || failure == .identityChanged || failure == .receiptUnavailable {
                throw TransferAbort(failure: failure, relativePath: path)
            }
            if case .publicationUncertain(let publishedPath) = failure {
                throw TransferAbort(failure: failure, relativePath: publishedPath)
            }
            let outcome: TransferItemOutcome = failure == .conflict ? (plan.conflicts == .skip ? .skipped : .conflict) : .failed
            try record(path: path, outcome: outcome, failure: failure)
        }
    }

    private func copyDirectory(sourceParent: Int32, sourceName: String, initial: stat,
                               destinationParent: Int32, destinationName: String, relativeParent: String, depth: Int) throws {
        let source = openat(sourceParent, sourceName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard source >= 0 else { throw TransferFS.failure("open source directory") }
        defer { close(source) }
        guard FileIdentity(try TransferFS.info(source)) == FileIdentity(initial) else { throw TransferFailure.sourceChanged }
        try validate(parent: destinationParent, relativeParent: relativeParent)
        guard mkdirat(destinationParent, destinationName, 0o700) == 0 else {
            if errno == EEXIST { throw TransferFailure.conflict }
            throw TransferFS.failure("create directory")
        }
        let destination = openat(destinationParent, destinationName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard destination >= 0 else { throw TransferFS.failure("open destination directory") }
        defer { close(destination) }
        let path = joined(relativeParent, destinationName)
        try record(path: path, outcome: .directoryCreated, warnings: ["Directories are per-item transactions; completed children remain after cancellation."])
        try TransferFS.eachName(source) { child in
            try process(sourceParent: source, sourceName: child, destinationParent: destination,
                        destinationName: child, relativeParent: path, depth: depth + 1)
        }
        guard TransferFS.sameContentObservation(initial, try TransferFS.info(source)) else { throw TransferFailure.sourceChanged }
        try validate(parent: destination, relativeParent: path)
        // macFUSE may emulate directory attributes through name-based AppleDouble writes too.
        // Apply the destination's metadata restriction to every item, not just staged files.
        let warnings = TransferFS.applyMetadata(from: source, to: destination, info: initial,
                                               preserveExtendedAttributes: plan.destination.publication != .exclusiveHardLink)
        try checkRegistration()
        try record(path: path, outcome: .directoryCreated, warnings: warnings)
    }

    private func copyFile(sourceParent: Int32, sourceName: String, initial: stat,
                          destinationParent: Int32, destinationName: String, relativeParent: String) throws {
        let source = openat(sourceParent, sourceName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard source >= 0 else { throw TransferFS.failure("open source file") }
        defer { close(source) }
        let before = try TransferFS.info(source)
        guard TransferFS.sameContentObservation(initial, before), FileIdentity(before).kind == S_IFREG,
              before.st_nlink == 1, before.st_size >= 0 else { throw TransferFailure.sourceChanged }
        let originalPath = joined(relativeParent, destinationName)
        if TransferFS.isFinderAlias(source) {
            try record(path: originalPath, outcome: .skipped, warnings: ["Finder aliases are not followed or copied."])
            return
        }
        let space = try TransferFS.filesystem(destinationParent)
        let available = space.f_bavail.multipliedReportingOverflow(by: UInt64(space.f_bsize))
        if !available.overflow, UInt64(before.st_size) > available.partialValue { throw TransferFailure.noSpace }
        try validate(parent: destinationParent, relativeParent: relativeParent)
        let temporaryName = ".macntfs-\(plan.id.uuidString)-\(UUID().uuidString).partial"
        let destination = openat(destinationParent, temporaryName, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard destination >= 0 else { throw TransferFS.failure("create temporary file") }
        defer { close(destination) }
        let temporaryIdentity = FileIdentity(try TransferFS.info(destination))
        var published = false
        var temporaryRemoved = false
        defer {
            if !temporaryRemoved { cleanup(parent: destinationParent, relativeParent: relativeParent, name: temporaryName, identity: temporaryIdentity) }
        }

        var buffer = [UInt8](repeating: 0, count: 1_048_576)
        var sourceHash = SHA256()
        var copied: UInt64 = 0
        emit(.copying, path: originalPath, force: true)
        try checkpoint(.init(kind: .beforeRead, relativePath: originalPath, bytesCopied: 0))
        while true {
            try validate(parent: destinationParent, relativeParent: relativeParent)
            let count = read(source, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw TransferFS.failure("read source")
            }
            if count == 0 { break }
            guard copied + UInt64(count) <= UInt64(before.st_size) else { throw TransferFailure.sourceChanged }
            if plan.verifyBytes {
                buffer.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        sourceHash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                    }
                }
            }
            try writeAll(destination, bytes: buffer, count: count)
            copied += UInt64(count)
            try checkpoint(.init(kind: .afterWrite, relativePath: originalPath, bytesCopied: copied))
            emit(.copying, path: originalPath, force: false)
        }
        guard copied == UInt64(before.st_size) else { throw TransferFailure.sourceChanged }
        try checkRegistration()
        var warnings = TransferFS.applyMetadata(from: source, to: destination, info: before,
                                               preserveExtendedAttributes: plan.destination.publication != .exclusiveHardLink)
        try validate(parent: destinationParent, relativeParent: relativeParent)
        guard fsync(destination) == 0 else { throw TransferFS.failure("flush temporary file") }
        let verifiedObservation = try TransferFS.info(destination)
        var digest: String?
        if plan.verifyBytes {
            emit(.verifying, path: originalPath, force: true)
            guard lseek(destination, 0, SEEK_SET) == 0 else { throw TransferFS.failure("seek verification") }
            var destinationHash = SHA256()
            while true {
                try validate(parent: destinationParent, relativeParent: relativeParent)
                let count = read(destination, &buffer, buffer.count)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw TransferFS.failure("read verification")
                }
                if count == 0 { break }
                buffer.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        destinationHash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
                    }
                }
            }
            let sourceDigest = sourceHash.finalize()
            guard sourceDigest == destinationHash.finalize() else { throw TransferFailure.verificationFailed }
            digest = sourceDigest.map { String(format: "%02x", $0) }.joined()
            if let backupSource, digest != backupSource.sha256 { throw TransferFailure.sourceChanged }
        }
        func sourceIsCurrent() throws -> Bool {
            guard TransferFS.sameContentObservation(before, try TransferFS.info(source)),
                  let named = try TransferFS.entry(sourceParent, sourceName) else { return false }
            return TransferFS.sameContentObservation(before, named)
        }
        guard try sourceIsCurrent() else { throw TransferFailure.sourceChanged }
        emit(.finalizing, path: originalPath, force: true)
        try validate(parent: destinationParent, relativeParent: relativeParent)
        // The hook models an intervening writer AFTER final checks; RENAME_EXCL still preserves it.
        try checkpoint(.init(kind: .beforePublication, relativePath: originalPath, bytesCopied: copied))
        try validate(parent: destinationParent, relativeParent: relativeParent)
        guard try sourceIsCurrent() else { throw TransferFailure.sourceChanged }
        func validateStaging() throws {
            guard let temporaryEntry = try TransferFS.entry(destinationParent, temporaryName),
                  FileIdentity(temporaryEntry) == temporaryIdentity,
                  TransferFS.sameContentObservation(verifiedObservation, temporaryEntry),
                  TransferFS.sameContentObservation(verifiedObservation, try TransferFS.info(destination)) else {
                throw TransferFailure.identityChanged
            }
        }
        try validateStaging()
        var name = destinationName
        for attempt in 0..<1_000 {
            if plan.destination.publication == .exclusiveHardLink {
                // The provider's case-sensitive lookup is weaker than the Windows-name policy.
                guard let checked = try chooseName(name, in: destinationParent, relativeParent: relativeParent) else {
                    throw TransferFailure.conflict
                }
                name = checked
            }
            // Recheck each keep-both attempt: a collision may have allowed another writer to run.
            try validate(parent: destinationParent, relativeParent: relativeParent)
            try validateStaging()
            let status: Int32
            let candidatePath = joined(relativeParent, name)
            try checkpoint(.init(kind: .beforePublicationSystemCall, relativePath: candidatePath, bytesCopied: copied))
            try plan.destination.registration.checkPublication(in: registry, sourceIsCurrent: {
                try validateBackupSource(parent: sourceParent, name: sourceName)
                return try sourceIsCurrent()
            }, validateDestination: {
                try validate(parent: destinationParent, relativeParent: relativeParent, checkCancellation: false)
                try validateStaging()
            }, checkCancellation: {
                try checkpoint(.init(kind: .afterPublicationChecks, relativePath: candidatePath, bytesCopied: copied))
                try cancellation.check()
            })
            switch plan.destination.publication {
            case .exclusiveRename:
                status = renameatx_np(destinationParent, temporaryName, destinationParent, name, UInt32(RENAME_EXCL))
            case .exclusiveHardLink:
                // linkat never replaces an existing name. No AT_SYMLINK_FOLLOW is permitted.
                status = linkat(destinationParent, temporaryName, destinationParent, name, 0)
            }
            if status == 0 {
                published = true
                temporaryRemoved = plan.destination.publication == .exclusiveRename
                break
            }
            guard errno == EEXIST else { throw TransferFS.failure("publish without replacement") }
            guard plan.conflicts == .keepBoth else { throw TransferFailure.conflict }
            try validate(parent: destinationParent, relativeParent: relativeParent)
            guard let alternate = try chooseName(destinationName, in: destinationParent, relativeParent: relativeParent, startingAt: attempt + 2) else {
                throw TransferFailure.conflict
            }
            name = alternate
        }
        guard published else { throw TransferFailure.conflict }
        let publishedPath = joined(relativeParent, name)
        // Publication cannot be rolled back. Finish this item's checks and
        // receipt, then honor cancellation if there is more work to do.
        func publishedCheckpoint(_ kind: TransferCheckpoint.Kind) throws {
            do { try checkpoint(.init(kind: kind, relativePath: publishedPath, bytesCopied: copied)) }
            catch TransferFailure.cancelled { cancellation.cancel() }
            try checkRegistration()
        }
        do {
            try publishedCheckpoint(plan.destination.publication == .exclusiveHardLink ? .afterLink : .afterRename)
            try validate(parent: destinationParent, relativeParent: relativeParent, checkCancellation: false)
            if plan.destination.publication == .exclusiveHardLink {
                try publishedCheckpoint(.beforeTemporaryCleanup)
                cleanup(parent: destinationParent, relativeParent: relativeParent, name: temporaryName, identity: temporaryIdentity)
                temporaryRemoved = true // cleanup either removed it or recorded a deferred path.
                if cleanupDeferred.contains(joined(relativeParent, temporaryName)) {
                    warnings.append("The copied file is published; its staging name could not be safely removed.")
                }
            }
            try checkRegistration()
            if fsync(destinationParent) != 0 { warnings.append("Directory flush was unavailable; hardware persistence is not established.") }
            try publishedCheckpoint(.afterPublication)
            try validate(parent: destinationParent, relativeParent: relativeParent, checkCancellation: false)
            if plan.destination.publication == .exclusiveHardLink || !plan.destination.usesNativeCollisionLookup {
                // A folded-name competitor can arrive during publication, cleanup or flush.
                // Two directory entries conflict even when they hard-link the same inode.
                let key = plan.destination.policy.collisionKey(name)
                var found = false
                try TransferFS.eachName(destinationParent) { other in
                    guard plan.destination.policy.collisionKey(other) == key else { return }
                    guard !found, let entry = try TransferFS.entry(destinationParent, other),
                          FileIdentity(entry) == temporaryIdentity else { throw TransferFailure.conflict }
                    found = true
                }
                guard found else { throw TransferFailure.verificationFailed }
                try validate(parent: destinationParent, relativeParent: relativeParent, checkCancellation: false)
            }
            let finalized = try TransferFS.info(destination)
            guard let publishedEntry = try TransferFS.entry(destinationParent, name),
                  FileIdentity(publishedEntry) == temporaryIdentity,
                  FileIdentity(finalized) == temporaryIdentity,
                  finalized.st_size == verifiedObservation.st_size,
                  finalized.st_mtimespec.tv_sec == verifiedObservation.st_mtimespec.tv_sec,
                  finalized.st_mtimespec.tv_nsec == verifiedObservation.st_mtimespec.tv_nsec else {
                throw TransferFailure.verificationFailed
            }
            try checkRegistration()
        } catch {
            throw TransferFailure.publicationUncertain(path: publishedPath)
        }
        try record(path: publishedPath, outcome: .copied, bytes: copied, digest: digest, warnings: warnings)
    }

    private func chooseName(_ name: String, in parent: Int32, relativeParent: String, startingAt: Int = 1) throws -> String? {
        func collides(_ candidate: String) throws -> Bool {
            try cancellation.check()
            if plan.destination.usesNativeCollisionLookup {
                return try TransferFS.entry(parent, candidate) != nil
            }
            let key = plan.destination.policy.collisionKey(candidate)
            do {
                try TransferFS.eachName(parent) { entry in
                    try cancellation.check()
                    if plan.destination.policy.collisionKey(entry) == key { throw CollisionSearch.found }
                }
            } catch CollisionSearch.found {
                return true
            }
            return false
        }
        if startingAt == 1, try !collides(name) { return name }
        switch plan.conflicts {
        case .ask: throw TransferFailure.conflict
        case .skip: return nil
        case .keepBoth:
            let path = name as NSString
            let suffix = path.pathExtension
            let stem = suffix.isEmpty ? name : path.deletingPathExtension
            for counter in max(2, startingAt)..<10_000 {
                let candidate = "\(stem) (\(counter))" + (suffix.isEmpty ? "" : ".\(suffix)")
                try plan.destination.policy.validate(name: candidate, relativePath: joined(relativeParent, candidate), byteCount: nil)
                if try !collides(candidate) { return candidate }
            }
            throw TransferFailure.conflict
        }
    }

    private func cleanup(parent: Int32, relativeParent: String, name: String, identity: FileIdentity) {
        do {
            try validate(parent: parent, relativeParent: relativeParent, checkCancellation: false)
            guard let entry = try TransferFS.entry(parent, name), FileIdentity(entry) == identity else {
                cleanupDeferred.append(joined(relativeParent, name)); return
            }
            try checkRegistration()
            if unlinkat(parent, name, 0) != 0 { cleanupDeferred.append(joined(relativeParent, name)) }
        } catch { cleanupDeferred.append(joined(relativeParent, name)) }
    }

    private func writeAll(_ descriptor: Int32, bytes: [UInt8], count: Int) throws {
        try bytes.withUnsafeBytes { raw in
            try TransferWriteLoop.run(count: count, attempted: &bytesCopied) { offset, remaining in
                while true {
                    try cancellation.check()
                    try checkRegistration()
                    let written = write(descriptor, raw.baseAddress!.advanced(by: offset), remaining)
                    if written >= 0 { return written }
                    if errno != EINTR { throw TransferFS.failure("write") }
                }
            }
        }
    }

    private func record(path: String, outcome: TransferItemOutcome, bytes: UInt64 = 0,
                        digest: String? = nil, failure: TransferFailure? = nil, warnings: [String] = []) throws {
        let item = TransferItemReceipt(relativePath: path, outcome: outcome, bytesCopied: bytes,
                                       sha256: digest, failure: failure, warnings: warnings,
                                       remainingTemporaryPaths: cleanupDeferred.isEmpty ? nil : cleanupDeferred)
        let data = try itemEncoder.encode(item) + Data([10])
        // Receipt completion must remain possible after cancellation.
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = write(journal, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw TransferFailure.receiptUnavailable }
                offset += count
            }
        }
        itemCount += 1
        recentItems.append(item)
        if recentItems.count > 256 { recentItems.removeFirst() }
        if outcome == .copied { copiedFiles += 1 }
        if outcome == .skipped { skippedItems += 1 }
        if outcome == .failed || outcome == .conflict { failedItems += 1 }
    }

    private func emit(_ phase: TransferPhase, path: String, force: Bool) {
        let now = ContinuousClock.now
        guard force || lastProgress.duration(to: now) >= .milliseconds(100) else { return }
        lastProgress = now
        progress(.init(jobID: plan.id, phase: phase, relativePath: path,
                       bytesCopied: bytesCopied, completedFiles: copiedFiles))
    }

    private func joined(_ parent: String, _ name: String) -> String { parent.isEmpty ? name : "\(parent)/\(name)" }
}
