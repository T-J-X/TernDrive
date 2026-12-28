import DiskDomain
import Foundation
import Synchronization
import Testing
@testable import DiskDiscovery

private actor FixtureProbe: CatalogProbe {
    var result: ProbeResult
    var reads = 0
    init(_ result: ProbeResult = externalFixture()) { self.result = result }
    func read() -> ProbeResult { reads += 1; return result }
    func replace(_ result: ProbeResult) { self.result = result }
}

private actor InitialReadGateProbe: CatalogProbe {
    let gate: UnmountGate
    var reads = 0
    init(gate: UnmountGate) { self.gate = gate }
    func read() async -> ProbeResult {
        reads += 1
        if reads == 1 { await gate.wait() }
        return externalFixture()
    }
}

private actor CancellationAwareProbe: CatalogProbe {
    var reads = 0
    var cancellations = 0
    func read() async -> ProbeResult {
        reads += 1
        if reads == 1 {
            do { try await Task.sleep(for: .seconds(30)) }
            catch { cancellations += 1; return .failed("Cancelled obsolete fixture scan.") }
        }
        return externalFixture()
    }
}

private actor CatalogStopCompletion {
    var finished = false
    func finish() { finished = true }
}

private enum RefreshCaller {
    @TaskLocal static var name: String?
}

private final class InspectionClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)
    func now() -> ContinuousClock.Instant { instant.withLock { $0 } }
    func advance(to next: ContinuousClock.Instant) { instant.withLock { $0 = max($0, next) } }
}

private actor InspectionSettlementGate {
    private struct Waiter {
        let caller: String?
        let deadline: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, Never>
    }
    private let clock: InspectionClock
    private var waits: [Waiter] = []
    private var observers: [(String, CheckedContinuation<Void, Never>)] = []
    private var released = false

    init(clock: InspectionClock) { self.clock = clock }

    func wait(until deadline: ContinuousClock.Instant) async {
        if released { clock.advance(to: deadline); return }
        await withCheckedContinuation { continuation in
            waits.append(.init(caller: RefreshCaller.name, deadline: deadline, continuation: continuation))
            let ready = observers.filter { observer in waits.contains { $0.caller == observer.0 } }
            observers.removeAll { observer in waits.contains { $0.caller == observer.0 } }
            for observer in ready { observer.1.resume() }
        }
    }

    func waitForCaller(_ caller: String) async {
        if waits.contains(where: { $0.caller == caller }) { return }
        await withCheckedContinuation { observers.append((caller, $0)) }
    }

    func release(_ caller: String) {
        guard let index = waits.firstIndex(where: { $0.caller == caller }) else { return }
        let waiter = waits.remove(at: index)
        clock.advance(to: waiter.deadline)
        waiter.continuation.resume()
    }

    func releaseAll() {
        released = true
        let pending = waits
        waits.removeAll()
        for waiter in pending {
            clock.advance(to: waiter.deadline)
            waiter.continuation.resume()
        }
    }
}

private actor FixtureEvents: CatalogEvents {
    var continuation: AsyncStream<DiskEvent>.Continuation?
    func start() -> AsyncStream<DiskEvent>? {
        let pair = AsyncStream<DiskEvent>.makeStream()
        continuation = pair.continuation
        return pair.stream
    }
    func send(sequence: UInt64, kind: DiskEvent.Kind, name: String?) {
        continuation?.yield(.init(sequence: sequence, kind: kind, bsdName: name))
    }
    func stop() { continuation?.finish(); continuation = nil }
}

private actor FixtureEjectBackend: DiskEjectBackend {
    var unmountCalls = 0
    var ejectCalls = 0
    let unmountResult: DiskEjectStepResult
    let ejectResult: DiskEjectStepResult
    let onUnmount: @Sendable () async -> Void

    init(unmount: DiskEjectStepResult = .succeeded, eject: DiskEjectStepResult = .succeeded,
         onUnmount: @escaping @Sendable () async -> Void = {}) {
        unmountResult = unmount; ejectResult = eject; self.onUnmount = onUnmount
    }
    func unmountWhole(_ identity: DiskIdentity) async -> DiskEjectStepResult {
        unmountCalls += 1
        if unmountResult == .succeeded { await onUnmount() }
        return unmountResult
    }
    func ejectWhole(_ identity: DiskIdentity) -> DiskEjectStepResult { ejectCalls += 1; return ejectResult }
    func calls() -> [Int] { [unmountCalls, ejectCalls] }
}

private actor UnmountGate {
    private var completion: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?
    private var isWaiting = false
    func wait() async {
        isWaiting = true
        started?.resume(); started = nil
        await withCheckedContinuation { completion = $0 }
    }
    func waitUntilStarted() async {
        if isWaiting { return }
        await withCheckedContinuation { started = $0 }
    }
    func finish() { completion?.resume(); completion = nil }
}

private actor FixtureMountBackend: DiskMountBackend {
    var requests: [String] = []
    let mountResult: DiskEjectStepResult
    let unmountResult: DiskEjectStepResult
    let onMount: @Sendable () async -> Void
    let onUnmount: @Sendable () async -> Void

    init(mount: DiskEjectStepResult = .succeeded, unmount: DiskEjectStepResult = .succeeded,
         onMount: @escaping @Sendable () async -> Void = {}, onUnmount: @escaping @Sendable () async -> Void = {}) {
        mountResult = mount; unmountResult = unmount; self.onMount = onMount; self.onUnmount = onUnmount
    }
    func mountVolume(_ identity: DiskIdentity, access: MountAccessMode) async -> DiskEjectStepResult {
        requests.append("mount:" + access.rawValue)
        if mountResult == .succeeded { await onMount() }
        return mountResult
    }
    func unmountVolume(_ identity: DiskIdentity) async -> DiskEjectStepResult {
        requests.append("unmount")
        if unmountResult == .succeeded { await onUnmount() }
        return unmountResult
    }
    func hasPendingOSRequest() -> Bool { false }
    func calls() -> [String] { requests }
}

