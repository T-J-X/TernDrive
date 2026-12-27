// Test-only executable. The ordinary app has no path to this admission bypass.
import CryptoKit
import Darwin
import DiskDomain
import Foundation
import Synchronization
@testable import TransferKit

private struct Admission: Decodable {
    let nonce: UUID
    let imageDevice: Int32
    let imageInode: UInt64
    let mountDevice: Int32
    let fixtureRoot: String
    let largeCorpus: Bool
    let blockDescriptorIdentity: BlockDescriptorIdentity?
}

private struct BlockDescriptorIdentity: Decodable {
    let device: Int32
    let inode: UInt64
    let rdev: Int32
}

private struct CaseResult: Encodable {
    let name: String
    let passed: Bool
    let detail: String
    let items: [TransferItemReceipt]
    let cleanupDeferred: [String]
}

private struct ProbeResult: Encodable {
    let filesystemID: String
    let filesystemType: String
    let userID: UInt32
    let observedVolumeName: String
    let volumeNameMatchesRequested: Bool
    let cases: [CaseResult]
    let readback: [String: String]
    let stagedMetadata: [String: String]
    let directoryMetadata: [String: String]
}

private struct CheckFailure: Error, CustomStringConvertible {
    let description: String
}

private func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw CheckFailure(description: message) }
}

