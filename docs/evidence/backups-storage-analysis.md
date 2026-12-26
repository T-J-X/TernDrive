# Verified backups and storage analysis — source qualification

Date: 27 September 2026. This record concerns new source and ordinary-user temporary-file fixtures. It does not qualify an installed replacement, physical-media backup, Windows restore, or privileged operation.

## Verified incremental backups

`TransferKit` now contains `BackupCoordinator`, `BackupPlan`, and a blocking-I/O worker. The app adds the native **Backups** screen. Saved definitions run manually; an explicitly enabled per-drive rule can request a named job on an independently verified current mount through `BackupsModel.startBackup(jobID:on:)`. A missing or busy job is refused rather than queued for replay.

Every run takes a newly captured `TransferDestination`. Existing transfer policies continue to determine native filesystem and qualified NTFS admission. The backup worker checks the live mount registry, filesystem identity, directory handles and source-root identities. Source and destination nesting is rejected. Traversal does not follow symbolic links or cross filesystems. Hardlinks, Finder aliases, special files and incompatible destination names produce explicit incomplete results. Active backup receipts within a selected source tree are excluded, with an explicit receipt count.

Existing NTFS now has a distinct `captureExistingNTFSDestination(at:mount:providerBuild:policy:)` entrypoint and pure `TransferCoordinator.supportsExistingNTFS(providerBuild:)` presentation gate. Its new `TransferExistingNTFSQualification` profile is deliberately **closed (`nil`)** until the exact signed existing-volume provider passes the transfer matrix. The profile requires host/build identity and a complete protected artifact closure, checked through the shared no-follow, ownership, ACL and SHA-256 validator. The app publishes no existing-NTFS copy destination while this profile is closed. Fresh NTFS qualification remains separate; arbitrary FUSE filesystems gain no writable capability. Current operation/request/session/epoch/provider and OS mount are revalidated by the app before each capture. Backups use the same distinct path.

The destination layout is `TernDrive Backups/<job UUID>/<run UUID>/source-N/<relative path>`. Files whose contents changed are copied into a new run directory; earlier files and versions are never replaced or deleted. Empty directories are retained in the run tree. This is an incremental collection of versions with a manifest, not a single mirrored directory or bootable system backup.

A file is skipped only after streaming SHA-256 of its current source **and** the previous destination version. Size and timestamps are used to detect changes during reads, not as checksum substitutes. New versions reuse the existing `TransferWorker` temporary-file, name preflight, publication, cancellation and byte-verification implementation, then verify the final published destination again. A local, locked, no-follow JSON-lines manifest is flushed after each verified file. A torn trailing record is discarded on resume; completed records are reverified. A bad prior version is retained while a new version is made.

Bounds: 32 source folders, 100,000 examined entries, 128 directory levels, a 32 MiB manifest and 200 returned issues. Exceeding a bound reports an incomplete result. Source files remain unchanged. Copy cancellation stops at owned boundaries and only the existing transfer engine cleans its identified temporary on the same live attachment. Ownership, ACLs, filesystem flags and some provider-specific metadata are not preserved.

Transfer-engine metadata or directory-flush warnings are surfaced in bounded copy notes rather than discarded. Unsupported destination-directory flushing does not destroy a verified copy or block all future runs; the missing durability guarantee is reported separately from verified file bytes. The private manifest and marker file themselves must flush successfully.

Normal resume requires the current captured mount and saved filesystem/directory identities. **Reconnect Backup**, or the explicitly enabled named per-drive backup action, can bind a newly captured attachment after checking its unique current catalog selector against the job's saved filesystem/partition UUIDs, physical serial and geometry, and partition extent. Helper mounts use their helper catalog namespace; native mounts use current discovery. A label, BSD name or pathname is never the remembered identity.

