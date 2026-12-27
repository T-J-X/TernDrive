import DiskDomain
import Foundation

/// Whether an inspection returned health data, lacks hardware support, or could not run reliably.
public enum DriveHealthOutcome: String, Codable, Sendable { case reported, unsupported, unavailable }
/// A device's self-assessment, not a prediction that the device cannot fail.
public enum DriveHealthAssessment: String, Codable, Sendable { case passed, failing, unknown }
/// Native controller interface used for this observation.
public enum DriveHealthProtocol: String, Codable, Sendable { case ata, nvme, unknown }
/// Bounded, presentation-safe reasons for incomplete or concerning observations.
public enum DriveHealthWarning: String, Codable, Sendable, CaseIterable {
    case providerUnavailable, bridgeUnsupported, deviceChanged, partialData, smartDisabled, noHealthData
    case vendorSpecificAttributes, historicalAttributeFailure, enduranceExceeded, criticalWarning
}
/// A vendor-defined ATA attribute retained without converting its raw value into an invented health score.
public struct DriveHealthAttribute: Codable, Sendable, Equatable, Identifiable {
    public var id: UInt8 { identifier }
    public let identifier: UInt8
    public let name: String
    public let normalizedValue: UInt8?
    public let worstValue: UInt8?
    public let threshold: UInt8?
    public let rawValue: UInt64?
    public let failure: Failure
    public enum Failure: String, Codable, Sendable { case none, current, historical, unknown }

    public init(identifier: UInt8, name: String, normalizedValue: UInt8? = nil, worstValue: UInt8? = nil,
                threshold: UInt8? = nil, rawValue: UInt64? = nil, failure: Failure = .none) {
        self.identifier = identifier; self.name = name; self.normalizedValue = normalizedValue
        self.worstValue = worstValue; self.threshold = threshold; self.rawValue = rawValue; self.failure = failure
    }
}

/// One bounded inspection tied to the helper's original attachment identity. Missing metrics stay missing.
public struct DriveHealthReport: Codable, Sendable, Equatable {
    public let target: DiskIdentity
    public let observedAt: Date
    public let providerVersion: String
    public let outcome: DriveHealthOutcome
    public let assessment: DriveHealthAssessment
    public let deviceProtocol: DriveHealthProtocol
    public let temperatureCelsius: Int?
    public let powerOnHours: UInt64?
    public let powerCycleCount: UInt64?
    /// NVMe endurance consumed; values above 100 are valid and are not clamped.
    public let percentageUsed: UInt8?
    public let availableSparePercent: UInt8?
    public let criticalWarningBits: UInt8?
    public let attributes: [DriveHealthAttribute]
    public let warnings: [DriveHealthWarning]

    public init(target: DiskIdentity, observedAt: Date = Date(), providerVersion: String,
                outcome: DriveHealthOutcome, assessment: DriveHealthAssessment = .unknown,
                deviceProtocol: DriveHealthProtocol = .unknown, temperatureCelsius: Int? = nil,
                powerOnHours: UInt64? = nil, powerCycleCount: UInt64? = nil, percentageUsed: UInt8? = nil,
                availableSparePercent: UInt8? = nil, criticalWarningBits: UInt8? = nil,
                attributes: [DriveHealthAttribute] = [], warnings: [DriveHealthWarning] = []) throws {
        self.target = target; self.observedAt = observedAt; self.providerVersion = providerVersion
        self.outcome = outcome; self.assessment = assessment; self.deviceProtocol = deviceProtocol
        self.temperatureCelsius = temperatureCelsius; self.powerOnHours = powerOnHours
        self.powerCycleCount = powerCycleCount; self.percentageUsed = percentageUsed
        self.availableSparePercent = availableSparePercent; self.criticalWarningBits = criticalWarningBits
        self.attributes = attributes; self.warnings = warnings
        try validate()
    }

    /// Evidence for offering a review only. Selection, mount checks and explicit consent remain separate.
    public var permitsBenchmarkReview: Bool {
        outcome == .reported && assessment == .passed && !hasHealthWarnings
    }

