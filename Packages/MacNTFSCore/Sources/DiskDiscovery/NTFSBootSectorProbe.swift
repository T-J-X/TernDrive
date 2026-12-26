import DiskDomain
import Foundation

/// Bounded NTFS Volume Boot Record (VBR) recognition for bytes independently read from a partition descriptor.
/// This pure parser grants no target authority and performs no I/O.
/// Reverse engineering & attribution: Microsoft NTFS Technical Reference, Szabolcs Szakacsits (NTFS-3G).
public enum NTFSBootSectorProbe {
    public struct Geometry: Sendable, Equatable {
        public let bytesPerSector: UInt16
        public let sectorsPerCluster: UInt8
        public let clusterSizeBytes: UInt32
        public let totalSectors: UInt64
        public let volumeSizeBytes: UInt64
        public let mftCluster: UInt64
        public let mftMirrCluster: UInt64
        public let fileRecordSizeBytes: UInt32
        public let serialNumber: UInt64
    }

    /// Recognizes an NTFS boot sector only when the VBR signature, OEM identifier, BPB geometry,
    /// cluster sizes, and MFT pointers are internally consistent and within partition limits.
    public static func recognize(_ bootSector: Data, partitionSizeBytes: UInt64) -> FilesystemKind? {
        inspect(bootSector, partitionSizeBytes: partitionSizeBytes) != nil ? .ntfs : nil
    }

    /// Parses the NTFS geometry parameters from the VBR if valid.
    public static func inspect(_ bootSector: Data, partitionSizeBytes: UInt64) -> Geometry? {
        guard bootSector.count >= 512, partitionSizeBytes >= 1_048_576 else { return nil }
        return bootSector.withUnsafeBytes { raw -> Geometry? in
            // Boot sector signature: 0x55, 0xAA at end of 512-byte sector
            guard raw[510] == 0x55, raw[511] == 0xAA else { return nil }

            // Jump instruction: 0xEB 0x52 0x90 (standard NTFS jump) or 0xE9 xx xx
            guard (raw[0] == 0xEB && raw[1] == 0x52 && raw[2] == 0x90) || raw[0] == 0xE9 else { return nil }

            // OEM ID: "NTFS    " (8 bytes)
            guard raw[3] == 0x4E && raw[4] == 0x54 && raw[5] == 0x46 && raw[6] == 0x53 &&
                  raw[7] == 0x20 && raw[8] == 0x20 && raw[9] == 0x20 && raw[10] == 0x20 else { return nil }

            func u16(_ offset: Int) -> UInt64 { UInt64(raw[offset]) | (UInt64(raw[offset + 1]) << 8) }
            func u32(_ offset: Int) -> UInt64 { u16(offset) | (u16(offset + 2) << 16) }
            func u64(_ offset: Int) -> UInt64 { u32(offset) | (u32(offset + 4) << 32) }

            let bytesPerSector = u16(11)
            let sectorsPerCluster = UInt64(raw[13])
            let reservedSectors = u16(14)
            let mediaDescriptor = raw[21]

            // NTFS requires: sector size is 512, 1024, 2048, or 4096; reserved sectors must be 0;
            // cluster count is power of 2 (1..128); cluster size <= 64 KiB; media descriptor >= 0xF0
            guard [512, 1024, 2048, 4096].contains(bytesPerSector),
                  sectorsPerCluster > 0, sectorsPerCluster <= 128, sectorsPerCluster.nonzeroBitCount == 1,
                  reservedSectors == 0, mediaDescriptor >= 0xF0 else { return nil }

            let clusterSizeBytes = UInt32(bytesPerSector * sectorsPerCluster)
            guard clusterSizeBytes <= 65536 else { return nil }

            // Total sectors (offset 40, 8 bytes)
            let totalSectors = u64(40)
            guard totalSectors > 0 else { return nil }

            let (volumeSize, overflow) = totalSectors.multipliedReportingOverflow(by: bytesPerSector)
            guard !overflow, volumeSize <= partitionSizeBytes else { return nil }

            let totalClusters = totalSectors / sectorsPerCluster
            guard totalClusters > 0 else { return nil }

            // $MFT starting cluster (offset 48, 8 bytes) and $MFTMirr starting cluster (offset 56, 8 bytes)
            let mftCluster = u64(48)
            let mftMirrCluster = u64(56)
            guard mftCluster > 0, mftMirrCluster > 0, mftCluster != mftMirrCluster,
                  mftCluster < totalClusters, mftMirrCluster < totalClusters else { return nil }

            // Clusters per file record segment (offset 64, signed Int8)
            let clustersPerFileRecordRaw = Int8(bitPattern: raw[64])
            let fileRecordSizeBytes: UInt32
            if clustersPerFileRecordRaw < 0 {
                // If negative, record size is 2^(-value) bytes. Standard NTFS is -10 (1024 bytes).
                // Widen before negating. Int8.min has no positive Int8 counterpart.
                let shift = -Int(clustersPerFileRecordRaw)
                guard shift >= 9 && shift <= 12 else { return nil } // 512..4096 bytes
                fileRecordSizeBytes = 1 << shift
            } else if clustersPerFileRecordRaw > 0 {
                let recClusters = UInt64(clustersPerFileRecordRaw)
                guard recClusters <= 128, recClusters.nonzeroBitCount == 1 else { return nil }
                let (recordSize, recOverflow) = recClusters.multipliedReportingOverflow(by: UInt64(clusterSizeBytes))
                guard !recOverflow, recordSize <= 65536 else { return nil }
                fileRecordSizeBytes = UInt32(recordSize)
            } else {
                return nil
            }

            // The first record must fit, even when its size exceeds a cluster.
            let recordClusters = (UInt64(fileRecordSizeBytes) + UInt64(clusterSizeBytes) - 1) / UInt64(clusterSizeBytes)
            guard recordClusters <= totalClusters - mftCluster,
                  recordClusters <= totalClusters - mftMirrCluster,
                  recordClusters <= max(mftCluster, mftMirrCluster) - min(mftCluster, mftMirrCluster) else { return nil }

            let serialNumber = u64(72)

            return Geometry(
                bytesPerSector: UInt16(bytesPerSector),
                sectorsPerCluster: UInt8(sectorsPerCluster),
                clusterSizeBytes: clusterSizeBytes,
                totalSectors: totalSectors,
                volumeSizeBytes: volumeSize,
                mftCluster: mftCluster,
                mftMirrCluster: mftMirrCluster,
                fileRecordSizeBytes: fileRecordSizeBytes,
                serialNumber: serialNumber
            )
        }
    }
}
