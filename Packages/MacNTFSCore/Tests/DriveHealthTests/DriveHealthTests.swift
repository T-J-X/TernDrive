import DiskDomain
import DriveHealth
import Foundation
import Testing

private let target = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1,
                                  bsdName: "disk91", registryEntryID: 9_001)
private func decode(_ fields: String, exit: Int32 = 0) throws -> DriveHealthReport {
    let json = """
    {"json_format_version":[1,0],"smartctl":{"version":[7,5],"exit_status":\(exit)},\(fields)}
    """
    return try SmartHealthDecoder.decode(Data(json.utf8), processExitCode: exit, target: target)
}

@Suite struct DriveHealthTests {
    @Test func ataMetricsAreActualValuesAndVendorAttributesStayExplicit() throws {
        let report = try decode("""
        "device":{"protocol":"ATA"},"smart_status":{"passed":true},"temperature":{"current":36},
        "power_on_time":{"hours":12007},"power_cycle_count":42,
        "ata_smart_attributes":{"table":[{"id":5,"name":"Reallocated_Sector_Ct","value":100,"worst":100,
        "thresh":10,"when_failed":"","raw":{"value":3,"string":"3"}}]}
        """)
        #expect(report.target == target && report.outcome == .reported && report.assessment == .passed)
        #expect(report.temperatureCelsius == 36 && report.powerOnHours == 12007 && report.powerCycleCount == 42)
        #expect(report.attributes.first?.rawValue == 3 && report.warnings.contains(.vendorSpecificAttributes))
        #expect(report.percentageUsed == nil)
    }

    @Test func nvmeWearAboveOneHundredRemainsVisible() throws {
        let report = try decode("""
        "device":{"protocol":"NVMe"},"smart_status":{"passed":false},
        "nvme_smart_health_information_log":{"critical_warning":4,"percentage_used":143,"available_spare":98}
        """, exit: 8)
        #expect(report.assessment == .failing && report.percentageUsed == 143 && report.criticalWarningBits == 4)
        #expect(report.warnings.contains(.enduranceExceeded) && report.warnings.contains(.criticalWarning))
    }

    @Test func unsupportedBridgeIsNotAHealthyDisk() throws {
        let report = try decode("\"device\":{\"protocol\":\"ATA\"},\"smart_support\":{\"available\":false}", exit: 2)
        #expect(report.outcome == .unsupported && report.assessment == .unknown)
        #expect(report.temperatureCelsius == nil && report.warnings.contains(.bridgeUnsupported))
    }

    @Test func partialReadNeverReportsPassed() throws {
        let report = try decode("\"smart_status\":{\"passed\":true},\"temperature\":{\"current\":40}", exit: 4)
        #expect(report.assessment == .unknown && report.warnings.contains(.partialData))
        let failed = try decode("\"smart_status\":{\"passed\":true}", exit: 16)
        #expect(failed.assessment == .failing)
    }

    @Test func missingMetricsAndDisabledSMARTNeverBecomeZeroOrPassed() throws {
        let report = try decode("\"smart_support\":{\"available\":true,\"enabled\":false}")
        #expect(report.outcome == .unavailable && report.assessment == .unknown)
        #expect(report.powerOnHours == nil && report.warnings.contains(.smartDisabled))
        let conflicting = try decode("\"smart_support\":{\"enabled\":false},\"smart_status\":{\"passed\":true}")
        #expect(conflicting.assessment == .unknown)
        let unavailable = try decode("\"device\":{\"protocol\":\"ATA\"}", exit: 2)
        #expect(unavailable.outcome == .unavailable && !unavailable.warnings.contains(.bridgeUnsupported))
    }

