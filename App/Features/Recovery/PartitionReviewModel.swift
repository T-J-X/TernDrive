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
    private var reviewID: UUID?
    private var accepting: Bool
    @ObservationIgnored private var worker: Task<Void, Never>?

    init(isFixture: Bool) { accepting = !isFixture }
    var isBusy: Bool { isAnalyzing || isRepairing }

    var scanUnavailableReason: String? {
        guard accepting, !isBusy, image != nil, selectedSource == nil else { return nil }
        return "This image is unavailable for scanning. Choose a readable, single-link flat file between 512 bytes and 1 TiB, then check it again."
    }

    var confirmation: Confirmation? {
        guard accepting, !isBusy, let image, let analysis, analysis.isRepairable,
              let reviewID else { return nil }
        return Confirmation(id: reviewID, image: image, analysis: analysis)
    }

    func analyze(_ url: URL) {
        guard accepting, !isBusy, url.isFileURL else { return }
        image = url
        analysis = nil
        reviewID = nil
        isAnalyzing = true
        run(image: url, expected: nil)
    }

    @discardableResult
    func repair(_ approved: Confirmation) -> Bool {
        guard let current = confirmation, current.id == approved.id,
              current.image == approved.image, current.analysis == approved.analysis else { return false }
        reviewID = nil
        isRepairing = true
        run(image: approved.image, expected: approved.analysis)
        return true
    }

    private func run(image: URL, expected: PartitionDoctor.GPTAnalysis?) {
        message = nil
        selectedSource = nil
        hasError = false
        worker = Task {
            defer {
                isAnalyzing = false
                isRepairing = false
                worker = nil
            }
            // Once a repair starts, let it finish and verify. Shutdown drains the worker.
            do {
                let (selection, observation) = await Task.detached(priority: .utility) {
                    () -> (RecoveryImageSelection?, Result<PartitionDoctor.GPTAnalysis, any Error>) in
                    #if os(macOS)
                    let scoped = image.startAccessingSecurityScopedResource()
                    defer { if scoped { image.stopAccessingSecurityScopedResource() } }
                    #endif
                    if let expected {
                        let repaired = Result { try PartitionDoctor.repair(fileURL: image, expected: expected) }
                        guard case .success = repaired else { return (nil, repaired) }
                        return (try? RecoveryImageSelection.capture(image), repaired)
                    }
                    let selected = try? RecoveryImageSelection.capture(image)
                    let result = Result { try PartitionDoctor.analyze(fileURL: image) }
                    return (selected, result)
                }.value
                if accepting { selectedSource = selection }
                analysis = try observation.get()
                if expected != nil {
                    message = "Repair complete. Both GPT copies were read back and verified."
                } else if accepting {
                    reviewID = UUID()
                }
            } catch {
                analysis = nil
                hasError = true
                switch error as? PartitionDoctor.PartitionDoctorError {
                case .repairUncertain:
                    message = "A write was attempted, but the result could not be verified. Stop using this image and keep your original copy."
                case .staleAnalysis:
                    message = "The image changed. Check it again before deciding whether to repair it."
                case .unsafeImage:
                    message = "Choose a regular, unlinked flat image with 512-byte sectors."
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
