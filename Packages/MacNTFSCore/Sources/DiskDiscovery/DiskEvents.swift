#if os(macOS)
import DiskArbitration
#endif

import Foundation
import Synchronization

struct DiskEvent: Sendable {
    enum Kind: Sendable { case appeared, disappeared, changed }
    let sequence: UInt64
    let kind: Kind
    let bsdName: String?
}

#if os(macOS)
/// The C callback context owns only a bounded stream continuation and a checked lock-protected counter.
private final class EventContext: Sendable {
    let continuation: AsyncStream<DiskEvent>.Continuation
    private let sequence = Mutex<UInt64>(0)

    init(_ continuation: AsyncStream<DiskEvent>.Continuation) { self.continuation = continuation }

    func emit(_ disk: DADisk, kind: DiskEvent.Kind) {
        let next = sequence.withLock { value in value += 1; return value }
        let name = DADiskGetBSDName(disk).map { String(cString: $0) }
        continuation.yield(.init(sequence: next, kind: kind, bsdName: name))
    }
}

private let appeared: DADiskAppearedCallback = { disk, context in
    guard let context else { return }
    Unmanaged<EventContext>.fromOpaque(context).takeUnretainedValue().emit(disk, kind: .appeared)
}
private let disappeared: DADiskDisappearedCallback = { disk, context in
    guard let context else { return }
    Unmanaged<EventContext>.fromOpaque(context).takeUnretainedValue().emit(disk, kind: .disappeared)
}
private let changed: DADiskDescriptionChangedCallback = { disk, _, context in
    guard let context else { return }
    Unmanaged<EventContext>.fromOpaque(context).takeUnretainedValue().emit(disk, kind: .changed)
}
#endif

/// Owns the DA session and unregisters/drains callbacks before releasing their context.
protocol CatalogEvents: Sendable {
    func start() async -> AsyncStream<DiskEvent>?
    func stop() async
}

#if os(macOS)
actor DiskEvents: CatalogEvents {
    nonisolated let executor = DiscoveryExecutor()
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }
    private var session: DASession?
    private var context: EventContext?

    func start() -> AsyncStream<DiskEvent>? {
        guard session == nil, let session = DASessionCreate(kCFAllocatorDefault) else { return nil }
        let (stream, continuation) = AsyncStream<DiskEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let context = EventContext(continuation)
        self.session = session
        self.context = context
        let pointer = Unmanaged.passUnretained(context).toOpaque()
        DARegisterDiskAppearedCallback(session, nil, appeared, pointer)
        DARegisterDiskDisappearedCallback(session, nil, disappeared, pointer)
        DARegisterDiskDescriptionChangedCallback(session, nil, nil, changed, pointer)
        DASessionSetDispatchQueue(session, executor.queue)
        return stream
    }

    func stop() async {
        guard let session, let context else { return }
        let pointer = Unmanaged.passUnretained(context).toOpaque()
        DAUnregisterCallback(session, unsafeBitCast(appeared, to: UnsafeMutableRawPointer.self), pointer)
        DAUnregisterCallback(session, unsafeBitCast(disappeared, to: UnsafeMutableRawPointer.self), pointer)
        DAUnregisterCallback(session, unsafeBitCast(changed, to: UnsafeMutableRawPointer.self), pointer)
        DASessionSetDispatchQueue(session, nil)
        // Keep context strongly owned until all already-enqueued callback work has drained.
        await withCheckedContinuation { continuation in
            executor.queue.async { continuation.resume() }
        }
        context.continuation.finish()
        self.context = nil
        self.session = nil
    }
}
#endif
