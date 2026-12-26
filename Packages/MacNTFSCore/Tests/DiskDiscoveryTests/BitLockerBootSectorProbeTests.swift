import DiskDomain
import Foundation
import Testing
@testable import DiskDiscovery

@Suite struct BitLockerBootSectorProbeTests {
    @Test func recognizesActualWindowsEncryptedHeader() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "Fixtures/BitLocker/windows-server2022-xts-aes128.bin")
        let value = try Data(contentsOf: fixture)
        #expect(value.count == 512)
        #expect(BitLockerBootSectorProbe.recognize(value, partitionSize: 268_435_456) == .bitlocker)
        #expect(BitLockerBootSectorProbe.recognize(value + Data(repeating: 0, count: 3584), partitionSize: 268_435_456) == .bitlocker)
        #expect(BitLockerBootSectorProbe.recognize(value, partitionSize: 16 * 1024 * 1024) == nil)
        for offset in [3, 11, 13, 160, 176, 184, 192, 510] {
            var changed = value
            changed[offset] ^= 0xff
            #expect(BitLockerBootSectorProbe.recognize(changed, partitionSize: 268_435_456) == nil)
        }
    }

    private func syntheticHeader() -> Data {
        var value = Data(repeating: 0, count: 512)
        value.replaceSubrange(3..<11, with: "-FVE-FS-".utf8)
        value[11] = 0; value[12] = 2; value[13] = 8
        value[510] = 0x55; value[511] = 0xaa
        value.replaceSubrange(160..<176, with: [0x3b, 0xd6, 0x67, 0x49, 0x29, 0x2e, 0xd8, 0x4a,
                                                0x83, 0x99, 0xf6, 0xa3, 0x39, 0xe3, 0xd0, 0x01])
        for (field, offset) in [(176, UInt64(65536)), (184, 131072), (192, 196608)] {
            for byte in 0..<8 { value[field + byte] = UInt8(truncatingIfNeeded: offset >> (byte * 8)) }
        }
        return value
    }

    @Test func boundedSyntheticHeaderRecognition() {
        let value = syntheticHeader()
        #expect(BitLockerBootSectorProbe.recognize(value, partitionSize: 256 * 1024 * 1024) == .bitlocker)
        #expect(BitLockerBootSectorProbe.recognize(value + Data(repeating: 0, count: 3584), partitionSize: 256 * 1024 * 1024) == .bitlocker)
        #expect(BitLockerBootSectorProbe.recognize(value.dropLast(), partitionSize: 256 * 1024 * 1024) == nil)
        #expect(BitLockerBootSectorProbe.recognize(value, partitionSize: 1024) == nil)
    }

    @Test func rejectsForgedMagicGeometryIdentifierAndOffsets() {
        for index in [3, 11, 13, 160, 176, 510] {
            var value = syntheticHeader()
            value[index] ^= 0xff
            #expect(BitLockerBootSectorProbe.recognize(value, partitionSize: 256 * 1024 * 1024) == nil)
        }
        var outside = syntheticHeader()
        outside.replaceSubrange(176..<184, with: repeatElement(UInt8(0xff), count: 8))
        #expect(BitLockerBootSectorProbe.recognize(outside, partitionSize: 256 * 1024 * 1024) == nil)
        var duplicate = syntheticHeader()
        duplicate.replaceSubrange(184..<192, with: duplicate[176..<184])
        #expect(BitLockerBootSectorProbe.recognize(duplicate, partitionSize: 256 * 1024 * 1024) == nil)
    }
}
