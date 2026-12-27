import DiskDomain
import Foundation
import Testing
@testable import DiskDiscovery

func validNTFSBootSector(partitionSectors: UInt64 = 204_800, bytesPerSector: UInt16 = 512) -> Data {
    var bytes = Data(repeating: 0, count: 512)
    func u16(_ value: UInt16, _ offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }
    func u64(_ value: UInt64, _ offset: Int) {
        for i in 0..<8 {
            bytes[offset + i] = UInt8((value >> (i * 8)) & 0xFF)
        }
    }

    // Jump
    bytes[0] = 0xEB; bytes[1] = 0x52; bytes[2] = 0x90
    // OEM
    bytes.replaceSubrange(3..<11, with: Array("NTFS    ".utf8))
    // Keep 4 KiB clusters for either supported logical sector size.
    u16(bytesPerSector, 11)
    bytes[13] = bytesPerSector == 4096 ? 1 : 8
    // Reserved sectors: 0
    u16(0, 14)
    // Media descriptor: 0xF8
    bytes[21] = 0xF8
    // Total sectors
    u64(partitionSectors, 40)
    // $MFT cluster: 4
    u64(4, 48)
    // $MFTMirr cluster: 2
    u64(2, 56)
    // Clusters per file record: -10 (0xF6) = 1024 bytes
    bytes[64] = UInt8(bitPattern: -10)
    // Clusters per index buffer: -12 (0xF4) = 4096 bytes
    bytes[68] = UInt8(bitPattern: -12)
    // Serial number
    u64(0x0123_4567_89AB_CDEF, 72)
    // Signature
    bytes[510] = 0x55; bytes[511] = 0xAA

    return bytes
}

@Test func ntfsProbeRecognizesValidVBR() {
    let vbr = validNTFSBootSector()
    let partitionSizeBytes: UInt64 = 204_800 * 512 // 104,857,600 bytes (~100 MiB)
    #expect(NTFSBootSectorProbe.recognize(vbr, partitionSizeBytes: partitionSizeBytes) == .ntfs)

    let info = NTFSBootSectorProbe.inspect(vbr, partitionSizeBytes: partitionSizeBytes)
    #expect(info != nil)
    #expect(info?.bytesPerSector == 512)
    #expect(info?.sectorsPerCluster == 8)
    #expect(info?.clusterSizeBytes == 4096)
    #expect(info?.totalSectors == 204_800)
    #expect(info?.mftCluster == 4)
    #expect(info?.mftMirrCluster == 2)
    #expect(info?.fileRecordSizeBytes == 1024)
    #expect(info?.indexBufferSizeBytes == 4096)
    #expect(info?.serialNumber == 0x0123_4567_89AB_CDEF)
}

@Test func ntfsProbeRejectsCorruptedSignatures() {
    let valid = validNTFSBootSector()
    let partitionSizeBytes: UInt64 = 204_800 * 512

    // Bad signature
    var badSig = valid; badSig[511] = 0xAB
    #expect(NTFSBootSectorProbe.recognize(badSig, partitionSizeBytes: partitionSizeBytes) == nil)

    // Bad jump
    var badJump = valid; badJump[0] = 0x00
    #expect(NTFSBootSectorProbe.recognize(badJump, partitionSizeBytes: partitionSizeBytes) == nil)

    // Bad OEM
    var badOEM = valid; badOEM.replaceSubrange(3..<11, with: Array("MSDOS5.0".utf8))
    #expect(NTFSBootSectorProbe.recognize(badOEM, partitionSizeBytes: partitionSizeBytes) == nil)

    // Non-zero reserved sectors
    var badReserved = valid; badReserved[14] = 1
    #expect(NTFSBootSectorProbe.recognize(badReserved, partitionSizeBytes: partitionSizeBytes) == nil)

    // Non-power of two sector size
    var badSectorSize = valid; badSectorSize[11] = 0x00; badSectorSize[12] = 0x03 // 768
    #expect(NTFSBootSectorProbe.recognize(badSectorSize, partitionSizeBytes: partitionSizeBytes) == nil)

    // Non-power of two cluster size
    var badCluster = valid; badCluster[13] = 3
    #expect(NTFSBootSectorProbe.recognize(badCluster, partitionSizeBytes: partitionSizeBytes) == nil)

    // Out-of-bounds MFT cluster
    var badMFT = valid
    for i in 0..<8 { badMFT[48 + i] = 0xFF } // Cluster UInt64.max
    #expect(NTFSBootSectorProbe.recognize(badMFT, partitionSizeBytes: partitionSizeBytes) == nil)

    // Partition smaller than volume size
    #expect(NTFSBootSectorProbe.recognize(valid, partitionSizeBytes: 1024 * 1024) == nil)
}

