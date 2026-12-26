import Foundation
import Security
import OperationContracts

/// A short-lived bearer form; never serialize, log, or persist this value.
public struct FormatAuthorizationLease: Sendable {
    public let id: UUID
    public let externalForm: Data
}

/// Owns Authorization Services references on a dedicated executor, including native authentication UI.
public actor FormatAuthorization {
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.client-authorization", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var references: [UUID: AuthorizationRef] = [:]
    public init() {}

    public func requestFormatRight() throws -> FormatAuthorizationLease {
        try request(right: HelperProtocolIdentity.formatRight)
    }

    public func requestMountRight() throws -> FormatAuthorizationLease {
        try request(right: HelperProtocolIdentity.mountRight)
    }

    public func requestAutomaticMountPolicyRight() throws -> FormatAuthorizationLease {
        try request(right: HelperProtocolIdentity.automaticMountPolicyRight)
    }

    private func request(right: String) throws -> FormatAuthorizationLease {
        guard references.count < 4 else { throw HelperFailure.limitExceeded }
        var reference: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess, let reference else {
            throw HelperFailure.authorizationDenied
        }
        do {
            let status = right.withCString { name in
                var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
                return withUnsafeMutablePointer(to: &item) { itemPointer in
                    var rights = AuthorizationRights(count: 1, items: itemPointer)
                    // Preauthorization may report success without granting a non-preauthorizable right.
                    // Demand the actual administrator credential before exporting it to the helper.
                    return AuthorizationCopyRights(reference, &rights, nil, [.interactionAllowed, .extendRights], nil)
                }
            }
            guard status == errAuthorizationSuccess else { throw HelperFailure.authorizationDenied }
            var form = AuthorizationExternalForm()
            guard AuthorizationMakeExternalForm(reference, &form) == errAuthorizationSuccess else { throw HelperFailure.authorizationDenied }
            let id = UUID()
            references[id] = reference
            return FormatAuthorizationLease(id: id, externalForm: withUnsafeBytes(of: form) { Data($0) })
        } catch {
            AuthorizationFree(reference, [.destroyRights])
            throw error
        }
    }

    public func release(_ leaseID: UUID) {
        guard let reference = references.removeValue(forKey: leaseID) else { return }
        AuthorizationFree(reference, [.destroyRights])
    }

    isolated deinit {
        for reference in references.values { AuthorizationFree(reference, [.destroyRights]) }
    }
}
