import Foundation
import Observation
import RecoveryKit

/// One reviewed copy of an image, shared by analysis, confirmation and repair.
/// Each new inspection invalidates any earlier confirmation, including for the same URL.
@MainActor @Observable
final class PartitionReviewModel {
    struct Confirmation: Identifiable, Sendable {
        let id: UUID
        let image: URL
        fileprivate let analysis: PartitionDoctor.GPTAnalysis
    }

    private(set) var image: URL?
    private(set) var selectedSource: RecoveryImageSelection?
    private(set) var analysis: PartitionDoctor.GPTAnalysis?
    private(set) var isAnalyzing = false
    private(set) var isRepairing = false
    private(set) var message: String?
    private(set) var hasError = false
    private var needsRecheck = false
    private var reviewID: UUID?
    private var accepting: Bool
    typealias ReadOnlyInspection = @Sendable (URL) async throws -> (RecoveryImageSelection?, PartitionDoctor.GPTAnalysis?)
    @ObservationIgnored private let readOnlyInspection: ReadOnlyInspection?
    @ObservationIgnored private var worker: Task<Void, Never>?

    init(isFixture: Bool) {
        accepting = !isFixture
        readOnlyInspection = nil
    }

    /// An injected observation cannot issue confirmation or start a native repair.
    init(readOnlyInspection: @escaping ReadOnlyInspection) {
        accepting = true
        self.readOnlyInspection = readOnlyInspection
    }
    var isBusy: Bool { isAnalyzing || isRepairing }

    var scanUnavailableReason: String? {
        guard accepting, !isBusy, !needsRecheck, image != nil, selectedSource == nil else { return nil }
        return "This image is unavailable for scanning. Choose a readable, single-link flat file between 512 bytes and 1 TiB, then check it again."
    }

    func scanSource(for source: URL) -> RecoveryImageSelection? {
        guard accepting, !isBusy, let image, let selectedSource,
              RecoveryImageSelection.sameLocation(source, image),
              RecoveryImageSelection.agrees(selectedSource, at: image, with: analysis) else { return nil }
        return selectedSource
    }

    var confirmation: Confirmation? {
        guard accepting, !isBusy, readOnlyInspection == nil, let image, let analysis, analysis.isRepairable,
              RecoveryImageSelection.agrees(selectedSource, at: image, with: analysis), let reviewID else { return nil }
        return Confirmation(id: reviewID, image: image, analysis: analysis)
    }

    func invalidateScanSource(_ source: RecoveryImageSelection) {
        guard accepting, !isBusy, selectedSource == source else { return }
        requireRecheck(afterRepair: false)
    }

    private func requireRecheck(afterRepair: Bool) {
        selectedSource = nil
        analysis = nil
        reviewID = nil
        hasError = true
        needsRecheck = true
        message = afterRepair
            ? "The repair was read back, but the selected image could not be confirmed again. Check it before scanning."
            : "The image changed or could not be confirmed. Check it again before scanning or repairing it."
    }

    func rejectSelection() {
        guard accepting, !isBusy else { return }
        image = nil
        selectedSource = nil
        analysis = nil
        reviewID = nil
        hasError = true
        message = "Choose a regular flat image with a single link."
    }

    func analyze(_ url: URL, onSourceChange: (@MainActor () -> Void)? = nil) {
        guard accepting, !isBusy else { return }
        guard RecoveryImageSelection.acceptsLocation(url) else { rejectSelection(); return }
        image = url
        analysis = nil
        reviewID = nil
        isAnalyzing = true
        run(image: url, expected: nil, onSourceChange: onSourceChange)
    }

    @discardableResult
    func repair(_ approved: Confirmation) -> Bool {
        guard let current = confirmation, current.id == approved.id,
              RecoveryImageSelection.sameLocation(current.image, approved.image),
              current.analysis == approved.analysis else { return false }
        reviewID = nil
        isRepairing = true
        run(image: approved.image, expected: approved.analysis)
        return true
    }

    private func run(image: URL, expected: PartitionDoctor.GPTAnalysis?,
                     onSourceChange: (@MainActor () -> Void)? = nil) {
        let previous = selectedSource
        message = nil
        selectedSource = nil
        analysis = nil
        needsRecheck = false
        hasError = false
        worker = Task { [readOnlyInspection] in
            defer {
                isAnalyzing = false
                isRepairing = false
                worker = nil
                if accepting, previous == nil || previous != selectedSource { onSourceChange?() }
            }
            // Once a repair starts, let it finish and verify. Shutdown drains the worker.
            guard accepting || expected != nil else { return }
            do {
                let (selection, result) = try await Task.detached(priority: .utility) {
                    () async throws -> (RecoveryImageSelection?, PartitionDoctor.GPTAnalysis?) in
                    if let readOnlyInspection {
                        guard expected == nil else { throw PartitionDoctor.PartitionDoctorError.notRepairable }
                        return try await readOnlyInspection(image)
                    }
                    #if os(macOS)
                    let scoped = image.startAccessingSecurityScopedResource()
                    defer { if scoped { image.stopAccessingSecurityScopedResource() } }
                    #endif
                    if let expected {
                        let repaired = try PartitionDoctor.repair(fileURL: image, expected: expected)
                        return (try? RecoveryImageSelection.capture(image), repaired)
                    }
                    let selected: RecoveryImageSelection?
                    do { selected = try RecoveryImageSelection.capture(image) }
                    catch RecoveryFailure.sourceUnsupported { selected = nil } // GPT inspection has no scan size ceiling.
                    catch { throw PartitionDoctor.PartitionDoctorError.staleAnalysis }
                    if let selected, RecoveryImageSelection.agrees(selected, at: image, with: nil) {
                        return (selected, nil) // No second open for a scan-only raw image.
                    }
                    return (selected, try PartitionDoctor.analyze(fileURL: image))
                }.value
                guard accepting || expected != nil else { return }
                guard RecoveryImageSelection.agrees(selection, at: image, with: result, afterRepairOf: expected) else {
                    requireRecheck(afterRepair: expected != nil)
                    return
                }
                if accepting { selectedSource = selection }
                analysis = result
                if result == nil {
                    message = "You can scan this raw image for files. GPT inspection needs at least 68 sectors and a file size divisible by 512 bytes."
                } else if expected != nil {
                    message = "Repair complete. Both GPT copies were read back and verified."
                } else if accepting {
                    reviewID = UUID()
                }
            } catch {
                guard accepting || expected != nil else { return }
                analysis = nil
                hasError = true
                switch error as? PartitionDoctor.PartitionDoctorError {
                case .repairUncertain:
                    needsRecheck = true
                    message = "A write was attempted, but the result could not be verified. Stop using this image and keep your original copy."
                case .staleAnalysis:
                    requireRecheck(afterRepair: false)
                case .unsafeImage:
                    message = "Choose a regular flat image with a single link."
                case .notRepairable:
                    message = "The two copies do not establish a safe repair. The image was left unchanged."
                default:
                    message = expected == nil
                        ? "Cannot inspect this image. Check that it is a readable, uncompressed flat image."
                        : "Cannot repair this image. Check that you have write access and that the file is not in use."
                }
            }
        }
    }

    func beginClosing() {
        accepting = false
        selectedSource = nil
        reviewID = nil
    }

    func waitForCompletion() async { await worker?.value }
}
