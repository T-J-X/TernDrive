import BootMediaKit
#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import Testing

/// Descriptor fixtures include both byte orders, one bounded root extent and a
/// non-overlapping boot catalog. They do not contain a boot loader or a file tree.
enum ISOFixture {
    static let sectorSize = 2048
    static func bothEndian(_ value: UInt32, at offset: Int, in bytes: inout [UInt8]) {
        for n in 0..<4 {
            let byte = UInt8(truncatingIfNeeded: value >> (8 * n))
            bytes[offset + n] = byte
            bytes[offset + 7 - n] = byte
        }
    }

    static func primary(_ template: [UInt8], sectors: UInt32, rootSector: UInt32 = 19) -> [UInt8] {
        var pvd = template
        bothEndian(sectors, at: 80, in: &pvd)
        pvd[128..<132] = [0, 8, 8, 0]
        pvd[156] = 34
        bothEndian(rootSector, at: 158, in: &pvd)
        bothEndian(UInt32(sectorSize), at: 166, in: &pvd)
        pvd[181] = 2
        pvd[184..<188] = [1, 0, 0, 1]
        pvd[188] = 1
        return pvd
    }

    static func checksummed(_ template: [UInt8]) -> [UInt8] {
        var catalog = template
        catalog[28] = 0
        catalog[29] = 0
        let checksum = stride(from: 0, to: 32, by: 2).reduce(UInt16(0)) {
            $0 &- (UInt16(catalog[$1]) | (UInt16(catalog[$1 + 1]) << 8))
        }
        catalog[28] = UInt8(truncatingIfNeeded: checksum)
        catalog[29] = UInt8(checksum >> 8)
        return catalog
    }
}

@Suite("ISO descriptor, catalog and image bounds")
struct ISOInspectionIntegrityTests {
    private let pvd = 16 * ISOFixture.sectorSize
    private let record = 17 * ISOFixture.sectorSize
    private let terminator = 18 * ISOFixture.sectorSize
    private let catalog = 20 * ISOFixture.sectorSize

