import Darwin
import DiskDomain
import Foundation
import Synchronization
import TransferKit

struct ResourceSnapshot: Codable, Sendable {
    let monotonicNanoseconds: UInt64
    let userCPUMicroseconds: UInt64?
    let systemCPUMicroseconds: UInt64?
    let currentResidentBytes: UInt64?
    let sampledOpenDescriptors: Int?
    let missing: [String]

    static func sample() -> ResourceSnapshot {
        var missing: [String] = []
        var usage = rusage()
        let hasCPU = getrusage(RUSAGE_SELF, &usage) == 0
        if !hasCPU { missing.append("getrusage_self_unavailable") }
        var task = proc_taskinfo()
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let hasRSS = proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize
        if !hasRSS { missing.append("proc_pidtaskinfo_current_rss_unavailable") }
        let needed = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
        var descriptorCount: Int?
        let stride = MemoryLayout<proc_fdinfo>.stride
        if needed >= 0 && needed <= 4_096 * stride {
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
            let capacity = descriptors.count * stride
            let returned = descriptors.withUnsafeMutableBytes {
                proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
            }
            if returned >= 0 && returned < capacity && Int(returned) % stride == 0 {
                descriptorCount = Int(returned) / stride
            }
        }
        if descriptorCount == nil { missing.append("own_fd_sample_unavailable_or_over4096_bound") }
        return .init(monotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                     userCPUMicroseconds: hasCPU ? UInt64(usage.ru_utime.tv_sec) * 1_000_000 + UInt64(usage.ru_utime.tv_usec) : nil,
                     systemCPUMicroseconds: hasCPU ? UInt64(usage.ru_stime.tv_sec) * 1_000_000 + UInt64(usage.ru_stime.tv_usec) : nil,
                     currentResidentBytes: hasRSS ? task.pti_resident_size : nil,
                     sampledOpenDescriptors: descriptorCount, missing: missing)
    }
}

struct ProgressCounts: Codable, Sendable {
    var callbacks = 0
    var phases: [String: Int] = Dictionary(uniqueKeysWithValues: ["enumerating", "copying", "verifying", "finalizing"].map { ($0, 0) })
    var wrongJobCallbacks = 0
    var maximumConfirmedFileProgress = 0
    var maximumAttemptByteProgress: UInt64 = 0

    mutating func observe(_ progress: TransferProgress, jobID: UUID) {
        callbacks += 1
        phases[progress.phase.rawValue, default: 0] += 1
        if progress.jobID != jobID { wrongJobCallbacks += 1 }
        maximumConfirmedFileProgress = max(maximumConfirmedFileProgress, progress.completedFiles)
        maximumAttemptByteProgress = max(maximumAttemptByteProgress, progress.bytesCopied)
    }
}

struct ReadbackProof: Codable, Sendable {
    let prepared: FileProof
    let sourceAfter: FileProof
    let destination: FileProof
}

struct ValidatedOutput: Sendable {
    let readback: [ReadbackProof]
    let confirmedPublishedBytes: UInt64
    let journalSHA256: String
    let journalRecords: Int
    let workerVerifiedRecords: Int
    let metadataWarningOccurrences: Int
    let cleanup: [CleanupEntry]
}

struct CopyProofCase: Codable, Sendable {
    let workload: String
    let verificationEnabled: Bool
    let pair: Int
    let caseOrdinal: Int
    let jobID: UUID
    let fixtureRoot: String
    let fixtureIdentity: FixtureIdentity
    let filesystem: FilesystemFacts
    let allocationAvailableBytes: UInt64
    let allocationFootprintBytes: UInt64
    let retainedEvidenceBytes: UInt64
    let elapsedNanoseconds: UInt64
    let confirmedPublishedFiles: Int
    let confirmedPublishedBytes: UInt64
    let confirmedBytesPerSecond: Double
    let confirmedFilesPerSecond: Double
    let receiptRetainedItems: Int
    let bytesWrittenDuringCopyAttempts: UInt64
    let journalRecords: Int
    let journalSHA256: String
    let workerVerifiedRecords: Int
    let metadataWarningOccurrences: Int
    let progress: ProgressCounts
    let resourcesBefore: ResourceSnapshot
    let resourcesAfter: ResourceSnapshot
    var allFileHashes: [ReadbackProof]
    let coordinatorActiveAfterReceipt: Bool
    let registryRevoked: Bool
    var evidenceDurableBeforeCleanup: Bool
    var exactOwnedRootRemoved: Bool
}

