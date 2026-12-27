import Foundation
import Testing
@testable import RecoveryKit

@Suite
struct FlatImageAdmissionChecks {
    // Use nonzero-based Data slices so fixed offsets must be window-relative.
    private func window(_ bytes: [UInt8] = [], at offset: Int = 0) -> Data {
        var data = Data(repeating: 0, count: 7 + 512)
        let start = 7 + offset
        data.replaceSubrange(start..<(start + bytes.count), with: bytes)
        return data.dropFirst(7)
    }

    @Test(arguments: ["EVF", "LVF", "KDMV", "vhdxfile", "DOSEMU", "encrcdsa", "sprs", "COWD", "conectix"])
    func headersRequireAnExactPrefix(_ marker: String) {
        let bytes = Array(marker.utf8)
        #expect(!FlatImageAdmission.permits(first: window(bytes), last: window()))
        #expect(FlatImageAdmission.permits(first: window(bytes, at: 1), last: window()))
        #expect(FlatImageAdmission.permits(first: window(Array(bytes.dropLast())), last: window()))
        if marker != "conectix" {
            #expect(FlatImageAdmission.permits(first: window(), last: window(bytes)))
        }
    }

    @Test func qcowRequiresItsBinaryMarker() {
        let magic: [UInt8] = [0x51, 0x46, 0x49, 0xfb]
        #expect(!FlatImageAdmission.permits(first: window(magic), last: window()))
        #expect(FlatImageAdmission.permits(first: window(Array("QFI".utf8)), last: window()))
        #expect(FlatImageAdmission.permits(first: window(magic, at: 1), last: window()))
    }

    @Test(arguments: ["koly", "conectix"])
    func footerIsAnchoredAtTheFinalWindow(_ marker: String) {
        let bytes = Array(marker.utf8)
        #expect(!FlatImageAdmission.permits(first: window(), last: window(bytes)))
        #expect(FlatImageAdmission.permits(first: window(), last: window(bytes, at: 1)))
        #expect(FlatImageAdmission.permits(first: window(), last: window(Array(bytes.dropLast()))))
        if marker == "koly" {
            #expect(FlatImageAdmission.permits(first: window(bytes), last: window()))
        }
    }

    @Test(arguments: ["Oracle VM", "Sun", "innotek"])
    func vdiRequiresItsPreambleAndLittleEndianSignature(_ vendor: String) {
        let description = Array("<<< \(vendor) VirtualBox Disk Image >>>\n".utf8)
        let magic: [UInt8] = [0x7f, 0x10, 0xda, 0xbe]
        let field = description + [UInt8](repeating: 0, count: 64 - description.count)
        #expect(!FlatImageAdmission.permits(first: window(field + magic), last: window()))
        #expect(FlatImageAdmission.permits(first: window(magic, at: 64), last: window()))
        #expect(FlatImageAdmission.permits(first: window(field), last: window()))
        #expect(FlatImageAdmission.permits(first: window(field + [0] + magic), last: window()))
        #expect(FlatImageAdmission.permits(first: window(field + Array(magic.reversed())), last: window()))
    }

    @Test func exactWindowsCanOverlapInSmallRawImages() {
        let sector = window()
        #expect(sector.startIndex != 0)
        #expect(FlatImageAdmission.permits(first: sector, last: sector))
        let image = Array("%PDF-1.4\n%%EOF".utf8) + [UInt8](repeating: 0, count: 512)
        #expect(FlatImageAdmission.permits(first: image.prefix(512), last: image.suffix(512)))
        for count in [0, 511, 513] {
            let bad = Data(repeating: 0, count: count)
            #expect(!FlatImageAdmission.permits(first: bad, last: sector))
            #expect(!FlatImageAdmission.permits(first: sector, last: bad))
        }
    }
}