    private func image() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 28 * ISOFixture.sectorSize)
        for (offset, type) in [(pvd, UInt8(1)), (record, 0), (terminator, 255)] {
            bytes[offset] = type
            bytes[(offset + 1)..<(offset + 6)] = ArraySlice("CD001".utf8)
            bytes[offset + 6] = 1
        }
        bytes[pvd..<record] = ArraySlice(ISOFixture.primary(Array(bytes[pvd..<record]), sectors: 28))
        let name = Array("EL TORITO SPECIFICATION".utf8)
        bytes[(record + 7)..<(record + 7 + name.count)] = ArraySlice(name)
        bytes[record + 71] = 20
        bytes[catalog] = 1
        bytes[catalog + 1] = 0xef
        // Independent checksum for an otherwise empty EFI validation entry.
        bytes[(catalog + 28)..<(catalog + 32)] = [0xaa, 0x66, 0x55, 0xaa]
        bytes[catalog + 32] = 0x88
        bytes[catalog + 38] = 8
        bytes[catalog + 40] = 26
        return bytes
    }

    private func withImage<T>(_ data: [UInt8], body: (URL) throws -> T) throws -> T {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("boot-\(UUID()).iso")
        try Data(data).write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        return try body(url)
    }

    private func inspect(_ bytes: [UInt8]) throws -> ISO9660Parser.ISOInspection {
        try withImage(bytes) { try ISO9660Parser.inspect(fileURL: $0) }
    }

    @Test func validEFIAtEOFAndImplicitLength() throws {
        for count in [UInt8(0), 1, 8] {
            var bytes = image()
            bytes[catalog + 38] = count
            let result = try inspect(bytes)
            #expect(result.hasEFIBootImage && !result.hasBIOSBootImage)
            #expect(result.isElToritoBootable && result.efiBootCatalogLBA == 20)
            #expect(result.bootEntries.count == 1)
        }
    }

    @Test func invalidHeaderOrChecksumCannotAdvertiseEFI() throws {
        for offset in [0, 2, 4, 28, 30, 31] {
            var bytes = image()
            bytes[catalog + offset] ^= 1
            let result = try inspect(bytes)
            #expect(!result.isElToritoBootable)
            #expect(!result.hasEFIBootImage && result.efiBootCatalogLBA == nil)
            #expect(result.bootEntries.isEmpty)
        }
    }

    @Test func loadIsBoundedByActualSectorsAndCannotAliasMetadata() throws {
        for (lba, sectors) in [(UInt8(0), UInt8(8)), (16, 4), (19, 4), (20, 4), (26, 9), (28, 0), (255, 1)] {
            var bytes = image()
            bytes[catalog + 40] = lba
            bytes[catalog + 38] = sectors
            let result = try inspect(bytes)
            #expect(!result.isElToritoBootable && !result.hasEFIBootImage)
            #expect(result.bootEntries.allSatisfy { !$0.isBootable })
        }
    }

    @Test func entryMediaByteIsNotAPlatform() throws {
        var bytes = image()
        bytes[catalog + 33] = 1 // EFI requires no emulation
        #expect(try !inspect(bytes).hasEFIBootImage)
        bytes[catalog + 1] = 1 // PowerPC
        bytes[catalog + 33] = 0
        bytes[catalog...] = ArraySlice(ISOFixture.checksummed(Array(bytes[catalog...])))
        let result = try inspect(bytes)
        #expect(!result.hasBIOSBootImage && !result.hasEFIBootImage)
    }

    @Test func disabledEFIOrTruncatedSectionCannotAdvertiseSupport() throws {
        for count in [UInt16(0), 1, 62, .max] {
            var bytes = image()
            bytes[catalog + 32] = 0
            bytes[catalog + 64] = 0x91
            bytes[catalog + 65] = 0xef
            bytes[catalog + 66] = UInt8(truncatingIfNeeded: count)
            bytes[catalog + 67] = UInt8(count >> 8)
            bytes[catalog + 96] = count == 1 ? 0 : 0x88
            bytes[catalog + 104] = 24
            #expect(try !inspect(bytes).hasEFIBootImage)
        }
    }

    @Test func finalSectionCountLimitsParsing() throws {
        var bytes = image()
        bytes[catalog + 32] = 0
        bytes[catalog + 64] = 0x91
        bytes[catalog + 65] = 0
        bytes[catalog + 66] = 1
        bytes[catalog + 96] = 0x88
        bytes[catalog + 102] = 4
        bytes[catalog + 104] = 21
        bytes[catalog + 128] = 0x91
        bytes[catalog + 129] = 0xef
        bytes[catalog + 130] = 1
        bytes[catalog + 160] = 0x88
        bytes[catalog + 168] = 22
        let result = try inspect(bytes)
        #expect(result.hasBIOSBootImage && !result.hasEFIBootImage)
        #expect(result.bootEntries.count == 2)
    }

    @Test func fileLengthIncludesTrailingData() throws {
        var bytes = image()
        bytes += [UInt8](repeating: 0, count: 2048)
        #expect(try inspect(bytes).totalBytes == UInt64(bytes.count))
    }

    @Test func invalidPrimaryGeometryOrRootIsRefused() throws {
        for offset in [6, 80, 84, 128, 130, 156, 158, 166, 181, 182, 183, 188] {
            var bytes = image()
            bytes[pvd + offset] ^= 2
            #expect(throws: ISO9660Parser.ISOParserError.invalidDescriptorSignature) {
                try inspect(bytes)
            }
        }
        for (offset, value) in [(80, UInt32(29)), (80, 0), (158, 28), (158, 16), (166, 1), (166, UInt32.max)] {
            var bytes = image()
            ISOFixture.bothEndian(value, at: pvd + offset, in: &bytes)
            #expect(throws: ISO9660Parser.ISOParserError.invalidDescriptorSignature) {
                try inspect(bytes)
            }
        }
    }

    @Test func nonTerminatedOrConflictingSetsAreRefused() throws {
        for offset in [terminator, terminator + 1, terminator + 6] {
            var bytes = image()
            bytes[offset] ^= 1
            #expect(throws: ISO9660Parser.ISOParserError.invalidDescriptorSignature) {
                try inspect(bytes)
            }
        }
        var bytes = image()
        bytes[record..<terminator] = bytes[pvd..<record]
        bytes[record + 40] = 65
        #expect(throws: ISO9660Parser.ISOParserError.invalidDescriptorSignature) { try inspect(bytes) }
    }

    @Test func malformedMBRDoesNotIdentifyHybridMedia() throws {
        for (flag, type, start, length) in [(UInt8(0x80), UInt8(0), UInt8(0), UInt8(0)),
                                           (0, 0x83, 111, 2), (0x90, 0xef, 1, 2), (0, 0xef, 1, 0)] {
            var bytes = image()
            bytes[510] = 0x55
            bytes[511] = 0xaa
            bytes[446] = flag
            bytes[450] = type
            bytes[454] = start
            bytes[458] = length
            #expect(try !inspect(bytes).isIsohybrid)
        }
    }

    @Test func refusesLinksAndNonFileURLsButDoesNotMoveTheCallerOffset() throws {
        try withImage(image()) { url in
            let link = url.appendingPathExtension("alias")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
            defer { try? FileManager.default.removeItem(at: link) }
            let pseudoURL = try #require(URL(string: "https://example.invalid" + url.path))
            let remoteURL = try #require(URL(string: "file://example.invalid" + url.path))
            for other in [link, pseudoURL, remoteURL, url.deletingLastPathComponent()] {
                #expect(throws: ISO9660Parser.ISOParserError.readFailed) {
                    try ISO9660Parser.inspect(fileURL: other)
                }
            }
            let fd = open(url.path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { throw ISO9660Parser.ISOParserError.readFailed }
            defer { close(fd) }
            #expect(lseek(fd, 123, SEEK_SET) == 123)
            #expect(try ISO9660Parser.inspect(fd: fd).hasEFIBootImage)
            #expect(lseek(fd, 0, SEEK_CUR) == 123)
        }
    }

    @Test func rejectPartialImplicitEFIImageAndUnknownPlatform() throws {
        var bytes = image()
        bytes[catalog + 38] = 0
        bytes[catalog + 40] = 28
        bytes.append(1)
        #expect(try !inspect(bytes).hasEFIBootImage)
        bytes = image()
        bytes[catalog + 1] = 0xff
        bytes[catalog...] = ArraySlice(ISOFixture.checksummed(Array(bytes[catalog...])))
        #expect(try !inspect(bytes).isElToritoBootable)
    }

    @Test func validateCatalogLocationAndDescriptorIdentifier() throws {
        for pointer in [UInt8(0), 17, 19, 28, 255] {
            var bytes = image()
            bytes[record + 71] = pointer
            #expect(try !inspect(bytes).isElToritoBootable)
        }
        var bytes = image()
        bytes[record + 7 + "EL TORITO SPECIFICATION".utf8.count] = 65
        #expect(try !inspect(bytes).isElToritoBootable)
    }

    @Test func supportedSmallLogicalBlocksDoNotAlterBootAddressUnits() throws {
        for size in [UInt16(512), 1024, 2048] {
            var bytes = image()
            let blocksPerSector = UInt32(2048 / size)
            let high = UInt8(size >> 8)
            bytes[(pvd + 128)..<(pvd + 132)] = [0, high, high, 0]
            ISOFixture.bothEndian(28 * blocksPerSector, at: pvd + 80, in: &bytes)
            ISOFixture.bothEndian(19 * blocksPerSector, at: pvd + 158, in: &bytes)
            let result = try inspect(bytes)
            #expect(result.hasEFIBootImage)
            #expect(result.totalBytes == UInt64(bytes.count))
        }
    }

    @Test func catalogExtensionRecordsAreNotBootEntries() throws {
        var bytes = image()
        bytes[catalog + 32] = 0
        bytes[catalog + 64] = 0x91
        bytes[catalog + 66] = 1
        bytes[catalog + 96] = 0x88
        bytes[catalog + 97] = 0x20
        bytes[catalog + 102] = 4
        bytes[catalog + 104] = 22
        #expect(try !inspect(bytes).hasBIOSBootImage)
        bytes[catalog + 128] = 0x44
        bytes[catalog + 129] = 0x20
        bytes[catalog + 160] = 0x44
        let result = try inspect(bytes)
        #expect(result.hasBIOSBootImage && !result.hasEFIBootImage)
        #expect(result.bootEntries.count == 2)
    }

    @Test func cancelledReadReturnsNoInspection() async throws {
        let bytes = image()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cancel-\(UUID()).iso")
        try Data(bytes).write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try ISO9660Parser.inspect(fileURL: url)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func layoutUsesByteAlignmentAndWholeSectors() throws {
        let bytes: UInt64 = 1 << 32
        for size in [UInt32(512), 4096] {
            let layout = try #require(MultiBootMediaEngine.calculateLayout(diskSizeBytes: bytes, sectorSize: size))
            #expect(layout.espStartSector * UInt64(size) == 1 << 20)
            #expect(layout.espSizeBytes == 32 << 20)
            #expect(layout.dataStartSector * UInt64(size) == 33 << 20)
            #expect(layout.dataStartSector + layout.dataSectorCount <= bytes / UInt64(size))
            #expect(MultiBootMediaEngine.calculateLayout(diskSizeBytes: bytes + 1, sectorSize: size) == nil)
        }
        #expect(MultiBootMediaEngine.calculateLayout(diskSizeBytes: .max, sectorSize: 4096) == nil)
    }
}
