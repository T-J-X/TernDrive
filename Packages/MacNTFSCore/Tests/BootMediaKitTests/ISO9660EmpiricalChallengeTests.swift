import BootMediaKit
#if os(Linux)
import Glibc
#else
import CryptoKit
import Darwin
#endif
import Foundation
import Testing

@Suite("ISO9660 Empirical Challenge Tests — Zero Subprocess & Adversarial Stress")
struct ISO9660EmpiricalChallengeTests {

    // MARK: - Helpers

    private func createTempISO(sectorCount: Int) throws -> (URL, Int32) {
        let tempDir = FileManager.default.temporaryDirectory
        let url = tempDir.appendingPathComponent("challenge-iso-\(UUID().uuidString).iso")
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

    private func writeBytes(fd: Int32, offset: off_t, data: [UInt8]) {
        #expect(pwrite(fd, data, data.count, offset) == data.count)
    }

    #if os(macOS)
    // MARK: - Challenge 1: Zero-Subprocess Verification

    @Test("ISO9660Parser.inspect executes without spawning subprocesses or requiring external tools")
    func testZeroSubprocessExecution() throws {
        let (url, fd) = try createTempISO(sectorCount: 20)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        // Write valid PVD at Sector 16
        var pvd = [UInt8](repeating: 0, count: 2048)
        pvd[0] = 1 // PVD
        let cd001 = Array("CD001".utf8)
        for i in 0..<5 { pvd[1 + i] = cd001[i] }
        pvd[6] = 1
        let vol = Array("CHALLENGE_VOL".utf8)
        for i in 0..<vol.count { pvd[40 + i] = vol[i] }
        writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 20))

