import DiskDomain
import Foundation

/// Windows 7+ FVE recognition only, based on libbde 20260916 bde_volume.h.
/// This does not validate metadata, protector support, unlockability or mount eligibility.
enum BitLockerBootSectorProbe {
    static func recognize(_ prefix: Data, partitionSize: UInt64) -> FilesystemKind? {
        sectorSizeIfRecognized(prefix, partitionSize: partitionSize) == nil ? nil : .bitlocker
    }

    static func sectorSizeIfRecognized(_ prefix: Data, partitionSize: UInt64) -> UInt32? {
        guard (512...4096).contains(prefix.count), partitionSize >= 16 * 1024 * 1024,
              partitionSize <= 1 << 50 else { return nil }
        return prefix.withUnsafeBytes { raw -> UInt32? in
            func u16(_ offset: Int) -> UInt64 { UInt64(raw[offset]) | UInt64(raw[offset + 1]) << 8 }
            func u32(_ offset: Int) -> UInt64 { u16(offset) | u16(offset + 2) << 16 }
            func u64(_ offset: Int) -> UInt64 { u32(offset) | u32(offset + 4) << 32 }
            let sector = u16(11), cluster = UInt64(raw[13])
            let ordinary: [UInt8] = [0x3b, 0xd6, 0x67, 0x49, 0x29, 0x2e, 0xd8, 0x4a,
                                     0x83, 0x99, 0xf6, 0xa3, 0x39, 0xe3, 0xd0, 0x01]
            let usedSpace: [UInt8] = [0x3b, 0x4d, 0xa8, 0x92, 0x80, 0xdd, 0x0e, 0x4d,
                                      0x9e, 0x4e, 0xb1, 0xe3, 0x28, 0x4e, 0xae, 0xd8]
            let identifier = UnsafeRawBufferPointer(rebasing: raw[160..<176])
            let fve = UnsafeRawBufferPointer(rebasing: raw[3..<11])
            guard fve.elementsEqual("-FVE-FS-".utf8),
                  raw[510] == 0x55, raw[511] == 0xaa,
                  identifier.elementsEqual(ordinary) || identifier.elementsEqual(usedSpace),
                  (512...4096).contains(sector), sector.nonzeroBitCount == 1,
                  cluster >= 1, cluster <= 128, cluster.nonzeroBitCount == 1 else { return nil }
            let o0 = u64(176), o1 = u64(184), o2 = u64(192)
            guard o0 != o1 && o0 != o2 && o1 != o2,
                  o0 >= 4096 && o0 % sector == 0 && o0 <= partitionSize - 4096,
                  o1 >= 4096 && o1 % sector == 0 && o1 <= partitionSize - 4096,
                  o2 >= 4096 && o2 % sector == 0 && o2 <= partitionSize - 4096 else { return nil }
            let sectors = u16(19) == 0 ? u32(32) : u16(19)
            if sectors != 0, sectors > partitionSize / sector { return nil }
            return UInt32(sector)
        }
    }
}
