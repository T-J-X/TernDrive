/// A volume label that can occupy exactly one macFUSE `volname` option.
/// Validation preserves the reviewed label verbatim; it never supplies a mount path.
public struct NTFSMountLabel: Equatable, Sendable {
    public let rawValue: String

    /// Rejects NTFS-reserved characters, FUSE option separators, and control scalars.
    /// The launcher independently enforces this contract before creating a mountpoint.
    public init(_ value: String) throws {
        guard !value.isEmpty, value.utf16.count <= 32, value.utf8.count <= 128,
              !value.unicodeScalars.contains(where: {
                  $0.value < 32 || (127...159).contains($0.value)
                      || "\\/:*?\"<>|,".unicodeScalars.contains($0)
              }) else { throw NTFSCommandPolicyError.invalidLabel }
        rawValue = value
    }
}
