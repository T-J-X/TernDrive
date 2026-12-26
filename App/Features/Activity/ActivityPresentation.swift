import Foundation

extension ActivityResources {
    var humanTitle: LocalizedStringResource {
        switch self {
        case .unknown: .init("Resource release not confirmed", comment: "Historical Activity resource disposition, not current mount or eject state.")
        case .held: .init("Resources recorded as retained", comment: "Historical Activity resource disposition, not current mount or eject state.")
        case .released: .init("Resource release recorded", comment: "Historical Activity resource disposition, not current mount or eject state.")
        }
    }

    var recordedMeaning: LocalizedStringResource {
        switch self {
        case .unknown: "This summary does not establish whether the owner released its resources. A terminal result or an absent mount is not release confirmation."
        case .held: "The recorded owner retained resources at that observation. This does not prove that its mount is still live; inspect the owning feature’s current state."
        case .released: "Historical ownership release is recorded. It does not establish current whole-device eject or safe removal; external removal is not a helper-confirmed clean eject."
        }
    }
}

extension ActivityTimeProvenance {
    var humanTitle: LocalizedStringResource {
        switch self {
        case .planPrepared: .init("Plan prepared", comment: "Provenance of a recorded Activity date; never an inferred provider start time.")
        case .receiptCreated: .init("Receipt created", comment: "Provenance of a recorded Activity date; never an inferred provider start time.")
        case .helperTransition: .init("Helper-recorded state change", comment: "Provenance of a recorded Activity date; never an inferred provider start or end time.")
        case .appRequested: .init("App request recorded", comment: "Provenance of a recorded Activity date; not provider admission or start.")
        case .resultObserved: .init("Result observed by the app", comment: "Provenance of a recorded Activity date; not provider completion time.")
        case .projectionFirstObserved: .init("Summary first observed", comment: "Activity projection observation time, not an operation start.")
        case .projectionLastObserved: .init("Summary last observed", comment: "Activity projection observation time, not an operation end.")
        }
    }

    var recordedMeaning: LocalizedStringResource {
        switch self {
        case .planPrepared: "The helper prepared this reviewed plan at that time. The operation may not have been admitted or started."
        case .receiptCreated: "The owning feature created its receipt at that time. This is not evidence of provider start or completion."
        case .helperTransition: "A helper event recorded this state change. Only the event’s recorded meaning is known; provider start and end are not inferred."
        case .appRequested: "The app recorded its request at that time. A recorded request does not prove helper admission or execution."
        case .resultObserved: "The app observed the owner’s result at that time. This is not an independently recorded provider end time."
        case .projectionFirstObserved: "This bounded summary was first observed at that time, which may be later than the underlying work."
        case .projectionLastObserved: "This bounded summary was last observed at that time. It does not establish that the underlying operation is still live."
        }
    }
}

extension ActivityMetricKind {
    var humanTitle: LocalizedStringResource {
        switch self {
        case .attemptedBytes: .init("Bytes written during copy attempts", comment: "May include unpublished or failed partial attempts; not a confirmed copied-byte total.")
        case .confirmedBytesInRetainedItems: .init("Confirmed copied bytes in retained items", comment: "Only the bounded retained successful-item suffix, never the whole job.")
        case .verifiedBytesInRetainedItems: .init("Verified bytes in retained items", comment: "Byte verification only for retained confirmed items, never metadata or whole-job verification.")
        case .retainedItemRecords: "Retained item records"
        case .totalItemRecords: "Total recorded item count"
        case .copiedFiles: "Confirmed copied files"
        case .skippedItems: "Skipped items"
        case .failedItems: "Failed items"
        case .verifiedUnchangedFiles: "Verified unchanged files"
        case .examinedFiles: "Examined files"
        case .issueCount: "Recorded issues"
        case .warningCount: "Recorded warnings"
        case .candidateFiles: "Recovery candidate files"
        case .candidateBytes: "Recovery candidate bytes"
        case .logicalBytes: "Observed logical file size"
        case .allocatedBytes: "Reported allocated file space"
        case .examinedEntries: "Examined entries"
        case .duplicateGroups: "Confirmed duplicate groups"
        case .omittedGroups: "Omitted duplicate groups"
        case .processedBootBytes: "Recorded boot-write progress bytes"
        case .totalBootBytes: "Recorded boot-write scope bytes"
        case .omittedDetails: "Omitted summary details"
        case .fileSizeLimit: "Recorded destination file-size limit"
        case .systemErrorCode: .init("Recorded system error number", comment: "Numeric diagnostic, not an item count or a localized error message.")
        }
    }