private func externalFixture(mounted: Bool = true, protected: Bool = false, registry: UInt64 = 20) -> ProbeResult {
    let disk = DiscoveredDisk(name: "disk20", registryID: registry, displayName: "Fixture disk", kind: .physical,
        parents: [], geometry: nil, isInternal: false, isRemovable: true, isWritable: false, transport: "USB",
        scheme: .gpt, extent: nil, partitionUUID: nil, filesystem: nil, label: nil, volumeUUID: nil,
        encryption: .unknown, mount: nil, protection: protected ? [.timeMachineDestination] : [], topologyComplete: true)
    let volume = DiscoveredDisk(name: "disk20s1", registryID: 21, displayName: "Fixture volume", kind: .partition,
        parents: ["disk20"], geometry: nil, isInternal: false, isRemovable: true, isWritable: false, transport: "USB",
        scheme: nil, extent: nil, partitionUUID: "partition", filesystem: .exfat, label: "Fixture", volumeUUID: "cloned",
        encryption: .none,
        mount: mounted ? .init(bsdName: "disk20s1", path: "/Volumes/Fixture", filesystemID: "20:1", readOnly: true,
                              owner: 501, freeBytes: 100) : nil,
        protection: [], topologyComplete: true)
    return .init(records: [disk, volume], protectionComplete: true, diagnostics: [])
}

@Test func startupAppearanceBurstGetsBoundedCoherentRefreshRetry() async throws {
    let gate = UnmountGate()
    let events = FixtureEvents()
    let catalog = DiskCatalog(probe: InitialReadGateProbe(gate: gate), events: events)
    var snapshots = await catalog.snapshots().makeAsyncIterator()
    _ = await snapshots.next()
    let refresh = Task { await catalog.refresh() }
    await gate.waitUntilStarted()
    await events.send(sequence: 1, kind: .appeared, name: "disk20")
    let invalidated = try #require(await snapshots.next())
    #expect(!invalidated.observationsCurrent)
    await gate.finish()
    let result = await refresh.value
    #expect(result.observationsCurrent)
    #expect(result.disks.count == 2)
    await catalog.stop()
}

@Test func diskEventCancelsObsoleteInspectionAndRetriesWithoutInstallingItsFailure() async throws {
    let probe = CancellationAwareProbe()
    let events = FixtureEvents()
    let catalog = DiskCatalog(probe: probe, events: events, cacheDuration: .seconds(1))
    let refresh = Task { await catalog.refresh() }
    for _ in 0..<200 {
        if await probe.reads == 1 { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(await probe.reads == 1)
    await events.send(sequence: 1, kind: .appeared, name: "disk20")
    let result = await refresh.value
    #expect(result.observationsCurrent)
    #expect(result.disks.count == 2)
    #expect(await probe.reads == 2)
    #expect(await probe.cancellations == 1)
    #expect(await catalog.diagnostics().isEmpty)
    await catalog.stop()
}

@Test func initialAppearanceEventsSettleBeforeImmediateRefreshStartsItsProbe() async throws {
    let probe = FixtureProbe()
    let events = FixtureEvents()
    let catalog = DiskCatalog(probe: probe, events: events, cacheDuration: .seconds(1))
    _ = await catalog.snapshots()
    let refresh = Task { await catalog.refresh() }
    for sequence in 1...20 {
        await events.send(sequence: UInt64(sequence), kind: .appeared, name: "disk20")
    }
    try await Task.sleep(for: .milliseconds(25))
    #expect(await probe.reads == 0)
    let result = await refresh.value
    #expect(result.observationsCurrent)
    #expect(await probe.reads == 1)
    await catalog.stop()
}

@Test func stopDuringInitialSettlingNeverStartsAProbe() async throws {
    let probe = FixtureProbe()
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents())
    _ = await catalog.snapshots()
    let refresh = Task { await catalog.refresh() }
    try await Task.sleep(for: .milliseconds(25))
    await catalog.stop()
    let result = await refresh.value
    #expect(result.disks.isEmpty)
    #expect(!result.observationsCurrent)
    #expect(await probe.reads == 0)
}

@Test func cancellingSettlingCallerDoesNotPreventOtherRefreshes() async throws {
    let probe = FixtureProbe()
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents(), cacheDuration: .seconds(1))
    _ = await catalog.snapshots()
    let refresh = Task { await catalog.refresh() }
    try await Task.sleep(for: .milliseconds(25))
    refresh.cancel()
    let cancelled = await refresh.value
    #expect(!cancelled.observationsCurrent)
    #expect(await probe.reads == 0)
    let result = await catalog.refresh()
    #expect(result.observationsCurrent)
    #expect(await probe.reads == 1)
    await catalog.stop()
}

@Test func cancelledFlightRetainsOwnershipAndInitialInvalidationDoesNotFinishLoading() async throws {
    let gate = UnmountGate()
    let probe = InitialReadGateProbe(gate: gate)
    let events = FixtureEvents()
    let catalog = DiskCatalog(probe: probe, events: events, cacheDuration: .seconds(1))
    var snapshots = await catalog.snapshots().makeAsyncIterator()
    _ = await snapshots.next()
    let first = Task { await catalog.refresh() }
    await gate.waitUntilStarted()
    await events.send(sequence: 1, kind: .appeared, name: "disk20")
    let invalidated = try #require(await snapshots.next())
    #expect(!invalidated.observationsCurrent)
    #expect(!(await catalog.hasCompletedObservation(through: invalidated.revision)))
    let concurrent = Task { await catalog.refresh() }
    #expect(await probe.reads == 1)
    await gate.finish()
    let result = await first.value
    _ = await concurrent.value
    #expect(result.observationsCurrent)
    #expect(await probe.reads == 2)
    // A later completion must not make an older queued invalidation look completed.
    #expect(!(await catalog.hasCompletedObservation(through: invalidated.revision)))
    #expect(await catalog.hasCompletedObservation(through: result.revision))
    await catalog.stop()
}

@Test func refreshResumingAfterSettlementUsesAnotherCallersCoherentCache() async {
    let clock = InspectionClock()
    let gate = InspectionSettlementGate(clock: clock)
    let probe = FixtureProbe()
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents(), cacheDuration: .seconds(1),
        now: { clock.now() }, waitForInspection: { await gate.wait(until: $0) })
    // Start background refresh ownership outside either explicitly identified caller.
    _ = await catalog.snapshots()
    let first = Task { await RefreshCaller.$name.withValue("first") { await catalog.refresh() } }
    await gate.waitForCaller("first")
    let delayed = Task { await RefreshCaller.$name.withValue("delayed") { await catalog.refresh() } }
    await gate.waitForCaller("delayed")
    #expect(await probe.reads == 0)
    // The clock stays before the deadline until both calls are suspended. Resume
    // only the first, install its result, then resume the other past its cache check.
    await gate.release("first")
    let coherent = await first.value
    #expect(coherent.observationsCurrent)
    let readsBeforeResume = await probe.reads
    await gate.releaseAll()
    let resumed = await delayed.value
    #expect(resumed.revision == coherent.revision)
    #expect(await probe.reads == readsBeforeResume)
    #expect(readsBeforeResume == 1)
    await catalog.stop()
}

