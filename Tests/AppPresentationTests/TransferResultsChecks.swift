import DiskDomain
import Foundation
import TransferKit

@main
struct TransferResultsChecks {
    static func require(_ condition: Bool, _ name: String) {
        precondition(condition, name)
    }

    static func text(_ value: LocalizedStringResource) -> String {
        String(localized: value)
    }

    static func main() throws {
        let verified = TransferResultsFixture.verified.summary(conflicts: .ask)
        require(verified.copiedFiles == 1 && verified.copiedBytesInShownItems == 512 && verified.verifiedBytesInShownItems == 512, "verified confirmed suffix")
        let copied = TransferResultsFixture.copiedOnly.summary(conflicts: .ask)
        require(copied.copiedBytesInShownItems == 512 && copied.verifiedBytesInShownItems == 0, "copied only")
        require(text(copied.items[0].message).contains("not verified"), "copied-only reason")
        let truncated = TransferResultsFixture.truncated.summary(conflicts: .ask)
        require(truncated.copiedFiles == 300 && truncated.items.count == 1 && truncated.itemCount == 300 && truncated.verifiedBytesInShownItems == 512, "truncated suffix is not whole job")
        let names = TransferResultsFixture.names.summary(conflicts: .ask)
        require(text(names.items[0].message).contains("ends in a space") && text(names.items[1].message).contains("ends in a period"), "trailing root names")
        require(names.sourceRoots.contains("CON.txt") && text(names.items[2].message).contains("Windows reserves"), "reserved root")
        for item in names.items {
            do {
                try TransferDestinationPolicy(windowsCompatibleNames: true).validate(name: item.relativePath.components(separatedBy: "/").last!, relativePath: item.relativePath, byteCount: nil)
                preconditionFailure("invalid fixture name unexpectedly admitted")
            } catch TransferFailure.invalidName { }
            require(text(item.message).contains("reselect"), "explicit source-name repair")
        }
        try TransferDestinationPolicy.fat32.validate(name: "large.bin", relativePath: "large.bin", byteCount: 4_294_967_295)
        do {
            try TransferDestinationPolicy.fat32.validate(name: "large.bin", relativePath: "large.bin", byteCount: 4_294_967_296)
            preconditionFailure("FAT32 oversize admitted")
        } catch TransferFailure.fileTooLarge(let limit) { require(limit == 4_294_967_295, "exact FAT32 limit") }
        let failures = TransferResultsFixture.failures.summary(conflicts: .ask)
        let expected = ["4,294,967,295", "ran out of space", "source changed", "not replaced", "verification did not match",
                        "Publication is uncertain", "changed or disconnected", "read-only", "not qualified", "not root",
                        "path could not be safely opened", "overlap", "type is not supported", "system code 5",
                        "traversal depth", "Another copy", "receipt could not be written"]
        for (index, reason) in expected.enumerated() { require(text(failures.items[index].message).localizedCaseInsensitiveContains(reason), "typed reason \(index)") }
        require(failures.items.last!.warnings.contains { $0.contains("resource forks") }, "metadata omissions")
        require(failures.verifiedBytesInShownItems == 0, "failure SHA is not verification")
        let uncertain = TransferResultsFixture.uncertain.summary(conflicts: .ask)
        require(uncertain.bytesCopied > 0 && uncertain.copiedFiles == 0 && uncertain.copiedBytesInShownItems == 0 && uncertain.verifiedBytesInShownItems == 0, "attempted bytes are not confirmed")
        require(text(uncertain.title).contains("Uncertain") && !uncertain.cleanupDeferred.isEmpty, "uncertainty and deferred cleanup")
        let cancelled = TransferResultsFixture.cancelled.summary(conflicts: .ask)
        require(cancelled.copiedFiles == 1 && text(cancelled.title).contains("Partial Results"), "cancel is not rollback or completion")
        let inconsistent = TransferResultItem(id: 0, relativePath: "bad.txt", outcome: .copied, bytesCopied: 512,
            sha256: String(repeating: "a", count: 64), failure: .publicationUncertain(path: "bad.txt"))
        require(!inconsistent.isConfirmedCopy && !inconsistent.isVerifiedCopy && text(inconsistent.message).contains("no successful copy or verification"), "defensive inconsistent receipt")
        for policy in [TransferConflictPolicy.ask, .skip, .keepBoth] {
            require(TransferResultsFixture.failures.summary(conflicts: policy).items[3].failure == .conflict, "no conflict auto-replay")
        }
        require(text(TransferResultItem(id: 0, relativePath: "missing", outcome: .failed).message).contains("no typed reason"), "missing reason remains explicit")
        require(text(TransferResultItem(id: 0, relativePath: "folder", outcome: .directoryCreated).message).contains("separate results"), "folder is not atomic")
        require(text(TransferResultItem(id: 0, relativePath: "skip", outcome: .skipped).message).contains("not replaced"), "skip is not success")

        let identity = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "disk80", registryEntryID: 1)
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: identity, filesystemID: "80:1", mountPath: "/fixture-only/mount", accessMode: .readOnly)
        let node = DiskSnapshot(identity: identity, displayName: "Fixture", kind: .physical,
            volume: VolumeSnapshot(filesystem: .exfat, label: "Fixture", mount: mount), topologyComplete: true)
        let current = CatalogSnapshot(revision: 1, disks: [node], observationsCurrent: true)
        require(FinderTargetObservation.isCurrent(node: node, mount: mount, in: current), "Finder current read-only observation")
        let stale = CatalogSnapshot(revision: 2, disks: [node], observationsCurrent: false)
        require(!FinderTargetObservation.isCurrent(node: node, mount: mount, in: stale), "Finder stale")
        let replaced = MountIdentity(mountID: mount.mountID, generation: 2, disk: identity, filesystemID: "80:2", mountPath: mount.mountPath, accessMode: .readOnly)
        let replacedNode = DiskSnapshot(identity: identity, displayName: "Fixture", kind: .physical,
            volume: VolumeSnapshot(filesystem: .exfat, label: "Fixture", mount: replaced), topologyComplete: true)
        require(!FinderTargetObservation.isCurrent(node: node, mount: mount, in: CatalogSnapshot(revision: 2, disks: [replacedNode], observationsCurrent: true)), "Finder same path replacement")
        require(!FinderTargetObservation.isCurrent(node: node, mount: mount, in: CatalogSnapshot(revision: 2, disks: [], observationsCurrent: true)), "Finder removal")
        print("PASS: positive copied/verified/truncated; 5 actual name-policy refusals; exact FAT32 boundary; all 17 typed failures; metadata/temp/cancel/uncertain SHA; 3 conflict choices; 4 Finder observation cases. In-memory presentation checks only; no copy/Finder/helper I/O.")
    }
}
