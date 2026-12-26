import BootMediaKit
import Foundation
import Testing
import WindowsSetupKit
@testable import TernDrive

struct BootSourceChecks {
    private static let source = URL(fileURLWithPath: "/synthetic-fixture/selected.iso")
    private static let identity = String(repeating: "a", count: 64)
    private static let other = String(repeating: "b", count: 64)
    private static let bytes: UInt64 = 8 * 1_024 * 1_024
    private static let target: UInt64 = 16 * 1_024 * 1_024

    private static func preview(_ url: URL) throws -> ISO9660Parser.ISOInspection {
        #expect(url == source)
        return ISO9660Parser.ISOInspection(
            volumeIdentifier: "ISO fixture", systemIdentifier: "", publisherIdentifier: "",
            applicationIdentifier: "", totalBytes: bytes, sectorSize: 2_048,
            isElToritoBootable: true, hasEFIBootImage: true, hasBIOSBootImage: true,
            efiBootCatalogLBA: 30, isIsohybrid: true
        )
    }

    private static func qualified(digest: String = identity, raw: Bool = false,
                                  windows: Bool = false, efi: Bool = true, bios: Bool = false) -> BootMediaInspection {
        BootMediaInspection(
            sourceByteCount: bytes, sourceSHA256: digest, volumeLabel: "Test",
            isLinuxHybrid: raw, isWindowsInstaller: windows, windowsImages: [],
            bootArchitectures: raw || !efi ? [] : [.amd64], extractedByteCount: raw ? 0 : bytes,
            largestFileByteCount: raw ? 0 : bytes, requiresWIMSplit: false, fileCount: raw ? 0 : 10,
            supportsBIOSBoot: bios, supportsUEFIBoot: efi && !raw, isUEFIBootableISO: !raw && !windows
        )
    }

    private static func rawImage(hash: String = identity, length: UInt64 = bytes) -> BootImageDescriptor {
        BootImageDescriptor(kind: .linuxHybrid, logicalByteCount: length,
                            ranges: [.init(offset: 0, byteCount: length, sha256: hash)],
                            sourceISOHash: identity)
    }

    @Test func metadataCannotSupplyAnImageIdentityOrPermitPreparation() async throws {
        for issue: BootMediaError? in [nil, .unsupportedMedia, .unavailableTool, .processFailed] {
            let inspect: BootSourceAssessment.Inspector?
            if let issue { inspect = { _ in throw issue } } else { inspect = nil }
            let result = try await BootSourceAssessment.inspect(Self.source, using: inspect, reader: Self.preview)
            #expect(result.preview?.reason == (issue ?? .unavailableTool))
            #expect(result.preview?.metadata.isIsohybrid == true)
            #expect(result.inspection == nil)
            #expect(result.kind(for: .mbr) == nil)
            #expect(result.kind(for: .gpt) == nil)
            #expect(!result.admits(Self.rawImage(), source: Self.source, scheme: .gpt, targetBytes: Self.target))
        }
    }

    @Test func realInspectionDoesNotDependOnTheOptionalISOReader() async throws {
        let expected = Self.qualified()
        let result = try await BootSourceAssessment.inspect(Self.source, using: { url in
            #expect(url == Self.source)
            return expected
        }, reader: { _ in throw BootMediaError.unsupportedMedia })
        #expect(result.inspection == expected)
        #expect(result.preview == nil)
        #expect(result.kind(for: .gpt) == .isoFAT32GPT)
        #expect(result.kind(for: .mbr) == .isoFAT32MBR)
    }

