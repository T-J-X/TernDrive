import Foundation
import Testing
import DiskDomain
@testable import FilesystemProviders

@Suite("Fixed single-partition GPT encoding")
struct NativeGPTLayoutTests {
    private let diskGUID = UUID(uuidString: "00112233-4455-6677-8899-aabbccddeeff")!
    private let partitionGUID = UUID(uuidString: "11223344-5566-7788-99aa-bbccddeeff00")!
    private let basicData = "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"

    private func layout(size: UInt64 = 536_870_912, sector: UInt32 = 512, physical: UInt32? = 512,
                        shift: UInt64 = 0, type: String? = nil) -> WholeDiskLayout {
        let length = ((size / 512 - 33 - 2048) / 2048) * 2048 * 512
        return .init(geometry: .init(sizeBytes: size, logicalSectorSize: sector, physicalSectorSize: physical),
                     scheme: .gpt, partitions: [.init(startBytes: 1_048_576 + shift, lengthBytes: length,
                                                    typeIdentifier: type ?? basicData)])
    }

    private func value(_ data: Data, _ offset: Int, _ count: Int) -> UInt64 {
        (0..<count).reduce(0) { $0 | UInt64(data[offset + $1]) << ($1 * 8) }
    }

    @Test func `CRC matches the published check vector`() {
        #expect(NativeGPTEncoder.crc32(Data("123456789".utf8)) == 0xcbf4_3926)
        #expect(NativeGPTEncoder.crc32(Data()) == 0)
    }

    @Test func `Primary and backup agree with independent Python zlib golden vectors`() throws {
        let blocks = try NativeGPTEncoder.encode(layout: layout(), diskGUID: diskGUID, partitionGUID: partitionGUID)
        let byOffset = Dictionary(uniqueKeysWithValues: blocks.map { ($0.offsetBytes, $0.data) })
        let primary = try #require(byOffset[512])
        let backup = try #require(byOffset[536_870_400])
        let entries = try #require(byOffset[1024])
        #expect(String(decoding: primary.prefix(8), as: UTF8.self) == "EFI PART")
        #expect(value(primary, 12, 4) == 92)
        // Generated independently with Python struct.pack, uuid.bytes_le, and zlib.crc32.
        #expect(value(primary, 16, 4) == 0xa4b0_420b)
        #expect(value(backup, 16, 4) == 0x2003_470f)
        #expect(value(primary, 88, 4) == 0x6d91_1aa3)
        #expect(value(backup, 88, 4) == 0x6d91_1aa3)
        #expect(value(primary, 24, 8) == 1)
        #expect(value(primary, 32, 8) == 1_048_575)
        #expect(value(backup, 24, 8) == 1_048_575)
        #expect(value(backup, 32, 8) == 1)
        #expect(value(primary, 72, 8) == 2)
        #expect(value(backup, 72, 8) == 1_048_543)
        #expect(value(primary, 40, 8) == 34)
        #expect(value(primary, 48, 8) == 1_048_542)
        #expect(value(primary, 80, 4) == 128)
        #expect(value(primary, 84, 4) == 128)
        #expect(primary[92...].allSatisfy { $0 == 0 })
        #expect(backup[92...].allSatisfy { $0 == 0 })
        #expect(entries == byOffset[536_854_016])
    }

    @Test func `GUID mixed endianness and sole partition extent are exact`() throws {
        let blocks = try NativeGPTEncoder.encode(layout: layout(), diskGUID: diskGUID, partitionGUID: partitionGUID)
        let header = try #require(blocks.first { $0.offsetBytes == 512 }?.data)
        let entries = try #require(blocks.first { $0.offsetBytes == 1024 }?.data)
        #expect(Array(header[56..<72]) == [0x33,0x22,0x11,0x00,0x55,0x44,0x77,0x66,0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff])
        #expect(Array(entries[0..<16]) == [0xa2,0xa0,0xd0,0xeb,0xe5,0xb9,0x33,0x44,0x87,0xc0,0x68,0xb6,0xb7,0x26,0x99,0xc7])
        #expect(Array(entries[16..<32]) == [0x44,0x33,0x22,0x11,0x66,0x55,0x88,0x77,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff,0x00])
        #expect(value(entries, 32, 8) == 2048)
        #expect(value(entries, 40, 8) == 1_046_527)
        #expect(entries[48...].allSatisfy { $0 == 0 })
    }

    @Test func `Protective MBR is bounded and covers large media without wrapping`() throws {
        for size: UInt64 in [536_870_912, 3_000_000_000_000] {
            let blocks = try NativeGPTEncoder.encode(layout: layout(size: size), diskGUID: diskGUID, partitionGUID: partitionGUID)
            let mbr = try #require(blocks.last?.data)
            #expect(blocks.last?.offsetBytes == 0)
            #expect(mbr[450] == 0xee)
            #expect(value(mbr, 454, 4) == 1)
            #expect(value(mbr, 458, 4) == min(size / 512 - 1, UInt64(UInt32.max)))
            #expect(mbr[510] == 0x55 && mbr[511] == 0xaa)
            #expect(mbr[462..<510].allSatisfy { $0 == 0 })
            let ordered = blocks.sorted { $0.offsetBytes < $1.offsetBytes }
            for (index, block) in ordered.enumerated() {
                let end = block.offsetBytes + UInt64(block.data.count)
                #expect(end <= size)
                if index + 1 < ordered.count { #expect(end <= ordered[index + 1].offsetBytes) }
            }
        }
    }

    @Test func `Unreviewed layout and unsupported dimensions produce no blocks`() {
        for invalid in [layout(sector: 4096, physical: 4096), layout(physical: nil),
                        layout(shift: 512), layout(type: "EFI"), layout(size: UInt64.max - 511)] {
            #expect(throws: (any Error).self) { try NativeGPTEncoder.encode(layout: invalid) }
        }
        #expect(throws: NativeGPTEncodingError.invalidGUID) {
            try NativeGPTEncoder.encode(layout: layout(), diskGUID: diskGUID, partitionGUID: diskGUID)
        }
        let base = layout()
        let multiple = WholeDiskLayout(geometry: base.geometry, scheme: .gpt, partitions: base.partitions + base.partitions)
        #expect(throws: NativeGPTEncodingError.unsupportedLayout) { try NativeGPTEncoder.encode(layout: multiple) }
    }
}
