import Foundation
import Security
import SystemConfiguration
import OperationContracts

/// Mount rights never imply permission to format or execute arbitrary privileged work.
public protocol HelperMountAuthorizing: Sendable {
    func authorizeMount(externalForm: Data) async throws
    func authorizeAutomaticMountPolicy(externalForm: Data) async throws
}

/// Reconstructs and checks this helper's fixed operation rights, without displaying authentication UI in root.
public final class ScopedAuthorization: HelperAuthorizing, HelperMountAuthorizing, Sendable {
    private let queue = DispatchQueue(label: "personal.macntfs.authorization", qos: .userInitiated)
    public init() {}

    /// Installs only this product's fixed administrator rule during protected root-helper setup.
    public func provisionFormatRight() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async {
                do { try Self.provision(); continuation.resume() }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    public func provisionMountRights() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async {
                do {
                    try Self.provision(right: HelperProtocolIdentity.mountRight, description: "Mount a supported external filesystem")
                    try Self.provision(right: HelperProtocolIdentity.automaticMountPolicyRight,
                                       description: "Automatically mount supported external filesystems for this user")
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private static func provision(right: String = HelperProtocolIdentity.formatRight,
                                  description: String = "Format an explicitly confirmed external disk") throws {
        guard geteuid() == 0 else { throw HelperFailure.authorizationDenied }
        let rule: [String: Any] = ["class": "user", "group": "admin", "authenticate-user": true,
            "allow-root": false, "session-owner": false, "shared": false, "timeout": 180, "tries": 3]
        var definition: CFDictionary?
        let existing = AuthorizationRightGet(right, &definition)
        let old = definition as? [String: Any]
        // Migrate only this helper's first installed zero-timeout rule. Other pre-existing
        // definitions remain a setup error; they are never silently weakened or replaced.
        let ownLegacyRule = right == HelperProtocolIdentity.formatRight && old?["identifier"] as? String == "personal.macntfs.helper"
            && old?["class"] as? String == "rule"
            && ([kAuthorizationRuleAuthenticateAsAdmin, "authenticate-admin-nonshared"].contains((old?["rule"] as? [String])?.first ?? ""))
            && (old?["rule"] as? [String])?.count == 1
            && old?["k-of-n"] == nil && old?["mechanisms"] == nil
        if existing != errAuthorizationSuccess || ownLegacyRule {
            guard existing == errAuthorizationDenied || ownLegacyRule else { throw HelperFailure.authorizationDenied }
            var authorization: AuthorizationRef?
            guard AuthorizationCreate(nil, nil, [], &authorization) == errAuthorizationSuccess, let authorization else {
                throw HelperFailure.authorizationDenied
            }
            defer { AuthorizationFree(authorization, []) }
            guard AuthorizationRightSet(authorization, right,
                rule as CFDictionary,
                description as CFString, nil, nil) == errAuthorizationSuccess else {
                throw HelperFailure.authorizationDenied
            }
            guard AuthorizationRightGet(right, &definition) == errAuthorizationSuccess else {
                throw HelperFailure.authorizationDenied
            }
        }
        guard let dictionary = definition as? [String: Any], dictionary["class"] as? String == "user",
              dictionary["group"] as? String == "admin", dictionary["authenticate-user"] as? Bool == true,
              dictionary["allow-root"] as? Bool == false, dictionary["session-owner"] as? Bool == false,
              dictionary["shared"] as? Bool == false, dictionary["timeout"] as? Int == 180,
              dictionary["tries"] as? Int == 3, dictionary["rule"] == nil,
              dictionary["k-of-n"] == nil, dictionary["mechanisms"] == nil else {
            // A pre-existing weaker right is never silently accepted or overwritten.
            throw HelperFailure.authorizationDenied
        }
    }

    public func authorizeFormat(externalForm: Data) async throws {
        try await authorize(externalForm: externalForm, right: HelperProtocolIdentity.formatRight)
    }

    public func authorizeMount(externalForm: Data) async throws {
        try await authorize(externalForm: externalForm, right: HelperProtocolIdentity.mountRight)
    }

    public func authorizeAutomaticMountPolicy(externalForm: Data) async throws {
        try await authorize(externalForm: externalForm, right: HelperProtocolIdentity.automaticMountPolicyRight)
    }

    /// The UID and audit session originate at the authenticated XPC connection.
    public func isCurrentUserSession(_ principal: HelperPrincipal) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                var consoleUID: uid_t = 0, consoleGID: gid_t = 0
                guard SCDynamicStoreCopyConsoleUser(nil, &consoleUID, &consoleGID) != nil,
                      consoleUID != 0, consoleUID == principal.userID else { continuation.resume(returning: false); return }
                var session: SecuritySessionId = 0
                var attributes = SessionAttributeBits()
                let valid = SessionGetInfo(principal.auditSessionID, &session, &attributes) == errSecSuccess &&
                    session == principal.auditSessionID && attributes.contains(.sessionHasGraphicAccess) &&
                    !attributes.contains(.sessionIsRemote) && !attributes.contains(.sessionIsRoot)
                continuation.resume(returning: valid)
            }
        }
    }

    private func authorize(externalForm: Data, right: String) async throws {
        guard externalForm.count == MemoryLayout<AuthorizationExternalForm>.size else { throw HelperFailure.authorizationDenied }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async {
                do { try Self.check(externalForm, right: right); continuation.resume() }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private static func check(_ data: Data, right: String) throws {
        var form = AuthorizationExternalForm()
        _ = withUnsafeMutableBytes(of: &form) { data.copyBytes(to: $0) }
        var authorization: AuthorizationRef?
        guard AuthorizationCreateFromExternalForm(&form, &authorization) == errAuthorizationSuccess, let authorization else {
            throw HelperFailure.authorizationDenied
        }
        defer { AuthorizationFree(authorization, []) }
        let status = right.withCString { rightName in
            var item = AuthorizationItem(name: rightName, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { itemPointer in
                var rights = AuthorizationRights(count: 1, items: itemPointer)
                // No interactionAllowed: renewal returns to the signed-in user's system authorization UI.
                return AuthorizationCopyRights(authorization, &rights, nil, [.extendRights], nil)
            }
        }
        guard status == errAuthorizationSuccess else { throw HelperFailure.authorizationDenied }
    }
}
