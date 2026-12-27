#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import Observation
import RecoveryKit
import Synchronization

/// Quick Look receives only a private copy of the bytes returned by the verified
/// reader. Keep both parent descriptors until dismissal so cleanup never walks
/// a replacement path or recursively removes another file.
final class RecoveryPreviewSnapshot: Sendable {
    let url: URL
    private let base: Int32
    private let directory: Int32
    private let file: Int32
    private let removed = Mutex(false)

    private init(base: Int32, directory: Int32, file: Int32, url: URL) {
        self.base = base
        self.directory = directory
        self.file = file
        self.url = url
    }

    static func make(_ data: Data, for kind: ParallelFileCarver.CarvedFileKind) throws -> RecoveryPreviewSnapshot {
        try Task.checkCancellation()
        guard !data.isEmpty, data.count <= RecoveryGallery.maximumPreviewBytes else { throw RecoveryFailure.outputLimit }
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let folder = temporary.appendingPathComponent("TernDrive-preview-" + UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent("Preview." + kind.rawValue)
        let directoryFlags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        let base = open(temporary.path, directoryFlags)
        guard base >= 0 else { throw RecoveryFailure.destinationChanged }
        guard mkdirat(base, folder.lastPathComponent, 0o700) == 0 else {
            close(base)
            throw RecoveryFailure.destinationChanged
        }
        let directory = openat(base, folder.lastPathComponent, directoryFlags)
        guard directory >= 0 else { close(base); throw RecoveryFailure.destinationChanged }
        var folderInfo = stat()
        guard fstat(directory, &folderInfo) == 0, folderInfo.st_uid == getuid(), folderInfo.st_mode & 0o077 == 0,
              matches(directory, parent: base, name: folder.lastPathComponent) else {
            close(directory)
            close(base)
            throw RecoveryFailure.destinationChanged
        }
        let file = openat(directory, url.lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard file >= 0 else {
            if matches(directory, parent: base, name: folder.lastPathComponent) {
                _ = unlinkat(base, folder.lastPathComponent, AT_REMOVEDIR)
            }
            close(directory)
            close(base)
            throw RecoveryFailure.destinationChanged
        }
        let snapshot = RecoveryPreviewSnapshot(base: base, directory: directory, file: file, url: url)
        try snapshot.populate(data)
        return snapshot
    }

    private func populate(_ data: Data) throws {
        try data.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { throw RecoveryFailure.outputLimit }
            var progress = 0
            while progress < buffer.count {
                try Task.checkCancellation()
                let count = write(file, start.advanced(by: progress), min(256 * 1_024, buffer.count - progress))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw RecoveryFailure.io(count < 0 ? errno : EIO) }
                progress += count
            }
        }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_size == data.count, info.st_nlink == 1,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_mode & S_IFMT == S_IFREG,
              Self.matches(file, parent: directory, name: url.lastPathComponent),
              Self.matches(directory, parent: base, name: url.deletingLastPathComponent().lastPathComponent) else {
            throw RecoveryFailure.destinationChanged
        }
        try Task.checkCancellation()
    }

    private static func matches(_ descriptor: Int32, parent: Int32, name: String) -> Bool {
        var opened = stat(), named = stat()
        return fstat(descriptor, &opened) == 0 && fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0 &&
            opened.st_dev == named.st_dev && opened.st_ino == named.st_ino
    }

    /// A completed Swift task may retain its result beyond dismissal. Unlink
    /// immediately while the descriptors still identify this private copy.
    func remove() {
        removed.withLock { removed in
            guard !removed else { return }
            removed = true
            if Self.matches(file, parent: directory, name: url.lastPathComponent) {
                _ = unlinkat(directory, url.lastPathComponent, 0)
            }
            let folder = url.deletingLastPathComponent().lastPathComponent
            if Self.matches(directory, parent: base, name: folder) {
                _ = unlinkat(base, folder, AT_REMOVEDIR)
            }
        }
    }

    deinit {
        remove()
        close(file)
        close(directory)
        close(base)
    }
}

