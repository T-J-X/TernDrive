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
    var listedAPFSVolumes: [[String: Any]] = [["DeviceIdentifier": "disk8s1"]]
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
            ["DeviceIdentifier": "disk8", "APFSVolumes": listedAPFSVolumes],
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

@Suite
struct APFSTopologyChecks {
    private actor FixtureSource: CatalogProbe, CatalogEvents {
        let result: ProbeResult
        let events = AsyncStream<DiskEvent>.makeStream()
        init(_ result: ProbeResult) { self.result = result }
        func read() -> ProbeResult { result }
        func start() -> AsyncStream<DiskEvent>? { events.stream }
        func stop() { events.continuation.finish() }
    }

    private func mountedFixture() -> DiscoveryFixture {
        var fixture = DiscoveryFixture()
        fixture.addWindowsPhysicalDisk()
        for (name, path, id) in [("disk7s2", "/Volumes/Sibling", "3:1"), ("disk9s1", "/Volumes/Other", "4:1")] {
            fixture.details[name]?["FilesystemType"] = "exfat"
            fixture.details[name]?["Content"] = "Microsoft Basic Data"
            fixture.details[name]?["MountPoint"] = path
            fixture.mounts.append(.init(bsdName: name, path: path, filesystemID: id, readOnly: false, owner: 501, freeBytes: 500))
        }
        return fixture
    }

    private func container(_ volumes: [[String: Any]], name: String = "disk8", store: String = "disk7s1") -> [String: Any] {
        ["ContainerReference": name, "PhysicalStores": [["DeviceIdentifier": store]], "Volumes": volumes]
    }

    // Copy permits unrelated incomplete backup discovery. A global refusal alone cannot protect this sibling.
    private func checkCopyScope(_ result: ProbeResult, valid: Bool = false, unrelatedDisk: Bool = true) async throws {
        #expect(result.protectionComplete == valid)
        let source = FixtureSource(result)
        let catalog = DiskCatalog(probe: source, events: source)
        let snapshot = await catalog.refresh()
        await catalog.stop()
        #expect(snapshot.observationsCurrent)
        for name in ["disk7", "disk7s2"] {
            let record = try #require(result.records.first { $0.name == name })
            #expect(record.protection.isEmpty == valid)
        }
        for name in ["disk8s1", "disk7s2", "disk9s1"] {
            let disk = try #require(snapshot.disks.first { $0.identity.bsdName == name })
            let mount = try #require(disk.volume?.mount)
            let decision = CopyDestinationPolicy.evaluate(mount: mount, in: snapshot)
            #expect(decision.isEligible == (valid || (unrelatedDisk && name == "disk9s1")))
        }
    }

    @Test func unconfirmedForeignHeaderCannotQualifyAnAPFSStore() async throws {
        var fixture = mountedFixture()
        fixture.media["disk7s1"]?.record(.init(unconfirmed: .ntfs, logicalSectorSize: 512))
        try await checkCopyScope(fixture.parse())
    }

    @Test func ordinaryAPFSVolumeAndDistinctSnapshotPreserveLineage() async throws {
        var fixture = mountedFixture()
        let name = "disk8s1s1"
        for id in ["disk8", "disk8s1"] {
            fixture.details[id]?["APFSPhysicalStores"] = [["APFSPhysicalStore": "disk7s1"]]
        }
        fixture.details["disk7s1"]?["APFSContainerReference"] = "disk8"
        fixture.listedAPFSVolumes[0]["MountedSnapshots"] = [["SnapshotBSD": name]]
        fixture.details[name] = ["DeviceIdentifier": name, "WholeDisk": false, "FilesystemType": "apfs",
                                 "Internal": false, "MountPoint": "/Volumes/FixtureSnapshot",
                                 "APFSPhysicalStores": [["APFSPhysicalStore": "disk7s1"]]]
        fixture.media[name] = .init(registryID: 81, wholeBSDName: "disk8", isWhole: false)
        fixture.mounts.append(.init(bsdName: name, path: "/Volumes/FixtureSnapshot", filesystemID: "5:1",
                                    readOnly: true, owner: 501, freeBytes: nil))
        let result = try fixture.parse()
        #expect(result.records.first { $0.name == name }?.parents == ["disk8s1"])
        #expect(result.records.first { $0.name == "disk8s1" }?.parents == ["disk8"])
        #expect(result.records.first { $0.name == "disk8" }?.parents == ["disk7s1"])
        try await checkCopyScope(result, valid: true)
    }

