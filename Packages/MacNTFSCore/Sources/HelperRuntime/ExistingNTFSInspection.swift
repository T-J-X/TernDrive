import DiskDomain
import FilesystemProviders
import Foundation
import OperationContracts

/// A read-only inspection scope, not authorization to unmount or launch a provider.
/// Live integration must pin both identities, normally unmount the exact observed filesystem ID,
/// and inspect an O_RDONLY capability while retaining ownership through subsequent admission.
public struct ExistingNTFSInspectionTarget: Sendable, Equatable {
    public let whole: DiskIdentity
    public let partition: DiskIdentity
    public let wholeGeometry: DiskGeometry
    public let partitionGeometry: DiskGeometry
    public let extent: PartitionExtent
    public let currentReadOnlyMount: MountIdentity?

    public static func admit(_ target: DiskIdentity, in catalog: CatalogSnapshot) throws -> Self {
        guard catalog.observationsCurrent, catalog.protectionComplete,
              EligibilityPolicy.evaluateMount(target: target, access: .readOnly, in: catalog).isEligible,
              let partition = catalog.disk(id: target.attachmentID), partition.identity == target,
              partition.kind == .partition, partition.parentIDs.count == 1,
              let whole = catalog.disk(id: partition.parentIDs[0]), whole.kind == .physical,
              whole.partitionScheme == .gpt || whole.partitionScheme == .mbr,
              let wholeGeometry = whole.geometry, let partitionGeometry = partition.geometry,
              wholeGeometry.logicalSectorSize == 512, partitionGeometry.logicalSectorSize == 512,
              wholeGeometry.physicalSectorSize == 512 || wholeGeometry.physicalSectorSize == 4096,
              partitionGeometry.physicalSectorSize == wholeGeometry.physicalSectorSize,
              let extent = partition.partitionExtent, extent.startBytes > 0,
              extent.startBytes.isMultiple(of: 512), extent.lengthBytes == partitionGeometry.sizeBytes,
              extent.lengthBytes.isMultiple(of: 512), wholeGeometry.sizeBytes.isMultiple(of: 512),
              extent.lengthBytes >= 64 * 1024 * 1024,
              extent.startBytes <= wholeGeometry.sizeBytes,
              extent.lengthBytes <= wholeGeometry.sizeBytes - extent.startBytes,
              let volume = partition.volume, volume.filesystem == .ntfs,
              volume.encryption != .encrypted else { throw HelperFailure.targetChanged }
        if let mount = volume.mount {
            guard mount.disk == target, mount.accessMode == .readOnly, mount.generation > 0,
                  !mount.filesystemID.isEmpty, mount.mountPath.hasPrefix("/"), mount.mountPath != "/" else {
                throw HelperFailure.operationBusy
            }
        }
        return Self(whole: whole.identity, partition: target, wholeGeometry: wholeGeometry,
                    partitionGeometry: partitionGeometry, extent: extent, currentReadOnlyMount: volume.mount)
    }
}

/// Findings from the ordinary-user owned-file experiment. A clean subset is never production write authority.
public struct NTFSReadOnlyInspection: Sendable, Equatable {
    public enum Finding: String, Sendable {
        case noKnownBlockerInTestedSubset, dirty, hibernated, encrypted, unsupported, logfileRequiresAttention, unknown
    }
    public let finding: Finding
    public let reason: String
    public let volumeFlags: UInt16?

    /// Positive health is intentionally withheld until live-device and exact-stack qualification exists.
    public var conservativeVolumeHealth: NTFSVolumeHealth {
        switch finding {
        case .dirty, .logfileRequiresAttention: .dirty
        case .hibernated: .hibernated
        case .encrypted: .encrypted
        case .unsupported: .unsupportedFeatures
        case .noKnownBlockerInTestedSubset, .unknown: .unknown
        }
    }

