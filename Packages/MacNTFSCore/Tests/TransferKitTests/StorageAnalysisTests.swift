import Darwin
import Foundation
import Synchronization
import Testing
@testable import TransferKit

private final class AnalysisFixture {
    let directory: URL
    init() throws {
        guard let canonical = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw TransferFailure.invalidPath }
        defer { free(canonical) }
        directory = URL(fileURLWithPath: String(cString: canonical)).appendingPathComponent("TernDrive-analysis-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
    func file(_ name: String, bytes: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(bytes.utf8).write(to: url)
        return url
    }
    func options(includeHidden: Bool = false, limit: Int = 100_000) -> StorageAnalysisOptions {
        StorageAnalysisOptions(roots: [directory], includeHidden: includeHidden, maximumEntries: limit)
    }
}

struct StorageAnalysisTests {
    @Test(arguments: ["/", "/./", "/././"])
    func `Filesystem root spellings are rejected before traversal`(path: String) async throws {
        let report = try await StorageAnalysisService().analyze(StorageAnalysisOptions(
            roots: [URL(fileURLWithPath: path)], findDuplicates: false, maximumEntries: 1))
        #expect(report.partial && report.issueCount == 1)
        #expect(report.examinedEntries == 0 && report.fileCount == 0 && report.roots.isEmpty)
        #expect(report.issues.first?.message == String(describing: StorageAnalysisFailure.rootFilesystemNotAllowed))
    }

    @Test func `Duplicates require equal bytes and different file identities`() async throws {
        let fixture = try AnalysisFixture()
        _ = try fixture.file("one", bytes: "abcd")
        _ = try fixture.file("two", bytes: "abcd")
        _ = try fixture.file("same-size-different", bytes: "efgh")
        _ = try fixture.file("larger", bytes: "a much bigger file")
        let report = try await StorageAnalysisService().analyze(fixture.options())
        #expect(!report.partial)
        #expect(report.fileCount == 4)
        #expect(report.duplicateGroups.count == 1)
        #expect(report.duplicateGroups[0].files.count == 2)
        #expect(Set(report.duplicateGroups[0].files.map { $0.url.lastPathComponent }) == ["one", "two"])
        #expect(report.largestFiles.first?.url.lastPathComponent == "larger")
    }

    @Test func `Hardlink aliases count once and symlink loops are not traversed`() async throws {
        let fixture = try AnalysisFixture()
        let first = try fixture.file("original", bytes: "content")
        try FileManager.default.linkItem(at: first, to: fixture.directory.appendingPathComponent("hardlink"))
        _ = try fixture.file("separate-copy", bytes: "content")
        try FileManager.default.createSymbolicLink(at: fixture.directory.appendingPathComponent("loop"), withDestinationURL: fixture.directory)
        let report = try await StorageAnalysisService().analyze(fixture.options())
        #expect(report.fileCount == 2)
        #expect(report.totalBytes == 14)
        #expect(report.skippedHardLinks == 1 && report.skippedSymbolicLinks == 1)
        #expect(report.duplicateGroups.first?.files.count == 2)
    }

    @Test(arguments: [false, true])
    func `Overlapping roots are combined without duplicate counting`(childFirst: Bool) async throws {
        let fixture = try AnalysisFixture()
        let child = fixture.directory.appendingPathComponent("child")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
        _ = try fixture.file("child/data", bytes: "once")
        let roots = childFirst ? [child, fixture.directory] : [fixture.directory, child]
        let report = try await StorageAnalysisService().analyze(StorageAnalysisOptions(roots: roots))
        #expect(report.fileCount == 1 && report.totalBytes == 4)
        #expect(report.overlappingRoots == 1 && report.roots == [fixture.directory])
    }

    @Test func `Hidden entries obey the explicit scan option`() async throws {
        let fixture = try AnalysisFixture()
        _ = try fixture.file("visible", bytes: "a")
        _ = try fixture.file(".hidden", bytes: "a")
        let excluded = try await StorageAnalysisService().analyze(fixture.options())
        let included = try await StorageAnalysisService().analyze(fixture.options(includeHidden: true))
        #expect(excluded.fileCount == 1 && excluded.duplicateGroups.isEmpty)
        #expect(included.fileCount == 2 && included.duplicateGroups.count == 1)
    }

