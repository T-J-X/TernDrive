import SwiftUI
import DiskDomain
import OperationContracts

struct HelperOperationsView: View {
    @Bindable var model: HelperOperations

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Disk Operations").font(.largeTitle).fontWeight(.semibold)
                    Text("Formatting erases the entire drive. To keep your files, use Existing Volumes.")
                        .foregroundStyle(.secondary)
                    Text("Eligible drives can be formatted as GPT/NTFS. Writable access requires a separate check after formatting. You cannot format a single partition here.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HelperObservationControls(model: model)
                if let selection = model.finderSelection {
                    FinderFormatScopeNotice(selection: selection)
                }
                if !model.receipts.isEmpty || model.recoveryUncertain {
                    HStack {
                        Text("Recorded Operations").font(.title2)
                    }
                    ForEach(model.receipts) { receipt in
                        HelperOperationReceiptView(receipt: receipt, model: model)
                    }
                }
                if model.hasUnresolvedOperation {
                    Text("Complete or reconcile the recorded operation before preparing another erase. A successful format is separate from a writable mount and safe removal.")
                        .foregroundStyle(.secondary)
                } else {
                    HelperTargetPicker(model: model)
                }
            }
            .padding(28)
            .frame(maxWidth: 840, alignment: .leading)
        }
        .navigationTitle("Disk Operations")
        .accessibilityIdentifier("helper-operations.screen")
    }
}

private struct FinderFormatScopeNotice: View {
    let selection: FinderVolumeSelection

    var body: some View {
        BentoCard(title: "Selected in Finder: \(selection.volume.volume?.label ?? selection.volume.displayName)",
                  subtitle: "Drive: \(selection.physicalDevice.displayName)",
                  systemImage: "exclamationmark.triangle",
                  badge: "Erase Scope Warning",
                  badgeStyle: .amber) {
            Text("Formatting as NTFS currently erases this entire drive and every volume on it. Review all affected contents before confirming. Opening this request has not changed the drive.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("finder-format.whole-drive-warning")
        }
        .accessibilityIdentifier("finder-format.scope")
    }
}

struct HelperObservationControls: View {
    let model: HelperOperations

    var body: some View {
        if let message = model.message {
            Label { Text(message).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle") }
                .accessibilityIdentifier("helper-operations.message")
        }
        if model.isBusy {
            ProgressView("Waiting for the helper…")
                .accessibilityIdentifier("helper-operations.progress")
            Text("Closing TernDrive does not interrupt a committed format or its mount worker. Open Disk Operations again to recover its recorded status.")
                .font(.callout).foregroundStyle(.secondary)
        }
        if !model.receipts.isEmpty || model.recoveryUncertain {
            Button("Refresh Status", systemImage: "arrow.clockwise", action: model.reconnect)
                .disabled(!model.canRefreshStatus)
                .accessibilityIdentifier("helper-operations.refresh-status")
        }
    }
}

struct HelperOperationPresentation: ViewModifier {
    @Bindable var model: HelperOperations

    func body(content: Content) -> some View {
        content
        .sheet(item: $model.presentedReview) { review in
            PreparedFormatReviewView(review: review, model: model)
        }
        .confirmationDialog("Eject the TernDrive Mount?", isPresented: $model.isShowingEjectConfirmation) {
                if let review = model.ejectConfirmation {
                    Button("Finish App Copies, Then Eject") { model.eject(review) }
                        .accessibilityIdentifier("helper-operations.confirm-eject")
                    Button("Cancel", role: .cancel) { model.isShowingEjectConfirmation = false }
                        .accessibilityIdentifier("helper-operations.cancel-eject")
                }
        } message: {
            Text("Finish copying in Finder first. TernDrive will wait for all of its own active copies, then normally unmount the volume, stop its worker, and eject the device. Busy media will be refused without forcing it.")
        }
    }
}

private struct HelperTargetPicker: View {
    @Bindable var model: HelperOperations

