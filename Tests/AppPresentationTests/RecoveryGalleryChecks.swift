#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation
import Testing
@testable import RecoveryKit
@testable import TernDrive

@MainActor
struct RecoveryGalleryChecks {
    private final class Fixture {
        let job = UUID()
        let root: URL
        let file: URL
        let bytes = Data("a candidate".utf8)
        private let stamp: RecoveryFileStamp

        init() throws {
            root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appendingPathComponent("TernDrive Recovery " + job.uuidString, isDirectory: true)
            file = root.appendingPathComponent("recovered.1/rec_00000042.jpg")
            for folder in [root, file.deletingLastPathComponent()] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            }
            try bytes.write(to: file, options: .withoutOverwriting)
            var info = stat()
            guard chmod(file.path, 0o600) == 0, lstat(file.path, &info) == 0 else { throw RecoveryFailure.io(errno) }
            stamp = RecoveryFileStamp(info)
        }

        func receipt(complete: Bool = true, issue: String? = nil) throws -> RecoveryReceipt {
            let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "fixture")
            let mount = MountIdentity(mountID: UUID(), generation: 1, disk: disk, filesystemID: "42:24",
                                      mountPath: root.deletingLastPathComponent().path,
                                      accessMode: .readWrite, ownerUserID: getuid())
            var info = stat()
            guard lstat(root.path, &info) == 0 else { throw RecoveryFailure.io(errno) }
            return RecoveryReceipt(jobID: job, destinationMount: mount, directory: root,
                                   candidateFiles: 1, candidateBytes: UInt64(bytes.count),
                                   scanCompleted: complete, cancelled: false, sourceObservationUnchanged: true,
                                   issue: issue, directoryDevice: RecoveryFS.deviceID(info.st_dev),
                                   directoryInode: UInt64(info.st_ino), requiresDiscoveryRegistry: true,
                                   candidateStamps: ["recovered.1/rec_00000042.jpg": stamp])
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    private actor Validation {
        var calls = 0
        let failAt: Int?
        init(failAt: Int? = nil) { self.failAt = failAt }
        func check(_ receipt: RecoveryReceipt) throws -> URL {
            calls += 1
            if calls == failAt { throw RecoveryFailure.destinationChanged }
            return receipt.directory
        }
    }

    @Test func onlyVerifiedSelectionGetsAPrivateTemporaryCopy() async throws {
        let f = try Fixture(), validation = Validation()
        let gallery = RecoveryGalleryModel(isFixture: false) { try await validation.check($0) }
        gallery.bind(try f.receipt())
        gallery.show(jobID: f.job)
        await gallery.waitForCompletion()
        #expect(await validation.calls == 2)
        #expect(gallery.selected?.fileName == f.file.lastPathComponent)
        #expect(gallery.previewURL == nil)
        #expect(gallery.canPreview)
        gallery.previewSelection()
        await gallery.waitForCompletion()
        #expect(await validation.calls == 4)
        let url = try #require(gallery.previewURL)
        #expect(!url.path.hasPrefix(f.root.path))
        #expect(url.pathExtension == "jpg")
        #expect(try Data(contentsOf: url) == f.bytes)
        var fileInfo = stat(), dirInfo = stat()
        #expect(lstat(url.path, &fileInfo) == 0)
        #expect(lstat(url.deletingLastPathComponent().path, &dirInfo) == 0)
        #expect(fileInfo.st_mode & 0o777 == 0o600)
        #expect(dirInfo.st_mode & 0o777 == 0o700)
        gallery.dismissPreview()
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        #expect(try Data(contentsOf: f.file) == f.bytes)
    }

    @Test func staleResultsAndFixturePathsNeverReachTheReader() async throws {
        let f = try Fixture(), validation = Validation()
        for fixture in [true, false] {
            let gallery = RecoveryGalleryModel(isFixture: fixture) { try await validation.check($0) }
            for receipt in [try f.receipt(complete: false), try f.receipt(issue: "partial")] {
                gallery.bind(receipt)
                gallery.show(jobID: f.job)
            }
            gallery.bind(try f.receipt())
            gallery.show(jobID: fixture ? f.job : UUID())
            gallery.permitted = { false }
            gallery.show(jobID: f.job)
            await gallery.waitForCompletion()
            #expect(gallery.candidates.isEmpty)
            #expect(!gallery.canPreview)
        }
        #expect(await validation.calls == 0)
    }

