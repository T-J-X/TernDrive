import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import Testing
import WindowsSetupKit

private let testImage = WindowsSetupImage(index: 6, name: "Windows 11 Pro", architecture: .amd64)
private func document(_ file: WindowsAnswerFile) throws -> XMLDocument { try XMLDocument(data: file.data, options: []) }
private func nodes(_ document: XMLDocument, _ name: String) throws -> [XMLNode] {
    try document.nodes(forXPath: "//*[local-name()='\(name)']")
}
private func values(_ document: XMLDocument, _ name: String) throws -> [String] { try nodes(document, name).compactMap(\.stringValue) }

@Test(arguments: WindowsSetupArchitecture.allCases)
func windowsAnswerFileDefaultKeepsPCDestinationAndAccountsManual(_ architecture: WindowsSetupArchitecture) throws {
    let file = try WindowsAnswerFileGenerator.generate(options: .init(),
        image: .init(index: 2, name: "Actual inspected edition", architecture: architecture))
    let xml = try document(file)
    #expect(xml.rootElement()?.name == "unattend")
    #expect(xml.rootElement()?.uri == "urn:schemas-microsoft-com:unattend")
    let components = try nodes(xml, "component").compactMap { $0 as? XMLElement }
    #expect(components.count == 5)
    // FoundationXML on Linux misses unqualified attributes under a default namespace via attribute(forName:).
    let architectures = try xml.nodes(forXPath: "//*[local-name()='component']/@processorArchitecture").compactMap(\.stringValue)
    #expect(architectures == Array(repeating: architecture.rawValue, count: components.count))
    #expect(components.allSatisfy { $0.uri == "urn:schemas-microsoft-com:unattend" })
    let passes = try xml.nodes(forXPath: "//*[local-name()='settings']/@pass").compactMap(\.stringValue)
    #expect(try nodes(xml, "settings").count == 3)
    #expect(passes == ["windowsPE", "specialize", "oobeSystem"])
    for omitted in ["DiskConfiguration", "InstallTo", "InstallToAvailablePartition", "WillWipeDisk", "UserAccounts",
                    "Password", "AutoLogon", "RunSynchronous", "FirstLogonCommands", "ProtectYourPC", "HideEULAPage"] {
        #expect(try nodes(xml, omitted).isEmpty)
    }
    #expect(try values(xml, "Key") == ["/IMAGE/INDEX"])
    #expect(try values(xml, "Value") == ["2"])
    #expect(try values(xml, "WillShowUI") == ["Always"])
    #expect(try values(xml, "InputLocale") == ["0809:00000809", "0809:00000809"])
    #expect(!file.containsRecoverablePassword)
    #expect(file.fileName == "Autounattend.xml")
}

@Test func windowsAnswerFileRejectsUninspectedIndicesUnknownArchitectureAndInvalidFields() throws {
    #expect(WindowsSetupArchitecture(wimArchitectureCode: 0) == .x86)
    #expect(WindowsSetupArchitecture(wimArchitectureCode: 9) == .amd64)
    #expect(WindowsSetupArchitecture(wimArchitectureCode: 12) == .arm64)
    #expect(WindowsSetupArchitecture(wimArchitectureCode: 5) == nil)
    for index in [0, -1, 1025] {
        #expect(throws: WindowsSetupFailure.invalidImage) {
            try WindowsAnswerFileGenerator.generate(options: .init(), image: .init(index: index, name: "Edition", architecture: .amd64))
        }
    }
    var invalid = WindowsSetupOptions(); invalid.uiLanguage = "en-GB\"/><Command>"
    #expect(throws: WindowsSetupFailure.invalidLocale) { try WindowsAnswerFileGenerator.generate(options: invalid, image: testImage) }
    invalid = .init(); invalid.inputLocale = "$(anything)"
    #expect(throws: WindowsSetupFailure.invalidKeyboard) { try WindowsAnswerFileGenerator.generate(options: invalid, image: testImage) }
    invalid = .init(); invalid.computerName = "123456"
    #expect(throws: WindowsSetupFailure.invalidComputerName) { try WindowsAnswerFileGenerator.generate(options: invalid, image: testImage) }
    invalid = .init(); invalid.timeZone = "UTC\u{0}"
    #expect(throws: WindowsSetupFailure.invalidTimeZone) { try WindowsAnswerFileGenerator.generate(options: invalid, image: testImage) }
    invalid = .init(); invalid.uiLanguage = "en-GB\n"
    #expect(throws: WindowsSetupFailure.invalidLocale) { try WindowsAnswerFileGenerator.generate(options: invalid, image: testImage) }
    invalid = .init(); invalid.inputLocale = "0809:00000809\n"
    #expect(throws: WindowsSetupFailure.invalidKeyboard) { try WindowsAnswerFileGenerator.generate(options: invalid, image: testImage) }
    invalid = .init(); invalid.computerName = "COMPUTER\n"
    #expect(throws: WindowsSetupFailure.invalidComputerName) { try WindowsAnswerFileGenerator.generate(options: invalid, image: testImage) }
}

