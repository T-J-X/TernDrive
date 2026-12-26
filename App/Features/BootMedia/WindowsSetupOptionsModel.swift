import Foundation
import Observation
import WindowsSetupKit

enum WindowsSetupAccountMode: String, CaseIterable { case chooseDuringSetup, online, local }
enum WindowsSetupProductKeyMode: String, CaseIterable { case askDuringSetup, skipDuringSetup, explicitKey }

@MainActor @Observable
final class WindowsSetupOptionsModel: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    var isEnabled = false { didSet { if !isEnabled { clearCredentials() } } }
    private(set) var images: [WindowsSetupImage] = []
    var selectedImageIndex: Int?
    var localePreset: WindowsLocalePreset = .ukEnglish {
        didSet {
            if localePreset != .custom {
                options.applyLocalePreset(localePreset)
            }
        }
    }
    var options = WindowsSetupOptions()
    var accountMode: WindowsSetupAccountMode = .chooseDuringSetup
    var localUsername = ""
    var localFullName = ""
    var localAdministrator = true
    var localAllowEmptyPassword = false {
        didSet {
            if localAllowEmptyPassword {
                localPassword = ""
                passwordInputRejected = false
            }
        }
    }
    var localAutoLogon = false
    var localPasswordNeverExpires = false
    private(set) var localPassword = ""
    private(set) var passwordInputRejected = false
    private(set) var allowsBIOSInstallation = false
    var acceptsRecoverablePassword = false
    var productKeyMode: WindowsSetupProductKeyMode = .askDuringSetup
    var explicitProductKey = ""
    var eraseWindowsTarget = false
    var targetDiskIndex = "" { didSet { eraseConfirmation = "" } }
    var targetLayout: WindowsInstallLayout = .uefiGPT { didSet { eraseConfirmation = "" } }
    var eraseConfirmation = ""
    @ObservationIgnored private var mediaIdentity: String?

    nonisolated static func == (lhs: WindowsSetupOptionsModel, rhs: WindowsSetupOptionsModel) -> Bool { lhs === rhs }
    nonisolated var description: String { "WindowsSetupOptionsModel(contents redacted)" }
    nonisolated var debugDescription: String { description }

    func clearSource() {
        mediaIdentity = nil
        images = []
        selectedImageIndex = nil
        allowsBIOSInstallation = false
        eraseWindowsTarget = false
        targetDiskIndex = ""
        targetLayout = .uefiGPT
        clearCredentials()
    }

    /// Only the inspected ISO's actual edition list may populate this picker.
    func updateImages(_ values: [WindowsSetupImage], mediaIdentity: String, supportsBIOSBoot: Bool = false) {
        guard values != images || self.mediaIdentity != mediaIdentity || allowsBIOSInstallation != supportsBIOSBoot else { return }
        self.mediaIdentity = mediaIdentity
        allowsBIOSInstallation = supportsBIOSBoot
        if !supportsBIOSBoot { targetLayout = .uefiGPT }
        images = values
        selectedImageIndex = nil
        clearCredentials()
        eraseConfirmation = ""
    }

    func makeAnswerFile() throws -> WindowsAnswerFile? {
        guard isEnabled else { return nil }
        guard !images.isEmpty else { throw WindowsSetupFailure.invalidImage }
        let selectedImage: WindowsSetupImage?
        if let selectedImageIndex {
            let matches = images.filter { $0.index == selectedImageIndex }
            guard matches.count == 1, let image = matches.first else { throw WindowsSetupFailure.invalidImage }
            selectedImage = image
        } else {
            selectedImage = nil
        }
        var selected = options
        selected.automateEditionSelection = (selectedImage != nil)
        switch productKeyMode {
        case .askDuringSetup:
            selected.productKeyPolicy = .askDuringSetup
        case .skipDuringSetup:
            selected.productKeyPolicy = .skipDuringSetup
        case .explicitKey:
            selected.productKeyPolicy = .explicitKey(explicitProductKey)
        }
        switch accountMode {
        case .chooseDuringSetup: selected.account = .chooseDuringSetup
        case .online: selected.account = .onlineAccount
        case .local:
            if !localAllowEmptyPassword || !localPassword.isEmpty {
                guard acceptsRecoverablePassword else { throw WindowsSetupEditorFailure.passwordStorageNotAccepted }
            }
            guard !passwordInputRejected else { throw WindowsSetupFailure.invalidPassword }
            selected.account = .localAccount(
                username: localUsername,
                fullName: localFullName,
                administrator: localAdministrator,
                allowEmptyPassword: localAllowEmptyPassword,
                autoLogonCount: localAutoLogon ? 1 : 0,
                passwordNeverExpires: localPasswordNeverExpires
            )
        }
        if eraseWindowsTarget {
            guard selectedImage != nil else { throw WindowsSetupFailure.invalidImage }
            guard targetLayout == .uefiGPT || allowsBIOSInstallation else { throw WindowsSetupEditorFailure.biosBootUnavailable }
            guard !targetDiskIndex.isEmpty, targetDiskIndex.utf8.allSatisfy({ (48...57).contains($0) }),
                  let index = Int(targetDiskIndex) else { throw WindowsSetupFailure.invalidTargetDisk }
            selected.destination = .eraseReviewedDisk(try WindowsEraseTarget(diskIndex: index, layout: targetLayout,
                                                                             confirmation: eraseConfirmation))
        } else { selected.destination = .chooseDuringSetup }
        let credentials = accountMode == .local ? WindowsSetupCredentials(password: localPassword) : nil
        guard let architecture = selectedImage?.architecture ?? images.first?.architecture,
              selectedImage != nil || images.allSatisfy({ $0.architecture == architecture })
        else { throw WindowsSetupFailure.invalidImage }
        return try WindowsAnswerFileGenerator.generate(
            options: selected,
            image: selectedImage,
            architecture: architecture,
            credentials: credentials
        )
    }

    func setPassword(_ value: String) {
        guard value.utf16.count <= 127,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            passwordInputRejected = true
            return
        }
        localPassword = value
        passwordInputRejected = false
    }

    func clearCredentials() {
        localPassword = ""
        passwordInputRejected = false
        acceptsRecoverablePassword = false
        explicitProductKey = ""
    }

    #if os(macOS)
    static func message(for error: any Error) -> LocalizedStringResource {
        switch error {
        case WindowsSetupFailure.invalidImage: "Choose an edition from the inspected Windows ISO when automating disk partitioning, or verify that the ISO contains a recognized architecture."
        case WindowsSetupFailure.invalidLocale: "Use a locale such as en-GB or en-US for each language field."
        case WindowsSetupFailure.invalidKeyboard: "Use a Windows keyboard identifier such as 0809:00000809."
        case WindowsSetupFailure.invalidTimeZone: "Enter a Windows time-zone ID, such as GMT Standard Time."
        case WindowsSetupFailure.invalidComputerName: "Use a computer name of 1–15 letters, digits or hyphens, with at least one letter, or leave it empty."
        case WindowsSetupFailure.invalidAccount: "Choose a new local username of at most 20 characters, without Windows-reserved characters or a built-in account name."
        case WindowsSetupFailure.missingPassword, WindowsSetupFailure.invalidPassword: "Enter a local-account password of 1–127 characters without control characters, or enable a blank password."
        case WindowsSetupFailure.invalidProductKey: "Enter a 25-character Windows product key in XXXXX-XXXXX-XXXXX-XXXXX-XXXXX format."
        case WindowsSetupFailure.invalidTargetDisk: "Enter an explicit Windows target disk number between 0 and 127."
        case WindowsSetupFailure.eraseNotConfirmed: "Review the Windows target disk and type its exact ERASE DISK confirmation."
        case WindowsSetupFailure.incompatibleLayout: "Windows ARM64 requires the UEFI layout."
        case WindowsSetupEditorFailure.passwordStorageNotAccepted: "Acknowledge that the USB answer file contains a recoverable local-account password."
        case WindowsSetupEditorFailure.biosBootUnavailable: "This USB creation method supports UEFI boot only. Choose the UEFI installation layout."
        default: "These Windows setup options could not be encoded safely. Check the fields before creating the USB."
        }
    }
    #endif
}

enum WindowsSetupEditorFailure: Error { case passwordStorageNotAccepted, biosBootUnavailable }
