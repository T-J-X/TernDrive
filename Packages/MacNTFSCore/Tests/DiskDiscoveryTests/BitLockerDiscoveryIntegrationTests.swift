import DiskDomain
import Foundation
import Testing
@testable import DiskDiscovery

private func boundedFVEHeader() -> Data {
    var bytes = [UInt8](repeating: 0, count: 4096)
    bytes.replaceSubrange(3..<11, with: Array("-FVE-FS-".utf8))
    bytes[11] = 0; bytes[12] = 2; bytes[13] = 8; bytes[510] = 0x55; bytes[511] = 0xaa
    bytes.replaceSubrange(160..<176, with: [0x3b, 0xd6, 0x67, 0x49, 0x29, 0x2e, 0xd8, 0x4a,
                                          0x83, 0x99, 0xf6, 0xa3, 0x39, 0xe3, 0xd0, 0x01])
    for (offset, value) in [(176, UInt64(4096)), (184, UInt64(8192)), (192, UInt64(12288))] {
        for byte in 0..<8 { bytes[offset + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte)) }
    }
    return Data(bytes)
}

private struct BitLockerParserFixture {
    var reportedFilesystem: String?
    var rawFilesystem: FilesystemKind?
    var rawSignaturesConflict = false
    var explicitBackup = false
    var protectedSibling = false
    var backupImage = false

    func parse() throws -> ProbeResult {
        var details: [String: [String: Any]] = [
            "disk0": ["DeviceIdentifier": "disk0", "WholeDisk": true, "Internal": true, "BusProtocol": "Apple Fabric"],
            "disk0s1": ["DeviceIdentifier": "disk0s1", "WholeDisk": false, "Internal": true,
                        "ParentWholeDisk": "disk0", "PartitionMapPartition": true, "FilesystemType": "hfs",
                        "Journaled": true, "MountPoint": "/"],
            "disk9": ["DeviceIdentifier": "disk9", "WholeDisk": true, "Internal": false, "BusProtocol": "USB"],
            "disk9s1": ["DeviceIdentifier": "disk9s1", "WholeDisk": false, "Internal": false,
                        "ParentWholeDisk": "disk9", "PartitionMapPartition": true,
                        "Content": "Windows_NTFS", "Encryption": false]
        ]
        details["disk9s1"]?["FilesystemType"] = reportedFilesystem
        var externalPartitions = [["DeviceIdentifier": "disk9s1"]]
        var media: [String: MediaObservation] = [
            "disk0": .init(registryID: 1, wholeBSDName: "disk0", isWhole: true),
            "disk0s1": .init(registryID: 2, wholeBSDName: "disk0", isWhole: false),
            "disk9": .init(registryID: 9, wholeBSDName: "disk9", isWhole: true),
            "disk9s1": .init(registryID: 10, wholeBSDName: "disk9", isWhole: false, probedFilesystem: rawFilesystem,
                               hasConflictingFilesystemSignatures: rawSignaturesConflict)
        ]
        var mounts = [ObservedMount(bsdName: "disk0s1", path: "/", filesystemID: "1:1", readOnly: true, owner: 0)]
        var additionalRoots: [[String: Any]] = []
        var imageBackings: [ObservedImageBacking] = []
        var destinations: [[String: Any]] = [["Kind": "Local", "ID": "OFFLINE-DESTINATION"]]
        if explicitBackup {
            details["disk9s1"]?["MountPoint"] = "/Volumes/Protected"
            mounts.append(.init(bsdName: "disk9s1", path: "/Volumes/Protected", filesystemID: "9:1", readOnly: true, owner: 501))
            destinations = [["Kind": "Local", "MountPoint": "/Volumes/Protected"]]
        }
        if protectedSibling {
            details["disk9s2"] = ["DeviceIdentifier": "disk9s2", "WholeDisk": false, "Internal": false,
                                   "ParentWholeDisk": "disk9", "PartitionMapPartition": true, "Content": "Apple_Boot"]
            media["disk9s2"] = .init(registryID: 11, wholeBSDName: "disk9", isWhole: false)
            externalPartitions.append(["DeviceIdentifier": "disk9s2"])
        }
        if backupImage {
            details["disk10"] = ["DeviceIdentifier": "disk10", "WholeDisk": true, "Internal": false,
                                  "BusProtocol": "Disk Image", "FilesystemType": "hfs", "Journaled": true,
                                  "MountPoint": "/Volumes/BackupImage"]
            media["disk10"] = .init(registryID: 12, wholeBSDName: "disk10", isWhole: true)
            mounts.append(.init(bsdName: "disk10", path: "/Volumes/BackupImage", filesystemID: "10:1", readOnly: false, owner: 501))
            additionalRoots.append(["DeviceIdentifier": "disk10"])
            imageBackings = [.init(entityBSDNames: ["disk10"], backingBSDName: "disk9s1")]
            destinations = [["Kind": "Local", "MountPoint": "/Volumes/BackupImage"]]
        }
        let roots: [[String: Any]] = [
            ["DeviceIdentifier": "disk0", "Partitions": [["DeviceIdentifier": "disk0s1"]]],
            ["DeviceIdentifier": "disk9", "Partitions": externalPartitions]
        ] + additionalRoots
        func encode(_ value: [String: Any]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
        }
        return try DiscoveryParser.parse(list: encode(["AllDisks": details.keys.sorted(), "AllDisksAndPartitions": roots]),
            apfs: encode(["Containers": []]), details: details.mapValues(encode),
            backupDestinations: encode(["Destinations": destinations]), backupStatus: encode(["Running": false]),
            media: media, mounts: mounts, imageBackings: imageBackings)
    }
}

