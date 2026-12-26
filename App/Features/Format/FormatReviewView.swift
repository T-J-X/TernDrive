import Foundation
import Observation
import SwiftUI

enum DraftFilesystem: String, CaseIterable, Identifiable {
    case ntfs = "NTFS"
    case exfat = "exFAT"
    case fat32 = "FAT32"
    case apfs = "APFS"
    case hfs = "Mac OS Extended"
    var id: Self { self }
}

@MainActor
@Observable
final class FormatReviewModel: Identifiable, Equatable {
    let id = UUID()
    let device: DevicePresentation
    let selectedVolume: VolumePresentation?
    var filesystem = DraftFilesystem.exfat
    var label = "Untitled"

    init(device: DevicePresentation, selectedVolume: VolumePresentation?) {
        self.device = device
        self.selectedVolume = selectedVolume
    }
    nonisolated static func == (lhs: FormatReviewModel, rhs: FormatReviewModel) -> Bool { lhs === rhs }
}

struct FormatReviewView: View {
    @Bindable var model: FormatReviewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Pinned Header
            FormatReviewHeader()
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 14)

            Divider()

            // Scrollable Body
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    BentoCard(title: "Target Scope", subtitle: model.selectedVolume == nil ? "Whole Device Format" : "Partition Reformat", systemImage: "externaldrive") {
                        VStack(alignment: .leading, spacing: 8) {
                            LabeledContent("Device", value: model.device.name)
                            LabeledContent("Current locator", value: model.device.locator)
                            if let volume = model.selectedVolume {
                                LabeledContent("Selected volume", value: volume.name)
                                LabeledContent("Requested scope", value: String(localized: "Existing partition only"))
                                Text("Partition eligibility is unverified. APFS container editing and changes to sibling partitions are unavailable.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                LabeledContent("Requested scope", value: String(localized: "Whole device"))
                                LabeledContent("Partition scheme", value: String(localized: "GUID Partition Map"))
                            }
                        }
                    }

                    BentoCard(title: "Draft Options", subtitle: "Desired filesystem and volume label", systemImage: "slider.horizontal.3") {
                        VStack(alignment: .leading, spacing: 12) {
                            Picker("Filesystem", selection: $model.filesystem) {
                                ForEach(DraftFilesystem.allCases) { filesystem in
                                    Text(filesystem.rawValue).tag(filesystem)
                                }
                            }
                            .accessibilityIdentifier("format.filesystem")

                            TextField("Volume name", text: $model.label)
                                .textFieldStyle(.roundedBorder)
                                .accessibilityIdentifier("format.label")
                        }
                    }

                    BentoCard(title: "Affected Contents", subtitle: "Volumes on this device", systemImage: "exclamationmark.triangle", badge: "Data Loss Warning", badgeStyle: .red) {
                        VStack(alignment: .leading, spacing: 10) {
                            if model.device.volumes.isEmpty {
                                Text("Existing contents are unknown. Unknown does not mean empty.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(model.selectedVolume.map { [$0] } ?? model.device.volumes) { volume in
                                HStack {
                                    Text(volume.name)
                                        .fontWeight(.medium)
                                    Spacer()
                                    Text(volume.filesystem)
                                        .foregroundStyle(.secondary)
                                }
                                .font(.subheadline)
                            }

                            Text(model.selectedVolume == nil
                                 ? "A whole-device erase destroys all existing volumes and data on the selected device. Quick formatting does not securely erase prior data."
                                 : "A partition reformat destroys the selected partition’s contents while preserving its siblings and partition-map geometry. Quick formatting does not securely erase prior data.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    FormatDraftNotice()
                }
                .padding(24)
            }

            Divider()

            // Pinned Action Footer
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("format.close")
                Button(model.selectedVolume == nil ? "Erase Device…" : "Reformat Partition…") {}
                    .buttonStyle(.borderedProminent)
                    .disabled(true)
                    .accessibilityIdentifier("format.erase")
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(.regularMaterial)
        }
        .frame(minWidth: 500, idealWidth: 560, maxWidth: 620, minHeight: 400, idealHeight: 500, maxHeight: 560)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("format.review")
    }
}

private struct FormatReviewHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Review Format Draft").font(.title2).fontWeight(.semibold)
            Text("Review your intended format before local setup is complete.")
                .foregroundStyle(.secondary)
        }
    }
}

private struct FormatDraftNotice: View {
    var body: some View {
        Label {
            Text("This is a draft, not an authorized format plan. The helper must independently validate the target, affected contents, provider, and options before confirmation becomes available.")
        } icon: {
            Image(systemName: "lock.shield")
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("format.unavailable-reason")
    }
}