    @Test func failuresAndCancellationNeverBecomePreviewSuccess() async throws {
        for issue: BootMediaError in [.sourceChanged, .cancelled, .malformedMedia, .unsafeArchivePath, .invalidAnswerFile, .fileIO] {
            await #expect(throws: issue) {
                try await BootSourceAssessment.inspect(Self.source, using: { _ in throw issue }, reader: Self.preview)
            }
        }
        await #expect(throws: CancellationError.self) {
            try await BootSourceAssessment.inspect(Self.source, using: { _ in throw CancellationError() }, reader: Self.preview)
        }
        await #expect(throws: BootMediaError.fileIO) {
            try await BootSourceAssessment.inspect(URL(string: "file://server/share/file.iso")!,
                                                   using: { _ in Self.qualified() }, reader: Self.preview)
        }
    }

    @Test func sentinelHashesAndConflictingLayoutsNeverQualify() async throws {
        for item in [Self.qualified(digest: ""), Self.qualified(digest: String(repeating: "0", count: 64)),
                     Self.qualified(digest: Self.identity.uppercased()), Self.qualified(raw: true, windows: true),
                     Self.qualified(efi: false)] {
            await #expect(throws: BootMediaError.malformedMedia) {
                try await BootSourceAssessment.inspect(Self.source, using: { _ in item }, reader: Self.preview)
            }
        }
    }

    @Test func rawImageReviewRequiresExactSourceLengthAndRangeDigest() async throws {
        let review = try await BootSourceAssessment.inspect(Self.source, using: { _ in Self.qualified(raw: true) })
        #expect(review.admits(Self.rawImage(), source: Self.source, scheme: .gpt, targetBytes: Self.target))
        #expect(!review.admits(Self.rawImage(), source: Self.source, scheme: .gpt, targetBytes: 1_024))
        #expect(!review.admits(Self.rawImage(hash: Self.other), source: Self.source, scheme: .gpt, targetBytes: Self.target))
        #expect(!review.admits(Self.rawImage(length: Self.bytes / 2), source: Self.source, scheme: .gpt, targetBytes: Self.target))
        #expect(!review.admits(Self.rawImage(), source: Self.source.deletingLastPathComponent(),
                               scheme: .gpt, targetBytes: Self.target))
    }

    @Test func biosOnlyWindowsMediaCanOnlyShowMetadata() async throws {
        let review = try await BootSourceAssessment.inspect(Self.source, using: {
            _ in Self.qualified(windows: true, efi: false, bios: true)
        }, reader: Self.preview)
        #expect(review.preview?.reason == .unsupportedMedia)
        #expect(review.inspection == nil)
        #expect(review.kind(for: .gpt) == nil)
        #expect(review.kind(for: .mbr) == nil)
    }

    @Test func windowsUEFIOnMBRRequiresTheSameTargetAndScheme() async throws {
        let review = try await BootSourceAssessment.inspect(Self.source, using: { _ in Self.qualified(windows: true) })
        #expect(review.kind(for: .gpt) == .windowsUEFIGPT)
        #expect(review.kind(for: .mbr) == .windowsMBR)
        let image = BootImageDescriptor(kind: .windowsMBR, logicalByteCount: Self.target,
            ranges: [.init(offset: 0, byteCount: Self.bytes, sha256: Self.other)], sourceISOHash: Self.identity)
        #expect(review.admits(image, source: Self.source, scheme: .mbr, targetBytes: Self.target))
        #expect(!review.admits(image, source: Self.source, scheme: .gpt, targetBytes: Self.target))
        #expect(!review.admits(image, source: Self.source, scheme: .mbr, targetBytes: Self.target + 512))
    }
}

@MainActor
struct WindowsSetupSelectionChecks {
    @Test func changingSourceRevokesEditionAndEraseConsent() throws {
        let editor = WindowsSetupOptionsModel()
        editor.isEnabled = true
        editor.updateImages([WindowsSetupImage(index: 1, name: "Fixture", architecture: .amd64)],
                            mediaIdentity: "fixture-a")
        editor.selectedImageIndex = 1
        editor.eraseWindowsTarget = true
        editor.targetDiskIndex = "3"
        editor.targetLayout = .biosMBR
        editor.eraseConfirmation = "ERASE DISK 3"
        editor.explicitProductKey = "fixture only"
        editor.clearSource()
        #expect(editor.images.isEmpty)
        #expect(editor.selectedImageIndex == nil)
        #expect(editor.targetLayout == .uefiGPT)
        #expect(editor.targetDiskIndex.isEmpty && !editor.eraseWindowsTarget)
        #expect(editor.eraseConfirmation.isEmpty)
        #expect(editor.explicitProductKey.isEmpty)
        #expect(throws: WindowsSetupFailure.invalidImage) { try editor.makeAnswerFile() }
    }

    @Test func extractedMediaCannotRequestBIOSInstallation() throws {
        let editor = WindowsSetupOptionsModel()
        editor.isEnabled = true
        editor.updateImages([WindowsSetupImage(index: 1, name: "Fixture", architecture: .amd64)],
                            mediaIdentity: "fixture-a")
        editor.selectedImageIndex = 1
        editor.eraseWindowsTarget = true
        editor.targetDiskIndex = "3"
        editor.targetLayout = .biosMBR
        editor.eraseConfirmation = "ERASE DISK 3"
        #expect(throws: WindowsSetupEditorFailure.biosBootUnavailable) { try editor.makeAnswerFile() }
        editor.updateImages(editor.images, mediaIdentity: "fixture-b")
        #expect(editor.targetLayout == .uefiGPT)
        #expect(!editor.eraseWindowsTarget && editor.targetDiskIndex.isEmpty && editor.eraseConfirmation.isEmpty)
    }

    @Test func mixedArchitecturesRequireSelection() throws {
        let editor = WindowsSetupOptionsModel()
        editor.isEnabled = true
        editor.updateImages([WindowsSetupImage(index: 2, name: "Fixture A", architecture: .amd64),
                             WindowsSetupImage(index: 5, name: "Fixture B", architecture: .arm64)],
                            mediaIdentity: "fixture")
        #expect(throws: WindowsSetupFailure.invalidImage) { try editor.makeAnswerFile() }
        editor.selectedImageIndex = 5
        let answer = try #require(try editor.makeAnswerFile())
        let content = String(decoding: answer.data, as: UTF8.self)
        #expect(content.contains("processorArchitecture=\"arm64\""))
        #expect(!content.contains("<DiskConfiguration>"))
    }
}
