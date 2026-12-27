import DiskDomain
import Foundation
import Testing
@testable import TransferKit

/// Synthetic schema 2 records only. No URLs, descriptors or filesystem jobs.
struct BackupManifestChecks {
    private let job = UUID()
    private let run = UUID(uuidString: "ABCDEF12-3456-4789-ABCD-123456789ABC")!
    private let digest = String(repeating: "b", count: 64)
    private let file = BackupNode(device: 3, inode: 41, kind: BackupNode.regularFile)

    private func header(device: Int32 = 3, marker: String? = nil, markerInode: UInt64 = 5,
                        source: String = "/fixture/Café", sourceCount: Int = 2, jobID: UUID? = nil,
                        volume: String? = "TEST-VOLUME") -> BackupHeader {
        let disk = DiskIdentity(helperEpoch: UUID(), attachmentID: UUID(), generation: 1, bsdName: "fixture-only")
        let mount = MountIdentity(mountID: UUID(), generation: 1, disk: disk, filesystemID: "5:1",
                                  mountPath: "/fixture/output", accessMode: .readWrite, ownerUserID: 501)
        let roots = (0..<sourceCount).map { index in
            BackupSourceRoot(path: index == 0 ? source : "/fixture/source-\(index)",
                             node: BackupNode(device: 2, inode: UInt64(index + 10), kind: BackupNode.directory))
        }
        let identity = volume.map {
            BackupVolumeIdentity(filesystem: .exfat, volumeUUID: $0, partitionUUID: nil, physicalSerial: nil,
                physicalGeometry: DiskGeometry(sizeBytes: 1_048_576, logicalSectorSize: 512, physicalSectorSize: 512),
                partitionExtent: PartitionExtent(startBytes: 512, lengthBytes: 524_288, typeIdentifier: "TEST-DATA"))
        }
        return BackupHeader(jobID: jobID ?? job, destinationPath: "/fixture/output/folder",
            destinationNode: BackupNode(device: device, inode: 3, kind: BackupNode.directory),
            filesystemID: device < 0 ? "old-fixture-fsid" : mount.filesystemID,
            backupNode: BackupNode(device: device, inode: 4, kind: BackupNode.directory),
            sources: roots, mount: mount, volumeIdentity: identity,
            markerSHA256: marker ?? String(repeating: "a", count: 64),
            markerNode: BackupNode(device: device, inode: markerInode, kind: BackupNode.regularFile))
    }

    private func first(_ value: BackupHeader) -> BackupManifestLine {
        .init(schema: 2, header: value, entry: nil)
    }

    private func rebound(_ value: BackupHeader) -> BackupManifestLine {
        .init(schema: 2, header: nil, entry: nil, rebound: value)
    }

    private func version(_ key: String = "source-1/a", at path: String? = nil, sha: String? = nil,
                         node: BackupNode? = nil, bytes: UInt64 = 4) -> BackupManifestLine {
        .init(schema: 2, header: nil, entry: BackupEntry(key: key, destination: path ?? run.uuidString + "/" + key,
            destinationNode: node ?? file, sha256: sha ?? digest, bytes: bytes))
    }

    /// Encode directly so that malformed test records bypass the production writer.
    private func data(_ records: BackupManifestLine...) throws -> Data {
        var result = Data()
        for record in records {
            result.append(try JSONEncoder().encode(record))
            result.append(10)
        }
        return result
    }

    @Test func requiresOneHeaderAndExactlyOnePayloadPerCommittedRecord() throws {
        let value = header()
        let initial = first(value)
        let mixed = BackupManifestLine(schema: 2, header: value, entry: version().entry)
        let ambiguous = BackupManifestLine(schema: 2, header: nil, entry: version().entry, rebound: value)
        let unknown = BackupManifestLine(schema: 3, header: value, entry: nil)
        let empty = BackupManifestLine(schema: 2, header: nil, entry: nil)
        let invalid = try [data(version()), data(rebound(value)), data(initial, initial), data(unknown),
                           data(mixed), data(initial, ambiguous), data(initial, empty), data(initial, mixed)]
        for bytes in invalid {
            #expect(throws: BackupFailure.invalidManifest) { try BackupManifest.decode(bytes) }
        }
        let fresh = try BackupManifest.decode(Data())
        #expect(fresh.header == nil && fresh.committedBytes == 0)
    }

