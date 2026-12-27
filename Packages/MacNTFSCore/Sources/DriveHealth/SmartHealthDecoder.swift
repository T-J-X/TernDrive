import DiskDomain
import Foundation

/// Converts bounded provider-local JSON into a small typed response; raw JSON and serial numbers stay local.
public enum SmartHealthDecoder {
    public static let maximumOutputBytes = 262_144

    /// The process exit code must match smartctl's bitmask inside the JSON. Exit bits are not a Boolean health result.
    public static func decode(_ data: Data, processExitCode: Int32, target: DiskIdentity,
                              observedAt: Date = Date()) throws -> DriveHealthReport {
        guard data.count <= maximumOutputBytes else { throw DriveHealthError.outputTooLarge }
        guard !data.isEmpty, (0...255).contains(processExitCode), processExitCode != 77 else {
            throw DriveHealthError.backendRefused
        }
        let source: Output
        do { source = try JSONDecoder().decode(Output.self, from: data) }
        catch { throw DriveHealthError.invalidOutput }
        guard source.json_format_version?.first == 1, source.smartctl.exit_status == processExitCode,
              source.smartctl.version.prefix(2).elementsEqual([7, 5]), processExitCode & 1 == 0 else {
            throw DriveHealthError.invalidOutput
        }
        let rows = source.ata_smart_attributes?.table ?? []
        guard rows.count <= 64, Set(rows.map(\.id)).count == rows.count else { throw DriveHealthError.invalidOutput }
        let attributes = rows.map {
            DriveHealthAttribute(identifier: $0.id, name: $0.name, normalizedValue: $0.value,
                worstValue: $0.worst, threshold: $0.thresh, rawValue: $0.raw?.value,
                failure: $0.when_failed.map { $0 == "now" ? .current : $0 == "past" ? .historical : $0.isEmpty ? .none : .unknown } ?? .unknown)
        }
        let nvme = source.nvme_smart_health_information_log
        let used = reconcile(source.endurance_used?.current_percent, nvme?.percentage_used)
        let spare = reconcile(source.spare_available?.current_percent, nvme?.available_spare)
        let statusBits = source.smart_status?.nvme?.value
        let critical = reconcile(statusBits, nvme?.critical_warning)
        let hasCriticalWarning = (statusBits ?? 0) != 0 || (nvme?.critical_warning ?? 0) != 0
        guard (source.spare_available?.current_percent ?? 0) <= 100, (nvme?.available_spare ?? 0) <= 100,
              (nvme?.available_spare_threshold ?? 0) <= 100
        else { throw DriveHealthError.invalidReport }
        let belowThreshold = spare.value.map { $0 < (nvme?.available_spare_threshold ?? 0) } ?? false
        let temperature = source.temperature?.current
        let unsupported = source.smart_support?.available == false || source.smartctl.messages?.contains(where: {
            $0.string.contains("Native SMART interface unsupported")
        }) == true
        // Bits 1 and 2 indicate access/command failures. Bits 6 and 7 indicate
        // log entries that our fixed --info --health --attributes call cannot explain.
        let partial = processExitCode & 0xc6 != 0 || used.conflict || spare.conflict || critical.conflict ||
            belowThreshold || attributes.contains(where: { $0.failure == .unknown })
        let failing = source.smart_status?.passed == false || processExitCode & 24 != 0 ||
            attributes.contains(where: { $0.failure == .current }) || hasCriticalWarning
        var warnings: [DriveHealthWarning] = []
        if partial { warnings.append(.partialData) }
        if unsupported { warnings.append(.bridgeUnsupported) }
        if source.smart_support?.enabled == false { warnings.append(.smartDisabled) }
        if !attributes.isEmpty { warnings.append(.vendorSpecificAttributes) }
        if attributes.contains(where: { $0.failure == .historical }) || processExitCode & 32 != 0 {
            warnings.append(.historicalAttributeFailure)
        }
        if (source.endurance_used?.current_percent ?? 0) >= 100 || (nvme?.percentage_used ?? 0) >= 100 {
            warnings.append(.enduranceExceeded)
        }
        if hasCriticalWarning { warnings.append(.criticalWarning) }
        let hasData = failing || source.smart_status != nil || temperature != nil || source.power_on_time != nil ||
            source.power_cycle_count != nil || used.value != nil || spare.value != nil || nvme != nil || !attributes.isEmpty
        let outcome: DriveHealthOutcome
        if hasData { outcome = .reported }
        else if unsupported { outcome = .unsupported }
        else { outcome = .unavailable; warnings.append(.noHealthData) }
        let assessment: DriveHealthAssessment
        if failing { assessment = .failing }
        else if source.smart_status?.passed == true && source.smart_support?.enabled != false && !unsupported && !partial {
            assessment = .passed
        } else { assessment = .unknown }
        let deviceProtocol: DriveHealthProtocol = source.device?.protocol == "NVMe" ? .nvme :
            source.device?.protocol == "ATA" ? .ata : .unknown
        return try DriveHealthReport(target: target, observedAt: observedAt, providerVersion: "smartmontools 7.5 / TernDrive health1",
            outcome: outcome, assessment: assessment, deviceProtocol: deviceProtocol,
            temperatureCelsius: temperature, powerOnHours: source.power_on_time?.hours,
            powerCycleCount: source.power_cycle_count, percentageUsed: used.value, availableSparePercent: spare.value,
            criticalWarningBits: critical.value, attributes: attributes, warnings: warnings)
    }

    /// Withhold disputed readings. Warning evidence from either source still counts.
    private static func reconcile(_ summary: UInt8?, _ controller: UInt8?) -> (value: UInt8?, conflict: Bool) {
        if let summary, let controller, summary != controller { return (nil, true) }
        return (summary ?? controller, false)
    }

    private struct Output: Decodable {
        var json_format_version: [Int]?
        var smartctl: Command
        var device: Device?
        var smart_support: Support?
        var smart_status: Status?
        var temperature: Temperature?
        var power_on_time: Hours?
        var power_cycle_count: UInt64?
        var endurance_used: Percent?
        var spare_available: Percent?
        var nvme_smart_health_information_log: NVMe?
        var ata_smart_attributes: Attributes?
    }
    private struct Command: Decodable { var exit_status: Int32; var version: [Int]; var messages: [Message]? }
    private struct Message: Decodable { var string: String }
    private struct Device: Decodable { var `protocol`: String? }
    private struct Support: Decodable { var available: Bool?; var enabled: Bool? }
    private struct Status: Decodable { var passed: Bool; var nvme: NVMeStatus? }
    private struct NVMeStatus: Decodable { var value: UInt8? }
    private struct Temperature: Decodable { var current: Int }
    private struct Hours: Decodable { var hours: UInt64 }
    private struct Percent: Decodable { var current_percent: UInt8 }
    private struct NVMe: Decodable {
        var critical_warning: UInt8?
        var percentage_used: UInt8?
        var available_spare: UInt8?
        var available_spare_threshold: UInt8?
    }
    private struct Attributes: Decodable { var table: [Attribute] }
    private struct Attribute: Decodable {
        var id: UInt8; var name: String; var value: UInt8?; var worst: UInt8?; var thresh: UInt8?
        var when_failed: String?; var raw: Raw?
    }
    private struct Raw: Decodable { var value: UInt64? }
}
