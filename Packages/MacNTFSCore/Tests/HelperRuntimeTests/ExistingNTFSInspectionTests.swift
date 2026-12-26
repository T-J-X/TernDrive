import DiskDomain
import Foundation
import HelperRuntime
import OperationContracts
import Testing

private func healthReport(_ changes: [String: Any] = [:]) throws -> Data {
    var report: [String: Any] = [
        "schemaVersion": 2, "engineVersion": "2026.9.18", "probeKind": "readonly-owned-file-v2",
        "descriptorAccess": "read-only", "status": "clean-synthetic-subset", "reason": "inspected-subset-only",
        "volumeFlags": 0, "ntfsMajor": 3, "ntfsMinor": 1, "hibernation": "absent",
        "upstreamHibernationResult": 0, "logfile": "empty", "encryption": "not-detected",
        "txfData": "absent", "writeAttempts": 0, "productionWriteEligible": false
    ]
    report.merge(changes, uniquingKeysWith: { _, new in new })
    return try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
}

@Test func readonlyNTFSInspectionNeverTurnsSyntheticCleanIntoWritableAdmission() throws {
    let result = try NTFSReadOnlyInspection.decodeOwnedFileProbe(healthReport())
    #expect(result.finding == .noKnownBlockerInTestedSubset)
    #expect(result.conservativeVolumeHealth == .unknown)
    let unknown = try NTFSReadOnlyInspection.decodeOwnedFileProbe(healthReport([
        "status": "unknown", "reason": "hibernation-unknown", "hibernation": "unknown",
        "upstreamHibernationResult": 0, "logfile": "not-checked"
    ]))
    #expect(unknown.finding == .unknown)
    #expect(unknown.conservativeVolumeHealth == .unknown)
}

@Test func readonlyNTFSInspectionPreservesUnsafeFindingsIncludingUnknownLog() throws {
    let cases: [([String: Any], NTFSReadOnlyInspection.Finding)] = [
        (["status": "refused-dirty", "volumeFlags": 1], .dirty),
        (["status": "refused-hibernated", "hibernation": "signature"], .hibernated),
        (["status": "refused-hibernated", "hibernation": "short"], .hibernated),
        (["status": "refused-encrypted", "encryption": "bitlocker-signature", "volumeFlags": NSNull(),
          "ntfsMajor": NSNull(), "ntfsMinor": NSNull()], .encrypted),
        (["status": "refused-unsupported", "ntfsMajor": 4], .unsupported),
        (["status": "refused-logfile", "logfile": "unknown"], .logfileRequiresAttention),
        (["status": "invalid-descriptor", "descriptorAccess": "rejected", "volumeFlags": NSNull(),
          "ntfsMajor": NSNull(), "ntfsMinor": NSNull()], .unknown)
    ]
    for (changes, expected) in cases {
        let result = try NTFSReadOnlyInspection.decodeOwnedFileProbe(healthReport(changes))
        #expect(result.finding == expected)
        #expect(result.conservativeVolumeHealth != .cleanSupported)
    }
}

@Test func readonlyNTFSInspectionRejectsFalseCleanWriteAttemptsAndSchemaChanges() throws {
    for changes: [String: Any] in [
        ["writeAttempts": 1], ["productionWriteEligible": true], ["descriptorAccess": "read-write"],
        ["volumeFlags": 1], ["volumeFlags": NSNull()], ["ntfsMajor": 4], ["ntfsMinor": 0],
        ["hibernation": "unknown"], ["hibernation": "short"], ["upstreamHibernationResult": -1],
        ["logfile": "dirty"], ["encryption": "not-checked"], ["schemaVersion": 1], ["schemaVersion": 3],
        ["txfData": "nonresident"], ["txfData": "unknown"], ["txfData": "not-checked"],
        ["txfData": "unexpected"], ["txfData": NSNull()],
        ["status": "refused-unsupported", "reason": "root-txf-data-nonresident"],
        ["engineVersion": "other"], ["probeKind": "physical-device"], ["unexpected": true],
        ["status": "refused-dirty"], ["status": "refused-hibernated"], ["status": "refused-encrypted"],
        ["status": "refused-logfile"]
    ] {
        let data = try healthReport(changes)
        #expect(throws: (any Error).self) { try NTFSReadOnlyInspection.decodeOwnedFileProbe(data) }
    }
    let duplicate = String(decoding: try healthReport(), as: UTF8.self)
        .replacingOccurrences(of: "\"writeAttempts\":0", with: "\"writeAttempts\":1,\"writeAttempts\":0")
    #expect(throws: EnvelopeError.duplicateField) {
        try NTFSReadOnlyInspection.decodeOwnedFileProbe(Data(duplicate.utf8))
    }
    #expect(throws: NTFSInspectionError.invalidReport) {
        try NTFSReadOnlyInspection.decodeOwnedFileProbe(Data(repeating: 32, count: 4097))
    }
}

