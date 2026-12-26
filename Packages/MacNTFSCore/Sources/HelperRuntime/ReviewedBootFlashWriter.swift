import Foundation

/// Raw flashing has its own release evidence. NTFS qualification cannot enable it.
enum ReviewedBootFlashWriter {
    // 2026-09-27: production range writer, complete 512 MiB readback, flush and
    // consuming descriptor eject passed on an owned image. This does not claim
    // firmware bootability or installed XPC qualification; see the scoped evidence
    // in docs/evidence/boot-writer-owned-block.md.
    static let ownedBlockImageQualified = true
    static var available: Bool {
        ownedBlockImageQualified && ReviewedLocalProvider.currentHostIsQualified()
    }
}
