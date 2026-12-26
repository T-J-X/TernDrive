import Foundation
import LocalTrust
import OperationContracts

extension HelperSessionScope {
    /// Neither setup exception may be used for an operational request. This also covers
    /// credential and descriptor transport, which use the same final send function.
    func permits(_ body: HelperRequestBody, frozenJobID: UUID) -> Bool {
        switch (self, body) {
        case (.normal, _), (_, .handshake), (.maintenance, .beginMaintenance):
            true
        case let (.frozenFixture, .ownedImageQualificationStatus(jobID)):
            jobID == frozenJobID
        default:
            false
        }
    }
}