    @Test(arguments: [false, true], [false, true])
    func duplicateObservationsPreserveProtection(duplicateContainer: Bool, backupFirst: Bool) async throws {
        var fixture = mountedFixture()
        let plain: [String: Any] = ["DeviceIdentifier": "disk8s1", "Roles": [String](), "FileVault": false]
        let backup: [String: Any] = ["DeviceIdentifier": "disk8s1", "Roles": ["Backup"], "FileVault": true]
        let volumes = backupFirst ? [backup, plain] : [plain, backup]
        fixture.apfs = ["Containers": duplicateContainer ? volumes.map { container([$0]) } : [container(volumes)]]
        let result = try fixture.parse()
        let volume = try #require(result.records.first { $0.name == "disk8s1" })
        #expect(volume.encryption == .encrypted)
        #expect(volume.filesystem == .apfsEncrypted)
        for name in ["disk8s1", "disk7", "disk7s2"] {
            #expect(result.records.first { $0.name == name }?.protection.contains(.apfsBackupRole) == true)
        }
        try await checkCopyScope(result)
    }

    enum BadEvidence: CaseIterable, Sendable {
        case missingRoles, scalarRoles, emptyRole, paddedRole, malformedFileVault, numericEncryption
    }

    @Test(arguments: BadEvidence.allCases)
    func incompleteOrMalformedVolumeMetadataProtectsSiblings(_ evidence: BadEvidence) async throws {
        var fixture = mountedFixture()
        var volume: [String: Any] = ["DeviceIdentifier": "disk8s1", "Roles": [String]()]
        switch evidence {
        case .missingRoles: volume["Roles"] = nil
        case .scalarRoles: volume["Roles"] = "Backup"
        case .emptyRole: volume["Roles"] = [""]
        case .paddedRole: volume["Roles"] = [" Backup "]
        case .malformedFileVault: volume["FileVault"] = "false"
        case .numericEncryption: fixture.details["disk8s1"]?["Encryption"] = 0
        }
        fixture.apfs = ["Containers": [container([volume])]]
        try await checkCopyScope(fixture.parse())
    }

    @Test(arguments: ["disk8", "disk8s1"])
    func conflictingPhysicalStoreClaimsProtectBothFamilies(_ id: String) async throws {
        var fixture = mountedFixture()
        fixture.details[id]?["APFSPhysicalStores"] = [["APFSPhysicalStore": "disk9s1"]]
        try await checkCopyScope(fixture.parse(), unrelatedDisk: false)
    }

    @Test func malformedOrDuplicatePhysicalStoreClaimsAreLocalRefusals() async throws {
        let valid = ["APFSPhysicalStore": "disk7s1"]
        let malformed: [Any] = [[], "disk7s1", [valid, valid], [["APFSPhysicalStore": "disk99s1"]], [["Other": "disk7s1"]]]
        for stores in malformed {
            var fixture = mountedFixture()
            fixture.details["disk8s1"]?["APFSPhysicalStores"] = stores
            try await checkCopyScope(fixture.parse())
        }
    }

    @Test func storeReferenceCannotNameAnUnrelatedContainer() async throws {
        var fixture = mountedFixture()
        fixture.details["disk7s1"]?["APFSContainerReference"] = "disk9"
        try await checkCopyScope(fixture.parse(), unrelatedDisk: false)
    }