    var recordedMeaning: LocalizedStringResource {
        switch self {
        case .attemptedBytes: "May include unpublished partial or failed attempts. This is not a completed, copied or published byte total."
        case .confirmedBytesInRetainedItems: "Sum for retained successfully published copied-item records only. Older omitted records are not included."
        case .verifiedBytesInRetainedItems: "Sum for retained confirmed copied items with byte verification evidence only. Failed or uncertain publication is excluded. No metadata verification or whole-job verified-byte total is established."
        case .retainedItemRecords: "The bounded retained suffix contains at most 256 item records, including failures and skipped items as well as successes."
        case .totalItemRecords: "The receipt’s recorded item count. It is not a count of successful copies, and not all item details are retained."
        case .copiedFiles: "The owner’s confirmed copied-file count. This count alone does not establish byte verification, metadata preservation or a whole-job byte total."
        case .skippedItems: "Items the owner skipped. Their absence from the destination is not successful copying."
        case .failedItems: "Items with recorded failures. Other published files may remain; failure does not imply rollback."
        case .verifiedUnchangedFiles: "Files the backup owner verified as unchanged. This is not a verified-byte total for newly copied files or restored backup ownership."
        case .examinedFiles, .examinedEntries: "Entries actually examined within the selected scope. Partial or cancelled work does not establish a complete scan."
        case .issueCount, .warningCount: "The owner’s recorded count. This bounded summary may omit individual details; inspect the owning feature’s original result."
        case .candidateFiles, .candidateBytes: "Recovery candidates only, not a complete recovery or proof that every original file was found or verified."
        case .logicalBytes: "Logical size of observed selected files, not whole-disk usage or reclaimable space."
        case .allocatedBytes: "Reported allocated space can share filesystem extents and differ from reclaimable space. It is not whole-disk usage."
        case .duplicateGroups: "Groups with completed content checks reported by the analysis owner. The selected scan may still be partial; history provides no delete action."
        case .omittedGroups: "Additional duplicate groups omitted from the bounded report. A smaller explicitly selected scope may be needed to inspect them."
        case .processedBootBytes: "The helper’s recorded write-progress counter. Progress alone is not a completed or verified boot image."
        case .totalBootBytes: "The helper’s recorded boot-write scope. This does not describe ISO preparation or stage cleanup and does not prove completion."
        case .omittedDetails: "Details omitted from this bounded summary, not a count of successful or failed operations."
        case .fileSizeLimit: "The recorded limit for one destination file. Check the owning feature’s current destination capabilities before choosing another action."
        case .systemErrorCode: "A numeric system diagnostic retained by the owner. It is not a free-form error description; inspect the owning feature for context."
        }
    }

    var usesBytes: Bool {
        switch self {
        case .attemptedBytes, .confirmedBytesInRetainedItems, .verifiedBytesInRetainedItems,
             .candidateBytes, .logicalBytes, .allocatedBytes, .processedBootBytes, .totalBootBytes, .fileSizeLimit: true
        case .retainedItemRecords, .totalItemRecords, .copiedFiles, .skippedItems, .failedItems,
             .verifiedUnchangedFiles, .examinedFiles, .issueCount, .warningCount, .candidateFiles,
             .examinedEntries, .duplicateGroups, .omittedGroups, .omittedDetails, .systemErrorCode: false
        }
    }
}

extension ActivityCode {
    var humanTitle: LocalizedStringResource {
        switch self {
        case .invalidName: "Destination-incompatible source name"
        case .fileTooLarge: "File exceeds the destination limit"
        case .noSpace: "Insufficient destination space"
        case .sourceChanged: "Source changed during the operation"
        case .conflict: "Existing item conflict"
        case .verificationFailed: "Byte verification did not match"
        case .publicationUncertain: .init("Final file publication uncertain", comment: "Copied attempts or hashes do not establish successful publication.")
        case .cancelled: "Cancellation recorded"
        case .identityChanged: "Device or mount identity changed"
        case .readOnly: "Read-only destination"
        case .unqualifiedProvider: "Required provider capability not qualified"
        case .privilegeRefused: "Privilege context refused"
        case .invalidPath: "Path could not be safely validated"
        case .overlappingScope: "Source and destination scopes overlap"
        case .unsupportedItem: "Unsupported item or operation"
        case .ioFailure: "Input or output failure recorded"
        case .entryLimit: "Bounded operation limit reached"
        case .busy: "Operation blocked by busy resources"
        case .receiptUnavailable: "Original receipt unavailable"
        case .authorizationRefused: "Authorization not granted"
        case .helperUnavailable: "Required helper unavailable"
        case .invalidPlan: "Reviewed plan no longer valid"
        case .incorrectCredential: "Unlock credential refused"
        case .metadataOmitted: .init("Metadata not fully preserved", comment: "Metadata omission is separate from file-byte verification.")
        case .linksSkipped: "Links skipped or excluded"
        case .hardwarePersistenceUnknown: "Hardware persistence not established"
        case .cleanupDeferred: "Temporary-file cleanup deferred"
        case .sourceObservationUnknown: "Source observation not confirmed"
        case .unknownDetailsOmitted: .init("Unknown or omitted details", comment: "Privacy-preserving typed summary: no raw paths, errors or credentials retained.")
        }
    }

