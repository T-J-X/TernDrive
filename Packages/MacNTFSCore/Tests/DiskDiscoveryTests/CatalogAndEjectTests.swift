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
    func send(sequence: UInt64, kind: DiskEvent.Kind, name: String) {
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
    var observations = fatFixture()
    var requests = [FATInspectionRequest]()

    init(gate: UnmountGate? = nil) { self.gate = gate }
    func read() -> ProbeResult { observations }
    func replace(_ result: ProbeResult) { observations = result }

    func readFAT(_ request: FATInspectionRequest) async -> FATBootSectorProbe.ProbedVolume? {
        requests.append(request)
        await gate?.wait()
        return request.inspect(prefix: exfatBootSector() + Data(repeating: 0, count: 3584),
                               btrfsSuperblock: Data(repeating: 0, count: 4096))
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
    let request = try #require(FATInspectionRequest(target: target, in: snapshot))
    #expect(FATInspectionRequest(target: request.parent, in: snapshot) == nil)
    #expect(await catalog.inspectFAT(request)?.filesystemKind == .exfat)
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
    #expect(await catalog.inspectFAT(request) == nil)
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
    let request = try #require(FATInspectionRequest(target: target, in: snapshot))
    let prefix = exfatBootSector() + Data(repeating: 0, count: 3584)
    let none = Data(repeating: 0, count: 4096)
    #expect(request.inspect(prefix: prefix, btrfsSuperblock: nil) == nil)
    #expect(request.inspect(prefix: prefix, btrfsSuperblock: none.dropLast()) == nil)
    #expect(request.inspect(prefix: prefix.dropLast(), btrfsSuperblock: none) == nil)
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/LinuxSuperblocks")
    let btrfs = try Data(contentsOf: fixtures.appending(path: "btrfs.bin"))
    #expect(request.inspect(prefix: prefix, btrfsSuperblock: btrfs) == nil)
    var conflicting = prefix
    conflicting.replaceSubrange(1024..<2048, with: try Data(contentsOf: fixtures.appending(path: "ext4.bin")))
    #expect(request.inspect(prefix: conflicting, btrfsSuperblock: none) == nil)
    let good = request.inspect(prefix: prefix, btrfsSuperblock: none)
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
    #expect(await probe.requests == [request])
    await catalog.stop()
}