@Test func completedFailedProbeEndsInitialLoadingWithoutGrantingAdmission() async {
    let catalog = DiskCatalog(probe: FixtureProbe(.failed("Fixture inspection failed.")), events: FixtureEvents())
    let result = await catalog.refresh()
    #expect(!result.observationsCurrent)
    #expect(!result.protectionComplete)
    #expect(await catalog.hasCompletedObservation(through: result.revision))
    await catalog.stop()
}

@Test func stoppingCatalogDrainsCancellationResistantFlightWithoutInstallingIt() async throws {
    let gate = UnmountGate()
    let probe = InitialReadGateProbe(gate: gate)
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents())
    let refresh = Task { await catalog.refresh() }
    await gate.waitUntilStarted()
    let completion = CatalogStopCompletion()
    let stop = Task { await catalog.stop(); await completion.finish() }
    try await Task.sleep(for: .milliseconds(25))
    #expect(!(await completion.finished))
    await gate.finish()
    await stop.value
    let result = await refresh.value
    #expect(result.disks.isEmpty)
    #expect(!result.observationsCurrent)
    #expect(!(await catalog.hasCompletedObservation(through: result.revision)))
    #expect(await probe.reads == 1)
}

@Test func briefCoherentCacheNeverSurvivesADiskEvent() async throws {
    let probe = FixtureProbe()
    let events = FixtureEvents()
    let catalog = DiskCatalog(probe: probe, events: events, cacheDuration: .seconds(1))
    var snapshots = await catalog.snapshots().makeAsyncIterator()
    let first = await catalog.refresh()
    _ = await snapshots.next()
    await probe.replace(externalFixture(registry: 99))
    #expect(await catalog.refresh().disks.first?.identity == first.disks.first?.identity)
    await events.send(sequence: 1, kind: .changed, name: "disk20")
    let invalidated = try #require(await snapshots.next())
    #expect(!invalidated.observationsCurrent)
    #expect(await catalog.refresh().disks.first?.identity.registryEntryID == 99)
    await catalog.stop()
}

@Test func busyUnmountNeverDispatchesEject() async throws {
    let catalog = DiskCatalog(probe: FixtureProbe(), events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.first?.identity)
    let backend = FixtureEjectBackend(unmount: .dissented(status: 16, message: "A file is open."))
    let result = await DiskEjector(catalog: catalog, backend: backend).eject(target)
    #expect(result == .failedUnmount("A file is open."))
    #expect(await backend.calls() == [1, 0])
    await catalog.stop()
}

@Test func protectedDiskNeverReachesOSBackend() async throws {
    let catalog = DiskCatalog(probe: FixtureProbe(externalFixture(protected: true)), events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.first?.identity)
    let backend = FixtureEjectBackend()
    let result = await DiskEjector(catalog: catalog, backend: backend).eject(target)
    if case .refused = result {} else { Issue.record("Protected disk was not refused.") }
    #expect(await backend.calls() == [0, 0])
    await catalog.stop()
}

@Test func changedAttachmentAfterUnmountNeverDispatchesEject() async throws {
    let probe = FixtureProbe()
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.first?.identity)
    let backend = FixtureEjectBackend { await probe.replace(externalFixture(mounted: false, registry: 99)) }
    let result = await DiskEjector(catalog: catalog, backend: backend).eject(target)
    if case .failedEject = result {} else { Issue.record("Changed attachment was not refused.") }
    #expect(await backend.calls() == [1, 0])
    await catalog.stop()
}

@Test func remountedDescendantPreventsEjection() async throws {
    let catalog = DiskCatalog(probe: FixtureProbe(), events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.first?.identity)
    let backend = FixtureEjectBackend()
    let result = await DiskEjector(catalog: catalog, backend: backend).eject(target)
    if case .failedEject = result {} else { Issue.record("Mounted descendant was not refused.") }
    #expect(await backend.calls() == [1, 0])
    await catalog.stop()
}

@Test func onlySuccessfulOSEjectReportsSafeRemoval() async throws {
    let probe = FixtureProbe()
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.first?.identity)
    let backend = FixtureEjectBackend { await probe.replace(externalFixture(mounted: false)) }
    #expect(await DiskEjector(catalog: catalog, backend: backend).eject(target) == .ejected)
    #expect(await backend.calls() == [1, 1])
    await catalog.stop()
}

@Test func pendingUnmountIsUncertainAndDoesNotDispatchEject() async throws {
    let catalog = DiskCatalog(probe: FixtureProbe(), events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.first?.identity)
    let backend = FixtureEjectBackend(unmount: .pending)
    let result = await DiskEjector(catalog: catalog, backend: backend).eject(target)
    if case .outcomeUnknown = result {} else { Issue.record("Pending OS operation was presented as completed.") }
    #expect(await backend.calls() == [1, 0])
    await catalog.stop()
}

@Test func cancellationDuringUnmountWaitsForOSAndDoesNotEject() async throws {
    let probe = FixtureProbe()
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.first?.identity)
    let gate = UnmountGate()
    let backend = FixtureEjectBackend {
        await probe.replace(externalFixture(mounted: false))
        await gate.wait()
    }
    let ejector = DiskEjector(catalog: catalog, backend: backend)
    let task = Task { await ejector.eject(target) }
    await gate.waitUntilStarted()
    task.cancel()
    await gate.finish()
    #expect(await task.value == .cancelledAfterUnmount)
    #expect(await backend.calls() == [1, 0])
    await catalog.stop()
}

@Test func unknownFilesystemDoesNotHideCurrentMountFromEjectCheck() async throws {
    var fixture = externalFixture()
    fixture.records[1].filesystem = nil
    let catalog = DiskCatalog(probe: FixtureProbe(fixture), events: FixtureEvents())
    let snapshot = await catalog.refresh()
    let target = try #require(snapshot.disks.first?.identity)
    #expect(snapshot.disks.last?.volume?.mount != nil)
    let backend = FixtureEjectBackend()
    let result = await DiskEjector(catalog: catalog, backend: backend).eject(target)
    if case .failedEject = result {} else { Issue.record("Unknown mounted filesystem escaped the mount check.") }
    #expect(await backend.calls() == [1, 0])
    await catalog.stop()
}

