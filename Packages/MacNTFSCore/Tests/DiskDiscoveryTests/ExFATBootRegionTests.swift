import DiskDomain
import Foundation
import Testing
@testable import DiskDiscovery

/// Two synthetic 12-sector regions for a 1 GiB volume at a 1 MiB offset.
func exfatBootRegions(sector: Int = 512) -> Data {
    let length = 1_073_741_824 / sector
    var header = exfatBootSector(volumeLength: UInt64(length), clusterCount: UInt32((length - 8192) / 8),
                                 bytesPerSectorShift: UInt8(sector.trailingZeroBitCount))
    let offset = UInt64(1_048_576 / sector).littleEndian
    withUnsafeBytes(of: offset) { header.replaceSubrange(64..<72, with: $0) }
    var region = header + Data(repeating: 0, count: 12 * sector - 512)
    for number in 1...8 {
        let end = (number + 1) * sector
        region[end - 2] = 0x55
        region[end - 1] = 0xaa
    }
    var bytes = region + region
    sealExFATFixture(&bytes, sector: sector)
    return bytes
}

func sealExFATFixture(_ bytes: inout Data, sector: Int) {
    for start in [0, 12 * sector] {
        var sum: UInt32 = 0
        for index in 0..<(11 * sector) {
            if [106, 107, 112].contains(index) { continue }
            sum = ((sum & 1 == 0 ? 0 : 0x8000_0000) + sum / 2) &+ UInt32(bytes[start + index])
        }
        for index in (11 * sector)..<(12 * sector) {
            bytes[start + index] = UInt8(truncatingIfNeeded: sum >> (8 * (index % 4)))
        }
    }
}

private func inspectRegions(_ bytes: Data, sector: UInt32 = 512, size: UInt64 = 1_073_741_824,
                            start: UInt64 = 1_048_576) -> FATBootSectorProbe.ExFATGeometry? {
    FATBootSectorProbe.inspectExFATBootRegions(bytes, sectorSize: sector, partitionSizeBytes: size,
                                             partitionStartBytes: start)
}

@Test func exfatRegionChecksumsMatchIndependentVectors() throws {
    // Reference values computed independently from packed little-endian fields.
    let vectors: [(Int, UInt32)] = [(512, 0xa9274890), (1024, 0xa9238808), (2048, 0xa921c7c4), (4096, 0xa92106a4)]
    for (sector, checksum) in vectors {
        let bytes = exfatBootRegions(sector: sector)
        let expected = withUnsafeBytes(of: checksum.littleEndian) { Data($0) }
        for index in [11 * sector, 23 * sector] {
            #expect(bytes[index..<(index + 4)] == expected)
        }
        let shifted = (Data([0x77]) + bytes).dropFirst()
        let geometry = try #require(inspectRegions(shifted, sector: UInt32(sector)))
        #expect(geometry.bootRegionsVerified)
        #expect(geometry.bytesPerSector == UInt32(sector))
        #expect(geometry.volumeSizeBytes == 1_073_741_824)
        #expect(FATBootSectorProbe.inspectExFAT(bytes)?.bootRegionsVerified == false)
        #expect(inspectRegions(bytes.dropLast(), sector: UInt32(sector)) == nil)
        #expect(inspectRegions(bytes + Data([0]), sector: UInt32(sector)) == nil)
    }
}

@Test func exfatRegionChecksEveryChecksumWordAndExtendedSignature() {
    for sector in [512, 4096] {
        let original = exfatBootRegions(sector: sector)
        for start in [0, 12 * sector] {
            for i in [120, 511, 2 * sector + 4, 9 * sector, 10 * sector + 1,
                      11 * sector, 11 * sector + 5, 11 * sector + sector / 2, 12 * sector - 1] {
                var copy = original
                copy[start + i] ^= 0x80
                #expect(inspectRegions(copy, sector: UInt32(sector)) == nil)
            }
            for number in 1...8 {
                var copy = original
                copy[start + (number + 1) * sector - 4] = 1
                sealExFATFixture(&copy, sector: sector)
                #expect(inspectRegions(copy, sector: UInt32(sector)) == nil)
            }
        }
    }
}

@Test func exfatRegionSeparatesStaleReportsFromProtectedParameters() throws {
    var bytes = exfatBootRegions()
    bytes[106] = 6
    bytes[107] = 0x40
    bytes[112] = 0xff
    let geometry = try #require(inspectRegions(bytes))
    #expect(geometry.isDirty && geometry.hasMediaFailure && geometry.hasUnknownFlags)
    #expect(!geometry.isClean)
    #expect(geometry.reportedUsagePercent == nil)
    let backup = 12 * 512
    bytes[106] = 0
    bytes[107] = 0
    bytes[112] = 17
    bytes[backup + 106] = 6
    bytes[backup + 107] = 0x10
    bytes[backup + 112] = 80
    let current = try #require(inspectRegions(bytes))
    #expect(current.isClean && current.reportedUsagePercent == 17)
    for i in [64, 96, 100, 104, 111, 510] {
        var divergent = bytes
        divergent[backup + i] ^= 1
        sealExFATFixture(&divergent, sector: 512)
        #expect(inspectRegions(divergent) == nil)
    }
    bytes[backup + 120] = 1
    sealExFATFixture(&bytes, sector: 512)
    #expect(inspectRegions(bytes) == current)
    bytes[112] = 101
    #expect(inspectRegions(bytes) == nil)
}

@Test func exfatRegionRequiresIndependentPartitionBounds() {
    var bytes = exfatBootRegions()
    #expect(inspectRegions(bytes, size: 0) == nil)
    #expect(inspectRegions(bytes, size: 1_073_741_823) == nil)
    #expect(inspectRegions(bytes, start: 1_048_577) == nil)
    #expect(inspectRegions(bytes, start: 2_097_152) == nil)
    for sector: UInt32 in [0, 1, 511, 1024, 4096, .max] {
        #expect(inspectRegions(bytes, sector: sector) == nil)
    }
    for start in [0, 12 * 512] { bytes[start + 65] = 0 }
    sealExFATFixture(&bytes, sector: 512)
    #expect(inspectRegions(bytes, start: 2_097_152) != nil)
}