struct SmallProofReport: Encodable, Sendable {
    let schema = 1
    let mode: ProofMode
    let scope: String
    let registry = "isolated_fixture_registry_real_FSID_mount_facts_synthetic_disk_identity_not_helper_authority"
    let timing = "monotonic_copy_call_through_return_including_scheduling_metadata_publication_journal_flush_callbacks; preparation_and_independent_hashes_excluded"
    let resourceProvenance = "getrusage(RUSAGE_SELF)_cumulative_process_CPU; proc_pidinfo(PROC_PIDTASKINFO)_instant_resident_bytes; bounded_own_PROC_PIDLISTFDS_instant_count; not_worker_only_or_per_run_peaks"
    let cache = "fresh_files_not_cache_cold; no_purge_or_cache_eviction; power_thermal_contention_not_sampled_or_controlled; no_peaks_p95_UI_responsiveness_or_bottleneck_inference"
    let metadata = "byte_equality_only; metadata_omissions_counted_no_full_metadata_or_hardware_persistence_proof"
    let uid: UInt32
    let allocationProvenance = "allocation_time_fstatfs; three_times_next_corpus_plus_mode_journal_and_evidence_reserve; measured_current_candidate_tree_allocated_blocks_nofollow; plus_build_reserve_and_5GiB"
    let optimizedBuildReserveBytes = PrivateFixture.buildReserveBytes
    let minimumHeadroomBytes = PrivateFixture.headroomBytes
    let safetyChecks: [String]
    let before: ResourceSnapshot
    let after: ResourceSnapshot
    let cases: [CopyProofCase]
    let summaries: [BaselineSummary]
}

struct VerifiedCaseEvent: Encodable, Sendable {
    let event = "verified_before_cleanup"
    let value: CopyProofCase
}

struct SettledCaseEvent: Encodable, Sendable {
    let event = "settled_after_cleanup"
    let priorVerifiedEventSHA256: String
    let value: CopyProofCase
}

struct CaseCounters: Codable, Sendable {
    var allocations = 0
    var copyCalls = 0
    var handleClosePairs = 0
    var removedRoots = 0
    var verifiedEventsPublished = 0
    var settlementEventsPublished = 0
    var fixtureRoot: String?
    var fixtureIdentity: FixtureIdentity?
    var rootDescriptor: Int32?
    var parentDescriptor: Int32?
    var verifiedEventSHA256: String?
    var safetyChecks: [String] = []
    var confirmedPublishedFiles = 0
    var confirmedPublishedBytes: UInt64 = 0
    var journalSHA256: String?
    var readback: [ReadbackProof] = []
}

final class CaseCounterOwner: Sendable {
    let value = Mutex(CaseCounters())
}

struct SettlementGuardReport: Encodable, Sendable {
    let schema = 1
    let kind = "owned_settlement_boundary_guard"
    let mode: ProofMode
    let scope = "ONE_4KiB_REAL_NATIVE_FIXTURE_SIMULATED_OUTPUT_BOUNDARY_FAILURE_NOT_REAL_FILESYSTEM_FAULT"
    let result = "PASS_EXPECTED_FAILURE_NO_NEXT_ALLOCATION"
    let counters: CaseCounters
    let rootRetained: Bool
    let rootRemoved: Bool
    let failureDisposition: String
    let originalHandlesClosedOnce: Bool
    let safetyChecks: [String]
}

struct BaselineSummary: Codable, Sendable {
    let workload: String
    let verificationEnabled: Bool
    let samples: Int
    let elapsedSecondsMedian: Double
    let elapsedSecondsMinimum: Double
    let elapsedSecondsMaximum: Double
    let confirmedBytesPerSecondMedian: Double
    let confirmedBytesPerSecondMinimum: Double
    let confirmedBytesPerSecondMaximum: Double
    let confirmedFilesPerSecondMedian: Double
    let confirmedFilesPerSecondMinimum: Double
    let confirmedFilesPerSecondMaximum: Double

