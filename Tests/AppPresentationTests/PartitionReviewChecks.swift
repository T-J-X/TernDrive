import Foundation
import RecoveryKit
import Testing
@testable import TernDrive

@MainActor
struct PartitionReviewChecks {
    private func damagedImage() throws -> URL {
        let (image, _) = try createSyntheticGPTDiskImage()
        var data = try Data(contentsOf: image)
        data[512] ^= 1
        try data.write(to: image)
        return image
    }

    @Test func fixtureSelectionDoesNotAnalyzeEvenAValidImage() async throws {
        let model = PartitionReviewModel(isFixture: true)
        let image = try damagedImage()
        defer { try? FileManager.default.removeItem(at: image) }
        model.analyze(image)
        await model.waitForCompletion()
        #expect(model.image == nil)
        #expect(model.selectedSource == nil)
        #expect(model.confirmation == nil)
        #expect(model.message == nil)
    }

    @Test func reviewDoesNotWriteAndConfirmationIsSingleUse() async throws {
        let model = PartitionReviewModel(isFixture: false)
        let image = try damagedImage()
        defer { try? FileManager.default.removeItem(at: image) }
        let original = try Data(contentsOf: image)
        model.analyze(image)
        #expect(model.isAnalyzing)
        #expect(model.confirmation == nil)
        await model.waitForCompletion()
        let approval = try #require(model.confirmation)
        let before = try #require(model.selectedSource)
        #expect(before.image == image)
        #expect(approval.image == image)
        #expect(try Data(contentsOf: image) == original)
        #expect(model.repair(approval))
        #expect(!model.repair(approval))
        #expect(model.isRepairing)
        #expect(model.confirmation == nil)
        await model.waitForCompletion()
        #expect(!model.hasError)
        #expect(!model.isBusy)
        #expect(model.analysis?.isSynchronized == true)
        let after = try #require(model.selectedSource)
        #expect(after != before)
        #expect(try RecoveryImageSelection.capture(image) == after)
        #expect(try PartitionDoctor.analyze(fileURL: image).isSynchronized)
        #expect(!model.repair(approval))
    }

    @Test func recheckingOrChangingAnImageInvalidatesPendingConsent() async throws {
        let model = PartitionReviewModel(isFixture: false)
        let image = try damagedImage()
        defer { try? FileManager.default.removeItem(at: image) }
        model.analyze(image)
        await model.waitForCompletion()
        let previous = try #require(model.confirmation)
        model.analyze(image)
        await model.waitForCompletion()
        #expect(!model.repair(previous))
        let current = try #require(model.confirmation)
        var mutated = try Data(contentsOf: image)
        mutated[520] ^= 1
        try mutated.write(to: image, options: .atomic)
        #expect(model.repair(current))
        await model.waitForCompletion()
        #expect(model.hasError)
        #expect(model.selectedSource == nil)
        #expect(model.analysis == nil)
        #expect(model.confirmation == nil)
        #expect(try Data(contentsOf: image) == mutated)
    }

    @Test func scannerRefusalIsExplainedAndClearsAfterAValidReselection() async throws {
        let model = PartitionReviewModel(isFixture: false)
        let image = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".img")
        defer { try? FileManager.default.removeItem(at: image) }
        #expect(model.scanUnavailableReason == nil)
        try Data(repeating: 0, count: 511).write(to: image, options: .withoutOverwriting)
        model.analyze(image)
        #expect(model.scanUnavailableReason == nil)
        await model.waitForCompletion()
        #expect(model.selectedSource == nil)
        #expect(model.scanUnavailableReason?.contains("512 bytes") == true)
        #expect(model.scanUnavailableReason?.contains("1 TiB") == true)
        try Data(repeating: 0, count: 512).write(to: image)
        model.analyze(image)
        await model.waitForCompletion()
        #expect(model.selectedSource?.image == image)
        #expect(model.scanUnavailableReason == nil)
    }

    @Test func unsupportedGPTDoesNotPreventAReadOnlyFlatImageScan() async throws {
        let model = PartitionReviewModel(isFixture: false)
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString + ".img")
        defer { try? FileManager.default.removeItem(at: path) }
        try Data(repeating: 0, count: 1_024).write(to: path, options: .withoutOverwriting)
        model.analyze(path)
        await model.waitForCompletion()
        #expect(model.confirmation == nil)
        #expect(model.selectedSource?.image == path)
        model.beginClosing()
        #expect(model.selectedSource == nil)
    }

    @Test func shutdownRevokesReviewAndDrainsInFlightRepair() async throws {
        let image = try damagedImage()
        defer { try? FileManager.default.removeItem(at: image) }
        let closing = PartitionReviewModel(isFixture: false)
        closing.analyze(image)
        await closing.waitForCompletion()
        let obsolete = try #require(closing.confirmation)
        closing.beginClosing()
        #expect(!closing.repair(obsolete))
        let other = PartitionReviewModel(isFixture: false)
        other.analyze(image)
        await other.waitForCompletion()
        #expect(!other.repair(obsolete))
        let accepted = try #require(other.confirmation)
        #expect(other.repair(accepted))
        other.beginClosing()
        await other.waitForCompletion()
        #expect(other.analysis?.isSynchronized == true)
        #expect(!other.isBusy)
        #expect(other.confirmation == nil)
    }
}