    @Test func malformedAndOversizedProviderOutputRefuses() throws {
        #expect(throws: DriveHealthError.outputTooLarge) {
            try SmartHealthDecoder.decode(Data(repeating: 32, count: SmartHealthDecoder.maximumOutputBytes + 1),
                                          processExitCode: 0, target: target)
        }
        #expect(throws: DriveHealthError.invalidOutput) { try decode("\"temperature\":{\"current\":\"warm\"}") }
        #expect(throws: DriveHealthError.invalidReport) { try decode("\"temperature\":{\"current\":9999}") }
        #expect(throws: DriveHealthError.invalidReport) {
            try decode("\"nvme_smart_health_information_log\":{\"available_spare\":101}")
        }
        let mismatch = Data("{\"json_format_version\":[1,0],\"smartctl\":{\"version\":[7,5],\"exit_status\":0}}".utf8)
        #expect(throws: DriveHealthError.invalidOutput) {
            try SmartHealthDecoder.decode(mismatch, processExitCode: 8, target: target)
        }
        #expect(throws: DriveHealthError.backendRefused) {
            try SmartHealthDecoder.decode(mismatch, processExitCode: 77, target: target)
        }
    }

    @Test func duplicateAttributesAndUnboundedNamesRefuse() throws {
        let row = "{\"id\":5,\"name\":\"Reallocated\"}"
        #expect(throws: DriveHealthError.invalidOutput) {
            try decode("\"ata_smart_attributes\":{\"table\":[\(row),\(row)]}")
        }
        #expect(throws: DriveHealthError.invalidReport) {
            try decode("\"ata_smart_attributes\":{\"table\":[{\"id\":5,\"name\":\"\(String(repeating: "x", count: 97))\"}]}")
        }
    }

    @Test func serializedReportOmitsRawProviderSerialAndValidatesOnDecode() throws {
        let report = try decode("\"serial_number\":\"PRIVATE-SERIAL\",\"smart_status\":{\"passed\":true}")
        let encoded = try JSONEncoder().encode(report)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("PRIVATE-SERIAL"))
        #expect(try JSONDecoder().decode(DriveHealthReport.self, from: encoded) == report)
    }

    @Test func exactExternalWholeAdmissionRejectsStaleInternalAndProtectedDescendants() throws {
        func disk(identity: DiskIdentity = target, internalMedia: Bool? = false,
                  kind: DiskKind = .physical, protection: Set<ProtectionReason> = []) -> DiskSnapshot {
            .init(identity: identity, displayName: "Fixture", kind: kind,
                  geometry: .init(sizeBytes: 1_048_576, logicalSectorSize: 512, physicalSectorSize: 4096),
                  isInternal: internalMedia, protectionReasons: protection, topologyComplete: true)
        }
        func catalog(_ disks: [DiskSnapshot], current: Bool = true) -> CatalogSnapshot {
            .init(revision: 1, disks: disks, protectionComplete: true, observationsCurrent: current)
        }
        let original = try DriveHealthPolicy.admit(target, in: catalog([disk()]))
        let unversioned = DiskIdentity(helperEpoch: target.helperEpoch, attachmentID: target.attachmentID,
                                       generation: 0, bsdName: target.bsdName, registryEntryID: 9001)
        #expect(throws: DriveHealthError.targetIneligible) {
            try DriveHealthPolicy.admit(unversioned, in: catalog([disk(identity: unversioned)]))
        }
        for duplicate in [target,
                          DiskIdentity(helperEpoch: target.helperEpoch, attachmentID: UUID(), generation: 1,
                                       bsdName: target.bsdName, registryEntryID: 9002),
                          DiskIdentity(helperEpoch: target.helperEpoch, attachmentID: UUID(), generation: 1,
                                       bsdName: "disk92", registryEntryID: target.registryEntryID),
                          DiskIdentity(helperEpoch: target.helperEpoch, attachmentID: target.attachmentID,
                                       generation: 2, bsdName: "disk92", registryEntryID: 9002)] {
            #expect(throws: DriveHealthError.targetIneligible) {
                try DriveHealthPolicy.admit(target, in: catalog([disk(), disk(identity: duplicate)]))
            }
        }
        let malformed = DiskIdentity(helperEpoch: target.helperEpoch, attachmentID: target.attachmentID,
                                     generation: 1, bsdName: "disk91\n", registryEntryID: 9001)
        #expect(throws: DriveHealthError.targetIneligible) {
            try DriveHealthPolicy.admit(malformed, in: catalog([disk(identity: malformed)]))
        }
        for denied in [disk(internalMedia: true), disk(internalMedia: nil), disk(kind: .virtual),
                       disk(protection: [.startup])] {
            #expect(throws: DriveHealthError.targetIneligible) { try DriveHealthPolicy.admit(target, in: catalog([denied])) }
        }
        #expect(throws: DriveHealthError.targetIneligible) { try DriveHealthPolicy.admit(target, in: catalog([disk()], current: false)) }
        let childID = DiskIdentity(helperEpoch: target.helperEpoch, attachmentID: UUID(), generation: 1, bsdName: "disk91s1")
        let child = DiskSnapshot(identity: childID, displayName: "Child", kind: .partition,
                                 parentIDs: [target.attachmentID], topologyComplete: true)
        let grandchild = DiskSnapshot(identity: .init(helperEpoch: target.helperEpoch, attachmentID: UUID(), generation: 1,
                                                      bsdName: "disk92"), displayName: "Backup", kind: .apfsContainer,
                                       parentIDs: [childID.attachmentID], protectionReasons: [.activeBackup], topologyComplete: true)
        #expect(throws: DriveHealthError.targetIneligible) {
            try DriveHealthPolicy.admit(target, in: catalog([disk(), child, grandchild]))
        }
        let replacement = DiskIdentity(helperEpoch: target.helperEpoch, attachmentID: UUID(), generation: 2,
                                       bsdName: target.bsdName, registryEntryID: 9002)
        #expect(throws: DriveHealthError.targetIneligible) { try DriveHealthPolicy.revalidate(original, in: catalog([disk(identity: replacement)])) }
    }
}
