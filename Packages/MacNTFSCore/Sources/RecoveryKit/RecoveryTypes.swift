import DiskDomain
import Foundation

/// Ordinary-user recovery input. Only regular flat disk images are admitted; no device path is accepted.
public struct RecoveryRequest: Sendable {
    public let id: UUID
    public let sourceImage: URL
    public let destinationDirectory: URL
    public let destinationMount: MountIdentity
    public let allowedKinds: Set<ParallelFileCarver.CarvedFileKind>?
    let outputCaptureID: UUID?
    public init(id: UUID = UUID(), sourceImage: URL, destinationDirectory: URL, destinationMount: MountIdentity, allowedKinds: Set<ParallelFileCarver.CarvedFileKind>? = nil) {
        self.id = id; self.sourceImage = sourceImage
        self.destinationDirectory = destinationDirectory; self.destinationMount = destinationMount
        self.allowedKinds = allowedKinds
        outputCaptureID = nil
    }
    public init(id: UUID = UUID(), sourceImage: URL, output: RecoveryOutputFolder, allowedKinds: Set<ParallelFileCarver.CarvedFileKind>? = nil) {
        self.id = id; self.sourceImage = sourceImage; destinationDirectory = output.directory
        destinationMount = output.mount; outputCaptureID = output.id
        self.allowedKinds = allowedKinds
    }
}

/// An ordinary-file output selection retained by one coordinator, never helper disk-operation authority.
public struct RecoveryOutputFolder: Sendable {
    public let id: UUID
    public let directory: URL
    public let mount: MountIdentity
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
    public static let providerPath = "/Library/Application Support/TernDrive/Providers/photorec-local1/bin/terndrive-photorec"
}
