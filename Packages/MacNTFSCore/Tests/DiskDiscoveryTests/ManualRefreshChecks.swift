import DiskDomain
import Foundation
import Synchronization
import Testing
@testable import DiskDiscovery

struct ManualRefreshChecks {
    /// A cancellation-resistant callback. A short-circuited request also wakes
    /// the observer, so a cache regression fails a check instead of hanging.
    private actor Gate {
        private var held: CheckedContinuation<Void, Never>?
        private var observer: CheckedContinuation<Bool, Never>?
        private var entered: Bool?

        func pause() async {
            guard entered == nil else { return }
            entered = true
            observer?.resume(returning: true)
            observer = nil
            await withCheckedContinuation { held = $0 }
        }

        func finished() {
            guard entered == nil else { return }
            entered = false
            observer?.resume(returning: false)
            observer = nil
        }

        func reached() async -> Bool {
            if let entered { return entered }
            return await withCheckedContinuation { observer = $0 }
        }

        func release() { held?.resume(); held = nil }
    }

    private enum Caller {
        @TaskLocal static var settlement: Gate?
    }

    private actor Probe: CatalogProbe {
        private var next: Gate?
        private var fail = false
        var reads = 0
        func holdNext(_ gate: Gate) { next = gate }
        func failNext() { fail = true }

        func read() async -> ProbeResult {
            reads += 1
            let id = UInt64(reads)
            let gate = next
            next = nil
            await gate?.pause()
            if fail { fail = false; return .failed("Synthetic inspection failure") }
            let record = DiscoveredDisk(name: "disk20", registryID: id, displayName: "Fixture", kind: .physical,
                parents: [], geometry: nil, isInternal: false, isRemovable: true, isWritable: false,
                transport: "USB", scheme: .gpt, extent: nil, partitionUUID: nil, filesystem: nil,
                label: nil, volumeUUID: nil, encryption: .unknown, mount: nil, protection: [], topologyComplete: true)
            return .init(records: [record], protectionComplete: true, diagnostics: [])
        }
    }

    private actor Events: CatalogEvents {
        private let startup: Gate?
        private let unavailable: Bool
        private var output: AsyncStream<DiskEvent>.Continuation?
        var starts = 0
        var registered: Bool { output != nil }
        init(startup: Gate? = nil, unavailable: Bool = false) {
            self.startup = startup
            self.unavailable = unavailable
        }

        func start() async -> AsyncStream<DiskEvent>? {
            starts += 1
            await startup?.pause()
            if unavailable { return nil }
            let (stream, continuation) = AsyncStream<DiskEvent>.makeStream()
            output = continuation
            return stream
        }

        func change() { output?.yield(.init(sequence: 1, kind: .changed, bsdName: "disk20")) }
        func stop() { output?.finish(); output = nil }
    }

    private final class Clock: Sendable {
        private let instant = Mutex(ContinuousClock.now)
        func now() -> ContinuousClock.Instant { instant.withLock { $0 } }
        func advance(to deadline: ContinuousClock.Instant) { instant.withLock { $0 = max($0, deadline) } }
    }

    private func makeCatalog(_ probe: Probe, _ events: Events = Events()) -> DiskCatalog {
        let clock = Clock()
        return DiskCatalog(probe: probe, events: events, cacheDuration: .seconds(60), now: { clock.now() },
            waitForInspection: { deadline in
                await Caller.settlement?.pause()
                clock.advance(to: deadline)
            })
    }

    private func request(_ catalog: DiskCatalog, _ gate: Gate, duringSettlement: Bool = false)
        -> Task<CatalogSnapshot, Never> {
        Task {
            let result = await Caller.$settlement.withValue(duringSettlement ? gate : nil) {
                await catalog.refreshForUser()
            }
            await gate.finished()
            return result
        }
    }

    @Test func toolbarBypassesBothCacheChecksAndReplacesTheDefaultCache() async {
        let probe = Probe(), catalog = makeCatalog(probe)
        let initial = await catalog.refresh()
        #expect(initial.observationsCurrent)
        #expect(await catalog.refresh() == initial)
        let manual = await catalog.refreshForUser()
        #expect(manual.revision == initial.revision + 1)
        #expect(manual.disks.first?.identity.registryEntryID == 2)
        #expect(await catalog.refresh() == manual)
        #expect(await probe.reads == 2)
        await catalog.stop()
    }

