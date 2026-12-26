import Foundation

/// Bounded Windows answer-file generation, derived from the retained PXEase pass/component structure.
/// XML validity is not evidence that a particular Windows edition has completed installation.
public enum WindowsAnswerFileGenerator {
    public static func generate(options: WindowsSetupOptions, image: WindowsSetupImage? = nil,
                                architecture: WindowsSetupArchitecture = .amd64,
                                credentials: WindowsSetupCredentials? = nil) throws -> WindowsAnswerFile {
        let effectiveArchitecture = image?.architecture ?? architecture
        try validate(options, image: image, architecture: effectiveArchitecture, credentials: credentials)
        var xml = AnswerXML(architecture: effectiveArchitecture)
        xml.lines.append("<?xml version=\"1.0\" encoding=\"utf-8\"?>")
        xml.open("unattend xmlns=\"urn:schemas-microsoft-com:unattend\" xmlns:wcm=\"http://schemas.microsoft.com/WMIConfig/2002/State\"")
        xml.open("settings pass=\"windowsPE\"")
        xml.component("Microsoft-Windows-International-Core-WinPE")
        xml.open("SetupUILanguage"); xml.element("UILanguage", options.uiLanguage); xml.close("SetupUILanguage")
        xml.locales(options)
        xml.close("component")
        xml.component("Microsoft-Windows-Setup")
        if case .eraseReviewedDisk(let target) = options.destination { xml.diskConfiguration(target) }
        if options.automateEditionSelection, let image {
            xml.open("ImageInstall"); xml.open("OSImage"); xml.open("InstallFrom")
            xml.open("MetaData wcm:action=\"add\"")
            xml.element("Key", "/IMAGE/INDEX"); xml.element("Value", String(image.index))
            xml.close("MetaData"); xml.close("InstallFrom")
            if case .eraseReviewedDisk(let target) = options.destination {
                xml.open("InstallTo")
                xml.element("DiskID", String(target.diskIndex))
                xml.element("PartitionID", target.layout == .uefiGPT ? "3" : "2")
                xml.close("InstallTo")
                xml.element("WillShowUI", "OnError")
            } else {
                // Image choice is fixed, but the destination page remains interactive.
                xml.element("WillShowUI", "Always")
            }
            xml.close("OSImage"); xml.close("ImageInstall")
        }
        if options.acceptLicenseTerms || options.productKeyPolicy != .askDuringSetup {
            xml.open("UserData")
            if options.acceptLicenseTerms { xml.element("AcceptEula", "true") }
            switch options.productKeyPolicy {
            case .askDuringSetup:
                break
            case .skipDuringSetup:
                xml.open("ProductKey"); xml.element("Key", ""); xml.element("WillShowUI", "Never"); xml.close("ProductKey")
            case .explicitKey(let rawKey):
                let normalizedKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                xml.open("ProductKey"); xml.element("Key", normalizedKey); xml.element("WillShowUI", "Never"); xml.close("ProductKey")
            }
            xml.close("UserData")
        }
        var compatibilityCommands: [(String, String)] = []
        let flags = options.compatibility
        for (enabled, name) in [(flags.bypassTPM, "BypassTPMCheck"), (flags.bypassSecureBoot, "BypassSecureBootCheck"),
                                 (flags.bypassRAM, "BypassRAMCheck"), (flags.bypassStorage, "BypassStorageCheck"),
                                 (flags.bypassCPU, "BypassCPUCheck")] where enabled {
            compatibilityCommands.append((name, "reg.exe add HKLM\\SYSTEM\\Setup\\LabConfig /v \(name) /t REG_DWORD /d 1 /f"))
        }
        xml.commands(compatibilityCommands)
        xml.close("component"); xml.close("settings")

        xml.open("settings pass=\"specialize\"")
        xml.component("Microsoft-Windows-Shell-Setup")
        if !options.computerName.isEmpty { xml.element("ComputerName", options.computerName) }
        xml.element("TimeZone", options.timeZone)
        xml.close("component")
        if flags.preventAutomaticDeviceEncryption {
            // Specialize runs in the installed OS. A WinPE registry write would affect only WinPE.
            xml.component("Microsoft-Windows-Deployment")
            xml.commands([("Prevent automatic device encryption",
                "reg.exe add HKLM\\SYSTEM\\CurrentControlSet\\Control\\BitLocker /v PreventDeviceEncryption /t REG_DWORD /d 1 /f")])
            xml.close("component")
        }
        xml.close("settings")

        xml.open("settings pass=\"oobeSystem\"")
        xml.component("Microsoft-Windows-International-Core"); xml.locales(options); xml.close("component")
        xml.component("Microsoft-Windows-Shell-Setup")
        xml.open("OOBE")
        if options.acceptLicenseTerms { xml.element("HideEULAPage", "true") }
        if options.hideWirelessSetup { xml.element("HideWirelessSetupInOOBE", "true") }
        switch options.account {
        case .chooseDuringSetup: break
        case .onlineAccount: xml.element("HideOnlineAccountScreens", "false")
        case .localAccount:
            xml.element("HideLocalAccountScreen", "true")
            xml.element("HideOnlineAccountScreens", "true")
        }
        switch options.privacy {
        case .chooseDuringSetup: break
        case .recommended: xml.element("ProtectYourPC", "1")
        case .noExpressSettings: xml.element("ProtectYourPC", "3")
        }
        xml.close("OOBE")
        var containsRecoverablePassword = false
        if case .localAccount(let name, let fullName, let administrator, _, let autoLogonCount, let passwordNeverExpires) = options.account {
            let password = credentials?.password ?? ""
            containsRecoverablePassword = !password.isEmpty
            xml.open("UserAccounts"); xml.open("LocalAccounts"); xml.open("LocalAccount wcm:action=\"add\"")
            xml.open("Password"); xml.element("Value", password); xml.element("PlainText", "true"); xml.close("Password")
            xml.element("DisplayName", fullName.isEmpty ? name : fullName)
            xml.element("Group", administrator ? "Administrators" : "Users")
            xml.element("Name", name)
            xml.close("LocalAccount"); xml.close("LocalAccounts"); xml.close("UserAccounts")
            if autoLogonCount > 0 {
                xml.open("AutoLogon")
                xml.open("Password"); xml.element("Value", password); xml.element("PlainText", "true"); xml.close("Password")
                xml.element("Enabled", "true")
                xml.element("LogonCount", String(autoLogonCount))
                xml.element("Username", name)
                xml.close("AutoLogon")
            }
            if passwordNeverExpires {
                xml.open("FirstLogonCommands")
                xml.open("SynchronousCommand wcm:action=\"add\"")
                xml.element("Order", "1")
                xml.element("CommandLine", "cmd /c net accounts /maxpwage:unlimited")
                xml.element("Description", "Set local account password to never expire")
                xml.close("SynchronousCommand")
                xml.close("FirstLogonCommands")
            }
        }
        xml.close("component"); xml.close("settings"); xml.close("unattend")
        let data = Data((xml.lines.joined(separator: "\r\n") + "\r\n").utf8)
        guard data.count <= 65_536 else { throw WindowsSetupFailure.documentTooLarge }
        return WindowsAnswerFile(data: data, containsRecoverablePassword: containsRecoverablePassword)
    }

