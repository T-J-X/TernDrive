import Foundation
import DiskDomain
import DriveHealth
import BitLockerAccess
import BootMediaKit

#if os(macOS)
/// Bounded NSData envelopes and credential frames cross XPC; image preparation also accepts
/// an OS-transferred FileHandle. Swift values and source descriptors are validated independently.
@objc public protocol HelperXPCProtocol {
    func exchange(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
    func exchangeImage(_ request: Data, source: FileHandle, withReply reply: @escaping @Sendable (Data) -> Void)
    func exchangeCredential(_ request: Data, credential: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}
#endif

/// Protocol identity is fixed by the app build, never selected by request parameters.
public enum HelperProtocolIdentity {
    public static let version = 2
    public static let serviceName = "personal.macntfs.helper"
    public static let daemonPlist = "personal.macntfs.helper.plist"
    public static let formatRight = "personal.macntfs.format"
    public static let mountRight = "personal.macntfs.mount"
    public static let automaticMountPolicyRight = "personal.macntfs.automatic-mount-policy"
    public static let ejectRight = "personal.macntfs.eject"

    #if os(macOS)
    public static func interface() -> NSXPCInterface {
        let interface = NSXPCInterface(with: HelperXPCProtocol.self)
        let classes = NSSet(object: NSData.self) as! Set<AnyHashable>
        let selector = #selector(HelperXPCProtocol.exchange(_:withReply:))
        interface.setClasses(classes, for: selector, argumentIndex: 0, ofReply: false)
        interface.setClasses(classes, for: selector, argumentIndex: 0, ofReply: true)
        let credentialSelector = #selector(HelperXPCProtocol.exchangeCredential(_:credential:withReply:))
        interface.setClasses(classes, for: credentialSelector, argumentIndex: 0, ofReply: false)
        interface.setClasses(classes, for: credentialSelector, argumentIndex: 1, ofReply: false)
        interface.setClasses(classes, for: credentialSelector, argumentIndex: 0, ofReply: true)
        let imageSelector = #selector(HelperXPCProtocol.exchangeImage(_:source:withReply:))
        interface.setClasses(classes, for: imageSelector, argumentIndex: 0, ofReply: false)
        interface.setClasses(NSSet(object: FileHandle.self) as! Set<AnyHashable>, for: imageSelector, argumentIndex: 1, ofReply: false)
        interface.setClasses(classes, for: imageSelector, argumentIndex: 0, ofReply: true)
        return interface
    }
    #endif
}

/// Closed request vocabulary: no command, executable, environment, source file, or destination path.
public enum HelperRequestBody: Codable, Sendable {
    case handshake(versions: [Int])
    case catalog
    case driveHealth(target: DiskIdentity)
    case bootFlashAvailability
    case prepareBootFlash(target: DiskIdentity, image: BootImageDescriptor)
    case discardBootFlash(planID: UUID)
    case commitBootFlash(planID: UUID, digest: String, authorization: Data)
    case lookupBootFlash(requestID: UUID, planID: UUID, digest: String)
    case bootFlashStatus(operationID: UUID)
    case bootFlashOperations
    case cancelBootFlash(operationID: UUID)
    case reconcileBootFlash(operationID: UUID)
    case bitLockerAvailability
    case unlockBitLocker(target: DiskIdentity, authorization: Data)
    case bitLockerStatus(requestID: UUID)
    case bitLockerOperations
    case unmountBitLocker(operationID: UUID, ejectWhole: Bool)
    case checkFormatAuthorization(Data)
    case beginOwnedImageQualification(authorization: Data)
    case ownedImageQualificationStatus(jobID: UUID)
    case reconcileOwnedImageQualification(jobID: UUID)
    case mountFreshlyFormatted(operationID: UUID, authorization: Data)
    case unmountFreshlyFormatted(operationID: UUID)
    case reconcileFreshlyFormatted(operationID: UUID)
    case mountExisting(intent: ExistingVolumeMountIntent, authorization: ExistingMountAuthorization)
    case existingMountStatus(operationID: UUID)
    case lookupExistingMount(requestID: UUID, digest: String)
    case existingMountOperations
    case finishExistingMount(operationID: UUID, ejectWhole: Bool)
    case reconcileExistingMount(operationID: UUID)
    case configureAutomaticMounts(enabled: Bool, authorization: Data?)
    case automaticMountPolicyStatus
    case driveRulesStatus
    case saveDriveRule(update: DriveRuleUpdate, authorization: Data)
    case removeDriveRule(ruleID: UUID, authorization: Data)
    case beginMaintenance
    case prepareFormat(FormatDraft)
    case commit(planID: UUID, digest: String, authorization: Data)
    case lookupCommit(requestID: UUID, planID: UUID, digest: String)
    case status(operationID: UUID, afterSequence: UInt64)
    case cancel(operationID: UUID)
    case mount(target: DiskIdentity, access: MountAccessMode)
    case unmount(target: DiskIdentity)
    case eject(target: DiskIdentity)
}

/// Request IDs identify one canonical attempt; session IDs originate at the helper.
public struct HelperRequest: Codable, Sendable {
    public let version: Int
    public let requestID: UUID
    public let sessionID: UUID?
    public let body: HelperRequestBody

    public init(version: Int = HelperProtocolIdentity.version, requestID: UUID = UUID(), sessionID: UUID? = nil,
                body: HelperRequestBody) {
        self.version = version; self.requestID = requestID; self.sessionID = sessionID; self.body = body
    }
}

/// Safe error categories, without authorization material or arbitrary provider output.
public enum HelperFailure: String, Error, Codable, Sendable {
    case malformedRequest, incompatibleProtocol, authenticationUnavailable, unauthorizedSession, authorizationDenied
    case serviceUnavailable, signingNotConfigured, providerUnqualified, targetChanged, planExpired, planConsumed
    case planMismatch, limitExceeded, requestIDConflict, operationNotFound, operationBusy, persistenceFailure
    case cannotSafelyCancel, outcomeUnknown, maintenanceMode
}

/// The helper-issued authenticated connection generation, not a caller's asserted identity.
public struct HelperHandshake: Codable, Sendable {
    public let version: Int
    public let sessionID: UUID
    public let helperEpoch: UUID
    public let mutationAvailable: Bool
    public init(version: Int, sessionID: UUID, helperEpoch: UUID, mutationAvailable: Bool) {
        self.version = version; self.sessionID = sessionID; self.helperEpoch = helperEpoch
        self.mutationAvailable = mutationAvailable
    }
}

/// Durable operation phases retain the irreversible boundary independently of process exit.
public enum HelperOperationPhase: String, Codable, Sendable {
    case accepted, unmounting, readyToMutate, mutating, verifying, cancellationPending
    case mountingWritable, mountedWritable, unmountingOwned, unmountedOwned, ejectedOwned
    case reconcilingOwned, externallyRemoved
    case succeeded, cancelledBeforeMutation, failedBeforeMutation, failedAfterMutation, outcomeUnknown
    public var isTerminal: Bool {
        switch self {
        case .succeeded, .cancelledBeforeMutation, .failedBeforeMutation, .failedAfterMutation, .outcomeUnknown, .mountedWritable, .unmountedOwned, .ejectedOwned, .externallyRemoved: true
        default: false
        }
    }
}

/// Preserve the journal phase independently of the app's current eject confirmation.
/// This derived value is never persisted or sent to the helper.
public enum HelperOperationReceiptState: Equatable, Sendable {
    case refused, noReply, recorded(HelperOperationPhase), safeToRemove

    public init(phase: HelperOperationPhase?, rejectedBeforeAdmission: Bool,
                planID: UUID, safeToRemovePlanID: UUID?) {
        if rejectedBeforeAdmission {
            self = .refused
        } else if let phase {
            self = phase == .ejectedOwned && safeToRemovePlanID == planID ? .safeToRemove : .recorded(phase)
        } else {
            self = .noReply
        }
    }
}

/// Read-only recovery of one principal's exact commit attempt. Unknown never permits replay.
/// Rejections are retained for the current helper epoch; admitted operations survive restart.
public enum HelperCommitLookup: Codable, Sendable {
    case inFlight
    case rejected(HelperFailure)
    case journaled(HelperOperationStatus)
    case unknown
}

/// A sequenced transition; no raw user paths, credentials, or provider console output.
public struct HelperOperationEvent: Codable, Sendable, Equatable {
    public let sequence: UInt64
    public let phase: HelperOperationPhase
    public let date: Date
    public init(sequence: UInt64, phase: HelperOperationPhase, date: Date) {
        self.sequence = sequence; self.phase = phase; self.date = date
    }
}

/// Bounded reconnect result. A gap tells the client to replace its presentation from the snapshot.
public struct HelperOperationStatus: Codable, Sendable {
    public let operationID: UUID
    public let phase: HelperOperationPhase
    public let latestSequence: UInt64
    public let mutationMayHaveBegun: Bool
    public let eventGap: Bool
    public let events: [HelperOperationEvent]
    public let mount: MountIdentity?
    public let planDigest: String?
    public init(operationID: UUID, phase: HelperOperationPhase, latestSequence: UInt64,
                mutationMayHaveBegun: Bool, eventGap: Bool, events: [HelperOperationEvent], mount: MountIdentity? = nil,
                planDigest: String? = nil) {
        self.operationID = operationID; self.phase = phase; self.latestSequence = latestSequence
        self.mutationMayHaveBegun = mutationMayHaveBegun; self.eventGap = eventGap; self.events = events
        self.mount = mount
        self.planDigest = planDigest
    }

    /// The requested event window can change between reads of a single
    /// journal sequence. Its durable operation state cannot.
    public func isConsistentUpdate(of prior: Self) -> Bool {
        guard operationID == prior.operationID, planDigest == prior.planDigest,
              latestSequence >= prior.latestSequence,
              !prior.mutationMayHaveBegun || mutationMayHaveBegun else { return false }
        return latestSequence > prior.latestSequence ||
            (phase == prior.phase && mount == prior.mount && mutationMayHaveBegun == prior.mutationMayHaveBegun)
    }
}

/// The entire reply is strictly decoded too; helper impersonation cannot supply extra options.
public enum HelperResponseBody: Codable, Sendable {
    case handshake(HelperHandshake)
    case catalog(CatalogSnapshot)
    case driveHealth(DriveHealthReport)
    case bootFlashAvailability(BootFlashAvailability)
    case bootFlashPrepared(BootFlashPlan)
    case bootFlashDiscarded
    case bootFlashStatus(BootFlashStatus)
    case bootFlashLookup(BootFlashLookup)
    case bootFlashOperations([BootFlashStatus])
    case bitLockerAvailability(BitLockerAccessAvailability)
    case bitLockerStatus(BitLockerAccessStatus?)
    case bitLockerOperations([BitLockerAccessStatus])
    case bitLockerFailure(BitLockerAccessError)
    case prepared(PreparedOperation)
    case status(HelperOperationStatus)
    case commitLookup(HelperCommitLookup)
    case authorizationVerified
    case maintenanceReady
    case ownedImageQualification(OwnedImageQualificationStatus)
    case existingMount(ExistingVolumeMountStatus)
    case automaticMountPolicy(AutomaticMountPolicyStatus)
    case driveRules(DriveRulesStatus)
    case existingMountLookup(ExistingMountLookup)
    case existingMounts([ExistingVolumeMountStatus])
    case failure(HelperFailure)
}

/// Qualification always creates its own private disposable image. There is no target/path parameter.
public struct OwnedImageQualificationStatus: Codable, Sendable {
    public enum Phase: String, Codable, Sendable { case running, passed, failed, outcomeUnknown }
    public let jobID: UUID
    public let phase: Phase
    public let report: Data?
    public init(jobID: UUID, phase: Phase, report: Data? = nil) {
        self.jobID = jobID; self.phase = phase; self.report = report
    }
}

public struct HelperResponse: Codable, Sendable {
    public let version: Int
    public let requestID: UUID
    public let body: HelperResponseBody
    public init(requestID: UUID, body: HelperResponseBody) {
        self.version = HelperProtocolIdentity.version; self.requestID = requestID; self.body = body
    }
}