    @Test(arguments: ["missing", "reported", "observed", "whole"])
    func contradictoryPartitionParentsCannotDisconnectSiblings(_ conflict: String) async throws {
        var fixture = mountedFixture()
        switch conflict {
        case "missing": fixture.details["disk7s1"]?["ParentWholeDisk"] = nil
        case "reported": fixture.details["disk7s1"]?["ParentWholeDisk"] = "disk9"
        case "observed": fixture.media["disk7s1"]?.wholeBSDName = "disk9"
        default: fixture.details["disk7s1"]?["WholeDisk"] = true
        }
        try await checkCopyScope(fixture.parse(), unrelatedDisk: conflict == "missing" || conflict == "whole")
    }

    @Test(arguments: [true, false])
    func unknownContainerCannotHideConflictingVolumeEvidence(_ invalidFirst: Bool) async throws {
        var fixture = mountedFixture()
        let plain = container([["DeviceIdentifier": "disk8s1", "Roles": [String]()]])
        let invalid: [String: Any] = ["ContainerReference": "disk99",
            "Volumes": [["DeviceIdentifier": "disk8s1", "Roles": ["Backup"]]]]
        fixture.apfs = ["Containers": invalidFirst ? [invalid, plain] : [plain, invalid]]
        try await checkCopyScope(fixture.parse())
    }

    @Test func physicalPartitionsCannotShareIORegistryIdentity() async throws {
        var fixture = mountedFixture()
        let duplicate = try #require(fixture.media["disk9s1"]?.registryID)
        fixture.media["disk7s1"]?.registryID = duplicate
        try await checkCopyScope(fixture.parse(), unrelatedDisk: false)
    }

    @Test func twoContainersCannotShareOneStore() async throws {
        var fixture = mountedFixture()
        fixture.details["disk10"] = ["DeviceIdentifier": "disk10", "WholeDisk": true, "Internal": false,
                                     "VirtualOrPhysical": "Virtual", "Content": "Apple_APFS_Container"]
        fixture.media["disk10"] = .init(registryID: 100, wholeBSDName: "disk10", isWhole: true)
        fixture.additionalRoots.append(["DeviceIdentifier": "disk10", "APFSVolumes": [[String: Any]]()])
        let volume: [String: Any] = ["DeviceIdentifier": "disk8s1", "Roles": [String]()]
        fixture.apfs = ["Containers": [container([volume]), container([], name: "disk10")]]
        try await checkCopyScope(fixture.parse())
    }

    @Test func exFATStoreClaimCannotRedirectBackupProtection() async throws {
        var fixture = mountedFixture()
        let backup: [String: Any] = ["DeviceIdentifier": "disk8s1", "Roles": ["Backup"]]
        fixture.apfs = ["Containers": [container([backup], store: "disk9s1")]]
        try await checkCopyScope(fixture.parse(), unrelatedDisk: false)
    }

    @Test func partitionSnapshotCannotAliasPhysicalStore() async throws {
        var fixture = mountedFixture()
        let partition: [String: Any] = ["DeviceIdentifier": "disk9s1", "MountedSnapshots": [["SnapshotBSD": "disk7s1"]]]
        fixture.additionalRoots[0]["Partitions"] = [partition]
        let backup: [String: Any] = ["DeviceIdentifier": "disk8s1", "Roles": ["Backup"]]
        fixture.apfs = ["Containers": [container([backup])]]
        try await checkCopyScope(fixture.parse(), unrelatedDisk: false)
    }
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

/// Fixed in-memory samples and synthetic catalog records, with no descriptor or device operations.
@Suite struct DescriptorSignatureChecks {
    private let size: UInt64 = 1_073_741_824
    private let blank = Data(repeating: 0, count: 4096)

    private func padded(_ sector: Data) -> Data {
        (Data([0]) + sector.prefix(512) + blank.dropFirst(512)).dropFirst()
    }

    private func observe(_ prefix: Data?, logical: UInt32, second: Data?) -> BoundedFilesystemProbe.Evidence {
        BoundedFilesystemProbe.observe(prefix: prefix, btrfsSuperblock: second, partitionSize: size,
                                       logicalSectorSize: logical)
    }

