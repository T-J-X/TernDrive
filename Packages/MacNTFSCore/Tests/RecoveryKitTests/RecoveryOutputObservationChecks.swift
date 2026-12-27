#if os(Linux)
import Glibc
#else
import Darwin
#endif
import DiskDomain
import Foundation
import Testing
@testable import RecoveryKit

/// Synthetic metadata and bounded byte arrays only. No directory is opened.
struct RecoveryOutputObservationChecks {
    private func mount(path: String = "/Volumes/Café", fsid: String = "8:1",
                       owner: UInt32? = 501, access: MountAccessMode = .readWrite) -> MountIdentity {
        let token = UUID()
        let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: token, generation: 1, bsdName: "recovery-output")
        return MountIdentity(mountID: token, generation: 1, disk: disk, filesystemID: fsid, mountPath: path,
                             accessMode: access, ownerUserID: owner)
    }

    private func folder(_ mount: MountIdentity, device: dev_t = 7, inode: ino_t = 42) -> RecoveryOutputFolder {
        var info = stat()
        info.st_dev = device
        info.st_ino = inode
        return RecoveryOutputFolder(id: mount.mountID, directory: URL(filePath: "/fixture-only/out", directoryHint: .isDirectory),
                                    mount: mount, observation: RecoveryDirectoryIdentity(info))
    }

    @Test func freshCapturesRetainTheExactFolderAndWritableMount() {
        let selected = folder(mount())
        let fresh = folder(mount())
        #expect(fresh.id != selected.id)
        #expect(fresh.mount.disk != selected.mount.disk)
        #expect(fresh.revalidates(selected))
        #expect(!folder(mount(), device: 8).revalidates(selected))
        #expect(!folder(mount(), inode: 43).revalidates(selected))
        let missing = RecoveryOutputFolder(id: selected.id, directory: selected.directory, mount: selected.mount)
        #expect(!missing.revalidates(selected))
        #expect(!fresh.revalidates(missing))
        #expect(!missing.revalidates(missing))
        for path in ["/", "/System/Volumes/Data"] {
            #expect(folder(mount(path: path, fsid: "fixture")).revalidates(folder(mount(path: path, fsid: "fixture"))))
        }
    }

    @Test func equivalentUnicodeSpellingCannotReplaceTheSelectedMount() {
        let original = mount()
        let other = mount(path: "/Volumes/Cafe\u{301}")
        #expect(original.mountPath == other.mountPath)
        #expect(!RecoveryOutputFolder.sameMountObservation(original, other))
        #expect(!folder(other).revalidates(folder(original)))
    }

    @Test func outputRequiresMatchingFilesystemOwnerAndWritableAccess() {
        let selected = mount()
        for other in [mount(path: "/Volumes/Other"), mount(fsid: "8:2"), mount(owner: 502),
                      mount(owner: nil), mount(access: .readOnly)] {
            #expect(!RecoveryOutputFolder.sameMountObservation(selected, other))
            #expect(!folder(other).revalidates(folder(selected)))
        }
        for invalid in [mount(owner: nil), mount(access: .readOnly), mount(fsid: ""), mount(fsid: "0:0"),
                        mount(fsid: "8:1\u{0}"), mount(path: "relative"), mount(path: "/Volumes/Data\u{0}")] {
            #expect(!RecoveryOutputFolder.sameMountObservation(invalid, invalid))
        }
    }

    @Test func mountFieldsRequireATerminatorAndLosslessUTF8() {
        let name = "/Volumes/Cafe\u{301}"
        let bytes = Array(name.utf8)
        #expect(RecoveryFS.mountField(bytes + [0, 0xff])?.utf8.elementsEqual(bytes) == true)
        #expect(RecoveryFS.mountField(Array("apfs".utf8) + [0]) == "apfs")
        #expect(RecoveryFS.mountField(bytes) == nil)
        #expect(RecoveryFS.mountField([UInt8]()) == nil)
        #expect(RecoveryFS.mountField([UInt8(0)]) == nil)
        #expect(RecoveryFS.mountField([UInt8(47), 0xff, 0]) == nil)
        #expect(RecoveryFS.mountField([UInt8(47), 0xc3, 0]) == nil)
        #expect(RecoveryFS.mountField(Array("/\u{fffd}".utf8) + [0]) == "/\u{fffd}")
    }

    @Test func storageRechecksObservedMountOwnerIndependentlyOfProcessUser() throws {
        let expected = mount(owner: 0)
        let volume = RecoveryVolume(filesystemID: expected.filesystemID, mountPath: expected.mountPath,
            type: "apfs", local: true, readOnly: false, availableBlocks: 300, blockSize: 4096, mountOwner: 0)
        try volume.validate(expected)
        #expect(throws: RecoveryFailure.destinationChanged) { try volume.validate(mount(owner: 501)) }
        #expect(throws: RecoveryFailure.destinationChanged) { try volume.validate(mount(owner: nil)) }
    }
}
