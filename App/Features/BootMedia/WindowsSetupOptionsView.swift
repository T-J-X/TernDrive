import SwiftUI
import WindowsSetupKit

struct WindowsSetupOptionsView: View {
    @Bindable var model: WindowsSetupOptionsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle("Customize Windows Setup", isOn: $model.isEnabled)
                .accessibilityIdentifier("bootMedia.windowsSetup.enabled")
            if model.isEnabled {
                Text("These choices create Autounattend.xml on the USB. Windows destination selection stays manual unless you explicitly enable the advanced erase option.")
                    .foregroundStyle(.secondary)
                WindowsSetupRegionalOptions(model: model)
                WindowsSetupAccountOptions(model: model)
                WindowsSetupInstallationOptions(model: model)
                WindowsSetupCompatibilityOptions(model: model)
            }
        }
        .accessibilityIdentifier("bootMedia.windowsSetup.options")
    }
}

private struct WindowsSetupRegionalOptions: View {
    @Bindable var model: WindowsSetupOptionsModel
    var body: some View {
        GroupBox("Edition, language and region") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Windows edition", selection: $model.selectedImageIndex) {
                    Text("Choose edition during Windows Setup").tag(Int?.none)
                    ForEach(model.images) { image in
                        Text("\(image.name) · \(image.architecture.rawValue)").tag(Optional(image.index))
                    }
                }
                Picker("Regional preset", selection: $model.localePreset) {
                    ForEach(WindowsLocalePreset.allCases, id: \.self) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                TextField("Setup language", text: $model.options.uiLanguage, prompt: Text("en-GB"))
                TextField("System locale", text: $model.options.systemLocale)
                TextField("User locale", text: $model.options.userLocale)
                TextField("Keyboard identifier", text: $model.options.inputLocale, prompt: Text("0809:00000809"))
                TextField("Windows time-zone ID", text: $model.options.timeZone, prompt: Text("GMT Standard Time"))
                TextField("Computer name", text: $model.options.computerName, prompt: Text("Leave empty for Windows default"))
                Text("Choose languages included in this Windows image. UK keyboard: 0809:00000809; US keyboard: 0409:00000409. Windows time-zone IDs differ from macOS region names.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(8)
        }
    }
}