@Test func windowsAnswerFileDiskEraseRequiresExactExplicitTargetReview() throws {
    for index in [-1, 128] {
        #expect(throws: WindowsSetupFailure.invalidTargetDisk) {
            try WindowsEraseTarget(diskIndex: index, layout: .uefiGPT, confirmation: "ERASE DISK \(index)")
        }
    }
    #expect(throws: WindowsSetupFailure.eraseNotConfirmed) {
        try WindowsEraseTarget(diskIndex: 0, layout: .uefiGPT, confirmation: "")
    }
    #expect(throws: WindowsSetupFailure.eraseNotConfirmed) {
        try WindowsEraseTarget(diskIndex: 1, layout: .uefiGPT, confirmation: "ERASE DISK 0")
    }
    var options = WindowsSetupOptions()
    options.destination = .eraseReviewedDisk(try .init(diskIndex: 7, layout: .uefiGPT, confirmation: "ERASE DISK 7"))
    let xml = try document(WindowsAnswerFileGenerator.generate(options: options, image: testImage))
    #expect(try values(xml, "WillWipeDisk") == ["true"])
    #expect(try values(xml, "DiskID") == ["7", "7"])
    #expect(try values(xml, "Type") == ["EFI", "MSR", "Primary"])
    #expect(try values(xml, "Size") == ["260", "16"])
    #expect(try values(xml, "Format") == ["FAT32", "NTFS"])
    #expect(try xml.nodes(forXPath: "//*[local-name()='InstallTo']/*[local-name()='PartitionID']").first?.stringValue == "3")
    let disks = try nodes(xml, "Disk").compactMap { $0 as? XMLElement }
    #expect(disks.first?.attribute(forName: "wcm:action")?.stringValue == "add")
    #expect(disks.first?.resolveNamespace(forName: "wcm:action")?.stringValue == "http://schemas.microsoft.com/WMIConfig/2002/State")
}

@Test func windowsAnswerFileBIOSLayoutIsSeparateAndRejectedForARM64() throws {
    var options = WindowsSetupOptions()
    options.destination = .eraseReviewedDisk(try .init(diskIndex: 3, layout: .biosMBR, confirmation: "ERASE DISK 3"))
    let xml = try document(WindowsAnswerFileGenerator.generate(options: options, image: testImage))
    #expect(try values(xml, "Type") == ["Primary", "Primary"])
    #expect(try values(xml, "Active") == ["true"])
    #expect(try values(xml, "Format") == ["NTFS", "NTFS"])
    #expect(try xml.nodes(forXPath: "//*[local-name()='InstallTo']/*[local-name()='PartitionID']").first?.stringValue == "2")
    #expect(throws: WindowsSetupFailure.incompatibleLayout) {
        try WindowsAnswerFileGenerator.generate(options: options, image: .init(index: 1, name: "ARM edition", architecture: .arm64))
    }
}