    private func catalog(_ evidence: BoundedFilesystemProbe.Evidence, reported: String? = nil,
                         blockSize: Int? = nil) throws -> ProbeResult {
        var fixture = DiscoveryFixture()
        fixture.addWindowsPhysicalDisk()
        fixture.destinations = [["Kind": "Local", "ID": "OFFLINE-CONFIGURATION"]]
        fixture.details["disk9s1"]?["FilesystemType"] = reported
        fixture.details["disk9s1"]?["DeviceBlockSize"] = blockSize
        fixture.media["disk9s1"]?.sizeBytes = size
        fixture.media["disk9s1"]?.record(evidence)
        return try fixture.parse()
    }

    @Test func onlyMatchingLogicalSectorsIdentifyWindowsHeaders() {
        let headers: [(Data, FilesystemKind, UInt32)] = [
            (padded(validNTFSBootSector()), .ntfs, 512),
            (padded(validNTFSBootSector(bytesPerSector: 4096)), .ntfs, 4096),
            (padded(fat16BootSector()), .fat16, 512),
            (padded(exfatBootSector()), .exfat, 512),
            (exfatBootRegions(sector: 4096).prefix(4096), .exfat, 4096),
            (boundedFVEHeader(), .bitlocker, 512)
        ]
        for (prefix, kind, sector) in headers {
            let matching = observe(prefix, logical: sector, second: blank)
            #expect(matching.filesystem == kind && !matching.conflicting && matching.unconfirmed == nil)
            let mismatch = observe(prefix, logical: sector == 512 ? 4096 : 512, second: blank)
            #expect(mismatch.filesystem == nil && !mismatch.conflicting && mismatch.unconfirmed == kind)
        }
    }