@Test func disappearanceImmediatelyRemovesDescendantsAndReattachmentGetsNewIdentity() async throws {
    let events = FixtureEvents()
    let catalog = DiskCatalog(probe: FixtureProbe(), events: events)
    var snapshots = await catalog.snapshots().makeAsyncIterator()
    let initial = await catalog.refresh()
    #expect(initial.observationsCurrent)
    _ = await snapshots.next()
    let original = try #require(initial.disks.first?.identity)
    await events.send(sequence: 1, kind: .disappeared, name: "disk20")
    let removed = try #require(await snapshots.next())
    #expect(removed.disks.isEmpty)
    #expect(!removed.protectionComplete)
    #expect(!removed.observationsCurrent)
    let replacement = try #require(await catalog.refresh().disks.first?.identity)
    #expect(replacement.registryEntryID == original.registryEntryID)
    #expect(replacement.attachmentID != original.attachmentID)
    await catalog.stop()
}

@Test func unnamedChangeRetiresMountEvenWhenTheNextObservationLooksIdentical() async throws {
    let events = FixtureEvents()
    let catalog = DiskCatalog(probe: FixtureProbe(), events: events)
    var snapshots = await catalog.snapshots().makeAsyncIterator()
    let first = try #require(await catalog.refresh().disks.last?.volume?.mount)
    _ = await snapshots.next()
    await events.send(sequence: 1, kind: .changed, name: nil)
    #expect(await snapshots.next()?.observationsCurrent == false)
    let second = try #require(await catalog.refresh().disks.last?.volume?.mount)
    #expect(second.disk == first.disk)
    #expect(second.filesystemID == first.filesystemID && second.mountPath == first.mountPath)
    #expect(second.mountID != first.mountID)
    await catalog.stop()
}

@Test func eventGapInvalidatesEveryAttachmentAndRemountRetiresMountIdentity() async throws {
    let events = FixtureEvents()
    let catalog = DiskCatalog(probe: FixtureProbe(), events: events)
    var snapshots = await catalog.snapshots().makeAsyncIterator()
    let initial = await catalog.refresh()
    _ = await snapshots.next()
    let original = try #require(initial.disks.first?.identity)
    let mount = try #require(initial.disks.last?.volume?.mount)
    await events.send(sequence: 1, kind: .changed, name: "disk20s1")
    _ = await snapshots.next()
    let changed = await catalog.refresh()
    _ = await snapshots.next()
    #expect(changed.disks.last?.volume?.mount?.mountID != mount.mountID)
    await events.send(sequence: 4, kind: .changed, name: "disk20s1")
    _ = await snapshots.next()
    let recovered = await catalog.refresh()
    #expect(recovered.disks.first?.identity.helperEpoch != original.helperEpoch)
    await catalog.stop()
}

@Test func readOnlyNativeMountMustBeObservedOnOriginalAttachment() async throws {
    let probe = FixtureProbe(externalFixture(mounted: false))
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.last?.identity)
    let backend = FixtureMountBackend(onMount: { await probe.replace(externalFixture()) })
    let result = await DiskMountService(catalog: catalog, backend: backend).mount(target, access: .readOnly)
    if case .mounted(let identity) = result {
        #expect(identity.disk == target)
        #expect(identity.accessMode == .readOnly)
    } else { Issue.record("Correct read-only mount was not observed: \(result)") }
    #expect(await backend.calls() == ["mount:readOnly"])
    await catalog.stop()
}

@Test func newNTFSMountsCannotSelectAnUnqualifiedProvider() async throws {
    var fixture = externalFixture(mounted: false)
    fixture.records[0].isWritable = true
    fixture.records[1].filesystem = .ntfs
    let catalog = DiskCatalog(probe: FixtureProbe(fixture), events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.last?.identity)
    let backend = FixtureMountBackend()
    let service = DiskMountService(catalog: catalog, backend: backend)
    for access in [MountAccessMode.readOnly, .readWrite] {
        if case .refused = await service.mount(target, access: access) {} else {
            Issue.record("An unqualified NTFS mount was not refused.")
        }
    }
    #expect(await backend.calls().isEmpty)
    await catalog.stop()
}

@Test func unexpectedWritableMountGetsNormalUnmountAndNoSuccess() async throws {
    let probe = FixtureProbe(externalFixture(mounted: false))
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.last?.identity)
    let backend = FixtureMountBackend(onMount: {
        var mounted = externalFixture()
        mounted.records[1].mount?.readOnly = false
        await probe.replace(mounted)
    }, onUnmount: { await probe.replace(externalFixture(mounted: false)) })
    let result = await DiskMountService(catalog: catalog, backend: backend).mount(target, access: .readOnly)
    if case .failed(let reason) = result { #expect(reason.contains("normally unmounted")) }
    else { Issue.record("Unexpected writable mount was not reported as failure.") }
    #expect(await backend.calls() == ["mount:readOnly", "unmount"])
    await catalog.stop()
}

@Test func readOnlyFallbackCannotBeReportedAsWritable() async throws {
    var unmounted = externalFixture(mounted: false)
    unmounted.records[0].isWritable = true
    var mounted = externalFixture()
    mounted.records[0].isWritable = true
    let observation = mounted
    let probe = FixtureProbe(unmounted)
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.last?.identity)
    let backend = FixtureMountBackend(onMount: { await probe.replace(observation) })
    let result = await DiskMountService(catalog: catalog, backend: backend).mount(target, access: .readWrite)
    if case .failed(let reason) = result { #expect(reason.contains("Writable access was not established")) }
    else { Issue.record("Read-only mount incorrectly satisfied a writable request.") }
    #expect(await backend.calls() == ["mount:readWrite"])
    await catalog.stop()
}

@Test func changedAttachmentAfterMountCannotReceiveCleanup() async throws {
    let probe = FixtureProbe(externalFixture(mounted: false))
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.last?.identity)
    let backend = FixtureMountBackend(onMount: {
        var replacement = externalFixture()
        replacement.records[1].registryID = 999
        await probe.replace(replacement)
    })
    let result = await DiskMountService(catalog: catalog, backend: backend).mount(target, access: .readOnly)
    if case .outcomeUnknown = result {} else { Issue.record("Replacement attachment was not uncertain.") }
    #expect(await backend.calls() == ["mount:readOnly"])
    await catalog.stop()
}

