import DiskDiscovery
import DiskDomain
import Foundation
import Observation
import SwiftUI

enum VolumeOperationKind {
    case mountReadOnly, mountWritable, unmount

    var title: LocalizedStringResource {
        switch self {
        case .mountReadOnly: "Mount Read-only"
        case .mountWritable: "Mount Writable"
        case .unmount: "Unmount Volume"
        }
    }
}

enum VolumeOperationOutcome {
    case mounted(MountIdentity), unmounted, refused(String), failed(String), cancelled, unknown(String)

    init(_ result: DiskMountResult) {
        switch result {
        case .mounted(let identity): self = .mounted(identity)
        case .refused(let reason): self = .refused(reason)
        case .failed(let reason): self = .failed(reason)
        case .cancelledBeforeRequest: self = .cancelled
        case .outcomeUnknown(let reason): self = .unknown(reason)
        }
    }

    init(_ result: DiskUnmountResult) {
        switch result {
        case .unmounted: self = .unmounted
        case .refused(let reason): self = .refused(reason)
        case .failed(let reason): self = .failed(reason)
        case .cancelledBeforeRequest: self = .cancelled
        case .outcomeUnknown(let reason): self = .unknown(reason)
        }
    }
}

@MainActor
@Observable
final class VolumeOperationModel: Identifiable, Equatable {
    let id = UUID()
    let volume: VolumePresentation
    let kind: VolumeOperationKind
    var hasActiveCopy: Bool { activeCopyCheck() }
    private(set) var isRunning = false
    private(set) var result: VolumeOperationOutcome?
    @ObservationIgnored private let activeCopyCheck: @MainActor () -> Bool
    @ObservationIgnored private let action: @MainActor () async -> VolumeOperationOutcome
    @ObservationIgnored private var task: Task<Void, Never>?

    init(volume: VolumePresentation, kind: VolumeOperationKind, hasActiveCopy: @escaping @MainActor () -> Bool,
         action: @escaping @MainActor () async -> VolumeOperationOutcome) {
        self.volume = volume
        self.kind = kind
        activeCopyCheck = hasActiveCopy
        self.action = action
    }

    nonisolated static func == (lhs: VolumeOperationModel, rhs: VolumeOperationModel) -> Bool { lhs === rhs }

    func perform() {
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

struct VolumeOperationView: View {
    let model: VolumeOperationModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(model.kind.title).font(.title2).fontWeight(.semibold)
            LabeledContent("Volume", value: model.volume.name)
            LabeledContent("Filesystem", value: model.volume.filesystem)
            Text(model.kind == .unmount
                 ? "Only this volume will be unmounted. Other volumes on the device remain connected. Busy files cause a refusal; the app never forces unmount."
                 : "macOS will select the mount location. The app verifies the observed access mode before reporting success. To change access mode, unmount first.")
            if model.hasActiveCopy {
                Text("The copy to this volume will be cancelled at a safe boundary first. Completed files remain and source files are preserved.")
            }
            if model.isRunning {
                ProgressView("Waiting for macOS…")
                Text("Keep the device connected until the request finishes.").foregroundStyle(.secondary)
            }
            if let result = model.result { VolumeOperationResultView(result: result) }
            HStack {
                Spacer()
                Button(model.result == nil ? "Cancel" : "Close") { dismiss() }
                    .disabled(model.isRunning)
                    .keyboardShortcut(.cancelAction)
                if model.result == nil {
                    Button(action: model.perform) { Text(model.kind.title) }
                        .disabled(model.isRunning)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("volume-operation.confirm")
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        .interactiveDismissDisabled(model.isRunning)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("volume-operation.review")
    }
}

private struct VolumeOperationResultView: View {
    let result: VolumeOperationOutcome

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch result {
            case .mounted(let mount):
                Label(mount.accessMode == .readWrite ? "Mounted Writable" : "Mounted Read-only", systemImage: "checkmark.circle")
                Text(mount.mountPath).textSelection(.enabled)
            case .unmounted:
                Label("Volume Unmounted", systemImage: "checkmark.circle")
                Text("The device is still connected. Eject the whole device before removing it.")
            case .refused(let reason):
                Label("Request Unavailable", systemImage: "exclamationmark.triangle")
                Text(reason)
            case .failed(let reason):
                Label("Request Failed", systemImage: "exclamationmark.triangle")
                Text(reason)
            case .cancelled:
                Text("The request was cancelled before it reached macOS.")
            case .unknown(let reason):
                Label("Outcome Unknown", systemImage: "exclamationmark.triangle")
                Text(reason)
                Text("Keep the device connected. Further mount changes wait for the pending macOS request to finish.")
            }
        }
        .textSelection(.enabled)
    }
}
