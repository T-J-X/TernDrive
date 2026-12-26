import DiskDomain
import Foundation
import Testing
@testable import DiskDiscovery

private struct DiscoveryFixture {
    var details: [String: [String: Any]]
    var apfs: [String: Any]
    var destinations: [[String: Any]] = []
    var mounts: [ObservedMount]
    var media: [String: MediaObservation]
    var imageBackings: [ObservedImageBacking]? = []
    var additionalRoots: [[String: Any]] = []
    var backupPreferences: [String: Any]?

    init() {
        details = [
            "disk0": ["DeviceIdentifier": "disk0", "WholeDisk": true, "Internal": true,
                      "BusProtocol": "Apple Fabric", "WritableMedia": true, "Content": "GUID_partition_scheme",
                      "DeviceBlockSize": 4096, "Size": 100_000_000],
            "disk0s1": ["DeviceIdentifier": "disk0s1", "WholeDisk": false, "PartitionMapPartition": true,
                        "ParentWholeDisk": "disk0", "Internal": true, "MountPoint": "/",
                        "FilesystemType": "hfs", "Content": "Apple_HFS", "DeviceBlockSize": 4096,
                        "Size": 90_000_000, "PartitionMapPartitionOffset": 4096],
            "disk7": ["DeviceIdentifier": "disk7", "WholeDisk": true, "Internal": false,
                      "BusProtocol": "USB", "WritableMedia": true, "Content": "GUID_partition_scheme",
                      "DeviceBlockSize": 512, "Size": 100_000_000],
            "disk7s1": ["DeviceIdentifier": "disk7s1", "WholeDisk": false, "PartitionMapPartition": true,
                        "ParentWholeDisk": "disk7", "Internal": false, "Content": "Apple_APFS",
                        "DeviceBlockSize": 512, "Size": 80_000_000, "PartitionMapPartitionOffset": 1024],
            "disk7s2": ["DeviceIdentifier": "disk7s2", "WholeDisk": false, "PartitionMapPartition": true,
                        "ParentWholeDisk": "disk7", "Internal": false, "Content": "Linux Filesystem",
                        "DeviceBlockSize": 512, "Size": 10_000_000, "PartitionMapPartitionOffset": 80_002_048],
            "disk8": ["DeviceIdentifier": "disk8", "WholeDisk": true, "Internal": false,
                      "VirtualOrPhysical": "Virtual", "Content": "Apple_APFS_Container"],
            "disk8s1": ["DeviceIdentifier": "disk8s1", "WholeDisk": false, "Internal": false,
                        "FilesystemType": "apfs", "VolumeUUID": "CLONED-UUID", "MountPoint": "/Volumes/Fixture",
                        "Content": "Apple_APFS", "Encryption": false],
        ]
        apfs = ["Containers": [["ContainerReference": "disk8",
            "PhysicalStores": [["DeviceIdentifier": "disk7s1"]],
            "Volumes": [["DeviceIdentifier": "disk8s1", "Roles": [String]()]]]]]
        mounts = [
            .init(bsdName: "disk0s1", path: "/", filesystemID: "1:1", readOnly: true, owner: 0, freeBytes: nil),
            .init(bsdName: "disk8s1", path: "/Volumes/Fixture", filesystemID: "2:1", readOnly: false, owner: 501, freeBytes: 500),
        ]
        media = [:]
        for (offset, name) in details.keys.sorted().enumerated() {
            let whole = details[name]?["WholeDisk"] as? Bool ?? false
            media[name] = .init(registryID: UInt64(offset + 1),
                wholeBSDName: whole ? name : details[name]?["ParentWholeDisk"] as? String,
                isWhole: whole, physicalBlockSize: nil)
        }
    }

