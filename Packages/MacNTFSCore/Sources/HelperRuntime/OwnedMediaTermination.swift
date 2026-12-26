import DiskDomain
import Foundation
import IOKit
import OperationContracts
import Synchronization

/// Records positive termination evidence for one original media object. This does not eject it.
/// Create while the independently admitted device lease is live, before any provider invocation.
final class OwnedMediaTermination {
    private let service: io_service_t
    private let port: IONotificationPortRef
    private let notification: io_iterator_t
    private let callbackQueue: DispatchQueue
    private let evidence: TerminationEvidence

    /// True only after an exact-identity IOKit termination event; absence is never evidence.
    var terminationObserved: Bool { evidence.terminationObserved }

    init(identity: DiskIdentity) throws {
        guard let registryID = identity.registryEntryID,
              let matching = IORegistryEntryIDMatching(registryID) else {
            throw HelperFailure.targetChanged
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { throw HelperFailure.targetChanged }
        var ownsService = true
        defer { if ownsService { IOObjectRelease(service) } }
        guard Self.hasIdentity(service, registryID: registryID),
              let port = IONotificationPortCreate(kIOMainPortDefault) else {
            throw HelperFailure.targetChanged
        }
        var ownsPort = true
        defer { if ownsPort { IONotificationPortDestroy(port) } }
        guard let terminationMatch = IORegistryEntryIDMatching(registryID) else {
            throw HelperFailure.targetChanged
        }
        let evidence = TerminationEvidence(registryID: registryID)
        var notification: io_iterator_t = 0
        let result = IOServiceAddMatchingNotification(
            port, kIOTerminatedNotification, terminationMatch,
            { context, iterator in
                guard let context else { return }
                Unmanaged<TerminationEvidence>.fromOpaque(context).takeUnretainedValue().drain(iterator)
            }, Unmanaged.passUnretained(evidence).toOpaque(), &notification)
        guard result == KERN_SUCCESS, notification != 0 else {
            if notification != 0 { IOObjectRelease(notification) }
            throw HelperFailure.targetChanged
        }
        var ownsNotification = true
        defer { if ownsNotification { IOObjectRelease(notification) } }

        // Matching notifications are not armed until their initial iterator is drained.
        // Recheck the live original afterward: events before registration cannot be recovered.
        evidence.drain(notification)
        guard evidence.acceptsAdmission,
              let currentMatch = IORegistryEntryIDMatching(registryID) else {
            throw HelperFailure.targetChanged
        }
        let current = IOServiceGetMatchingService(kIOMainPortDefault, currentMatch)
        defer { if current != 0 { IOObjectRelease(current) } }
        guard current != 0, Self.hasIdentity(current, registryID: registryID) else {
            throw HelperFailure.targetChanged
        }

        self.service = service
        self.port = port
        self.notification = notification
        self.evidence = evidence
        callbackQueue = DispatchQueue(label: "personal.macntfs.media-termination", qos: .utility)
        ownsService = false; ownsPort = false; ownsNotification = false
        IONotificationPortSetDispatchQueue(port, callbackQueue)
    }

    deinit {
        // Callbacks capture only evidence, never this owner. Serialize cancellation with any
        // running callback and retain its refcon until the notification source is cancelled.
        callbackQueue.sync {
            IONotificationPortSetDispatchQueue(port, nil)
            IOObjectRelease(notification)
            IONotificationPortDestroy(port)
        }
        IOObjectRelease(service)
        withExtendedLifetime(evidence) {}
    }

    private static func hasIdentity(_ service: io_service_t, registryID: UInt64) -> Bool {
        var observed: UInt64 = 0
        return IOObjectConformsTo(service, "IOMedia") != 0 &&
            IORegistryEntryGetRegistryEntryID(service, &observed) == KERN_SUCCESS && observed == registryID
    }

    private final class TerminationEvidence: Sendable {
        private struct State { var terminated = false; var invalid = false }
        private let state = Mutex(State())
        private let registryID: UInt64

        init(registryID: UInt64) { self.registryID = registryID }

        var terminationObserved: Bool { state.withLock { $0.terminated && !$0.invalid } }
        var acceptsAdmission: Bool { state.withLock { !$0.terminated && !$0.invalid } }

        func drain(_ iterator: io_iterator_t) {
            // One exact registry ID can terminate once. Bound a malformed/unstable iterator.
            var observedTermination = false
            for _ in 0..<32 {
                let entry = IOIteratorNext(iterator)
                guard entry != 0 else {
                    let valid = IOIteratorIsValid(iterator) != 0
                    state.withLock {
                        if !valid { $0.invalid = true }
                        else if observedTermination { $0.terminated = true }
                    }
                    return
                }
                let matches = OwnedMediaTermination.hasIdentity(entry, registryID: registryID)
                IOObjectRelease(entry)
                guard matches else {
                    state.withLock { $0.invalid = true }
                    return
                }
                observedTermination = true
            }
            state.withLock { $0.invalid = true }
        }
    }
}