    /// Decodes the fixed read-only probe schema. Unknown fields, duplicate keys and inconsistent claims fail closed.
    public static func decodeOwnedFileProbe(_ data: Data) throws -> Self {
        guard data.count <= 4096 else { throw NTFSInspectionError.invalidReport }
        let report = try StrictEnvelope.decode(Report.self, from: data)
        guard report.schemaVersion == 2, report.engineVersion == "2026.9.18",
              report.probeKind == "readonly-owned-file-v2", !report.productionWriteEligible,
              report.writeAttempts == 0, report.reason.utf8.count <= 96,
              !report.reason.isEmpty,
              report.reason.utf8.allSatisfy({ (97...122).contains($0) || $0 == 45 || (48...57).contains($0) }),
              [-2, -1, 0].contains(report.upstreamHibernationResult) else { throw NTFSInspectionError.invalidReport }
        guard report.descriptorAccess == "read-only" ||
                (report.descriptorAccess == "rejected" && report.status == .invalidDescriptor) else {
            throw NTFSInspectionError.invalidReport
        }
        let finding: Finding
        switch report.status {
        case .cleanSubset:
            guard report.volumeFlags == 0, report.ntfsMajor == 3, report.ntfsMinor == 1,
                  [.absent, .zeroHeader].contains(report.hibernation),
                  report.upstreamHibernationResult == 0, [.empty, .clean].contains(report.logfile),
                  report.encryption == .notDetected,
                  [.absent, .resident].contains(report.txfData) else { throw NTFSInspectionError.invalidReport }
            finding = .noKnownBlockerInTestedSubset
        case .dirty:
            guard let flags = report.volumeFlags, flags & 1 != 0 else { throw NTFSInspectionError.invalidReport }
            finding = .dirty
        case .hibernated:
            guard [.signature, .short].contains(report.hibernation) else { throw NTFSInspectionError.invalidReport }
            finding = .hibernated
        case .encrypted:
            guard report.encryption == .bitlockerSignature else { throw NTFSInspectionError.invalidReport }
            finding = .encrypted
        case .unsupported:
            if report.reason == "root-txf-data-nonresident" {
                guard report.txfData == .nonresident else { throw NTFSInspectionError.invalidReport }
            }
            finding = .unsupported
        case .logfile:
            guard ![.empty, .clean, .notChecked].contains(report.logfile) else { throw NTFSInspectionError.invalidReport }
            finding = .logfileRequiresAttention
        case .unknown, .invalidDescriptor: finding = .unknown
        }
        return Self(finding: finding, reason: report.reason, volumeFlags: report.volumeFlags)
    }
}

public enum NTFSInspectionError: Error, Sendable { case invalidReport }

private struct Report: Codable {
    enum Status: String, Codable {
        case cleanSubset = "clean-synthetic-subset", dirty = "refused-dirty", hibernated = "refused-hibernated"
        case encrypted = "refused-encrypted", unsupported = "refused-unsupported", logfile = "refused-logfile"
        case unknown, invalidDescriptor = "invalid-descriptor"
    }
    enum Hibernation: String, Codable {
        case absent, zeroHeader = "zero-header", signature, short, unknown, error, notChecked = "not-checked"
    }
    enum Logfile: String, Codable {
        case empty, clean, dirty, cachedMetadata = "cached-metadata", unknown, notChecked = "not-checked"
    }
    enum Encryption: String, Codable {
        case notChecked = "not-checked", bitlockerSignature = "bitlocker-signature", notDetected = "not-detected"
    }
    enum TXFData: String, Codable {
        case notChecked = "not-checked", absent, resident, nonresident, unknown
    }
    let schemaVersion: Int
    let engineVersion: String
    let probeKind: String
    let descriptorAccess: String
    let status: Status
    let reason: String
    let volumeFlags: UInt16?
    let ntfsMajor: UInt8?
    let ntfsMinor: UInt8?
    let hibernation: Hibernation
    let upstreamHibernationResult: Int
    let logfile: Logfile
    let encryption: Encryption
    let txfData: TXFData
    let writeAttempts: UInt32
    let productionWriteEligible: Bool

    enum CodingKeys: String, CodingKey {
        case schemaVersion, engineVersion, probeKind, descriptorAccess, status, reason, volumeFlags
        case ntfsMajor, ntfsMinor, hibernation, upstreamHibernationResult, logfile, encryption, txfData
        case writeAttempts, productionWriteEligible
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(engineVersion, forKey: .engineVersion)
        try values.encode(probeKind, forKey: .probeKind)
        try values.encode(descriptorAccess, forKey: .descriptorAccess)
        try values.encode(status, forKey: .status)
        try values.encode(reason, forKey: .reason)
        try values.encode(volumeFlags, forKey: .volumeFlags)
        try values.encode(ntfsMajor, forKey: .ntfsMajor)
        try values.encode(ntfsMinor, forKey: .ntfsMinor)
        try values.encode(hibernation, forKey: .hibernation)
        try values.encode(upstreamHibernationResult, forKey: .upstreamHibernationResult)
        try values.encode(logfile, forKey: .logfile)
        try values.encode(encryption, forKey: .encryption)
        try values.encode(txfData, forKey: .txfData)
        try values.encode(writeAttempts, forKey: .writeAttempts)
        try values.encode(productionWriteEligible, forKey: .productionWriteEligible)
    }
}
