import DiskDomain
import DriveHealth
import Foundation
import Synchronization
import Testing
@testable import TernDrive

/// Only synthetic reports and mount observations. The injected sampling closure
/// never accesses a device, opens a path or invokes the benchmark engine.
@MainActor
struct DriveHealthModelChecks {
    private struct Fixture: Sendable {
        let target = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 7,
                                  bsdName: "disk17", registryEntryID: 711)
        let volume = UUID()
        let mountID = UUID()

        func report(_ assessment: DriveHealthAssessment = .passed, warnings: [DriveHealthWarning] = []) throws -> DriveHealthReport {
            try DriveHealthReport(target: target, providerVersion: "fixture", outcome: .reported, assessment: assessment,
                                  deviceProtocol: .ata, warnings: warnings)
        }

        func catalog(version: UInt64 = 1) -> CatalogSnapshot {
            let geometry = DiskGeometry(sizeBytes: 1_024 * 1_024 * 1_024, logicalSectorSize: 512, physicalSectorSize: 4_096)
            let drive = DiskSnapshot(identity: target, displayName: "Drive", kind: .physical, geometry: geometry,
                                     isInternal: false, isWritable: true, topologyComplete: true)
            let node = DiskIdentity(helperEpoch: target.helperEpoch, attachmentID: volume, generation: 2,
                                    bsdName: "disk17s1", registryEntryID: 712)
            let mount = MountIdentity(mountID: mountID, generation: version, disk: node, filesystemID: "11:-3",
                                      mountPath: "/Volumes/Fixture only", accessMode: .readWrite, ownerUserID: getuid())
            let partition = DiskSnapshot(identity: node, displayName: "Partition", kind: .partition,
                                         parentIDs: [target.attachmentID], geometry: geometry, isInternal: false, isWritable: true,
                                         volume: .init(filesystem: .hfsPlusJournaled, mount: mount,
                                                       freeBytes: StorageBenchmarkTarget.sampleBytes, encryption: .none),
                                         topologyComplete: true)
            return CatalogSnapshot(revision: 2, disks: [drive, partition], protectionComplete: true, observationsCurrent: true)
        }
    }

    @MainActor private final class SnapshotProbe {
        private(set) var count = 0
        weak var cancelDuringRefresh: DriveHealthModel?

        func version() -> UInt64 {
            count += 1
            cancelDuringRefresh?.cancelBenchmark()
            return 1
        }
    }

    private actor Sampler {
        private(set) var retainedRefresh: (@Sendable () async throws -> CatalogSnapshot)?
        private(set) var calls = 0
        private(set) var admitted = 0
        private let hold: Bool
        private var blocked: CheckedContinuation<Void, Never>?
        private var waiting: CheckedContinuation<Void, Never>?

        init(hold: Bool = false) { self.hold = hold }

        func sample(_ target: StorageBenchmarkTarget, refresh: @escaping @Sendable () async throws -> CatalogSnapshot,
                    update: @Sendable (StorageBenchmarkProgress) -> Void) async throws -> StorageBenchmarkResult {
            calls += 1
            retainedRefresh = refresh
            try target.revalidate(in: await refresh(), userID: getuid())
            admitted += 1
            if hold {
                await withCheckedContinuation { continuation in
                    blocked = continuation
                    waiting?.resume()
                    waiting = nil
                }
            }
            // Deliberately deliver a late update even when cancelled.
            update(.init(phase: .reading, currentSpeedMBs: 1, fraction: 0.75, bytesProcessed: 3, totalBytes: 4))
            if !Task.isCancelled { try target.revalidate(in: await refresh(), userID: getuid()) }
            return .init(sequentialReadMBs: 1, sequentialWriteMBs: 1, bytesSampled: 2 * StorageBenchmarkTarget.sampleBytes,
                         elapsedSeconds: 128)
        }

        func waitUntilBlocked() async {
            if blocked == nil { await withCheckedContinuation { waiting = $0 } }
        }

        func release() { blocked?.resume(); blocked = nil }
    }

    private func configured(_ f: Fixture, sampler: Sampler, report: DriveHealthReport? = nil,
                            version: @escaping @MainActor () -> UInt64 = { 1 }) async throws -> DriveHealthModel {
        let observed = try report ?? f.report()
        let model = DriveHealthModel(query: { _ in observed }, snapshot: { _ in f.catalog(version: version()) },
                                     benchmark: { try await sampler.sample($0, refresh: $1, update: $2) })
        model.benchmarkPermitted = { $0 == f.target }
        model.inspect(f.target)
        await model.waitForCompletion()
        return model
    }

    private func review(_ model: DriveHealthModel, target: DiskIdentity) async throws -> DriveHealthModel.Approval {
        model.reviewBenchmark(for: target)
        await model.waitForCompletion()
        return try #require(model.approvals.first)
    }

    @Test func helperReconnectOrReselectionCannotInheritAnInspection() throws {
        let f = Fixture(), selected = UUID(), session = UUID()
        func binding(_ selection: UUID, _ client: UUID?, _ handshake: UUID?, _ epoch: UUID?) -> DriveHealthSession? {
            DriveHealthSession(target: f.target, selection: selection, client: client, handshake: handshake, epoch: epoch)
        }
        let current = try #require(binding(selected, session, session, f.target.helperEpoch))
        #expect(binding(selected, session, session, f.target.helperEpoch) == current)
        #expect(binding(selected, session, UUID(), f.target.helperEpoch) == nil)
        #expect(binding(selected, session, session, UUID()) == nil)
        #expect(binding(selected, nil, nil, f.target.helperEpoch) == nil)
        let reconnected = UUID()
        #expect(binding(selected, reconnected, reconnected, f.target.helperEpoch) != current)
        #expect(binding(UUID(), session, session, f.target.helperEpoch) != current)
    }

    @Test func aFollowUpFailureCannotDiscardWarningsOrAuthorizeAPass() async throws {
        let f = Fixture(), session = UUID()
        let current = try #require(DriveHealthSession(target: f.target, selection: UUID(), client: session,
                                                       handshake: session, epoch: f.target.helperEpoch))
        var checks = 0
        func receive(_ report: DriveHealthReport) async throws -> DriveHealthReport {
            try await current.checked(report) {
                checks += 1
                throw DriveHealthError.targetChanged
            }
        }
        let unsupported = try DriveHealthReport(target: f.target, providerVersion: "fixture", outcome: .unsupported,
                                                warnings: [.bridgeUnsupported])
        for report in [try f.report(.failing), try f.report(.unknown), try f.report(warnings: [.enduranceExceeded]),
                       unsupported] {
            let validated = try await receive(report)
            #expect(validated == report)
        }
        #expect(checks == 0)
        let wrongDevice = try Fixture().report()
        do {
            _ = try await receive(wrongDevice)
            Issue.record("A report about a different drive was accepted")
        } catch { #expect(error as? DriveHealthError == .targetChanged) }
        #expect(checks == 0)
        do {
            _ = try await receive(f.report())
            Issue.record("A passing report survived a failed follow-up")
        } catch { #expect(error as? DriveHealthError == .targetChanged) }
        #expect(checks == 1)
        let valid = try await current.checked(f.report()) { checks += 1 }
        #expect(checks == 2 && valid.permitsBenchmarkReview)
    }

    @Test func reviewDoesNoWorkUntilExplicitOneUseConsent() async throws {
        let f = Fixture(), sampler = Sampler()
        let model = try await configured(f, sampler: sampler)
        let old = try await review(model, target: f.target)
        model.cancelBenchmark()
        let current = try await review(model, target: f.target)
        model.benchmarkPermitted = { _ in false }
        model.startBenchmark(old)
        #expect(model.approvals == [current])
        #expect(await sampler.calls == 0)
        model.benchmarkPermitted = { $0 == f.target }
        model.startBenchmark(old)
        #expect(model.approvals == [current])
        model.startBenchmark(current)
        #expect(model.approvals.isEmpty)
        #expect(model.blocksDiskOperations)
        await model.waitForCompletion()
        model.startBenchmark(current)
        await model.waitForCompletion()
        #expect(await sampler.calls == 1)
        #expect(model.measuredTarget == current.target)
        #expect(model.benchmarkResult?.bytesSampled == 2 * StorageBenchmarkTarget.sampleBytes)
        #expect(!model.blocksDiskOperations)
    }

    @Test func unconfiguredAndConcerningReportsCannotOfferWrites() async throws {
        let f = Fixture(), sampler = Sampler()
        let unconfigured = DriveHealthModel(query: { _ in try f.report() })
        unconfigured.inspect(f.target)
        await unconfigured.waitForCompletion()
        #expect(!unconfigured.canReviewBenchmark)
        // Warning labels may be missing from a transported report. The readings still matter.
        let worn = try DriveHealthReport(target: f.target, providerVersion: "fixture", outcome: .reported,
                                         assessment: .passed, percentageUsed: 100)
        let history = try DriveHealthReport(target: f.target, providerVersion: "fixture", outcome: .reported,
            assessment: .passed, attributes: [.init(identifier: 5, name: "Fixture", failure: .historical)],
            warnings: [.vendorSpecificAttributes])
        for report in [try f.report(.failing), try f.report(.unknown), try f.report(.unknown, warnings: [.partialData]),
                       try f.report(.failing, warnings: [.criticalWarning]), try f.report(warnings: [.enduranceExceeded]),
                       worn, history] {
            let model = try await configured(f, sampler: sampler, report: report)
            model.reviewBenchmark(for: f.target)
            await model.waitForCompletion()
            #expect(!model.canReviewBenchmark && model.approvals.isEmpty)
        }
        #expect(await sampler.calls == 0)
    }

    @Test func aChangedMountDoesNotInheritApproval() async throws {
        let f = Fixture(), sampler = Sampler()
        let version = Mutex(UInt64(1))
        let model = try await configured(f, sampler: sampler) { version.withLock { $0 } }
        let original = try await review(model, target: f.target)
        version.withLock { $0 += 1 }
        model.startBenchmark(original)
        await model.waitForCompletion()
        #expect(model.benchmarkResult == nil && model.measuredTarget == nil)
        #expect(model.benchmarkMessage != nil && model.approvals.isEmpty)
    }

    @Test func competingWorkAndNewHealthQueriesInvalidateReview() async throws {
        let f = Fixture(), sampler = Sampler()
        let model = try await configured(f, sampler: sampler)
        let original = try await review(model, target: f.target)
        model.benchmarkPermitted = { _ in false }
        model.startBenchmark(original)
        #expect(!model.isBenchmarking && model.approvals.isEmpty)
        model.benchmarkPermitted = { $0 == f.target }
        model.startBenchmark(original)
        await model.waitForCompletion()
        #expect(await sampler.calls == 0)

        let current = try await review(model, target: f.target)
        model.inspect(f.target)
        await model.waitForCompletion()
        model.startBenchmark(current)
        await model.waitForCompletion()
        #expect(await sampler.calls == 0)
    }

    @Test func completedSampleCannotRefreshWithRetainedCallback() async throws {
        let f = Fixture(), sampler = Sampler(), probe = SnapshotProbe()
        let model = try await configured(f, sampler: sampler, version: probe.version)
        let approval = try await review(model, target: f.target)
        model.startBenchmark(approval)
        await model.waitForCompletion()
        let refresh = await sampler.retainedRefresh
        let before = probe.count
        await #expect(throws: StorageBenchmarkError.targetChanged) { try await refresh?() }
        #expect(probe.count == before)
        #expect(model.benchmarkResult != nil && !model.blocksDiskOperations)
    }

    @Test func cancellationRevokesRefreshBeforeAndAfterSnapshotWhileWorkerDrains() async throws {
        let f = Fixture(), sampler = Sampler(hold: true), probe = SnapshotProbe()
        let model = try await configured(f, sampler: sampler, version: probe.version)
        let approval = try await review(model, target: f.target)
        model.startBenchmark(approval)
        await sampler.waitUntilBlocked()
        let refresh = await sampler.retainedRefresh
        let before = probe.count
        // The test task remains live while the sample task is cancelled inside the snapshot.
        probe.cancelDuringRefresh = model
        await #expect(throws: StorageBenchmarkError.targetChanged) { try await refresh?() }
        #expect(model.isCancellingBenchmark && model.blocksDiskOperations)
        #expect(probe.count == before + 1)
        probe.cancelDuringRefresh = nil
        await #expect(throws: StorageBenchmarkError.targetChanged) { try await refresh?() }
        #expect(probe.count == before + 1)
        await sampler.release()
        await model.waitForCompletion()
        #expect(!model.blocksDiskOperations && model.benchmarkResult == nil)
    }

    @Test func lossOfPermissionBetweenConfirmationAndRefreshStopsTheSample() async throws {
        let f = Fixture(), sampler = Sampler()
        let model = try await configured(f, sampler: sampler)
        let approval = try await review(model, target: f.target)
        model.startBenchmark(approval)
        model.benchmarkPermitted = { _ in false }
        await model.waitForCompletion()
        #expect(await sampler.admitted == 0)
        #expect(model.benchmarkMessage != nil && model.benchmarkResult == nil && model.approvals.isEmpty)
    }

    @Test func selectionChangeCannotReleaseTheGateBeforeCancellationDrains() async throws {
        let f = Fixture(), sampler = Sampler(hold: true)
        let model = try await configured(f, sampler: sampler)
        let approval = try await review(model, target: f.target)
        model.startBenchmark(approval)
        await sampler.waitUntilBlocked()
        model.select(Fixture().target)
        #expect(model.blocksDiskOperations && model.isCancellingBenchmark)
        #expect(model.report == nil && model.benchmarkProgress == nil)
        await sampler.release()
        await model.waitForCompletion()
        await Task.yield()
        #expect(!model.blocksDiskOperations)
        #expect(model.benchmarkProgress == nil && model.benchmarkResult == nil)
        #expect(model.measuredTarget == nil && model.benchmarkMessage == nil)
    }

    @Test func shutdownCancelsAndDrainsBeforeIgnoringLateResults() async throws {
        let f = Fixture(), sampler = Sampler(hold: true)
        let model = try await configured(f, sampler: sampler)
        let approval = try await review(model, target: f.target)
        model.startBenchmark(approval)
        await sampler.waitUntilBlocked()
        model.stop()
        #expect(model.blocksDiskOperations && model.isCancellingBenchmark)
        await sampler.release()
        await model.waitForCompletion()
        model.startBenchmark(approval)
        await model.waitForCompletion()
        #expect(await sampler.calls == 1)
        #expect(!model.canReviewBenchmark && !model.blocksDiskOperations)
        #expect(model.benchmarkResult == nil && model.benchmarkProgress == nil)
    }
}
