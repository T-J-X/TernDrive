import BootMediaKit
#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import Testing

@Suite("ISO9660Parser Tests")
struct ISO9660ParserTests {

    private func createTempISO(sectorCount: Int = 25) throws -> (URL, Int32) {
        let tempDir = FileManager.default.temporaryDirectory
        let url = tempDir.appendingPathComponent("test-\(UUID().uuidString).iso")
        let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ISO9660Parser.ISOParserError.readFailed }
        guard ftruncate(fd, off_t(sectorCount * ISOFixture.sectorSize)) == 0 else {
            close(fd)
            try? FileManager.default.removeItem(at: url)
            throw ISO9660Parser.ISOParserError.readFailed
        }
        return (url, fd)
    }

    private func writeSector(fd: Int32, sector: Int, data: [UInt8]) {
        var buf = [UInt8](repeating: 0, count: 2048)
        for i in 0..<min(data.count, 2048) {
            buf[i] = data[i]
        }
        #expect(pwrite(fd, buf, 2048, off_t(sector * 2048)) == 2048)
    }

    @Test func testPVDParsing() throws {
        let (url, fd) = try createTempISO(sectorCount: 20)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        // Sector 16: Primary Volume Descriptor
        var pvd = [UInt8](repeating: 0, count: 2048)
        pvd[0] = 1 // Type code 1: PVD
        let cd001 = Array("CD001".utf8)
        for i in 0..<5 { pvd[1 + i] = cd001[i] }
        pvd[6] = 1 // Version 1

        // System ID at 8..<40
        let sysID = Array("TERNDRIVE_SYSTEM".utf8)
        for i in 0..<sysID.count { pvd[8 + i] = sysID[i] }

        // Volume ID at 40..<72
        let volID = Array("TERNDRIVE_TEST".utf8)
        for i in 0..<volID.count { pvd[40 + i] = volID[i] }

        // Publisher ID at 318..<446
        let pubID = Array("TERNDRIVE PUBLISHING".utf8)
        for i in 0..<pubID.count { pvd[318 + i] = pubID[i] }

        // Application ID at 574..<702
        let appID = Array("TERNDRIVE BOOT STUDIO".utf8)
        for i in 0..<appID.count { pvd[574 + i] = appID[i] }

        writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 20))

        // Sector 17: Terminator
        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: fd, sector: 17, data: term)

        let inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.volumeIdentifier == "TERNDRIVE_TEST")
        #expect(inspection.systemIdentifier == "TERNDRIVE_SYSTEM")
        #expect(inspection.publisherIdentifier == "TERNDRIVE PUBLISHING")
        #expect(inspection.applicationIdentifier == "TERNDRIVE BOOT STUDIO")
        #expect(inspection.totalBytes == 20 * 2048)
        #expect(inspection.sectorSize == 2048)
        #expect(!inspection.isElToritoBootable)
        #expect(!inspection.isIsohybrid)
        #expect(inspection.jolietVolumeIdentifier == nil)
        #expect(inspection.bootEntries.isEmpty)
    }

    @Test func testSVDJolietParsing() throws {
        let (url, fd) = try createTempISO(sectorCount: 22)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        let cd001 = Array("CD001".utf8)

        // Sector 16: PVD with short ASCII name
        var pvd = [UInt8](repeating: 0, count: 2048)
        pvd[0] = 1
        for i in 0..<5 { pvd[1 + i] = cd001[i] }
        pvd[6] = 1
        let asciiLabel = Array("SHORT_ASCII".utf8)
        for i in 0..<asciiLabel.count { pvd[40 + i] = asciiLabel[i] }
        writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 22))

        // Sector 17: SVD (Joliet, type code 2)
        var svd = [UInt8](repeating: 0, count: 2048)
        svd[0] = 2 // Type 2: SVD
        for i in 0..<5 { svd[1 + i] = cd001[i] }
        svd[6] = 1

        // Joliet escape sequence at bytes 88..90: %/E (UCS-2 Level 3)
        svd[88] = 0x25 // '%'
        svd[89] = 0x2F // '/'
        svd[90] = 0x45 // 'E'

        // Unicode volume identifier at 40..<72 (UTF-16BE / UCS-2)
        let unicodeName = "Ubuntu 24.04 LTS"
        let utf16Data = unicodeName.data(using: .utf16BigEndian)!
        for (i, byte) in utf16Data.enumerated() where i < 32 {
            svd[40 + i] = byte
        }
        writeSector(fd: fd, sector: 17, data: svd)

        // Sector 18: Terminator
        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: fd, sector: 18, data: term)

        let inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.jolietVolumeIdentifier == "Ubuntu 24.04 LTS")
        #expect(inspection.volumeIdentifier == "Ubuntu 24.04 LTS")
    }

    @Test func testElToritoBootCatalogParsing() throws {
        let (url, fd) = try createTempISO(sectorCount: 760)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        let cd001 = Array("CD001".utf8)

        // Sector 16: PVD
        var pvd = [UInt8](repeating: 0, count: 2048)
        pvd[0] = 1
        for i in 0..<5 { pvd[1 + i] = cd001[i] }
        pvd[6] = 1
        writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 760))

        // Sector 17: Boot Record Descriptor (Type 0)
        var bootRecord = [UInt8](repeating: 0, count: 2048)
        bootRecord[0] = 0 // Type 0: Boot Record
        for i in 0..<5 { bootRecord[1 + i] = cd001[i] }
        bootRecord[6] = 1
        let bootSys = Array("EL TORITO SPECIFICATION".utf8)
        for i in 0..<bootSys.count { bootRecord[7 + i] = bootSys[i] }

        // Boot Catalog pointer at bytes 71..74: LBA 20
        let catalogLBA: UInt32 = 20
        bootRecord[71] = UInt8(catalogLBA & 0xFF)
        bootRecord[72] = UInt8((catalogLBA >> 8) & 0xFF)
        bootRecord[73] = UInt8((catalogLBA >> 16) & 0xFF)
        bootRecord[74] = UInt8((catalogLBA >> 24) & 0xFF)
        writeSector(fd: fd, sector: 17, data: bootRecord)

        // Sector 18: Terminator
        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: fd, sector: 18, data: term)

        // Sector 20: El Torito Boot Catalog
        var catalog = [UInt8](repeating: 0, count: 2048)

        // Validation Entry (Bytes 0..31)
        catalog[0] = 0x01 // Header ID
        catalog[1] = 0x00 // Default Platform ID: BIOS (80x86)
        catalog[30] = 0x55 // Key byte 1
        catalog[31] = 0xAA // Key byte 2

        // Initial Default Entry (Bytes 32..63)
        catalog[32] = 0x88 // Bootable indicator
        // Sector count LE at 38..39: 4 sectors
        catalog[38] = 0x04
        catalog[39] = 0x00
        // Load LBA LE at 40..43: LBA 30
        let biosLBA: UInt32 = 30
        catalog[40] = UInt8(biosLBA & 0xFF)
        catalog[41] = UInt8((biosLBA >> 8) & 0xFF)
        catalog[42] = UInt8((biosLBA >> 16) & 0xFF)
        catalog[43] = UInt8((biosLBA >> 24) & 0xFF)

        // Section Header (Bytes 64..95)
        catalog[64] = 0x91 // Header Indicator (0x91 = Final Section Header)
        catalog[65] = 0xEF // Platform ID: EFI
        catalog[66] = 1 // Number of entries

        // Section Entry for EFI (Bytes 96..127)
        catalog[96] = 0x88 // Bootable indicator
        // Sector count LE at bytes 6..7 of entry (offset 96 + 6 = 102)
        catalog[102] = UInt8(2880 & 0xFF)
        catalog[103] = UInt8((2880 >> 8) & 0xFF)
        // Load LBA LE at bytes 8..11 of entry (offset 96 + 8 = 104)
        let efiLBA: UInt32 = 40
        catalog[104] = UInt8(efiLBA & 0xFF)
        catalog[105] = UInt8((efiLBA >> 8) & 0xFF)
        catalog[106] = UInt8((efiLBA >> 16) & 0xFF)
        catalog[107] = UInt8((efiLBA >> 24) & 0xFF)

        writeSector(fd: fd, sector: 20, data: ISOFixture.checksummed(catalog))

        let inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.isElToritoBootable)
        #expect(inspection.hasBIOSBootImage)
        #expect(inspection.hasEFIBootImage)
        try #require(inspection.bootEntries.count == 2)

        let initialEntry = inspection.bootEntries[0]
        #expect(initialEntry.platformID == 0x00)
        #expect(initialEntry.isBootable)
        #expect(initialEntry.loadLBA == 30)
        #expect(initialEntry.sectorCount == 4)

        let efiEntry = inspection.bootEntries[1]
        #expect(efiEntry.platformID == 0xEF)
        #expect(efiEntry.isBootable)
        #expect(efiEntry.loadLBA == 40)
        #expect(efiEntry.sectorCount == 2880)
    }

    @Test func testIsohybridMBRSectorDetection() throws {
        let (url, fd) = try createTempISO(sectorCount: 5736)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        // Sector 0: MBR
        var mbr = [UInt8](repeating: 0, count: 512)
        mbr[510] = 0x55
        mbr[511] = 0xAA

        // Partition 1 at offset 446: Bootable Linux Partition
        mbr[446] = 0x80 // Boot flag: Active
        mbr[450] = 0x83 // Type: Linux
        // Starting LBA: 64
        mbr[454] = 64
        // Sector count: 20000
        mbr[458] = UInt8(20000 & 0xFF)
        mbr[459] = UInt8((20000 >> 8) & 0xFF)

        // Partition 2 at offset 462: EFI System Partition
        mbr[462] = 0x00
        mbr[466] = 0xEF // Type: EFI System Partition
        mbr[470] = UInt8(20064 & 0xFF)
        mbr[471] = UInt8((20064 >> 8) & 0xFF)
        mbr[474] = UInt8(2880 & 0xFF)
        mbr[475] = UInt8((2880 >> 8) & 0xFF)

        _ = pwrite(fd, mbr, 512, 0)

        // Sector 16: PVD
        let cd001 = Array("CD001".utf8)
        var pvd = [UInt8](repeating: 0, count: 2048)
        pvd[0] = 1
        for i in 0..<5 { pvd[1 + i] = cd001[i] }
        pvd[6] = 1
        let volLabel = Array("HYBRID_LINUX".utf8)
        for i in 0..<volLabel.count { pvd[40 + i] = volLabel[i] }
        writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 5736))

        // Sector 17: Terminator
        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: fd, sector: 17, data: term)

        let inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.isIsohybrid)
        #expect(inspection.volumeIdentifier == "HYBRID_LINUX")
    }

    @Test func testMalformedAndTruncatedISOSafety() throws {
        // 1. File too small (smaller than 34,816 bytes)
        let tempDir = FileManager.default.temporaryDirectory
        let smallURL = tempDir.appendingPathComponent("truncated-\(UUID().uuidString).iso")
        let smallData = Data(repeating: 0, count: 1024)
        try smallData.write(to: smallURL)
        defer { try? FileManager.default.removeItem(at: smallURL) }

        #expect(throws: ISO9660Parser.ISOParserError.fileTooSmall) {
            _ = try ISO9660Parser.inspect(fileURL: smallURL)
        }

        // 2. Large enough file but missing PVD
        let (noPvdURL, fd) = try createTempISO(sectorCount: 18)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: noPvdURL)
        }
        #expect(throws: ISO9660Parser.ISOParserError.missingPrimaryVolumeDescriptor) {
            _ = try ISO9660Parser.inspect(fileURL: noPvdURL)
        }

        // 3. Valid PVD but catalog points out of bounds: must not crash
        let (corruptCatURL, cfd) = try createTempISO(sectorCount: 20)
        defer {
            close(cfd)
            try? FileManager.default.removeItem(at: corruptCatURL)
        }

        let cd001 = Array("CD001".utf8)
        var pvd = [UInt8](repeating: 0, count: 2048)
        pvd[0] = 1
        for i in 0..<5 { pvd[1 + i] = cd001[i] }
        pvd[6] = 1
        writeSector(fd: cfd, sector: 16, data: ISOFixture.primary(pvd, sectors: 20))

        var bootRec = [UInt8](repeating: 0, count: 2048)
        bootRec[0] = 0
        for i in 0..<5 { bootRec[1 + i] = cd001[i] }
        bootRec[6] = 1
        let bootSys = Array("EL TORITO SPECIFICATION".utf8)
        for i in 0..<bootSys.count { bootRec[7 + i] = bootSys[i] }
        // Catalog pointer points way past EOF
        bootRec[71] = 0xFF
        bootRec[72] = 0xFF
        bootRec[73] = 0x01
        bootRec[74] = 0x00
        writeSector(fd: cfd, sector: 17, data: bootRec)

        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: cfd, sector: 18, data: term)

        let safeInspection = try ISO9660Parser.inspect(fileURL: corruptCatURL)
        #expect(!safeInspection.isElToritoBootable)
        #expect(!safeInspection.hasEFIBootImage)
        #expect(!safeInspection.hasBIOSBootImage)
        #expect(safeInspection.bootEntries.isEmpty)
    }

    @Test func testStressCorruptAndTruncatedSectors() throws {
        let tempDir = FileManager.default.temporaryDirectory

        // 1. Exactly 34,815 bytes (1 byte short of 16 sectors + 1 PVD)
        let shortURL = tempDir.appendingPathComponent("short-\(UUID().uuidString).iso")
        let shortData = Data(repeating: 0, count: 34_815)
        try shortData.write(to: shortURL)
        defer { try? FileManager.default.removeItem(at: shortURL) }
        #expect(throws: ISO9660Parser.ISOParserError.fileTooSmall) {
            _ = try ISO9660Parser.inspect(fileURL: shortURL)
        }

        // 2. Exactly 34,816 bytes, but sector 16 has invalid magic
        let (exactURL, exactFD) = try createTempISO(sectorCount: 17)
        defer {
            close(exactFD)
            try? FileManager.default.removeItem(at: exactURL)
        }
        var badMagicSector = [UInt8](repeating: 0, count: 2048)
        badMagicSector[0] = 1
        let badMagic = Array("BAD01".utf8)
        for i in 0..<5 { badMagicSector[1 + i] = badMagic[i] }
        writeSector(fd: exactFD, sector: 16, data: badMagicSector)
        #expect(throws: ISO9660Parser.ISOParserError.missingPrimaryVolumeDescriptor) {
            _ = try ISO9660Parser.inspect(fileURL: exactURL)
        }

        // 3. Valid PVD, then descriptor truncated abruptly mid-sector (e.g. file ends at 35,000 bytes)
        let (truncDescURL, truncFD) = try createTempISO(sectorCount: 18)
        defer {
            close(truncFD)
            try? FileManager.default.removeItem(at: truncDescURL)
        }
        let cd001 = Array("CD001".utf8)
        var pvd = [UInt8](repeating: 0, count: 2048)
        pvd[0] = 1
        for i in 0..<5 { pvd[1 + i] = cd001[i] }
        pvd[6] = 1
        let pvdName = Array("VALID_PVD".utf8)
        for i in 0..<pvdName.count { pvd[40 + i] = pvdName[i] }
        writeSector(fd: truncFD, sector: 16, data: ISOFixture.primary(pvd, sectors: 18))
        // Truncate file so sector 17 only has 100 bytes
        ftruncate(truncFD, off_t(17 * 2048 + 100))
        #expect(throws: ISO9660Parser.ISOParserError.invalidDescriptorSignature) {
            try ISO9660Parser.inspect(fileURL: truncDescURL)
        }

        // 4. Invalid / unknown descriptor types (type 3, 42, 254) with valid CD001 magic
        let (unkURL, unkFD) = try createTempISO(sectorCount: 22)
        defer {
            close(unkFD)
            try? FileManager.default.removeItem(at: unkURL)
        }
        writeSector(fd: unkFD, sector: 16, data: ISOFixture.primary(pvd, sectors: 22, rootSector: 21))
        for (idx, unkType) in [UInt8(3), UInt8(42), UInt8(254)].enumerated() {
            var unkDesc = [UInt8](repeating: 0, count: 2048)
            unkDesc[0] = unkType
            for i in 0..<5 { unkDesc[1 + i] = cd001[i] }
            unkDesc[6] = 1
            writeSector(fd: unkFD, sector: 17 + idx, data: unkDesc)
        }
        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: unkFD, sector: 20, data: term)
        let unkInspection = try ISO9660Parser.inspect(fileURL: unkURL)
        #expect(unkInspection.volumeIdentifier == "VALID_PVD")

        // 5. Non-standard identifiers (BEA01, NSR02) before terminator
        let (nsURL, nsFD) = try createTempISO(sectorCount: 20)
        defer {
            close(nsFD)
            try? FileManager.default.removeItem(at: nsURL)
        }
        writeSector(fd: nsFD, sector: 16, data: ISOFixture.primary(pvd, sectors: 20))
        var beaDesc = [UInt8](repeating: 0, count: 2048)
        beaDesc[0] = 0
        let bea = Array("BEA01".utf8)
        for i in 0..<5 { beaDesc[1 + i] = bea[i] }
        writeSector(fd: nsFD, sector: 17, data: beaDesc)
        writeSector(fd: nsFD, sector: 18, data: term)
        #expect(throws: ISO9660Parser.ISOParserError.invalidDescriptorSignature) {
            try ISO9660Parser.inspect(fileURL: nsURL)
        }

        // 6. Immediate terminator at Sector 16: throws missingPrimaryVolumeDescriptor
        let (termURL, termFD) = try createTempISO(sectorCount: 18)
        defer {
            close(termFD)
            try? FileManager.default.removeItem(at: termURL)
        }
        writeSector(fd: termFD, sector: 16, data: term)
        #expect(throws: ISO9660Parser.ISOParserError.missingPrimaryVolumeDescriptor) {
            _ = try ISO9660Parser.inspect(fileURL: termURL)
        }

        // 7. Max descriptor walk bound: 70 descriptors without terminator stops at sector 64 without hang
        let (maxURL, maxFD) = try createTempISO(sectorCount: 75)
        defer {
            close(maxFD)
            try? FileManager.default.removeItem(at: maxURL)
        }
        writeSector(fd: maxFD, sector: 16, data: ISOFixture.primary(pvd, sectors: 75, rootSector: 71))
        for s in 17..<70 {
            var repDesc = [UInt8](repeating: 0, count: 2048)
            repDesc[0] = 254
            for i in 0..<5 { repDesc[1 + i] = cd001[i] }
            writeSector(fd: maxFD, sector: s, data: repDesc)
        }
        #expect(throws: ISO9660Parser.ISOParserError.invalidDescriptorSignature) {
            try ISO9660Parser.inspect(fileURL: maxURL)
        }

        // 8. PVD with 0 blockCount and 0 blockSize cannot establish a volume
        let (zeroURL, zeroFD) = try createTempISO(sectorCount: 18)
        defer {
            close(zeroFD)
            try? FileManager.default.removeItem(at: zeroURL)
        }
        var zeroPvd = pvd
        zeroPvd[80] = 0; zeroPvd[81] = 0; zeroPvd[82] = 0; zeroPvd[83] = 0
        zeroPvd[128] = 0; zeroPvd[129] = 0
        writeSector(fd: zeroFD, sector: 16, data: zeroPvd)
        writeSector(fd: zeroFD, sector: 17, data: term)
        #expect(throws: ISO9660Parser.ISOParserError.invalidDescriptorSignature) {
            try ISO9660Parser.inspect(fileURL: zeroURL)
        }
    }

    @Test func testStressJolietSVDEdgeCases() throws {
        let cd001 = Array("CD001".utf8)

        func makeBaseISO() throws -> (URL, Int32) {
            let (url, fd) = try createTempISO(sectorCount: 22)
            var pvd = [UInt8](repeating: 0, count: 2048)
            pvd[0] = 1
            for i in 0..<5 { pvd[1 + i] = cd001[i] }
            pvd[6] = 1
            let asciiName = Array("BASE_ISO".utf8)
            for i in 0..<asciiName.count { pvd[40 + i] = asciiName[i] }
            writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 22))

            var term = [UInt8](repeating: 0, count: 2048)
            term[0] = 255
            for i in 0..<5 { term[1 + i] = cd001[i] }
            term[6] = 1
            writeSector(fd: fd, sector: 18, data: term)
            return (url, fd)
        }

        // 1. Chinese characters in UTF-16BE: "统信深度操作系统"
        do {
            let (url, fd) = try makeBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var svd = [UInt8](repeating: 0, count: 2048)
            svd[0] = 2
            for i in 0..<5 { svd[1 + i] = cd001[i] }
            svd[6] = 1
            svd[88] = 0x25; svd[89] = 0x2F; svd[90] = 0x40
            let chineseName = "统信深度操作系统"
            let utf16Data = chineseName.data(using: .utf16BigEndian)!
            for (i, byte) in utf16Data.enumerated() where i < 32 {
                svd[40 + i] = byte
            }
            writeSector(fd: fd, sector: 17, data: svd)
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(inspection.jolietVolumeIdentifier == chineseName)
            #expect(inspection.volumeIdentifier == chineseName)
        }

        // 2. Emojis in UTF-16BE (surrogate pairs): "💿🐧🚀"
        do {
            let (url, fd) = try makeBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var svd = [UInt8](repeating: 0, count: 2048)
            svd[0] = 2
            for i in 0..<5 { svd[1 + i] = cd001[i] }
            svd[6] = 1
            svd[88] = 0x25; svd[89] = 0x2F; svd[90] = 0x45
            let emojiName = "💿🐧🚀"
            let utf16Data = emojiName.data(using: .utf16BigEndian)!
            for (i, byte) in utf16Data.enumerated() where i < 32 {
                svd[40 + i] = byte
            }
            writeSector(fd: fd, sector: 17, data: svd)
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(inspection.jolietVolumeIdentifier == emojiName)
        }

        // 3. European accents: "Édition Français" (16 chars = 32 bytes UTF-16BE)
        do {
            let (url, fd) = try makeBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var svd = [UInt8](repeating: 0, count: 2048)
            svd[0] = 2
            for i in 0..<5 { svd[1 + i] = cd001[i] }
            svd[6] = 1
            svd[88] = 0x25; svd[89] = 0x2F; svd[90] = 0x43
            let euroName = "Édition Français"
            let utf16Data = euroName.data(using: .utf16BigEndian)!
            for (i, byte) in utf16Data.enumerated() where i < 32 {
                svd[40 + i] = byte
            }
            writeSector(fd: fd, sector: 17, data: svd)
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(inspection.jolietVolumeIdentifier == euroName)
        }

        // 4. Invalid escape sequence ('ABC'): should NOT be recognized as Joliet
        do {
            let (url, fd) = try makeBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var svd = [UInt8](repeating: 0, count: 2048)
            svd[0] = 2
            for i in 0..<5 { svd[1 + i] = cd001[i] }
            svd[6] = 1
            svd[88] = 0x41; svd[89] = 0x42; svd[90] = 0x43
            let testName = "SHOULD_IGNORE"
            let utf16Data = testName.data(using: .utf16BigEndian)!
            for (i, byte) in utf16Data.enumerated() where i < 32 {
                svd[40 + i] = byte
            }
            writeSector(fd: fd, sector: 17, data: svd)
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(inspection.jolietVolumeIdentifier == nil)
            #expect(inspection.volumeIdentifier == "BASE_ISO")
        }

        // 5. Zero escape sequence (0x00, 0x00, 0x00): not a Joliet escape
        do {
            let (url, fd) = try makeBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var svd = [UInt8](repeating: 0, count: 2048)
            svd[0] = 2
            for i in 0..<5 { svd[1 + i] = cd001[i] }
            svd[6] = 1
            svd[88] = 0x00; svd[89] = 0x00; svd[90] = 0x00
            let legacyName = "LEGACY_JOLIET"
            let utf16Data = legacyName.data(using: .utf16BigEndian)!
            for (i, byte) in utf16Data.enumerated() where i < 32 {
                svd[40 + i] = byte
            }
            writeSector(fd: fd, sector: 17, data: svd)
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(inspection.jolietVolumeIdentifier == nil)
            #expect(inspection.volumeIdentifier == "BASE_ISO")
        }

        // 6. Empty / all-spaces Joliet label: ignored, keeps PVD label
        do {
            let (url, fd) = try makeBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var svd = [UInt8](repeating: 0, count: 2048)
            svd[0] = 2
            for i in 0..<5 { svd[1 + i] = cd001[i] }
            svd[6] = 1
            svd[88] = 0x25; svd[89] = 0x2F; svd[90] = 0x45
            for i in stride(from: 40, to: 72, by: 2) {
                svd[i] = 0x00
                svd[i + 1] = 0x20
            }
            writeSector(fd: fd, sector: 17, data: svd)
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(inspection.jolietVolumeIdentifier == nil)
            #expect(inspection.volumeIdentifier == "BASE_ISO")
        }

        // 7. Corrupted UTF-16 sequence (high surrogate without low surrogate)
        do {
            let (url, fd) = try makeBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var svd = [UInt8](repeating: 0, count: 2048)
            svd[0] = 2
            for i in 0..<5 { svd[1 + i] = cd001[i] }
            svd[6] = 1
            svd[88] = 0x25; svd[89] = 0x2F; svd[90] = 0x45
            svd[40] = 0xD8; svd[41] = 0x3D
            svd[42] = 0x00; svd[43] = 0x41
            writeSector(fd: fd, sector: 17, data: svd)
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(inspection.jolietVolumeIdentifier == nil)
        }
    }

    @Test func testStressElToritoCatalogEdgeCases() throws {
        let cd001 = Array("CD001".utf8)

        func makeBootableBaseISO(catalogLBA: UInt32 = 20) throws -> (URL, Int32) {
            let (url, fd) = try createTempISO(sectorCount: 202)
            var pvd = [UInt8](repeating: 0, count: 2048)
            pvd[0] = 1
            for i in 0..<5 { pvd[1 + i] = cd001[i] }
            pvd[6] = 1
            writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 202))

            var bootRecord = [UInt8](repeating: 0, count: 2048)
            bootRecord[0] = 0
            for i in 0..<5 { bootRecord[1 + i] = cd001[i] }
            bootRecord[6] = 1
            let bootSys = Array("EL TORITO SPECIFICATION".utf8)
            for i in 0..<bootSys.count { bootRecord[7 + i] = bootSys[i] }
            bootRecord[71] = UInt8(catalogLBA & 0xFF)
            bootRecord[72] = UInt8((catalogLBA >> 8) & 0xFF)
            bootRecord[73] = UInt8((catalogLBA >> 16) & 0xFF)
            bootRecord[74] = UInt8((catalogLBA >> 24) & 0xFF)
            writeSector(fd: fd, sector: 17, data: bootRecord)

            var term = [UInt8](repeating: 0, count: 2048)
            term[0] = 255
            for i in 0..<5 { term[1 + i] = cd001[i] }
            term[6] = 1
            writeSector(fd: fd, sector: 18, data: term)
            return (url, fd)
        }

        // 1. Invalid Validation Key (Header ID != 0x01, or key != 0x55AA)
        do {
            let (url, fd) = try makeBootableBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var catalog = [UInt8](repeating: 0, count: 2048)
            catalog[0] = 0x02
            catalog[30] = 0x55; catalog[31] = 0xAA
            writeSector(fd: fd, sector: 20, data: ISOFixture.checksummed(catalog))
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(!inspection.isElToritoBootable)
            #expect(!inspection.hasBIOSBootImage)
            #expect(!inspection.hasEFIBootImage)
            #expect(inspection.bootEntries.isEmpty)
        }

        do {
            let (url, fd) = try makeBootableBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var catalog = [UInt8](repeating: 0, count: 2048)
            catalog[0] = 0x01
            catalog[30] = 0x00; catalog[31] = 0x00
            writeSector(fd: fd, sector: 20, data: ISOFixture.checksummed(catalog))
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(!inspection.isElToritoBootable)
            #expect(inspection.bootEntries.isEmpty)
        }

        // 2. Corrupted section header IDs (0x42 instead of 0x90/0x91): advances safely
        do {
            let (url, fd) = try makeBootableBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var catalog = [UInt8](repeating: 0, count: 2048)
            catalog[0] = 0x01; catalog[30] = 0x55; catalog[31] = 0xAA
            catalog[32] = 0x88
            catalog[38] = 4
            catalog[40] = 30
            catalog[64] = 0x42
            writeSector(fd: fd, sector: 20, data: ISOFixture.checksummed(catalog))
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(inspection.hasBIOSBootImage)
            #expect(inspection.bootEntries.count == 1) // Retain only the default entry.
        }

        // 3. Consecutive empty section headers (0x90 followed immediately by 0x91)
        do {
            let (url, fd) = try makeBootableBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var catalog = [UInt8](repeating: 0, count: 2048)
            catalog[0] = 0x01; catalog[30] = 0x55; catalog[31] = 0xAA
            catalog[32] = 0x88
            catalog[38] = 4
            catalog[40] = 30
            catalog[64] = 0x90
            catalog[65] = 0xEF
            catalog[96] = 0x91
            catalog[97] = 0x00
            writeSector(fd: fd, sector: 20, data: ISOFixture.checksummed(catalog))
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(!inspection.hasEFIBootImage)
            #expect(inspection.hasBIOSBootImage)
            #expect(inspection.bootEntries.count == 1)
        }

        // 4. Multi-platform catalog with multiple section entries across EFI and BIOS
        do {
            let (url, fd) = try makeBootableBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            var catalog = [UInt8](repeating: 0, count: 2048)
            catalog[0] = 0x01; catalog[30] = 0x55; catalog[31] = 0xAA
            catalog[32] = 0x88; catalog[38] = 4; catalog[40] = 30

            // Offset 64: EFI section header
            catalog[64] = 0x90; catalog[65] = 0xEF; catalog[66] = 3
            for i in 0..<3 {
                let off = 96 + i * 32
                catalog[off] = 0x88
                catalog[off + 8] = UInt8(100 + i)
            }
            // Offset 192: BIOS section header
            catalog[192] = 0x91; catalog[193] = 0x00; catalog[194] = 2
            for i in 0..<2 {
                let off = 224 + i * 32
                catalog[off] = 0x88
                catalog[off + 6] = 4
                catalog[off + 8] = UInt8(200 + i)
            }
            writeSector(fd: fd, sector: 20, data: ISOFixture.checksummed(catalog))
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(inspection.hasEFIBootImage)
            #expect(inspection.hasBIOSBootImage)
            #expect(inspection.bootEntries.count == 6)
        }

        // 5. Entire catalog all 0xFF
        do {
            let (url, fd) = try makeBootableBaseISO()
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            let ffCatalog = [UInt8](repeating: 0xFF, count: 2048)
            writeSector(fd: fd, sector: 20, data: ffCatalog)
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(inspection.bootEntries.isEmpty)
        }
    }

    @Test func testStressSystemAreaSector0MBREdgeCases() throws {
        let cd001 = Array("CD001".utf8)

        func makeISOWithMBR(mbr: [UInt8]) throws -> (URL, Int32) {
            let (url, fd) = try createTempISO(sectorCount: 20)
            _ = pwrite(fd, mbr, 512, 0)

            var pvd = [UInt8](repeating: 0, count: 2048)
            pvd[0] = 1
            for i in 0..<5 { pvd[1 + i] = cd001[i] }
            pvd[6] = 1
            writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 20))

            var term = [UInt8](repeating: 0, count: 2048)
            term[0] = 255
            for i in 0..<5 { term[1 + i] = cd001[i] }
            term[6] = 1
            writeSector(fd: fd, sector: 17, data: term)
            return (url, fd)
        }

        // 1. Sector 0 completely zeroed: isIsohybrid == false
        do {
            let mbr = [UInt8](repeating: 0, count: 512)
            let (url, fd) = try makeISOWithMBR(mbr: mbr)
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(!inspection.isIsohybrid)
        }

        // 2. Sector 0 has valid MBR signature 0x55AA, but partition table is empty (all zeroes)
        do {
            var mbr = [UInt8](repeating: 0, count: 512)
            mbr[510] = 0x55; mbr[511] = 0xAA
            let (url, fd) = try makeISOWithMBR(mbr: mbr)
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(!inspection.isIsohybrid)
        }

        // 3. Sector 0 has valid 0x55AA, partition 1 has bootIndicator = 0x80 (Active)
        do {
            var mbr = [UInt8](repeating: 0, count: 512)
            mbr[510] = 0x55; mbr[511] = 0xAA
            mbr[446] = 0x80
            let (url, fd) = try makeISOWithMBR(mbr: mbr)
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(!inspection.isIsohybrid)
        }

        // 4. Sector 0 has valid 0x55AA, partition 1 has pType = 0x83 (Linux)
        do {
            var mbr = [UInt8](repeating: 0, count: 512)
            mbr[510] = 0x55; mbr[511] = 0xAA
            mbr[450] = 0x83
            let (url, fd) = try makeISOWithMBR(mbr: mbr)
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(!inspection.isIsohybrid)
        }

        // 5. Sector 0 has valid 0x55AA, partition 2 has pType = 0xEF (EFI)
        do {
            var mbr = [UInt8](repeating: 0, count: 512)
            mbr[510] = 0x55; mbr[511] = 0xAA
            mbr[466] = 0xEF
            let (url, fd) = try makeISOWithMBR(mbr: mbr)
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(!inspection.isIsohybrid)
        }

        // 6. Sector 0 has valid 0x55AA, partition 3 has pType = 0x07 (exFAT/NTFS) with sector count > 0
        do {
            var mbr = [UInt8](repeating: 0, count: 512)
            mbr[510] = 0x55; mbr[511] = 0xAA
            mbr[478 + 4] = 0x07
            mbr[478 + 12] = 0x20
            let (url, fd) = try makeISOWithMBR(mbr: mbr)
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(inspection.isIsohybrid)
        }

        // 7. Invalid MBR signature (0xAA55): must NOT detect isohybrid even with 0x83 / 0x80
        do {
            var mbr = [UInt8](repeating: 0, count: 512)
            mbr[510] = 0xAA; mbr[511] = 0x55
            mbr[446] = 0x80
            mbr[450] = 0x83
            let (url, fd) = try makeISOWithMBR(mbr: mbr)
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(!inspection.isIsohybrid)
        }

        // 8. Sector 0 has valid 0x55AA, but partition entry has bootIndicator != 0x80 (e.g. 0x01) and pType == 0
        do {
            var mbr = [UInt8](repeating: 0, count: 512)
            mbr[510] = 0x55; mbr[511] = 0xAA
            mbr[446] = 0x01
            mbr[450] = 0x00
            let (url, fd) = try makeISOWithMBR(mbr: mbr)
            defer { close(fd); try? FileManager.default.removeItem(at: url) }
            let inspection = try ISO9660Parser.inspect(fileURL: url)
            #expect(!inspection.isIsohybrid)
        }
    }
}