    static func make(_ cases: [CopyProofCase], mode: ProofMode) throws -> [BaselineSummary] {
        var summaries: [BaselineSummary] = []
        for workload in mode.workloads {
            for verify in [false, true] {
                let samples = cases.filter { $0.workload == workload.name && $0.verificationEnabled == verify }
                try requireProof(samples.count == mode.repetitions, "incomplete baseline group")
                let elapsed = samples.map { Double($0.elapsedNanoseconds) / 1_000_000_000 }.sorted()
                let bytes = samples.map(\.confirmedBytesPerSecond).sorted()
                let files = samples.map(\.confirmedFilesPerSecond).sorted()
                let middle = samples.count / 2
                summaries.append(.init(workload: workload.name, verificationEnabled: verify, samples: samples.count,
                    elapsedSecondsMedian: elapsed[middle], elapsedSecondsMinimum: elapsed[0], elapsedSecondsMaximum: elapsed.last!,
                    confirmedBytesPerSecondMedian: bytes[middle], confirmedBytesPerSecondMinimum: bytes[0], confirmedBytesPerSecondMaximum: bytes.last!,
                    confirmedFilesPerSecondMedian: files[middle], confirmedFilesPerSecondMinimum: files[0], confirmedFilesPerSecondMaximum: files.last!))
            }
        }
        return summaries
    }
}