@Test func bitlockerBoundedProbeCombinesExistingHeadersWithoutChoosingConflicts() throws {
    let size: UInt64 = 268_435_456
    let header = boundedFVEHeader()
    #expect(BoundedFilesystemProbe.recognize(prefix: header, btrfsSuperblock: nil, partitionSize: size).filesystem == .bitlocker)
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/LinuxSuperblocks")
    let ext = try Data(contentsOf: fixtures.appending(path: "ext4.bin"))
    var conflicting = header
    conflicting.replaceSubrange(1024..<2048, with: ext)
    #expect(LinuxSuperblockProbe.ext(ext, partitionSize: size) == .ext4)
    let dualPrefix = BoundedFilesystemProbe.recognize(prefix: conflicting, btrfsSuperblock: nil, partitionSize: size)
    #expect(dualPrefix.filesystem == nil && dualPrefix.conflicting)
    let btrfs = try Data(contentsOf: fixtures.appending(path: "btrfs.bin"))
    let dualSuperblock = BoundedFilesystemProbe.recognize(prefix: header, btrfsSuperblock: btrfs, partitionSize: size)
    #expect(dualSuperblock.filesystem == nil && dualSuperblock.conflicting)
    #expect(BoundedFilesystemProbe.recognize(prefix: Data(repeating: 0, count: 4096), btrfsSuperblock: btrfs, partitionSize: size).filesystem == .btrfs)
    #expect(BoundedFilesystemProbe.recognize(prefix: header.dropLast(), btrfsSuperblock: nil, partitionSize: size).filesystem == nil)
}

@Test func bitlockerOSNameAloneDoesNotClearOfflineBackupUncertainty() throws {
    let result = try BitLockerParserFixture(reportedFilesystem: "BitLocker").parse()
    let record = try #require(result.records.first { $0.name == "disk9s1" })
    #expect(record.filesystem == .bitlocker && record.encryption == .encrypted)
    #expect(!record.hasValidatedBitLockerHeader)
    #expect(record.protection.contains(.ambiguousBackupMapping))
    let typeOnly = try BitLockerParserFixture().parse()
    #expect(typeOnly.records.first { $0.name == "disk9s1" }?.filesystem == nil)
}

@Test func bitlockerBoundedRawHeaderOnlyExcludesUnrelatedOfflineDestination() throws {
    let result = try BitLockerParserFixture(rawFilesystem: .bitlocker).parse()
    let record = try #require(result.records.first { $0.name == "disk9s1" })
    #expect(result.protectionComplete)
    #expect(record.filesystem == .bitlocker && record.encryption == .encrypted)
    #expect(record.hasValidatedBitLockerHeader)
    #expect(record.protection.isEmpty)
    #expect(result.records.first { $0.name == "disk9" }?.protection.isEmpty == true)
    #expect(!FilesystemKind.bitlocker.isV1FormatCandidate)
}

@Test func bitlockerHeaderCannotRemoveExplicitBackupSiblingOrImageProtection() throws {
    for fixture in [BitLockerParserFixture(rawFilesystem: .bitlocker, explicitBackup: true),
                    BitLockerParserFixture(rawFilesystem: .bitlocker, protectedSibling: true),
                    BitLockerParserFixture(rawFilesystem: .bitlocker, backupImage: true)] {
        let result = try fixture.parse()
        let record = try #require(result.records.first { $0.name == "disk9s1" })
        #expect(record.hasValidatedBitLockerHeader)
        #expect(record.protection.contains(.timeMachineDestination) || record.protection.contains(.system))
        #expect(result.records.first { $0.name == "disk9" }?.protection.isEmpty == false)
    }
}

@Test func bitlockerDisagreesWithOtherObservedFilesystemWithoutEnablingFallback() throws {
    for fixture in [BitLockerParserFixture(reportedFilesystem: "ntfs", rawFilesystem: .bitlocker),
                    BitLockerParserFixture(reportedFilesystem: "bitlocker", rawFilesystem: .ext4),
                    BitLockerParserFixture(reportedFilesystem: "bitlocker", rawSignaturesConflict: true)] {
        let result = try fixture.parse()
        let record = try #require(result.records.first { $0.name == "disk9s1" })
        #expect(!result.protectionComplete)
        #expect(record.filesystem == .unknown && record.encryption == .encrypted)
        #expect(!record.hasValidatedBitLockerHeader && !record.hasValidatedLinuxSuperblock)
        #expect(record.protection.contains(.unknownProtection))
        #expect(record.protection.contains(.ambiguousBackupMapping))
    }
}
