import DiskDomain
import Foundation
import Testing
@testable import TransferKit

/// Catalog observations and result values only. No job, directory or disk is opened.
struct BackupMountChecks {
    private let volume = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1,
                                      bsdName: "disk80s1", registryEntryID: 81)
    private let deviceID = UUID()
    private let mountID = UUID()

    private func mount(id: UUID? = nil, generation: UInt64 = 2, fsid: String = "8:1",
                       path: String = "/Volumes/Café", owner: UInt32? = 501,
                       disk: DiskIdentity? = nil) -> MountIdentity {
        MountIdentity(mountID: id ?? mountID, generation: generation, disk: disk ?? volume,
                      filesystemID: fsid, mountPath: path, accessMode: .readWrite, ownerUserID: owner)
    }

    private func catalog(_ observed: MountIdentity, other: MountIdentity? = nil,
                         clone: Bool = false, current: Bool = true) -> CatalogSnapshot {
        let parent = DiskIdentity(helperEpoch: volume.helperEpoch, attachmentID: deviceID,
                                  generation: 1, bsdName: "disk80", registryEntryID: 80)
        let geometry = DiskGeometry(sizeBytes: 1_048_576, logicalSectorSize: 512, physicalSectorSize: 512)
        let drive = DiskSnapshot(identity: parent, displayName: "Drive", kind: .physical,
            geometry: geometry, serialNumber: "TEST-DEVICE", topologyComplete: true)
        let partition = DiskSnapshot(identity: volume, displayName: "Data", kind: .partition,
            parentIDs: [deviceID], partitionExtent: .init(startBytes: 512, lengthBytes: 524_288, typeIdentifier: "TEST-DATA"),
            partitionUUID: "test-partition", volume: .init(filesystem: .exfat, uuid: "test-volume", mount: observed),
            topologyComplete: true)
        var nodes = [drive, partition]
        if let other {
            nodes.append(DiskSnapshot(identity: other.disk, displayName: "Other", kind: .partition,
                parentIDs: [deviceID], volume: .init(filesystem: .exfat, uuid: clone ? "TEST-VOLUME" : "OTHER", mount: other),
                topologyComplete: true))
        }
        return CatalogSnapshot(revision: 3, disks: nodes, protectionComplete: true, observationsCurrent: current)
    }

    @Test func independentCatalogTokensNeedTheSameUniqueObservedVolume() throws {
        let selected = mount(), observed = mount(id: UUID(), generation: 7)
        let reference = try #require(BackupVolumeIdentity.capture(for: selected, in: catalog(observed)))
        #expect(reference.volumeUUID == "TEST-VOLUME")
        #expect(reference.partitionUUID == "TEST-PARTITION")
        #expect(BackupVolumeIdentity.capture(for: selected, in: catalog(observed, current: false)) == nil)
        let sibling = DiskIdentity(helperEpoch: volume.helperEpoch, attachmentID: UUID(), generation: 1,
                                   bsdName: "disk80s2", registryEntryID: 82)
        let distinct = mount(id: UUID(), fsid: "8:2", path: "/Volumes/Other", disk: sibling)
        #expect(BackupVolumeIdentity.capture(for: selected, in: catalog(observed, other: distinct)) == reference)
        #expect(BackupVolumeIdentity.capture(for: selected, in: catalog(observed, other: distinct, clone: true)) == nil)
        for competing in [
            mount(id: UUID(), fsid: "8:2", path: "/Volumes/Cafe\u{301}", disk: sibling),
            mount(id: UUID(), path: "/Volumes/Other", disk: sibling),
            mount(id: selected.mountID, fsid: "8:2", path: "/Volumes/Other", disk: sibling),
            mount(id: observed.mountID, fsid: "8:2", path: "/Volumes/Other", disk: sibling)
        ] {
            #expect(BackupVolumeIdentity.capture(for: selected, in: catalog(observed, other: competing)) == nil)
        }
    }

    @Test func incompleteOrChangedMountFactsCannotSeedReconnection() {
        let selected = mount()
        for invalid in [mount(owner: nil), mount(generation: 0), mount(fsid: ""), mount(fsid: "0:0"), mount(path: "relative")] {
            #expect(BackupVolumeIdentity.capture(for: invalid, in: catalog(invalid)) == nil)
        }
        for changed in [mount(owner: 502), mount(generation: 0), mount(fsid: "8:2"), mount(path: "/Volumes/Cafe\u{301}")] {
            #expect(BackupVolumeIdentity.capture(for: selected, in: catalog(changed)) == nil)
        }
    }

    private func receipt(_ registration: TransferMountRegistration?, cancelled: Bool = false,
                         issues: [BackupIssue] = []) -> BackupReceipt {
        let directory = URL(filePath: "/fixture-only/backup", directoryHint: .isDirectory)
        return BackupReceipt(runID: UUID(), jobID: UUID(), copiedFiles: 2, verifiedUnchangedFiles: 3,
            bytesCopied: 512, examinedFiles: 5, excludedPrivateDirectories: 0, issues: issues,
            issueCount: issues.count, warnings: [], warningCount: 0, cancelled: cancelled,
            manifestURL: directory.appending(path: "manifest", directoryHint: .notDirectory),
            backupDirectory: directory, directoryIdentity: .init(device: 1, inode: 2, kind: 0), registration: registration)
    }

    @Test func staleHandoffsPreserveEvidenceAndCannotBecomeCurrentAgain() throws {
        let registry = TransferMountRegistry(), destination = mount()
        registry.update([destination])
        let captured = try #require(registry.registration(for: destination))
        var result = receipt(captured)
        result.checkCompletion(in: registry, expected: captured)
        #expect(result.complete && !result.destinationChanged && result.registration == captured)
        registry.update([])
        registry.update([destination])
        result.checkCompletion(in: registry, expected: captured)
        #expect(!result.complete && !result.cancelled && result.destinationChanged)
        #expect(result.copiedFiles == 2 && result.verifiedUnchangedFiles == 3 && result.bytesCopied == 512)
        #expect(result.registration == nil)
        let issue = try #require(result.issues.first)
        result.invalidateDestination()
        #expect(result.issues.map(\.id) == [issue.id])
        #expect(result.issueCount == 1 && result.workerIssueCount == 0)
    }

    @Test func aReissuedBackupRegistrationCannotExplainAwayDestinationLoss() throws {
        let registry = TransferMountRegistry(), destination = mount()
        registry.update([destination])
        let active = try #require(registry.registration(for: destination))
        #expect(TransferFailure.observed(CancellationError(), destinationCurrent: active.isCurrent(in: registry)) == .cancelled)
        registry.update([destination], revoking: [destination])
        #expect(registry.contains(destination))
        let current = active.isCurrent(in: registry)
        #expect(TransferFailure.observed(CancellationError(), destinationCurrent: current) == .identityChanged)
        #expect(TransferFailure.observed(TransferFailure.cancelled, destinationCurrent: current) == .identityChanged)
        for error in [BackupFailure.changedSourceRoot, .invalidManifest, .reconnectIdentityMismatch] {
            let reason: any Error = TransferFailure.observed(error, destinationCurrent: current) ?? error
            #expect(reason as? BackupFailure == error)
        }
    }

    @Test func priorPartialOrCancelledReceiptsRemainAccurateOnRemoval() throws {
        let registry = TransferMountRegistry(), destination = mount()
        registry.update([destination])
        let captured = try #require(registry.registration(for: destination))
        let issue = BackupIssue(path: "Item", message: "Interrupted")
        var partial = receipt(captured, issues: [issue])
        var cancelled = receipt(captured, cancelled: true)
        cancelled.checkCompletion(in: registry, expected: captured)
        #expect(cancelled.cancelled && !cancelled.destinationChanged && cancelled.registration == captured)
        registry.update([])
        registry.update([destination])
        partial.checkCompletion(in: registry, expected: captured)
        cancelled.checkCompletion(in: registry, expected: captured)
        #expect(partial.destinationChanged && cancelled.destinationChanged)
        #expect(partial.registration == nil && cancelled.registration == nil)
        #expect(!partial.complete && !partial.cancelled && partial.issueCount == 1)
        #expect(partial.issues.map(\.id) == [issue.id])
        #expect(!cancelled.complete && cancelled.cancelled && cancelled.issues.isEmpty)
        #expect(partial.bytesCopied == 512 && cancelled.bytesCopied == 512)
        #expect(partial.workerIssueCount == 1 && cancelled.workerIssueCount == 0)
    }

    @Test func journalFailureIsIndependentOfDestinationWithdrawal() throws {
        let registry = TransferMountRegistry(), destination = mount()
        registry.update([destination])
        let captured = try #require(registry.registration(for: destination))
        let issue = BackupIssue(path: "Backup", message: "Journal unavailable")
        for stopped in [false, true] {
            // The worker withholds Finder authority if the manifest could not be synced.
            var result = receipt(nil, cancelled: stopped, issues: [issue])
            result.checkCompletion(in: registry, expected: captured)
            #expect(!result.destinationChanged && !result.complete && result.registration == nil)
            #expect(result.issues.map(\.id) == [issue.id] && result.cancelled == stopped)
        }
        var late = receipt(nil, cancelled: true, issues: [issue])
        registry.update([destination], revoking: [destination])
        let replacement = try #require(registry.registration(for: destination))
        var wrongBinding = receipt(captured)
        wrongBinding.checkCompletion(in: registry, expected: replacement)
        #expect(wrongBinding.destinationChanged && !wrongBinding.complete && wrongBinding.registration == nil)
        late.checkCompletion(in: registry, expected: captured)
        late.checkCompletion(in: registry, expected: replacement)
        late.invalidateDestination()
        #expect(late.destinationChanged && late.cancelled && late.registration == nil)
        #expect(late.issueCount == 1 && late.workerIssueCount == 1 && late.issues.map(\.id) == [issue.id])
    }

    @Test func missingFinderAuthorityAloneCannotConfirmSuccessOrWithdrawal() throws {
        let registry = TransferMountRegistry(), destination = mount()
        registry.update([destination])
        let captured = try #require(registry.registration(for: destination))
        var incomplete = receipt(nil)
        incomplete.checkCompletion(in: registry, expected: captured)
        incomplete.checkCompletion(in: registry, expected: captured)
        #expect(!incomplete.destinationChanged && !incomplete.complete && incomplete.registration == nil)
        #expect(incomplete.issueCount == 1 && incomplete.issues.count == 1)
    }
}
