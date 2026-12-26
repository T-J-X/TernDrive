import Foundation

/// Accepted local-build requirement templates. Arbitrary requirement expressions cannot weaken the peer policy.
public enum PeerSigningPolicy {
    public enum Peer: Sendable { case application, helper }
    public static func isSpecific(_ requirement: String, peer: Peer) -> Bool {
        let identifier = peer == .application ? "personal.macntfs.app" : HelperProtocolIdentity.serviceName
        let prefix = "identifier \"\(NSRegularExpression.escapedPattern(for: identifier))\" and "
        let hashPattern = prefix + "cdhash H\"[0-9a-fA-F]{40}\""
        let certificatePattern = prefix + "certificate leaf = H\"[0-9a-fA-F]{40}\""
        let teamPattern = prefix + "anchor apple generic and certificate leaf\\[subject\\.OU\\] = \"[A-Z0-9]{10}\""
        return [hashPattern, certificatePattern, teamPattern].contains { pattern in
            guard let regex = try? NSRegularExpression(pattern: "\\A(?:\(pattern))\\z") else { return false }
            let range = NSRange(requirement.startIndex..., in: requirement)
            return regex.firstMatch(in: requirement, range: range)?.range == range
        }
    }
}