@Test func ntfsProbeRejectsConflictingLegacyGeometryThroughDiscovery() {
    let partitionSize: UInt64 = 204_800 * 512
    var sector = validNTFSBootSector()
    // Adjacent geometry and drive fields may be nonzero.
    sector[24] = 63
    sector[26] = 255
    sector[29] = 8
    sector[36] = 0x80
    let prefix = sector + Data(repeating: 0, count: 4096 - sector.count)
    let valid = BoundedFilesystemProbe.recognize(prefix: prefix, btrfsSuperblock: nil, partitionSize: partitionSize)
    #expect(valid.filesystem == .ntfs)
    for offset in [14, 15, 16, 17, 18, 19, 20, 22, 23, 32, 33, 34, 35] {
        var broken = prefix
        broken[offset] = 1
        let result = BoundedFilesystemProbe.recognize(prefix: broken, btrfsSuperblock: nil, partitionSize: partitionSize)
        #expect(result.filesystem != .ntfs)
    }
}

@Test func boundedFilesystemProbeRecognizesNTFSFromPrefix() {
    let vbr = validNTFSBootSector()
    let prefix = vbr + Data(repeating: 0, count: 4096 - 512)
    let partitionSizeBytes: UInt64 = 204_800 * 512

    let result = BoundedFilesystemProbe.recognize(prefix: prefix, btrfsSuperblock: nil, partitionSize: partitionSizeBytes)
    #expect(result.filesystem == .ntfs)
    #expect(!result.conflicting)
}

// Fixture uses 4096-byte clusters and a 100 MiB partition.
private let supportedRecordSizes: [UInt8: UInt32] = [
    1: 4096, 2: 8192, 4: 16384, 8: 32768, 16: 65536,
    0xf0: 65536, 0xf1: 32768, 0xf2: 16384, 0xf3: 8192,
    0xf4: 4096, 0xf5: 2048, 0xf6: 1024, 0xf7: 512
]

@Test func ntfsFileRecordEncodingCoversEveryByte() {
    for byte in UInt8.min...UInt8.max {
        var sector = validNTFSBootSector()
        sector[48] = 32 // Keep both first records disjoint for every supported size.
        sector[64] = byte
        let result = NTFSBootSectorProbe.inspect(sector, partitionSizeBytes: 204_800 * 512)
        #expect(result?.fileRecordSizeBytes == supportedRecordSizes[byte])
    }
}

@Test func ntfsProbeChecksIndexBufferGeometry() {
    for byte in UInt8.min...UInt8.max {
        var sector = validNTFSBootSector()
        sector[68] = byte
        let result = NTFSBootSectorProbe.inspect(sector, partitionSizeBytes: 204_800 * 512)
        #expect(result?.indexBufferSizeBytes == supportedRecordSizes[byte])
    }
    var largeCluster = validNTFSBootSector()
    largeCluster[13] = 32 // 16 KiB clusters with smaller 8 KiB index records.
    largeCluster[68] = 0xf3
    #expect(NTFSBootSectorProbe.inspect(largeCluster, partitionSizeBytes: 204_800 * 512)?.indexBufferSizeBytes == 8192)
}

@Test func ntfsProbeRequiresDistinctInBoundsRecordLocations() {
    var sector = validNTFSBootSector()
    let partitionSize: UInt64 = 204_800 * 512
    for cluster in [0, 2] {
        sector[48] = UInt8(cluster)
        #expect(NTFSBootSectorProbe.recognize(sector, partitionSizeBytes: partitionSize) == nil)
    }
    sector[64] = 4
    for (first, mirror) in [(UInt8(4), UInt8(2)), (2, 4)] {
        sector[48] = first
        sector[56] = mirror
        #expect(NTFSBootSectorProbe.recognize(sector, partitionSizeBytes: partitionSize) == nil)
    }
    // The final cluster fits, but a two-cluster record at that offset does not.
    sector[48] = 0xff
    sector[49] = 0x63
    sector[64] = 1
    #expect(NTFSBootSectorProbe.recognize(sector, partitionSizeBytes: partitionSize) == .ntfs)
    sector[64] = 2
    #expect(NTFSBootSectorProbe.recognize(sector, partitionSizeBytes: partitionSize) == nil)
}
