import DiskDiscovery
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class EjectReviewModel: Identifiable, Equatable {
    let id = UUID()
    let device: DevicePresentation
    var hasActiveCopy: Bool { activeCopyCheck() }
    private(set) var isRunning = false
    private(set) var result: DiskEjectResult?
    @ObservationIgnored private let action: @MainActor () async -> DiskEjectResult
    @ObservationIgnored private let activeCopyCheck: @MainActor () -> Bool
    @ObservationIgnored private var task: Task<Void, Never>?

    init(device: DevicePresentation, hasActiveCopy: @escaping @MainActor () -> Bool, action: @escaping @MainActor () async -> DiskEjectResult) {
        self.device = device
        activeCopyCheck = hasActiveCopy
        self.action = action
    }

    nonisolated static func == (lhs: EjectReviewModel, rhs: EjectReviewModel) -> Bool { lhs === rhs }

    func eject() {
        guard !isRunning, result == nil else { return }
        isRunning = true
        task = Task { [weak self] in
            guard let self else { return }
            result = await action()
            isRunning = false
            task = nil
        }
    }

    func waitForCompletion() async { await task?.value }
}

struct EjectReviewView: View {
    let model: EjectReviewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("Eject Device", systemImage: "eject.circle")
                .font(.title2).fontWeight(.semibold)
            Text(model.device.name).font(.headline)
            Text(model.device.locator).foregroundStyle(.secondary)
            Text("Every volume on this physical device will be unmounted normally. Close files in other apps first; busy volumes will not be forcibly unmounted.")
            if model.hasActiveCopy {
                Text("The active copy will be cancelled at a safe boundary before eject begins. Completed files remain and source files are preserved.")
            }
            if !model.device.volumes.isEmpty {
                GroupBox("Affected Volumes") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.device.volumes) { volume in
                            Label(volume.name, systemImage: "externaldrive")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
            }
            if model.isRunning {
                ProgressView("Finishing copies and asking macOS to eject…")
                Text("Keep the device connected until macOS confirms the result.")
                    .foregroundStyle(.secondary)
            }
            if let result = model.result { EjectResultView(result: result) }
            HStack {
                Spacer()
                Button(model.result == nil ? "Cancel" : "Close") { dismiss() }
                    .disabled(model.isRunning)
                    .keyboardShortcut(.cancelAction)
                if model.result == nil {
                    Button(model.hasActiveCopy ? "Cancel Copy and Eject" : "Eject Device", action: model.eject)
                        .disabled(model.isRunning)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("eject.confirm")
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        .interactiveDismissDisabled(model.isRunning)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("eject.review")
    }
}

private struct EjectResultView: View {
    let result: DiskEjectResult

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch result {
            case .ejected:
                Label("Safe to remove", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityIdentifier("eject.safe-to-remove")
                Text("macOS confirmed that the device was ejected.")
            case .refused(let reason):
                Label("Eject Unavailable", systemImage: "exclamationmark.triangle")
                Text(reason)
            case .failedUnmount(let reason):
                Label("Could Not Unmount", systemImage: "exclamationmark.triangle")
                Text(reason)
                Text("Close files on the device in other apps, then start a new eject request.")
            case .failedEject(let reason):
                Label("Unmounted; Eject Not Confirmed", systemImage: "exclamationmark.triangle")
                Text(reason)
                Text("Keep the device connected and inspect its current state before retrying.")
            case .cancelledBeforeUnmount:
                Text("Eject was cancelled before unmount. Keep the device connected.")
            case .cancelledAfterUnmount:
                Text("Eject was cancelled after unmount. Ejection is not confirmed; keep the device connected.")
            case .outcomeUnknown(let reason):
                Label("Eject Outcome Unknown", systemImage: "exclamationmark.triangle")
                Text(reason)
                Text("Keep the device connected. New copies remain blocked because the macOS request may still complete.")
            }
        }
        .textSelection(.enabled)
    }
}
