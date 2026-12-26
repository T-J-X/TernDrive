import DiskDomain
import SwiftUI

/// A discovered filesystem label, never inferred from a volume name or mount path.
struct FilesystemDriveIcon: View {
    let filesystem: FilesystemKind?
    var isProtected = false
    var size: CGFloat = 32

    var body: some View {
        FilesystemIconArtwork(label: label, isProtected: isProtected, size: size)
    }

    private var label: FilesystemIconLabel? {
        switch filesystem {
        case .ntfs: .ntfs
        case .fat12: .fat12
        case .fat16: .fat16
        case .fat32: .fat32
        case .exfat: .exfat
        case .apfs, .apfsCaseSensitive, .apfsEncrypted: .apfs
        case .hfsPlusJournaled, .hfsPlusCaseSensitive: .hfsPlus
        case .bitlocker: .bitlocker
        case .ext2: .ext2
        case .ext3: .ext3
        case .ext4: .ext4
        case .btrfs: .btrfs
        case .other, .unknown, nil: nil
        }
    }
}