extension PrivateFixture {
    static func readJournal(_ parent: Int32, _ name: String, expected: FileProof,
                            mode: ProofMode = .smallProof, beforeOpen: (() throws -> Void)? = nil) throws -> Data {
        let (descriptor, opened) = try openRegular(parent, name, mode: mode, beforeOpen: beforeOpen)
        defer { close(descriptor) }
        try requireProof(FixtureIdentity(opened) == expected.identity && opened.st_size == expected.bytes
                         && expected.bytes <= mode.maximumJournalBytes, "journal request/file identity or size changed")
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw ProofFailure.system("journal read", errno) }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
            try requireProof(data.count <= mode.maximumJournalBytes, "journal grew beyond bound")
        }
        try requireProof(data.count == expected.bytes && data.last == 10 && digest(data) == expected.sha256,
                         "torn/changed journal is not complete bound evidence")
        try requireProof(FixtureIdentity(try info(descriptor)) == expected.identity
                         && FixtureIdentity(try entry(parent, name)) == expected.identity, "journal descriptor/path replaced")
        return data
    }

    func fifoBeforeOpenCheck(journal: Bool) throws -> String {
        let source = try child("source")
        defer { close(source) }
        let name = journal ? "fixture-before-open-journal.jsonl" : "fixture-before-open-hash.bin"
        let held = name + ".held-regular"
        let descriptor = openat(source, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw ProofFailure.system("own FIFO fault regular create", errno) }
        do {
            try Self.writeAll(descriptor, Array("FAKE fixture regular input\n".utf8))
            guard fsync(descriptor) == 0 else { throw ProofFailure.system("own FIFO fault regular flush", errno) }
            close(descriptor)
        } catch { close(descriptor); throw error }
        let original = try Self.hash(source, name)
        var fifoIdentity: FixtureIdentity?
        let replace: () throws -> Void = {
            try requireProof(FixtureIdentity(try Self.entry(source, name)) == original.identity, "fault original identity changed")
            guard renameat(source, name, source, held) == 0 else { throw ProofFailure.system("own fault regular retain", errno) }
            guard mkfifoat(source, name, 0o600) == 0 else { throw ProofFailure.system("own fault FIFO create", errno) }
            fifoIdentity = FixtureIdentity(try Self.entry(source, name))
        }
        do {
            if journal { _ = try Self.readJournal(source, name, expected: original, beforeOpen: replace) }
            else { _ = try Self.hash(source, name, beforeOpen: replace) }
            throw ProofFailure.refused("before-open FIFO unexpectedly admitted")
        } catch ProofFailure.refused(let reason) {
            try requireProof(reason == "nonregular/unowned/linked/oversize private input", "opened FIFO was not refused by FD regular guard")
        }
        try requireProof(fifoIdentity?.kind == UInt16(S_IFIFO)
                         && FixtureIdentity(try Self.entry(source, name)) == fifoIdentity
                         && FixtureIdentity(try Self.entry(source, held)) == original.identity, "own fault restoration binding changed; preserve")
        guard unlinkat(source, name, 0) == 0 && renameat(source, held, source, name) == 0 else {
            throw ProofFailure.system("own FIFO fault restoration", errno)
        }
        let restored = try Self.hash(source, name)
        try requireProof(restored.identity == original.identity && restored.sha256 == original.sha256, "own regular restoration not confirmed")
        guard unlinkat(source, name, 0) == 0 else { throw ProofFailure.system("own restored fault file cleanup", errno) }
        return journal ? "actual_journal_before_open_FIFO_refused_nonblocking_FD_guard_restored" : "actual_hash_before_open_FIFO_refused_nonblocking_FD_guard_restored"
    }

    func refusalChecks(_ prepared: PreparedCorpus) throws -> [String] {
        let source = try child("source")
        defer { close(source) }
        let alias = "fixture-refused-alias"
        guard symlinkat(prepared.files[0].name, source, alias) == 0 else { throw ProofFailure.system("own symlink fixture", errno) }
        let aliasIdentity = FixtureIdentity(try Self.entry(source, alias))
        do {
            _ = try Self.hash(source, alias)
            throw ProofFailure.refused("symlink unexpectedly admitted")
        } catch ProofFailure.refused(let reason) {
            try requireProof(reason == "nonregular/unowned/linked/oversize private input", "symlink refusal did not use regular-input guard")
        }
        try requireProof(FixtureIdentity(try Self.entry(source, alias)) == aliasIdentity, "own refusal fixture alias changed")
        guard unlinkat(source, alias, 0) == 0 else { throw ProofFailure.system("own alias cleanup", errno) }
        do {
            _ = try Self.hash(root, "source")
            throw ProofFailure.refused("nonregular input unexpectedly admitted")
        } catch ProofFailure.refused(let reason) {
            try requireProof(reason == "nonregular/unowned/linked/oversize private input", "nonregular refusal did not use input guard")
        }
        do {
            try requireProof(FixtureIdentity(try Self.entry(root, "source")) == directories["destination"], "identity binding refused")
            throw ProofFailure.refused("different directory identity unexpectedly matched")
        } catch ProofFailure.refused(let reason) {
            try requireProof(reason == "identity binding refused", "identity mismatch did not refuse")
        }
        let hashFIFO = try fifoBeforeOpenCheck(journal: false)
        let journalFIFO = try fifoBeforeOpenCheck(journal: true)
        try preflight(prepared)
        return ["actual_private_symlink_input_refused", "actual_private_nonregular_input_refused", "distinct_actual_directory_identity_refused_not_live_device_replacement", hashFIFO, journalFIFO]
    }

    func inspect(_ receipt: TransferReceipt, prepared: PreparedCorpus, jobID: UUID, verify: Bool) throws -> ValidatedOutput {
        try validate()
        try requireProof(receipt.jobID == jobID && !receipt.cancelled && receipt.failedItems == 0
                         && receipt.skippedItems == 0 && receipt.cleanupDeferred.isEmpty
                         && receipt.copiedFiles == prepared.files.count && receipt.itemCount == prepared.files.count,
                         "incomplete/failed/uncertain transfer; preserve owned root")
        let source = try child("source")
        defer { close(source) }
        let destination = try child("destination")
        defer { close(destination) }
        let receipts = try child("receipts")
        defer { close(receipts) }
        let names = Set(prepared.files.map(\.name))
        let journalName = jobID.uuidString + ".jsonl"
        try requireProof(receipt.journalURL.path == url.appendingPathComponent("receipts").appendingPathComponent(journalName).path,
                         "journal request/root binding mismatch")
        try requireProof(try Self.names(source, mode: mode) == names && Self.names(destination, mode: mode) == names
                         && Self.names(receipts, mode: mode) == [journalName], "unexpected source/output/temp/journal entries")
        let journal = try Self.hash(receipts, journalName, mode: mode)
        try requireProof(journal.bytes <= mode.maximumJournalBytes, "mode journal bound exceeded")
        let data = try Self.readJournal(receipts, journalName, expected: journal, mode: mode)
        let lines = data.split(separator: 10, maxSplits: mode.maximumJournalRecords)
        try requireProof(lines.count <= mode.maximumJournalRecords, "journal record bound exceeded")
        let records = try lines.map { try JSONDecoder().decode(TransferItemReceipt.self, from: Data($0)) }
        try requireProof(records.count == prepared.files.count && Set(records.map(\.relativePath)) == names,
                         "full journal confirmed-item coverage mismatch")
        let indexed = try Self.indexJournal(records, maximum: mode.maximumJournalRecords)
        var confirmedBytes: UInt64 = 0
        var warnings = 0
        var verifiedRecords = 0
        var cleanup: [CleanupEntry] = []
        var readback: [ReadbackProof] = []
        for file in prepared.files {
            guard let record = indexed[file.name] else { throw ProofFailure.refused("missing confirmed record") }
            try requireProof(record.outcome == .copied && record.failure == nil && (record.remainingTemporaryPaths ?? []).isEmpty
                             && record.bytesCopied == UInt64(file.bytes), "unpublished/failed item is not confirmed bytes")
            try requireProof(verify ? record.sha256 == file.sha256 : record.sha256 == nil, "worker verification flag/digest mismatch")
            if record.sha256 != nil { verifiedRecords += 1 }
            warnings += record.warnings.count
            confirmedBytes += record.bytesCopied
            let sourceAfter = try Self.hash(source, file.name, mode: mode)
            let output = try Self.hash(destination, file.name, mode: mode)
            try requireProof(sourceAfter.identity == file.identity && sourceAfter.sha256 == file.sha256 && sourceAfter.bytes == file.bytes
                             && output.sha256 == file.sha256 && output.bytes == file.bytes, "independent all-file stream hash mismatch")
            readback.append(.init(prepared: file, sourceAfter: sourceAfter, destination: output))
            cleanup.append(.init(directory: "source", name: file.name, identity: file.identity))
            cleanup.append(.init(directory: "destination", name: file.name, identity: output.identity))
        }
        let journalAfter = try Self.hash(receipts, journalName, mode: mode)
        try requireProof(journalAfter.identity == journal.identity && journalAfter.sha256 == journal.sha256, "journal changed during inspection")
        cleanup.append(.init(directory: "receipts", name: journalName, identity: journal.identity))
        return .init(readback: readback, confirmedPublishedBytes: confirmedBytes, journalSHA256: journal.sha256,
                     journalRecords: records.count, workerVerifiedRecords: verifiedRecords, metadataWarningOccurrences: warnings, cleanup: cleanup)
    }

    static func indexJournal(_ records: [TransferItemReceipt], maximum: Int) throws -> [String: TransferItemReceipt] {
        try requireProof(records.count <= maximum, "journal record bound exceeded")
        var indexed: [String: TransferItemReceipt] = [:]
        indexed.reserveCapacity(records.count)
        for record in records {
            try requireProof(indexed[record.relativePath] == nil, "duplicate journal record refused")
            indexed[record.relativePath] = record
        }
        return indexed
    }
}

