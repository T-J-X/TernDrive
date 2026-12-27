import DiskDomain
import Foundation
import TransferKit

/// Ordinary-user recovery input. Only regular flat disk images are admitted; no device path is accepted.
public struct RecoveryRequest: Sendable {
    public let id: UUID
    public let sourceImage: URL
    public let destinationDirectory: URL
    public let destinationMount: MountIdentity
    /// Nil requests every supported signature. An explicit empty selection is refused.
    public let allowedKinds: Set<ParallelFileCarver.CarvedFileKind>?
    let outputCaptureID: UUID?
    /// Additional discovery binding for a captured external folder. The capture
    /// token and destinationMount still identify the coordinator's descriptor.
    let discoveryMount: TransferMountRegistration?
    let selectedSource: RecoveryImageSelection?
    public init(id: UUID = UUID(), sourceImage: URL, destinationDirectory: URL, destinationMount: MountIdentity, allowedKinds: Set<ParallelFileCarver.CarvedFileKind>? = nil) {
        self.id = id; self.sourceImage = sourceImage
        self.destinationDirectory = destinationDirectory; self.destinationMount = destinationMount
        self.allowedKinds = allowedKinds
        outputCaptureID = nil
        discoveryMount = nil
        selectedSource = nil
    }
    public init(id: UUID = UUID(), sourceImage: URL, output: RecoveryOutputFolder,
                discoveryMount: TransferMountRegistration? = nil, allowedKinds: Set<ParallelFileCarver.CarvedFileKind>? = nil) {
        self.id = id; self.sourceImage = sourceImage; destinationDirectory = output.directory
        destinationMount = output.mount; outputCaptureID = output.id
        self.discoveryMount = discoveryMount
        self.allowedKinds = allowedKinds
        selectedSource = nil
    }

    /// The app uses the source observation from the user's selection, independent of GPT availability.
    public init(id: UUID = UUID(), selectedSource: RecoveryImageSelection, output: RecoveryOutputFolder,
                discoveryMount: TransferMountRegistration? = nil, allowedKinds: Set<ParallelFileCarver.CarvedFileKind>? = nil) {
        self.id = id
        self.selectedSource = selectedSource
        sourceImage = selectedSource.image
        destinationDirectory = output.directory
        destinationMount = output.mount
        outputCaptureID = output.id
        self.discoveryMount = discoveryMount
        self.allowedKinds = allowedKinds
    }
}

/// An ordinary-file output selection retained by one coordinator, never helper disk-operation authority.
public struct RecoveryOutputFolder: Sendable {
    public let id: UUID
    public let directory: URL
    public let mount: MountIdentity
    var observation: RecoveryDirectoryIdentity? = nil

    /// Folder capture and discovery issue independent tokens. Only compare
    /// their writable mount observations here. Each caller still checks its
    /// own directory or attachment binding before using the result.
    public static func sameMountObservation(_ lhs: MountIdentity, _ rhs: MountIdentity) -> Bool {
        guard lhs.accessMode == .readWrite, rhs.accessMode == .readWrite,
              let owner = lhs.ownerUserID, rhs.ownerUserID == owner,
              !lhs.filesystemID.isEmpty, lhs.filesystemID != "0:0", !lhs.filesystemID.utf8.contains(0),
              lhs.mountPath.utf8.first == UInt8(ascii: "/"), !lhs.mountPath.utf8.contains(0) else { return false }
        return lhs.filesystemID.utf8.elementsEqual(rhs.filesystemID.utf8) &&
            lhs.mountPath.utf8.elementsEqual(rhs.mountPath.utf8)
    }

    public func revalidates(_ selected: Self) -> Bool {
        directory == selected.directory && observation != nil && observation == selected.observation &&
            Self.sameMountObservation(mount, selected.mount)
    }
}

/// The native scanner counts each disjoint input range once. Lookahead and
/// candidate rereads do not advance this count. Publication is a separate step.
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

    /// Main-actor delivery can be delayed after a newer worker observation.
    public func follows(_ previous: Self?) -> Bool {
        guard imageBytes > 0, bytesRead <= imageBytes,
              (0...RecoveryLimits.maximumCandidateFiles).contains(candidatesFound) else { return false }
        guard let previous else { return true }
        return previous.jobID == jobID && previous.imageBytes == imageBytes &&
            previous.bytesRead <= bytesRead && previous.candidatesFound <= candidatesFound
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
    /// Valid only for one uninterrupted registration. Never serialized.
    var registration: TransferMountRegistration? = nil
    /// Session-only observation of the exact verified candidate files. Neither
    /// their paths nor these file identities are exported in a saved receipt.
    var candidateStamps: [String: RecoveryFileStamp]? = nil
    public internal(set) var destinationObservationUnchanged = true
    var publicationUnconfirmed = false

    /// A catalog withdrawal can arrive between the worker reply and UI adoption.
    /// Keep historical counts, but revoke any ability to use this output.
    public func recordingDestinationChange() -> Self {
        guard destinationObservationUnchanged else { return self }
        let warning = RecoveryScanGuard.Outcome.destinationIssue
        let issue = publicationUnconfirmed ? warning + " " + RecoveryScanGuard.Outcome.publicationIssue : warning
        return Self(jobID: jobID, destinationMount: destinationMount, directory: directory,
                    candidateFiles: candidateFiles, candidateBytes: candidateBytes,
                    scanCompleted: false, cancelled: false, sourceObservationUnchanged: sourceObservationUnchanged,
                    issue: issue,
                    directoryDevice: directoryDevice, directoryInode: directoryInode,
                    requiresDiscoveryRegistry: requiresDiscoveryRegistry, registration: registration,
                    candidateStamps: nil, destinationObservationUnchanged: false,
                    publicationUnconfirmed: publicationUnconfirmed)
    }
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
             fastCancellation: (@Sendable () -> Bool)? = nil,
             progress: @escaping @Sendable (RecoveryProgress) -> Void,
             onCandidate: @escaping @Sendable (ParallelFileCarver.CarvedCandidate) throws -> Void) async throws {
        _ = try await ParallelFileCarver.carveStream(
            fromDescriptor: descriptor, totalBytes: imageBytes, allowedKinds: allowedKinds,
            jobID: jobID, cancellation: cancellation, fastCancellation: fastCancellation,
            progress: progress, bufferResults: false,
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
        guard receipt.destinationObservationUnchanged else { throw RecoveryFailure.destinationChanged }
        let object: [String: Any] = [
            "schema": 2, "engine": "ParallelFileCarver", "execution": "in-process",
            // The exclusive installation and its final checks can still fail.
            "observationPhase": "beforeReceiptPublication",
            "allowedKinds": allowedKinds.map(\.rawValue).sorted(),
            "jobID": jobID.uuidString, "scanCompleted": receipt.scanCompleted,
            "candidateFiles": receipt.candidateFiles, "candidateBytes": receipt.candidateBytes,
            "cancelled": receipt.cancelled, "sourceObservationUnchanged": receipt.sourceObservationUnchanged,
            "issue": receipt.issue ?? ""
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