    @Test func contradictingCatalogSectorSizeWithholdsGeometryAndRawIdentification() throws {
        let noRawRead = BoundedFilesystemProbe.Evidence(logicalSectorSize: 512)
        let osOnly = try catalog(noRawRead, reported: "exfat", blockSize: 4096)
        let named = try #require(osOnly.records.first { $0.name == "disk9s1" })
        #expect(osOnly.protectionComplete && named.protection.contains(.unknownProtection))
        #expect(named.geometry == nil && named.filesystem == .exfat)
        for header in [padded(validNTFSBootSector()), boundedFVEHeader()] {
            let evidence = observe(header, logical: 512, second: blank)
            let matched = try catalog(evidence, blockSize: 512)
            let valid = try #require(matched.records.first { $0.name == "disk9s1" })
            #expect(valid.geometry?.logicalSectorSize == 512 && valid.filesystem == evidence.filesystem)
            for blockSize in [0, 4096] {
                let result = try catalog(evidence, blockSize: blockSize)
                let record = try #require(result.records.first { $0.name == "disk9s1" })
                #expect(result.protectionComplete && record.protection.contains(.unknownProtection))
                #expect(record.geometry == nil && record.filesystem == .unknown)
                #expect(!record.hasValidatedBitLockerHeader)
                #expect(result.records.first { $0.name == "disk9" }?.protection.contains(.ambiguousBackupMapping) == true)
                if evidence.filesystem == .bitlocker { #expect(record.encryption == .encrypted) }
            }
        }
    }

    @Test func missingOrMismatchedEvidenceCannotClearOfflineProtection() throws {
        let prefix = padded(validNTFSBootSector())
        let matched = try catalog(observe(prefix, logical: 512, second: blank))
        #expect(matched.records.first { $0.name == "disk9s1" }?.filesystem == .ntfs)
        #expect(matched.records.first { $0.name == "disk9" }?.protection.isEmpty == true)
        for evidence in [observe(prefix, logical: 4096, second: blank),
                         observe(prefix, logical: 512, second: nil),
                         observe(prefix, logical: 512, second: blank.dropLast())] {
            let result = try catalog(evidence)
            #expect(result.protectionComplete)
            #expect(result.records.first { $0.name == "disk9s1" }?.filesystem == .unknown)
            #expect(result.records.first { $0.name == "disk9" }?.protection.contains(.ambiguousBackupMapping) == true)
        }
    }

    @Test func secondarySampleIsRequiredOnlyWhenItFits() {
        var small = fat16BootSector()
        small[13] = 1; small[16] = 1 // One sector per cluster, one table.
        small[17] = 16; small[18] = 0; small[22] = 1 // One root sector and one FAT sector.
        small[19] = 128; small[34] = 0 // A 64 KiB FAT12 volume.
        let prefix = padded(small)
        let short = BoundedFilesystemProbe.observe(prefix: prefix, btrfsSuperblock: nil,
                                                    partitionSize: 65536, logicalSectorSize: 512)
        #expect(short.filesystem == .fat12)
        let missing = BoundedFilesystemProbe.observe(prefix: prefix, btrfsSuperblock: nil,
                                                      partitionSize: 65536 + 4096, logicalSectorSize: 512)
        #expect(missing.filesystem == nil && !missing.conflicting)
    }

    @Test func secondarySignatureRequiresACompletePrefix() {
        // Single-device Btrfs layout with an independently computed CRC32C.
        var btrfs = blank
        btrfs[32] = 1; btrfs[50] = 1 // Nonempty UUID and 64 KiB superblock offset.
        btrfs.replaceSubrange(64..<72, with: "_BHRfS_M".utf8)
        btrfs[72] = 1; btrfs[81] = 16; btrfs[89] = 32 // Generation and aligned roots.
        btrfs[115] = 4; btrfs[136] = 1; btrfs[145] = 16; btrfs[149] = 16
        var crc = UInt32.max
        for byte in btrfs.dropFirst(32) {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0x82f63b78 : 0) }
        }
        withUnsafeBytes(of: (~crc).littleEndian) { btrfs.replaceSubrange(0..<4, with: $0) }
        #expect(observe(blank, logical: 512, second: btrfs).filesystem == .btrfs)
        #expect(observe(nil, logical: 512, second: btrfs).filesystem == nil)
        #expect(observe(blank.dropLast(), logical: 512, second: btrfs).filesystem == nil)
        let mixed = observe(padded(validNTFSBootSector()), logical: 4096, second: btrfs)
        #expect(mixed.filesystem == nil && mixed.conflicting)
    }

    @Test func anUnconfirmedEncryptionSignatureStillProtectsTheVolume() throws {
        let fve = observe(boundedFVEHeader(), logical: 4096, second: blank)
        let result = try catalog(fve)
        let record = try #require(result.records.first { $0.name == "disk9s1" })
        #expect(record.encryption == .encrypted && !record.hasValidatedBitLockerHeader)
        #expect(record.protection.contains(.ambiguousBackupMapping))
        let ntfs = observe(padded(validNTFSBootSector()), logical: 4096, second: blank)
        let conflict = try catalog(ntfs, reported: "bitlocker")
        #expect(!conflict.protectionComplete)
        #expect(conflict.records.first { $0.name == "disk9s1" }?.protection.contains(.unknownProtection) == true)
    }

    @Test func extBlocksCannotBeSmallerThanALogicalSector() throws {
        var ext = Data(repeating: 0, count: 1024)
        ext[0] = 16; ext[5] = 1; ext[20] = 1; ext[33] = 1; ext[40] = 16
        ext[56] = 0x53; ext[57] = 0xef; ext[104] = 1
        var bytes = blank
        bytes.replaceSubrange(1024..<2048, with: ext)
        for logical: UInt32 in [512, 1024] {
            #expect(observe(bytes, logical: logical, second: blank).filesystem == .ext2)
        }
        let mismatch = observe(bytes, logical: 4096, second: blank)
        #expect(mismatch.filesystem == nil && mismatch.unconfirmed == .ext2)
        let result = try catalog(mismatch)
        #expect(result.records.first { $0.name == "disk9s1" }?.hasValidatedLinuxSuperblock == false)
        #expect(result.records.first { $0.name == "disk9" }?.protection.contains(.ambiguousBackupMapping) == true)
    }