@Test func volumeUnmountSuccessIsVerifiedAndBusyDoesNotClaimRemoval() async throws {
    let probe = FixtureProbe()
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents())
    let target = try #require(await catalog.refresh().disks.last?.identity)
    let busy = FixtureMountBackend(unmount: .dissented(status: 16, message: "Busy"))
    #expect(await DiskMountService(catalog: catalog, backend: busy).unmount(target) == .failed("Busy"))
    let successful = FixtureMountBackend(onUnmount: { await probe.replace(externalFixture(mounted: false)) })
    #expect(await DiskMountService(catalog: catalog, backend: successful).unmount(target) == .unmounted)
    #expect(await successful.calls() == ["unmount"])
    await catalog.stop()
}

#if os(macOS)
@Test func productionOperationsRemainUnavailableWithoutTerminalBindingProof() async throws {
    let catalog = DiskCatalog(probe: FixtureProbe(), events: FixtureEvents())
    let snapshot = await catalog.refresh()
    let disk = try #require(snapshot.disks.first?.identity)
    let volume = try #require(snapshot.disks.last?.identity)
    #expect(await DiskEjector(catalog: catalog).eject(disk) == .refused(DiskEjector.unavailableReason))
    let service = DiskMountService(catalog: catalog)
    #expect(await service.mount(volume, access: .readOnly) == .refused(DiskMountService.unavailableReason))
    #expect(await service.unmount(volume) == .refused(DiskMountService.unavailableReason))
    await catalog.stop()
}
#endif

@Test func unknownAPFSEncryptionCannotReachNativeMount() async throws {
    var fixture = externalFixture(mounted: false)
    fixture.records[1].filesystem = .apfs
    fixture.records[1].encryption = .unknown
    let catalog = DiskCatalog(probe: FixtureProbe(fixture), events: FixtureEvents())
    let volume = try #require(await catalog.refresh().disks.last?.identity)
    let backend = FixtureMountBackend()
    if case .refused = await DiskMountService(catalog: catalog, backend: backend).mount(volume, access: .readOnly) {} else {
        Issue.record("Unknown APFS encryption reached native mount.")
    }
    #expect(await backend.calls().isEmpty)
    await catalog.stop()
}

@Test func coherentMountObservationRemainsCurrentWhenOnlyOfflineBackupMappingIsIncomplete() async throws {
    var fixture = externalFixture()
    fixture.protectionComplete = false
    fixture.records[0].isWritable = true
    fixture.records[1].isWritable = true
    fixture.records[1].mount?.readOnly = false
    let catalog = DiskCatalog(probe: FixtureProbe(fixture), events: FixtureEvents())
    let snapshot = await catalog.refresh()
    let mount = try #require(snapshot.disks.last?.volume?.mount)
    #expect(snapshot.observationsCurrent)
    #expect(!snapshot.protectionComplete)
    #expect(CopyDestinationPolicy.evaluate(mount: mount, in: snapshot).isEligible)
    #expect(!EligibilityPolicy.evaluateEject(target: snapshot.disks[0].identity, in: snapshot).isEligible)
    await catalog.stop()
}

@Test func catalogReplacesMountIdentityWhenPathBytesChange() async throws {
    var fixture = externalFixture()
    fixture.records[1].mount?.path = "/Volumes/Caf\u{e9}"
    let probe = FixtureProbe(fixture)
    let catalog = DiskCatalog(probe: probe, events: FixtureEvents())
    let initial = await catalog.refresh()
    let before = try #require(initial.disks.last?.volume?.mount)
    let path = "/Volumes/Cafe\u{301}"
    #expect(before.mountPath == path)
    #expect(!before.mountPath.utf8.elementsEqual(path.utf8))
    fixture.records[1].mount?.path = path
    await probe.replace(fixture)
    let changed = await catalog.refresh()
    let after = try #require(changed.disks.last?.volume?.mount)
    #expect(after.disk == before.disk && after.filesystemID == before.filesystemID)
    #expect(after.mountID != before.mountID)
    #expect(after.generation > before.generation)
    #expect(after.mountPath.utf8.elementsEqual(path.utf8))
    let unchanged = await catalog.refresh()
    #expect(unchanged.disks.last?.volume?.mount == after)
    await catalog.stop()
}

// MARK: - Selected FAT partition telemetry

private func fatFixture() -> ProbeResult {
    var result = externalFixture()
    result.records[0].geometry = DiskGeometry(sizeBytes: 2_147_483_648, logicalSectorSize: 512, physicalSectorSize: 4096)
    result.records[1].geometry = DiskGeometry(sizeBytes: 1_073_741_824, logicalSectorSize: 512, physicalSectorSize: 4096)
    result.records[1].extent = PartitionExtent(startBytes: 1_048_576, lengthBytes: 1_073_741_824, typeIdentifier: "data")
    return result
}

private actor FATFixtureProbe: CatalogProbe {
    let gate: UnmountGate?
    let provisional: Bool
    var observations = fatFixture()
    var requests = [BootInspectionRequest]()

    init(gate: UnmountGate? = nil, provisional: Bool = false) {
        self.gate = gate
        self.provisional = provisional
    }
    func read() -> ProbeResult { observations }
    func replace(_ result: ProbeResult) { observations = result }

    func readHeader(_ request: BootInspectionRequest) async -> InspectedBootHeader? {
        requests.append(request)
        await gate?.wait()
        if provisional {
            return FATBootSectorProbe.inspect(exfatBootSector(), partitionSizeBytes: request.geometry.sizeBytes).map(InspectedBootHeader.fat)
        }
        return request.inspect { offset, count in
            offset == 0 ? exfatBootRegions() : Data(repeating: 0, count: count)
        }
    }
}

private func fatCatalog(_ probe: FATFixtureProbe) -> DiskCatalog {
    let clock = InspectionClock()
    return DiskCatalog(probe: probe, events: FixtureEvents(), now: { clock.now() },
                       waitForInspection: { clock.advance(to: $0) })
}

