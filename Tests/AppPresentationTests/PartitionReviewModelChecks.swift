#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import Testing
@testable import TernDrive
@testable import RecoveryKit

/// Synthetic observations only. The injected inspection cannot authorize repair.
@MainActor
struct PartitionReviewModelChecks {
    private let image = URL(fileURLWithPath: "/fixture-only/Café.img", isDirectory: false)

    private func selection(inode: ino_t = 8, size: off_t = 512) -> RecoveryImageSelection {
        var info = stat()
        info.st_dev = 4
        info.st_ino = inode
        info.st_size = size
        return RecoveryImageSelection(image: image, stamp: RecoveryFileStamp(info))
    }

    @MainActor
    private final class Inspection {
        var source: RecoveryImageSelection
        var review: PartitionDoctor.GPTAnalysis?
        var failure: PartitionDoctor.PartitionDoctorError?
        var requests: [URL] = []
        weak var closeBeforeReply: PartitionReviewModel?

        init(_ source: RecoveryImageSelection) { self.source = source }

        func model() -> PartitionReviewModel {
            PartitionReviewModel(readOnlyInspection: { [self] url in try await reply(url) })
        }

        private func reply(_ url: URL) throws -> (RecoveryImageSelection?, PartitionDoctor.GPTAnalysis?) {
            requests.append(url)
            closeBeforeReply?.beginClosing()
            if let failure { throw failure }
            return (source, review)
        }
    }

    @Test func smallAndUnalignedRawImagesOfferOnlyTheObservedScan() async {
        let other = URL(fileURLWithPath: "/fixture-only/Cafe\u{301}.img", isDirectory: false)
        for source in [selection(), selection(size: 68 * 512 + 1)] {
            let inspection = Inspection(source), model = inspection.model()
            model.analyze(image)
            #expect(model.isAnalyzing && model.scanSource(for: image) == nil)
            await model.waitForCompletion()
            #expect(inspection.requests == [image] && model.scanSource(for: image) == source)
            #expect(model.scanSource(for: other) == nil && model.scanUnavailableReason == nil)
            #expect(!model.hasError && model.analysis == nil && model.confirmation == nil)
        }
    }

    @Test func samePathRecheckInvalidatesOnlyChangedEvidence() async {
        let first = selection(), second = selection(inode: 9)
        let inspection = Inspection(first), model = inspection.model()
        var changes = 0
        model.analyze(image)
        await model.waitForCompletion()
        model.analyze(image) { changes += 1 }
        await model.waitForCompletion()
        #expect(changes == 0 && model.scanSource(for: image) == first)
        inspection.source = second
        model.analyze(image) { changes += 1 }
        await model.waitForCompletion()
        #expect(changes == 1 && model.scanSource(for: image) == second)
        model.invalidateScanSource(first)
        #expect(!model.hasError && model.scanSource(for: image) == second)
        model.invalidateScanSource(second)
        #expect(model.hasError && model.scanSource(for: image) == nil && model.confirmation == nil)
    }

    @Test func neitherMissingNorManuallyConstructedReviewsBindAnAlignedImage() async {
        let inspection = Inspection(selection(size: 68 * 512)), model = inspection.model()
        let manual = PartitionDoctor.GPTAnalysis(primaryValid: true, backupValid: false,
            primaryHeader: nil, backupHeader: nil, entries: [], isRepairable: true)
        let reviews: [PartitionDoctor.GPTAnalysis?] = [nil, manual]
        for review in reviews {
            inspection.review = review
            model.analyze(image)
            await model.waitForCompletion()
            #expect(model.hasError && model.message != nil && model.selectedSource == nil)
            #expect(model.scanSource(for: image) == nil && model.analysis == nil && model.confirmation == nil)
        }
    }

    @Test func failedRecheckClearsAnEarlierScanAndNotifiesOnce() async {
        let inspection = Inspection(selection()), model = inspection.model()
        var changes = 0
        model.analyze(image)
        await model.waitForCompletion()
        #expect(model.scanSource(for: image) != nil)
        inspection.failure = .staleAnalysis
        model.analyze(image) { changes += 1 }
        await model.waitForCompletion()
        #expect(changes == 1 && model.hasError && model.message != nil)
        #expect(model.selectedSource == nil && model.analysis == nil && model.confirmation == nil)
    }

    @Test func closingBeforeDeliverySuppressesBothSuccessAndFailure() async {
        for fails in [false, true] {
            let inspection = Inspection(selection()), model = inspection.model()
            inspection.closeBeforeReply = model
            if fails { inspection.failure = .staleAnalysis }
            var changes = 0
            model.analyze(image) { changes += 1 }
            await model.waitForCompletion()
            model.analyze(image)
            await model.waitForCompletion()
            #expect(inspection.requests == [image] && changes == 0 && !model.isBusy)
            #expect(model.selectedSource == nil && model.confirmation == nil && model.message == nil && !model.hasError)
        }
    }

    @Test func closingBeforeDispatchAndDisabledFixturesNeverInspect() async {
        let inspection = Inspection(selection()), model = inspection.model()
        model.analyze(image)
        model.beginClosing()
        await model.waitForCompletion()
        #expect(inspection.requests.isEmpty && !model.isBusy && model.selectedSource == nil)
        let disabled = PartitionReviewModel(isFixture: true)
        disabled.analyze(image)
        await disabled.waitForCompletion()
        #expect(disabled.image == nil && disabled.confirmation == nil && disabled.message == nil)
    }
}
