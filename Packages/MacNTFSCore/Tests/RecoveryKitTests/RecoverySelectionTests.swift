#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation
import Testing
@testable import RecoveryKit

struct RecoverySelectionTests {
    private func temporaryDirectory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func observe(_ folder: URL, fsID: String = "fixture", owner: UInt32 = 501,
                         access: MountAccessMode = .readWrite) throws -> RecoveryOutputFolder {
        let fd = try RecoveryFS.directory(folder)
        defer { close(fd) }
        let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "fixture")
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: disk, filesystemID: fsID,
                                  mountPath: folder.path, accessMode: access, ownerUserID: owner)
        return RecoveryOutputFolder(id: UUID(), directory: folder, mount: mount,
                                    observation: RecoveryDirectoryIdentity(try RecoveryFS.info(fd)))
    }

    @Test func freshCaptureMayChangeItsTokenButNotTheSelectedDirectoryOrVolume() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("chosen", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let original = try observe(path)
        try Data([1]).write(to: path.appendingPathComponent("content"))
        let same = try observe(path)
        #expect(same.id != original.id)
        #expect(same.revalidates(original))
        #expect(try !observe(path, fsID: "other").revalidates(original))
        #expect(try !observe(path, owner: 502).revalidates(original))
        #expect(try !observe(path, access: .readOnly).revalidates(original))
        let missing = RecoveryOutputFolder(id: original.id, directory: path, mount: original.mount)
        #expect(!missing.revalidates(original))
        #expect(!missing.revalidates(missing))
        try FileManager.default.moveItem(at: path, to: folder.appendingPathComponent("previous"))
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(try !observe(path).revalidates(original))
        #expect(try FileManager.default.contentsOfDirectory(atPath: path.path).isEmpty)
    }

    @Test func requestChecksThePickerObservationBeforeReadingAReplacement() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("source.img")
        try Data(repeating: 0, count: 4_096).write(to: image)
        let selected = try RecoveryImageSelection.capture(image)
        let request = RecoveryRequest(selectedSource: selected, output: try observe(folder))
        let original = try request.openSource()
        close(original.descriptor)
        try Data(repeating: 1, count: 4_096).write(to: image, options: .atomic)
        #expect(throws: RecoveryFailure.sourceChanged) { try request.openSource() }
        #expect(try RecoveryImageSelection.capture(image) != selected)
        #expect(try Data(contentsOf: image) == Data(repeating: 1, count: 4_096))
    }

    @Test func combiningMarkAfterSeparatorCannotBypassNoFollowWalk() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let mark = "\u{0301}folder"
        let actual = folder.appendingPathComponent("real", isDirectory: true)
        let nested = actual.appendingPathComponent(mark, isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let image = nested.appendingPathComponent("disk.img")
        try Data(repeating: 0, count: 512 * 128).write(to: image)
        _ = try RecoveryImageSelection.capture(image)
        let link = folder.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: actual)
        let alias = link.appendingPathComponent(mark).appendingPathComponent("disk.img")
        #expect(throws: RecoveryFailure.invalidPath) { try RecoveryImageSelection.capture(alias) }
        #expect(throws: PartitionDoctor.PartitionDoctorError.unsafeImage) {
            try PartitionDoctor.analyze(fileURL: alias)
        }
    }
}
