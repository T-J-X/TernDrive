import CoreFoundation
import DiskDomain
import Foundation

/// Sendable normalization boundary: Foundation plist dictionaries never leave the dedicated probe executor.
struct DiscoveredDisk: Sendable {
    var name: String
    var registryID: UInt64?
    var displayName: String
    var kind: DiskKind
    var parents: [String]
    var geometry: DiskGeometry?
    var isInternal: Bool?
    var isRemovable: Bool?
    var isWritable: Bool?
    var transport: String?
    var scheme: PartitionScheme?
    var extent: PartitionExtent?
    var partitionUUID: String?
    var filesystem: FilesystemKind?
    var label: String?
    var volumeUUID: String?
    var encryption: VolumeEncryption
    var mount: ObservedMount?
    var protection: Set<ProtectionReason>
    var topologyComplete: Bool
    var hasValidatedLinuxSuperblock = false
    var hasValidatedBitLockerHeader = false
}

enum DiscoveryParser {
    static func isBSDName(_ value: String) -> Bool {
        value.count <= 64 && value.range(of: #"^disk[0-9]+(?:s[0-9]+)*$"#, options: .regularExpression) != nil
    }

    static func plist(_ data: Data) throws -> [String: Any] {
        guard data.count <= 8 * 1_024 * 1_024,
              let result = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else { throw ProbeError.malformedPropertyList }
        return result
    }

    static func diskNames(_ data: Data) throws -> [String] {
        let object = try plist(data)
        guard let names = object["AllDisks"] as? [String], names.count <= 256,
              names.allSatisfy(isBSDName), Set(names).count == names.count else {
            throw ProbeError.malformedPropertyList
        }
        return names
    }

    static func parse(list: Data, apfs: Data?, details: [String: Data], backupDestinations: Data?,
                      backupStatus: Data?, media: [String: MediaObservation], mounts: [ObservedMount],
                      imageBackings: [ObservedImageBacking]? = [], backupPreferences: Data? = nil) throws -> ProbeResult {
        let names = try diskNames(list)
        let nameSet = Set(names)
        let listing = try plist(list)
        var complete = true
        var diagnostics: [String] = []
        var listed: [String: [String: Any]] = [:]
        var listedParents: [String: String] = [:]
        var snapshotParents: [String: String] = [:]
        guard let roots = listing["AllDisksAndPartitions"] as? [[String: Any]] else {
            throw ProbeError.malformedPropertyList
        }
        for root in roots {
            guard let rootName = root["DeviceIdentifier"] as? String, nameSet.contains(rootName) else {
                complete = false; continue
            }
            listed[rootName] = root
            for key in ["Partitions", "APFSVolumes"] {
                for child in root[key] as? [[String: Any]] ?? [] {
                    guard let name = child["DeviceIdentifier"] as? String, nameSet.contains(name) else {
                        complete = false; continue
                    }
                    listed[name] = child
                    listedParents[name] = rootName
                    for snapshot in child["MountedSnapshots"] as? [[String: Any]] ?? [] {
                        if let snapshotName = snapshot["SnapshotBSD"] as? String, nameSet.contains(snapshotName) {
                            snapshotParents[snapshotName] = name
                        } else { complete = false }
                    }
                }
            }
        }

        var containers: [String: [String]] = [:]
        var volumes: [String: (container: String, roles: [String], encryption: Bool?)] = [:]
        if let apfs, let object = try? plist(apfs), let values = object["Containers"] as? [[String: Any]] {
            for container in values {
                guard let name = container["ContainerReference"] as? String, nameSet.contains(name),
                      let stores = container["PhysicalStores"] as? [[String: Any]], !stores.isEmpty else {
                    complete = false; continue
                }
                let parents = stores.compactMap { $0["DeviceIdentifier"] as? String }
                guard parents.count == stores.count, parents.allSatisfy(nameSet.contains), containers[name] == nil else {
                    complete = false; continue
                }
                containers[name] = parents
                guard let children = container["Volumes"] as? [[String: Any]] else { complete = false; continue }
                for volume in children {
                    guard let name = volume["DeviceIdentifier"] as? String, nameSet.contains(name),
                          let roles = volume["Roles"] as? [String], volumes[name] == nil else {
                        complete = false; continue
                    }
                    volumes[name] = (container["ContainerReference"] as? String ?? "", roles,
                                     encryption([volume["Encryption"] as? Bool, volume["FileVault"] as? Bool]))
                }
            }
        } else {
            complete = false
            diagnostics.append("APFS physical-store or role discovery is unavailable.")
        }

        var records: [DiscoveredDisk] = []
        for name in names {
            let info = details[name].flatMap { try? plist($0) } ?? [:]
            let item = listed[name] ?? [:]
            let observation = media[name]
            var topology = info["DeviceIdentifier"] as? String == name && observation?.registryID != nil
            let content = info["Content"] as? String ?? item["Content"] as? String ?? ""
            let transport = info["BusProtocol"] as? String
            let whole = info["WholeDisk"] as? Bool
            var parents: [String] = []
            let kind: DiskKind
            if let stores = containers[name] { kind = .apfsContainer; parents = stores }
            else if let volume = volumes[name] { kind = .apfsVolume; parents = [volume.container] }
            else if let parent = snapshotParents[name] { kind = .apfsVolume; parents = [parent] }
            else if whole == true {
                if info["VirtualOrPhysical"] as? String == "Virtual" || transport == "Disk Image" { kind = .virtual }
                else if info["VirtualOrPhysical"] as? String == "Physical"
                    || ["USB", "Thunderbolt", "FireWire", "SATA", "PCI-Express", "Apple Fabric", "Secure Digital"].contains(transport ?? "") {
                    kind = .physical
                    topology = topology && observation?.isWhole == true && observation?.wholeBSDName == name
                } else { kind = .unknown; topology = false }
            } else if info["PartitionMapPartition"] as? Bool == true,
                      let parent = info["ParentWholeDisk"] as? String, parent != name {
                kind = .partition; parents = [parent]
                topology = topology && listedParents[name] == parent && observation?.wholeBSDName == parent
            } else { kind = .unknown; topology = false }
            topology = topology && parents.allSatisfy(nameSet.contains)
            var protection = Set<ProtectionReason>()
            if info["Internal"] as? Bool == true { protection.insert(.internalMedia) }
            if info["OSInternalMedia"] as? Bool == true { protection.insert(.system) }
            if content == "Apple_APFS_Recovery" { protection.insert(.recovery) }
            if content == "Apple_APFS_ISC" || content == "Apple_Boot" { protection.insert(.system) }
            if info["RAIDMaster"] as? Bool == true || info["RAIDSlice"] as? Bool == true || parents.count > 1 {
                protection.insert(.unsupportedTopology)
                topology = false
            }
            for role in volumes[name]?.roles ?? [] {
                switch role.lowercased() {
                case "system", "preboot", "update", "xart", "hardware": protection.insert(.system)
                case "recovery": protection.insert(.recovery)
                case "backup": protection.insert(.apfsBackupRole)
                default: break
                }
            }
            let matchingMounts = mounts.filter { $0.bsdName == name }
            let mount = matchingMounts.count == 1 ? matchingMounts.first : nil
            if matchingMounts.count > 1 { complete = false; protection.insert(.unknownProtection) }
            if mount?.path == "/" { protection.insert(.startup) }
            if mount?.path == "/System/Volumes/Data" { protection.insert(.system) }
            if let mountPoint = info["MountPoint"] as? String, !mountPoint.isEmpty, mount?.path != mountPoint {
                complete = false
                protection.insert(.unknownProtection)
            }
            let size = observation?.sizeBytes ?? unsigned(info["Size"] ?? item["Size"])
            let blockSize = unsigned(info["DeviceBlockSize"]).flatMap(UInt32.init(exactly:))
            let geometry = size.flatMap { size in blockSize.map {
                DiskGeometry(sizeBytes: size, logicalSectorSize: $0, physicalSectorSize: observation?.physicalBlockSize)
            } }
            let extent = observation?.baseBytes.flatMap { offset in
                observation?.sizeBytes.map { PartitionExtent(startBytes: offset, lengthBytes: $0, typeIdentifier: content) }
            }
            let scheme: PartitionScheme? = switch content {
            case "GUID_partition_scheme": .gpt
            case "FDisk_partition_scheme": .mbr
            default: nil
            }
            let encrypted = encryption([info["Encryption"] as? Bool, info["FileVault"] as? Bool, volumes[name]?.encryption])
            let reportedFilesystem = filesystem(info, encrypted: encrypted)
            let rawFilesystem = observation?.probedFilesystem
            var filesystem = reportedFilesystem ?? rawFilesystem
            let bitlockerObserved = reportedFilesystem == .bitlocker || rawFilesystem == .bitlocker
            let conflictingBitlocker = (rawFilesystem == .bitlocker && reportedFilesystem != nil &&
                ![.bitlocker, .unknown, .other].contains(reportedFilesystem!)) ||
                (reportedFilesystem == .bitlocker && rawFilesystem != nil && rawFilesystem != .bitlocker)
            if conflictingBitlocker || observation?.hasConflictingFilesystemSignatures == true {
                filesystem = .unknown
                protection.insert(.unknownProtection)
                complete = false
            } else if rawFilesystem == .bitlocker { filesystem = .bitlocker }
            let label = nonempty(info["VolumeName"] as? String ?? item["VolumeName"] as? String)
            let displayName: String
            if kind == .physical {
                displayName = hardwareName(observation) ?? nonempty(info["IORegistryEntryName"] as? String)
                    ?? nonempty(info["MediaName"] as? String) ?? name
            } else {
                displayName = label ?? nonempty(info["MediaName"] as? String) ?? nonempty(info["IORegistryEntryName"] as? String) ?? name
            }
            if !topology {
                protection.insert(.unsupportedTopology)
                complete = false
            }
            records.append(.init(name: name, registryID: observation?.registryID, displayName: displayName,
                kind: kind, parents: parents, geometry: geometry, isInternal: info["Internal"] as? Bool,
                isRemovable: info["RemovableMedia"] as? Bool, isWritable: info["WritableMedia"] as? Bool,
                transport: transport, scheme: scheme, extent: extent, partitionUUID: info["DiskUUID"] as? String,
                filesystem: filesystem, label: label, volumeUUID: info["VolumeUUID"] as? String,
                encryption: bitlockerObserved ? .encrypted : encrypted.map { $0 ? .encrypted : .none } ?? .unknown,
                mount: mount, protection: protection, topologyComplete: topology,
                hasValidatedLinuxSuperblock: observation?.probedFilesystem == filesystem
                    && [.ext2, .ext3, .ext4, .btrfs].contains(filesystem ?? .unknown),
                hasValidatedBitLockerHeader: rawFilesystem == .bitlocker && filesystem == .bitlocker))
        }
        // Attached images have real host-volume dependencies. A backup inside an attached image
        // protects the physical filesystem containing its backing file, including nested images.
        for index in records.indices where records[index].kind == .virtual {
            let matches = imageBackings?.filter { $0.entityBSDNames.contains(records[index].name) } ?? []
            if matches.count == 1, let backing = matches.first?.backingBSDName,
               backing != records[index].name, nameSet.contains(backing) {
                records[index].parents = [backing]
            } else {
                records[index].protection.insert(.unknownProtection)
                records[index].topologyComplete = false
            }
        }
        if !records.contains(where: { $0.protection.contains(.startup) }) {
            complete = false
            diagnostics.append("The current root filesystem could not be bound to the disk graph.")
        }
        let incompleteCount = records.count(where: { !$0.topologyComplete })
        if incompleteCount > 0 { diagnostics.append("\(incompleteCount) disk nodes have incomplete or unsupported topology.") }

        let backup = resolveBackups(destinations: backupDestinations, status: backupStatus,
                                   preferences: backupPreferences, records: &records)
        complete = complete && backup
        if !backup { diagnostics.append("Configured or active Time Machine destinations cannot all be mapped to current media.") }
        if let preferenceMap = backupPreferences.flatMap(qualifiedBackupUUIDs),
           let data = backupDestinations, let destinations = (try? plist(data))?["Destinations"] as? [[String: Any]],
           destinations.contains(where: { destination in
               destination["Kind"] as? String == "Local"
                   && (destination["ID"] as? String).flatMap(UUID.init(uuidString:)).flatMap { preferenceMap[$0] } != nil
           }) {
            diagnostics.append("Host-qualified protected Time Machine preferences correlated configuration IDs to actual destination volume UUIDs.")
        }
        if records.contains(where: { $0.protection.contains(.ambiguousBackupMapping) }) {
            diagnostics.append("An offline local Time Machine destination leaves potential backup filesystems protected; positively identified Windows filesystems, validated Linux superblocks and bounded FVE headers are unrelated unless an attached image connects them.")
        }
        propagateProtection(&records)
        let protectedImageReasons: Set<ProtectionReason> = [.startup, .system, .recovery, .apfsBackupRole,
                                                          .timeMachineDestination, .activeBackup]
        if records.contains(where: { $0.kind == .virtual && !$0.topologyComplete && !$0.protection.isDisjoint(with: protectedImageReasons) }) {
            complete = false
            diagnostics.append("A protected attached disk image has no qualified physical backing mapping.")
        }
        return .init(records: records, protectionComplete: complete, diagnostics: diagnostics)
    }

    private static func resolveBackups(destinations: Data?, status: Data?, preferences: Data?, records: inout [DiscoveredDisk]) -> Bool {
        guard let destinations, let object = try? plist(destinations),
              let values = object["Destinations"] as? [[String: Any]],
              let status, let activity = try? plist(status), let running = activity["Running"] as? Bool else {
            return false
        }
        var complete = true
        let configuredUUIDs = preferences.flatMap(qualifiedBackupUUIDs)
        for destination in values {
            guard let kind = destination["Kind"] as? String else { complete = false; continue }
            if kind == "Network" { continue }
            guard kind == "Local" else { complete = false; continue }
            guard let path = destination["MountPoint"] as? String, !path.isEmpty else {
                let ids = (destination["ID"] as? String).flatMap(UUID.init(uuidString:)).flatMap { configuredUUIDs?[$0] }
                if let ids {
                    for index in records.indices {
                        if let volumeUUID = records[index].volumeUUID.flatMap(UUID.init(uuidString:)), ids.contains(volumeUUID) {
                            records[index].protection.insert(.timeMachineDestination)
                        }
                    }
                }
                // Native Time Machine destinations cannot be a Windows filesystem or a Linux
                // superblock or FVE header independently recognized on its pinned partition. An OS type string
                // for an unqualified Linux/BitLocker driver alone is insufficient. Attached-image ancestry
                // and all explicit destination/protection observations still take precedence.
                let nonLeaves = Set(records.flatMap(\.parents))
                for index in records.indices where !nonLeaves.contains(records[index].name) {
                    let windows: Set<FilesystemKind> = [.fat12, .fat16, .fat32, .exfat, .ntfs]
                    let recognizedNonDestination: Bool
                    if let ids, let uuid = records[index].volumeUUID.flatMap(UUID.init(uuidString:)) {
                        recognizedNonDestination = !ids.contains(uuid)
                    } else { recognizedNonDestination = false }
                    let knownNonNative = windows.contains(records[index].filesystem ?? .unknown)
                        || records[index].hasValidatedLinuxSuperblock || records[index].hasValidatedBitLockerHeader
                    if !recognizedNonDestination && (!records[index].topologyComplete || !knownNonNative) {
                        records[index].protection.insert(.ambiguousBackupMapping)
                    }
                }
                continue
            }
            let matches = records.indices.filter { records[$0].mount?.path == path }
            guard matches.count == 1, let index = matches.first, records[index].topologyComplete else {
                complete = false; continue
            }
            // Destination IDs are configuration identifiers, not volume UUIDs. Only a current mounted mapping is used.
            records[index].protection.insert(.timeMachineDestination)
            if running { records[index].protection.insert(.activeBackup) }
        }
        // Active-backup status fields beyond Running are not qualified yet. Do not guess its target.
        if running { complete = false }
        return complete
    }

    private static func qualifiedBackupUUIDs(_ data: Data) -> [UUID: Set<UUID>]? {
        guard let object = try? plist(data), unsigned(object["PreferencesVersion"]) == 6,
              let destinations = object["Destinations"] as? [[String: Any]], destinations.count <= 64 else { return nil }
        var result: [UUID: Set<UUID>] = [:]
        for destination in destinations {
            guard unsigned(destination["DestinationVersion"]) == 23,
                  let id = (destination["DestinationID"] as? String).flatMap(UUID.init(uuidString:)), result[id] == nil,
                  let values = destination["DestinationUUIDs"] as? [String], !values.isEmpty, values.count <= 64 else { return nil }
            let uuids = values.compactMap(UUID.init(uuidString:))
            guard uuids.count == values.count, Set(uuids).count == uuids.count else { return nil }
            result[id] = Set(uuids)
        }
        return result
    }

    private static func propagateProtection(_ records: inout [DiscoveredDisk]) {
        let indices = Dictionary(uniqueKeysWithValues: records.indices.map { (records[$0].name, $0) })
        func ancestors(_ name: String, visited: Set<String> = []) -> Set<String> {
            guard !visited.contains(name), let index = indices[name] else { return [] }
            if records[index].kind == .physical || (records[index].kind == .virtual && records[index].parents.isEmpty) { return [name] }
            return records[index].parents.reduce(into: Set<String>()) { result, parent in
                result.formUnion(ancestors(parent, visited: visited.union([name])))
            }
        }
        let ancestry = records.map { ancestors($0.name) }
        var rootProtection: [String: Set<ProtectionReason>] = [:]
        for index in records.indices {
            for root in ancestry[index] { rootProtection[root, default: []].formUnion(records[index].protection) }
        }
        for index in records.indices {
            for root in ancestry[index] { records[index].protection.formUnion(rootProtection[root] ?? []) }
        }
    }

    private static func unsigned(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue >= 0 else { return nil }
        return UInt64(number.stringValue)
    }

    private static func nonempty(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }

    private static func encryption(_ observations: [Bool?]) -> Bool? {
        if observations.contains(true) { return true }
        if observations.contains(false) { return false }
        return nil
    }

    private static func hardwareName(_ media: MediaObservation?) -> String? {
        let vendor = nonempty(media?.deviceVendor?.trimmingCharacters(in: .whitespacesAndNewlines))
        let model = nonempty(media?.deviceModel?.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let model else { return nil }
        if let vendor, !model.localizedCaseInsensitiveContains(vendor) { return vendor + " " + model }
        return model
    }

    private static func filesystem(_ info: [String: Any], encrypted: Bool?) -> FilesystemKind? {
        guard let type = info["FilesystemType"] as? String else { return nil }
        switch type.lowercased() {
        case "ntfs": return .ntfs
        case "bitlocker": return .bitlocker
        case "ext2": return .ext2
        case "ext3": return .ext3
        case "ext4": return .ext4
        case "btrfs": return .btrfs
        case "exfat": return .exfat
        case "apfs":
            if encrypted == true { return .apfsEncrypted }
            if (info["FilesystemName"] as? String)?.lowercased().contains("case-sensitive") == true { return .apfsCaseSensitive }
            return .apfs
        case "hfs":
            guard info["Journaled"] as? Bool == true
                || (info["FilesystemName"] as? String)?.lowercased().contains("journaled") == true else { return .other }
            if (info["FilesystemName"] as? String)?.lowercased().contains("case-sensitive") == true { return .hfsPlusCaseSensitive }
            return .hfsPlusJournaled
        case "msdos":
            let name = info["FilesystemName"] as? String ?? ""
            if name.contains("FAT32") { return .fat32 }
            if name.contains("FAT16") { return .fat16 }
            if name.contains("FAT12") { return .fat12 }
            return .unknown
        default: return .other
        }
    }
}
