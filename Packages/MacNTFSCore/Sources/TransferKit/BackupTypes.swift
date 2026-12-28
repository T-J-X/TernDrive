import DiskDomain
import Foundation

/// A remembered, manually started backup. Saving a job does not schedule disk activity.
public struct BackupJob: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public let sources: [URL]
    public init(id: UUID = UUID(), name: String, sources: [URL]) {
        self.id = id
        self.name = name
        self.sources = sources
    }
}

#if !os(Linux)
/// A fresh destination capability is required for every manual run, including resume.
public struct BackupPlan: Sendable {
    public let runID: UUID
    public let job: BackupJob
    public let destination: TransferDestination
    public let volumeIdentity: BackupVolumeIdentity?
    public let allowReconnection: Bool
    public init(runID: UUID = UUID(), job: BackupJob, destination: TransferDestination,
                volumeIdentity: BackupVolumeIdentity? = nil, allowReconnection: Bool = false) {
        self.runID = runID
        self.job = job
        self.destination = destination
        self.volumeIdentity = volumeIdentity
        self.allowReconnection = allowReconnection
    }
}
#endif

/// Remembered matching facts derived from a unique current catalog policy selector.
/// These facts authorize neither a mount nor file access; every run also needs a fresh destination capability.
public struct BackupVolumeIdentity: Codable, Equatable, Sendable {
    public let filesystem: FilesystemKind
    public let volumeUUID: String?
    public let partitionUUID: String?
    public let physicalSerial: String?
    public let physicalGeometry: DiskGeometry
    public let partitionExtent: PartitionExtent

    public init(filesystem: FilesystemKind, volumeUUID: String?, partitionUUID: String?,
                physicalSerial: String?, physicalGeometry: DiskGeometry, partitionExtent: PartitionExtent) {
        self.filesystem = filesystem
        self.volumeUUID = volumeUUID
        self.partitionUUID = partitionUUID
        self.physicalSerial = physicalSerial
        self.physicalGeometry = physicalGeometry
        self.partitionExtent = partitionExtent
    }

