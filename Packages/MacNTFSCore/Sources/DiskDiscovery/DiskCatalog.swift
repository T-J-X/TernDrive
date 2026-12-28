import DiskDomain
import Foundation

/// A user-context, read-only catalog. Helper processes must instantiate their own catalog and revalidate at use.
public actor DiskCatalog {
    private let probe: any CatalogProbe
    private let events: any CatalogEvents
    private let cacheDuration: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let waitForInspection: @Sendable (ContinuousClock.Instant) async throws -> Void
    private var attachments = AttachmentRegistry()
    private var mounts: [String: (observation: ObservedMount, identity: MountIdentity)] = [:]
    private var latest = CatalogSnapshot(revision: 0, disks: [])
    private var messages: [String] = []
    private var subscribers: [UUID: AsyncStream<CatalogSnapshot>.Continuation] = [:]
    private var eventTask: Task<Void, Never>?
    private var pollingTask: Task<Void, Never>?
    private var scheduledRefresh: Task<Void, Never>?
    private struct Inspection {
        let id = UUID()
        let eventRevision: UInt64
        let lifecycle: UUID
        let task: Task<ProbeResult, Never>
        var waiters = 1
    }
    private var inFlight: Inspection?
    private var startupWaiters: [CheckedContinuation<Void, Never>]?
    private var eventCleanup: Task<Void, Never>?
    private var shutdown: Task<Void, Never>?
    private static let missingEvents = "Disk Arbitration notifications are unavailable. Disk operations remain disabled."
    private var lastSequence: UInt64 = 0
    private var eventRevision: UInt64 = 0
    private var lifecycle = UUID()
    private var running = false
    private var stopped = false
    private var lastInstalled: ContinuousClock.Instant?
    private var firstCompletedObservationRevision: UInt64?
    private var lastCompletedObservationRevision: UInt64?
    private var inspectionNotBefore: ContinuousClock.Instant?

    #if os(macOS)
    /// Creates an independent discovery epoch; no daemon registration, mount, write probe, or disk mutation occurs.
    public init(helperEpoch: UUID = UUID()) {
        probe = ReadOnlyProbe()
        events = DiskEvents()
        attachments = AttachmentRegistry(helperEpoch: helperEpoch)
        cacheDuration = .seconds(1)
        now = { .now }
        waitForInspection = { try await Task.sleep(until: $0, clock: .continuous) }
    }
    #endif

    /// Changes after an event gap. Helper coordinators must reject plans issued under a previous epoch.
    public var helperEpoch: UUID { attachments.helperEpoch }

    init(probe: any CatalogProbe, events: any CatalogEvents, cacheDuration: Duration = .zero,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         waitForInspection: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = {
             try await Task.sleep(until: $0, clock: .continuous)
         }) {
        self.probe = probe
        self.events = events
        self.cacheDuration = cacheDuration
        self.now = now
        self.waitForInspection = waitForInspection
    }

    /// Full snapshots are coalesced to the newest value. Consumers need no delta reconstruction after a dropped value.
    public func snapshots() async -> AsyncStream<CatalogSnapshot> {
        await startIfNeeded()
        let token = UUID()
        let (stream, continuation) = AsyncStream<CatalogSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        guard running, !Task.isCancelled else { continuation.finish(); return stream }
        subscribers[token] = continuation
        continuation.yield(latest)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(token) }
        }
        return stream
    }

    /// Refreshes current observations. Failures replace old data with an explicit incomplete catalog.
    @discardableResult
    public func refresh() async -> CatalogSnapshot {
        await refresh(after: nil)
    }

    /// A user request requires a completed observation newer than the one on screen.
    /// Concurrent callers may share that observation, including an explicit failure.
    @discardableResult
    public func refreshForUser() async -> CatalogSnapshot {
        await refresh(after: latest.revision)
    }

    private func canReuseObservation(after revision: UInt64?) -> Bool {
        if let revision {
            return latest.revision > revision && latest.revision == lastCompletedObservationRevision
        }
        guard latest.observationsCurrent, let lastInstalled else { return false }
        return lastInstalled.duration(to: now()) < cacheDuration
    }

    private func refresh(after revision: UInt64?) async -> CatalogSnapshot {
        await startIfNeeded()
        guard running, !Task.isCancelled, !canReuseObservation(after: revision) else { return latest }
        let first = await refreshOnce(after: revision)
        // DA initially emits every existing attachment. A scan overlapping that startup burst
        // cannot be installed, but its caller should get one bounded opportunity at a coherent scan.
        // A manual request may also overlap a later event that retains old rows.
        if first.disks.isEmpty || revision != nil, !first.observationsCurrent,
           first.revision != lastCompletedObservationRevision, running, !Task.isCancelled {
            return await refreshOnce(after: revision)
        }
        return first
    }

    private func refreshOnce(after revision: UInt64?) async -> CatalogSnapshot {
        guard running, !Task.isCancelled else { return latest }
        let waitingLifecycle = lifecycle
        if inFlight == nil, let notBefore = inspectionNotBefore, now() < notBefore {
            // Immediate callers share the event coalescing window used by scheduled refreshes.
            // Wait at most one 200 ms window; continuing churn returns an invalidated snapshot.
            do { try await waitForInspection(notBefore) }
            catch { return latest }
            guard running, lifecycle == waitingLifecycle else { return latest }
            if inFlight == nil, let next = inspectionNotBefore, now() < next { return latest }
        }
        guard running, !Task.isCancelled else { return latest }
        // Another caller may have installed a result while this caller
        // was suspended in the settling window or draining an obsolete flight.
        if canReuseObservation(after: revision) { return latest }
        let flight: Inspection
        if let active = inFlight {
            inFlight?.waiters += 1
            flight = active
        } else {
            let probe = probe
            flight = Inspection(eventRevision: eventRevision, lifecycle: lifecycle,
                                task: Task { await probe.read() })
            inFlight = flight
        }
        let result = await flight.task.value
        guard running, flight.lifecycle == lifecycle, inFlight?.id == flight.id else { return latest }
        // A cancelled caller cannot install a result, or discard it on behalf of
        // another caller that is still waiting on the same read-only inspection.
        if Task.isCancelled {
            inFlight?.waiters -= 1
            if inFlight?.waiters == 0 { inFlight = nil }
            return latest
        }
        inFlight = nil
        guard flight.eventRevision == eventRevision else {
            publishInvalidation()
            scheduleRefresh()
            return latest
        }
        install(result)
        return latest
    }

    /// A stale selection, device change, or incomplete read yields no header.
    /// This call never elevates privileges or requests a helper operation.
    public func inspectFAT(_ request: FATInspectionRequest) async -> FATBootSectorProbe.ProbedVolume? {
        guard case .fat(let header) = await inspectBoot(request.boot) else { return nil }
        return header
    }

    /// Only the explicitly selected partition is re-read. No mount or helper is requested.
    public func inspectBoot(_ request: BootInspectionRequest) async -> InspectedBootHeader? {
        func current() -> Bool {
            running && !stopped && !Task.isCancelled &&
            BootInspectionRequest(target: request.partition, in: latest) == request
        }
        guard current(), let result = await probe.readHeader(request), current(), request.accepts(result) else { return nil }
        return result
    }

    /// Non-sensitive discovery failures suitable for a diagnostics panel.
    public func diagnostics() -> [String] { messages }

    /// Distinguishes initial invalidations from a completed observation, including a failed probe.
    /// The revision bound prevents a later completion from being applied to an older streamed snapshot.
    public func hasCompletedObservation(through revision: UInt64) -> Bool {
        firstCompletedObservationRevision.map { $0 <= revision } ?? false
    }

    /// Permanently closes this catalog, drains callbacks, ends subscribers, and invalidates its attachment epoch.
    /// Construct a new catalog for a subsequent session.
    public func stop() async {
        if stopped {
            await shutdown?.value
            await eventCleanup?.value
            return
        }
        stopped = true
        let wasRunning = running
        running = false
        lifecycle = UUID()
        let waiting = startupWaiters ?? []
        startupWaiters = nil
        for caller in waiting { caller.resume() }
        // Revoke authority before the first suspension, including when the
        // underlying inspection ignores cancellation. All callers share its drain.
        attachments.invalidateAll()
        mounts.removeAll()
        latest = CatalogSnapshot(revision: latest.revision + 1, disks: [])
        publish()
        for continuation in subscribers.values { continuation.finish() }
        subscribers.removeAll()
        eventTask?.cancel(); eventTask = nil
        pollingTask?.cancel(); pollingTask = nil
        scheduledRefresh?.cancel(); scheduledRefresh = nil
        let inspection = inFlight?.task
        inFlight = nil
        inspection?.cancel()
        let cleanup = Task {
            _ = await inspection?.value
            if wasRunning { await stopEvents() }
            else { await eventCleanup?.value }
        }
        shutdown = cleanup
        await cleanup.value
    }

    private func stopEvents() async {
        // A late successful registration can race the original stop. Drain it
        // after any outstanding unregister, without overlapping callback cleanup.
        let previous = eventCleanup
        let events = events
        let cleanup = Task {
            if let previous { await previous.value }
            await events.stop()
        }
        eventCleanup = cleanup
        await cleanup.value
    }

    private func startIfNeeded() async {
        // No probe may run while notification registration is unresolved. If the
        // starter cancels, a remaining caller can retry after cleanup has drained.
        while startupWaiters != nil, !stopped, !Task.isCancelled {
            await withCheckedContinuation { (caller: CheckedContinuation<Void, Never>) in
                startupWaiters?.append(caller)
            }
        }
        guard !running, !stopped, !Task.isCancelled else { return }
        startupWaiters = []
        defer {
            let waiting = startupWaiters ?? []
            startupWaiters = nil
            for caller in waiting { caller.resume() }
        }
        running = true
        lifecycle = UUID()
        inspectionNotBefore = now().advanced(by: .milliseconds(200))
        let startingLifecycle = lifecycle
        let stream = await events.start()
        guard running, lifecycle == startingLifecycle, !Task.isCancelled else {
            running = false
            if stream != nil { await stopEvents() }
            return
        }
        if let stream {
            eventTask = Task { [weak self] in
                for await event in stream {
                    guard !Task.isCancelled else { break }
                    await self?.receive(event)
                }
                if !Task.isCancelled { await self?.eventsEnded(during: startingLifecycle) }
            }
        } else { messages = [Self.missingEvents] }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { break }
                _ = await self?.refresh()
            }
        }
        scheduleRefresh()
    }

    private func eventsEnded(during activeLifecycle: UUID) {
        guard running, activeLifecycle == lifecycle else { return }
        // An unexpected stream end has no final event. A later polling read
        // can refresh display data but cannot prove uninterrupted ownership.
        eventTask = nil
        eventRevision += 1
        inFlight?.task.cancel()
        attachments.invalidateAll()
        mounts.removeAll()
        messages = [Self.missingEvents]
        latest = CatalogSnapshot(revision: latest.revision + 1, disks: [])
        publish()
        scheduleRefresh()
    }

    private func receive(_ event: DiskEvent) {
        guard running else { return }
        eventRevision += 1
        inspectionNotBefore = now().advanced(by: .milliseconds(200))
        // This flight can no longer be installed. Stop only its read-only inspection;
        // retain ownership until it drains, so concurrent refreshes still share one flight.
        inFlight?.task.cancel()
        if event.sequence != lastSequence + 1 {
            attachments.invalidateAll()
            mounts.removeAll()
            latest = CatalogSnapshot(revision: latest.revision, disks: [])
            messages = ["A Disk Arbitration event gap invalidated all attachment identities."]
        }
        lastSequence = event.sequence
        if event.kind == .disappeared {
            if let name = event.bsdName {
                attachments.detach(bsdName: name)
                mounts[name] = nil
                var removed = Set(latest.disks.filter { $0.identity.bsdName == name }.map(\.id))
                var priorCount = -1
                while priorCount != removed.count {
                    priorCount = removed.count
                    for disk in latest.disks where !removed.isDisjoint(with: disk.parentIDs) { removed.insert(disk.id) }
                }
                for disk in latest.disks where removed.contains(disk.id) {
                    attachments.detach(bsdName: disk.identity.bsdName)
                    mounts[disk.identity.bsdName] = nil
                }
                latest = CatalogSnapshot(revision: latest.revision,
                    disks: latest.disks.filter { !removed.contains($0.id) }, observedAt: latest.observedAt)
            } else {
                attachments.invalidateAll()
                mounts.removeAll()
                latest = CatalogSnapshot(revision: latest.revision, disks: [])
            }
        } else if event.kind == .changed {
            // Remounts can reuse fsid and path. Without a locator we cannot
            // narrow the invalidation to one mount, even if the next read agrees.
            if let name = event.bsdName { mounts[name] = nil }
            else { mounts.removeAll() }
        }
        // Even a description change may mean topology or protection changed. Old data is immediately non-actionable.
        publishInvalidation()
        scheduleRefresh()
    }

    private func scheduleRefresh() {
        guard scheduledRefresh == nil, running else { return }
        scheduledRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            await self?.runScheduledRefresh()
        }
    }

    private func runScheduledRefresh() async {
        guard running, !Task.isCancelled else { return }
        scheduledRefresh = nil
        _ = await refresh()
    }

    private func publishInvalidation() {
        latest = CatalogSnapshot(revision: latest.revision + 1, disks: latest.disks,
                                 observedAt: latest.observedAt, protectionComplete: false)
        publish()
    }

    private func install(_ result: ProbeResult) {
        messages = result.diagnostics
        if eventTask == nil { messages.append(Self.missingEvents) }
        let names = Set(result.records.map(\.name))
        for old in latest.disks where !names.contains(old.identity.bsdName) {
            attachments.detach(bsdName: old.identity.bsdName)
            mounts[old.identity.bsdName] = nil
        }
        var identities: [String: DiskIdentity] = [:]
        for record in result.records {
            identities[record.name] = try? attachments.observe(bsdName: record.name, registryEntryID: record.registryID)
        }
        let disks = result.records.compactMap { record -> DiskSnapshot? in
            guard let identity = identities[record.name] else { return nil }
            let mount = mountIdentity(record.mount, disk: identity)
            let volume: VolumeSnapshot? = record.filesystem != nil || mount != nil || record.volumeUUID != nil
                ? VolumeSnapshot(filesystem: record.filesystem ?? .unknown, label: record.label, uuid: record.volumeUUID,
                                 mount: mount, freeBytes: record.mount?.freeBytes, encryption: record.encryption)
                : nil
            return DiskSnapshot(identity: identity, displayName: record.displayName, kind: record.kind,
                parentIDs: record.parents.compactMap { identities[$0]?.attachmentID }, geometry: record.geometry,
                isInternal: record.isInternal, isRemovable: record.isRemovable, isWritable: record.isWritable,
                transport: record.transport, partitionScheme: record.scheme, partitionExtent: record.extent,
                partitionUUID: record.partitionUUID, volume: volume, protectionReasons: record.protection,
                topologyComplete: record.topologyComplete && record.parents.allSatisfy { identities[$0] != nil })
        }
        latest = CatalogSnapshot(revision: latest.revision + 1, disks: disks,
            protectionComplete: result.protectionComplete && disks.count == result.records.count && eventTask != nil,
            observationsCurrent: result.observationsCurrent && disks.count == result.records.count && eventTask != nil)
        if firstCompletedObservationRevision == nil { firstCompletedObservationRevision = latest.revision }
        lastCompletedObservationRevision = latest.revision
        lastInstalled = latest.observationsCurrent ? now() : nil
        // A completed failure also covers this window. It is never cached
        // as current or retried automatically by the same refresh.
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        publish()
    }

    private func mountIdentity(_ observation: ObservedMount?, disk: DiskIdentity) -> MountIdentity? {
        guard let observation else { mounts[disk.bsdName] = nil; return nil }
        if let prior = mounts[disk.bsdName], prior.identity.disk == disk,
           prior.observation.filesystemID == observation.filesystemID,
           prior.observation.path.utf8.elementsEqual(observation.path.utf8),
           prior.observation.readOnly == observation.readOnly,
           prior.observation.owner == observation.owner { return prior.identity }
        let mount = MountIdentity(mountID: UUID(), generation: (mounts[disk.bsdName]?.identity.generation ?? 0) + 1,
            disk: disk, filesystemID: observation.filesystemID, mountPath: observation.path,
            accessMode: observation.readOnly ? .readOnly : .readWrite, ownerUserID: observation.owner)
        mounts[disk.bsdName] = (observation, mount)
        return mount
    }

    private func publish() { for continuation in subscribers.values { continuation.yield(latest) } }
    private func removeSubscriber(_ token: UUID) { subscribers[token] = nil }
}