    var body: some View {
        BentoCard(title: "Prepare an NTFS Format",
                  subtitle: "Whole-device GPT/NTFS format through authenticated helper",
                  systemImage: "arrow.triangle.2.circlepath") {
            VStack(alignment: .leading, spacing: 14) {
                Text("Choose a physical device from the helper’s current device list. Selection in the inspection sidebar does not authorize an erase.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Refresh Device List", systemImage: "arrow.clockwise", action: model.refreshTargets)
                    .disabled(model.isBusy || model.isFixture)
                    .accessibilityIdentifier("helper-operations.refresh-devices")
                Picker("Device", selection: $model.selectedTargetID) {
                    Text("Choose a device").tag(Optional<UUID>.none)
                    ForEach(model.targets) { target in
                        Text("\(target.disk.displayName) — \(target.disk.identity.bsdName)").tag(Optional(target.id))
                    }
                }
                .disabled(model.isBusy)
                .accessibilityIdentifier("helper-operations.target")
                if let target = model.selectedTarget {
                    HelperTargetFacts(disk: target.disk)
                    if let restriction = target.restriction { Text(restriction).foregroundStyle(.secondary) }
                }
                LabeledContent("Format", value: "NTFS")
                LabeledContent("Scope", value: String(localized: "Whole device · GUID Partition Map"))
                TextField("Volume label", text: $model.label)
                    .disabled(model.isBusy)
                    .accessibilityIdentifier("helper-operations.label")
                if let labelIssue = model.labelIssue {
                    Text(labelIssue).foregroundStyle(.red)
                        .accessibilityIdentifier("helper-operations.label-error")
                }
                Text("All existing partitions and files on the chosen physical device will be erased. Quick formatting does not securely erase previous contents.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Prepare and Review…", action: model.prepare)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canPrepare)
                    .accessibilityIdentifier("helper-operations.prepare")
                Text("Stop any active TernDrive copy before preparing or confirming an erase. The helper independently repeats identity and protection checks at execution.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct HelperTargetFacts: View {
    let disk: DiskSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Hardware", value: disk.displayName)
            LabeledContent("Current locator") {
                Text(disk.identity.bsdName).accessibilityIdentifier("helper-operations.locator")
            }
            if let geometry = disk.geometry {
                LabeledContent("Device capacity") { Text(Int64(clamping: geometry.sizeBytes), format: .byteCount(style: .file)) }
                LabeledContent("Exact bytes") { Text(geometry.sizeBytes, format: .number.grouping(.never)) }
            }
            LabeledContent("Connection", value: disk.transport ?? String(localized: "Unknown"))
        }
        .textSelection(.enabled)
    }
}

private struct PreparedFormatReviewView: View {
    let review: HelperFormatReview
    @Bindable var model: HelperOperations
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Erase This Entire Device?").font(.title2).fontWeight(.semibold)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HelperTargetFacts(disk: review.target)
                    Divider()
                    Text("All Affected Contents").font(.headline)
                    ForEach(review.affected) { disk in
                        LabeledContent(disk.displayName, value: disk.volume?.filesystem.rawValue ?? disk.kind.rawValue)
                    }
                    if model.isJourneyFixture {
                        Text(review.affected.map { $0.identity.bsdName }.sorted().joined(separator: ", "))
                            .accessibilityIdentifier("fixture.journey-affected-locators")
                        Text(Set(review.affected.map(\.identity)) == Set(review.plan.affectedIdentities) &&
                             review.affected.allSatisfy { $0.identity.helperEpoch == review.plan.helperEpoch } &&
                             review.target.identity == review.plan.draft.target
                            ? "Reviewed scope matches exact helper identities" : "Reviewed helper scope mismatch")
                            .accessibilityIdentifier("fixture.journey-affected-identities")
                    }
                    Text("All listed contents and every partition on this device will be destroyed. This action cannot be undone.")
                    Divider()
                    LabeledContent("New label", value: review.plan.draft.label)
                    LabeledContent("Filesystem", value: "NTFS")
                    LabeledContent("Partition map", value: String(localized: "GUID Partition Map"))
                    ForEach(review.plan.wholeDiskLayout?.partitions ?? [], id: \.startBytes) { extent in
                        LabeledContent("New partition capacity") { Text(Int64(clamping: extent.lengthBytes), format: .byteCount(style: .file)) }
                    }
                    LabeledContent("Plan expires") { Text(review.plan.expiresAt, style: .relative) }
                    DisclosureGroup("Provider and Plan Details") {
                        VStack(alignment: .leading, spacing: 8) {
                            LabeledContent("Provider", value: review.plan.providerBuild.identifier)
                            LabeledContent("Version", value: review.plan.providerBuild.version)
                            Text(review.plan.providerBuild.digest).font(.caption).textSelection(.enabled)
                            Text(review.plan.digest).font(.caption).textSelection(.enabled)
                        }
                    }
                    Text("Automatic mounting after format applies only to this operation. Reconnecting never repeats the format. Automatic mounting of existing volumes has separate settings and safety checks.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("helper-operations.review-contents")
            Divider()
            PreparedFormatConfirmation(review: review, model: model)
            if model.isJourneyFixture {
                HStack {
                    Button("Simulate Competing Operation", action: model.simulateJourneyCompetition)
                        .accessibilityIdentifier("fixture.journey-competing-operation")
                    Button("Expire Fixture Plan", action: model.simulateJourneyReviewExpiry)
                        .accessibilityIdentifier("fixture.journey-expire-plan")
                }
                .controlSize(.small)
            }
            HStack {
                Button("Cancel") { model.invalidateReview(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                if model.isFixture {
                    Button("Simulate Device Change", action: model.discoveryBecameUncertain)
                        .accessibilityIdentifier("helper-operations.simulate-change")
                }
                Spacer()
                Button("Erase Entire Device", role: .destructive, action: model.commitReviewedPlan)
                    .disabled(!model.canCommit)
                    .accessibilityIdentifier("helper-operations.commit")
            }
        }
        .padding(24)
        .frame(minWidth: 540, idealWidth: 620, maxWidth: 680, minHeight: 540, idealHeight: 640)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("helper-operations.review")
    }
}

private struct PreparedFormatConfirmation: View {
    let review: HelperFormatReview
    @Bindable var model: HelperOperations

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Mount writable after formatting", isOn: Binding(
                get: { model.review?.mountAfterFormatting ?? review.mountAfterFormatting },
                set: model.setReviewedMountAfterFormatting))
                .accessibilityIdentifier("helper-operations.auto-mount")
            Text("Type the hardware name exactly to confirm: \(review.target.displayName)")
            TextField("Hardware name", text: $model.confirmation)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("helper-operations.confirm-name")
            Text("macOS will request authorization after confirmation. Writing becomes available only after the helper verifies the format and the writable mount.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct HelperOperationReceiptView: View {
    let receipt: SavedHelperOperation
    let model: HelperOperations

    var body: some View {
        let state = HelperOperationReceiptState(phase: receipt.status?.phase,
            rejectedBeforeAdmission: receipt.rejectedBeforeAdmission != nil,
            planID: receipt.id, safeToRemovePlanID: model.safeToRemovePlanID)
        let summary = Self.summary(for: state)
        BentoCard(title: receipt.plan.draft.label,
                  subtitle: receipt.plan.createdAt.formatted(date: .abbreviated, time: .shortened),
                  systemImage: "externaldrive",
                  badge: String(localized: summary.badge),
                  badgeStyle: summary.style) {
            VStack(alignment: .leading, spacing: 12) {
                if let target = receipt.target { HelperTargetFacts(disk: target) }
                Text(summary.title)
                    .font(.headline)
                    .accessibilityIdentifier("helper-operations.result")
                Text(summary.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let mount = receipt.status?.mount {
                    LabeledContent("Observed mount point", value: mount.mountPath)
                        .textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    Button("Mount Writable") { model.mount(receipt) }
                        .disabled(!model.canMount(receipt))
                        .accessibilityIdentifier("helper-operations.mount")
                    Button("Copy Files…", systemImage: "doc.on.doc") { model.chooseSourcesForCopy(receipt.id) }
                        .disabled(!model.canCopy(receipt))
                        .accessibilityIdentifier("helper-operations.copy")
                    Button("Open in Finder", systemImage: "folder") { model.openInFinder(receipt.id) }
                        .disabled(!model.canOpenFinder(receipt))
                        .accessibilityIdentifier("helper-operations.finder")
                    Button("Eject…", systemImage: "eject") { model.reviewEject(receipt) }
                        .disabled(!model.canEject(receipt))
                        .accessibilityIdentifier("helper-operations.eject")
                }
                .controlSize(.small)
                if receipt.status?.phase == .outcomeUnknown || receipt.status?.phase == .failedAfterMutation || receipt.status?.phase == .unmountedOwned {
                    Button("Check for External Removal") { model.reconcile(receipt) }
                        .disabled(!model.canReconcile(receipt))
                        .accessibilityIdentifier("helper-operations.reconcile")
                    Text("If the device was already removed outside TernDrive, the helper can release its resources only after verifying that its worker, mount, and original device are gone. This does not confirm a clean eject.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if case .recorded(.mountedWritable) = state {
                    Text("Use TernDrive to eject this owned mount after Finder copying finishes. NTFS filenames must be Windows-compatible; trailing spaces or periods and reserved characters are refused.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The menu bar shows the last recorded phase without a live eject confirmation.
    static func title(for phase: HelperOperationPhase?) -> LocalizedStringResource {
        summary(for: phase.map(HelperOperationReceiptState.recorded) ?? .noReply).title
    }

    private typealias Summary = (badge: LocalizedStringResource, style: StatusBadgeStyle,
                                 title: LocalizedStringResource, detail: LocalizedStringResource)

    private static func summary(for state: HelperOperationReceiptState) -> Summary {
        let active: LocalizedStringResource = "The helper owns this operation. Progress shows the last confirmed stage."
        let beforeErase: LocalizedStringResource = "The helper recorded that formatting had not crossed its destructive boundary."
        let uncertain: LocalizedStringResource = "The device may be partially changed or a worker may remain. Do not repeat the operation automatically or assume the device is safe to remove."
        let ejected: LocalizedStringResource = "The helper recorded completed normal unmount, worker exit, and device eject. A historical result does not describe a later reconnection."
        return switch state {
        case .refused:
            ("Refused", .red, "Erase Request Refused",
             "This request stopped before the helper admitted an erase. Refresh the device list and review a new plan before trying again.")
        case .noReply:
            ("Unknown", .amber, "Operation Outcome Unknown",
             "The request may have reached the helper. A saved intent never authorizes repeating the erase.")
        case .safeToRemove:
            ("Ejected", .neutral, "Safe to remove", ejected)
        case .recorded(.accepted):
            ("Accepted", .blue, "Format Accepted", active)
        case .recorded(.unmounting):
            ("Unmounting", .blue, "Unmounting Existing Volumes", active)
        case .recorded(.readyToMutate):
            ("Preparing", .blue, "Preparing to Erase", active)
        case .recorded(.mutating):
            ("Formatting", .blue, "Formatting", active)
        case .recorded(.verifying):
            ("Verifying", .blue, "Verifying the Format", active)
        case .recorded(.cancellationPending):
            ("Cancel requested", .amber, "Cancellation Pending",
             "Keep the device connected until the helper confirms the outcome.")
        case .recorded(.mountingWritable):
            ("Mounting", .blue, "Mounting Writable", active)
        case .recorded(.mountedWritable):
            ("Mount recorded", .neutral, "Mounted Writable",
             "The helper observed a writable mount for your user account. Open in Finder checks the mount again before opening it.")
        case .recorded(.unmountingOwned):
            ("Unmounting", .blue, "Unmounting and Ejecting", active)
        case .recorded(.unmountedOwned):
            ("Unmounted", .amber, "Owned Mount Unmounted",
             "Unmounting alone does not establish that the whole device is safe to remove.")
        case .recorded(.ejectedOwned):
            ("Eject recorded", .neutral, "Previously Ejected", ejected)
        case .recorded(.reconcilingOwned):
            ("Reconciling", .blue, "Checking External Removal", active)
        case .recorded(.externallyRemoved):
            ("External removal", .amber, "Removed Externally",
             "The helper verified that its original device, mount, and worker are gone and released its resources. It did not perform or confirm a clean eject, and copied files have not been verified.")
        case .recorded(.succeeded):
            ("Format verified", .blue, "Formatted and Verified",
             "The helper verified the format. Request a writable mount before copying files.")
        case .recorded(.cancelledBeforeMutation):
            ("Cancelled", .neutral, "Cancelled Before Erase", beforeErase)
        case .recorded(.failedBeforeMutation):
            ("Stopped", .red, "Stopped Before Erase", beforeErase)
        case .recorded(.failedAfterMutation):
            ("Erase interrupted", .red, "Stopped After Erase Began", uncertain)
        case .recorded(.outcomeUnknown):
            ("Unknown", .amber, "Operation Outcome Unknown", uncertain)
        }
    }
}