private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func fileSHA256(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hash = SHA256()
    while let chunk = try handle.read(upToCount: 4_194_304), !chunk.isEmpty { hash.update(data: chunk) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

@main
private struct OwnedTransferProbe {
    static func main() async throws {
        try require(CommandLine.arguments.count == 2 && getuid() != 0 && getuid() == geteuid(), "Ordinary-user harness only")
        let admissionURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let admission = try JSONDecoder().decode(Admission.self, from: Data(contentsOf: admissionURL))
        let fixture = admissionURL.deletingLastPathComponent()
        let root = fixture.deletingLastPathComponent()
        try require(fixture.path == admission.fixtureRoot && fixture.lastPathComponent.hasPrefix("fixture-")
                    && root.lastPathComponent == "provider-transfer-qualification"
                    && root.deletingLastPathComponent().lastPathComponent == ".build", "Unexpected fixture namespace")
        let fixtureFD = try TransferFS.directory(fixture)
        defer { close(fixtureFD) }
        let fixtureInfo = try TransferFS.info(fixtureFD)
        try require(fixtureInfo.st_uid == getuid() && fixtureInfo.st_mode & 0o077 == 0, "Fixture is not private and owned")
        let image = try TransferFS.info(admission.blockDescriptorIdentity == nil ? 3 : 5)
        try require(image.st_mode & UInt16(S_IFMT) == S_IFREG && image.st_uid == getuid()
                    && image.st_nlink == 1 && image.st_size == (admission.largeCorpus ? 8_589_934_592 : 268_435_456)
                    && image.st_dev == admission.imageDevice && image.st_ino == admission.imageInode,
                    "Inherited descriptor is not the new owned regular image")
        let imageEntry = try TransferFS.entry(fixtureFD, "owned.raw")
        try require(imageEntry.map(FileIdentity.init) == FileIdentity(image), "Owned image pathname changed")
        if let block = admission.blockDescriptorIdentity {
            let observed = try TransferFS.info(3)
            try require(admission.largeCorpus && fcntl(5, F_GETFL) & O_ACCMODE == O_RDONLY
                        && fcntl(3, F_GETFL) & O_ACCMODE == O_RDWR
                        && observed.st_mode & UInt16(S_IFMT) == S_IFBLK
                        && observed.st_dev == block.device && observed.st_ino == block.inode
                        && observed.st_rdev == block.rdev,
                        "Inherited block descriptor differs from the source-associated owned GPT partition")
        }

        let mountURL = fixture.appendingPathComponent("mount")
        let mountFD = try TransferFS.directory(mountURL)
        defer { close(mountFD) }
        let fs = try TransferFS.filesystem(mountFD)
        let filesystem = FilesystemIdentity(fs)
        var sourceBytes = fs.f_mntfromname
        let mountSource = withUnsafeBytes(of: &sourceBytes) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        try require(filesystem.type == "macfuse" && fs.f_flags & UInt32(MNT_RDONLY) == 0
                    && TransferFS.mountPath(fs) == mountURL.path && mountSource == "/dev/fd/3"
                    && TransferFS.info(mountFD).st_dev == admission.mountDevice
                    && admission.mountDevice != image.st_dev, "Owned writable descriptor mount not established")
        let mount = MountIdentity(mountID: admission.nonce, generation: 1,
                                 disk: DiskIdentity(helperEpoch: admission.nonce, attachmentID: admission.nonce,
                                                    generation: 1, bsdName: admission.blockDescriptorIdentity == nil ? "owned-regular-image" : "owned-block-image"),
                                 filesystemID: filesystem.discoveryID, mountPath: mountURL.path,
                                 accessMode: .readWrite, ownerUserID: getuid())
        let registry = TransferMountRegistry()
        func registerMount() throws -> TransferMountRegistration {
            registry.update([mount])
            guard let registration = registry.registration(for: mount) else { throw TransferFailure.identityChanged }
            return registration
        }
        _ = try registerMount()
        let receipts = fixture.appendingPathComponent("receipts")
        var cases: [CaseResult] = []
        var readback: [String: String] = [:]
        let stagedMetadata = Mutex<[String: String]>([:])
        let directoryMetadata = Mutex<[String: String]>([:])
        let volumeName = try mountURL.resourceValues(forKeys: [.volumeNameKey]).volumeName ?? "<unavailable>"
        let publicCoordinator = TransferCoordinator(receiptDirectory: receipts, mountRegistry: registry)
        do {
            _ = try await publicCoordinator.captureDestination(at: mountURL, mount: mount)
            throw CheckFailure(description: "Production NTFS/FUSE gate unexpectedly allowed capture")
        } catch TransferFailure.unqualifiedFilesystem("macfuse") {
            cases.append(.init(name: "production-gate", passed: true, detail: "NTFS/FUSE remains refused", items: [], cleanupDeferred: []))
        }

        let caseNames = ["publication-metadata", "metadata-staging", "late-ask", "late-skip", "late-keepBoth",
                         "cancel-stream", "cancel-after-publication", "revoke-mount", "replace-directory",
                         "invalid-windows-name", "late-casefold", "late-unicode", "replace-source",
                         "replace-temp", "replace-temp-at-link", "replace-final", "replace-temp-cleanup",
                         "revoke-after-link", "cancel-after-link", "casefold-at-link", "casefold-at-publication"]
        for name in caseNames {
            var receipt: TransferReceipt?
            do {
                let registration = try registerMount()
                let sourceDirectory = fixture.appendingPathComponent("source-" + name)
                let destinationDirectory = mountURL.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: false)
                try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: false)
                let filename = name == "invalid-windows-name" ? "trailing-space " : (name == "late-unicode" ? "Café.bin" : "corpus.bin")
                let source = sourceDirectory.appendingPathComponent(filename)
                let payload = Data((0..<2_100_038).map { UInt8(truncatingIfNeeded: $0) })
                try payload.write(to: source, options: .withoutOverwriting)
                let sourceFD = open(source.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
                try require(sourceFD >= 0, "Could not open owned source")
                defer { close(sourceFD) }
                let metadata = Data("owned-transfer-metadata".utf8)
                try require(metadata.withUnsafeBytes { fsetxattr(sourceFD, "user.terndrive", $0.baseAddress, $0.count, 0, 0) } == 0,
                            "Could not create source metadata")
                try require(fchmod(sourceFD, 0o640) == 0, "Could not set source mode")
                var times = [timespec(tv_sec: 1_700_000_000, tv_nsec: 123_456_700), timespec(tv_sec: 1_700_000_000, tv_nsec: 123_456_700)]
                try require(futimens(sourceFD, &times) == 0, "Could not set source timestamp")
                let target = destinationDirectory.appendingPathComponent(filename)
                let lateTarget = destinationDirectory.appendingPathComponent(name == "late-casefold" ? "CORPUS.BIN" : (name == "late-unicode" ? "Cafe\u{301}.bin" : filename))
                let movedDirectory = mountURL.appendingPathComponent(name + "-retained")
                let intervening = Data("intervening writer must survive".utf8)
                let lateCancellationRequested = Mutex(false)
                let coordinator = TransferCoordinator(receiptDirectory: receipts, mountRegistry: registry) { event in
                    if name == "metadata-staging", event.kind == .beforePublication {
                        let partials = try FileManager.default.contentsOfDirectory(at: destinationDirectory, includingPropertiesForKeys: nil)
                        try require(partials.count == 1 && partials[0].lastPathComponent.hasSuffix(".partial"), "Expected one owned staging file")
                        let staged = open(partials[0].path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                        try require(staged >= 0, "Cannot inspect owned staging metadata")
                        defer { close(staged) }
                        let info = try TransferFS.info(staged)
                        var attribute = [UInt8](repeating: 0, count: metadata.count)
                        let count = fgetxattr(staged, "user.terndrive", &attribute, attribute.count, 0, 0)
                        let copiedBytes = try Data(contentsOf: partials[0])
                        stagedMetadata.withLock { value in
                            value = ["sourceMode": "640", "observedMode": String(info.st_mode & 0o777, radix: 8),
                                     "mtimeSeconds": String(info.st_mtimespec.tv_sec), "mtimeNanoseconds": String(info.st_mtimespec.tv_nsec),
                                     "xattrReadBytes": String(count), "sha256": sha256(copiedBytes)]
                        }
                        try require(copiedBytes == payload && count < 0,
                                    "Byte-only NTFS mode unexpectedly copied staging xattrs")
                        try require(info.st_mtimespec.tv_sec == 1_700_000_000 && info.st_mtimespec.tv_nsec == 123_456_700,
                                    "Staged timestamp differs")
                        // Record mount-masked permissions; this test does not claim source-mode preservation.
                        throw TransferFailure.cancelled
                    }
                    if name.hasPrefix("late-"), event.kind == .beforePublication {
                        try intervening.write(to: lateTarget, options: .withoutOverwriting)
                    }
                    if (name == "casefold-at-link" && event.kind == .beforePublicationSystemCall)
                        || (name == "casefold-at-publication" && event.kind == .afterPublication) {
                        try intervening.write(to: destinationDirectory.appendingPathComponent("CORPUS.BIN"), options: .withoutOverwriting)
                    }
                    if name == "replace-source", event.kind == .beforePublication {
                        try FileManager.default.moveItem(at: source, to: sourceDirectory.appendingPathComponent("original"))
                        try intervening.write(to: source, options: .withoutOverwriting)
                    }
                    if (name == "replace-temp" && event.kind == .beforePublication)
                        || (name == "replace-temp-at-link" && event.kind == .beforePublicationSystemCall)
                        || (name == "replace-temp-cleanup" && event.kind == .beforeTemporaryCleanup) {
                        let temporary = try FileManager.default.contentsOfDirectory(at: destinationDirectory, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasSuffix(".partial") }!
                        try FileManager.default.moveItem(at: temporary, to: destinationDirectory.appendingPathComponent("retained-original"))
                        try intervening.write(to: temporary, options: .withoutOverwriting)
                    }
                    if name == "replace-final", event.kind == .afterLink {
                        try FileManager.default.moveItem(at: target, to: destinationDirectory.appendingPathComponent("retained-final"))
                        try intervening.write(to: target, options: .withoutOverwriting)
                    }
                    if name == "revoke-after-link", event.kind == .afterLink { registry.update([]) }
                    if (name == "cancel-after-link" && event.kind == .afterLink)
                        || (name == "cancel-after-publication" && event.kind == .afterPublication) {
                        lateCancellationRequested.withLock { $0 = true }
                        throw TransferFailure.cancelled
                    }
                    if name == "cancel-stream", event.kind == .afterWrite { throw TransferFailure.cancelled }
                    if name == "revoke-mount", event.kind == .afterWrite { registry.update([]) }
                    if name == "replace-directory", event.kind == .afterWrite {
                        try FileManager.default.moveItem(at: destinationDirectory, to: movedDirectory)
                        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: false)
                        try intervening.write(to: destinationDirectory.appendingPathComponent("marker"), options: .withoutOverwriting)
                    }
                }
                let destinationFD = try TransferFS.directory(destinationDirectory)
                defer { close(destinationFD) }
                // No production switch: only this standalone probe constructs the internal destination.
                let captured = TransferDestination(directory: destinationDirectory, registration: registration,
                    policy: .init(windowsCompatibleNames: true), identity: FileIdentity(try TransferFS.info(destinationFD)),
                    filesystem: filesystem, usesNativeCollisionLookup: false,
                    publication: .exclusiveHardLink)
                let conflicts: TransferConflictPolicy = name == "late-keepBoth" ? .keepBoth : (name == "late-skip" ? .skip : .ask)
                receipt = try await coordinator.copy(TransferPlan(sources: [source], destination: captured,
                                                                 conflicts: conflicts, verifyBytes: true))
                let result = receipt!
                try require(try Data(contentsOf: name == "replace-source" ? sourceDirectory.appendingPathComponent("original") : source) == payload, "Source bytes changed")
                let names = try FileManager.default.contentsOfDirectory(atPath: destinationDirectory.path)
                if name.hasPrefix("late-") {
                    try require(try Data(contentsOf: lateTarget) == intervening, "Late publication changed intervening bytes")
                    readback["/\(name)/\(lateTarget.lastPathComponent)"] = sha256(intervening)
                }
                if name == "casefold-at-link" || name == "casefold-at-publication" {
                    try require(result.copiedFiles == 0 && result.failedItems == 1 && result.cleanupDeferred.isEmpty &&
                                result.recentItems.last?.failure == .publicationUncertain(path: filename),
                                "Casefold publication race was falsely successful or left staging behind")
                    try require(try Data(contentsOf: target) == payload && Data(contentsOf: destinationDirectory.appendingPathComponent("CORPUS.BIN")) == intervening, "Casefold race changed either writer's bytes")
                    readback["/\(name)/corpus.bin"] = sha256(payload)
                    readback["/\(name)/CORPUS.BIN"] = sha256(intervening)
                } else if name == "replace-source" {
                    try require(result.copiedFiles == 0 && result.recentItems.last?.failure == .sourceChanged && names.isEmpty, "Source replacement was not rejected")
                } else if name == "replace-temp" || name == "replace-temp-at-link" || name == "replace-temp-cleanup" || name == "replace-final" || name == "revoke-after-link" {
                    let expected: TransferFailure = name == "replace-temp" ? .identityChanged : .publicationUncertain(path: filename)
                    try require(name == "replace-temp-cleanup" ? result.copiedFiles == 1 : (result.copiedFiles == 0 && result.recentItems.last?.failure == expected), "Unsafe or unreported identity change after staging/publication")
                    if name != "replace-final" { try require(result.cleanupDeferred.count == 1, "Missing retained staging receipt") }
                    if name == "replace-temp" { try require(!names.contains(filename), "Replaced temp was published") }
                    for entry in names {
                        let data = try Data(contentsOf: destinationDirectory.appendingPathComponent(entry))
                        try require(data == payload || data == intervening, "Intervening or retained bytes changed")
                        readback["/\(name)/\(entry)"] = sha256(data)
                    }
                } else if name == "cancel-stream" || name == "metadata-staging" {
                    try require(result.cancelled && result.copiedFiles == 0 && result.cleanupDeferred.isEmpty && names.isEmpty,
                                "Stream cancellation did not remove only its staging file")
                } else if name == "revoke-mount" || name == "replace-directory" {
                    try require(result.copiedFiles == 0 && result.recentItems.last?.failure == .identityChanged
                                && result.cleanupDeferred.count == 1, "Identity loss was not deferred safely")
                    let retained = name == "replace-directory" ? movedDirectory : destinationDirectory
                    let partials = try FileManager.default.contentsOfDirectory(atPath: retained.path).filter { $0.hasSuffix(".partial") }
                    try require(partials.count == 1,
                                "Owned staging was not retained after identity loss")
                    let partialBytes = try Data(contentsOf: retained.appendingPathComponent(partials[0]))
                    try require(partialBytes == payload.prefix(1_048_576), "Retained staging bytes differ")
                    readback["/\(retained.lastPathComponent)/\(partials[0])"] = sha256(partialBytes)
                    if name == "replace-directory" {
                        try require(names == ["marker"] && Data(contentsOf: destinationDirectory.appendingPathComponent("marker")) == intervening,
                                    "Replacement directory was modified")
                    }
                } else if name == "invalid-windows-name" {
                    try require(result.copiedFiles == 0 && result.recentItems.last?.failure == .invalidName && names.isEmpty,
                                "Windows-incompatible source name did not fail before staging")
                } else if name == "late-ask" || name == "late-skip" || name == "late-casefold" || name == "late-unicode" {
                    try require(try Data(contentsOf: lateTarget) == intervening && result.copiedFiles == 0
                                && result.recentItems.last?.failure == .conflict && result.cleanupDeferred.isEmpty
                                && names.count == 1, "Late collision did not preserve the intervening writer")
                } else {
                    let publishedName = name == "late-keepBoth" ? "corpus (2).bin" : filename
                    let output = destinationDirectory.appendingPathComponent(publishedName)
                    try require(result.copiedFiles == 1 && result.failedItems == 0 && result.cleanupDeferred.isEmpty,
                                "Publication did not complete: \(result.recentItems.map { String(describing: $0.failure) })")
                    try require(try Data(contentsOf: output) == payload && result.recentItems.first?.sha256 == sha256(payload), "Published bytes/hash differ")
                    try require(!names.contains { $0.hasSuffix(".partial") }, "Staging file remains after publication")
                    if name == "late-keepBoth" { try require(try Data(contentsOf: target) == intervening, "Keep-both replaced the intervening writer") }
                    if name == "cancel-after-publication" || name == "cancel-after-link" {
                        try require(lateCancellationRequested.withLock { $0 }, "Late cancellation hook was not reached")
                        try require(!result.cancelled && result.itemCount == 1 && result.recentItems.first?.outcome == .copied,
                                    "Late cancellation changed the completed file's receipt")
                    }
                    readback["/\(name)/\(publishedName)"] = sha256(payload)
                    if name == "publication-metadata" {
                        let outputFD = open(output.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                        try require(outputFD >= 0, "Could not inspect published metadata")
                        defer { close(outputFD) }
                        var attribute = [UInt8](repeating: 0, count: metadata.count)
                        let got = fgetxattr(outputFD, "user.terndrive", &attribute, attribute.count, 0, 0)
                        let observed = try TransferFS.info(outputFD)
                        let sourceInfo = try TransferFS.info(sourceFD)
                        let warnings = result.recentItems.flatMap(\.warnings)
                        try require((got == metadata.count && Data(attribute) == metadata)
                                    || warnings.contains("Extended attributes and resource forks are not preserved by NTFS hard-link publication."), "Unreported xattr loss")
                        try require(observed.st_mtimespec.tv_sec == sourceInfo.st_mtimespec.tv_sec
                                    && observed.st_mtimespec.tv_nsec == sourceInfo.st_mtimespec.tv_nsec
                                    || warnings.contains("Timestamps could not be preserved."), "Unreported timestamp change")
                        try require(observed.st_mode & 0o777 == sourceInfo.st_mode & 0o777
                                    || warnings.contains("File mode could not be preserved."), "Unreported mode change")
                    }
                }
                cases.append(.init(name: name, passed: true, detail: "Owned-image assertions passed", items: result.recentItems, cleanupDeferred: result.cleanupDeferred))
            } catch {
                cases.append(.init(name: name, passed: false, detail: String(describing: error),
                                   items: receipt?.recentItems ?? [], cleanupDeferred: receipt?.cleanupDeferred ?? []))
            }
        }
        do {
            let name = "directory-metadata"
            let registration = try registerMount()
            let controls = mountURL.appendingPathComponent("directory-metadata-controls")
            try FileManager.default.createDirectory(at: controls, withIntermediateDirectories: false)
            let controlSidecar = controls.appendingPathComponent("._manual")
            let controlForeign = Data("existing metadata-shaped name must survive".utf8)
            try controlForeign.write(to: controlSidecar, options: .withoutOverwriting)
            let controlParent = try TransferFS.directory(controls)
            defer { close(controlParent) }
            try require(mkdirat(controlParent, "manual", 0o700) == 0, "Control mkdir failed")
            var controlBytes = try Data(contentsOf: controlSidecar)
            directoryMetadata.withLock { $0["controlAfterMkdir"] = sha256(controlBytes) }
            let controlDirectory = openat(controlParent, "manual", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            try require(controlDirectory >= 0, "Control directory open failed")
            defer { close(controlDirectory) }
            controlBytes = try Data(contentsOf: controlSidecar)
            directoryMetadata.withLock { $0["controlAfterDirectoryOpen"] = sha256(controlBytes) }
            let controlChild = openat(controlDirectory, "child", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            try require(controlChild >= 0, "Control child open failed")
            close(controlChild)
            controlBytes = try Data(contentsOf: controlSidecar)
            directoryMetadata.withLock { $0["controlAfterChildCreate"] = sha256(controlBytes) }
            let source = fixture.appendingPathComponent("source-" + name)
            let folder = source.appendingPathComponent("folder")
            let output = mountURL.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
            let payload = Data("directory child bytes".utf8)
            try payload.write(to: folder.appendingPathComponent("child.txt"), options: .withoutOverwriting)
            let foreign = Data("existing metadata-shaped name must survive".utf8)
            let sidecar = output.appendingPathComponent("._folder")
            try foreign.write(to: sidecar, options: .withoutOverwriting)
            directoryMetadata.withLock { $0["expectedForeignSHA256"] = sha256(foreign) }
            let initialSidecar = try Data(contentsOf: sidecar)
            directoryMetadata.withLock { $0["immediatelyAfterCreation"] = sha256(initialSidecar) }
            let sourceFD = try TransferFS.directory(folder)
            defer { close(sourceFD) }
            let attribute = Data("source folder metadata".utf8)
            try require(attribute.withUnsafeBytes {
                fsetxattr(sourceFD, "user.terndrive.directory", $0.baseAddress, $0.count, 0, 0)
            } == 0, "Cannot create source directory metadata")
            let outputFD = try TransferFS.directory(output)
            defer { close(outputFD) }
            let destination = TransferDestination(directory: output, registration: registration,
                policy: .init(windowsCompatibleNames: true), identity: FileIdentity(try TransferFS.info(outputFD)),
                filesystem: filesystem, usesNativeCollisionLookup: false, publication: .exclusiveHardLink)
            let coordinator = TransferCoordinator(receiptDirectory: receipts, mountRegistry: registry) { event in
                let observed = try Data(contentsOf: sidecar)
                directoryMetadata.withLock { $0[String(describing: event.kind)] = sha256(observed) }
            }
            let result = try await coordinator.copy(.init(sources: [folder], destination: destination, verifyBytes: true))
            try require(result.copiedFiles == 1 && result.failedItems == 0 && result.cleanupDeferred.isEmpty,
                        "Directory copy did not complete")
            let copied = output.appendingPathComponent("folder")
            let copiedFD = try TransferFS.directory(copied)
            defer { close(copiedFD) }
            let beforeAttributeRead = try Data(contentsOf: sidecar)
            directoryMetadata.withLock { $0["afterCopyBeforeAttributeRead"] = sha256(beforeAttributeRead) }
            try require(fgetxattr(copiedFD, "user.terndrive.directory", nil, 0, 0, 0) < 0,
                        "NTFS directory metadata was unexpectedly copied")
            let afterAttributeRead = try Data(contentsOf: sidecar)
            directoryMetadata.withLock { $0["afterAttributeRead"] = sha256(afterAttributeRead) }
            try require(result.recentItems.contains {
                $0.relativePath == "folder" && $0.warnings.contains(
                    "Extended attributes and resource forks are not preserved by NTFS hard-link publication.")
            }, "Directory metadata omission was not reported")
            try require(try Data(contentsOf: copied.appendingPathComponent("child.txt")) == payload
                        && Data(contentsOf: sidecar) == foreign, "Directory bytes or foreign sidecar changed")
            // Foundation filters AppleDouble-shaped entries on this native-xattr volume.
            // Enumerate the actual namespace through the same descriptor API as TransferKit.
            var outputNames: [String] = []
            var childNames: [String] = []
            try TransferFS.eachName(outputFD) { outputNames.append($0) }
            try TransferFS.eachName(copiedFD) { childNames.append($0) }
            outputNames.sort()
            childNames.sort()
            try require(outputNames == ["._folder", "folder"] && childNames == ["child.txt"],
                        "Unexpected NTFS directory metadata files: parent=\(outputNames), children=\(childNames)")
            readback["/\(name)/folder/child.txt"] = sha256(payload)
            readback["/\(name)/._folder"] = sha256(foreign)
            readback["/directory-metadata-controls/._manual"] = sha256(controlForeign)
            cases.append(.init(name: name, passed: true, detail: "Directory attributes omitted; foreign AppleDouble-shaped name preserved",
                               items: result.recentItems, cleanupDeferred: result.cleanupDeferred))
        } catch {
            cases.append(.init(name: "directory-metadata", passed: false, detail: String(describing: error),
                               items: [], cleanupDeferred: []))
        }
        if admission.largeCorpus {
            for large in [true, false] {
                let name = large ? "large-file" : "many-files"
                var receipt: TransferReceipt?
                do {
                    let registration = try registerMount()
                    let input = fixture.appendingPathComponent("source-" + name)
                    let output = mountURL.appendingPathComponent(name)
                    try FileManager.default.createDirectory(at: input, withIntermediateDirectories: false)
                    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
                    var sources: [URL] = []
                    for index in 0..<(large ? 1 : 256) {
                        let file = input.appendingPathComponent(large ? "beyond-four-gib.bin" : String(format: "item-%03d.bin", index))
                        let fd = open(file.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                        try require(fd >= 0, "Cannot exclusively create corpus source")
                        let size: Int64 = large ? 4_294_971_393 : Int64(1_024 + index)
                        let bytes = [UInt8](repeating: UInt8(truncatingIfNeeded: index + 1), count: 1_024)
                        let okay = ftruncate(fd, size) == 0 && pwrite(fd, bytes, bytes.count, 0) == bytes.count
                            && pwrite(fd, bytes, bytes.count, size - Int64(bytes.count)) == bytes.count && fsync(fd) == 0
                        close(fd)
                        try require(okay, "Cannot populate bounded owned corpus")
                        sources.append(file)
                    }
                    let outputFD = try TransferFS.directory(output)
                    defer { close(outputFD) }
                    let destination = TransferDestination(directory: output, registration: registration,
                        policy: .init(windowsCompatibleNames: true), identity: FileIdentity(try TransferFS.info(outputFD)),
                        filesystem: filesystem, usesNativeCollisionLookup: false, publication: .exclusiveHardLink)
                    let coordinator = TransferCoordinator(receiptDirectory: receipts, mountRegistry: registry)
                    receipt = try await coordinator.copy(.init(sources: sources, destination: destination, verifyBytes: true))
                    let result = receipt!
                    try require(result.copiedFiles == sources.count && result.failedItems == 0 && result.cleanupDeferred.isEmpty,
                                "Corpus publication incomplete")
                    let names = try FileManager.default.contentsOfDirectory(atPath: output.path)
                    try require(names.count == sources.count && !names.contains { $0.hasSuffix(".partial") }, "Corpus has missing or staging files")
                    for source in sources {
                        let expected = try fileSHA256(source)
                        let actual = try fileSHA256(output.appendingPathComponent(source.lastPathComponent))
                        try require(actual == expected, "Corpus source/destination hash differs")
                        readback["/\(name)/\(source.lastPathComponent)"] = expected
                    }
                    cases.append(.init(name: name, passed: true, detail: "\(result.copiedFiles) files; \(result.bytesCopied) bytes independently hashed", items: result.recentItems, cleanupDeferred: result.cleanupDeferred))
                } catch {
                    cases.append(.init(name: name, passed: false, detail: String(describing: error), items: receipt?.recentItems ?? [], cleanupDeferred: receipt?.cleanupDeferred ?? []))
                }
            }
        }
        let result = ProbeResult(filesystemID: filesystem.discoveryID, filesystemType: filesystem.type,
                                 userID: getuid(), observedVolumeName: volumeName, volumeNameMatchesRequested: volumeName == "Transfer Café",
                                 cases: cases, readback: readback,
                                 stagedMetadata: stagedMetadata.withLock { $0 },
                                 directoryMetadata: directoryMetadata.withLock { $0 })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(result).write(to: fixture.appendingPathComponent("transfer-result.json"), options: .withoutOverwriting)
        print("Transfer probe: \(cases.filter(\.passed).count)/\(cases.count) cases passed; generic FUSE gate remains denied.")
        if cases.contains(where: { !$0.passed }) { exit(1) }
    }
}