@main
enum ContainedTransferProof {
    static func pureRefusals() throws -> [String] {
        for user in [(UInt32(0), UInt32(0)), (UInt32(501), UInt32(0))] {
            do {
                try PrivateFixture.validateUser(real: user.0, effective: user.1)
                throw ProofFailure.refused("privileged identity unexpectedly admitted")
            } catch ProofFailure.refused(let reason) {
                try requireProof(reason == "non-root equal real/effective UID required", "wrong UID refusal")
            }
        }
        let threshold = PrivateFixture.headroomBytes + PrivateFixture.buildReserveBytes + PrivateFixture.plannedFixtureBytes
        try PrivateFixture.validateSpace(threshold)
        do {
            try PrivateFixture.validateSpace(threshold - 1)
            throw ProofFailure.refused("insufficient space unexpectedly admitted")
        } catch ProofFailure.refused(let reason) {
            try requireProof(reason == "complete planned footprint plus at least5GiB headroom unavailable", "wrong space refusal")
        }
        let baseline = try ProofMode.copyBaseline.footprint(count: 1, bytes: 1_073_741_824)
        let retained: UInt64 = 123_456
        let required = baseline + PrivateFixture.headroomBytes + PrivateFixture.buildReserveBytes + retained
        try requireProof(required == 9_680_453_632 + retained, "closed baseline budget changed")
        try PrivateFixture.validateSpace(required, footprint: baseline, retained: retained)
        do {
            try PrivateFixture.validateSpace(required - 1, footprint: baseline, retained: retained)
            throw ProofFailure.refused("baseline retained evidence space unexpectedly admitted")
        } catch ProofFailure.refused(let reason) {
            try requireProof(reason == "complete planned footprint plus at least5GiB headroom unavailable", "wrong baseline space refusal")
        }
        for mode in [ProofMode.smallProof, .copyBaseline] {
            do {
                _ = try mode.footprint(count: 2, bytes: 1_073_741_824)
                throw ProofFailure.refused("arbitrary workload unexpectedly admitted")
            } catch ProofFailure.refused(let reason) {
                try requireProof(reason == "workload outside closed mode", "wrong workload refusal")
            }
        }
        let record = try JSONDecoder().decode(TransferItemReceipt.self, from: Data(#"{"relativePath":"FAKE-fixture.bin","outcome":"copied","bytesCopied":4096,"warnings":[]}"#.utf8))
        try requireProof(try PrivateFixture.indexJournal([record], maximum: 1).count == 1, "unique journal index missing")
        do {
            _ = try PrivateFixture.indexJournal([record, record], maximum: 2)
            throw ProofFailure.refused("duplicate journal unexpectedly admitted")
        } catch ProofFailure.refused(let reason) {
            try requireProof(reason == "duplicate journal record refused", "wrong duplicate refusal")
        }
        do {
            _ = try PrivateFixture.indexJournal([record], maximum: 0)
            throw ProofFailure.refused("overbound journal unexpectedly admitted")
        } catch ProofFailure.refused(let reason) {
            try requireProof(reason == "journal record bound exceeded", "wrong journal bound refusal")
        }
        return ["pure_root_UID_refused_no_UID_change", "pure_mismatched_UID_refused", "pure_complete_footprint_headroom_boundary_and_refusal",
                "pure_baseline_retained_evidence_headroom_boundary_and_refusal", "pure_closed_mode_arbitrary_workload_refused",
                "pure_unique_journal_index_and_duplicate_refusal", "pure_journal_record_bound_refused"]
    }

    static func runCase(mode: ProofMode, workload: String, count: Int, bytes: Int, verify: Bool,
                        pair: Int, ordinal: Int, sink: EvidenceSink, checkRefusals: Bool,
                        counterOwner: CaseCounterOwner? = nil) async throws -> (CopyProofCase, [String]) {
        let fixture = try await ProofIO.perform {
            try PrivateFixture.create(mode: mode, count: count, bytes: bytes, retainedEvidenceBytes: sink.allocatedBytes())
        }
        counterOwner?.value.withLock {
            $0.allocations += 1; $0.fixtureRoot = fixture.url.path; $0.fixtureIdentity = fixture.identity
            $0.rootDescriptor = fixture.root; $0.parentDescriptor = fixture.parent
        }
        let registry = TransferMountRegistry()
        var handlesClosed = false
        var rootRemoved = false
        do {
            let prepared = try await ProofIO.perform { try fixture.prepare(count: count, bytes: bytes) }
            let refusalChecks = try await ProofIO.perform { checkRefusals ? try fixture.refusalChecks(prepared) : [] }
            counterOwner?.value.withLock { $0.safetyChecks = refusalChecks }
            try await ProofIO.perform { try fixture.preflight(prepared) }
            let nonce = UUID()
            let mount = MountIdentity(mountID: nonce, generation: 1,
                disk: DiskIdentity(helperEpoch: nonce, attachmentID: nonce, generation: 1, bsdName: "perf-private-apfs-fixture-not-helper-authority"),
                filesystemID: fixture.filesystem.filesystemID, mountPath: fixture.filesystem.mountPath,
                accessMode: .readWrite, ownerUserID: fixture.filesystem.owner)
            registry.update([mount])
            let coordinator = TransferCoordinator(receiptDirectory: fixture.url.appendingPathComponent("receipts"), mountRegistry: registry)
            let target = try await coordinator.captureDestination(at: fixture.url.appendingPathComponent("destination"), mount: mount, policy: .native)
            let plan = TransferPlan(sources: prepared.files.map { fixture.url.appendingPathComponent("source").appendingPathComponent($0.name) },
                                    destination: target, conflicts: .ask, verifyBytes: verify)
            let progress = Mutex(ProgressCounts())
            let before = try await ProofIO.perform { ResourceSnapshot.sample() }
            let start = DispatchTime.now().uptimeNanoseconds
            counterOwner?.value.withLock { $0.copyCalls += 1 }
            let receipt = try await coordinator.copy(plan) { update in progress.withLock { $0.observe(update, jobID: plan.id) } }
            let end = DispatchTime.now().uptimeNanoseconds
            let after = try await ProofIO.perform { ResourceSnapshot.sample() }
            let active = await coordinator.hasActiveTransfers(for: mount)
            try requireProof(!active && receipt.destination == mount, "copy owner/request/mount settlement mismatch")
            let counts = progress.withLock { $0 }
            try requireProof(counts.callbacks > 0 && counts.wrongJobCallbacks == 0
                             && (verify ? counts.phases["verifying", default: 0] > 0 : counts.phases["verifying", default: 0] == 0), "actual callback/verification phase mismatch")
            let output = try await ProofIO.perform { try fixture.inspect(receipt, prepared: prepared, jobID: plan.id, verify: verify) }
            counterOwner?.value.withLock {
                $0.confirmedPublishedFiles = receipt.copiedFiles; $0.confirmedPublishedBytes = output.confirmedPublishedBytes
                $0.journalSHA256 = output.journalSHA256; $0.readback = output.readback
            }
            registry.update([])
            let revoked = !registry.contains(mount)
            let elapsed = end - start
            try requireProof(elapsed > 0, "zero monotonic sample")
            var settled = CopyProofCase(workload: workload, verificationEnabled: verify, pair: pair, caseOrdinal: ordinal, jobID: plan.id,
                          fixtureRoot: fixture.url.path, fixtureIdentity: fixture.identity, filesystem: fixture.filesystem,
                          allocationAvailableBytes: prepared.allocationAvailableBytes,
                          allocationFootprintBytes: fixture.allocationFootprintBytes, retainedEvidenceBytes: fixture.retainedEvidenceBytes,
                          elapsedNanoseconds: elapsed, confirmedPublishedFiles: receipt.copiedFiles,
                          confirmedPublishedBytes: output.confirmedPublishedBytes,
                          confirmedBytesPerSecond: Double(output.confirmedPublishedBytes) * 1_000_000_000 / Double(elapsed),
                          confirmedFilesPerSecond: Double(receipt.copiedFiles) * 1_000_000_000 / Double(elapsed),
                          receiptRetainedItems: receipt.recentItems.count, bytesWrittenDuringCopyAttempts: receipt.bytesCopied,
                          journalRecords: output.journalRecords, journalSHA256: output.journalSHA256,
                          workerVerifiedRecords: output.workerVerifiedRecords, metadataWarningOccurrences: output.metadataWarningOccurrences,
                          progress: counts, resourcesBefore: before, resourcesAfter: after, allFileHashes: output.readback,
                          coordinatorActiveAfterReceipt: active, registryRevoked: revoked,
                          evidenceDurableBeforeCleanup: false, exactOwnedRootRemoved: false)
            let verified = VerifiedCaseEvent(value: settled)
            let verifiedDigest = try await ProofIO.perform { try sink.emit(verified, simulateWriteFailure: mode == .guardPrecleanup) }
            counterOwner?.value.withLock { $0.verifiedEventsPublished += 1; $0.verifiedEventSHA256 = verifiedDigest }
            settled.evidenceDurableBeforeCleanup = true
            try await ProofIO.perform {
                try fixture.cleanup(output.cleanup)
                counterOwner?.value.withLock { $0.removedRoots += 1 }
                fixture.closeHandles()
                counterOwner?.value.withLock { $0.handleClosePairs += 1 }
            }
            handlesClosed = true
            rootRemoved = true
            settled.exactOwnedRootRemoved = true
            var compact = settled
            compact.allFileHashes = []
            let settlement = SettledCaseEvent(priorVerifiedEventSHA256: verifiedDigest, value: compact)
            _ = try await ProofIO.perform { try sink.emit(settlement, simulateWriteFailure: mode == .guardSettlement) }
            counterOwner?.value.withLock { $0.settlementEventsPublished += 1 }
            if mode == .copyBaseline { settled.allFileHashes = [] }
            return (settled, refusalChecks)
        } catch {
            registry.update([])
            if !handlesClosed {
                try await ProofIO.perform {
                    fixture.closeHandles()
                    counterOwner?.value.withLock { $0.handleClosePairs += 1 }
                }
            }
            if rootRemoved { throw ProofFailure.removedBeforeSettlement(fixture.url.path, String(describing: error)) }
            throw ProofFailure.retained(fixture.url.path, String(describing: error))
        }
    }

    static func runGuard(mode: ProofMode, sink: EvidenceSink) async throws -> SettlementGuardReport {
        let counterOwner = CaseCounterOwner()
        var disposition: String?
        do {
            _ = try await runCase(mode: mode, workload: "guard1x4KiB", count: 1, bytes: 4_096, verify: false,
                                  pair: 1, ordinal: 1, sink: sink, checkRefusals: true, counterOwner: counterOwner)
            throw ProofFailure.refused("injected output failure unexpectedly returned a case")
        } catch ProofFailure.retained(_, let reason) where mode == .guardPrecleanup {
            try requireProof(reason.contains("injected_owned_output_boundary_failure"), "unexpected precleanup failure")
            disposition = "OWNED_ROOT_RETAINED_PRE_CLEANUP_OUTPUT_FAILURE"
        } catch ProofFailure.removedBeforeSettlement(_, let reason) where mode == .guardSettlement {
            try requireProof(reason.contains("injected_owned_output_boundary_failure"), "unexpected settlement failure")
            disposition = "OWNED_ROOT_ALREADY_REMOVED_SETTLEMENT_UNPUBLISHED_NO_ROLLBACK_NO_NEXT_ALLOCATION"
        }
        let observed = counterOwner.value.withLock { $0 }
        try requireProof(observed.allocations == 1 && observed.copyCalls == 1 && observed.handleClosePairs == 1
                         && observed.settlementEventsPublished == 0, "failure must stop before a second allocation and close once")
        let precleanup = mode == .guardPrecleanup
        try requireProof(observed.removedRoots == (precleanup ? 0 : 1)
                         && observed.verifiedEventsPublished == (precleanup ? 0 : 1), "guard publication/cleanup order mismatch")
        try await ProofIO.perform {
            guard let path = observed.fixtureRoot, let root = observed.rootDescriptor, let parent = observed.parentDescriptor else {
                throw ProofFailure.refused("missing actual guard fixture binding")
            }
            var closed = stat()
            try requireProof(fstat(root, &closed) == -1 && errno == EBADF, "root descriptor still open")
            try requireProof(fstat(parent, &closed) == -1 && errno == EBADF, "parent descriptor still open")
            if precleanup {
                let retained = try PrivateFixture.directory(path)
                defer { close(retained) }
                try requireProof(FixtureIdentity(try PrivateFixture.info(retained)) == observed.fixtureIdentity,
                                 "precleanup failure did not preserve exact owned root")
            } else {
                var absent = stat()
                try requireProof(lstat(path, &absent) == -1 && errno == ENOENT, "postcleanup root removal not confirmed")
            }
        }
        return .init(mode: mode, counters: observed, rootRetained: precleanup, rootRemoved: !precleanup,
                     failureDisposition: disposition!, originalHandlesClosedOnce: true, safetyChecks: try pureRefusals() + observed.safetyChecks)
    }

    static func main() async {
        guard CommandLine.arguments.count == 2,
              let mode = [ProofMode.smallProof, .copyBaseline, .guardPrecleanup, .guardSettlement].first(where: { $0.argument == CommandLine.arguments[1] }) else {
            print("OPT-IN REQUIRED: fixed proof/baseline/settlement guard only; no supplied roots/devices/sizes/counts. No fixture allocated.")
            exit(2)
        }
        do {
            let initial = try await ProofIO.perform { try PrivateFixture.validateUser(real: getuid(), effective: geteuid()); return ResourceSnapshot.sample() }
            let sink = try await ProofIO.perform { try EvidenceSink.capture(mode: mode) }
            if mode.isGuard {
                let report = try await runGuard(mode: mode, sink: sink)
                _ = try await ProofIO.perform { try sink.emit(report) }
                return
            }
            var safety = try pureRefusals()
            var cases: [CopyProofCase] = []
            for workload in mode.workloads {
                for pair in 1...mode.repetitions {
                    for verify in pair % 2 == 1 ? [false, true] : [true, false] {
                        let result = try await runCase(mode: mode, workload: workload.name, count: workload.count, bytes: workload.bytes,
                            verify: verify, pair: pair, ordinal: cases.count + 1, sink: sink, checkRefusals: cases.isEmpty)
                        cases.append(result.0)
                        safety += result.1
                    }
                }
            }
            let final = try await ProofIO.perform { ResourceSnapshot.sample() }
            let summaries = try BaselineSummary.make(cases, mode: mode)
            let report = SmallProofReport(mode: mode,
                scope: mode == .smallProof ? "OPTIMIZED_PRIVATE_APFS_CORE_SMALL_PROOF_NOT_PRODUCTION_ADMISSION" : "OPTIMIZED_PRIVATE_APFS_FIXED_THREE_PAIR_COPY_BASELINE_NOT_APP_OR_PRODUCTION_QUALIFICATION",
                uid: getuid(), safetyChecks: safety, before: initial, after: final, cases: cases, summaries: summaries)
            _ = try await ProofIO.perform { try sink.emit(report) }
        } catch ProofFailure.removedBeforeSettlement(let root, let reason) {
            try? await ProofIO.perform { print("PROOF_FAILED_OR_BLOCKED; STOP_NO_NEXT_ALLOCATION; OWNED_ROOT_ALREADY_REMOVED=\(root); settlement_unpublished_or_unknown; prior_durable_verified_event_preserved; NO_ROOT_RETENTION_OR_ROLLBACK_CLAIM; \(reason)") }
            exit(1)
        } catch {
            try? await ProofIO.perform { print("PROOF_FAILED_OR_BLOCKED; STOP_NO_NEXT_ALLOCATION; created_precleanup_failed_roots_retained_where_present; \(error)") }
            exit(1)
        }
    }
}