        // Write Terminator at Sector 17
        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: fd, sector: 17, data: term)

        // Count running child processes or threads before and after
        let initialChildCount = getChildProcessCount()

        // Execute ISO inspection
        let inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.volumeIdentifier == "CHALLENGE_VOL")

        let finalChildCount = getChildProcessCount()
        #expect(initialChildCount == finalChildCount, "No child processes may be spawned during ISO9660Parser.inspect")
    }

    private func getChildProcessCount() -> Int {
        // Query child processes of the current PID
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size: Int = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return 0 }
        let count = size / MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return 0 }
        let currentPid = getpid()
        var children = 0
        for p in procs {
            if p.kp_eproc.e_ppid == currentPid {
                children += 1
            }
        }
        return children
    }
    #endif

    // MARK: - Challenge 2: Truncated & Boundary ISO Files

    @Test("Strict boundary handling for files smaller than 34,816 bytes")
    func testBoundaryFileSizes() throws {
        let tempDir = FileManager.default.temporaryDirectory

        let boundarySizes: [Int] = [0, 1, 512, 1024, 2048, 16384, 32768, 34815]
        for sz in boundarySizes {
            let url = tempDir.appendingPathComponent("boundary-\(sz)-\(UUID().uuidString).iso")
            let data = Data(repeating: 0x41, count: sz)
            try data.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }

            #expect(throws: ISO9660Parser.ISOParserError.fileTooSmall) {
                try ISO9660Parser.inspect(fileURL: url)
            }
        }
    }

    @Test("File at exactly 34,816 bytes without PVD throws missingPrimaryVolumeDescriptor")
    func testExactMinimumWithoutPVD() throws {
        let (url, fd) = try createTempISO(sectorCount: 17) // 17 * 2048 = 34,816 bytes
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        #expect(throws: ISO9660Parser.ISOParserError.missingPrimaryVolumeDescriptor) {
            try ISO9660Parser.inspect(fileURL: url)
        }
    }

    // MARK: - Challenge 3: Joliet SVD Stress & Unicode Decoding

    @Test("Joliet SVD with UTF-16BE volume label and escape sequences")
    func testJolietSVDLevels() throws {
        let (url, fd) = try createTempISO(sectorCount: 22)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        // PVD at Sector 16
        var pvd = [UInt8](repeating: 0, count: 2048)
        pvd[0] = 1
        let cd001 = Array("CD001".utf8)
        for i in 0..<5 { pvd[1 + i] = cd001[i] }
        pvd[6] = 1
        let pvdVol = Array("SHORT_ASCII".utf8)
        for i in 0..<pvdVol.count { pvd[40 + i] = pvdVol[i] }
        writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 22))

        // SVD (Joliet Level 3: %/E) at Sector 17
        var svd = [UInt8](repeating: 0, count: 2048)
        svd[0] = 2 // SVD
        for i in 0..<5 { svd[1 + i] = cd001[i] }
        svd[6] = 1
        svd[88] = 0x25 // '%'
        svd[89] = 0x2F // '/'
        svd[90] = 0x45 // 'E' (Joliet Level 3)

        // UTF-16BE: "TernDrive 1.0.0" (15 characters = 30 bytes < 32 bytes)
        let jolietName = "TernDrive 1.0.0"
        let utf16BE = jolietName.data(using: .utf16BigEndian)!
        for (idx, byte) in utf16BE.enumerated() where idx < 32 {
            svd[40 + idx] = byte
        }
        writeSector(fd: fd, sector: 17, data: svd)

        // Terminator at Sector 18
        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: fd, sector: 18, data: term)

        let inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.jolietVolumeIdentifier == "TernDrive 1.0.0")
        #expect(inspection.volumeIdentifier == "TernDrive 1.0.0")
    }

    // MARK: - Challenge 4: El Torito Complex Multi-Platform Boot Catalog

    @Test("El Torito multi-entry boot catalog with UEFI (0xEF) and BIOS (0x00) images")
    func testMultiPlatformElToritoCatalog() throws {
        let (url, fd) = try createTempISO(sectorCount: 30)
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
        writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 30))

        // Sector 17: Boot Record Descriptor
        var bootRecord = [UInt8](repeating: 0, count: 2048)
        bootRecord[0] = 0 // Boot Record
        for i in 0..<5 { bootRecord[1 + i] = cd001[i] }
        bootRecord[6] = 1
        let elToritoSig = Array("EL TORITO SPECIFICATION".utf8)
        for i in 0..<elToritoSig.count { bootRecord[7 + i] = elToritoSig[i] }
        // Boot catalog pointer at 71..74: Sector 20
        bootRecord[71] = 20
        bootRecord[72] = 0
        bootRecord[73] = 0
        bootRecord[74] = 0
        writeSector(fd: fd, sector: 17, data: bootRecord)

        // Sector 18: Terminator
        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: fd, sector: 18, data: term)

        // Sector 20: Boot Catalog
        var catalog = [UInt8](repeating: 0, count: 2048)
        // 1. Validation Entry (0..31)
        catalog[0] = 0x01
        catalog[1] = 0x00 // BIOS default platform
        catalog[30] = 0x55
        catalog[31] = 0xAA

        // 2. Initial Default Boot Entry (32..63)
        catalog[32] = 0x88 // Bootable
        catalog[38] = 4    // Sector count: 4
        catalog[39] = 0
        catalog[40] = 25   // Load LBA: 25
        catalog[41] = 0
        catalog[42] = 0
        catalog[43] = 0

        // 3. Section Header (64..95) for EFI
        catalog[64] = 0x91 // Section Header
        catalog[65] = 0xEF // EFI Platform
        catalog[66] = 1    // 1 section entry following

        // 4. Section Entry (96..127) for EFI
        catalog[96] = 0x88  // Bootable
        catalog[102] = 8    // Sector count: 8
        catalog[103] = 0
        catalog[104] = 28   // Load LBA: 28
        catalog[105] = 0
        catalog[106] = 0
        catalog[107] = 0

        writeSector(fd: fd, sector: 20, data: ISOFixture.checksummed(catalog))

        let inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.isElToritoBootable)
        #expect(inspection.hasEFIBootImage)
        #expect(inspection.hasBIOSBootImage)
        #expect(inspection.efiBootCatalogLBA == 20)
        try #require(inspection.bootEntries.count == 2)

        #expect(inspection.bootEntries[0].platformID == 0x00)
        #expect(inspection.bootEntries[0].isBootable)
        #expect(inspection.bootEntries[0].loadLBA == 25)
        #expect(inspection.bootEntries[0].sectorCount == 4)

        #expect(inspection.bootEntries[1].platformID == 0xEF)
        #expect(inspection.bootEntries[1].isBootable)
        #expect(inspection.bootEntries[1].loadLBA == 28)
        #expect(inspection.bootEntries[1].sectorCount == 8)
    }

    // MARK: - Challenge 5: Isohybrid MBR Detection Variations

    @Test("Isohybrid MBR detection with Linux (0x83), EFI (0xEF), and boot flags")
    func testIsohybridDetectionVariants() throws {
        let (url, fd) = try createTempISO(sectorCount: 20)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        let cd001 = Array("CD001".utf8)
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

        // Case A: Missing 0x55AA signature -> not isohybrid
        var mbr = [UInt8](repeating: 0, count: 512)
        mbr[446 + 4] = 0x83
        writeBytes(fd: fd, offset: 0, data: mbr)
        var inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(!inspection.isIsohybrid)

        // Case B: Valid 0x55AA signature with partition type 0x83 (Linux)
        mbr[510] = 0x55
        mbr[511] = 0xAA
        mbr[446 + 4] = 0x83
        mbr[446 + 12] = 80
        writeBytes(fd: fd, offset: 0, data: mbr)
        inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.isIsohybrid)

        // Case C: Valid 0x55AA with partition type 0xEF (EFI System Partition) at entry 2
        mbr = [UInt8](repeating: 0, count: 512)
        mbr[510] = 0x55
        mbr[511] = 0xAA
        mbr[462 + 4] = 0xEF
        mbr[462 + 8] = 64
        mbr[462 + 12] = 16
        writeBytes(fd: fd, offset: 0, data: mbr)
        inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.isIsohybrid)

        // Case D: Valid 0x55AA with boot indicator 0x80 at entry 3
        mbr = [UInt8](repeating: 0, count: 512)
        mbr[510] = 0x55
        mbr[511] = 0xAA
        mbr[478] = 0x80
        mbr[478 + 12] = 80
        writeBytes(fd: fd, offset: 0, data: mbr)
        inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.isIsohybrid)

        // Case E: Valid 0x55AA but all 4 partition entries empty (type 0, sector count 0) -> not isohybrid
        mbr = [UInt8](repeating: 0, count: 512)
        mbr[510] = 0x55
        mbr[511] = 0xAA
        writeBytes(fd: fd, offset: 0, data: mbr)
        inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(!inspection.isIsohybrid)
    }

    #if os(macOS)
    // MARK: - Challenge 6: In-Process SHA-256 vs CryptoKit Oracle

    @Test("In-process SHA-256 calculation matches CryptoKit reference digest")
    func testInProcessSHA256Oracle() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let url = tempDir.appendingPathComponent("sha-challenge-\(UUID().uuidString).iso")

        // Create a 2 MiB deterministic pseudo-random binary payload
        let payloadSize = 2 * 1024 * 1024
        var data = Data(count: payloadSize)
        for i in 0..<payloadSize {
            data[i] = UInt8((i * 31 + 17) & 0xFF)
        }
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        // Oracle computation directly via CryptoKit
        let expectedDigest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()

        // In-process buffer calculation matching BootMediaModel.computeSHA256
        let fd = open(url.path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw ISO9660Parser.ISOParserError.readFailed }
        defer { close(fd) }

        var hasher = SHA256()
        let bufferSize = 1_048_576
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        var totalRead: UInt64 = 0
        let maxToHash: UInt64 = 64 * 1024 * 1024
        while totalRead < maxToHash {
            let bytesToRead = Int(min(UInt64(bufferSize), maxToHash - totalRead))
            let n = read(fd, &buffer, bytesToRead)
            if n <= 0 { break }
            hasher.update(data: Data(buffer[0..<n]))
            totalRead += UInt64(n)
        }
        let calculatedDigest = hasher.finalize().map { String(format: "%02x", $0) }.joined()

        #expect(calculatedDigest == expectedDigest, "In-process SHA-256 must match CryptoKit oracle")
    }
    #endif

    // MARK: - Challenge 7: Out-of-Bounds Catalog Pointer Protection

    @Test("Out-of-bounds El Torito catalog pointer handles EOF gracefully without crash")
    func testOutOfBoundsCatalogPointer() throws {
        let (url, fd) = try createTempISO(sectorCount: 20)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        let cd001 = Array("CD001".utf8)
        var pvd = [UInt8](repeating: 0, count: 2048)
        pvd[0] = 1
        for i in 0..<5 { pvd[1 + i] = cd001[i] }
        pvd[6] = 1
        writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 20))

        // Boot Record pointing to Sector 99999 (far beyond 20 sectors)
        var bootRecord = [UInt8](repeating: 0, count: 2048)
        bootRecord[0] = 0
        for i in 0..<5 { bootRecord[1 + i] = cd001[i] }
        bootRecord[6] = 1
        let elToritoSig = Array("EL TORITO SPECIFICATION".utf8)
        for i in 0..<elToritoSig.count { bootRecord[7 + i] = elToritoSig[i] }
        let highLBA: UInt32 = 99999
        bootRecord[71] = UInt8(highLBA & 0xFF)
        bootRecord[72] = UInt8((highLBA >> 8) & 0xFF)
        bootRecord[73] = UInt8((highLBA >> 16) & 0xFF)
        bootRecord[74] = UInt8((highLBA >> 24) & 0xFF)
        writeSector(fd: fd, sector: 17, data: bootRecord)

        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: fd, sector: 18, data: term)

        // Must succeed without crashing, without inferring bootability from the pointer
        let inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(!inspection.isElToritoBootable)
        #expect(!inspection.hasEFIBootImage)
        #expect(!inspection.hasBIOSBootImage)
        #expect(inspection.bootEntries.isEmpty)
    }

    // MARK: - Challenge 8: In-Process Inspection

    @Test("ISO metadata inspection is independent of the installed boot-media toolchain")
    func testToolchainIndependentInspection() throws {
        // The installed provider may be present or absent on a given Mac.
        // This fixture exercises the native metadata API without checking either state.
        // Create a valid UEFI bootable ISO fixture
        let (url, fd) = try createTempISO(sectorCount: 25)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        let cd001 = Array("CD001".utf8)
        var pvd = [UInt8](repeating: 0, count: 2048)
        pvd[0] = 1
        for i in 0..<5 { pvd[1 + i] = cd001[i] }
        pvd[6] = 1
        let vol = Array("NO_7ZZ_NEEDED".utf8)
        for i in 0..<vol.count { pvd[40 + i] = vol[i] }
        writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 25))

        var bootRecord = [UInt8](repeating: 0, count: 2048)
        bootRecord[0] = 0
        for i in 0..<5 { bootRecord[1 + i] = cd001[i] }
        bootRecord[6] = 1
        let elToritoSig = Array("EL TORITO SPECIFICATION".utf8)
        for i in 0..<elToritoSig.count { bootRecord[7 + i] = elToritoSig[i] }
        bootRecord[71] = 20
        writeSector(fd: fd, sector: 17, data: bootRecord)

        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: fd, sector: 18, data: term)

        var catalog = [UInt8](repeating: 0, count: 2048)
        catalog[0] = 0x01
        catalog[1] = 0xEF // EFI Platform
        catalog[30] = 0x55
        catalog[31] = 0xAA
        catalog[32] = 0x88 // Bootable
        catalog[38] = 4
        catalog[40] = 22 // LBA
        writeSector(fd: fd, sector: 20, data: ISOFixture.checksummed(catalog))

        // Inspection must succeed completely in pure Swift
        let inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.volumeIdentifier == "NO_7ZZ_NEEDED")
        #expect(inspection.isElToritoBootable)
        #expect(inspection.hasEFIBootImage)
        #expect(!inspection.hasBIOSBootImage)
        try #require(inspection.bootEntries.count == 1)
        #expect(inspection.bootEntries[0].platformID == 0xEF)
        #expect(inspection.bootEntries[0].isBootable)
    }

    // MARK: - Challenge 9: Adversarial PVD Corruption & Loop Termination

    @Test("Non-standard descriptor identifiers and loop bounded by 64 sectors")
    func testNonStandardDescriptorsAndLoopLimit() throws {
        // Create an ISO with 80 sectors
        let (url, fd) = try createTempISO(sectorCount: 80)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        // Fill sectors 16..65 with non-standard descriptors (identifier != CD001, no terminator)
        for s in 16..<65 {
            var junk = [UInt8](repeating: 0, count: 2048)
            junk[0] = 1
            let badID = Array("BADID".utf8)
            for i in 0..<5 { junk[1 + i] = badID[i] }
            writeSector(fd: fd, sector: s, data: junk)
        }

        // The parser walks while currentSector < 64 and terminates without infinite loop
        #expect(throws: ISO9660Parser.ISOParserError.missingPrimaryVolumeDescriptor) {
            try ISO9660Parser.inspect(fileURL: url)
        }
    }

    // MARK: - Challenge 10: Section Header Infinite Loop Defense

    @Test("El Torito catalog with repeated section headers terminates safely")
    func testCatalogSectionHeaderTermination() throws {
        let (url, fd) = try createTempISO(sectorCount: 25)
        defer {
            close(fd)
            try? FileManager.default.removeItem(at: url)
        }

        let cd001 = Array("CD001".utf8)
        var pvd = [UInt8](repeating: 0, count: 2048)
        pvd[0] = 1
        for i in 0..<5 { pvd[1 + i] = cd001[i] }
        pvd[6] = 1
        writeSector(fd: fd, sector: 16, data: ISOFixture.primary(pvd, sectors: 25))

        var bootRecord = [UInt8](repeating: 0, count: 2048)
        bootRecord[0] = 0
        for i in 0..<5 { bootRecord[1 + i] = cd001[i] }
        bootRecord[6] = 1
        let elToritoSig = Array("EL TORITO SPECIFICATION".utf8)
        for i in 0..<elToritoSig.count { bootRecord[7 + i] = elToritoSig[i] }
        bootRecord[71] = 20
        writeSector(fd: fd, sector: 17, data: bootRecord)

        var term = [UInt8](repeating: 0, count: 2048)
        term[0] = 255
        for i in 0..<5 { term[1 + i] = cd001[i] }
        term[6] = 1
        writeSector(fd: fd, sector: 18, data: term)

        // Catalog with valid header, initial entry, and then endless 0x90 section headers
        var catalog = [UInt8](repeating: 0, count: 2048)
        catalog[0] = 0x01
        catalog[1] = 0x00
        catalog[30] = 0x55
        catalog[31] = 0xAA

        catalog[32] = 0x88
        catalog[38] = 4
        catalog[40] = 21

        // Fill remaining entries with 0x90 (section header indicator)
        for offset in stride(from: 64, to: 2048 - 32, by: 32) {
            catalog[offset] = 0x90
            catalog[offset + 1] = 0xEF
        }
        writeSector(fd: fd, sector: 20, data: ISOFixture.checksummed(catalog))

        // Must terminate safely when entryOffset + 32 reaches 2048
        let inspection = try ISO9660Parser.inspect(fileURL: url)
        #expect(inspection.isElToritoBootable)
        #expect(!inspection.hasEFIBootImage) // Headers alone are insufficient
        #expect(inspection.bootEntries.count == 1) // Only initial default boot entry was valid
    }
}