    func parse() throws -> ProbeResult {
        func child(_ name: String) -> [String: Any] { ["DeviceIdentifier": name] }
        let roots: [[String: Any]] = [
            ["DeviceIdentifier": "disk0", "Partitions": [child("disk0s1")]],
            ["DeviceIdentifier": "disk7", "Partitions": [child("disk7s1"), child("disk7s2")]],
            ["DeviceIdentifier": "disk8", "APFSVolumes": [child("disk8s1")]],
        ]
        let list: [String: Any] = ["AllDisks": details.keys.sorted(), "AllDisksAndPartitions": roots + additionalRoots]
        return try DiscoveryParser.parse(list: encode(list), apfs: encode(apfs),
            details: details.mapValues(encode), backupDestinations: encode(["Destinations": destinations]),
            backupStatus: encode(["Running": false]), media: media, mounts: mounts, imageBackings: imageBackings,
            backupPreferences: backupPreferences.map(encode))
    }

    mutating func addWindowsPhysicalDisk() {
        details["disk9"] = ["DeviceIdentifier": "disk9", "WholeDisk": true, "Internal": false,
                            "BusProtocol": "USB", "WritableMedia": true, "Content": "GUID_partition_scheme"]
        details["disk9s1"] = ["DeviceIdentifier": "disk9s1", "WholeDisk": false,
                              "PartitionMapPartition": true, "ParentWholeDisk": "disk9", "Internal": false,
                              "FilesystemType": "exfat", "VolumeName": "Ordinary files"]
        media["disk9"] = .init(registryID: 90, wholeBSDName: "disk9", isWhole: true)
        media["disk9s1"] = .init(registryID: 91, wholeBSDName: "disk9", isWhole: false)
        additionalRoots.append(["DeviceIdentifier": "disk9", "Partitions": [["DeviceIdentifier": "disk9s1"]]])
    }
}

private func encode(_ value: [String: Any]) -> Data {
    // Every fixture contains only plist primitives constructed in this file.
    try! PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
}

@Test func backupRoleProtectsPhysicalAncestorAndSibling() throws {
    var fixture = DiscoveryFixture()
    fixture.apfs = ["Containers": [["ContainerReference": "disk8",
        "PhysicalStores": [["DeviceIdentifier": "disk7s1"]],
        "Volumes": [["DeviceIdentifier": "disk8s1", "Roles": ["Backup"]]]]]]
    let result = try fixture.parse()
    #expect(result.protectionComplete)
    for name in ["disk7", "disk7s1", "disk7s2", "disk8", "disk8s1"] {
        #expect(result.records.first { $0.name == name }?.protection.contains(.apfsBackupRole) == true)
    }
    #expect(result.records.first { $0.name == "disk0" }?.protection.contains(.apfsBackupRole) == false)
}

@Test func configuredLocalDestinationUsesCurrentMountMapping() throws {
    var fixture = DiscoveryFixture()
    fixture.destinations = [["Kind": "Local", "ID": "CONFIGURATION-ID", "MountPoint": "/Volumes/Fixture"]]
    let result = try fixture.parse()
    #expect(result.protectionComplete)
    #expect(result.records.first { $0.name == "disk7s2" }?.protection.contains(.timeMachineDestination) == true)
}

@Test func unmappedBackupConfigurationDoesNotGuessUUID() throws {
    var fixture = DiscoveryFixture()
    fixture.destinations = [["Kind": "Local", "ID": "CLONED-UUID", "Name": "Some backup"]]
    let result = try fixture.parse()
    #expect(result.protectionComplete)
    #expect(result.records.first { $0.name == "disk7" }?.protection.contains(.ambiguousBackupMapping) == true)
    #expect(result.records.first { $0.name == "disk8s1" }?.protection.contains(.timeMachineDestination) == false)
    #expect(result.diagnostics.contains { $0.contains("Time Machine") })
}