    var recordedMeaning: LocalizedStringResource {
        switch self {
        case .invalidName: "A source name was incompatible with the destination. Repair the name outside TernDrive, then reselect it in the owning feature; history cannot rename a selected source root."
        case .fileTooLarge: "An item exceeded the destination’s per-file limit. Inspect any recorded limit and choose a compatible destination through the owning feature’s current review."
        case .noSpace: "The destination reported insufficient space. Review partial results before making space or selecting another currently validated destination."
        case .sourceChanged: "The source changed, so unchanged-source or complete verification is not established. Inspect partial results at the owning feature before requesting new work."
        case .conflict: .init("An existing item conflicted with the request. Inspect the owning feature’s supported ask, skip or keep-both choices; replacement is not enabled. To change a source name, deliberately rename the source outside TernDrive, then reselect it in the owning feature. There is no internal source-root or destination rename control.", comment: "Recorded conflict guidance: ask, skip and keep-both are the supported choices. Any deliberate source-name repair happens outside TernDrive followed by re-selection; do not imply an internal rename or replacement control.")
        case .verificationFailed: "Copied bytes did not match their verification check. Do not rely on a successful verified-copy claim; inspect the original item result at the owning feature."
        case .publicationUncertain: "Final publication was not confirmed; written bytes may belong to unpublished temporary attempts. Do not resend or clean up from history. Inspect the original result and current identity at the owning feature."
        case .cancelled: "The owner recorded cancellation. Partial published files may remain; cancellation is not rollback. Inspect the owning feature’s retained result."
        case .identityChanged: "The selected device or mount changed. Do not access or clean up a replacement path from history; return to the owning feature for a fresh identity check."
        case .readOnly: "The recorded destination did not admit writing. Inspect the owning feature’s current capability; a mounted path alone does not authorize writable access."
        case .unqualifiedProvider: "The required capability was not qualified. Inspect Provider Settings and the owning feature’s current readiness; installed tools alone do not establish support."
        case .privilegeRefused: "The operation refused its privilege context. Use the ordinary-user owning feature and retain its safety checks; history cannot bypass privilege admission."
        case .invalidPath: "A path could not be safely opened or validated. Reselect it in the owning feature; a historical path is not current access authority."
        case .overlappingScope: "Source and destination scopes overlapped. Review the selection at the owning feature before requesting different work."
        case .unsupportedItem: "The owner refused an unsupported item, filesystem or operation. Inspect its current supported scope rather than treating this summary as capability."
        case .ioFailure: "The owner recorded an input or output failure. Partial outputs may remain; inspect its original result and any recorded system error number."
        case .entryLimit: "A bounded scan or operation limit was reached. Results may be partial; use the owning feature to review or explicitly select a smaller scope."
        case .busy: "Busy resources or another operation blocked the request. Inspect the owning feature’s current state; history does not force-unmount or stop a worker."
        case .receiptUnavailable: "The original receipt could not be read or saved. This summary is not a full journal or restored job; inspect the owning feature and retain uncertainty."
        case .authorizationRefused: "macOS authorization was not granted. Any new request must use the owning feature’s native authorization and current admission; history cannot retry it."
        case .helperUnavailable: "The required helper could not provide the requested operation. Inspect current helper readiness at the owning feature; this summary does not install or reconnect it."
        case .invalidPlan: "The prepared plan was invalid, expired or no longer bound to the selected state. Use a fresh explicit review at the owning feature, never replay the recorded request."
        case .incorrectCredential: "The unlock credential was refused. Return to the owning feature for its explicit unlock flow; history retains no credential and performs no unlock."
        case .metadataOmitted: "Some metadata was not preserved. Successful byte verification does not verify ownership, permissions, extended attributes or resource forks; inspect the original result."
        case .linksSkipped: "Links were not followed or were excluded from the selected work. Inspect the owning feature’s scope and original result before assuming every item was processed."
        case .hardwarePersistenceUnknown: "Hardware persistence was not established. A checksum or successful directory flush is not proof of hardware durability."
        case .cleanupDeferred: "Job-owned temporary cleanup was deferred. Do not remove files on a stale or replacement path from history; inspect the owning feature’s bound cleanup state."
        case .sourceObservationUnknown: "The source observation could not establish an unchanged source. Review uncertainty at the owning feature; an incomplete observation is not a complete result."
        case .unknownDetailsOmitted: "Details were unknown or deliberately omitted from this bounded, redacted summary. No path, credential or free-form error is reconstructed; inspect the original result if retained."
        }
    }
}

struct ActivityValueFormat {
    let locale: Locale
    let timeZone: TimeZone

