import BitLockerAccess
import DiskDomain
import SwiftUI

struct BitLockerUnlockView: View {
    @Bindable var model: BitLockerUnlockModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Unlock BitLocker", systemImage: "lock.open").font(.largeTitle)
                    Text("Open a supported encrypted Windows volume read-only with its password or recovery password. Files can be read in Finder; the encrypted volume remains read-only.")
                        .foregroundStyle(.secondary)
                    Text(model.availabilityMessage).font(.callout)
                        .accessibilityIdentifier("bitlocker.availability")
                }
                BitLockerCredentialForm(model: model)
                if model.isBusy { ProgressView("Checking the recorded request…") }
                if let message = model.message { Text(message).foregroundStyle(.secondary) }
                if !model.receipts.isEmpty {
                    Text("Recorded Unlocks").font(.headline)
                    ForEach(model.receipts) { receipt in
                        BitLockerReceiptRow(receipt: receipt, model: model)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .navigationTitle("Unlock BitLocker")
        .accessibilityIdentifier("bitlocker.view")
        .confirmationDialog("Eject the Whole Device?", isPresented: Binding(
            get: { model.ejectConfirmation != nil }, set: { if !$0 { model.ejectConfirmation = nil } }),
            presenting: model.ejectConfirmation) { id in
                Button("Eject Device", role: .destructive) { model.eject(id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Every volume on this device will be unmounted normally before the whole device is ejected. Busy volumes will refuse eject.")
            }
    }
}

private struct BitLockerCredentialForm: View {
    @Bindable var model: BitLockerUnlockModel
    @State private var credentialKind = BitLockerCredentialKind.password
    @State private var credentialText = ""
    @State private var validationMessage: LocalizedStringResource?

    var body: some View {
        GroupBox("Read-only access") {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Picker("Encrypted Volume", selection: $model.selectedIdentity) {
                        Text("Choose an eligible BitLocker volume").tag(nil as DiskIdentity?)
                        ForEach(model.targets) { target in
                            Text("\(target.displayName) · \(target.identity.bsdName)").tag(Optional(target.identity))
                        }
                    }
                    .disabled(model.isBusy || model.isRefreshing)
                    Button("Refresh", systemImage: "arrow.clockwise", action: model.refresh)
                        .disabled(model.isBusy || model.isRefreshing)
                        .accessibilityIdentifier("bitlocker.refresh")
                }
                Picker("Unlock With", selection: $credentialKind) {
                    Text("Password").tag(BitLockerCredentialKind.password)
                    Text("Recovery Password").tag(BitLockerCredentialKind.recoveryPassword)
                }
                .disabled(model.isBusy)
                SecureField(credentialKind == .password ? "BitLocker password" : "48-digit recovery password", text: $credentialText)
                    .disabled(!model.canEnterCredential)
                    .accessibilityIdentifier("bitlocker.credential")
                    .onSubmit(submit)
                Text("Credentials are sent only for this unlock attempt. They are not saved in preferences or operation receipts.")
                    .font(.caption).foregroundStyle(.secondary)
                if let validationMessage { Text(validationMessage).foregroundStyle(.red) }
                Button("Unlock Read-Only", systemImage: "lock.open", action: submit)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canUnlock || credentialText.isEmpty)
                    .accessibilityIdentifier("bitlocker.unlock")
            }
            .padding(8)
        }
        .onChange(of: model.selectedIdentity) { _, _ in clearCredential() }
        .onChange(of: credentialKind) { _, _ in clearCredential() }
        .onChange(of: model.canEnterCredential) { _, available in if !available { clearCredential() } }
        .onChange(of: credentialText) { _, value in
            if value.utf8.count > 1024 {
                credentialText = ""
                validationMessage = "The credential is too long. Enter at most 1,024 UTF-8 bytes."
            }
        }
        .onDisappear(perform: clearCredential)
    }

    private func clearCredential() {
        credentialText = ""
        validationMessage = nil
    }

    private func submit() {
        guard model.canUnlock else { clearCredential(); return }
        do {
            let credential = try BitLockerCredential(kind: credentialKind, text: credentialText)
            clearCredential()
            model.unlock(credential: credential)
        } catch {
            credentialText = ""
            validationMessage = BitLockerUnlockModel.message(for: error)
        }
    }
}

private struct BitLockerReceiptRow: View {
    let receipt: SavedBitLockerUnlock
    let model: BitLockerUnlockModel

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Label(receipt.displayName, systemImage: "externaldrive.badge.lock").font(.headline)
                Text(receipt.refusedBeforeAdmission ? "Request refused before admission" : BitLockerUnlockModel.title(receipt.status?.phase))
                if let failure = receipt.status?.failure { Text(BitLockerUnlockModel.message(for: failure)).foregroundStyle(.secondary) }
                HStack {
                    Button("Open in Finder", systemImage: "folder") { model.openInFinder(receipt.id) }
                        .disabled(!model.canOpen(receipt))
                    Button("Unmount", systemImage: "eject") { model.unmount(receipt.id) }
                        .disabled(!model.canUnmount(receipt))
                    Button("Eject Device…", systemImage: "eject.fill") { model.ejectConfirmation = receipt.id }
                        .disabled(!model.canEject(receipt))
                }
                Text("Unmount completion is separate from safe removal. Eject the whole device before disconnecting it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }
}