@Test func offlineBackupUncertaintyIsScopedToPotentialBackupFilesystems() throws {
    var fixture = DiscoveryFixture()
    fixture.addWindowsPhysicalDisk()
    fixture.destinations = [["Kind": "Local", "ID": "OFFLINE-CONFIGURATION"]]
    let result = try fixture.parse()
    #expect(result.protectionComplete)
    #expect(result.records.first { $0.name == "disk9" }?.protection.isEmpty == true)
    #expect(result.records.first { $0.name == "disk7" }?.protection.contains(.ambiguousBackupMapping) == true)
    fixture.details["disk9s1"]?["FilesystemType"] = nil
    fixture.details["disk9s1"]?["Content"] = "0xEF"
    #expect(try fixture.parse().records.first { $0.name == "disk9" }?.protection.contains(.ambiguousBackupMapping) == true)
    fixture.media["disk9s1"]?.probedFilesystem = .fat16
    #expect(try fixture.parse().records.first { $0.name == "disk9" }?.protection.isEmpty == true)
}

@Test func currentBackupImageProtectsItsWindowsFormattedPhysicalBacking() throws {
    var fixture = DiscoveryFixture()
    fixture.addWindowsPhysicalDisk()
    fixture.details["disk7"]?["BusProtocol"] = "Disk Image"
    fixture.details["disk7"]?["VirtualOrPhysical"] = "Virtual"
    fixture.imageBackings = [.init(entityBSDNames: ["disk7", "disk7s1", "disk7s2", "disk8", "disk8s1"], backingBSDName: "disk9s1")]
    fixture.destinations = [["Kind": "Local", "MountPoint": "/Volumes/Fixture"]]
    let result = try fixture.parse()
    #expect(result.protectionComplete)
    #expect(result.records.first { $0.name == "disk7" }?.parents == ["disk9s1"])
    #expect(result.records.first { $0.name == "disk9" }?.protection.contains(.timeMachineDestination) == true)
    fixture.imageBackings = nil
    #expect(try !fixture.parse().protectionComplete)
}

@Test func qualifiedBackupPreferencesCorrelateConfigurationIDToActualVolumeUUID() throws {
    var fixture = DiscoveryFixture()
    let configurationID = UUID().uuidString
    let configuredVolumeUUID = UUID().uuidString
    fixture.details["disk7s2"]?["FilesystemType"] = "exfat"
    fixture.details["disk8s1"]?["VolumeUUID"] = UUID().uuidString
    fixture.destinations = [["Kind": "Local", "ID": configurationID]]
    fixture.backupPreferences = ["PreferencesVersion": 6, "Destinations": [[
        "DestinationVersion": 23, "DestinationID": configurationID, "DestinationUUIDs": [configuredVolumeUUID]
    ]]]
    #expect(try fixture.parse().records.first { $0.name == "disk7" }?.protection.isEmpty == true)
    fixture.details["disk8s1"]?["VolumeUUID"] = configuredVolumeUUID
    #expect(try fixture.parse().records.first { $0.name == "disk7" }?.protection.contains(.timeMachineDestination) == true)
    fixture.details["disk8s1"]?["VolumeUUID"] = UUID().uuidString
    fixture.backupPreferences?["PreferencesVersion"] = 7
    #expect(try fixture.parse().records.first { $0.name == "disk7" }?.protection.contains(.ambiguousBackupMapping) == true)
    fixture.backupPreferences?["PreferencesVersion"] = 6
    fixture.destinations = [["Kind": "Local", "ID": UUID().uuidString]]
    #expect(try fixture.parse().records.first { $0.name == "disk7" }?.protection.contains(.ambiguousBackupMapping) == true)
}

@Test func ordinaryUnmappedImageDoesNotGloballyProtectUnrelatedPhysicalDisk() throws {
    var fixture = DiscoveryFixture()
    fixture.addWindowsPhysicalDisk()
    fixture.details["disk7"]?["BusProtocol"] = "Disk Image"
    fixture.details["disk7"]?["VirtualOrPhysical"] = "Virtual"
    fixture.imageBackings = nil
    let result = try fixture.parse()
    #expect(result.protectionComplete)
    #expect(result.records.first { $0.name == "disk7" }?.topologyComplete == false)
    #expect(result.records.first { $0.name == "disk9" }?.protection.isEmpty == true)
    fixture.apfs = ["Containers": [["ContainerReference": "disk8",
        "PhysicalStores": [["DeviceIdentifier": "disk7s1"]],
        "Volumes": [["DeviceIdentifier": "disk8s1", "Roles": ["Backup"]]]]]]
    #expect(try !fixture.parse().protectionComplete)
}