@Test func inspectionBindsPartitionGeometryParentAndRegistryBeforeReading() async throws {
    let probe = FATFixtureProbe()
    let catalog = fatCatalog(probe)
    let snapshot = await catalog.refresh()
    let target = try #require(snapshot.disks.first { $0.kind == .partition }?.identity)
    let fat = try #require(FATInspectionRequest(target: target, in: snapshot))
    let request = fat.boot
    #expect(FATInspectionRequest(target: request.parent, in: snapshot) == nil)
    #expect(await catalog.inspectFAT(fat)?.filesystemKind == .exfat)
    #expect(await probe.requests == [request])
    var media = MediaObservation(registryID: 21, wholeBSDName: "disk20", isWhole: false,
                                 sizeBytes: request.geometry.sizeBytes, baseBytes: request.extent.startBytes)
    var whole = MediaObservation(registryID: 20, wholeBSDName: "disk20", isWhole: true,
                                 sizeBytes: request.parentGeometry.sizeBytes)
    #expect(request.matches(partition: media, whole: whole))
    #expect(request.accepts(logical: 512, physical: 4096))
    #expect(!request.accepts(logical: 4096, physical: 4096))
    #expect(!request.accepts(logical: 512, physical: 512))
    whole.registryID = 200
    #expect(!request.matches(partition: media, whole: whole))
    whole.registryID = 20
    media.baseBytes = 4096
    #expect(!request.matches(partition: media, whole: whole))
    media.baseBytes = request.extent.startBytes
    media.registryID = 22
    #expect(!request.matches(partition: media, whole: whole))
    await catalog.stop()
    #expect(await catalog.inspectFAT(fat) == nil)
    #expect(await probe.requests == [request])
}

@Test func inspectionRefusesUncertainTopologyGeometryAndProtection() async throws {
    let probe = FATFixtureProbe()
    let catalog = fatCatalog(probe)
    let snapshot = await catalog.refresh()
    let target = try #require(snapshot.disks.first { $0.kind == .partition }?.identity)
    let initial = try #require(FATInspectionRequest(target: target, in: snapshot))
    let invalid: [(inout ProbeResult) -> Void] = [
        { $0.observationsCurrent = false },
        { $0.protectionComplete = false },
        { $0.records[0].protection = [.startup] },
        { $0.records[0].isInternal = true },
        { $0.records[1].registryID = 20 },
        { $0.records[1].registryID = nil },
        { $0.records[1].topologyComplete = false },
        { $0.records[1].geometry = nil },
        { $0.records[1].extent = nil },
        { $0.records[1].extent = PartitionExtent(startBytes: UInt64.max, lengthBytes: 1_073_741_824, typeIdentifier: "data") },
        { $0.records[1].extent = PartitionExtent(startBytes: 4096, lengthBytes: 4096, typeIdentifier: "data") },
        {
            $0.records[1].geometry = DiskGeometry(sizeBytes: 524_288, logicalSectorSize: 512, physicalSectorSize: 4096)
            $0.records[1].extent = PartitionExtent(startBytes: 1_048_576, lengthBytes: 524_288, typeIdentifier: "data")
        },
        { $0.records[1].filesystem = .ntfs },
        { $0.records[1].encryption = .encrypted },
        { $0.records[1].name = "disk201s1" }
    ]
    for mutate in invalid {
        var observations = fatFixture()
        mutate(&observations)
        await probe.replace(observations)
        let current = await catalog.refresh()
        if let node = current.disks.first(where: { $0.kind == .partition }) {
            #expect(FATInspectionRequest(target: node.identity, in: current) == nil)
        }
        #expect(await catalog.inspectFAT(initial) == nil)
    }
    #expect(await probe.requests.isEmpty)
    await catalog.stop()
}

@Test func inspectionRejectsMissingAndConflictingHeaders() async throws {
    let catalog = fatCatalog(FATFixtureProbe())
    let snapshot = await catalog.refresh()
    let target = try #require(snapshot.disks.first { $0.kind == .partition }?.identity)
    let request = try #require(BootInspectionRequest(target: target, in: snapshot))
    let prefix = exfatBootRegions()
    let none = Data(repeating: 0, count: 4096)
    func inspect(_ sample: Data?, _ btrfs: Data?) -> InspectedBootHeader? {
        request.inspect { offset, _ in offset == 0 ? sample : btrfs }
    }
    #expect(inspect(nil, none) == nil)
    #expect(inspect(prefix, nil) == nil)
    #expect(inspect(prefix, none.dropLast()) == nil)
    #expect(inspect(prefix.dropLast(), none) == nil)
    #expect(inspect(prefix.prefix(4096), none) == nil)
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/LinuxSuperblocks")
    let btrfs = try Data(contentsOf: fixtures.appending(path: "btrfs.bin"))
    #expect(inspect(prefix, btrfs) == nil)
    var conflicting = prefix
    conflicting.replaceSubrange(1024..<2048, with: try Data(contentsOf: fixtures.appending(path: "ext4.bin")))
    // Use ext4 without its optional metadata checksum. Its checksum word
    // would occupy exactly the same bytes as an extended boot signature.
    conflicting[1024 + 101] &= ~0x04
    for end in [1536, 2048] {
        conflicting.replaceSubrange((end - 4)..<end, with: [0, 0, 0x55, 0xaa])
    }
    #expect(LinuxSuperblockProbe.ext(conflicting[1024..<2048], partitionSize: request.geometry.sizeBytes) == .ext4)
    sealExFATFixture(&conflicting, sector: 512)
    #expect(FATBootSectorProbe.inspectExFATBootRegions(conflicting, sectorSize: 512,
            partitionSizeBytes: request.geometry.sizeBytes, partitionStartBytes: request.extent.startBytes) != nil)
    #expect(inspect(conflicting, none) == nil)
    let good = inspect(prefix, none)
    #expect(good?.filesystemKind == .exfat)
    await catalog.stop()
}

@Test func inspectionDiscardsAReplacedAttachmentDuringRead() async throws {
    let gate = UnmountGate()
    let probe = FATFixtureProbe(gate: gate)
    let catalog = fatCatalog(probe)
    let initial = await catalog.refresh()
    let target = try #require(initial.disks.first { $0.kind == .partition }?.identity)
    let request = try #require(FATInspectionRequest(target: target, in: initial))
    let flight = Task { await catalog.inspectFAT(request) }
    await gate.waitUntilStarted()
    var replacement = fatFixture()
    replacement.records[1].registryID = 99
    await probe.replace(replacement)
    let latest = await catalog.refresh()
    await gate.finish()
    #expect(await flight.value == nil)
    #expect(FATInspectionRequest(target: target, in: latest) == nil)
    #expect(await catalog.inspectFAT(request) == nil)
    #expect(await probe.requests == [request.boot])
    await catalog.stop()
}

