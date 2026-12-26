import DiskDomain
import Foundation

/// Ordinary-user recovery input. Only regular flat disk images are admitted; no device path is accepted.
public struct RecoveryRequest: Sendable {
    public let id: UUID
    public let sourceImage: URL
    public let destinationDirectory: URL
    public let destinationMount: MountIdentity
    /// Nil requests every supported signature. An explicit empty selection is refused.
    public let allowedKinds: Set<ParallelFileCarver.CarvedFileKind>?
    let outputCaptureID: UUID?
    let selectedSource: RecoveryImageSelection?
    public init(id: UUID = UUID(), sourceImage: URL, destinationDirectory: URL, destinationMount: MountIdentity, allowedKinds: Set<ParallelFileCarver.CarvedFileKind>? = nil) {
        self.id = id; self.sourceImage = sourceImage
        self.destinationDirectory = destinationDirectory; self.destinationMount = destinationMount
        self.allowedKinds = allowedKinds
        outputCaptureID = nil
        selectedSource = nil
    }
    public init(id: UUID = UUID(), sourceImage: URL, output: RecoveryOutputFolder, allowedKinds: Set<ParallelFileCarver.CarvedFileKind>? = nil) {
        self.id = id; self.sourceImage = sourceImage; destinationDirectory = output.directory
        destinationMount = output.mount; outputCaptureID = output.id
        self.allowedKinds = allowedKinds
        selectedSource = nil
    }

    /// The app uses the source observation from the user's selection, independent of GPT availability.
    public init(id: UUID = UUID(), selectedSource: RecoveryImageSelection, output: RecoveryOutputFolder,
                allowedKinds: Set<ParallelFileCarver.CarvedFileKind>? = nil) {
        self.id = id
        self.selectedSource = selectedSource
        sourceImage = selectedSource.image
        destinationDirectory = output.directory
        destinationMount = output.mount
        outputCaptureID = output.id
        self.allowedKinds = allowedKinds
    }
}

/// An ordinary-file output selection retained by one coordinator, never helper disk-operation authority.
public struct RecoveryOutputFolder: Sendable {
    public let id: UUID
    public let directory: URL
    public let mount: MountIdentity
    var observation: RecoveryDirectoryIdentity? = nil

    /// Capture IDs are intentionally fresh. Compare the filesystem and opened folder,
    /// not just the display path, before accepting the user's earlier selection.
    public func revalidates(_ selected: Self) -> Bool {
        directory == selected.directory && observation != nil && observation == selected.observation &&
            mount.filesystemID == selected.mount.filesystemID && mount.mountPath == selected.mount.mountPath &&
            mount.ownerUserID == selected.mount.ownerUserID && mount.accessMode == .readWrite &&
            selected.mount.accessMode == .readWrite
    }
}

/// Measured reads can revisit image regions during carving; they are not a completion percentage.
public struct RecoveryProgress: Sendable {
    public let jobID: UUID
    public let imageBytes: UInt64
    public let bytesRead: UInt64
    public let phase: String
    public let candidatesFound: Int

    public var totalBytes: UInt64 { imageBytes }

    public init(jobID: UUID, imageBytes: UInt64, bytesRead: UInt64, phase: String, candidatesFound: Int = 0) {
        self.jobID = jobID; self.imageBytes = imageBytes; self.bytesRead = bytesRead; self.phase = phase
        self.candidatesFound = candidatesFound
    }
}

/// Carved files are candidates, without original names/folders or a promise of complete recovery.
public struct RecoveryReceipt: Sendable {
    public let jobID: UUID
    public let destinationMount: MountIdentity
    public let directory: URL
    public let candidateFiles: Int
    public let candidateBytes: UInt64
    public let scanCompleted: Bool
    public let cancelled: Bool
    public let sourceObservationUnchanged: Bool
    public let issue: String?
    let directoryDevice: UInt64
    let directoryInode: UInt64
    let requiresDiscoveryRegistry: Bool
    /// Session-only observation of the exact verified candidate files. Neither
    /// their paths nor these file identities are exported in a saved receipt.
    var candidateStamps: [String: RecoveryFileStamp]? = nil
}

/// Admission errors leave the source untouched and do not start a filesystem repair operation.
public enum RecoveryFailure: Error, Sendable, Equatable {
    case alreadyRunning, privilegedProcess, providerUnavailable, sourceUnsupported, sourceChanged
    case sameFilesystem, destinationChanged, readOnlyDestination, unsupportedDestination, insufficientSpace
    case invalidPath, io(Int32), workerRefused, outputLimit, cancelled
}

/// The local provider contract is descriptor-only, ordinary-user and image-only.
public enum RecoveryLimits {
    public static let minimumImageBytes: UInt64 = 512
    public static let maximumImageBytes: UInt64 = 1_099_511_627_776
    public static let maximumCandidateFiles = 100_000
    public static let maximumFileBytes: UInt64 = 4_294_967_295
    /// Legacy PhotoRec qualification only. Never an input to the in-process scanner.
    public static let providerPath = "/Library/Application Support/TernDrive/Providers/photorec-local1/bin/terndrive-photorec"
}

/// A descriptor-only scan uses the carver linked into the app. The historical
/// PhotoRec executable and its signing evidence are a separate qualification.
struct NativeRecoveryScan: Sendable {
    static func permitsUser(real: UInt32, effective: UInt32) -> Bool {
        real != 0 && real == effective
    }

    let jobID: UUID
    let allowedKinds: Set<ParallelFileCarver.CarvedFileKind>

    init(_ request: RecoveryRequest) throws {
        jobID = request.id
        allowedKinds = request.allowedKinds ?? Set(ParallelFileCarver.CarvedFileKind.allCases)
        guard !allowedKinds.isEmpty else { throw RecoveryFailure.workerRefused }
    }

    func run(descriptor: Int32, imageBytes: UInt64, cancellation: @escaping @Sendable () -> Bool,
             progress: @escaping @Sendable (RecoveryProgress) -> Void,
             onCandidate: @escaping @Sendable (ParallelFileCarver.CarvedCandidate) throws -> Void) async throws {
        _ = try await ParallelFileCarver.carveStream(
            fromDescriptor: descriptor, totalBytes: imageBytes, allowedKinds: allowedKinds,
            jobID: jobID, cancellation: cancellation, progress: progress, bufferResults: false,
            onCandidate: { candidate in
                guard allowedKinds.contains(candidate.kind), candidate.offsetInSource < imageBytes,
                      candidate.byteCount <= imageBytes - candidate.offsetInSource
                else { throw RecoveryFailure.workerRefused }
                try onCandidate(candidate)
            }
        )
    }

    func receiptData(_ receipt: RecoveryReceipt) throws -> Data {
        guard receipt.jobID == jobID else { throw RecoveryFailure.workerRefused }
        let object: [String: Any] = [
            "schema": 2, "engine": "ParallelFileCarver", "execution": "in-process",
            "allowedKinds": allowedKinds.map(\.rawValue).sorted(),
            "jobID": jobID.uuidString, "scanCompleted": receipt.scanCompleted,
            "candidateFiles": receipt.candidateFiles, "candidateBytes": receipt.candidateBytes,
            "cancelled": receipt.cancelled, "sourceObservationUnchanged": receipt.sourceObservationUnchanged,
            "issue": receipt.issue ?? ""
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
