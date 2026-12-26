import DiskDomain
import SwiftUI

struct DriveHealthWorkspace: View {
    @Bindable var catalog: ToolDeviceCatalog
    let model: DriveHealthModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("External Drive", selection: $catalog.selectedIdentity) {
                        Text("Choose a drive").tag(nil as DiskIdentity?)
                        ForEach(catalog.devices) { disk in
                            Text("\(disk.displayName) · \(disk.identity.bsdName)").tag(Optional(disk.identity))
                        }
                    }
                    .disabled(catalog.isRefreshing || model.blocksDiskOperations || model.isInspecting)
                    .accessibilityIdentifier("health.drive-picker")
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task { await catalog.refresh() }
                    }
                    .disabled(catalog.isRefreshing || model.blocksDiskOperations || model.isInspecting)
                    .accessibilityIdentifier("health.refresh-devices")
                }
                Text("Drive Health reads the selected device’s reported information. Some USB bridges and drives do not expose SMART data.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(20)
            Divider()
            DriveHealthView(model: model, target: catalog.selectedDevice?.identity,
                displayName: catalog.selectedDevice?.displayName ?? String(localized: "External Drive"),
                unavailableReason: catalog.unavailableReason)
        }
        .task { await catalog.refresh() }
        .navigationTitle("Drive Health")
    }
}
