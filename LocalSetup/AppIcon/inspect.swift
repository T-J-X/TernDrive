import Foundation
import ImageIO

// Read-only pixel validation; this utility never transforms or saves images.
for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let data = image.dataProvider?.data,
          let bytes = CFDataGetBytePtr(data) else { fatalError("Cannot decode \(path)") }
    let alphaIndex: Int
    switch image.alphaInfo {
    case .last, .premultipliedLast: alphaIndex = 3
    case .first, .premultipliedFirst: alphaIndex = 0
    default: fatalError("No alpha in \(path)")
    }
    guard image.bitsPerComponent == 8, image.bitsPerPixel == 32 else { fatalError("Expected 8-bit RGBA: \(path)") }
    var lowX = image.width, lowY = image.height, highX = -1, highY = -1
    var borderVisible = 0, transparent = 0, opaque = 0
    for y in 0..<image.height {
        for x in 0..<image.width {
            let alpha = bytes[y * image.bytesPerRow + x * 4 + alphaIndex]
            if alpha == 0 { transparent += 1 }
            if alpha == 255 { opaque += 1 }
            if alpha > 16 {
                lowX = min(lowX, x); lowY = min(lowY, y); highX = max(highX, x); highY = max(highY, y)
                if x == 0 || y == 0 || x == image.width - 1 || y == image.height - 1 { borderVisible += 1 }
            }
        }
    }
    let record: [String: Any] = ["path": path, "width": image.width, "height": image.height,
        "bitsPerComponent": image.bitsPerComponent, "transparentPixels": transparent,
        "opaquePixels": opaque, "visibleBorderPixels": borderVisible,
        "alphaAbove16Bounds": [lowX, lowY, highX, highY]]
    let encoded = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    print(String(decoding: encoded, as: UTF8.self))
}