    @Test func changedMountAfterAReadDiscardsBothKindsOfResult() async throws {
        let f = try Fixture()
        for phase in [2, 4] {
            let validation = Validation(failAt: phase)
            let gallery = RecoveryGalleryModel(isFixture: false) { try await validation.check($0) }
            gallery.bind(try f.receipt())
            gallery.show(jobID: f.job)
            await gallery.waitForCompletion()
            if phase == 4 {
                #expect(gallery.canPreview)
                gallery.previewSelection()
                await gallery.waitForCompletion()
            }
            #expect(await validation.calls == phase)
            #expect(gallery.message != nil)
            #expect(gallery.candidates.isEmpty)
            #expect(gallery.previewURL == nil)
        }
    }

    @Test func replacingAnOutputDoesNotPreviewTheSubstitute() async throws {
        let f = try Fixture()
        let gallery = RecoveryGalleryModel(isFixture: false) { $0.directory }
        gallery.bind(try f.receipt())
        gallery.show(jobID: f.job)
        await gallery.waitForCompletion()
        #expect(gallery.canPreview)
        try Data(repeating: 7, count: f.bytes.count).write(to: f.file, options: .atomic)
        gallery.previewSelection()
        await gallery.waitForCompletion()
        #expect(gallery.previewURL == nil)
        #expect(gallery.message != nil)
    }

    @Test func navigationAndShutdownClearOutstandingReadsAndSnapshots() async throws {
        let f = try Fixture()
        let gallery = RecoveryGalleryModel(isFixture: false) { $0.directory }
        let receipt = try f.receipt()
        gallery.bind(receipt)
        gallery.show(jobID: f.job)
        gallery.hide(jobID: f.job)
        await gallery.waitForCompletion()
        #expect(gallery.candidates.isEmpty && !gallery.isBusy)
        gallery.show(jobID: f.job)
        await gallery.waitForCompletion()
        gallery.previewSelection()
        await gallery.waitForCompletion()
        let url = try #require(gallery.previewURL)
        gallery.hide(jobID: UUID())
        #expect(gallery.previewURL == url)
        gallery.bind(nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        gallery.bind(receipt)
        gallery.show(jobID: f.job)
        await gallery.waitForCompletion()
        gallery.previewSelection()
        gallery.beginClosing()
        await gallery.waitForCompletion()
        gallery.bind(receipt)
        gallery.show(jobID: f.job)
        #expect(gallery.previewURL == nil && gallery.candidates.isEmpty && !gallery.isBusy)
    }

    @Test func retainedPreviewIsRemovedOnDismissal() throws {
        let snapshot = try RecoveryPreviewSnapshot.make(Data([1, 2]), for: .pdf)
        let folder = snapshot.url.deletingLastPathComponent()
        #expect(FileManager.default.fileExists(atPath: snapshot.url.path))
        snapshot.remove()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        snapshot.remove()
        #expect(!FileManager.default.fileExists(atPath: snapshot.url.path))
    }

    @Test func cleanupLeavesSubstitutedFilesAlone() throws {
        var temporary: RecoveryPreviewSnapshot? = try .make(Data([1, 2]), for: .pdf)
        let url = try #require(temporary?.url)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try Data([4, 5]).write(to: url, options: .atomic)
        temporary = nil
        #expect(try Data(contentsOf: url) == Data([4, 5]))
    }

    @Test func snapshotRejectsEmptyAndOversizedData() {
        for data in [Data(), Data(repeating: 1, count: Int(RecoveryGallery.maximumPreviewBytes) + 1)] {
            #expect(throws: RecoveryFailure.outputLimit) { try RecoveryPreviewSnapshot.make(data, for: .mp4) }
        }
    }
}