    @Test func onlyAnUncommittedTailAfterAValidPrefixCanBeDiscarded() throws {
        let prefix = try data(first(header()), version())
        var framed = Data([1, 2, 3])
        framed.append(prefix)
        framed.append(contentsOf: [0x7B, 0x22, 0xF0, 0x9F])
        let parsed = try BackupManifest.decode(framed.dropFirst(3))
        #expect(parsed.committedBytes == prefix.count)
        #expect(parsed.previous(for: "source-1/a", sha256: digest, bytes: 4) != nil)
        let suffixes: [Data] = [Data([10]), Data([0xFF, 10, 0x7B]), Data("{}\n{".utf8),
                                Data([0, 0x7B, 0, 0x7D, 10])]
        let invalidInputs = [Data(prefix.prefix(3)), Data([10])] + suffixes.map { prefix + $0 }
        for invalid in invalidInputs {
            #expect(throws: BackupFailure.invalidManifest) { try BackupManifest.decode(invalid) }
        }
        #expect(throws: BackupFailure.manifestTooLarge) {
            try BackupManifest.decode(framed.dropFirst(3), byteLimit: prefix.count)
        }
    }

    @Test func exactSourceIndexAndVersionPathAreMandatory() throws {
        let initial = first(header())
        let prefix = run.uuidString + "/"
        let invalidKeys = ["", "source-1", "source-0/a", "source-01/a", "source-+1/a", "source-3/a",
                           "source-1//a", "source-1/a/../b", "source-1/./a", "source-1/hi\0there",
                           "source-1/" + String(repeating: "a", count: 256)]
        let wrongPaths = ["source-1/a", "/\(prefix)source-1/a", "other/source-1/a",
                          run.uuidString.lowercased() + "/source-1/a", prefix + "source-2/b",
                          prefix + "source-1/A", prefix + "source-1/d/a"]
        for record in invalidKeys.map({ version($0) }) + wrongPaths.map({ version(at: $0) }) {
            let input = try data(initial, record)
            #expect(throws: BackupFailure.invalidManifest) { try BackupManifest.decode(input) }
        }
        let last = try BackupManifest.decode(data(first(header(sourceCount: 32)), version("source-32/a")))
        #expect(last.previous(for: "source-32/a", sha256: digest, bytes: 4) != nil)
    }

    @Test func byteDistinctVersionsAndLeadingCombiningMarksStaySeparate() throws {
        let composed = "source-1/dir/Café", decomposed = "source-1/dir/Cafe\u{301}"
        let combining = "source-2/\u{301}file"
        let other = BackupNode(device: 3, inode: 42, kind: BackupNode.regularFile)
        let initial = first(header())
        let parsed = try BackupManifest.decode(data(initial, version(composed), version(decomposed, node: other),
                                                    version(combining)))
        #expect(parsed.previous(for: composed, sha256: digest, bytes: 4)?.destinationNode == file)
        #expect(parsed.previous(for: decomposed, sha256: digest, bytes: 4)?.destinationNode == other)
        #expect(parsed.previous(for: combining, sha256: digest, bytes: 4) != nil)
        let swapped = try data(initial, version(composed, at: run.uuidString + "/" + decomposed))
        #expect(throws: BackupFailure.invalidManifest) { try BackupManifest.decode(swapped) }
        let base = "source-1/" + String(repeating: String(repeating: "d", count: 255) + "/", count: 3)
        let key = base + String(repeating: "x", count: 1_023 - run.uuidString.utf8.count - 1 - base.utf8.count)
        let exact = try BackupManifest.decode(data(initial, version(key)))
        #expect(exact.previous(for: key, sha256: digest, bytes: 4) != nil)
        let longer = try data(initial, version(key + "x"))
        #expect(throws: BackupFailure.invalidManifest) { try BackupManifest.decode(longer) }
    }

    @Test func hashesRootShapesAndNodeKindsMustMatchTheWriter() throws {
        let initial = first(header())
        for bad in [String(digest.dropLast()), digest + "b", digest.uppercased(), String(repeating: "g", count: 64),
                    String(repeating: "é", count: 64)] {
            for input in try [data(first(header(marker: bad))), data(initial, version(sha: bad))] {
                #expect(throws: BackupFailure.invalidManifest) { try BackupManifest.decode(input) }
            }
        }
        let folder = BackupNode(device: 3, inode: 41, kind: BackupNode.directory)
        let invalid = try [data(first(header(sourceCount: 0))), data(first(header(sourceCount: 33))),
                           data(first(header(source: "../bad"))), data(first(header(source: "/a/../b"))),
                           data(initial, version(node: folder)), data(initial, version(bytes: .max))]
        for input in invalid {
            #expect(throws: BackupFailure.invalidManifest) { try BackupManifest.decode(input) }
        }
    }

    @Test func reconnectRetainsOnlyBoundVersionsAndFileEvidence() throws {
        let original = first(header(device: -123))
        let old = BackupNode(device: -123, inode: file.inode, kind: file.kind)
        let current = header()
        let parsed = try BackupManifest.decode(data(original, version(node: old), rebound(current)))
        #expect(parsed.header == current)
        let prior = try #require(parsed.previous(for: "source-1/a", sha256: digest, bytes: 4))
        #expect(prior.matchesFile(file, size: 4))
        #expect(!prior.matchesFile(file, size: 3))
        #expect(!prior.matchesFile(BackupNode(device: 3, inode: 99, kind: file.kind), size: 4))
        #expect(parsed.previous(for: "source-1/a", sha256: digest, bytes: 5) == nil)
        #expect(parsed.previous(for: "source-1/a", sha256: String(repeating: "c", count: 64), bytes: 4) == nil)
        for replacement in [header(marker: digest), header(markerInode: 77), header(source: "/fixture/Cafe\u{301}"),
                            header(jobID: UUID()), header(volume: nil), header(volume: "OTHER")] {
            let input = try data(original, rebound(replacement))
            #expect(throws: BackupFailure.invalidManifest) { try BackupManifest.decode(input) }
        }
        let unbound = try data(first(header(volume: nil)), rebound(header(volume: nil)))
        #expect(throws: BackupFailure.invalidManifest) { try BackupManifest.decode(unbound) }
    }

    @Test func distinctKeyLimitAllowsAnotherVersionButNeverAnUnreadableNewKey() throws {
        let initial = first(header())
        let next = UUID().uuidString + "/source-1/a"
        let repeated = version(at: next)
        let journal = try BackupManifest.decode(data(initial, version(), repeated), keyLimit: 1)
        #expect(journal.previous(for: "source-1/a", sha256: digest, bytes: 4)?.destination == next)
        try journal.checkCapacity(key: "source-1/a", destination: next, sha256: digest, bytes: 4)
        #expect(throws: BackupFailure.tooManyItems) {
            try journal.checkCapacity(key: "source-1/b", destination: run.uuidString + "/source-1/b", sha256: digest, bytes: 4)
        }
        let extra = try data(initial, version(), version("source-1/b"))
        #expect(throws: BackupFailure.tooManyItems) { try BackupManifest.decode(extra, keyLimit: 1) }
    }

    @Test func finalSyncAndDeliveryMustKeepTheSameJournal() throws {
        let input = try data(first(header()), version())
        let journal = try BackupManifest.decode(input)
        // Only validation and sync can throw. Zero is the successful control.
        for stop in [0, 1, 2, 3, 5] {
            var order: [String] = []
            func checkpoint(_ name: String) throws {
                order.append(name)
                if order.count == stop { throw TransferFailure.receiptUnavailable }
            }
            do {
                try journal.finish(validate: { try checkpoint("validate") },
                                   flush: { try checkpoint("sync") }, notify: { order.append("notify") })
                #expect(stop == 0)
            } catch TransferFailure.receiptUnavailable {
                #expect(stop != 0)
            }
            let steps = ["validate", "sync", "validate", "notify", "validate"]
            #expect(order == Array(steps.prefix(stop == 0 ? steps.count : stop)))
            #expect(journal.committedBytes == input.count)
            #expect(journal.previous(for: "source-1/a", sha256: digest, bytes: 4) != nil)
        }
        #expect(throws: BackupFailure.invalidManifest) {
            try BackupManifest().finish(validate: {}, flush: {}, notify: { Issue.record("Empty journal") })
        }
    }

    @Test func preflightReservesTheLargestNodeAndOnlySuccessfulAppendsAdvanceTheIndex() throws {
        let initial = first(header())
        let largest = version(node: BackupNode(device: .min, inode: .max, kind: BackupNode.regularFile))
        let prefix = try data(initial)
        let total = try data(initial, largest).count
        let path = run.uuidString + "/source-1/a"
        let short = try BackupManifest.decode(prefix, byteLimit: total - 1)
        #expect(throws: BackupFailure.manifestTooLarge) {
            try short.checkCapacity(key: "source-1/a", destination: path, sha256: digest, bytes: 4)
        }
        var exact = try BackupManifest.decode(prefix, byteLimit: total)
        try exact.checkCapacity(key: "source-1/a", destination: path, sha256: digest, bytes: 4)
        #expect(throws: TransferFailure.receiptUnavailable) {
            try exact.append(largest) { _ in throw TransferFailure.receiptUnavailable }
        }
        #expect(exact.committedBytes == prefix.count)
        #expect(exact.previous(for: "source-1/a", sha256: digest, bytes: 4) == nil)
        var persisted = prefix
        try exact.append(largest) { persisted.append($0) }
        #expect(exact.committedBytes == total && persisted.count == total)
        let replayed = try BackupManifest.decode(persisted, byteLimit: total)
        #expect(replayed.previous(for: "source-1/a", sha256: digest, bytes: 4)?.destinationNode.inode == UInt64.max)
    }
}
