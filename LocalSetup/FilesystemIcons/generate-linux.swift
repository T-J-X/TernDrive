import AppKit
import SwiftUI

/// Generates provider-side Linux assets from the same native vector artwork as the app.
@main
struct GenerateLinuxFilesystemIcons {
    @MainActor static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw CocoaError(.fileWriteInvalidFileName) }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let labels: [(String, FilesystemIconLabel)] = [("EXT2", .ext2), ("EXT3", .ext3), ("EXT4", .ext4), ("BTRFS", .btrfs)]
        for (name, label) in labels {
            let iconset = directory.appending(path: name + ".iconset", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
            for points in [16, 32, 128, 256, 512] {
                for scale in [1, 2] {
                    let image = FilesystemIconArtwork(label: label, size: CGFloat(points), usesFixedDriveColor: true)
                        .environment(\.colorScheme, .light)
                    let renderer = ImageRenderer(content: image)
                    renderer.scale = CGFloat(scale)
                    guard let cgImage = renderer.cgImage,
                          let bytes = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    let suffix = scale == 2 ? "@2x" : ""
                    try bytes.write(to: iconset.appending(path: "icon_\(points)x\(points)\(suffix).png"))
                }
            }
        }
    }
}
