/// Source-check builds deliberately contain no installable payload.
/// The assembly script replaces only its private staged copy with final reviewed hashes.
public enum EmbeddedPayload {
    public static let binding: InstallerPayloadBinding? = nil
}