@Test func readonlyNTFSInspectionRecognizesMountTimeRepairWithoutAuthorizingWrites() throws {
    let resident = try NTFSReadOnlyInspection.decodeOwnedFileProbe(healthReport(["txfData": "resident"]))
    #expect(resident.finding == .noKnownBlockerInTestedSubset)
    #expect(resident.conservativeVolumeHealth == .unknown)

    let nonresident = try NTFSReadOnlyInspection.decodeOwnedFileProbe(healthReport([
        "status": "refused-unsupported", "reason": "root-txf-data-nonresident", "txfData": "nonresident"
    ]))
    #expect(nonresident.finding == .unsupported)
    #expect(nonresident.conservativeVolumeHealth == .unsupportedFeatures)

    let malformed = try NTFSReadOnlyInspection.decodeOwnedFileProbe(healthReport([
        "status": "unknown", "reason": "root-txf-data-unknown", "txfData": "unknown"
    ]))
    #expect(malformed.finding == .unknown)
    #expect(malformed.conservativeVolumeHealth == .unknown)

    var previousSchema = try #require(JSONSerialization.jsonObject(with: healthReport()) as? [String: Any])
    previousSchema["schemaVersion"] = 1
    previousSchema["probeKind"] = "readonly-owned-file-v1"
    previousSchema.removeValue(forKey: "txfData")
    let previousData = try JSONSerialization.data(withJSONObject: previousSchema)
    #expect(throws: (any Error).self) { try NTFSReadOnlyInspection.decodeOwnedFileProbe(previousData) }
}

private func existingInspectionFixture(mountAccess: MountAccessMode? = nil, protected: Bool = false,
                                       current: Bool = true, length: UInt64 = 536_870_912) -> CatalogSnapshot {
    let epoch = UUID(), wholeID = UUID(), partitionID = UUID()
    let whole = DiskIdentity(helperEpoch: epoch, attachmentID: wholeID, generation: 1,
                             bsdName: "disk20", registryEntryID: 1)
    let partition = DiskIdentity(helperEpoch: epoch, attachmentID: partitionID, generation: 1,
                                 bsdName: "disk20s1", registryEntryID: 2)
    return CatalogSnapshot(revision: 1, disks: [
        DiskSnapshot(identity: whole, displayName: "Fixture", kind: .physical,
                     geometry: DiskGeometry(sizeBytes: 1_073_741_824, logicalSectorSize: 512, physicalSectorSize: 512),
                     isInternal: false, isWritable: true, partitionScheme: .gpt,
                     protectionReasons: protected ? [.startup] : [], topologyComplete: true),
        DiskSnapshot(identity: partition, displayName: "NTFS", kind: .partition, parentIDs: [wholeID],
                     geometry: DiskGeometry(sizeBytes: length, logicalSectorSize: 512, physicalSectorSize: 512),
                     partitionExtent: PartitionExtent(startBytes: 1_048_576, lengthBytes: length, typeIdentifier: "Microsoft Basic Data"),
                     volume: VolumeSnapshot(filesystem: .ntfs, mount: mountAccess.map {
                         MountIdentity(mountID: UUID(), generation: 1, disk: partition, filesystemID: "1:2",
                                       mountPath: "/Volumes/Fixture", accessMode: $0)
                     }), topologyComplete: true)
    ], protectionComplete: true, observationsCurrent: current)
}

@Test func existingNTFSInspectionScopeRequiresCurrentSimpleUnprotectedPartition() throws {
    for access: MountAccessMode? in [nil, .readOnly] {
        let catalog = existingInspectionFixture(mountAccess: access)
        let scope = try ExistingNTFSInspectionTarget.admit(catalog.disks[1].identity, in: catalog)
        #expect(scope.whole == catalog.disks[0].identity)
        #expect(scope.partition == catalog.disks[1].identity)
        #expect(scope.currentReadOnlyMount?.accessMode == access)
    }
    for catalog in [existingInspectionFixture(mountAccess: .readWrite), existingInspectionFixture(protected: true),
                    existingInspectionFixture(current: false), existingInspectionFixture(length: UInt64.max)] {
        #expect(throws: (any Error).self) {
            try ExistingNTFSInspectionTarget.admit(catalog.disks[1].identity, in: catalog)
        }
    }
    let original = existingInspectionFixture(), replacement = existingInspectionFixture()
    #expect(throws: HelperFailure.targetChanged) {
        try ExistingNTFSInspectionTarget.admit(original.disks[1].identity, in: replacement)
    }
}