    /// Use the helper catalog for helper-owned mounts and current discovery for native mounts.
    /// Cross-namespace identity translation and ambiguous cloned UUIDs are deliberately refused.
    public static func capture(for mount: MountIdentity, in catalog: CatalogSnapshot) -> BackupVolumeIdentity? {
        guard catalog.observationsCurrent, catalog.protectionComplete, catalog.disks.count <= 4_096,
              Set(catalog.disks.map(\.id)).count == catalog.disks.count,
              catalog.disks.allSatisfy({ $0.identity.helperEpoch == mount.disk.helperEpoch }),
              let disk = catalog.disk(id: mount.disk.attachmentID), disk.identity == mount.disk,
              mount.hasValidObservationSyntax(allowingRoot: true), mount.ownerUserID != nil,
              let observedMount = disk.volume?.mount, observedMount.disk == mount.disk,
              observedMount.hasValidObservationSyntax(allowingRoot: true),
              observedMount.filesystemID == mount.filesystemID,
              observedMount.mountPath.utf8.elementsEqual(mount.mountPath.utf8),
              observedMount.ownerUserID == mount.ownerUserID, observedMount.accessMode == mount.accessMode,
              mount.accessMode == .readWrite,
              // Helper and catalog may independently mint IDs for the same
              // observation. Neither ID may also identify a different row.
              catalog.disks.count(where: {
                  guard let other = $0.volume?.mount else { return false }
                  return other.mountID == mount.mountID || other.mountID == observedMount.mountID ||
                      other.mountPath == mount.mountPath || other.filesystemID == mount.filesystemID
              }) == 1,
              disk.kind == .partition, disk.topologyComplete, disk.parentIDs.count == 1,
              let physical = catalog.disk(id: disk.parentIDs[0]), physical.kind == .physical,
              physical.parentIDs.isEmpty, physical.topologyComplete,
              let geometry = physical.geometry, let extent = disk.partitionExtent, let volume = disk.volume,
              volume.filesystem != .unknown else { return nil }
        func normalized(_ value: String?) -> String? {
            guard let value, !value.isEmpty, value.utf8.count <= 128,
                  value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                      (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
            return value.uppercased()
        }
        let volumeID = normalized(volume.uuid), partitionID = normalized(disk.partitionUUID)
        guard volume.uuid == nil || volumeID != nil, disk.partitionUUID == nil || partitionID != nil else { return nil }
        let value = BackupVolumeIdentity(filesystem: volume.filesystem, volumeUUID: volumeID, partitionUUID: partitionID,
            physicalSerial: physical.serialNumber, physicalGeometry: geometry, partitionExtent: extent)
        guard value.hasDurableIdentity else { return nil }
        let matches = catalog.disks.filter {
            (volumeID != nil && normalized($0.volume?.uuid) == volumeID) ||
                (partitionID != nil && normalized($0.partitionUUID) == partitionID)
        }
        return matches.count == 1 && matches.first?.identity == mount.disk ? value : nil
    }

    var hasDurableIdentity: Bool {
        func valid(_ value: String?) -> Bool {
            guard let value else { return true }
            return !value.isEmpty && value.utf8.count <= 256 && !value.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        }
        return (volumeUUID != nil || partitionUUID != nil) && valid(volumeUUID) && valid(partitionUUID)
            && valid(physicalSerial) && physicalGeometry.sizeBytes > 0 && partitionExtent.lengthBytes > 0
            && partitionExtent.startBytes <= physicalGeometry.sizeBytes
            && partitionExtent.lengthBytes <= physicalGeometry.sizeBytes - partitionExtent.startBytes
    }
}

/// Measured progress; hashing both copies is required before an unchanged file is skipped.
public struct BackupProgress: Sendable {
    public let runID: UUID
    public let phase: String
    public let path: String
    public let copiedFiles: Int
    public let verifiedUnchangedFiles: Int
    public let bytesCopied: UInt64
}

/// A bounded per-item problem list; the durable manifest contains successful verified versions.
public struct BackupIssue: Codable, Identifiable, Sendable {
    public let id: UUID
    public let path: String
    public let message: String
    init(path: String, message: String) { id = UUID(); self.path = path; self.message = message }
}

/// A partial backup remains useful. Old versions and source files are never deleted.
public struct BackupReceipt: Sendable {
    public let runID: UUID
    public let jobID: UUID
    public let copiedFiles: Int
    public let verifiedUnchangedFiles: Int
    public let bytesCopied: UInt64
    public let examinedFiles: Int
    public let excludedPrivateDirectories: Int
    public private(set) var issues: [BackupIssue]
    public private(set) var issueCount: Int
    public let warnings: [String]
    public let warningCount: Int
    public let cancelled: Bool
    public let manifestURL: URL
    public let backupDirectory: URL
    let directoryIdentity: FileIdentity
    // Live Finder authority belongs only to this process, never to a saved manifest or job.
    public private(set) var registration: TransferMountRegistration? = nil
    // Capture the worker's issue count once. A late withdrawal is a separate
    // observation even when cancellation or an earlier issue already stopped the job.
    private(set) var issueCountBeforeWithdrawal: Int? = nil
    public var destinationChanged: Bool { issueCountBeforeWithdrawal != nil }
    public var workerIssueCount: Int { issueCountBeforeWithdrawal ?? issueCount }
    public var complete: Bool { !destinationChanged && !cancelled && issueCount == 0 }

    /// Preserve verified counts, existing issues and actual cancellation evidence.
    /// A registration loss never authorizes Finder or a new success claim.
    public mutating func invalidateDestination() {
        registration = nil
        guard !destinationChanged else { return }
        issueCountBeforeWithdrawal = issueCount
        guard !cancelled && issueCount == 0 else { return }
        issueCount = 1
        if issues.count < 200 {
            issues.append(BackupIssue(path: "Backup", message: "The destination changed or disconnected."))
        }
    }

    mutating func checkCompletion(in registry: TransferMountRegistry, expected: TransferMountRegistration) {
        // Losing the journal also clears Finder authority. Only the original
        // registration can tell us whether the attachment actually changed.
        if !expected.isCurrent(in: registry) || (registration != nil && registration != expected) {
            invalidateDestination()
        } else if registration == nil && complete {
            issueCount = 1
            issues.append(BackupIssue(path: "Backup", message: "The backup result could not be verified."))
        }
    }
}

/// Backup admission failures preserve existing destination data.
public enum BackupFailure: Error, Sendable, Equatable {
    case overlappingSources, changedSourceRoot, changedBackupRoot, invalidManifest
    case tooManyItems, manifestTooLarge, invalidJob, unsupportedSource
    case reconnectionRequired, reconnectIdentityUnavailable, reconnectIdentityMismatch, invalidBackupMarker
}
