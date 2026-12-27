import Foundation
import Testing
@testable import RecoveryKit

/// Picker syntax and the exact components used for descriptor-relative traversal.
/// These checks never open an image, directory or device.
@Suite
struct RecoveryPathChecks {
    private func expectRefusal(_ url: URL) {
        #expect(!RecoveryImageSelection.acceptsLocation(url))
        #expect(!RecoveryOutputFolder.acceptsLocation(url))
    }

    @Test(arguments: [
        "https://example.invalid/image", "smb://server/share/image", "s3://bucket/image",
        "file://server/image", "file://localhost/image", "file://user@/image", "file://:/image",
        "file://%FF/image", "file://%FF@/image", "file://:999999999999999999999999/image",
        "file:///image?query", "file:///image#part", "file:///image?%FF", "file:///image#%FF",
    ])
    func onlyLocalURLsWithoutAuthorityOrParameters(_ value: String) {
        // Foundation versions differ in which malformed authorities they can represent.
        if let url = URL(string: value) { expectRefusal(url) }
    }

    @Test func relativeReferenceCannotBorrowAFileBase() throws {
        let base = URL(fileURLWithPath: "/Fixtures", isDirectory: true)
        let relative = try #require(URL(string: "image.raw", relativeTo: base))
        expectRefusal(relative)
    }

    @Test(arguments: [
        "file:////server/share", "file:///images//disk", "file:///images//", "file:///images//%CC%81disk",
        "file:///./image", "file:///images/../%CC%81disk", "file:///images/%2E/disk", "file:///images/.%2e",
        "file:///images%2Fdisk", "file:///images/a%2fb", "file:///images/%00disk", "file:///images/%FF",
        "file:///dev", "file:///DEV/disk1", "file:///%64ev/disk1", "file:///dev/%CC%81disk",
    ])
    func invalidComponentsAreNeverCollapsedOrRepaired(_ value: String) throws {
        expectRefusal(try #require(URL(string: value)))
    }

    @Test func onlyFoldersPermitRootOrATrailingSlash() throws {
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        #expect(RecoveryOutputFolder.acceptsLocation(root))
        #expect(!RecoveryImageSelection.acceptsLocation(root))
        #expect(RecoveryPath.directory(root) == [])
        let folder = URL(fileURLWithPath: "/Fixtures/Output Folder", isDirectory: true)
        #expect(RecoveryOutputFolder.acceptsLocation(folder))
        #expect(!RecoveryImageSelection.acceptsLocation(folder))
        let withoutSlash = try #require(URL(string: "file:///Fixtures/Output%20Folder"))
        #expect(RecoveryOutputFolder.acceptsLocation(withoutSlash))
        #expect(RecoveryPath.directory(folder) == RecoveryPath.directory(withoutSlash))
        let image = URL(fileURLWithPath: "/image.dd", isDirectory: false)
        #expect(RecoveryImageSelection.acceptsLocation(image))
        let entry = try #require(RecoveryPath.image(image))
        #expect(entry.parent.isEmpty)
        #expect(entry.name == "image.dd")
    }

    @Test func literalPercentEscapesAndNestedDeviceNamesArePreserved() throws {
        let url = try #require(URL(string: "file:///developer/dev/%252F%2500%3F%23.raw"))
        #expect(RecoveryImageSelection.acceptsLocation(url))
        let entry = try #require(RecoveryPath.image(url))
        #expect(Array(entry.parent) == ["developer", "dev"])
        #expect(entry.name == "%2F%00?#.raw")
    }

    @Test func combiningMarksNeverHideSlashesOrChangeFilenameBytes() throws {
        let url = try #require(URL(string: "file:///%CC%81First/Caf%C3%A9/%CC%81Cafe%CC%81.img"))
        #expect(RecoveryImageSelection.acceptsLocation(url))
        let image = try #require(RecoveryPath.image(url))
        let folder = try #require(RecoveryPath.directory(url))
        let expected = ["\u{301}First", "Caf\u{e9}", "\u{301}Cafe\u{301}.img"]
        #expect(folder.map { Array($0.utf8) } == expected.map { Array($0.utf8) })
        #expect(image.parent.map { Array($0.utf8) } == expected.dropLast().map { Array($0.utf8) })
        #expect(image.name.utf8.elementsEqual(expected[2].utf8))
    }
}