    /// ATA vendor context alone does not indicate a health problem.
    public var hasHealthWarnings: Bool {
        displayWarnings.contains(where: { $0 != .vendorSpecificAttributes })
    }

    /// Keep the UI and review policy consistent even for a report that omits a warning label.
    public var displayWarnings: [DriveHealthWarning] {
        var result = warnings
        func include(_ warning: DriveHealthWarning) {
            if !result.contains(warning) { result.append(warning) }
        }
        if !attributes.isEmpty { include(.vendorSpecificAttributes) }
        if attributes.contains(where: { $0.failure == .unknown }) { include(.partialData) }
        if attributes.contains(where: { $0.failure == .historical }) { include(.historicalAttributeFailure) }
        if (percentageUsed ?? 0) >= 100 { include(.enduranceExceeded) }
        if (criticalWarningBits ?? 0) != 0 { include(.criticalWarning) }
        return result
    }

    /// Enforces transport bounds and rejects a pass contradicted by the report itself.
    public func validate() throws {
        guard providerVersion.utf8.count <= 64, !providerVersion.contains(where: \.isNewline),
              observedAt.timeIntervalSince1970.isFinite, attributes.count <= 64,
              Set(attributes.map(\.identifier)).count == attributes.count,
              warnings.count <= DriveHealthWarning.allCases.count, Set(warnings).count == warnings.count,
              temperatureCelsius.map({ (-100...300).contains($0) }) ?? true,
              availableSparePercent.map({ $0 <= 100 }) ?? true,
              attributes.allSatisfy({ !$0.name.isEmpty && $0.name.utf8.count <= 96 &&
                  !$0.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }),
              outcome == .reported || (assessment == .unknown && temperatureCelsius == nil && powerOnHours == nil &&
                  powerCycleCount == nil && percentageUsed == nil && availableSparePercent == nil &&
                  criticalWarningBits == nil && attributes.isEmpty) else { throw DriveHealthError.invalidReport }
        if assessment == .passed {
            guard (criticalWarningBits ?? 0) == 0, !attributes.contains(where: { $0.failure == .current }),
                  warnings.allSatisfy({ $0 == .vendorSpecificAttributes || $0 == .historicalAttributeFailure ||
                      $0 == .enduranceExceeded }) else { throw DriveHealthError.invalidReport }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case target, observedAt, providerVersion, outcome, assessment, deviceProtocol, temperatureCelsius
        case powerOnHours, powerCycleCount, percentageUsed, availableSparePercent, criticalWarningBits, attributes, warnings
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(target: c.decode(DiskIdentity.self, forKey: .target),
            observedAt: c.decode(Date.self, forKey: .observedAt), providerVersion: c.decode(String.self, forKey: .providerVersion),
            outcome: c.decode(DriveHealthOutcome.self, forKey: .outcome), assessment: c.decode(DriveHealthAssessment.self, forKey: .assessment),
            deviceProtocol: c.decode(DriveHealthProtocol.self, forKey: .deviceProtocol),
            temperatureCelsius: c.decodeIfPresent(Int.self, forKey: .temperatureCelsius),
            powerOnHours: c.decodeIfPresent(UInt64.self, forKey: .powerOnHours),
            powerCycleCount: c.decodeIfPresent(UInt64.self, forKey: .powerCycleCount),
            percentageUsed: c.decodeIfPresent(UInt8.self, forKey: .percentageUsed),
            availableSparePercent: c.decodeIfPresent(UInt8.self, forKey: .availableSparePercent),
            criticalWarningBits: c.decodeIfPresent(UInt8.self, forKey: .criticalWarningBits),
            attributes: c.decode([DriveHealthAttribute].self, forKey: .attributes),
            warnings: c.decode([DriveHealthWarning].self, forKey: .warnings))
    }
}

/// Failures that never authorize another device, command, or a writable fallback.
public enum DriveHealthError: Error, Sendable, Equatable {
    case targetIneligible, targetChanged, outputTooLarge, invalidOutput, invalidReport, backendRefused
}
