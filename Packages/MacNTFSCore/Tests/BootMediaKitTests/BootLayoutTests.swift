#if os(Linux)
import Glibc
#else
import Darwin
#endif
import Foundation
import Testing
@testable import BootMediaKit

/// Real sparse regular files only. Range digests below are placeholders for
/// structural checks. The public macOS validator also verifies the actual hashes.
@Suite(.serialized)
struct BootLayoutTests {
    private let capacity: UInt64 = 512 * 1_024 * 1_024
    private let loader = "EFI/BOOT/BOOTX64.EFI"
    private let windows = ["boot/bcd", "sources/boot.wim", "sources/install.wim"]

    private func temporaryFile(_ body: (URL, Int32) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "Layout-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "stage.img")
        let fd = open(file.path, O_RDWR | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        try #require(fd >= 0)
        defer { close(fd) }
        try body(file, fd)
    }

    private func inspect(_ kind: BootImageKind, files: [String], empty: Set<String> = []) throws {
        try temporaryFile { file, fd in
            let scheme = try #require(kind.partitionScheme)
            let entries = files.map { name in
                let payload = empty.contains(name) ? Data() : Data("fixture".utf8)
                return BootContentEntry(path: name, byteCount: UInt64(payload.count), source: .bytes(payload))
            }
            let layout = try BootFAT32Image.create(fd: fd, capacity: capacity, scheme: scheme,
                                                   files: entries, control: BootJobControl()) { entry, output, offset in
                guard case .bytes(let bytes) = entry.source else { throw BootMediaError.fileIO }
                try BootIO.write(output, offset: offset, data: bytes)
            }
            let digest = String(repeating: "1", count: 64)
            var ranges = [BootImageRange(offset: 0, byteCount: layout.prefixByteCount, sha256: digest)]
            if scheme == .gpt {
                ranges.append(.init(offset: layout.tailOffset, byteCount: 33 * 512, sha256: digest))
            }
            let descriptor = BootImageDescriptor(kind: kind, logicalByteCount: capacity,
                                                 ranges: ranges, sourceISOHash: digest)
            let reader = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            try #require(reader >= 0)
            defer { close(reader) }
            try BootImageValidator.validateFATLayout(fd: reader, descriptor: descriptor)
        }
    }

    @Test func gptAndMBRBothUseUEFIAndRequireWindowsPayloads() throws {
        for kind in [BootImageKind.windowsUEFIGPT, .windowsMBR] {
            try inspect(kind, files: windows + [loader])
            try inspect(kind, files: ["efi/boot/bootaa64.efi", "boot/bcd", "sources/boot.wim", "sources/install.swm"])
            #expect(throws: BootMediaError.invalidLayout) { try inspect(kind, files: windows + ["bootmgr"]) }
            #expect(throws: BootMediaError.invalidLayout) { try inspect(kind, files: [loader, "sources/boot.wim"]) }
            #expect(throws: BootMediaError.invalidLayout) { try inspect(kind, files: windows + [loader], empty: [loader]) }
        }
    }

    @Test func onlyNonemptyLoaderFilesCanQualifyAnExtractedImage() throws {
        for kind in [BootImageKind.isoFAT32GPT, .isoFAT32MBR] {
            try inspect(kind, files: [loader, "README.txt"])
            #expect(throws: BootMediaError.invalidLayout) { try inspect(kind, files: [loader + "/text.txt"]) }
            #expect(throws: BootMediaError.invalidLayout) { try inspect(kind, files: [loader], empty: [loader]) }
            #expect(throws: BootMediaError.invalidLayout) { try inspect(kind, files: ["efi/boot/bootother.efi"]) }
            #expect(throws: BootMediaError.invalidLayout) { try inspect(kind, files: [loader, "sources/install.wim"]) }
        }
    }

    @Test func stageMustBeANewPrivateRegularFile() throws {
        try temporaryFile { url, fd in
            let marker = Data("existing bytes".utf8)
            try BootIO.write(fd, offset: 0, data: marker)
            #expect(throws: BootMediaError.invalidLayout) {
                try BootFAT32Image.create(fd: fd, capacity: capacity, files: [], control: BootJobControl()) { _,_,_ in }
            }
            #expect(try Data(contentsOf: url) == marker)
        }
        try temporaryFile { url, fd in
            try FileManager.default.linkItem(at: url, to: url.appendingPathExtension("link"))
            #expect(throws: BootMediaError.invalidLayout) {
                try BootFAT32Image.create(fd: fd, capacity: capacity, files: [], control: BootJobControl()) { _,_,_ in }
            }
            #expect(try BootIO.seal(fd).size == 0)
        }
    }

    @Test func sourceAndStagingFormatsStayDistinct() {
        let loaderFiles: Set<String> = ["efi/boot/bootia32.efi", "sources/boot.wim", "boot/bcd"]
        #expect(BootFirmwareFiles.architectures(in: loaderFiles) == [.x86])
        for key in ["sources/install.wim", "sources/install.esd"] {
            #expect(BootFirmwareFiles.supportsWindows(in: loaderFiles.union([key]), prepared: false))
        }
        #expect(!BootFirmwareFiles.supportsWindows(in: loaderFiles.union(["sources/install.swm"]), prepared: false))
        #expect(BootFirmwareFiles.supportsWindows(in: loaderFiles.union(["sources/install.swm"]), prepared: true))
        #expect(!BootFirmwareFiles.supportsWindows(in: loaderFiles.union(["sources/install.esd", "sources/install.wim"]), prepared: true))
        #expect(!BootFirmwareFiles.admits(.linuxHybrid, files: loaderFiles))
    }
}