    private static func validate(_ options: WindowsSetupOptions, image: WindowsSetupImage?,
                                 architecture: WindowsSetupArchitecture,
                                 credentials: WindowsSetupCredentials?) throws {
        if let image {
            guard (1...1024).contains(image.index), !image.name.isEmpty, image.name.utf8.count <= 512 else {
                throw WindowsSetupFailure.invalidImage
            }
        }
        if options.automateEditionSelection && image == nil {
            throw WindowsSetupFailure.invalidImage
        }
        if case .eraseReviewedDisk = options.destination, (!options.automateEditionSelection || image == nil) {
            throw WindowsSetupFailure.invalidImage
        }
        for locale in [options.uiLanguage, options.systemLocale, options.userLocale] {
            guard locale.utf8.count <= 64, !hasControlCharacters(locale),
                  locale.range(of: "^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})+\\z", options: .regularExpression) != nil else {
                throw WindowsSetupFailure.invalidLocale
            }
        }
        guard options.inputLocale.utf8.count <= 63,
              !hasControlCharacters(options.inputLocale),
              options.inputLocale.range(of: "^[0-9A-Fa-f]{4}:[0-9A-Fa-f]{8}(;[0-9A-Fa-f]{4}:[0-9A-Fa-f]{8}){0,3}\\z", options: .regularExpression) != nil else {
            throw WindowsSetupFailure.invalidKeyboard
        }
        guard !options.timeZone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              options.timeZone.utf8.count <= 128, !hasControlCharacters(options.timeZone) else { throw WindowsSetupFailure.invalidTimeZone }
        if !options.computerName.isEmpty {
            let name = options.computerName
            guard name.utf8.count <= 15, !hasControlCharacters(name),
                  name.range(of: "^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\\z", options: .regularExpression) != nil,
                  name.utf8.contains(where: { (65...90).contains($0) || (97...122).contains($0) }) else {
                throw WindowsSetupFailure.invalidComputerName
            }
        }
        if case .explicitKey(let rawKey) = options.productKeyPolicy {
            let normalized = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !hasControlCharacters(rawKey),
                  normalized.range(of: "^[A-Z0-9]{5}(-[A-Z0-9]{5}){4}\\z", options: .regularExpression) != nil else {
                throw WindowsSetupFailure.invalidProductKey
            }
        }
        if case .eraseReviewedDisk(let target) = options.destination,
           architecture == .arm64 && target.layout == .biosMBR { throw WindowsSetupFailure.incompatibleLayout }
        var strings = [options.uiLanguage, options.systemLocale, options.userLocale,
                       options.inputLocale, options.timeZone, options.computerName]
        if let image { strings.append(image.name) }
        switch options.account {
        case .localAccount(let username, let fullName, _, let allowEmptyPassword, let autoLogonCount, _):
            guard !username.isEmpty, username.utf16.count <= 20, username == username.trimmingCharacters(in: .whitespacesAndNewlines),
                  !username.hasSuffix("."), !username.allSatisfy({ $0 == "." || $0 == " " }),
                  username.rangeOfCharacter(from: CharacterSet(charactersIn: "\"/\\[]:;|=,+*?<>@")) == nil,
                  !["administrator", "guest", "defaultaccount", "wdagutilityaccount", "system"].contains(username.lowercased()),
                  fullName.utf8.count <= 256, !hasControlCharacters(username), !hasControlCharacters(fullName),
                  (0...99).contains(autoLogonCount) else {
                throw WindowsSetupFailure.invalidAccount
            }
            if allowEmptyPassword {
                let password = credentials?.password ?? ""
                guard password.utf16.count <= 127, !hasControlCharacters(password) else {
                    throw WindowsSetupFailure.invalidPassword
                }
                strings.append(contentsOf: [username, fullName, password])
            } else {
                guard let credentials else { throw WindowsSetupFailure.missingPassword }
                guard !credentials.password.isEmpty, credentials.password.utf16.count <= 127,
                      !hasControlCharacters(credentials.password) else { throw WindowsSetupFailure.invalidPassword }
                strings.append(contentsOf: [username, fullName, credentials.password])
            }
        case .chooseDuringSetup, .onlineAccount:
            guard credentials == nil else { throw WindowsSetupFailure.unexpectedCredentials }
        }
        guard strings.allSatisfy({ $0.unicodeScalars.allSatisfy(validXMLScalar) }) else {
            throw WindowsSetupFailure.invalidXMLCharacter
        }
    }

