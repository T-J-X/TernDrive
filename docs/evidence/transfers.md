# User-context transfer evidence

Status: source and owned-fixture subsets, including exact-provider NTFS publication on macOS 27.2. Physical-media and Windows qualification remain open.

## Build-6/local7 source update — 27 September 2026

**Passed owned-image subset, not an installed GUI-copy result.** The final current-host run passed **24/24 cases and 285 mounted/offline hash comparisons** with `native_xattr,streams_interface=openxattr`. It included a **4,294,971,393-byte file** and **256 small files**, normally unmounted, exited its worker with status zero and left no mount. The [portable record](../../Tests/ProviderQualification/Transfer/Evidence/2026-09-27-native-xattrs-link-publication.json) has SHA-256 `4cebc0a76a390987a8d05ac506a8ef4fb5d945e0911378566cf2197d3f0f8f1b`; it binds raw result `.build/provider-transfer-qualification/fixture-6osfs32k/result.json`, SHA-256 `741114b7fbeb124ba3d9ce568271469073b6d7fd51c43f778aa5d4d3bb61fedd`, completed at 00:51:26 UTC.

The larger investigation found two distinct defects. First, the transfer worker's NTFS metadata-omission rule applied to staged regular files but not directories; the rule now applies to both. Second, the old provider preset could replace a foreign literal `._folder` with AppleDouble metadata at `mkdirat`, before the application applied metadata. Merely removing `auto_xattr` still allowed deletion of the foreign companion. Explicit `native_xattr` with `openxattr` preserved the tested literal names. The fix changes the provider option rather than deleting, moving or restoring another file as a workaround. See [native attributes and literal AppleDouble evidence](ntfs-native-attributes.md) for the failed presets, source explanation and independent **30-check Finder/native-metadata** result.

The final transfer matrix covers hard-link no-replace publication, all conflict policies, invalid Windows names, file/directory/source/staging replacement, mount revocation, cancellation before/after publication, late case/Unicode collisions, directory metadata, and the large corpus. It checks actual TransferKit copying against the unchanged exact NTFS worker. The independent Finder round trip and native-attribute remount checks are separate from that app-transfer matrix.

The app still deliberately omits **file and directory xattrs/resource forks**, with receipt warnings. Ownership, ACLs and filesystem flags remain unpreserved; observed permission differences are reported. Byte/timestamp preservation, provider native-attribute support and complete metadata fidelity are different claims. There is no AppleDouble migration and no automatic repair of historical sidecars.

Current production source capture requires a freshly validated authenticated helper-owned mount and its prepared provider identity, the exact protected **local7** launcher/manifest/dependency bytes, and the qualified macOS 27.2 build. Generic FUSE and existing-volume writable NTFS remain denied. The local7 manifest is `d19ef959b1a02eac231e1856dd2022e87af717b66d5087d42da4a0d4c50d7bba`; the launcher is `7f746027feb87618631fb78ee5cf8f38813122550e07a1a226032c0f57785c7c`. Worker, formatter, inspector and libfuse match the tested engine artifacts. The standalone matrix bypasses the protected launcher/helper and uses a qualification-only destination; it does not exercise positive production capture. **Build 6/local7 is now installed**, with exact signatures/artifact hashes verified and an authenticated root catalog check passed. Its installed owned-image GPT/NTFS format, ordinary-user writable mount, observed native-attribute capability, normal unmount, worker exit, descriptor-bound eject and cleanup also passed. The [installed build-6 record](build6-installed-272.json) separately binds that result and the subsequently opened protected GUI. It remains an owned-image lifecycle result: positive installed helper-to-GUI copying, physical unplug with both original leases and Windows compatibility were not exercised. See the [README installed checkpoint](../../README.md) for current deployment details.