@Test func inspectionRequiresVerifiedExFATHeaderFromCatalogProbe() async throws {
    let catalog = fatCatalog(FATFixtureProbe(provisional: true))
    let snapshot = await catalog.refresh()
    let target = try #require(snapshot.disks.first { $0.kind == .partition }?.identity)
    let request = try #require(FATInspectionRequest(target: target, in: snapshot))
    #expect(await catalog.inspectFAT(request) == nil)
    await catalog.stop()
}

@Test func inspectionReadRangesFollowOnlyTheSelectedGeometry() async throws {
    for (filesystem, logical) in [(FilesystemKind.fat16, 512), (.exfat, 512), (.exfat, 4096)] {
        var fixture = fatFixture()
        for index in [0, 1] {
            let size = try #require(fixture.records[index].geometry?.sizeBytes)
            fixture.records[index].geometry = DiskGeometry(sizeBytes: size, logicalSectorSize: UInt32(logical),
                                                          physicalSectorSize: 4096)
        }
        fixture.records[1].filesystem = filesystem
        let probe = FATFixtureProbe()
        await probe.replace(fixture)
        let catalog = fatCatalog(probe)
        let snapshot = await catalog.refresh()
        let target = try #require(snapshot.disks.first { $0.kind == .partition }?.identity)
        let request = try #require(BootInspectionRequest(target: target, in: snapshot))
        let sample = filesystem == .exfat ? exfatBootRegions(sector: logical) :
            fat16BootSector() + Data(repeating: 0, count: 3584)
        var reads = [Range<Int>]()
        let result = request.inspect { offset, count in
            reads.append(offset..<(offset + count))
            return offset == 0 ? (Data([0]) + sample).dropFirst() : Data(repeating: 0, count: count)
        }
        #expect(result?.filesystemKind == filesystem)
        let expected = logical == 4096 ? [0..<98304] : [0..<sample.count, 65536..<69632]
        #expect(reads == expected)
        if logical == 4096 {
            let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appending(path: "Fixtures/LinuxSuperblocks/btrfs.bin")
            var btrfs = try Data(contentsOf: path)
            // Preserve the exFAT extended signature and the independently
            // calculated Btrfs CRC32C for the modified 4 KiB fixture.
            btrfs.replaceSubrange(4092..<4096, with: [0, 0, 0x55, 0xaa])
            btrfs.replaceSubrange(0..<4, with: [0xbb, 0xa3, 0x05, 0xfb])
            #expect(LinuxSuperblockProbe.btrfs(btrfs, partitionSize: request.geometry.sizeBytes) == .btrfs)
            var overlap = sample
            overlap.replaceSubrange(65536..<69632, with: btrfs)
            sealExFATFixture(&overlap, sector: logical)
            #expect(FATBootSectorProbe.inspectExFATBootRegions(overlap, sectorSize: 4096,
                partitionSizeBytes: request.geometry.sizeBytes, partitionStartBytes: request.extent.startBytes) != nil)
            let ambiguous = request.inspect { offset, _ in offset == 0 ? overlap : Data(repeating: 0, count: 4096) }
            #expect(ambiguous == nil)
        }
        await catalog.stop()
    }
}

// MARK: - Selected NTFS boot geometry

struct NTFSInspectionChecks {
    private let partitionBytes: UInt64 = 1_073_741_824
    private let blank = Data(repeating: 0, count: 4096)

    private func observation(logical: UInt16 = 512, mounted: Bool = true) -> ProbeResult {
        var result = externalFixture(mounted: mounted)
        result.records[0].geometry = .init(sizeBytes: partitionBytes * 2, logicalSectorSize: UInt32(logical),
                                           physicalSectorSize: 4096)
        result.records[1].geometry = .init(sizeBytes: partitionBytes, logicalSectorSize: UInt32(logical),
                                           physicalSectorSize: 4096)
        result.records[1].extent = .init(startBytes: 1_048_576, lengthBytes: partitionBytes, typeIdentifier: "data")
        result.records[1].filesystem = .ntfs
        return result
    }

    private func prefix(logical: UInt16 = 512) -> Data {
        // Leave a sector outside the BPB-reported size. No metadata-derived
        // location (including a possible backup boot sector) should be read.
        validNTFSBootSector(partitionSectors: partitionBytes / UInt64(logical) - 1, bytesPerSector: logical)
            + Data(repeating: 0, count: 3584)
    }

    private actor Probe: CatalogProbe {
        private var result: ProbeResult
        private let reply: InspectedBootHeader?
        private var replaceDuringRead: DiskCatalog?
        private(set) var reads = 0

        init(_ result: ProbeResult, reply: InspectedBootHeader? = nil) {
            self.result = result
            self.reply = reply
        }

        func read() -> ProbeResult { result }
        func replace(_ value: ProbeResult) { result = value }
        func replaceOnNextRead(in catalog: DiskCatalog) { replaceDuringRead = catalog }

        func readHeader(_ request: BootInspectionRequest) async -> InspectedBootHeader? {
            reads += 1
            if let catalog = replaceDuringRead {
                replaceDuringRead = nil
                result.records[1].registryID = 99
                _ = await catalog.refresh()
            }
            return reply
        }
    }

    private func catalog(_ probe: Probe) -> DiskCatalog {
        let clock = InspectionClock()
        return DiskCatalog(probe: probe, events: FixtureEvents(), now: { clock.now() },
                           waitForInspection: { clock.advance(to: $0) })
    }

    private func selection(in snapshot: CatalogSnapshot) throws -> BootInspectionRequest {
        let disk = try #require(snapshot.disks.first { $0.kind == .partition })
        #expect(FATInspectionRequest(target: disk.identity, in: snapshot) == nil)
        return try #require(BootInspectionRequest(target: disk.identity, in: snapshot))
    }