    func count(_ value: UInt64) -> String { value.formatted(.number.locale(locale)) }

    func date(_ value: Date) -> String {
        value.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale,
            calendar: locale.calendar, timeZone: timeZone))
    }

    func metricValue(_ metric: ActivityMetric) -> LocalizedStringResource {
        let exact = count(metric.value)
        guard metric.kind.usesBytes else { return .init("\(exact)", locale: locale, comment: "Exact locale-formatted unsigned recorded value, not an inferred operation total.") }
        guard let native = Int64(exactly: metric.value) else {
            return .init("Exact recorded bytes: \(exact)", locale: locale, comment: "The unsigned value exceeds native signed byte-formatter range. Preserve every digit; do not clamp.")
        }
        let approximate = native.formatted(ByteCountFormatStyle(style: .file, allowedUnits: .all,
            spellsOutZero: false, includesActualByteCount: false).locale(locale))
        return .init("Approximate size: \(approximate) · exact recorded bytes: \(exact)", locale: locale,
            comment: "First value is native rounded byte magnitude; second is the exact locale-formatted integer. Never call the approximation exact.")
    }

    func copyScope(_ record: ActivityRecord) -> LocalizedStringResource {
        guard let retained = record.metric(.retainedItemRecords), let total = record.metric(.totalItemRecords) else {
            return .init("Retained item-record scope was not recorded. No whole-job confirmed or verified byte total is established.", comment: "Missing scope is unknown, not zero or a complete copy.")
        }
        guard retained <= 256, retained <= total else {
            return .init("Recorded retained-item counts are inconsistent; scope is unknown. Do not treat these byte values as whole-job totals.", comment: "Do not repair, clamp or infer a scope from inconsistent recorded counts.")
        }
        return .init("Retained suffix: \(count(retained)) of \(count(total)) item records, at most 256. Confirmed and verified bytes cover only successful items in this suffix, not the whole job. Byte verification does not verify metadata.", locale: locale,
            comment: "Bounded suffix includes failures/skips; confirmed and verified sums include successful retained items only.")
    }
}

enum ActivityPresentationFixture {
    static let names: Set<String> = ["activityReadableCopy", "activityReadableUnknown", "activityReadableLarge", "activityReadableCodes"]

    static func record(_ name: String, observed: ActivityObservation) -> ActivityRecord? {
        guard names.contains(name) else { return nil }
        var record = observed.record(family: .copy,
            runID: UUID(uuidString: "00000000-0000-0000-0002-000000000001")!, outcome: .copyFinished, resources: .released)
        record.sourceTime = ActivityTimestamp(date: Date(timeIntervalSince1970: 1_700_000_000), provenance: .appRequested)
        record.resultTime = ActivityTimestamp(date: Date(timeIntervalSince1970: 1_700_000_060), provenance: .resultObserved)
        record.metrics = [ActivityMetric(kind: .attemptedBytes, value: 1024), ActivityMetric(kind: .copiedFiles, value: 1),
            ActivityMetric(kind: .confirmedBytesInRetainedItems, value: 512), ActivityMetric(kind: .verifiedBytesInRetainedItems, value: 512),
            ActivityMetric(kind: .retainedItemRecords, value: 1), ActivityMetric(kind: .totalItemRecords, value: 300)]
        if name == "activityReadableUnknown" {
            record.outcome = .unknown
            record.resources = .unknown
            record.sourceTime = nil
            record.resultTime = nil
            record.metrics = [ActivityMetric(kind: .attemptedBytes, value: 1024), ActivityMetric(kind: .copiedFiles, value: 0),
                ActivityMetric(kind: .confirmedBytesInRetainedItems, value: 0), ActivityMetric(kind: .verifiedBytesInRetainedItems, value: 0)]
            record.failures = [ActivityCodeCount(code: .publicationUncertain, count: 1)]
            record.warnings = [ActivityCodeCount(code: .cleanupDeferred, count: 1)]
        } else if name == "activityReadableLarge" {
            record.outcome = .partial
            record.resources = .unknown
            record.metrics = [ActivityMetric(kind: .attemptedBytes, value: .max), ActivityMetric(kind: .failedItems, value: .max)]
        } else if name == "activityReadableCodes" {
            record.outcome = .failed
            record.resources = .held
            record.failures = [ActivityCodeCount(code: .invalidName, count: 2), ActivityCodeCount(code: .fileTooLarge, count: 1),
                ActivityCodeCount(code: .helperUnavailable, count: 1), ActivityCodeCount(code: .verificationFailed, count: 1)]
            record.warnings = [ActivityCodeCount(code: .metadataOmitted, count: 3), ActivityCodeCount(code: .hardwarePersistenceUnknown, count: 1)]
            record.metrics = [ActivityMetric(kind: .fileSizeLimit, value: 4_294_967_295)]
        }
        return record
    }
}
