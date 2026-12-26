import DiskDomain
import Foundation
import OperationContracts

public extension ExistingMountRecovery {
    /// Applies the same proven-reboot, absent-original-identity and absent-mount checks to BitLocker.
    /// This never reopens encrypted media, requests a secret, replays unlock, or claims safe eject.
    func reconcileBitLocker(_ record: BitLockerRecord) async throws {
        var equivalent = ExistingMountRecord(operationID: record.operationID, requestID: record.requestID,
            principal: record.principal,
            intent: .init(target: record.target, filesystem: .bitlocker, access: .readOnly),
            canonicalDigest: "bitlocker-recovery-only", admittedAt: .distantPast)
        equivalent.bootSessionID = record.bootSessionID
        equivalent.mount = record.mount
        equivalent.resourcesMayExist = record.resourcesMayExist
        try await reconcile(equivalent)
    }
}