/// The last completed scan is the only source of gallery data. A picker change,
/// another scan, leaving the view or shutdown invalidates outstanding results.
@MainActor @Observable
final class RecoveryGalleryModel {
    typealias Candidate = RecoveryGallery.Candidate
    private(set) var candidates: [Candidate] = []
    private(set) var selected: Candidate?
    private(set) var message: String?
    private(set) var isLoading = false
    private(set) var isPreparingPreview = false
    private(set) var isBusy = false
    private var preview: RecoveryPreviewSnapshot?
    var previewURL: URL? { preview?.url }
    var canPreview: Bool { selected?.canPreview == true && !isBusy && preview == nil && permitted() }
    private var accepting: Bool
    @ObservationIgnored private var receipt: RecoveryReceipt?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var operation = UUID()
    @ObservationIgnored private let validate: @Sendable (RecoveryReceipt) async throws -> URL
    @ObservationIgnored var permitted: @MainActor () -> Bool = { true }

    init(isFixture: Bool, validate: @escaping @Sendable (RecoveryReceipt) async throws -> URL) {
        accepting = !isFixture
        self.validate = validate
    }

    func bind(_ newReceipt: RecoveryReceipt?) {
        clear()
        receipt = nil
        guard accepting, let newReceipt, newReceipt.scanCompleted, !newReceipt.cancelled,
              newReceipt.sourceObservationUnchanged, newReceipt.destinationObservationUnchanged,
              newReceipt.issue == nil else { return }
        receipt = newReceipt
    }

    func show(jobID: UUID) {
        guard accepting, let receipt, receipt.jobID == jobID else { return }
        clear()
        guard permitted() else {
            message = "Wait for other disk operations to finish, then check the results again."
            return
        }
        isLoading = true
        run(receipt) {
            try RecoveryGallery.candidates(for: receipt)
        } present: { model, items in
            model.candidates = items
            model.selected = items.first
        }
    }

    func select(_ candidate: Candidate) {
        guard !isBusy, candidates.contains(candidate) else { return }
        dismissPreview()
        selected = candidate
        message = nil
    }

    func previewSelection() {
        guard accepting, canPreview, let receipt, let selected else { return }
        isPreparingPreview = true
        message = nil
        run(receipt, discard: { $0.remove() }) {
            let data = try RecoveryGallery.previewData(for: selected, receipt: receipt)
            return try RecoveryPreviewSnapshot.make(data, for: selected.kind)
        } present: { model, snapshot in
            model.preview = snapshot
        }
    }

    func dismissPreview() {
        preview?.remove()
        preview = nil
    }

    func hide(jobID: UUID) {
        guard jobID == receipt?.jobID else { return }
        clear()
    }

    func beginClosing() {
        accepting = false
        bind(nil)
    }

    func waitForCompletion() async { await worker?.value }

    private func clear() {
        worker?.cancel()
        dismissPreview()
        candidates.removeAll()
        selected = nil
        isLoading = false
        isPreparingPreview = false
        message = nil
    }

    private func run<T: Sendable>(
        _ receipt: RecoveryReceipt, discard: @escaping @Sendable (T) -> Void = { _ in },
        read: @escaping @Sendable () throws -> T,
        present: @escaping @MainActor (RecoveryGalleryModel, T) -> Void
    ) {
        let previous = worker
        let id = UUID()
        operation = id
        isBusy = true
        worker = Task { [weak self, validate] in
            defer { self?.finish(id) }
            await previous?.value
            do {
                try Task.checkCancellation()
                guard try await validate(receipt).absoluteString.utf8.elementsEqual(receipt.directory.absoluteString.utf8)
                else { throw RecoveryFailure.destinationChanged }
                try Task.checkCancellation()
                let background = Task.detached(priority: .utility, operation: read)
                let result = try await withTaskCancellationHandler {
                    try await background.value
                } onCancel: { background.cancel() }
                var accepted = false
                defer { if !accepted { discard(result) } }
                try Task.checkCancellation()
                guard try await validate(receipt).absoluteString.utf8.elementsEqual(receipt.directory.absoluteString.utf8)
                else { throw RecoveryFailure.destinationChanged }
                try Task.checkCancellation()
                guard let self, self.accepting, self.operation == id, self.receipt?.jobID == receipt.jobID,
                      self.permitted() else { throw RecoveryFailure.destinationChanged }
                present(self, result)
                accepted = true
            } catch {
                guard let self, !Task.isCancelled, self.accepting, self.operation == id else { return }
                self.candidates.removeAll()
                self.selected = nil
                self.message = "The recovery files could not be verified. Check the destination and try again."
            }
        }
    }

    private func finish(_ id: UUID) {
        guard id == operation else { return }
        isLoading = false
        isPreparingPreview = false
        isBusy = false
        worker = nil
    }
}