@Test func missingAPFSBackingStoreFailsClosed() throws {
    var fixture = DiscoveryFixture()
    fixture.apfs = ["Containers": [["ContainerReference": "disk8",
        "PhysicalStores": [["DeviceIdentifier": "disk99s1"]],
        "Volumes": [["DeviceIdentifier": "disk8s1", "Roles": ["Backup"]]]]]]
    let result = try fixture.parse()
    #expect(!result.protectionComplete)
    #expect(result.records.first { $0.name == "disk8s1" }?.topologyComplete == false)
}

@Test func unreadableFilesystemDoesNotEraseKnownPartitionTopology() throws {
    let result = try DiscoveryFixture().parse()
    let unknownContents = try #require(result.records.first { $0.name == "disk7s2" })
    #expect(unknownContents.kind == .partition)
    #expect(unknownContents.topologyComplete)
    #expect(unknownContents.filesystem == nil)
    #expect(unknownContents.geometry?.logicalSectorSize == 512)
    #expect(unknownContents.geometry?.physicalSectorSize == nil)
}

@Test(arguments: [FilesystemKind.ext2, .ext3, .ext4, .btrfs])
func linuxFilesystemRecognitionPreservesBackupUncertainty(_ kind: FilesystemKind) throws {
    var fixture = DiscoveryFixture()
    fixture.details["disk7s2"]?["FilesystemType"] = kind.rawValue
    fixture.destinations = [["Kind": "Local", "ID": "OFFLINE-CONFIGURATION"]]
    let result = try fixture.parse()
    let partition = try #require(result.records.first { $0.name == "disk7s2" })
    #expect(partition.filesystem == kind)
    #expect(partition.protection.contains(.ambiguousBackupMapping))
    #expect(!kind.isV1FormatCandidate)
}

@Test(arguments: [FilesystemKind.ext2, .ext3, .ext4, .btrfs])
func boundLinuxSuperblockExcludesOnlyUnrelatedOfflineBackup(_ kind: FilesystemKind) throws {
    var fixture = DiscoveryFixture()
    fixture.addWindowsPhysicalDisk()
    fixture.details["disk9s1"]?["FilesystemType"] = nil
    fixture.details["disk9s1"]?["Content"] = "Linux Filesystem"
    fixture.destinations = [["Kind": "Local", "ID": "OFFLINE-CONFIGURATION"]]
    #expect(try fixture.parse().records.first { $0.name == "disk9" }?.protection.contains(.ambiguousBackupMapping) == true)
    fixture.media["disk9s1"]?.probedFilesystem = kind
    #expect(try fixture.parse().records.first { $0.name == "disk9" }?.protection.isEmpty == true)
    // Positive Linux recognition never clears a backup inside an attached disk image.
    fixture.details["disk7"]?["BusProtocol"] = "Disk Image"
    fixture.details["disk7"]?["VirtualOrPhysical"] = "Virtual"
    fixture.imageBackings = [.init(entityBSDNames: ["disk7", "disk7s1", "disk7s2", "disk8", "disk8s1"], backingBSDName: "disk9s1")]
    fixture.destinations = [["Kind": "Local", "MountPoint": "/Volumes/Fixture"]]
    #expect(try fixture.parse().records.first { $0.name == "disk9" }?.protection.contains(.timeMachineDestination) == true)
}

