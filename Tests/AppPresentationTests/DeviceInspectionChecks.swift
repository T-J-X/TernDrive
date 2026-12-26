import DiskDiscovery
import DiskDomain
import Foundation
import Testing
@testable import TernDrive

@MainActor
struct DeviceInspectionChecks {
    private func selection() throws -> FATInspectionRequest {
        let epoch = UUID()
        let whole = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                                 bsdName: "disk20", registryEntryID: 100)
        let volume = DiskIdentity(helperEpoch: epoch, attachmentID: UUID(), generation: 1,
                                  bsdName: "disk20s1", registryEntryID: 101)
        let disk = DiskSnapshot(identity: whole, displayName: "Fixture", kind: .physical,
            geometry: .init(sizeBytes: 2_147_483_648, logicalSectorSize: 512, physicalSectorSize: 4096),
            isInternal: false, partitionScheme: .gpt, topologyComplete: true)
        let partition = DiskSnapshot(identity: volume, displayName: "Data", kind: .partition, parentIDs: [whole.attachmentID],
            geometry: .init(sizeBytes: 1_073_741_824, logicalSectorSize: 512, physicalSectorSize: 4096),
            isInternal: false, partitionExtent: .init(startBytes: 1_048_576, lengthBytes: 1_073_741_824, typeIdentifier: "data"),
            volume: .init(filesystem: .fat16, encryption: .none), topologyComplete: true)
        let snapshot = CatalogSnapshot(revision: 1, disks: [disk, partition], protectionComplete: true, observationsCurrent: true)
        return try #require(FATInspectionRequest(target: volume, in: snapshot))
    }

    @Test func noSelectionCannotOpenAnything() async {
        let model = DeviceDetailModel()
        await model.probe(nil) { _ in
            Issue.record("Unexpected call without a current selection.")
            return nil
        }
        #expect(model.value(for: nil) == nil)
        #expect(!model.isProbing)
    }

    @Test func replacementCannotDisplayOlderVolume() async throws {
        let first = try selection(), second = try selection()
        let model = DeviceDetailModel()
        let old = FATBootSectorProbe.ProbedVolume.fat16(bytesPerSector: 512, clusterSizeBytes: 1024, clusterCount: 5000)
        let current = FATBootSectorProbe.ProbedVolume.fat16(bytesPerSector: 512, clusterSizeBytes: 2048, clusterCount: 7000)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (release, resume) = AsyncStream<Void>.makeStream()
        let flight = Task {
            await model.probe(first) { _ in
                signal.finish()
                for await _ in release {}
                return old
            }
        }
        for await _ in started {}
        #expect(model.isProbing)
        await model.probe(second) { _ in current }
        resume.finish()
        await flight.value
        #expect(model.value(for: second) == current)
        #expect(model.value(for: first) == nil)
        await model.probe(nil) { _ in old }
        #expect(model.value(for: second) == nil)
    }

    @Test func cancelledReadCannotPublishHeader() async throws {
        let request = try selection()
        let model = DeviceDetailModel()
        let flight = Task {
            await model.probe(request) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return .fat16(bytesPerSector: 512, clusterSizeBytes: 2048, clusterCount: 7000)
            }
        }
        await flight.value
        #expect(model.value(for: request) == nil)
        #expect(!model.isProbing)
    }
}
