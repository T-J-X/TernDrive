import AppKit
import SwiftUI

/// Compile alongside FilesystemIconArtwork.swift; writes only its chosen local output directory.
@main
struct GenerateFilesystemIcons {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let iconset = directory.appendingPathComponent("NTFS.iconset", isDirectory: true)
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let image = FilesystemIconArtwork(label: .ntfs, size: CGFloat(points), usesFixedDriveColor: true)
                    .environment(\.colorScheme, .light)
                let renderer = ImageRenderer(content: image)
                renderer.scale = CGFloat(scale)
                guard let cgImage = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
                let bitmap = NSBitmapImageRep(cgImage: cgImage)
                guard let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let suffix = scale == 2 ? "@2x" : ""
                try png.write(to: iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
            }
        }
        let preview = VStack(spacing: 20) {
            ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                HStack(spacing: 14) {
                    ForEach(FilesystemIconLabel.allCases, id: \.self) { label in
                        VStack(spacing: 8) {
                            FilesystemIconArtwork(label: label, size: 64)
                            FilesystemIconArtwork(label: label, size: 32)
                        }
                    }
                    FilesystemIconArtwork(label: nil, size: 32)
                }
                .padding(20)
                .background(scheme == .light ? Color.white : Color(white: 0.12))
                .environment(\.colorScheme, scheme)
            }
        }
        let renderer = ImageRenderer(content: preview)
        renderer.scale = 2
        guard let cgImage = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: directory.appendingPathComponent("filesystem-icons-preview.png"))
    }
}