@Test func partitionExtentComesFromIOMediaNotRoundedFilesystemSize() throws {
    var fixture = DiscoveryFixture()
    fixture.details["disk7s2"]?["Size"] = 9_900_000
    fixture.media["disk7s2"]?.baseBytes = 80_002_048
    fixture.media["disk7s2"]?.sizeBytes = 10_000_000
    let partition = try #require(fixture.parse().records.first { $0.name == "disk7s2" })
    #expect(partition.extent?.lengthBytes == 10_000_000)
    #expect(partition.geometry?.sizeBytes == 10_000_000)
}

@Test func hardwareProductIsSeparateFromVolumeLabelAndPartitionContent() throws {
    var fixture = DiscoveryFixture()
    fixture.media["disk7"]?.deviceVendor = "Lexar"
    fixture.media["disk7"]?.deviceModel = "USB Flash Drive"
    fixture.details["disk7s2"]?["VolumeName"] = "Ventoy"
    fixture.details["disk7s2"]?["FilesystemType"] = "exfat"
    fixture.details["disk7s2"]?["Content"] = "Windows_NTFS"
    let result = try fixture.parse()
    #expect(result.records.first { $0.name == "disk7" }?.displayName == "Lexar USB Flash Drive")
    #expect(result.records.first { $0.name == "disk7s2" }?.label == "Ventoy")
    #expect(result.records.first { $0.name == "disk7s2" }?.filesystem == .exfat)
}

@Test func fileVaultKeyProtectsEncryptedAPFSWithoutEncryptionKey() throws {
    var fixture = DiscoveryFixture()
    fixture.details["disk8s1"]?["Encryption"] = nil
    fixture.details["disk8s1"]?["FileVault"] = true
    let disk = try #require(fixture.parse().records.first { $0.name == "disk8s1" })
    #expect(disk.filesystem == .apfsEncrypted)
    #expect(disk.encryption == .encrypted)
}

@Test func missingDetailAndMountMismatchCannotPassProtection() throws {
    var fixture = DiscoveryFixture()
    fixture.details["disk8s1"]?["MountPoint"] = "/Volumes/Replaced"
    #expect(try !fixture.parse().protectionComplete)
    fixture.media["disk7"]?.registryID = nil
    #expect(try !fixture.parse().protectionComplete)
}

@Test func invalidOrDuplicateBSDLocatorsAreRejected() {
    #expect(!DiscoveryParser.isBSDName("disk7;eraseDisk"))
    #expect(!DiscoveryParser.isBSDName("/dev/disk7"))
    #expect(!DiscoveryParser.isBSDName("disk7/../disk0"))
    #expect(throws: (any Error).self) { try DiscoveryParser.diskNames(encode(["AllDisks": ["disk7", "disk7"]])) }
}

@Test func fixtureReadOnlyAccessIsAnObservationNotProviderQualification() throws {
    var fixture = DiscoveryFixture()
    fixture.details["disk8s1"]?["FilesystemType"] = "ntfs"
    fixture.mounts[1].readOnly = true
    let disk = try #require(fixture.parse().records.first { $0.name == "disk8s1" })
    #expect(disk.filesystem == .ntfs)
    #expect(disk.mount?.readOnly == true)
}

#if os(macOS)
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACNTFS_RUN_READ_ONLY_DISCOVERY"] == "1"))
func liveReadOnlyDiscovery() async throws {
    let catalog = DiskCatalog()
    _ = await catalog.snapshots()
    var snapshot = await catalog.refresh()
    for _ in 0..<5 where snapshot.disks.isEmpty {
        try await Task.sleep(for: .milliseconds(500))
        snapshot = await catalog.refresh()
    }
    let diagnostics = await catalog.diagnostics()
    await catalog.stop()
    #expect(!snapshot.disks.isEmpty)
    #expect(snapshot.disks.contains { $0.protectionReasons.contains(.startup) })
    #expect(snapshot.disks.filter { $0.isInternal == true }.allSatisfy { $0.protectionReasons.contains(.internalMedia) })
    print("Read-only discovery: \(snapshot.disks.count) nodes; protectionComplete=\(snapshot.protectionComplete); \(diagnostics.joined(separator: "; "))")
}
#endif
