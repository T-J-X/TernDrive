import Foundation

/// Architecture reported by the selected install image, independent of this Mac's CPU.
public enum WindowsSetupArchitecture: String, Sendable, CaseIterable {
    case x86, amd64, arm64

    public init?(wimArchitectureCode: UInt32) {
        switch wimArchitectureCode {
        case 0: self = .x86
        case 9: self = .amd64
        case 12: self = .arm64
        default: return nil
        }
    }
}

/// One actual edition from the inspected ISO's install image metadata.
public struct WindowsSetupImage: Sendable, Equatable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let name: String
    public let architecture: WindowsSetupArchitecture
    public init(index: Int, name: String, architecture: WindowsSetupArchitecture) {
        self.index = index; self.name = name; self.architecture = architecture
    }
}

/// Destination layout on the PC being installed, not the USB creation layout.
public enum WindowsInstallLayout: String, Sendable, CaseIterable { case uefiGPT, biosMBR }

/// Explicitly reviewed destructive Windows Setup choice. There is no implicit disk number.
public struct WindowsEraseTarget: Sendable, Equatable {
    public let diskIndex: Int
    public let layout: WindowsInstallLayout

    public init(diskIndex: Int, layout: WindowsInstallLayout, confirmation: String) throws {
        guard (0...127).contains(diskIndex) else { throw WindowsSetupFailure.invalidTargetDisk }
        guard confirmation == "ERASE DISK \(diskIndex)" else { throw WindowsSetupFailure.eraseNotConfirmed }
        self.diskIndex = diskIndex; self.layout = layout
    }
}

/// Default manual selection emits no destination or partition-changing instructions.
public enum WindowsInstallDestination: Sendable, Equatable {
    case chooseDuringSetup
    case eraseReviewedDisk(WindowsEraseTarget)
}

/// Account creation is separate from the transient password.
public enum WindowsAccountChoice: Sendable, Equatable {
    case chooseDuringSetup
    case onlineAccount
    case localAccount(
        username: String,
        fullName: String,
        administrator: Bool,
        allowEmptyPassword: Bool = false,
        autoLogonCount: Int = 0,
        passwordNeverExpires: Bool = false
    )
}

/// Product-key handling in Windows Setup.
public enum WindowsProductKeyPolicy: Sendable, Equatable {
    case askDuringSetup
    case skipDuringSetup
    case explicitKey(String)
}

/// Curated regional presets plus Mac host inheritance for Windows Setup.
public enum WindowsLocalePreset: String, Sendable, CaseIterable {
    case matchMacHost
    case ukEnglish
    case usEnglish
    case german
    case french
    case spanish
    case custom

    public var title: String {
        switch self {
        case .matchMacHost: "Match this Mac's region"
        case .ukEnglish: "United Kingdom (en-GB)"
        case .usEnglish: "United States (en-US)"
        case .german: "Germany (de-DE)"
        case .french: "France (fr-FR)"
        case .spanish: "Spain (es-ES)"
        case .custom: "Custom"
        }
    }

    public func resolvedValues(
        hostLocale: Locale = .current,
        hostTimeZone: TimeZone = .current
    ) -> (uiLanguage: String, systemLocale: String, userLocale: String, inputLocale: String, timeZone: String)? {
        switch self {
        case .ukEnglish:
            return ("en-GB", "en-GB", "en-GB", "0809:00000809", "GMT Standard Time")
        case .usEnglish:
            return ("en-US", "en-US", "en-US", "0409:00000409", "Pacific Standard Time")
        case .german:
            return ("de-DE", "de-DE", "de-DE", "0407:00000407", "W. Europe Standard Time")
        case .french:
            return ("fr-FR", "fr-FR", "fr-FR", "040c:0000040c", "Romance Standard Time")
        case .spanish:
            return ("es-ES", "es-ES", "es-ES", "040a:0000040a", "Romance Standard Time")
        case .matchMacHost:
            let region = hostLocale.region?.identifier.uppercased() ?? "GB"
            let base: (String, String, String, String, String) = switch region {
            case "US": ("en-US", "en-US", "en-US", "0409:00000409", "Pacific Standard Time")
            case "DE", "AT", "CH": ("de-DE", "de-DE", "de-DE", "0407:00000407", "W. Europe Standard Time")
            case "FR": ("fr-FR", "fr-FR", "fr-FR", "040c:0000040c", "Romance Standard Time")
            case "ES": ("es-ES", "es-ES", "es-ES", "040a:0000040a", "Romance Standard Time")
            default: ("en-GB", "en-GB", "en-GB", "0809:00000809", "GMT Standard Time")
            }
            let tz = Self.windowsTimeZone(for: hostTimeZone.identifier) ?? base.4
            return (base.0, base.1, base.2, base.3, tz)
        case .custom:
            return nil
        }
    }