    private static func validXMLScalar(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return value == 9 || value == 10 || value == 13 || (0x20...0xD7FF).contains(value) ||
            (0xE000...0xFFFD).contains(value) || (0x10000...0x10FFFF).contains(value)
    }
    private static func hasControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

private struct AnswerXML {
    let architecture: WindowsSetupArchitecture
    var lines: [String] = []
    mutating func open(_ name: String) { lines.append("<\(name)>") }
    mutating func close(_ name: String) { lines.append("</\(name)>") }
    mutating func element(_ name: String, _ value: String) {
        let escaped = value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
        lines.append("<\(name)>\(escaped)</\(name)>")
    }
    mutating func component(_ name: String) {
        open("component name=\"\(name)\" processorArchitecture=\"\(architecture.rawValue)\" publicKeyToken=\"31bf3856ad364e35\" language=\"neutral\" versionScope=\"nonSxS\"")
    }
    mutating func locales(_ options: WindowsSetupOptions) {
        element("InputLocale", options.inputLocale); element("SystemLocale", options.systemLocale)
        element("UILanguage", options.uiLanguage); element("UserLocale", options.userLocale)
    }
    mutating func commands(_ commands: [(String, String)]) {
        guard !commands.isEmpty else { return }
        open("RunSynchronous")
        for (offset, command) in commands.enumerated() {
            open("RunSynchronousCommand wcm:action=\"add\""); element("Order", String(offset + 1))
            element("Path", command.1); element("Description", command.0); close("RunSynchronousCommand")
        }
        close("RunSynchronous")
    }
    mutating func diskConfiguration(_ target: WindowsEraseTarget) {
        open("DiskConfiguration"); open("Disk wcm:action=\"add\"")
        element("DiskID", String(target.diskIndex)); element("WillWipeDisk", "true")
        open("CreatePartitions")
        if target.layout == .uefiGPT {
            createPartition(order: 1, type: "EFI", size: 260)
            createPartition(order: 2, type: "MSR", size: 16)
            createPartition(order: 3, type: "Primary", size: nil)
        } else {
            createPartition(order: 1, type: "Primary", size: 500)
            createPartition(order: 2, type: "Primary", size: nil)
        }
        close("CreatePartitions"); open("ModifyPartitions")
        if target.layout == .uefiGPT {
            modifyPartition(order: 1, format: "FAT32", label: "System", letter: nil, active: false)
            modifyPartition(order: 2, format: nil, label: nil, letter: nil, active: false)
            modifyPartition(order: 3, format: "NTFS", label: "Windows", letter: "C", active: false)
        } else {
            modifyPartition(order: 1, format: "NTFS", label: "System", letter: nil, active: true)
            modifyPartition(order: 2, format: "NTFS", label: "Windows", letter: "C", active: false)
        }
        close("ModifyPartitions"); close("Disk"); element("WillShowUI", "OnError"); close("DiskConfiguration")
    }
    mutating func createPartition(order: Int, type: String, size: Int?) {
        open("CreatePartition wcm:action=\"add\""); element("Order", String(order)); element("Type", type)
        if let size { element("Size", String(size)) } else { element("Extend", "true") }
        close("CreatePartition")
    }
    mutating func modifyPartition(order: Int, format: String?, label: String?, letter: String?, active: Bool) {
        open("ModifyPartition wcm:action=\"add\""); element("Order", String(order)); element("PartitionID", String(order))
        if let format { element("Format", format) }; if let label { element("Label", label) }
        if let letter { element("Letter", letter) }; if active { element("Active", "true") }
        close("ModifyPartition")
    }
}
