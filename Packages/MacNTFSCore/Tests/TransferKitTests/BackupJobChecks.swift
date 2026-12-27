import Foundation
import Testing
@testable import TransferKit

/// Only synthetic URL strings and JSON bytes. No folder is opened or inspected.
struct BackupJobChecks {
    private func job(_ count: Int = 1, id: UUID = UUID()) -> BackupJob {
        BackupJob(id: id, name: "Work", sources: (0..<count).map {
            URL(filePath: "/fixture/source-\($0)", directoryHint: .isDirectory)
        })
    }

    private func expectRejected(_ jobs: [BackupJob]) throws {
        let raw = try JSONEncoder().encode(jobs)
        #expect(throws: BackupFailure.invalidJob) { try BackupJobList.encode(jobs) }
        #expect(throws: BackupFailure.invalidJob) { try BackupJobList.decode(raw) }
    }

    @Test func existingArrayKeepsIDsAndSourceOrder() throws {
        let bytes = Data(#"""
        [{"id":"00000000-0000-0000-0000-000000000002","name":"Work","sources":["file:///fixture/Z/","file:///fixture/A%20%252F/"]},
         {"id":"00000000-0000-0000-0000-000000000001","name":"Work","sources":["file:///fixture/Cafe%CC%81"]}]
        """#.utf8)
        let original = try JSONDecoder().decode([BackupJob].self, from: bytes)
        let jobs = try BackupJobList.decode(bytes)
        #expect(jobs == original)
        #expect(jobs.first?.sources.map(\.absoluteString) == ["file:///fixture/Z/", "file:///fixture/A%20%252F/"])
        let saved = try BackupJobList.encode(jobs)
        #expect(try JSONDecoder().decode([BackupJob].self, from: saved) == original)
        #expect(try BackupJobList.decode(BackupJobList.encode([])).isEmpty)
    }

    @Test func acceptsTheLimitsAndRejectsInvalidListsInBothDirections() throws {
        let full = [job(32)] + (1..<100).map { _ in job() }
        #expect(try BackupJobList.decode(BackupJobList.encode(full)) == full)
        try expectRejected(full + [job()])
        try expectRejected([job(), job(33)])
        try expectRejected([job(0)])
        let first = job()
        try expectRejected([first, job(2, id: first.id)])
    }

    @Test func requiresWorkerCompatibleLocalDirectories() throws {
        for raw in ["relative", "smb://server/share", "s3://example/bucket", "file://server/share", "file:///dev/fixture",
                    "file:///a/../b", "file:///a%2Fb", "file:///a%00b", "file:///a?query", "file:///a#fragment"] {
            let source = try #require(URL(string: raw))
            try expectRejected([BackupJob(name: "Work", sources: [source])])
        }
        // Encoding alone could resolve this relative URL and lose its original base.
        let relative = try #require(URL(string: "child", relativeTo: job().sources.first))
        #expect(throws: BackupFailure.invalidJob) {
            try BackupJobList.encode([BackupJob(name: "Work", sources: [relative])])
        }
    }

    @Test func enforcesOneMiBOnEncodedAndIncomingBytes() throws {
        var item = job()
        item.name = ""
        let overhead = try JSONEncoder().encode([item]).count
        item.name = String(repeating: "x", count: 1_048_576 - overhead)
        let exact = try BackupJobList.encode([item])
        #expect(exact.count == 1_048_576)
        #expect(try BackupJobList.decode(exact) == [item])
        item.name.append("x")
        try expectRejected([item])
        // Valid JSON that would fit if re-encoded must still obey the input size limit.
        var padded = Data("[]".utf8)
        padded.append(Data(repeating: 0x20, count: 1_048_575))
        #expect(throws: BackupFailure.invalidJob) { try BackupJobList.decode(padded) }
    }

    @Test func malformedDataCannotBecomeAnEmptyList() {
        for raw in ["", "null", "{}", "[", "[{}]", #"{"jobs":[]}"#] {
            #expect(throws: BackupFailure.invalidJob) { try BackupJobList.decode(Data(raw.utf8)) }
        }
    }
}
