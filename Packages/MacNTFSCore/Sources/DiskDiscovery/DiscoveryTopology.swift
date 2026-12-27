import CoreFoundation
import DiskDomain
import Foundation

/// Join diskutil's list and APFS inventories by identity. Keep a separate graph of
/// claims for refusing ambiguous families. An untrusted edge must never replace a
/// partition, but every plausible backing store must still inherit a refusal.
struct DiscoveryTopology {
    typealias Item = [String: Any]

    struct Volume {
        var owners = Set<String>()
        var roles = Set<String>()
        var encrypted: Bool?
    }

    private let names: Set<String>
    private(set) var listed: [String: Item] = [:]
    private(set) var listedParents: [String: String] = [:]
    private var partitions = Set<String>()
    private var roots = Set<String>()
    private var apfsChildren = Set<String>()
    private var snapshots: [String: String] = [:]
    private var stores: [String: Set<String>] = [:]
    private var storeOwners: [String: String] = [:]
    private var partitionIDs: [UInt64: String] = [:]
    private(set) var volumes: [String: Volume] = [:]
    private var claims: [String: Set<String>] = [:]
    private var invalid = Set<String>()
    private(set) var complete = true

    init(names: Set<String>, roots: [Item], containers: [Item]?) {
        self.names = names
        for root in roots { recordRoot(root) }
        if containers == nil { complete = false }
        for container in containers ?? [] { recordContainer(container) }
        for child in apfsChildren where volumes[child] == nil { refuse(child) }
        for (name, parent) in snapshots {
            if listed[name] != nil || stores[name] != nil || storeOwners[name] != nil ||
                volumes[name] != nil || volumes[parent] == nil {
                refuse(name, parent)
            }
        }
    }

    private func known(_ value: Any?) -> String? {
        guard let id = value as? String, names.contains(id) else { return nil }
        return id
    }

    private mutating func refuse(_ ids: String?...) {
        complete = false
        invalid.formUnion(ids.compactMap { $0 })
    }

    private mutating func link(_ child: String, to parent: String) {
        claims[child, default: []].insert(parent)
        claims[parent, default: []].insert(child)
    }

    private mutating func recordRoot(_ root: Item) {
        guard let id = known(root["DeviceIdentifier"]) else { refuse(); return }
        if listed[id] != nil { refuse(id, listedParents[id]) }
        roots.insert(id)
        listed[id] = root
        for key in ["Partitions", "APFSVolumes"] where root[key] != nil {
            guard let children = root[key] as? [Item] else { refuse(id); continue }
            for child in children {
                guard let name = known(child["DeviceIdentifier"]) else { refuse(id); continue }
                if listed[name] != nil { refuse(name, id, listedParents[name]) }
                listed[name] = child
                listedParents[name] = id
                if key == "Partitions" {
                    partitions.insert(name)
                } else {
                    apfsChildren.insert(name)
                    link(name, to: id)
                }
                guard child["MountedSnapshots"] != nil else { continue }
                guard let entries = child["MountedSnapshots"] as? [Item] else { refuse(name); continue }
                for entry in entries {
                    guard let snapshot = known(entry["SnapshotBSD"]) else { refuse(name); continue }
                    link(snapshot, to: name)
                    guard key == "APFSVolumes", snapshots[snapshot] == nil else {
                        refuse(name, snapshot)
                        continue
                    }
                    snapshots[snapshot] = name
                }
            }
        }
    }

    private mutating func recordContainer(_ item: Item) {
        guard let id = known(item["ContainerReference"]) else {
            refuse()
            for key in ["PhysicalStores", "Volumes"] {
                for child in item[key] as? [Item] ?? [] { refuse(known(child["DeviceIdentifier"])) }
            }
            return
        }
        if stores[id] != nil || listedParents[id] != nil || volumes[id] != nil || storeOwners[id] != nil {
            refuse(id, listedParents[id])
        }
        var parents = stores[id] ?? []
        let entries = item["PhysicalStores"] as? [Item] ?? []
        if entries.count != 1 { refuse(id) }
        for store in entries {
            guard let name = known(store["DeviceIdentifier"]) else { refuse(id); continue }
            link(name, to: id)
            if name == id || storeOwners[name] != nil || stores[name] != nil || volumes[name] != nil ||
                apfsChildren.contains(name) { refuse(id, name) }
            storeOwners[name] = id
            parents.insert(name)
        }
        stores[id] = parents
        guard let items = item["Volumes"] as? [Item] else { refuse(id); return }
        for item in items {
            guard let name = known(item["DeviceIdentifier"]) else { refuse(id); continue }
            link(name, to: id)
            if volumes[name] != nil || stores[name] != nil || storeOwners[name] != nil ||
                roots.contains(name) || partitions.contains(name) ||
                (listedParents[name] != nil && listedParents[name] != id) {
                refuse(name, id, listedParents[name])
            }
            var volume = volumes[name] ?? Volume()
            volume.owners.insert(id)
            volume.encrypted = encryption(item, name: name, previous: volume.encrypted)
            if let roles = item["Roles"] as? [String] {
                for role in roles {
                    let trimmed = role.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed != role || !["system", "preboot", "update", "xart", "hardware", "recovery",
                                           "backup", "data", "user", "vm"].contains(trimmed.lowercased()) {
                        refuse(name)
                    }
                    volume.roles.insert(trimmed.lowercased())
                }
            } else { refuse(name) }
            volumes[name] = volume
        }
    }

