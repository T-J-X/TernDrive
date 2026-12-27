import DiskDomain
import DriveHealth
import Foundation
import Testing

/// In-memory controller reports only. No provider, device or sampling call.
@Suite struct SmartEvidenceChecks {
    private let target = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1,
                                      bsdName: "disk71", registryEntryID: 701)

    private func decode(_ fields: String, exit: Int32 = 0, messages: String = "[]") throws -> DriveHealthReport {
        let json = """
        {"json_format_version":[1,0],"smartctl":{"version":[7,5],"exit_status":\(exit),"messages":\(messages)},\(fields)}
        """
        return try SmartHealthDecoder.decode(Data(json.utf8), processExitCode: exit, target: target)
    }

    @Test func unsupportedInterfaceCannotSupplyAPass() throws {
        let flagged = try decode(#""smart_support":{"available":false},"smart_status":{"passed":true}"#)
        let message = try decode(#""smart_status":{"passed":true}"#,
                                 messages: #"[{"string":"Native SMART interface unsupported"}]"#)
        for report in [flagged, message] {
            #expect(report.outcome == .reported && report.assessment == .unknown)
            #expect(report.warnings.contains(.bridgeUnsupported))
            #expect(!report.permitsBenchmarkReview)
        }
        let absent = try decode(#""smart_support":{"available":false}"#)
        #expect(absent.outcome == .unsupported && absent.assessment == .unknown)
        let metrics = try decode(#""power_cycle_count":12,"endurance_used":{"current_percent":53}"#)
        #expect(metrics.powerCycleCount == 12 && metrics.percentageUsed == 53)
        #expect(metrics.outcome == .reported && metrics.assessment == .unknown && !metrics.permitsBenchmarkReview)
    }

    @Test func unexpectedErrorOrSelfTestHistoryCannotAuthorizeBenchmarkReview() throws {
        for bits: Int32 in [64, 128, 192] {
            let readings = #""smart_status":{"passed":true},"temperature":{"current":39}"#
            let report = try decode(readings, exit: bits)
            #expect(report.assessment == .unknown && report.temperatureCelsius == 39)
            #expect(report.warnings.contains(.partialData) && !report.permitsBenchmarkReview)
            for failure: Int32 in [8, 16] {
                let failed = try decode(readings, exit: bits | failure)
                #expect(failed.assessment == .failing && !failed.permitsBenchmarkReview)
                #expect(failed.warnings.contains(.partialData))
            }
        }
    }

    @Test func unknownAttributeStatusNeverAuthorizesReview() throws {
        for marker in ["", #","when_failed":"unexpected""#] {
            let report = try decode("""
            "smart_status":{"passed":true},"ata_smart_attributes":{"table":[{"id":9,"name":"Fixture"\(marker)}]}
            """)
            #expect(report.attributes.first?.failure == .unknown)
            #expect(report.assessment == .unknown && report.warnings.contains(.partialData))
            #expect(!report.permitsBenchmarkReview)
        }
        let wire = try DriveHealthReport(target: target, providerVersion: "fixture", outcome: .reported,
            assessment: .passed, attributes: [.init(identifier: 9, name: "Fixture", failure: .unknown)])
        #expect(!wire.permitsBenchmarkReview)
        #expect(wire.displayWarnings == [.vendorSpecificAttributes, .partialData])
    }

    @Test func nvmeSummaryAndControllerCannotCancelEachOthersWarnings() throws {
        for (summary, controller) in [(0, 4), (2, 0), (8, 16)] {
            let report = try decode("""
            "smart_status":{"passed":true,"nvme":{"value":\(summary)}},
            "nvme_smart_health_information_log":{"critical_warning":\(controller)}
            """)
            #expect(report.assessment == .failing && !report.permitsBenchmarkReview)
            #expect(report.criticalWarningBits == nil)
            #expect(Set(report.warnings) == [.partialData, .criticalWarning])
        }
        let summary = try decode(#""smart_status":{"passed":true,"nvme":{"value":4}}"#)
        #expect(summary.assessment == .failing && summary.criticalWarningBits == 4)
        let same = try decode("""
        "smart_status":{"passed":true,"nvme":{"value":0}},
        "nvme_smart_health_information_log":{"critical_warning":0}
        """)
        #expect(same.criticalWarningBits == 0 && same.permitsBenchmarkReview)
    }

    @Test func onlyReportedSpareThresholdCanContradictAPass() throws {
        for spare in [2, 10, 40] {
            let report = try decode("""
            "smart_status":{"passed":true},
            "nvme_smart_health_information_log":{"available_spare":\(spare),"available_spare_threshold":10}
            """)
            #expect(report.permitsBenchmarkReview == (spare >= 10))
            #expect(report.warnings.contains(.partialData) == (spare < 10))
        }
        let missing = try decode("""
        "smart_status":{"passed":true},"nvme_smart_health_information_log":{"available_spare":2}
        """)
        #expect(missing.permitsBenchmarkReview)
        #expect(throws: DriveHealthError.invalidReport) {
            try decode("""
            "smart_status":{"passed":true},"nvme_smart_health_information_log":{"available_spare_threshold":101}
            """)
        }
    }

    @Test func conflictingWearPreservesEitherEnduranceWarning() throws {
        for (summary, controller) in [(4, 143), (100, 4), (5, 4)] {
            let report = try decode("""
            "smart_status":{"passed":true},"endurance_used":{"current_percent":\(summary)},
            "nvme_smart_health_information_log":{"percentage_used":\(controller),"available_spare":93}
            """)
            #expect(report.assessment == .unknown && !report.permitsBenchmarkReview)
            #expect(report.percentageUsed == nil && report.availableSparePercent == 93)
            #expect(report.warnings.contains(.partialData))
            #expect(report.warnings.contains(.enduranceExceeded) == (max(summary, controller) >= 100))
        }
    }

    @Test func conflictingSpareCannotHideAnInvalidControllerValue() throws {
        let report = try decode("""
        "smart_status":{"passed":true},"spare_available":{"current_percent":97},
        "nvme_smart_health_information_log":{"available_spare":8,"percentage_used":41}
        """)
        #expect(report.availableSparePercent == nil && report.percentageUsed == 41)
        #expect(report.assessment == .unknown && !report.permitsBenchmarkReview)
        #expect(report.warnings == [.partialData])
        for (summary, controller) in [(99, 101), (101, 99)] {
            #expect(throws: DriveHealthError.invalidReport) {
                try decode("""
                "smart_status":{"passed":true},"spare_available":{"current_percent":\(summary)},
                "nvme_smart_health_information_log":{"available_spare":\(controller)}
                """)
            }
        }
    }

    @Test func explicitFailureSurvivesUnsupportedOrConflictingReadings() throws {
        let status = try decode(#""smart_support":{"available":false},"smart_status":{"passed":false}"#)
        let bit = try decode(#""smart_support":{"available":false}"#, exit: 16)
        let controller = try decode("""
        "smart_status":{"passed":true},"endurance_used":{"current_percent":4},"spare_available":{"current_percent":96},
        "nvme_smart_health_information_log":{"percentage_used":143,"available_spare":6,"critical_warning":2}
        """, exit: 4)
        #expect(Set(controller.warnings) == [.partialData, .enduranceExceeded, .criticalWarning])
        #expect(controller.criticalWarningBits == 2)
        for report in [status, bit, controller] {
            #expect(report.outcome == .reported && report.assessment == .failing)
            #expect(!report.permitsBenchmarkReview)
        }
    }

    @Test func warningOnlyReportsDistinguishIncompleteEvidenceFromPastFailures() throws {
        for warning: DriveHealthWarning in [.bridgeUnsupported, .smartDisabled, .partialData, .criticalWarning,
                                            .providerUnavailable, .deviceChanged, .noHealthData] {
            #expect(throws: DriveHealthError.invalidReport) {
                try DriveHealthReport(target: target, providerVersion: "fixture", outcome: .reported,
                                      assessment: .passed, warnings: [warning])
            }
        }
        for warning: DriveHealthWarning in [.historicalAttributeFailure, .enduranceExceeded] {
            let report = try DriveHealthReport(target: target, providerVersion: "fixture", outcome: .reported,
                                               assessment: .passed, warnings: [warning])
            #expect(!report.permitsBenchmarkReview)
        }
    }

    @Test func transportedPassCannotContradictCurrentFailure() throws {
        let ata = try decode("""
        "smart_status":{"passed":true},"ata_smart_attributes":{"table":[{"id":5,"name":"Fixture","when_failed":"now"}]}
        """)
        let nvme = try DriveHealthReport(target: target, providerVersion: "fixture", outcome: .reported,
                                          assessment: .failing, criticalWarningBits: 1)
        for report in [ata, nvme] {
            #expect(report.assessment == .failing)
            let encoded = try JSONEncoder().encode(report)
            let forged = String(decoding: encoded, as: UTF8.self).replacingOccurrences(of: #""failing""#, with: #""passed""#)
            #expect(throws: DriveHealthError.invalidReport) {
                try JSONDecoder().decode(DriveHealthReport.self, from: Data(forged.utf8))
            }
        }
    }

    @Test func benchmarkReviewChecksValuesWithoutDependingOnWarningLabels() throws {
        let worn = try DriveHealthReport(target: target, providerVersion: "fixture", outcome: .reported,
                                          assessment: .passed, percentageUsed: 100)
        let past = try DriveHealthReport(target: target, providerVersion: "fixture", outcome: .reported,
            assessment: .passed, attributes: [.init(identifier: 5, name: "Fixture", failure: .historical)],
            warnings: [.vendorSpecificAttributes])
        #expect(!worn.permitsBenchmarkReview && !past.permitsBenchmarkReview)
        #expect(worn.displayWarnings == [.enduranceExceeded])
        #expect(worn.hasHealthWarnings && past.hasHealthWarnings)
        #expect(past.displayWarnings == [.vendorSpecificAttributes, .historicalAttributeFailure])
        let consistent = try decode("""
        "smart_status":{"passed":true},"endurance_used":{"current_percent":4},"spare_available":{"current_percent":98},
        "nvme_smart_health_information_log":{"percentage_used":4,"available_spare":98,"critical_warning":0}
        """)
        #expect(consistent.percentageUsed == 4 && consistent.availableSparePercent == 98)
        #expect(consistent.warnings.isEmpty && consistent.permitsBenchmarkReview)
        let vendor = try decode("""
        "smart_status":{"passed":true},"ata_smart_attributes":{"table":[{"id":5,"name":"Fixture","when_failed":""}]}
        """)
        #expect(vendor.warnings == [.vendorSpecificAttributes] && vendor.permitsBenchmarkReview)
        #expect(!vendor.hasHealthWarnings)
    }
}