    private static func windowsTimeZone(for ianaIdentifier: String) -> String? {
        switch ianaIdentifier {
        case "Europe/London", "Europe/Dublin", "Europe/Lisbon", "GMT", "UTC":
            "GMT Standard Time"
        case "Europe/Berlin", "Europe/Amsterdam", "Europe/Rome", "Europe/Stockholm", "Europe/Vienna", "Europe/Zurich":
            "W. Europe Standard Time"
        case "Europe/Paris", "Europe/Madrid", "Europe/Brussels", "Europe/Copenhagen":
            "Romance Standard Time"
        case "America/New_York", "America/Detroit", "America/Toronto":
            "Eastern Standard Time"
        case "America/Chicago", "America/Winnipeg":
            "Central Standard Time"
        case "America/Denver", "America/Edmonton":
            "Mountain Standard Time"
        case "America/Los_Angeles", "America/Vancouver":
            "Pacific Standard Time"
        default:
            nil
        }
    }
}

/// Windows' OOBE express-settings choice; this does not promise to disable all telemetry.
public enum WindowsPrivacyChoice: Sendable, Hashable, CaseIterable {
    case chooseDuringSetup, recommended, noExpressSettings
}

/// Fixed optional Setup compatibility changes, all disabled by default.
public struct WindowsCompatibilityOptions: Sendable, Equatable {
    public var bypassTPM = false
    public var bypassSecureBoot = false
    public var bypassRAM = false
    public var bypassStorage = false
    public var bypassCPU = false
    public var preventAutomaticDeviceEncryption = false
    public init() {}
}

/// In-memory options. No profile, password, automatic logon, product key, or arbitrary command is persisted.
public struct WindowsSetupOptions: Sendable, Equatable {
    public var uiLanguage = "en-GB"
    public var systemLocale = "en-GB"
    public var userLocale = "en-GB"
    public var inputLocale = "0809:00000809"
    public var timeZone = "GMT Standard Time"
    public var computerName = ""
    public var automateEditionSelection = true
    public var destination: WindowsInstallDestination = .chooseDuringSetup
    public var account: WindowsAccountChoice = .chooseDuringSetup
    public var acceptLicenseTerms = false
    public var productKeyPolicy: WindowsProductKeyPolicy = .askDuringSetup
    public var skipProductKey: Bool {
        get { productKeyPolicy == .skipDuringSetup }
        set { productKeyPolicy = newValue ? .skipDuringSetup : .askDuringSetup }
    }
    public var hideWirelessSetup = false
    public var privacy: WindowsPrivacyChoice = .chooseDuringSetup
    public var compatibility = WindowsCompatibilityOptions()
    public init() {}

    public mutating func applyLocalePreset(
        _ preset: WindowsLocalePreset,
        hostLocale: Locale = .current,
        hostTimeZone: TimeZone = .current
    ) {
        guard let values = preset.resolvedValues(hostLocale: hostLocale, hostTimeZone: hostTimeZone) else { return }
        uiLanguage = values.uiLanguage
        systemLocale = values.systemLocale
        userLocale = values.userLocale
        inputLocale = values.inputLocale
        timeZone = values.timeZone
    }
}

/// Transient local-account password. Deliberately has no Codable conformance or public value accessor.
public struct WindowsSetupCredentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let password: String
    public init(password: String) { self.password = password }
    public var description: String { "WindowsSetupCredentials(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["password": "redacted"]) }
}

/// Generated USB file. Its bytes can contain a recoverable password and must not enter logs or receipts.
public struct WindowsAnswerFile: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let fileName = "Autounattend.xml"
    public let data: Data
    public let containsRecoverablePassword: Bool
    init(data: Data, containsRecoverablePassword: Bool) {
        self.data = data; self.containsRecoverablePassword = containsRecoverablePassword
    }
    public var description: String { "WindowsAnswerFile(\(data.count) bytes, contents redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["fileName": fileName, "contents": "redacted"]) }
}

/// Bounded validation failures never echo credentials or user input.
public enum WindowsSetupFailure: Error, Sendable, Equatable {
    case invalidImage, invalidLocale, invalidKeyboard, invalidTimeZone, invalidComputerName
    case invalidAccount, missingPassword, invalidPassword, unexpectedCredentials, invalidProductKey
    case invalidTargetDisk, eraseNotConfirmed, incompatibleLayout, invalidXMLCharacter, documentTooLarge
}
