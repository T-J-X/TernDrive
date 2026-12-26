import Foundation

/// Failure to issue a monotonic attachment generation without wrapping identity.
public enum AttachmentRegistryError: Error, Sendable, Equatable { case generationExhausted }

/// Value state owned by a discovery actor/queue, never shared unsynchronized.
public struct AttachmentRegistry: Sendable {
    public private(set) var helperEpoch: UUID
    private var generation: UInt64 = 0
    private var attachments: [String: DiskIdentity] = [:]

    public init(helperEpoch: UUID = UUID()) { self.helperEpoch = helperEpoch }

    /// Updates an already-live observation or issues a fresh token when the live media object changed.
    public mutating func observe(bsdName: String, registryEntryID: UInt64?) throws -> DiskIdentity {
        if let current = attachments[bsdName], current.registryEntryID == registryEntryID { return current }
        let next = generation.addingReportingOverflow(1)
        guard !next.overflow else { throw AttachmentRegistryError.generationExhausted }
        generation = next.partialValue
        let identity = DiskIdentity(helperEpoch: helperEpoch, attachmentID: UUID(), generation: generation,
                                    bsdName: bsdName, registryEntryID: registryEntryID)
        attachments[bsdName] = identity
        return identity
    }

    /// Disappearance retires the token even if the same device and identifiers subsequently return.
    public mutating func detach(bsdName: String) { attachments.removeValue(forKey: bsdName) }

    /// Event gaps or service restart invalidate every token; old journals never restore live authority.
    public mutating func invalidateAll() {
        helperEpoch = UUID()
        generation = 0
        attachments.removeAll()
    }

    /// Exact equality includes epoch, attachment generation, registry identity, and current locator.
    public func contains(_ identity: DiskIdentity) -> Bool { attachments[identity.bsdName] == identity }
}