    @Test(arguments: [true, false])
    func explicitlySelectedFolderBehindAHiddenAncestorIsStillMeasured(childFirst: Bool) async throws {
        let fixture = try AnalysisFixture()
        let child = fixture.directory.appendingPathComponent(".hidden/selected", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        _ = try fixture.file(".hidden/selected/file", bytes: "visible")
        _ = try fixture.file(".hidden/excluded", bytes: "private")
        let roots = childFirst ? [child, fixture.directory] : [fixture.directory, child]
        let report = try await StorageAnalysisService().analyze(.init(roots: roots, findDuplicates: false))
        #expect(!report.partial && report.fileCount == 1 && report.totalBytes == 7)
        #expect(report.roots == [fixture.directory, child] && report.overlappingRoots == 0)
        #expect(report.largestFiles.first?.rootURL == child && report.examinedEntries == 2)
        #expect(report.duplicateReview.status == .notRequested && report.duplicateReview.confirmedGroups == nil)
    }

    @Test func filteredNamesCannotBypassTheScanLimit() async throws {
        let fixture = try AnalysisFixture()
        _ = try fixture.file(".one", bytes: "hidden")
        _ = try fixture.file(".two", bytes: "hidden")
        let report = try await StorageAnalysisService().analyze(fixture.options(limit: 1))
        #expect(report.partial && report.reachedEntryLimit && report.examinedEntries == 1)
        #expect(report.fileCount == 0 && report.duplicateReview.confirmedGroups == nil)
    }

    @Test func finderRevalidationRefusesAFIFOInPlaceOfAMeasuredFile() async throws {
        let fixture = try AnalysisFixture()
        let source = try fixture.file("result", bytes: "review")
        let service = StorageAnalysisService()
        let report = try await service.analyze(fixture.options())
        let file = try #require(report.largestFiles.first)
        try FileManager.default.moveItem(at: source, to: fixture.directory.appendingPathComponent("retained"))
        try #require(mkfifo(source.path, 0o600) == 0)
        await #expect(throws: StorageAnalysisFailure.sourceChanged) { try await service.validatedURL(for: file) }
    }

    @Test func `Changed file after hashing cannot become a confirmed duplicate`() async throws {
        let fixture = try AnalysisFixture()
        let source = try fixture.file("one", bytes: "same")
        _ = try fixture.file("two", bytes: "same")
        let service = StorageAnalysisService { event in
            if event.kind == .afterHash && event.url == source { try Data("edit".utf8).write(to: source) }
        }
        let report = try await service.analyze(fixture.options())
        #expect(report.partial && report.issueCount > 0)
        #expect(report.duplicateGroups.isEmpty)
    }

    @Test func `A mutation before exact byte comparison refuses the group`() async throws {
        let fixture = try AnalysisFixture()
        _ = try fixture.file("one", bytes: "same")
        _ = try fixture.file("two", bytes: "same")
        let service = StorageAnalysisService { event in
            if event.kind == .beforeCompare { try Data("edit".utf8).write(to: event.url) }
        }
        let report = try await service.analyze(fixture.options())
        #expect(report.partial && report.duplicateGroups.isEmpty)
    }

    @Test func `Entry limits return bounded clearly partial results`() async throws {
        let fixture = try AnalysisFixture()
        for name in ["one", "two", "three"] { _ = try fixture.file(name, bytes: "data") }
        let report = try await StorageAnalysisService().analyze(fixture.options(limit: 2))
        #expect(report.partial && report.reachedEntryLimit)
        #expect(report.examinedEntries == 2 && report.fileCount == 2)
        #expect(report.duplicateGroups.isEmpty)
    }

    @Test func `Cancellation during hashing returns the already measured partial scan`() async throws {
        let fixture = try AnalysisFixture()
        _ = try fixture.file("one", bytes: "same")
        _ = try fixture.file("two", bytes: "same")
        let service = StorageAnalysisService { event in
            if event.kind == .beforeHash { throw TransferFailure.cancelled }
        }
        let report = try await service.analyze(fixture.options())
        #expect(report.cancelled && report.partial && report.fileCount == 2)
        #expect(report.duplicateGroups.isEmpty)
    }

    @Test func `Finder validation refuses a replaced result and follows no symlink`() async throws {
        let fixture = try AnalysisFixture()
        let source = try fixture.file("one", bytes: "data")
        let service = StorageAnalysisService()
        let report = try await service.analyze(fixture.options())
        let file = try #require(report.largestFiles.first)
        let moved = fixture.directory.appendingPathComponent("preserved")
        try FileManager.default.moveItem(at: source, to: moved)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: moved)
        await #expect(throws: (any Error).self) { try await service.validatedURL(for: file) }
        #expect(try String(contentsOf: moved, encoding: .utf8) == "data")
    }

    @Test func `Stale filesystem identity refuses the retained analysis result`() async throws {
        let fixture = try AnalysisFixture()
        _ = try fixture.file("one", bytes: "data")
        let service = StorageAnalysisService()
        let report = try await service.analyze(fixture.options())
        let item = try #require(report.largestFiles.first)
        var fake = statfs()
        fake.f_fsid.val = (-1, -2)
        let stale = StorageFile(url: item.url, bytes: item.bytes, allocatedBytes: item.allocatedBytes,
                                fingerprint: item.fingerprint, rootURL: item.rootURL, rootNode: item.rootNode,
                                filesystem: FilesystemIdentity(fake))
        await #expect(throws: StorageAnalysisFailure.sourceChanged) { try await service.validatedURL(for: stale) }
    }

    @Test func `Unreadable folders are reported and never silently considered complete`() async throws {
        let fixture = try AnalysisFixture()
        let blocked = fixture.directory.appendingPathComponent("unreadable")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        _ = try fixture.file("unreadable/data", bytes: "protected")
        #expect(chmod(blocked.path, 0) == 0)
        defer { chmod(blocked.path, 0o700) }
        let report = try await StorageAnalysisService().analyze(fixture.options())
        #expect(report.partial && report.issueCount > 0 && report.fileCount == 0)
    }

    @Test func `Replacing the selected root during hashing cannot redirect reads`() async throws {
        let fixture = try AnalysisFixture()
        let selected = fixture.directory.appendingPathComponent("selected")
        let preserved = fixture.directory.appendingPathComponent("preserved")
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
        _ = try fixture.file("selected/one", bytes: "same")
        _ = try fixture.file("selected/two", bytes: "same")
        let changed = Mutex(false)
        let service = StorageAnalysisService { event in
            if event.kind == .beforeHash, changed.withLock({ state in
                if state { return false }; state = true; return true
            }) {
                try FileManager.default.moveItem(at: selected, to: preserved)
                try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
                try Data("replacement".utf8).write(to: selected.appendingPathComponent("one"))
            }
        }
        let report = try await service.analyze(StorageAnalysisOptions(roots: [selected]))
        #expect(report.partial && report.duplicateGroups.isEmpty)
        #expect(try String(contentsOf: preserved.appendingPathComponent("one"), encoding: .utf8) == "same")
    }
}