    @Test func aSectorMismatchCannotHideAnOverlappingSuperblock() throws {
        // An ext2 superblock at byte 1024 with 256 blocks of 4096 bytes.
        var ext = Data(repeating: 0, count: 1024)
        ext[0] = 16; ext[5] = 1; ext[24] = 2; ext[33] = 1; ext[40] = 16
        ext[56] = 0x53; ext[57] = 0xef; ext[104] = 1
        func combined(_ first: Data) -> Data {
            var bytes = Data(first)
            bytes.replaceSubrange(1024..<2048, with: ext)
            return bytes
        }
        #expect(observe(combined(blank), logical: 4096, second: blank).filesystem == .ext2)
        for first in [padded(validNTFSBootSector()), boundedFVEHeader()] {
            for logical: UInt32 in [512, 4096] {
                let mixed = observe(combined(first), logical: logical, second: blank)
                #expect(mixed.filesystem == nil && mixed.conflicting)
                let result = try catalog(mixed)
                #expect(!result.protectionComplete)
                let record = try #require(result.records.first { $0.name == "disk9s1" })
                #expect(record.filesystem == .unknown && !record.hasValidatedLinuxSuperblock)
                if first == boundedFVEHeader() { #expect(record.encryption == .encrypted) }
            }
        }
    }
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
    fixture.mounts[1].path = "/Volumes/Cafe\u{301}"
    fixture.details["disk8s1"]?["MountPoint"] = "/Volumes/Caf\u{e9}"
    #expect(try !fixture.parse().protectionComplete)
    let record = try #require(fixture.parse().records.first { $0.name == "disk8s1" })
    #expect(record.protection.contains(.unknownProtection))
    fixture.details["disk8s1"]?["MountPoint"] = "/Volumes/Replaced"
    #expect(try !fixture.parse().protectionComplete)
    fixture.media["disk7"]?.registryID = nil
    #expect(try !fixture.parse().protectionComplete)
}

@Test func invalidOrDuplicateBSDLocatorsAreRejected() {
    #expect(DiscoveryParser.isBSDName("disk7s1s2"))
    for ending in ["\n", "\r", "\r\n", "\u{85}", "\u{2028}", "\u{2029}", "\0", "/"] {
        #expect(!DiscoveryParser.isBSDName("disk7s1" + ending))
    }
    #expect(!DiscoveryParser.isBSDName("disk7;eraseDisk"))
    #expect(!DiscoveryParser.isBSDName("/dev/disk7"))
    #expect(!DiscoveryParser.isBSDName("disk7/../disk0"))
    #expect(throws: (any Error).self) { try DiscoveryParser.diskNames(encode(["AllDisks": ["disk7", "disk7"]])) }
}

@Test func localMountNamesRequireBoundedLosslessBytes() throws {
    #expect(try ObservedMount.deviceName("/dev/disk4s1\0ignored".utf8) == "disk4s1")
    #expect(try ObservedMount.deviceName("server:/share\0".utf8) == nil)
    #expect(try ObservedMount.deviceName("/dev/\u{301}disk4s1\0".utf8) == nil)
    #expect(throws: ProbeError.unavailable) { try ObservedMount.deviceName("/dev/disk7\n\0".utf8) }
    #expect(throws: ProbeError.unavailable) { try ObservedMount.deviceName("/dev/disk4s1".utf8) }
    for raw in [Array("relative\0".utf8), Array("/Volumes/Media".utf8),
                Array("/Volumes/".utf8) + [0xff, 0], [0]] {
        #expect(throws: ProbeError.unavailable) { try ObservedMount.absolutePath(raw) }
    }
    let original = "/Volumes/\u{fffd} Cafe\u{301}"
    let bytes = (original + "\0").utf8
    #expect(try ObservedMount.absolutePath(bytes).utf8.elementsEqual(original.utf8))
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