private struct WindowsSetupAccountOptions: View {
    @Bindable var model: WindowsSetupOptionsModel
    var body: some View {
        GroupBox("Account and first-run setup") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Account", selection: $model.accountMode) {
                    Text("Choose during Windows setup").tag(WindowsSetupAccountMode.chooseDuringSetup)
                    Text("Microsoft account sign-in").tag(WindowsSetupAccountMode.online)
                    Text("Create a local account").tag(WindowsSetupAccountMode.local)
                }
                if model.accountMode == .local {
                    TextField("Local username", text: $model.localUsername)
                    TextField("Full name (optional)", text: $model.localFullName)
                    Toggle("Allow blank password", isOn: $model.localAllowEmptyPassword)
                    if !model.localAllowEmptyPassword {
                        SecureField("Local-account password", text: Binding(get: { model.localPassword }, set: model.setPassword))
                        if model.passwordInputRejected {
                            Text("The password entry was rejected. Use at most 127 characters without control characters.")
                                .font(.caption).foregroundStyle(.red)
                        }
                        Toggle("I understand this password will be readable from the USB answer file", isOn: $model.acceptsRecoverablePassword)
                        Text("The answer file contains the password in recoverable form. Use a setup-only password, keep the USB private, and remove the answer file after installation. Encoding a password would not encrypt it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Administrator account", isOn: $model.localAdministrator)
                    Toggle("Auto-logon on first boot", isOn: $model.localAutoLogon)
                    Toggle("Set password to never expire", isOn: $model.localPasswordNeverExpires)
                } else if model.accountMode == .online {
                    Text("Microsoft account sign-in remains interactive and may require internet access.").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Accept Windows license terms during setup", isOn: $model.options.acceptLicenseTerms)
                Picker("Product key", selection: $model.productKeyMode) {
                    Text("Ask during Windows setup").tag(WindowsSetupProductKeyMode.askDuringSetup)
                    Text("Skip product-key entry; activate later").tag(WindowsSetupProductKeyMode.skipDuringSetup)
                    Text("Enter a 25-character product key").tag(WindowsSetupProductKeyMode.explicitKey)
                }
                if model.productKeyMode == .explicitKey {
                    TextField("Product key", text: $model.explicitProductKey, prompt: Text("XXXXX-XXXXX-XXXXX-XXXXX-XXXXX"))
                        .font(.body.monospaced())
                }
                Toggle("Hide wireless setup during first-run setup", isOn: $model.options.hideWirelessSetup)
                Picker("Express settings", selection: $model.options.privacy) {
                    Text("Choose during Windows setup").tag(WindowsPrivacyChoice.chooseDuringSetup)
                    Text("Use recommended settings").tag(WindowsPrivacyChoice.recommended)
                    Text("Turn off express settings").tag(WindowsPrivacyChoice.noExpressSettings)
                }
                Text("Windows editions and releases can show additional first-run prompts. These choices do not disable every diagnostic-data setting.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(8)
        }
        .onChange(of: model.accountMode) { _, newValue in
            if newValue != .local { model.clearCredentials() }
        }
    }
}

private struct WindowsSetupInstallationOptions: View {
    @Bindable var model: WindowsSetupOptionsModel
    var body: some View {
        DisclosureGroup("Advanced: erase a Windows installation target") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Erase a specified disk automatically when Windows Setup starts", isOn: $model.eraseWindowsTarget)
                if model.eraseWindowsTarget {
                    Text("This controls the destination disk on the PC where you boot this USB. Windows disk numbers can change between machines or connections. The selected disk will lose all partitions and data without another destination prompt.")
                        .foregroundStyle(.red)
                    TextField("Windows target disk number", text: $model.targetDiskIndex, prompt: Text("No default"))
                    Picker("PC firmware and disk layout", selection: $model.targetLayout) {
                        Text("UEFI · GPT").tag(WindowsInstallLayout.uefiGPT)
                        if model.allowsBIOSInstallation { Text("Legacy BIOS · MBR").tag(WindowsInstallLayout.biosMBR) }
                    }
                    TextField("Type ERASE DISK followed by that disk number", text: $model.eraseConfirmation,
                              prompt: Text("ERASE DISK <number>"))
                } else {
                    Text("You will select the installation destination in Windows Setup.").foregroundStyle(.secondary)
                }
            }.padding(.vertical, 8)
        }
    }
}

private struct WindowsSetupCompatibilityOptions: View {
    @Bindable var model: WindowsSetupOptionsModel
    var body: some View {
        DisclosureGroup("Optional compatibility changes") {
            VStack(alignment: .leading, spacing: 10) {
                Text("All changes are off by default. Hardware-check overrides are unsupported by Microsoft and can stop working in later Windows releases; they do not make unsupported hardware supported.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Skip TPM check", isOn: $model.options.compatibility.bypassTPM)
                Toggle("Skip Secure Boot check", isOn: $model.options.compatibility.bypassSecureBoot)
                Toggle("Skip memory check", isOn: $model.options.compatibility.bypassRAM)
                Toggle("Skip storage-size check", isOn: $model.options.compatibility.bypassStorage)
                Toggle("Skip CPU check", isOn: $model.options.compatibility.bypassCPU)
                Toggle("Prevent automatic device encryption", isOn: $model.options.compatibility.preventAutomaticDeviceEncryption)
                Text("Preventing automatic encryption leaves the installed drive unencrypted unless you enable encryption later. This setting is applied to the installed Windows registry during setup.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 8)
        }
    }
}