    @Test(arguments: [false, true])
    func settlingRequestsShareTheNewCompletionEvenOnFailure(_ failure: Bool) async {
        let probe = Probe(), catalog = makeCatalog(probe)
        _ = await catalog.snapshots()
        if failure { await probe.failNext() }
        let first = Gate(), second = Gate()
        let active = request(catalog, first, duringSettlement: true)
        #expect(await first.reached())
        let delayed = request(catalog, second, duringSettlement: true)
        #expect(await second.reached())
        #expect(await probe.reads == 0)
        await first.release()
        let installed = await active.value
        await second.release()
        #expect(await delayed.value == installed)
        #expect(installed.observationsCurrent == !failure)
        #expect(await catalog.hasCompletedObservation(through: installed.revision))
        #expect(await probe.reads == 1)
        await catalog.stop()
    }

    @Test func eventDuringManualReadRetiresNonemptyRowsAndRetriesOnce() async throws {
        let events = Events(), probe = Probe(), gate = Gate()
        let catalog = makeCatalog(probe, events)
        var snapshots = await catalog.snapshots().makeAsyncIterator()
        let first = await catalog.refresh()
        _ = await snapshots.next()
        await probe.holdNext(gate)
        let refresh = request(catalog, gate)
        #expect(await gate.reached())
        await events.change()
        let invalidated = try #require(await snapshots.next())
        #expect(invalidated.disks == first.disks && !invalidated.observationsCurrent)
        await gate.release()
        let result = await refresh.value
        #expect(result.observationsCurrent)
        #expect(result.disks.first?.identity.registryEntryID == 3)
        #expect(await probe.reads == 3)
        await catalog.stop()
    }

    @Test func cancelledManualReadCannotInstallItsLateResult() async {
        let probe = Probe(), catalog = makeCatalog(probe), gate = Gate()
        let first = await catalog.refresh()
        await probe.holdNext(gate)
        let refresh = request(catalog, gate)
        #expect(await gate.reached())
        refresh.cancel()
        await gate.release()
        #expect(await refresh.value == first)
        #expect(await catalog.refresh() == first)
        #expect(await catalog.refreshForUser().disks.first?.identity.registryEntryID == 3)
        await catalog.stop()
    }

    // Enter the same actor before signalling, so the other waiter can only
    // process the held result after this request has joined the inspection.
    private static func join(_ catalog: isolated DiskCatalog,
                             _ signal: AsyncStream<Void>.Continuation) async -> CatalogSnapshot {
        signal.yield(())
        return await catalog.refreshForUser()
    }

    @Test func cancellationDoesNotDiscardAnActiveWaitersSharedRead() async {
        let probe = Probe(), catalog = makeCatalog(probe), gate = Gate()
        let first = await catalog.refresh()
        await probe.holdNext(gate)
        let cancelled = request(catalog, gate)
        #expect(await gate.reached())
        let (ready, signal) = AsyncStream<Void>.makeStream()
        var started = ready.makeAsyncIterator()
        let active = Task { await Self.join(catalog, signal) }
        _ = await started.next()
        signal.finish()
        cancelled.cancel()
        await gate.release()
        _ = await cancelled.value
        let result = await active.value
        #expect(result.observationsCurrent && result.revision == first.revision + 1)
        #expect(result.disks.first?.identity.registryEntryID == 2)
        #expect(await probe.reads == 2)
        await catalog.stop()
    }

    private static func joinShutdown(_ catalog: isolated DiskCatalog,
                                     _ signal: AsyncStream<Void>.Continuation, events: Events) async -> Bool {
        signal.yield(())
        await catalog.stop()
        return await events.registered
    }

    @Test func stopDiscardsAnOutstandingManualRead() async {
        let probe = Probe(), events = Events(), gate = Gate()
        let catalog = makeCatalog(probe, events)
        var snapshots = await catalog.snapshots().makeAsyncIterator()
        _ = await catalog.refresh()
        _ = await snapshots.next()
        await probe.holdNext(gate)
        let manual = request(catalog, gate)
        #expect(await gate.reached())
        let epoch = await catalog.helperEpoch
        let stop = Task { await catalog.stop() }
        let invalidation = await snapshots.next()
        #expect(invalidation?.observationsCurrent == false)
        #expect(await catalog.helperEpoch != epoch)
        let (ready, signal) = AsyncStream<Void>.makeStream()
        var entered = ready.makeAsyncIterator()
        let secondStop = Task { await Self.joinShutdown(catalog, signal, events: events) }
        _ = await entered.next()
        signal.finish()
        // Reenter the catalog only after the second stop has suspended, then
        // release the probe. Both calls must leave notifications drained.
        #expect(await catalog.helperEpoch != epoch)
        await gate.release()
        await stop.value
        #expect(!(await secondStop.value))
        let result = await manual.value
        #expect(result.disks.isEmpty && !result.observationsCurrent)
        #expect(await catalog.refreshForUser().disks.isEmpty)
        #expect(await probe.reads == 2)
    }

