import AppKit

/// Read-only host icon resolution for the harness's private mounted regular image.
@main
struct VolumeIconSnapshot {
    @MainActor
    static func main() throws {
        guard CommandLine.arguments.count == 2, getuid() != 0, getuid() == geteuid() else {
            throw CocoaError(.fileReadNoPermission)
        }
        let mount = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard mount.lastPathComponent == "mount",
              mount.path.contains("/.build/provider-native-xattrs/fixture-volicon-"),
              mount.standardizedFileURL == mount else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let icon = NSWorkspace.shared.icon(forFile: mount.path)
        var rect = NSRect(x: 0, y: 0, width: 256, height: 256)
        guard let cgImage = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let data = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileReadUnknown)
        }
        try data.write(to: mount.deletingLastPathComponent().appendingPathComponent("workspace-volume-icon.png"),
                       options: .withoutOverwriting)
    }
}
