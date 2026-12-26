import Darwin
import Foundation

/// Scans and hashes on a serial blocking-I/O queue; never mutates analyzed files.
public actor StorageAnalysisService {
    private static let queue = DispatchQueue(label: "TernDrive.StorageAnalysisIO", qos: .utility)
    private var cancellation: TransferCancellation?
    private let checkpoint: StorageAnalysisCheckpointHandler

    public init() { checkpoint = { _ in } }
    init(checkpoint: @escaping StorageAnalysisCheckpointHandler) { self.checkpoint = checkpoint }

    /// Returns partial results on cancellation, entry limits or unreadable entries.
    public func analyze(_ options: StorageAnalysisOptions,
                        progress: @escaping @Sendable (StorageAnalysisProgress) -> Void = { _ in }) async throws -> StorageAnalysisReport {
        guard cancellation == nil else { throw TransferFailure.alreadyRunning }
        let token = TransferCancellation()
        cancellation = token
        defer { cancellation = nil }
        let checkpoint = checkpoint
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.queue.async {
                    continuation.resume(with: Result {
                        try StorageAnalysisWorker(options: options, cancellation: token, progress: progress, checkpoint: checkpoint).run()
                    })
                }
            }
        } onCancel: { token.cancel() }
    }

    public func cancel() { cancellation?.cancel() }

    /// Refuses stale or symlink-substituted paths before revealing a result in Finder.
    public func validatedURL(for file: StorageFile) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            Self.queue.async {
                continuation.resume(with: Result {
                    let descriptor = try StorageAnalysisWorker.openValidated(file)
                    defer { close(descriptor) }
                    return file.url
                })
            }
        }
    }
}
