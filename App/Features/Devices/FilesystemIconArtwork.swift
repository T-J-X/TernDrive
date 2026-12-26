import SwiftUI

/// The finite visual labels used by both the app and generated volume icons.
enum FilesystemIconLabel: String, CaseIterable {
    case ntfs = "NTFS"
    case fat12 = "FAT12"
    case fat16 = "FAT16"
    case fat32 = "FAT32"
    case exfat = "exFAT"
    case apfs = "APFS"
    case hfsPlus = "HFS+"
    case bitlocker = "BitLocker"
    case ext2 = "ext2"
    case ext3 = "ext3"
    case ext4 = "ext4"
    case btrfs = "Btrfs"

    var color: Color {
        switch self {
        case .ntfs: Color(red: 0.12, green: 0.30, blue: 0.58)
        case .fat12, .fat16, .fat32, .exfat: Color(red: 0.08, green: 0.38, blue: 0.36)
        case .apfs, .hfsPlus: Color(red: 0.34, green: 0.36, blue: 0.41)
        case .bitlocker: Color(red: 0.48, green: 0.27, blue: 0.06)
        case .ext2, .ext3, .ext4, .btrfs: Color(red: 0.39, green: 0.23, blue: 0.51)
        }
    }
}

/// Vector artwork; the filesystem plaque is deliberately independent of access mode.
struct FilesystemIconArtwork: View {
    let label: FilesystemIconLabel?
    var isProtected = false
    var size: CGFloat = 32
    var usesFixedDriveColor = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Image(systemName: isProtected ? "internaldrive.fill" : "externaldrive.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(usesFixedDriveColor ? AnyShapeStyle(Color(white: 0.6)) : AnyShapeStyle(.secondary))
                .frame(width: size * 0.88, height: size * 0.76)
                .frame(maxHeight: .infinity, alignment: .top)
            if let label {
                Text(verbatim: label.rawValue)
                    .font(.system(size: size * (label == .bitlocker ? 0.16 : 0.24), weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: size * 0.96, height: size * 0.37)
                    .background(label.color, in: RoundedRectangle(cornerRadius: size * 0.07))
                    .overlay {
                        RoundedRectangle(cornerRadius: size * 0.07)
                            .strokeBorder(.white.opacity(0.9), lineWidth: max(0.7, size * 0.018))
                    }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