@Test func windowsAnswerFileEscapesTextWithoutCreatingInjectedNodesAndRedactsDescriptions() throws {
    let password = "fixture-&<>'\"-密碼"
    let fullName = "</DisplayName><RunSynchronous>injected</RunSynchronous><DisplayName>"
    var options = WindowsSetupOptions()
    options.account = .localAccount(username: "setup-user", fullName: fullName, administrator: true)
    let credentials = WindowsSetupCredentials(password: password)
    let file = try WindowsAnswerFileGenerator.generate(options: options, image: testImage, credentials: credentials)
    let xml = try document(file)
    #expect(try values(xml, "DisplayName") == [fullName])
    #expect(try nodes(xml, "RunSynchronous").isEmpty)
    #expect(try xml.nodes(forXPath: "//*[local-name()='Password']/*[local-name()='Value']").first?.stringValue == password)
    #expect(try values(xml, "PlainText") == ["true"])
    #expect(file.containsRecoverablePassword)
    #expect(!String(describing: credentials).contains(password))
    #expect(!String(reflecting: credentials).contains(password))
    #expect(!String(describing: file).contains(password))
    #expect(!String(reflecting: file).contains(password))
    #expect(try nodes(xml, "AutoLogon").isEmpty)
}

@Test func windowsAnswerFileNeverAcceptsImplicitOrMisplacedCredentials() throws {
    #expect(throws: WindowsSetupFailure.unexpectedCredentials) {
        try WindowsAnswerFileGenerator.generate(options: .init(), image: testImage, credentials: .init(password: "fixture"))
    }
    var options = WindowsSetupOptions()
    options.account = .localAccount(username: "setup-user", fullName: "", administrator: false)
    #expect(throws: WindowsSetupFailure.missingPassword) {
        try WindowsAnswerFileGenerator.generate(options: options, image: testImage)
    }
    for password in ["", "a\r\nb", String(repeating: "x", count: 128)] {
        #expect(throws: WindowsSetupFailure.invalidPassword) {
            try WindowsAnswerFileGenerator.generate(options: options, image: testImage, credentials: .init(password: password))
        }
    }
    for username in ["Administrator", "bad/name", "x\u{0}y", "x\ny"] {
        options.account = .localAccount(username: username, fullName: "", administrator: false)
        #expect(throws: WindowsSetupFailure.invalidAccount) {
            try WindowsAnswerFileGenerator.generate(options: options, image: testImage, credentials: .init(password: "fixture"))
        }
    }
}

@Test func windowsAnswerFileOnlineAccountAndOOBEChoicesStayExplicit() throws {
    var options = WindowsSetupOptions()
    options.account = .onlineAccount; options.acceptLicenseTerms = true; options.skipProductKey = true
    options.hideWirelessSetup = true; options.privacy = .noExpressSettings
    let xml = try document(WindowsAnswerFileGenerator.generate(options: options, image: testImage))
    #expect(try values(xml, "HideOnlineAccountScreens") == ["false"])
    #expect(try values(xml, "AcceptEula") == ["true"])
    #expect(try values(xml, "HideEULAPage") == ["true"])
    #expect(try values(xml, "ProtectYourPC") == ["3"])
    #expect(try nodes(xml, "LocalAccount").isEmpty)
    #expect(try nodes(xml, "Password").isEmpty)
    #expect(try xml.nodes(forXPath: "//*[local-name()='ProductKey']/*[local-name()='Key']").first?.stringValue == "")
}