Current source validation passed **214 executed core tests**, with four opt-in live/image cases skipped (218 cases across suite summaries), in `.build/build6-core-final-tests.log`. This includes **36 TransferKit tests**. The separate complete fixture UI run passed **38/38**; its exact artifact and scope are in [UI evidence](ui.md#discovery-responsiveness-follow-up--27-september). Physical media, true unplug/power-loss, positive installed helper-to-GUI copying and Windows read/write/check remain unqualified.

Repeat only the contained current-preset transfer qualification with:

```sh
python3 Tests/ProviderQualification/Transfer/qualify_owned_ntfs.py --run-owned-ntfs-transfer --native-xattrs --large-corpus
```

The harness accepts no arbitrary target and creates its own regular image. Omitting `--native-xattrs` selects the historical `auto_xattr` comparison preset and does not reproduce this result. Preserve earlier failed results and the prior local6 evidence.

## Historical local6 update — earlier 27 September 2026

In the earlier local6/`auto_xattr` run on macOS 27.2 (`26B5091g`), the exact NTFS-3G/macFUSE worker passed **23/23 owned-image cases** using hard-link no-replace publication, after the earlier exclusive-rename syscall returned `ENOSYS`. The large corpus included a **4,294,971,393-byte file** and **256 small files**. All **282 mounted/offline hashes matched**, normal unmount succeeded and the worker exited 0. **35 TransferKit tests passed** after the final source changes. See the [qualification record and portable JSON](../../Tests/ProviderQualification/Transfer/README.md) for exact artifacts and limits.

That recorded subset preserved bytes and timestamps for its tested corpus; it did not cover the later-discovered directory/literal-companion overwrite. Extended attributes/resource forks were deliberately omitted because the tested macFUSE sidecars did not survive hard-link publication; receipts warn about omissions and observed permission differences. Same-name races preserve existing output. Detected staging replacement or late case-equivalent publication becomes `publicationUncertain`, retains actual paths and stops the job. Checked temporary-name deletion is not an atomic defense against a malicious same-UID process.

The build-5 public capture path required a current authenticated helper-owned fresh mount, its prepared provider identity, exact protected local6 artifacts/dependencies and the tested OS build. Generic FUSE and existing NTFS remain denied. The standalone image run exercises transfer implementation but not the new installed helper-to-GUI admission path; that positive installed integration remains pending. The following sections retain the earlier native-only implementation evidence and should not be read as a newer NTFS result.

## Historical native-transfer environment — 26 September 2026

On 2026-09-26 the worker was built with Swift 6 language mode on macOS 27.0 (`26A428`), arm64, Xcode 27.0 (`27A5252f`), Apple Swift 6.4 (`swiftlang-6.4.0.33.1`). The delegated implementation session's recorded `turn_context` reports `model: gpt-6-astra`, `effort: ultra`.

## Historical native-transfer contract

`TransferCoordinator` owns job cancellation and mount admission. One serial Dispatch queue performs all synchronous enumeration, copying, hashing, metadata, and receipt I/O. The Swift actor and MainActor do not perform that I/O. Immutable values cross isolation boundaries; the live mount registry and cancellation flags use `Synchronization.Mutex`. There is no unchecked Sendable conformance, detached blocking task, root copy interface, shell process, or force-unmount operation.

The caller supplies current discovery `MountIdentity` snapshots through `TransferMountRegistry.update`. Removing or replacing a snapshot revokes in-flight work. Capturing a selected directory independently opens every ancestor with `openat` and `O_NOFOLLOW`, records its device/inode, and requires both the selected directory and supplied mount root to report the discovery filesystem ID and actual mount path through `fstatfs`. It also checks actual read-only state. This prevents a disappeared volume's underlying directory from being admitted under a stale discovery snapshot. Execution retains the selected directory descriptor and reopens/checks its path and each destination ancestor during work. Native `apfs`, `hfs`, `msdos`, and `exfat` are the current admission candidates. NTFS/FUSE is refused regardless of an installed engine or a caller-supplied read-write flag.

Regular files use exclusively created UUID temporary siblings, 1 MiB buffers, source identity/size/mtime/ctime checks, `fsync`, optional SHA-256 readback, and `renameatx_np(RENAME_EXCL)`. An intervening final filename is never replaced. There is no replacement policy; ask returns a conflict, skip returns an explicit skip, and keep-both selects a visible numbered name. Original sources remain untouched. A directory/package is copied incrementally as per-file transactions, with depth limited to 128. Both nesting directions are refused to prevent recursive self-copy.

Cancellation abandons the current staging file, retains completed files, and removes only a staging name whose identity and captured mount remain valid. Identity loss defers cleanup and reports the remaining temporary name; no reconnect cleanup or resume is attempted. Every item is written to a user-owned JSON-lines journal; the returned receipt holds at most the latest 256 item records. Progress is throttled between phase boundaries and reports measured bytes without a fabricated total. Neither hashes nor successful copy receipts assert safe removal or hardware persistence.

Windows-compatible filename checks are required for FAT/exFAT and can be requested for native targets. Names are never silently rewritten; explicit keep-both naming is the exception. The policy rejects reserved Windows names/characters, trailing dots/spaces, excessive component/path lengths, and FAT32 files above 4,294,967,295 bytes. Name comparison conservatively considers case and Unicode normalization equivalents unless case-sensitive behavior is explicitly selected. The public volume-capability query determines whether direct native name lookup can enforce the selected policy; an unknown capability or stricter requested policy falls back to cancellable, early-exit scanning without an unbounded in-memory index. Actual filesystem no-replace publication remains authoritative for late exact-name conflicts.

## Native-transfer metadata and special files — 26 September baseline

| Category | Recorded native behavior |
| --- | --- |
| Regular-file bytes | Streamed; optional source/readback SHA-256 |
| Access/modify timestamps and ordinary permission bits | Applied through descriptors; failures reported |
| Extended attributes, resource fork, Finder information | Descriptor copy; each attribute capped at 1 MiB and name list at 64 KiB; omissions/failures reported |
| Ownership, ACLs, filesystem flags | Not preserved; receipt warning |
| Sparse extents | Materialized ordinary bytes; receipt warning |
| Symbolic and hard links | Detected and skipped; never traversed implicitly |
| Finder aliases | Detected from FinderInfo and skipped |
| Packages | Ordinary directory trees |
| FIFOs, sockets, devices | Rejected |
| NTFS alternate streams/ACL semantics | Unsupported and unqualified |
| AppleDouble | No sidecar synthesis; unsupported native attributes produce warnings |

## Reproduction

From the repository root:

```sh
swift build --package-path Packages/MacNTFSCore --target TransferKit
swift test --package-path Packages/MacNTFSCore --filter TransferTests
```

Tests create their own uniquely named temporary directory, canonicalize its parent with `realpath`, and remove only that owned directory. They never inspect personal source data, create a disk image, mount a device, or format media. The host fixture filesystem is tested through real open/read/write/rename/xattr calls. FAT32 boundaries below/at the limit are policy tests; an oversized 4 GiB sparse fixture exercises refusal without allocating/copying 4 GiB. Disk-full and cancellation tests inject deterministic failures after a real chunk write. They are not physical ENOSPC, unplug, or power-loss evidence.

## Passed local checks

`TransferKit` and `TransferKitTests` compiled successfully with complete Swift 6 concurrency checking and no unchecked sendability escape. On 2026-09-26 the isolated Swift Testing runner passed **23 tests in one suite**, including parameterized conflict, FAT32, filename, staging-mutation, and fault cases, in **0.498 seconds**. This is the test runner's reported duration, not a copy-throughput measurement.

The scenarios cover byte hash/readback and a real xattr; all three conflict policies against an intervening final file; stale discovery filesystem IDs; destination-path and nested-ancestor replacement; live attachment revocation; source mutation during streaming and before publication; source path replaced with a symlink; temporary-file corruption and pathname replacement; symlinks/hard links/FIFO refusal; FAT32 limits; Unicode/case conflicts; injected ENOSPC; cancellation before worker admission, during streaming, and after publication; nested failure receipts; omitted directory metadata; and 300 files plus an empty package subdirectory with complete journal records and a 256-record memory cap.

While other package targets were being implemented concurrently, validation built the individual test target:

```sh
swift build --package-path Packages/MacNTFSCore --target TransferKitTests --scratch-path /tmp/macntfs-transfer-build
```

It then invoked the selected Xcode toolchain's `swiftpm-testing-helper` with `--test-bundle-path /tmp/macntfs-transfer-build/out/Products/Debug/TransferKitTests.xctest/Contents/MacOS/TransferKitTests --testing-library swift-testing`, supplying that Xcode installation's macOS developer framework and library directories in `DYLD_FRAMEWORK_PATH` / `DYLD_LIBRARY_PATH`. This isolated run did not assert that unrelated in-progress package targets had built. The standard `swift test` command above is the intended integrated entrypoint.

The host's APFS merged namespace was observed to give `open("/")` and `open("/System/Volumes/Data")` the same device number but different root inodes. A parent-descriptor walk from the fixture reached the merged `/` inode. Consequently mount admission uses observed filesystem IDs and actual `f_mntonname` rather than assuming the mount root must be found by an ordinary ancestor-inode walk. Copy nesting checks still use the explicitly selected source/destination directory handles.

## Qualification limits

An allowed native filesystem name does not establish that its metadata, case behavior, atomic publication, or eject behavior has passed a removable-volume campaign. Actual local fixtures establish only the tested host filesystem behavior. HFS/FAT/exFAT transfer image and media campaigns, broader NTFS qualification beyond the recorded owned-image subsets, Windows round trips, physical disconnect/power-loss cases, and throughput on external media remain open. Case/normalization scans are advisory across differently spelled names on case-sensitive filesystems; the OS no-replace operation is atomic for its own name lookup rules, not an invented portable compare-and-replace contract.

This is a user-context service, not an isolation boundary against an actively malicious process with the same user's filesystem permissions. Random staging names and descriptor identity checks avoid accidental cleanup/publication of unrelated files; no POSIX check-then-unlink sequence is claimed to be atomic compare-and-delete against such a process.
