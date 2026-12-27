#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import Testing
@testable import RecoveryKit

/// Metadata values only. No image files, scanner, repair or provider calls.
struct RecoveryReviewBindingChecks {
    typealias Selection = RecoveryImageSelection
    private let image = URL(filePath: "/fixture-only/Café.img", directoryHint: .notDirectory)

    private func stamp(device: dev_t = 4, inode: ino_t = 8, size: off_t = 68 * 512,
                       mtime: Int = 23, mtimeNS: Int = 11, ctime: Int = 24, ctimeNS: Int = 12) -> RecoveryFileStamp {
        var info = stat()
        info.st_dev = device
        info.st_ino = inode
        info.st_size = size
        #if os(Linux)
        info.st_mtim = timespec(tv_sec: mtime, tv_nsec: mtimeNS)
        info.st_ctim = timespec(tv_sec: ctime, tv_nsec: ctimeNS)
        #else
        info.st_mtimespec = timespec(tv_sec: mtime, tv_nsec: mtimeNS)
        info.st_ctimespec = timespec(tv_sec: ctime, tv_nsec: ctimeNS)
        #endif
        return RecoveryFileStamp(info)
    }

    @Test func sameNameRequiresAllSevenStampFields() {
        let selection = Selection(image: image, stamp: stamp())
        #expect(Selection.agrees(selection, at: image, reviewedStamp: stamp()))
        for other in [stamp(device: 6), stamp(inode: 7), stamp(size: 69 * 512),
                      stamp(mtime: 25), stamp(mtimeNS: 12), stamp(ctime: 25), stamp(ctimeNS: 13)] {
            #expect(!Selection.agrees(selection, at: image, reviewedStamp: other))
        }
        #expect(!Selection.agrees(nil, at: image, reviewedStamp: stamp()))
        #expect(!Selection.agrees(selection, at: image, with: nil))
        #expect(!Selection.agrees(nil, at: image, with: nil))
    }

    @Test func matchingStampCannotRebindAnotherPath() {
        let selected = Selection(image: image, stamp: stamp())
        let alternate = URL(filePath: "/fixture-only/Cafe\u{301}.img", directoryHint: .notDirectory)
        #expect(image.path == alternate.path)
        #expect(!Selection.sameLocation(image, alternate))
        #expect(!Selection.agrees(selected, at: alternate, reviewedStamp: stamp()))
        let other = URL(filePath: "/fixture-only/other.img", directoryHint: .notDirectory)
        #expect(!Selection.agrees(selected, at: other, reviewedStamp: stamp()))
        let invalid = URL(filePath: "/fixture-only/other.img", directoryHint: .isDirectory)
        #expect(!Selection.sameLocation(invalid, invalid))
    }

    @Test func rawScanAndPartitionInspectionKeepIndependentLimits() {
        let scanOnlyLengths: [off_t] = [512, 513, 67 * 512, 68 * 512 + 1]
        for size in scanOnlyLengths {
            let selected = Selection(image: image, stamp: stamp(size: size))
            #expect(Selection.agrees(selected, at: image, with: nil))
            #expect(!Selection.agrees(selected, at: image, reviewedStamp: selected.stamp))
        }
        let tooSmall = Selection(image: image, stamp: stamp(size: 511))
        #expect(!Selection.agrees(tooSmall, at: image, with: nil))
        let maximum = stamp(size: off_t(RecoveryLimits.maximumImageBytes))
        let atLimit = Selection(image: image, stamp: maximum)
        #expect(Selection.agrees(atLimit, at: image, reviewedStamp: maximum))
        #expect(!Selection.agrees(nil, at: image, reviewedStamp: maximum))
        let large = stamp(size: maximum.size + 512)
        #expect(Selection.agrees(nil, at: image, reviewedStamp: large))
        #expect(!Selection.agrees(atLimit, at: image, reviewedStamp: large))
        #expect(!Selection.agrees(Selection(image: image, stamp: large), at: image, reviewedStamp: large))
        #expect(!Selection.agrees(nil, at: image, reviewedStamp: stamp(size: maximum.size + 1)))
    }

    @Test func repairRecaptureUsesReadBackStampOnTheOriginalFile() {
        let before = stamp()
        let verified = stamp(mtimeNS: 17, ctimeNS: 18)
        let current = Selection(image: image, stamp: verified)
        #expect(Selection.agrees(current, at: image, reviewedStamp: verified, original: before))
        let stale = Selection(image: image, stamp: before)
        #expect(!Selection.agrees(stale, at: image, reviewedStamp: verified, original: before))
        #expect(!Selection.agrees(nil, at: image, reviewedStamp: verified, original: before))
        let replacement = stamp(inode: 9)
        let other = Selection(image: image, stamp: replacement)
        #expect(!Selection.agrees(other, at: image, reviewedStamp: verified, original: before))
        #expect(!Selection.agrees(other, at: image, reviewedStamp: replacement, original: before))
        #expect(!Selection.agrees(current, at: image, reviewedStamp: verified, original: stamp(size: 69 * 512)))
        #expect(!Selection.agrees(current, at: image, reviewedStamp: verified, original: stamp(device: 5)))
    }

    @Test func reopenInvalidatesAChangedAncestorAndDiscardsOnlyAReplacement() throws {
        let selected = Selection(image: image, stamp: stamp())
        var discarded: [String] = []
        func inspect(_ action: (URL) throws -> (String, RecoveryFileStamp)) throws -> String {
            try selected.reopen(using: action, discard: { discarded.append($0) }).descriptor
        }
        #expect(throws: RecoveryFailure.sourceChanged) { try inspect { _ in throw RecoveryFailure.invalidPath } }
        #expect(throws: RecoveryFailure.sourceUnsupported) { try inspect { _ in throw RecoveryFailure.sourceUnsupported } }
        #expect(throws: RecoveryFailure.io(5)) { try inspect { _ in throw RecoveryFailure.io(5) } }
        #expect(discarded.isEmpty)
        #expect(throws: RecoveryFailure.sourceChanged) { try inspect { _ in ("replaced", stamp(inode: 99)) } }
        let kept = try inspect { url in
            #expect(Selection.sameLocation(url, image))
            return ("verified", selected.stamp)
        }
        #expect(kept == "verified" && discarded == ["replaced"])
    }

    @Test func bufferOnlyReviewCannotStandInForFileEvidence() {
        let result = PartitionDoctor.GPTAnalysis(primaryValid: true, backupValid: false,
            primaryHeader: nil, backupHeader: nil, entries: [], isRepairable: true)
        let selected = Selection(image: image, stamp: stamp())
        #expect(!Selection.agrees(selected, at: image, with: result))
        #expect(!Selection.agrees(nil, at: image, with: result))
        #expect(!Selection.agrees(Selection(image: image, stamp: stamp(size: 512)), at: image, with: result))
        #expect(!Selection.agrees(selected, at: image, with: result, afterRepairOf: result))
    }
}
