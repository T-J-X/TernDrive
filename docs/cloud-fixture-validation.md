# TernDrive • fixture checks and remaining Mac qualification

The recovered October 20 working files target **1.0.0 build 11**, Apple Silicon, macOS 27.0 and Swift 6. The source settings in `Configuration/Base.xcconfig`, Cask version and appcast version agree. Earlier installation records, the October 16 handover (build 8) and the October 19 contributor guides (1.1.0 build 12) describe different snapshots. Keep that history separate from the current source, build evidence and installed state. The review was integrated on 28 December 2026 as signed main `220504395f2e0e819e4ae1ca4ff63ce65983b084`; this is source evidence, not installed or physical-device acceptance. The [current work board](execution-tracker.md#current-work-board) remains authoritative.

## Run isolated Linux checks

Use Swift 6.2 or newer and Python 3. The cloud run used Swift 6.4.4 on Linux x86_64. From the repository root, choose a new path for the reports.

For **read-only filesystem review**, run the narrower command below. SwiftPM writes disposable build files and the runner saves reports. The selected tests use synthetic buffers, checked-in fixture bytes, simulated catalog observations and injected callbacks. They do not open devices, perform mounts, create or modify disk images, run installers or contact network shares.

```sh
results="$(mktemp -d)"
python3 -IB scripts/test_fixtures.py --native-read-only --jobs 3 --report-dir "$results/inspection"
cat "$results/inspection/summary.json"
```

This mode checks launcher help and both dry-run plans. It also checks the named Swift tests and suites for NTFS, FAT, exFAT, competing signatures, provider and selection policy, local paths and device presentation. Missing or unexpected selections fail the run. Keep the allowlist in `scripts/test_fixtures.py` limited to read-only checks when adding coverage.

The NTFS installation fixtures inject sets of path names. An engine path in a protected location remains an unverified hint. A legacy OSXFUSE path cannot stand in for macFUSE. The app-model fixtures use two simulated catalogs to check the selected mount, its physical parent and helper binding. Finder opens are recorded by a callback. The tests also simulate a delayed reply during shutdown. They never launch Finder, query IOKit or contact the helper.

The read-only selection also runs `InstallerFlowTests` with an actor that records event names and `UpdateStreamChecks` with local feed data. It checks the existing-target warning and discovery-only scope in the launcher plans. These checks provide no installation, signing or updater qualification. Track the four [installation and release checks](validation-plan.md#installation-and-release-checklist) separately.

The **full offline suite** also exercises synthetic image writes, packaging and additional installer fixtures.

```sh
results="$(mktemp -d)"
python3 -IB scripts/test_fixtures.py --jobs 3 --report-dir "$results/fixtures"
cat "$results/fixtures/summary.json"
python3 -IB scripts/release_preflight.py
```

The fixture runner limits the inherited environment, uses disposable home, cache and build paths, and disables automatic Swift package resolution. It checks the real Finder launcher with `--help`, `--dry-run` and `--ad-hoc --dry-run`. It also checks shell syntax, Python packaging and release tests, the Linux subsets of both Swift packages, and selected production app models compiled from copies of the source files. Swift tests enable complete strict concurrency and treat warnings as errors. A nonempty Swift Testing document must match the case count. An empty XCTest report is insufficient. One Python test requires CryptoKit on a Mac. Unrecognized skips fail the run.

Keep `summary.json`, the logs and Swift Testing XML together. Temporary files, sparse synthetic images, simulated mount observations and injected operations are permitted in this workflow. Never point the tests at a device, a mounted volume, a personal image, or an existing recovery directory.

The separate release preflight currently **exits 1**. The app has no `SUPublicEDKey` and the historical enclosure is unsigned. The [source settings](../Configuration/Base.xcconfig), installer wrapper, appcast and Cask target macOS 27.0. The previous digest placeholder has been removed. Preserve the historical files until an owner-authorized channel and new signed artifact are ready. A checksum or public test key cannot stand in for the publisher’s credentials.

For a focused check, run `python3 -IB -m unittest discover -v -s Tests/Release -p test_update_contract.py` and `python3 -IB LocalSetup/Installer/Tests/test_packaging.py BundleMetadataTests -v`. Both run in the read-only fixture selection. The [update contract](../Tests/Release/test_update_contract.py) uses RFC 8032 public verification data, in-memory configuration and local callbacks. `python3 -IB scripts/release_preflight.py --signing-inputs` checks prerequisites before packaging. It currently exits 1 on the missing key. None of these checks verifies a release signature.

The app configuration, historical appcast and Cask refer to `terry/TernDrive`. The private source repository is `T-J-X/TernDrive`. Confirm the intended distribution owner and access model separately before using any update channel. Consistency among the three historical files cannot establish that relationship.

## Interpreting selected-volume details

On an eligible external NTFS partition, Device Details offers an opt-in check of the boot sector. Each refresh reads 4 KiB at offset zero and 4 KiB at offset 65,536 for conflicting signatures. A valid header must agree with the device’s logical sector size and fit inside the selected partition. The sector count can exclude the trailing backup sector. TernDrive displays the sector, cluster, file-record and index-buffer sizes without following any file-table pointers. It does not compare the backup sector, inspect file contents or infer health, cleanliness or permission to write.

The check uses the app’s existing access. A missing permission, incomplete read, changed selection, conflicting signature or unavailable protection check leaves only catalog information. The app requests no elevated access. Fixture previews cannot open the partition. The Mac Finder fixture checks that the opt-in control and geometry values stay absent in preview mode.

Automatic discovery uses fixed signature samples. An ordinary exFAT boot-sector match remains provisional. After the user opts in, the catalog requests 24 logical sectors on the same read-only descriptor, with a 96 KiB upper bound. It uses overlapping bytes for the Btrfs check. The two regions must independently pass their extended signatures and repeated checksum words, agree on the protected boot parameters, and fit the observed partition. A nonzero partition offset must match the observed start. Any missing or conflicting sample leaves only the catalog information on screen.

The main sector supplies flags and usage. Both fields are outside the checksums, and their backup values can be stale. Successful checks establish neither volume health nor write eligibility. A change of attachment, parent, geometry, partition scheme, extent, filesystem or observed volume or partition UUID requires a new opt-in. See the [exFAT specification, sections 3.1 through 3.4](https://learn.microsoft.com/en-us/windows/win32/fileio/exfat-specification).

The Swift NTFS record parser operates on supplied bytes. Its tests do not establish an installed NTFS driver, a live MFT scan, or permission to write. Finder and transfer selection require an unambiguous local path and exact observed bytes. Rejecting a remote URL does not implement a remote filesystem client.

### Drive health and file headers

`SmartEvidenceChecks` feeds JSON and exit codes to the Swift decoder. A conflict between summary and controller readings leaves the disputed value blank. Either source can still report a warning. Historical ATA failures and consumed endurance remain visible even if a transported report omits the label. `DriveHealthModelChecks` uses a simulated sampler to check permission, confirmation, cancellation and changed mounts. No provider or benchmark runs.

The separate C policy fixture enumerates ATA and NVMe command fields and checks registry-ID parsing. It uses no controller interface. With Clang available, run it from the repository root.

```sh
scratch="$(mktemp -d)"
clang -std=c11 -O2 -Wall -Wextra -Werror -pedantic \
  LocalSetup/DriveHealth/contract-probe.c -o "$scratch/policy"
"$scratch/policy"
```

FAT32 fixtures vary every active-table selector with one or two tables and both mirroring modes. Device Details checks the reported sector count against the byte size and selected partition. NTFS fixtures distinguish logical allocation from physical space in a first extent. They cover empty streams, preallocation, sparse holes, compression and continuation extents. The parser cannot derive a cluster size from a file record alone.

`DescriptorSignatureChecks` compares the pinned logical sector size with each Windows header and with any reported catalog block size. Linux filesystem blocks must fit whole logical sectors. A missing required sample or a geometry mismatch withholds raw identification. Competing signatures stay ambiguous, and an unconfirmed encryption signature still protects the volume. An unrelated external drive remains a separate decision.

`StorageBenchmarkPolicyTests` uses synthetic mounts, memory buffers and injected counts. The app accepts a review only for the same selected drive and authenticated session. A recorded change to transport, serial bytes or geometry invalidates the selection even when the registry ID is stable. Approval requires confirmed unencrypted storage. A retained callback loses authority when the operation ends or cancellation begins.

On an authorized Mac, check warning text and the unavailable benchmark state with fixture reports. Check disconnects between the read, the catalog reply and confirmation. Verify that a missing encryption observation leaves the volume unavailable. Verify the provider, controller and adapter separately. A passing self-assessment cannot establish that writing is safe.

Native discovery accepts device sources beginning with `/dev/disk`. The NTFS worker uses `/dev/fd/3`. A simulated cross-catalog match does not establish that a live helper mount appears in the native sidebar. Verify the dedicated Disk Operations and Existing Volumes controls separately on macOS. The default peer signing requirements are empty, and the reviewed NTFS profiles require the matching arm64 system build `26B5101f`. Finding NTFS-3G and macFUSE alone cannot satisfy those requirements.

### Device refresh and mount status

Refresh requests one new native observation even during the normal cache window. Concurrent requests can share a completed inspection. A failed read stays visible. A change without a disk name retires all mount identities, and lost notifications invalidate the attachment epoch. After notification loss the catalog can still display advisory rows. It cannot confirm live access until a new session has registered for notifications.

A selected volume shows **Status unknown** when a retained row is stale, incomplete or ambiguous. It exposes no previous path or direct Finder, copy or mount action. Only a current observation can show **Not mounted**, **Read-only** or **Writable mount observed**. A separate eligible mount and current destination check are still required to copy. The read-only runner includes simulated startup, shutdown, duplicate identities, notification loss, busy eject, cancellation, access mismatch and remount callbacks. Native reviews retain the affected identities through a copy drain and recheck them immediately before making a request. These checks do not enable an unavailable backend.

On a Mac, repeat the readiness UI tests with the stale, replaced, read-only and offline-backup fixtures. Check the sidebar, status pill, menu bar and transfer picker together. Verify that quitting during a pending refresh produces no late prompt. Real event timing, mounted volumes and successful device removal remain separate gates.

### APFS and copy eligibility

The synthetic APFS cases join the disk list, physical stores, volume roles, snapshots and optional per-device store arrays. Conflicting parents, repeated identifiers, ambiguous roles and malformed encryption flags block the implicated families. Positive backup and encryption observations survive duplicate records in either order. A separate exFAT control verifies the scope of each refusal. The fixtures do not establish which optional fields a particular macOS build returns.

The copy picker checks a mount's identity, absolute path and numeric filesystem ID against the entire catalog, including read-only mounts. It also refuses a writable mount over explicitly read-only or internal ancestry. In Existing Volumes, a qualified replacement of a read-only NTFS mount explains the normal unmount requirement. Tests use synthetic candidates and dispatch no requests.

On a Mac, verify that a whole drive with mounted children has no per-volume access label. An unmounted partition must read “Not mounted”. Confirm that selecting files from different volumes shows no assumed APFS source badge. Check the read-only NTFS guidance before any mount operation and stop at review.

### Detached images and recovery output

`GPTLayoutChecks` compares independent primary and backup bytes. A usable copy needs a full 512-byte header sector, consistent geometry and a complete checksummed table. Used entries must leave reserved attributes and extension bytes clear. When both copies verify but disagree, the app withholds the list and count. It reserves zero for a verified empty table. The detail view shows up to 100 records. Omitting the protective MBR now leaves it unexamined and withholds repairability.

`RecoveryReviewBindingChecks` and `PartitionReviewModelChecks` compare the selected URL, device, inode, size and both timestamps through nanoseconds. An ineligible or changed selection loses its scan and repair controls. Raw captures from 512 bytes through 1 TiB can still be scanned without GPT geometry. GPT review needs a multiple of 512 bytes and at least 68 sectors. A larger image can receive a partition review without becoming eligible for recovery. These observations cannot prove payload integrity. A buffer result alone can never authorize file repair.

On a Mac, use separate disposable copies for the file-backed `PartitionReviewChecks` and `PartitionDoctorSafetyTests`. Confirm the exact reviewed image before any separately authorized repair, compare both copies after read-back and recheck the selection before scanning. A failed identity check after read-back requires another review. Keep the original unchanged.

The read-only checks feed two 512-byte windows into the same container filter used by recovery and GPT review. An unknown format can still pass that filter. The tests cover local URL syntax, actual path bytes, mount owner, filesystem ID and simulated replacement of a selected folder. They exercise the write loop and receipt publication order with callbacks only. No image is opened or repaired and no recovered file is written in this mode.

`RecoveryScanCancellationChecks` interrupts long parsers. `RecoveryScanGuardChecks` and `RecoveryFinalizationChecks` simulate a changed source, lost output folder and user cancellation, including failures during receipt publication. A changed binding takes precedence over cancellation. Progress must stay within the image and cannot move backwards. `RecoveryHistoryObservationChecks` round-trips the recorded counts in memory and verifies that paths and free-form diagnostics stay out of history. A failed run with no receipt has unknown totals.

The JSON receipt describes the scan immediately before publication (`observationPhase` is `beforeReceiptPublication`). Even a receipt with `scanCompleted` set can survive a later failed confirmation. Check the app’s final status and the files themselves. A receipt never authorizes access. Losing the destination revokes Finder and preview access without rewriting a completed history entry.

On the Mac, run the `RecoveryHistoryChecks` test executable with `--destination-checks-only` to isolate the synthetic owner callbacks. Its default invocation also runs file-backed checks. Verify that losing a previously selected folder releases its security scope once the worker stops, and that reconnecting still requires a new selection.

`RecoveryExtensionBudgetChecks` counts requests against an injected byte source. Each worker shares contiguous extension bytes across its own candidate starts. Failed searches together request at most the owned span plus the per-file limit in extension bytes. Initial input and successful candidate checks are separate. Cached hits require a fresh comparison. For PDF and MP4, that comparison also covers the bounded lookahead that could change the chosen end.

The marker checks compare split JPEG, PDF and ZIP records with fresh single-file parsers. The worker keeps a second top-level MP4 file type separate, rejects impossible PNG chunk lengths and checks both SQLite header counters before trusting the page count. A complete fragment seen in the initial buffer can still omit later PDF revisions or movie fragments outside that buffer. Carving identifies possible files. It cannot validate document contents, rebuild a database journal or certify that a movie plays.

Selecting a folder on external storage requires a continuous catalog registration. A reconnected drive needs a fresh selection. On the Mac, check the writable startup Data folder separately from external APFS and HFS+ folders. Confirm that an unavailable source, revoked folder or interrupted sync cannot show a completed recovery. A failed publication can leave a private `.pending` file. Keep any partial output for inspection. The Darwin exclusive rename, actual removal during a job and Quick Look still need controlled Mac checks.

### Copy and backup results

The read-only suite exercises mount registrations, backup identity matching and receipt values in memory. Refreshing a label preserves a registration. Removing a mount, seeing conflicting claims or changing the provider session or physical parent retires it. Independently issued helper and catalog IDs can refer to one unique observed mount. The byte-exact path, owner, filesystem ID and disk identity must still agree.

Replies at the same helper journal sequence can differ in their event window. They must agree on operation, plan, phase, mutation flag and mount. In-memory tests suspend one receipt update, let another drive proceed and verify that a failed save releases the waiting request. Losing one binding must leave an unrelated drive eligible for its own checks.

The [transfer interruption fixtures](../Packages/MacNTFSCore/Tests/TransferKitTests/TransferInterruptionChecks.swift) recheck the source, staging entry and original registration using injected observations on each publication attempt. They distinguish an explicit cancellation from a lost destination. An observed source change or uncertain publication retains its original cause. A returned partial receipt keeps its file and byte counts, cleanup evidence and worker cancellation flag even if the original destination disappears. No result from another job or stale complete success can be accepted. Without a receipt, publication and totals remain unknown. A short write contributes only the bytes accepted before interruption. Directory rows cannot justify copied-file totals. A truncated journal can account for at most one additional file outcome per omitted row.

[Backup fixtures](../Packages/MacNTFSCore/Tests/TransferKitTests/BackupMountChecks.swift) separate a lost journal from a withdrawn attachment. Both remove Finder access. An interrupted run can report both cancellation and destination loss. Its verified counts and original issues survive. The live registration never goes into saved history.

Linux does not execute the Darwin copy or backup worker, XPC, Finder, a job store or a provider probe. On an authorized Mac, check staging replacement before final validation and the race after it, a collision on a keep-both retry, source changes, delayed helper replies and Finder after removal. Include case-equivalent names on a case-sensitive destination. Retain uncertain publication evidence and never automatically retry or clean up a replacement attachment.

### Saved jobs and verified versions

The same codec checks the existing JSON array on load and save. It allows up to 100 unique job IDs, 32 ordered source folders per job and 1 MiB of encoded definitions. The app waits for the initial load, keeps a failed draft and reads back an uncertain save before offering another write. On reload a removed selection clears. During the same session a known job ID cannot silently change its ordered source folders. Drive Rules still store a job ID only. Verify a rule’s sources independently after restoring settings from another machine.

Schema 2 backup journals index the exact UTF-8 source key. Each committed entry must identify that source under a run UUID and carry the recorded length, file identity and digest. Journal replay and append share the 32 MiB and 100,000-key limits. An incomplete last line can be repaired only after the committed prefix, sources, destination, marker and any required reconnect consent have been checked. The in-memory tests simulate failed persistence, final sync and status delivery.

On an authorized Mac, run the isolated `BackupTests` with temporary folders. Check competing saves, a renamed journal, a file replaced with a folder, cancellation after publication and a refused reconnect with an incomplete tail. A cancelled copy may remain outside the verified index. Inspect any such files before resuming. A failed final sync must preserve partial counts and withhold Finder. Advisory locks cannot prevent all changes by other processes.

### Storage analysis and Finder

Select up to 32 folders. Each scan checks up to 100,000 entries, including hidden names. It visits shallower selections first and descends at most 128 levels. A selected folder behind a hidden ancestor still gets its own pass. A partially read folder keeps its measured contents and a warning. Hard links count once. Allocated space comes from reported 512-byte blocks and cannot predict how much space deleting a copy would free.

The report lists up to 200 files and 100 folders by logical size. Duplicate checks retain a prefix of candidates with a separate 32 MiB budget for their encoded file URLs. After that, size accounting and rankings continue. Equal lengths and SHA-256 hashes lead to a byte comparison, including a check for trailing data. Results show at most 100 files per group. Omitted groups are counted separately in Activity. An interrupted check keeps confirmed matches. Only a completed check can report zero groups.

`StorageTraversalChecks`, `StorageScanResultsChecks`, `StorageByteComparisonChecks`, `StorageDuplicateReviewChecks` and `StorageAnalysisReportChecks` use synthetic observations and memory buffers. `StorageAnalysisModelChecks` supplies simulated progress, cancellation, validation and Finder callbacks to the app model. An older run cannot select a file in a newer result.

On a Mac, run `StorageAnalysisTests` with disposable folders and repeat the app session checks. Check hidden flags, hard links, a changed or replaced file, an interrupted read and a closed window. Recheck the exact file and root before handing its URL to Finder. A later change remains possible after the handoff. The Linux fixtures never open a directory or start Finder to test these cases.

## What the broader offline checks cover

| Area | Evidence and limits |
| --- | --- |
| Filesystem policy | Synthetic NTFS and FAT metadata, exFAT flags, target generation, registry identity, provider qualification, automatic mount state, transfer names and path boundaries. Drive inspection is opt-in. Real device reads and writes are outside this run. |
| Recovery | A native carving worker reads regular-file fixtures with injected volume identities. Aggregate candidate bytes cannot exceed the input size, including overlapping extents. This limit covers logical file bytes. Free space can also be consumed by directory entries, allocation overhead or other processes. Tests check selection, output integrity, partial runs, bounded gallery pages and temporary preview cleanup. Preview copies are explicit and limited to 16 MiB per file. Quick Look rendering needs macOS. |
| Partition repair | The reviewed operation uses a single-link regular raw image with 512-byte sectors. It rechecks the file, both copies and checksums under an advisory lock, consumes approval once and reads back the result. A lock cannot control an unrelated process that ignores it. Live device repair is unavailable in the UI. |
| Bootable USB | Synthetic ISO records, catalog bounds, source digests, and FAT32 image layout checks. Extracted GPT and MBR media require UEFI files. MBR alone cannot supply BIOS boot code. Presence and structure do not prove firmware execution or payload authenticity. |
| Performance | Eligibility, explicit consent and scratch-file behavior are tested with fixtures. The benchmark requires a reviewed mounted volume and does not fall back to a host temporary directory. No benchmark ran on a drive. |
| Helper and updates | Pure installation, session, authorization and setup policies plus offline appcast parsing. The update interface is advisory and opens a configured listing only on request. XPC, Service Management, code signing, networking and installation require separate verification. |

## Repeat on an authorized Mac

These are **future checks**, requiring an Apple Silicon Mac with the matching macOS 27 SDK, Xcode and a reviewed developer checkout. Inspect the build phases and package tests first. Keep device and owned-image integration opt-ins disabled. The selected layout, Finder and readiness UI tests use fixture mode. They require no live device, installation or helper registration.

```sh
unset MACNTFS_RUN_READ_ONLY_DISCOVERY MACNTFS_RUN_OWNED_IMAGE_EJECT
unset TERNDRIVE_BOOT_OWNED_BLOCK_PROOF TERNDRIVE_RECOVERY_OWNED_PROOF
work="$(mktemp -d)"
swift test --package-path Packages/MacNTFSCore --scratch-path "$work/core"
swift test --package-path LocalSetup/Installer --scratch-path "$work/installer"
python3 -IB -m unittest discover -v -s Tests/Release -p 'test_*.py'
xcodebuild -project MacNTFS.xcodeproj -scheme MacNTFSHelper \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$work/helper" build
xcodebuild -project MacNTFS.xcodeproj -scheme 'Mac NTFS' \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$work/app" build
xcodebuild -project MacNTFS.xcodeproj -scheme 'Mac NTFS' \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$work/app" \
  -resultBundlePath "$work/layout.xcresult" \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testFinderReadOnlyNTFSCanOpenWithoutEnablingDestinationCopies \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testFinderFreshSuccessAndBusyLateReplacementUseExactRecheckWithoutIO \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testReadinessMissingMismatchAndUnqualifiedProvidersExplainNextAction \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testReadinessRefusalsMatchDeviceCommandMenuBarAndTransfers \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testReadinessReplacedMountRevokesFreshDestinationAndOldTransferSelection \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testJourneySelectedHelperPlanToSimulatedVerifiedCopyAndFullEjectWithoutIO \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testJourneyOpenConfirmationRefusesCompetingOperationWithoutIO \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testJourneyLostFirstReplyLookupAndRestartPreserveIntentWithoutResendOrAutomount \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testJourneyUnmountThenInterruptedOrCompletedFullEjectHasTruthfulRemovalResult \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testJourneyBusyAndExternalRemovalNeverClaimConfirmedCleanEject \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testJourneyCancellingEjectConfirmationSendsNoRequest \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testMinimumFixtureWindowLayout \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testStandardFixtureWindowLayout test
```

For injected owner and history checks on a Mac, build [CopyHistoryChecks.swift](../Tests/AppPresentationTests/CopyHistoryChecks.swift) and [BackupHistoryChecks.swift](../Tests/AppPresentationTests/BackupHistoryChecks.swift) as **separate executables** against the exact testable TernDrive and TransferKit modules. They have separate `@main` entry points. Run each with `--interruptions-only`. This selects in-memory callbacks. The full harness has separate private-folder tests. Confirm that a missing receipt offers no verified totals, that a removed or ambiguous selection stays revoked on reappearance, and that Activity and restored history agree on late withdrawal.

For interactive fixture inspection, use launch arguments `--ui-testing-fixtures --fixture empty --fixture-window-size=880x600` or change the size to `1100x740`. Add `--show-fixture-controls` only to expose the test controls. Malformed or incomplete fixture selectors stay in fixture mode. The XCTest cases in `Tests/AppUITests/MacNTFSUITests.swift` check the window dimensions and horizontal bounds of selected controls in Devices, Drive Health, Backups, Storage Analysis, Recovery and Bootable USB. Inspect the window attachments for clipping, toolbar and traffic-light clearance, sidebar layout and line wrapping. Also check other panes, keyboard navigation, VoiceOver, long localized labels and nonempty fixtures. These checks alone cannot certify the entire UI.

## Personal setup and local release preparation

Keep [clean first install and first launch](validation-plan.md#installation-and-release-checklist) separate from upgrade, rollback, signing and updater checks. Launching the protected app directly does not test the native Finder alias in Applications.

The safe entry-point checks are reproducible without touching an installation.

```sh
./Install-TernDrive.command --help
./Install-TernDrive.command --dry-run
./Install-TernDrive.command --ad-hoc --dry-run
```

**Preparing a new protected personal package is an upgrade workflow.** The signed-in user's alias generator in `LocalSetup/prepare_app_alias.swift` needs the existing root-owned app at `/Library/Application Support/TernDrive/TernDrive.app`. The launcher checks this prerequisite before building a new protected candidate. A clean Mac needs a separately reviewed first-install path. Do not create a placeholder or relax the alias ownership rules.

On the intended Mac, ordinary Finder setup goes through `scripts/install-local.sh` and `scripts/pkg/protected_release.py`. It prepares or verifies a personally signed Release candidate, verifies its embedded helper and opens the signed native installer for review and authorization. The versioned wrapper is `.local/releases/v1.0.0/build-11/installer/Install TernDrive.app`. A retained candidate requires matching evidence. If preparation failed before producing any package, `--skip-build` can reuse the matching Release build and evidence. Preserve partial nonempty candidates for investigation. Ad-hoc mode and the Cask provide discovery only. Do not substitute a Cask copy for an existing protected alias. The protected service uses the embedded helper and `BundleProgram`. Keep registration and maintenance in the installer and Service Management workflow.

`scripts/build-pkg.sh` prepares the complete personal package and signed installer. The component PKG has no independent product signature. Use the signed wrapper for protected setup. `scripts/package-release.sh` also prepares the DMG and checksums.

If Finder setup or a package-only build already produced a signed wrapper, `scripts/package-release.sh --reviewed-pkg-sha256 <digest>` can add the missing DMG and manifest. Supply an independently retained digest for the reviewed PKG. The retry validates the app, embedded helper, candidate records, signed wrapper and package bytes. It preserves an existing matching PKG and refuses to replace a DMG or manifest. A failed image build can use the same retry with the retained versioned PKG after review.

`scripts/publish-update.sh` prepares local metadata only. It requires a local Sparkle signer supplied via `--sign-update`, checks the embedded configuration and verifies the DMG signature with CryptoKit. A retry via `--reviewed-dmg-sha256` requires a previously reviewed digest. Confirm the actual private repository and feed owner separately before any external distribution. The configured web URLs establish no Git remote.

The DMG URL contains the marketing version only. Before a new candidate, review the previous Cask and feed together. Increase **both** version and build beyond the previous announcement. Do not regress the project settings or reuse a URL for a different build. A retry of an already advertised version and build also requires the reviewed digest to match the prior Cask. Never source a retry digest solely from the files being checked.

Preparation rechecks the source settings, embedded plist, DMG, component PKG and raw checksum manifest around signing and verification. Each metadata file uses its own rename. On failure, rollback checks the bytes before restoring them and leaves detected owner edits for review. A crash or power loss can leave a mixed set. Inspect the config, Cask, feed and retained candidates together before retrying. These checks cannot establish binary rollback on a Mac.

The installer archive check matches every wrapper file to the reviewed inventory, including the bound PKG, launch plist and executable. It checks the launcher's `0755` permissions and restricts `__MACOSX` sidecars to known paths. On a Mac confirm real `ditto` output, extract to an isolated location and recheck wrapper identity, signature, metadata and launch permissions before use. The portable ZIP fixture cannot establish how Finder restores that metadata.

The app accepts manual announcements only. Both `SUEnableAutomaticChecks` and `SUAllowsAutomaticUpdates` must be Boolean false. A missing public key, inconsistent deployment target or alternate feed disables checks. The update parser requires a canonical nonzero 64-byte signature field and a positive length. It does not fetch the enclosure or authenticate the announced bytes. On an authorized Mac, run the CryptoKit fixture first, then verify the final release image against the independently trusted owner key and check the exact release listing on an approved channel. The parser rejects conflicting builds for a single DMG URL. Settings presents the result inline. The menu command requests an alert. A failed recheck must clear any stale release or Homebrew action.

## Qualification status

Follow [the acceptance gates](validation-plan.md) and [execution record](execution-tracker.md). This run certifies no release gate.

- G1 core correctness, G2 privilege boundary, G4 interruption safety and G8 user experience have partial portable coverage. Repeat with Apple frameworks, live process boundaries, cancellations, interrupted work, and actual UI rendering before closing them.
- G3 owned-image operations, G5 Windows and filesystem interoperability and G6 intended physical devices require separate authorization and environment-specific evidence. No physical device work is part of this pass.
- G7 local installation requires actual signed setup, approval, upgrade and removal. G9 performance needs measurements. G10 requires pinned NTFS-3G and macFUSE identities, compatibility and license review. Keep writable NTFS gated for any unqualified combination.
