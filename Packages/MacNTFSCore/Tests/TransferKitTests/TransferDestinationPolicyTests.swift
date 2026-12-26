import DiskDomain
import Foundation
import Testing
@testable import TransferKit

@Suite("Transfer destination policy")
struct TransferDestinationPolicyTests {
    @Test func rejectsEmbeddedSeparatorsAndInvalidAncestors() {
        for name in ["", ".", "..", "a/b", "a/\u{301}b", "a\0b"] {
            #expect(throws: TransferFailure.invalidName) {
                try TransferDestinationPolicy.native.validate(name: name, relativePath: name, byteCount: nil)
            }
        }
        for path in ["", "/file", "file/", "./file", "../file", "dir//file", "a\0b/file", "dir/other",
                     "dir/../\u{301}a/file", String(repeating: "a", count: 256) + "/file"] {
            #expect(throws: TransferFailure.invalidName) {
                try TransferDestinationPolicy.native.validate(name: "file", relativePath: path, byteCount: nil)
            }
        }
    }

    @Test func inspectsOneDirectoryAtATime() throws {
        let url = try #require(URL(string: "file:///dir/%CC%81leaf"))
        #expect(try TransferPath.directoryComponents(url) == ["dir", "\u{301}leaf"])
        for raw in ["file:///dir/../%CC%81leaf", "file://server/dir", "file:///dev/%CC%81name",
                    "file:///path?query", "file:///foo%00bar", "file:///a%2Fb", "file:///path#fragment"] {
            let invalid = try #require(URL(string: raw))
            #expect(throws: TransferFailure.invalidPath) { try TransferPath.directoryComponents(invalid) }
        }
        #expect(TransferDestinationPolicy.isManagedNTFSMountPath("/Volumes/TernDrive/fixture"))
        for path in ["/Volumes/TernDrive/fixture/\u{301}child", "/Volumes/TernDrive/..", "/Volumes/TernDrive/",
                     "/Volumes/TernDrive//fixture", "/Volumes/Other/fixture", "/Volumes/TernDrive/foo\n",
                     "/Volumes/TernDrive/" + String(repeating: "x", count: 256)] {
            #expect(!TransferDestinationPolicy.isManagedNTFSMountPath(path))
        }
    }

    @Test func backupChecksPersistedLengthAndPreservesParent() throws {
        let run = UUID()
        let leaf = "\u{301}leaf"
        let key = "source-1/dir/" + leaf
        let path = run.uuidString + "/" + key
        let exact = TransferDestinationPolicy(maximumRelativePathBytes: path.utf8.count)
        let result = try exact.backupPath(runID: run, key: key, leaf: leaf, byteCount: 0)
        #expect(result.relative == path)
        #expect(result.parent == run.uuidString + "/source-1/dir")
        let short = TransferDestinationPolicy(maximumRelativePathBytes: path.utf8.count - 1)
        #expect(throws: TransferFailure.invalidName) {
            try short.backupPath(runID: run, key: key, leaf: leaf, byteCount: 0)
        }
    }

    @Test func windowsNamesApplyToEachComponent() throws {
        for name in ["CON.\u{301}txt", "nul.txt", "PRN .txt", "CoM¹.log", "LPT²", "COM9.bin", "CONOUT$", "trail ", "trail.",
                     "foo\\bar", "a:b", "*", "a\nb"] {
            #expect(throws: TransferFailure.invalidName) {
                try TransferDestinationPolicy.fat32.validate(name: name, relativePath: name, byteCount: 1)
            }
            #expect(throws: TransferFailure.invalidName) {
                try TransferDestinationPolicy.fat32.validate(name: "file", relativePath: "\(name)/file", byteCount: 1)
            }
        }
        for name in [".profile", "CONnect", "COM10.log", "LPT0", "\u{301}leaf"] {
            try TransferDestinationPolicy.fat32.validate(name: name, relativePath: "dir/\(name)", byteCount: nil)
        }
        try TransferDestinationPolicy.native.validate(name: "nul.txt", relativePath: "CON/nul.txt", byteCount: nil)
    }

    @Test func boundsUseEncodedBytes() throws {
        let full = String(repeating: "é", count: 127) + "x"
        let policy = TransferDestinationPolicy(maximumRelativePathBytes: .max)
        let path = Array(repeating: full, count: 4).joined(separator: "/")
        try policy.validate(name: full, relativePath: path, byteCount: nil)
        #expect(throws: TransferFailure.invalidName) {
            try policy.validate(name: full, relativePath: "a/" + path, byteCount: nil)
        }
        #expect(throws: TransferFailure.invalidName) {
            try policy.validate(name: full + "x", relativePath: full + "x", byteCount: nil)
        }
        try TransferDestinationPolicy.fat32.validate(name: "file", relativePath: "file", byteCount: 4_294_967_295)
        #expect(throws: TransferFailure.fileTooLarge(limit: 4_294_967_295)) {
            try TransferDestinationPolicy.fat32.validate(name: "file", relativePath: "file", byteCount: 4_294_967_296)
        }
    }

    @Test func collisionKeysRespectCaseAndCanonicalEquivalence() {
        let native = TransferDestinationPolicy.native
        let exactCase = TransferDestinationPolicy(caseSensitiveNames: true)
        #expect(native.collisionKey("É") == native.collisionKey("e\u{301}"))
        #expect(exactCase.collisionKey("É") != exactCase.collisionKey("e\u{301}"))
        #expect(exactCase.collisionKey("é") == exactCase.collisionKey("e\u{301}"))
        #expect(throws: TransferFailure.invalidName) {
            try native.validate(name: "é", relativePath: "dir/e\u{301}", byteCount: nil)
        }
    }

    @Test func newMountGenerationRevokesEarlierAdmission() {
        let registry = TransferMountRegistry()
        let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "fixture")
        let mountID = UUID()
        func mount(_ generation: UInt64) -> MountIdentity {
            MountIdentity(mountID: mountID, generation: generation, disk: disk, filesystemID: "1:2",
                          mountPath: "/fixture", accessMode: .readWrite, ownerUserID: 501)
        }
        registry.update([mount(1)])
        #expect(registry.contains(mount(1)))
        registry.update([mount(2)])
        #expect(!registry.contains(mount(1)))
        #expect(registry.contains(mount(2)))
        registry.update([])
        #expect(!registry.contains(mount(2)))
    }
}