@Test func windowsAnswerFileCompatibilityCommandsAreFixedAndEncryptionAppliesToInstalledOS() throws {
    var options = WindowsSetupOptions()
    options.compatibility.bypassTPM = true; options.compatibility.bypassCPU = true
    options.compatibility.preventAutomaticDeviceEncryption = true
    let xml = try document(WindowsAnswerFileGenerator.generate(options: options, image: testImage))
    let winPECommands = try xml.nodes(forXPath: "//*[local-name()='settings'][@pass='windowsPE']//*[local-name()='Path']").compactMap(\.stringValue)
    #expect(winPECommands.count == 2)
    #expect(winPECommands[0] == "reg.exe add HKLM\\SYSTEM\\Setup\\LabConfig /v BypassTPMCheck /t REG_DWORD /d 1 /f")
    #expect(winPECommands[1] == "reg.exe add HKLM\\SYSTEM\\Setup\\LabConfig /v BypassCPUCheck /t REG_DWORD /d 1 /f")
    let specializeCommands = try xml.nodes(forXPath: "//*[local-name()='settings'][@pass='specialize']//*[local-name()='Path']").compactMap(\.stringValue)
    #expect(specializeCommands == ["reg.exe add HKLM\\SYSTEM\\CurrentControlSet\\Control\\BitLocker /v PreventDeviceEncryption /t REG_DWORD /d 1 /f"])
    #expect(try nodes(xml, "FirstLogonCommands").isEmpty)
}

@Test func rufusAttendedEditionAndPasswordlessAutoLogonAccountWithNeverExpiringPassword() throws {
    var options = WindowsSetupOptions()
    options.automateEditionSelection = false
    options.applyLocalePreset(.usEnglish)
    options.account = .localAccount(
        username: "terry",
        fullName: "Terry Local",
        administrator: true,
        allowEmptyPassword: true,
        autoLogonCount: 1,
        passwordNeverExpires: true
    )
    options.compatibility.bypassTPM = true
    options.compatibility.bypassSecureBoot = true
    options.compatibility.preventAutomaticDeviceEncryption = true
    let file = try WindowsAnswerFileGenerator.generate(options: options, image: nil, architecture: .amd64)
    #expect(!file.containsRecoverablePassword)
    let xml = try document(file)
    #expect(try nodes(xml, "ImageInstall").isEmpty)
    #expect(try nodes(xml, "DiskConfiguration").isEmpty)
    #expect(try values(xml, "UILanguage") == ["en-US", "en-US", "en-US"])
    #expect(try values(xml, "InputLocale") == ["0409:00000409", "0409:00000409"])
    #expect(try values(xml, "HideLocalAccountScreen") == ["true"])
    #expect(try values(xml, "HideOnlineAccountScreens") == ["true"])
    #expect(try values(xml, "LogonCount") == ["1"])
    #expect(try values(xml, "Username") == ["terry"])
    #expect(try values(xml, "CommandLine") == ["cmd /c net accounts /maxpwage:unlimited"])
    // Disk erase still requires an explicit edition.
    options.destination = .eraseReviewedDisk(try .init(diskIndex: 0, layout: .uefiGPT, confirmation: "ERASE DISK 0"))
    #expect(throws: WindowsSetupFailure.invalidImage) {
        try WindowsAnswerFileGenerator.generate(options: options, image: nil, architecture: .amd64)
    }
}

@Test func explicitProductKeyAndMacHostLocalePresetAreValidated() throws {
    var options = WindowsSetupOptions()
    options.applyLocalePreset(.matchMacHost, hostLocale: Locale(identifier: "en_GB"), hostTimeZone: TimeZone(identifier: "Europe/London")!)
    #expect(options.uiLanguage == "en-GB")
    #expect(options.timeZone == "GMT Standard Time")
    options.productKeyPolicy = .explicitKey("vk7jg-nphtm-c97jm-9mpgt-3v66t")
    let file = try WindowsAnswerFileGenerator.generate(options: options, image: testImage)
    let xml = try document(file)
    #expect(try xml.nodes(forXPath: "//*[local-name()='ProductKey']/*[local-name()='Key']").first?.stringValue == "VK7JG-NPHTM-C97JM-9MPGT-3V66T")
    options.productKeyPolicy = .explicitKey("NOT-A-VALID-KEY")
    #expect(throws: WindowsSetupFailure.invalidProductKey) {
        try WindowsAnswerFileGenerator.generate(options: options, image: testImage)
    }
}