    @Test func readsOnlyTwoFixedRangesForEitherLogicalSectorSize() async throws {
        for logical: UInt16 in [512, 4096] {
            let sample = prefix(logical: logical)
            let expected = try #require(NTFSBootSectorProbe.inspect(sample, partitionSizeBytes: partitionBytes))
            let probe = Probe(observation(logical: logical, mounted: logical == 512), reply: .ntfs(expected))
            let catalog = catalog(probe)
            let request = try selection(in: await catalog.refresh())
            var reads: [Range<Int>] = []
            let header = request.inspect { offset, count in
                reads.append(offset..<(offset + count))
                // Retain a nonzero Data.startIndex on both samples.
                return (Data([0]) + (offset == 0 ? sample : blank)).dropFirst()
            }
            #expect(reads == [0..<4096, 65536..<69632])
            guard case .ntfs(let geometry)? = header else {
                Issue.record("Expected selected NTFS geometry")
                await catalog.stop()
                return
            }
            #expect(geometry == expected)
            #expect(geometry.bytesPerSector == logical)
            #expect(geometry.clusterSizeBytes == 4096)
            #expect(geometry.volumeSizeBytes == partitionBytes - UInt64(logical))
            #expect(geometry.fileRecordSizeBytes == 1024 && geometry.indexBufferSizeBytes == 4096)
            #expect(await probe.reads == 0)
            let result = await catalog.inspectBoot(request)
            if case .ntfs(let delivered)? = result { #expect(delivered == geometry) }
            else { Issue.record("Catalog did not deliver the selected NTFS geometry") }
            await catalog.stop()
            #expect(await catalog.inspectBoot(request) == nil)
            #expect(await probe.reads == 1)
        }
    }

    @Test func rejectsIncompleteConflictingOrEncryptedSamples() async throws {
        let catalog = catalog(Probe(observation()))
        let request = try selection(in: await catalog.refresh())
        let sample = prefix()
        func inspect(_ first: Data?, _ second: Data?) -> InspectedBootHeader? {
            request.inspect { offset, _ in offset == 0 ? first : second }
        }
        #expect(inspect(nil, blank) == nil)
        #expect(inspect(sample.dropLast(), blank) == nil)
        #expect(inspect(sample, nil) == nil)
        #expect(inspect(sample, blank.dropLast()) == nil)
        #expect(inspect(prefix(logical: 4096), blank) == nil)
        let oversized = validNTFSBootSector(partitionSectors: partitionBytes / 512 + 1) + sample.dropFirst(512)
        #expect(inspect(oversized, blank) == nil)

        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/LinuxSuperblocks")
        let btrfs = try Data(contentsOf: fixtures.appending(path: "btrfs.bin"))
        #expect(LinuxSuperblockProbe.btrfs(btrfs, partitionSize: partitionBytes) == .btrfs)
        #expect(inspect(sample, btrfs) == nil)
        var dual = sample
        dual.replaceSubrange(1024..<2048, with: try Data(contentsOf: fixtures.appending(path: "ext4.bin")))
        #expect(BoundedFilesystemProbe.recognize(prefix: dual, btrfsSuperblock: blank,
                                                 partitionSize: partitionBytes).conflicting)
        #expect(inspect(dual, blank) == nil)

        var fve = sample
        fve.replaceSubrange(3..<11, with: "-FVE-FS-".utf8)
        fve.replaceSubrange(160..<176, with: [0x3b, 0x4d, 0xa8, 0x92, 0x80, 0xdd, 0x0e, 0x4d,
                                             0x9e, 0x4e, 0xb1, 0xe3, 0x28, 0x4e, 0xae, 0xd8])
        for index in 0..<3 { fve[177 + 8 * index] = UInt8(16 * (index + 1)) }
        #expect(BitLockerBootSectorProbe.recognize(fve, partitionSize: partitionBytes) == .bitlocker)
        #expect(inspect(fve, blank) == nil)
        await catalog.stop()
    }

    @Test func refusesMismatchedTypedRepliesAndUnsafeSelections() async throws {
        let other = try #require(NTFSBootSectorProbe.inspect(prefix(logical: 4096), partitionSizeBytes: partitionBytes))
        let probe = Probe(observation(), reply: .ntfs(other))
        let catalog = catalog(probe)
        let request = try selection(in: await catalog.refresh())
        #expect(!request.accepts(.ntfs(other)))
        #expect(!request.accepts(.fat(.fat16(bytesPerSector: 512, clusterSizeBytes: 4096, clusterCount: 5000))))
        #expect(await catalog.inspectBoot(request) == nil)
        let invalid: [(inout ProbeResult) -> Void] = [
            { $0.observationsCurrent = false }, { $0.protectionComplete = false },
            { $0.records[0].protection = [.startup] }, { $0.records[1].encryption = .encrypted },
            { $0.records[1].filesystem = .bitlocker }, { $0.records[1].registryID = nil },
            { $0.records[1].geometry = .init(sizeBytes: 524_288, logicalSectorSize: 512, physicalSectorSize: 4096)
              $0.records[1].extent = .init(startBytes: 1_048_576, lengthBytes: 524_288, typeIdentifier: "data") }
        ]
        for mutate in invalid {
            var value = observation()
            mutate(&value)
            await probe.replace(value)
            let snapshot = await catalog.refresh()
            for node in snapshot.disks { #expect(BootInspectionRequest(target: node.identity, in: snapshot) == nil) }
        }
        #expect(await probe.reads == 1)
        await catalog.stop()
    }

    @Test func revisionUUIDsAndReplacementInvalidateTheRightScope() async throws {
        let valid = try #require(NTFSBootSectorProbe.inspect(prefix(), partitionSizeBytes: partitionBytes))
        let probe = Probe(observation(), reply: .ntfs(valid))
        let catalog = catalog(probe)
        let initial = try selection(in: await catalog.refresh())
        let refreshed = try selection(in: await catalog.refresh())
        #expect(initial != refreshed)
        #expect(initial.hasSameTarget(as: refreshed))
        #expect(await catalog.inspectBoot(initial) == nil)
        var changed = observation()
        changed.records[1].volumeUUID = "different-volume"
        await probe.replace(changed)
        let volume = try selection(in: await catalog.refresh())
        #expect(!volume.hasSameTarget(as: refreshed))
        changed.records[1].partitionUUID = "different-partition"
        await probe.replace(changed)
        let partition = try selection(in: await catalog.refresh())
        #expect(!partition.hasSameTarget(as: volume))
        #expect(await probe.reads == 0)
        await probe.replaceOnNextRead(in: catalog)
        #expect(await catalog.inspectBoot(partition) == nil)
        #expect(await catalog.inspectBoot(partition) == nil)
        let replacement = try selection(in: await catalog.refresh())
        #expect(!replacement.hasSameTarget(as: partition))
        #expect(await probe.reads == 1)
        await catalog.stop()
    }
}