    // NSNumber can bridge integers 0 and 1 to Bool. Only a plist boolean is
    // authoritative here, and no later observation may erase a positive flag.
    mutating func encryption(_ info: Item, name: String, previous: Bool?) -> Bool? {
        var result = previous
        for key in ["Encryption", "FileVault"] where info[key] != nil {
            guard let number = info[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                refuse(name)
                continue
            }
            result = result == true || number.boolValue
        }
        return result
    }

    private mutating func checkPartition(_ name: String, info: Item, media: MediaObservation?) {
        let listedParent = listedParents[name]
        let reported = known(info["ParentWholeDisk"])
        let observed = known(media?.wholeBSDName)
        guard let listedParent, listedParent == reported, reported == observed,
              info["PartitionMapPartition"] as? Bool == true, info["WholeDisk"] as? Bool != true,
              media?.isWhole != true else {
            // The usual ancestor walk cannot reach a lost or replaced parent.
            refuse(name, listedParent, reported, observed)
            return
        }
        if let id = media?.registryID, id != 0, let other = partitionIDs.updateValue(name, forKey: id) {
            refuse(name, other)
        }
    }

    /// Some diskutil info records include an independent physical-store list.
    /// Absence is allowed. Supplied stores must agree one-for-one with APFS list.
    private mutating func checkStores(_ info: Item, name: String, container: String?) {
        if info["APFSContainerReference"] != nil {
            let reported = known(info["APFSContainerReference"])
            if reported == nil || reported != container { refuse(name, container, reported) }
        }
        guard let value = info["APFSPhysicalStores"] else { return }
        guard let entries = value as? [Any], !entries.isEmpty else { refuse(name); return }
        var observed = Set<String>()
        for entry in entries {
            guard let store = known((entry as? Item)?["APFSPhysicalStore"]) else { refuse(name); continue }
            link(name, to: store)
            if !observed.insert(store).inserted { refuse(name) }
        }
        if container.flatMap({ stores[$0] }) != observed { refuse(name, container) }
    }

    mutating func relation(for name: String, info: Item, media: MediaObservation?) -> (DiskKind, [String])? {
        let whole = info["WholeDisk"] as? Bool
        let partition = info["PartitionMapPartition"] as? Bool == true || partitions.contains(name)
        if partition { checkPartition(name, info: info, media: media) }
        let content = [info, listed[name] ?? [:]].compactMap { $0["Content"] as? String }
        let isAPFS = content.contains {
            $0.hasPrefix("Apple_APFS") || $0.uppercased() == "7C3457EF-0000-11AA-AA11-00306543ECAC"
        }
        let hasOtherFilesystem = (info["FilesystemType"] as? String).map { $0.lowercased() != "apfs" } == true
            || media?.observedSignature != nil
        if storeOwners[name] != nil {
            checkStores(info, name: name, container: storeOwners[name])
            if hasOtherFilesystem || (!content.isEmpty && !isAPFS) { refuse(name) }
        } else if partition && (isAPFS || (info["FilesystemType"] as? String)?.lowercased() == "apfs") {
            // Never leave an orphaned APFS partition available through a sibling.
            refuse(name)
        }

        if let parents = stores[name] {
            checkStores(info, name: name, container: name)
            guard !partition, whole != false, media?.isWhole != false,
                  info["VirtualOrPhysical"] as? String != "Physical", storeOwners[name] == nil else {
                refuse(name)
                return nil
            }
            return (.apfsContainer, parents.filter { $0 != name && stores[$0] == nil }.sorted())
        }
        let snapshot = snapshots[name]
        guard volumes[name] != nil || snapshot != nil || apfsChildren.contains(name) else { return nil }
        guard !partition, whole != true, media?.isWhole != true, !roots.contains(name),
              storeOwners[name] == nil else { refuse(name); return nil }
        if hasOtherFilesystem { refuse(name) }
        let parent = volumes[name] != nil || apfsChildren.contains(name) ? name : (snapshot ?? name)
        let owners = volumes[parent]?.owners ?? []
        let container = listedParents[parent] ?? (owners.count == 1 ? owners.first : nil)
        checkStores(info, name: name, container: container)
        guard let container, stores[container] != nil, owners == [container],
              !partitions.contains(parent), parent != container else {
            refuse(name, parent, container)
            return (.unknown, [])
        }
        for observed in [info["ParentWholeDisk"] as? String, media?.wholeBSDName].compactMap({ $0 })
            where observed != container {
            refuse(name, known(observed))
        }
        return (.apfsVolume, [parent == name ? container : parent])
    }

    /// Flood only the APFS claims in question. Ordinary siblings then inherit
    /// the refusal through normal physical protection propagation.
    func markAmbiguousRecords(_ records: inout [DiscoveredDisk]) {
        var affected = invalid
        var pending = Array(invalid)
        while let name = pending.popLast() {
            for relative in claims[name] ?? [] where affected.insert(relative).inserted {
                pending.append(relative)
            }
        }
        for index in records.indices where affected.contains(records[index].name) {
            records[index].topologyComplete = false
            records[index].protection.insert(.unsupportedTopology)
        }
    }
}