Each job directory contains a 256-bit random marker. Its SHA-256 and directory/marker inode identities are anchored in the private, ordinary-user manifest. Reconnection opens the existing directory and marker with descriptor-relative no-follow operations, validates current filesystem IDs, compares the saved marker and persistent inode identities, then durably records the fresh mount binding before copying. Changed transient device/fsid values alone do not reject an otherwise verified reattachment. Wrong drives, replaced job directories, missing/changed/symlink markers and stale destination capabilities are refused before destination writes. Prior versions are rehashed before reuse. Inode-changing provider behavior, source-root replacement, ambiguous UUID clones or unavailable durable identities still require a new job; no such case is silently rebound.

There is no destructive synchronization, retention deletion, arbitrary migration to a replacement folder, or automatic retry of an uncertain publication. This is an ordinary-user file-integrity binding, not hardware attestation against an adversary with a full clone and access to the user's private manifest.

## Storage and duplicate analysis

`StorageAnalysisService` and the native **Storage Analysis** screen read user-selected folders or mounted-volume directories. Scanning, hashing and comparison use a dedicated blocking queue with cancellation and measured progress. Source-root directory descriptors remain retained during the scan, and file traversal uses descriptor-relative no-follow opens. Filesystem identity, source identity, size and nanosecond modification/change observations are revalidated. Finder actions separately revalidate the current path before revealing a result.

Overlapping roots are combined. Repeated hardlink inodes count once. Symbolic links are counted and skipped. Hidden files are excluded by default and can be included explicitly. Unexpected mounted filesystems, unreadable entries and changed files produce a partial report with errors; the process does not elevate privileges. The filesystem root `/` is not accepted as a scan root.

Duplicate detection first groups equal-size distinct files, then streams SHA-256, then compares candidate bytes directly and revalidates their observations. The report distinguishes logical bytes from allocated bytes; neither establishes reclaimable space on a filesystem with shared extents. There are no deletion or cleanup actions.

Bounds: 32 selected roots, 100,000 entries, 128 directory levels, 200 largest files, 100 largest folders, 1,000 duplicate groups, 100 displayed paths per group and 200 issue details. Truncation is visible. Cancellation returns the completed portion of the scan.

## Verification

The focused fixture suite covers checksum-based reuse, changed same-size/same-mtime source data, corrupted prior copies, copy cancellation/resume, source mutation, source overlap/replacement, stale destination identity, symlink/hardlink behavior, torn manifests, manual-job persistence, exact duplicate matching, scan limits, scan cancellation, unreadable directories, hidden-file policy, stale filesystem identity and Finder path replacement. Further cases cover self-receipt exclusion, retained-root replacement, explicit fresh-attachment reconnect, changed transient dev/fsid history, wrong drive selectors, copied or altered markers, replaced backup directories, stale capabilities, and current/unique catalog selector capture.

The final focused run passed **32 Swift Testing tests in two suites**, including parameterized cases, as recorded in `.build/backup-storage-tests-latest.log`. The reconnect dev/fsid case edits an owned fixture's persisted history; it is not a physical remount or provider qualification. Root-scope negative cases reject `/` and equivalent spellings before any traversal. Independent `swiftc -typecheck` of the four new feature files alongside the existing transfer screen passed with Swift 6 and complete concurrency checking after reconnect integration. The parent app integration/build remains separate from this source-level check.

After adding the separate existing-NTFS gate, **35 tests in three suites** passed (`ExistingNTFSCaptureTests`, `HardLinkPublicationTests`, `BackupTests`), recorded in `.build/existing-ntfs-transfer-tests.log`. These establish refusal of arbitrary/fresh providers and native mounts through the closed existing gate, alongside publication and backup regressions; they do not qualify copying on a mounted existing NTFS volume.

Focused commands, with a separate build directory:

```sh
swift test --package-path Packages/MacNTFSCore --scratch-path .build/backup-check --filter 'BackupTests|StorageAnalysisTests'
```

All tests create ordinary temporary directories and files. No image attachment, physical device selection, helper registration, driver change, signing, installation, commit or publication is part of these checks.