    @Test func anExplicitFailureDoesNotImmediatelyRetryTheSameObservation() async {
        let probe = Probe(), catalog = makeCatalog(probe)
        await probe.failNext()
        let failure = await catalog.refresh()
        #expect(!failure.observationsCurrent && failure.disks.isEmpty)
        #expect(await catalog.diagnostics() == ["Synthetic inspection failure"])
        #expect(await probe.reads == 1)
        let next = await catalog.refreshForUser()
        #expect(next.observationsCurrent)
        #expect(await probe.reads == 2)
        await catalog.stop()
    }

    @Test func unavailableNotificationsRemainDiagnosedAcrossManualProbes() async {
        let probe = Probe(), catalog = makeCatalog(probe, Events(unavailable: true))
        for _ in 0..<2 {
            let current = await catalog.refreshForUser()
            #expect(!current.observationsCurrent && !current.protectionComplete)
            #expect(await catalog.diagnostics().contains(where: { $0.contains("notifications") }))
        }
        await catalog.stop()
    }

    @Test func endedNotificationsRetireCachedRowsAndInFlightObservations() async throws {
        let events = Events(), probe = Probe(), gate = Gate()
        let catalog = makeCatalog(probe, events)
        var snapshots = await catalog.snapshots().makeAsyncIterator()
        let first = await catalog.refresh()
        let epoch = await catalog.helperEpoch
        #expect(first.observationsCurrent)
        _ = await snapshots.next()
        await probe.holdNext(gate)
        let pending = request(catalog, gate)
        #expect(await gate.reached())
        await events.stop()
        let invalidated = try #require(await snapshots.next())
        #expect(invalidated.disks.isEmpty && !invalidated.observationsCurrent)
        #expect(await catalog.helperEpoch != epoch)
        await gate.release()
        let afterLoss = await pending.value
        #expect(!afterLoss.observationsCurrent && !afterLoss.protectionComplete)
        #expect(!afterLoss.disks.contains { $0.identity.helperEpoch == epoch })
        let later = await catalog.refreshForUser()
        #expect(!later.observationsCurrent && !later.protectionComplete)
        #expect(await catalog.diagnostics().contains(where: { $0.contains("notifications") }))
        await catalog.stop()
    }

    @Test func shutdownReleasesSubscribersWhileInitialRegistrationIsSuspended() async {
        let gate = Gate(), probe = Probe(), events = Events(startup: gate)
        let catalog = makeCatalog(probe, events)
        let first = Task { await catalog.refreshForUser() }
        #expect(await gate.reached())
        let (ready, signal) = AsyncStream<Void>.makeStream()
        var started = ready.makeAsyncIterator()
        let second = Task { await Self.join(catalog, signal) }
        _ = await started.next()
        signal.finish()
        await catalog.stop()
        #expect(!(await second.value.observationsCurrent))
        #expect(await probe.reads == 0)
        await gate.release()
        #expect(!(await first.value.observationsCurrent))
        #expect(!(await events.registered))
    }

    @Test func alreadyCancelledRequestStartsNeitherEventsNorInspection() async {
        let events = Events(), probe = Probe(), gate = Gate()
        let catalog = makeCatalog(probe, events)
        let refresh = Task { await gate.pause(); return await catalog.refreshForUser() }
        #expect(await gate.reached())
        refresh.cancel()
        await gate.release()
        #expect(await refresh.value.revision == 0)
        #expect(await events.starts == 0)
        #expect(await probe.reads == 0)
        await catalog.stop()
    }

    @Test(arguments: [false, true], [false, true])
    func lateEventStartupCannotSurviveShutdownOrCancellation(_ stop: Bool, _ unavailable: Bool) async {
        let gate = Gate(), probe = Probe()
        let events = Events(startup: gate, unavailable: unavailable)
        let catalog = makeCatalog(probe, events)
        let refresh = request(catalog, gate)
        #expect(await gate.reached())
        if stop { await catalog.stop() } else { refresh.cancel() }
        await gate.release()
        let result = await refresh.value
        #expect(!result.observationsCurrent)
        #expect(!(await events.registered))
        #expect(await catalog.diagnostics().isEmpty)
        #expect(await probe.reads == 0)
        if stop { #expect(await catalog.refreshForUser() == result) }
        await catalog.stop()
    }
}
