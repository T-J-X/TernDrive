import DiskDomain
import Foundation

/// Bounded recognition only. A recognized superblock never proves mount health or write eligibility.
/// Callers read these fixed ranges from an independently pinned partition, not a label or partition type.
enum LinuxSuperblockProbe {
    static func ext(_ data: Data, partitionSize: UInt64) -> FilesystemKind? {
        inspectExt(data, partitionSize: partitionSize)?.kind
    }

    static func inspectExt(_ data: Data, partitionSize: UInt64) -> (kind: FilesystemKind, blockSize: UInt32)? {
        guard data.count == 1024 else { return nil }
        return data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            func u16(_ i: Int) -> UInt64 { UInt64(ptr[i]) | (UInt64(ptr[i + 1]) << 8) }
            func u32(_ i: Int) -> UInt64 { u16(i) | (u16(i + 2) << 16) }
            guard u16(56) == 0xEF53, u32(76) <= 1, u32(24) <= 6 else { return nil }
            let blockSize = UInt64(1024) << u32(24)
            let incompat = u32(96), readOnly = u32(100)
            let blocks = u32(4) | (incompat & 0x80 != 0 ? u32(336) << 32 : 0)
            let length = blocks.multipliedReportingOverflow(by: blockSize)
            let inodeSize = u32(76) == 0 ? 128 : u16(88)
            guard blocks > u32(20), !length.overflow, length.partialValue <= partitionSize,
                  u32(20) == (blockSize == 1024 ? 1 : 0), u32(0) >= 11,
                  u32(40) > 0, u32(40) <= blockSize * 8,
                  u32(32) > 0, u32(32) <= blockSize * 8,
                  inodeSize >= 128, inodeSize <= blockSize, inodeSize.nonzeroBitCount == 1,
                  raw[104..<120].contains(where: { $0 != 0 }) else { return nil }
            if readOnly & 0x400 != 0 {
                guard ptr[373] == 1, UInt64(crc32c(ptr, count: 1020)) == u32(1020) else { return nil }
            }
            // ext4-specific extents, 64-bit, flex_bg or metadata checksums distinguish modern ext4.
            let modern = incompat & (0x40 | 0x80 | 0x200) != 0 || readOnly & 0x400 != 0
            let kind: FilesystemKind = modern ? .ext4 : u32(92) & 0x4 != 0 ? .ext3 : .ext2
            return (kind, UInt32(blockSize))
        }
    }

    static func btrfs(_ data: Data, partitionSize: UInt64) -> FilesystemKind? {
        btrfsSectorSize(data, partitionSize: partitionSize) == nil ? nil : .btrfs
    }

    static func btrfsSectorSize(_ data: Data, partitionSize: UInt64) -> UInt32? {
        guard data.count == 4096 else { return nil }
        return data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            func u16(_ i: Int) -> UInt64 { UInt64(ptr[i]) | (UInt64(ptr[i + 1]) << 8) }
            func u32(_ i: Int) -> UInt64 { u16(i) | (u16(i + 2) << 16) }
            func u64(_ i: Int) -> UInt64 { u32(i) | (u32(i + 4) << 32) }
            let sector = u32(144), node = u32(148), total = u64(112)
            guard raw[64..<72].elementsEqual("_BHRfS_M".utf8), u64(48) == 65536,
                  u64(72) > 0, total > 65536 + 4096, total <= partitionSize,
                  u64(136) == 1, u64(120) <= total,
                  [4096, 8192, 16384, 32768, 65536].contains(sector),
                  node >= sector, node <= 65536, node.nonzeroBitCount == 1,
                  u64(80) > 0, u64(80) % sector == 0, u64(88) > 0, u64(88) % sector == 0,
                  ptr[198] < 8, ptr[199] < 8, ptr[200] < 8,
                  u16(196) == 0, raw[4..<32].allSatisfy({ $0 == 0 }),
                  UInt64(~crc32c(ptr.advanced(by: 32), count: 4064)) == u32(0),
                  raw[32..<48].contains(where: { $0 != 0 }) else { return nil }
            return UInt32(sector)
        }
    }

    private static let crc32cTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c >> 1) ^ ((c & 1) == 0 ? 0 : 0x82F63B78)
            }
            return c
        }
    }()

    private static func crc32c(_ ptr: UnsafePointer<UInt8>, count: Int) -> UInt32 {
        var value = UInt32.max
        let table = crc32cTable
        for i in 0..<count {
            value = table[Int((value ^ UInt32(ptr[i])) & 0xff)] ^ (value >> 8)
        }
        return value
    }
}
