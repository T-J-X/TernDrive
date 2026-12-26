# NTFS feasibility evidence

Observed 26 September 2026. **Status: SUBSET — the installed helper passed its complete owned-image lifecycle, and the explicitly authorized Lexar was freshly formatted NTFS and mounted writable.** A generated ordinary-user write/read/delete check passed on that physical volume. The user's manual Finder copy and physical eject are still pending; everyday existing-volume NTFS support and Windows interoperability remain unqualified.

## Host and execution

The actual host remains macOS 27.0 (`26A428`), arm64, Mac16,8; Xcode 27.0 (`27A5252f`), Swift 6.4 (`swiftlang-6.4.0.33.1`, Clang `2100.3.33.1`). Python is 3.14.7. The NTFS agent and its independent reviewer both checked their actual session `turn_context`: `gpt-6-astra`, `ultra`, including after the reboot/setup interruption.

These are host facts, not compatibility conclusions. NTFS mount workers below run as UID 501. The later installed-helper fixture separately executes the protected formatter and inspector as root, then drops to UID 501 before loading the mount worker. macFUSE's official installed kernel mount helper remains its vendor-signed, root-owned setuid component.

## Exact artifacts

| Artifact | Observed identity |
| --- | --- |
| Selected NTFS source | NTFS-3G 2026.9.18, upstream commit `a784bbad0f3af595146427f27ed85ce0ea7e4257` |
| Source archive | `https://tuxera.com/opensource/ntfs-3g_ntfsprogs-2026.9.18.tgz`, SHA-256 `bcf3cf301a79e42d330128ffb52d4cf615bd1d30c10a92d9d8d14f2bb4fcd9bf` |
| Built arm64 worker | SHA-256 `46273e7de6a5c36d1713bece6c21865f5b1d5336026bd77a38219da75e4a6dcb`; `ntfs-3g 2026.9.18 external FUSE 29` |
| macFUSE DMG | 5.4.0, SHA-256 `861814f0ac7fa8f6547ea40cdd49a36ac84bcc7d34f38a1fa74e8cf68b0401c5`, matches official GitHub release asset |
| Official installer | SHA-256 `aff74591d86b2852ee98fb485a6fdc817459425d5efb00f3460fb771524c384b`; Developer ID Installer Benjamin Fleischer (`3T5GSNBU6W`), Apple-notarized; Gatekeeper assessment accepted |
| Installed bridge | `io.macfuse.installer.components.core` receipt 5.4.0; `/Library/Filesystems/macfuse.fs` and `/usr/local/lib/libfuse.2.dylib` root:wheel, mode 0755 |
| Installed libfuse | Library API 2.9.9; SHA-256 `7f8284463379f48034e38913804920719fb2c13a42e04027533fd1d19ff8bb42`, matches extracted official payload |
| Installed macFUSE app | Developer ID Application Benjamin Fleischer (`3T5GSNBU6W`); strict/deep verification passed |
| FSKit extensions | `io.macfuse.app.fsmodule.macfuse` and `io.macfuse.app.fsmodule.macfuse-local`, both 2.0/build 11 |
| MFMount framework | 2.3/build 5 |

The original built worker links `/usr/local/lib/libfuse.2.dylib`, system libiconv, libicucore, CoreFoundation, and libSystem. The bridge additionally depends on DiskArbitration and its installed MFMount framework. The later protected candidate below replaces the `/usr/local` dependency with its own fixed relative library. A matching hash in a user-writable staging directory is not permission for root execution; installed ownership and the full dependency closure require helper validation.

The initial installed-state inspection found no macFUSE/NTFS paths or receipts. The verified official installer was subsequently presented to the user; the user completed installation, permitted kernel requirements, and rebooted. The installed identities above were checked after that event. Kernel approval does not imply FSKit extension enablement.

## Signed descriptor candidate

Darwin's actual `_realpath$DARWIN_EXTSN` rewrites `/dev/fd/3` to a pathname such as `/dev/fd/held.raw`. The selected engine therefore has a narrowly reviewed [source patch](../../LocalSetup/NTFS/descriptor-operand.patch) preserving **only the exact `/dev/fd/3` operand**. All other operands retain upstream canonicalization. The initial canonicalization-only patch SHA-256 was `5323c8eaa735108e5eeb2ff5d055845dcf3f7b935da3e6a4bdc9f52e9a1e721d`; the current combined patch also contains the Darwin block-descriptor correction below.

The frozen signed engine loads `@loader_path/../lib/libfuse.2.dylib`; that library still uses the official root-controlled MFMount framework. The local signing certificate SHA-1 is `7294EFC385DC50FEABBD01A0253D99339B167F76`. The initial payload manifest SHA-256 is `636fd1404c0325a47a082b68b5dbc45c09c14e60f9fa85ae7c4597d768e030ef`. Its bytes are retained unchanged after the first Installer was opened.

| Initial signed revision 2 artifact, superseded for block mounting below | SHA-256 |
| --- | --- |
| `bin/ntfs-3g` | `763048c5edaddcd8f0db80ddbb31c4868c8ac325a55ee7128f29c061fcdb1cf8` |
| `sbin/mkntfs` | `cc0c9430be4116a62d460bbc7bbc21f85089cfe3534b7a1b5decda947858cb93` |
| `bin/ntfsinfo` | `5a4475866fcd9c6d3f6893271aff69e6595934069c12e2e80362f887c092d847` |
| `lib/libfuse.2.dylib` | `e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655` |
| Local revision 2 launcher | `fa54e825ea2854fe31eada437ef2b97c1cc071ddc22d6a5bdad59345b1579b09` |

Local revision 2 is staged separately at `.local/NTFS/protected-payload-local2`; its manifest SHA-256 is `2bdd99d0c7b1a0418d1a4633fb5644ebc3386095cd00e8f629b30a35801afc6f`. Its fixed installed destination is `/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local2`. Only the launcher changed; engine, formatter, inspector, and library bytes are identical. The launcher now explicitly checks ACL presence with `fstatx_np`/`filesec_query_property`, since ordinary directories without an ACL return `NULL/ENOENT` from `acl_get_fd_np`. Warnings-as-errors compilation, read-only `/Volumes` self-check, and independent Astra Ultra source review passed. **Root credential-drop execution is not established by those checks.**

**Historical manifest revision 4, superseded by revision 5 below, uses the same explicitly authorized, quiescent upgrade destination.** Revision 2 was installed and its exact hashes, root ownership, protected ancestors, code signatures, version output, and read-only launcher self-check passed. A subsequent source review found that unmodified Darwin block operands are incorrectly classified for Linux `fuseblk`, causing a nonroot external-FUSE worker to exit with code 19 before opening NTFS. Regular-file proof did not exercise that branch. The old installed/staged manifest and complete payload are retained under `.local/NTFS/provider-history/local2-initial`; replacement bytes are installed only by the parent workflow's replacement Installer.

The revision 4 combined patch, SHA-256 `9aef0fbe656db7dfa546a8ff98c26ead9cd0d970ab4eefd5d86ade932dc80b05`, selects ordinary FUSE on Darwin only for literal `/dev/fd/3` when both observed descriptor types are block devices, inherited access is `O_RDWR`, and device/inode/rdev identities match. Other operands, platforms, and read-only descriptors retain upstream behavior. This is an adaptation for an existing OS-granted descriptor capability; the worker remains nonroot. The native provider agent independently reviewed the exact patch. Source I/O still uses the descriptor operand and then descriptor-based reads, writes, and ioctls; it does not reopen a BSD device name or chmod a device node.

| Historical revision 4 identity | SHA-256 |
| --- | --- |
| Signed worker | `f39d66e24006acad7421bfe0c64741eb5685ae694ddaf991f5105eb1c24d30d3` |
| Signed launcher | `375b9759a75196f4968ed326d1082dbc60ee9b826b36e38cfc061e43f3a55f7d` |
| Complete provider manifest | `61a9aedac8547f469f0b3bb38c544f7f432f0510bff85e38b358939809dac606` |

Formatter, inspector, and libfuse hashes remain those in the table above. The launcher adds fixed `volname=LEXAR MEDIA` for the user's explicitly narrowed single-volume workflow. This was necessary: the first successful block mount had on-disk label `LEXAR MEDIA` but Foundation reported `macFUSE Volume 0 (ntfs-3g)` as the OS volume name.

The final `block-mount-hv691632` proof used the exact signed worker and final options as UID 501/GID 20 on a newly created attached 512 MiB image. It held an exclusive partition **block descriptor at FD 3**, released only the advisory flock, confirmed competing ordinary raw opens returned `EBUSY`, formatted without force, and observed clean flags. Actual macFUSE read-write mounting succeeded. Foundation reported **LEXAR MEDIA**; mounted bytes and post-unmount offline bytes matched SHA-256 `015bbfc387fa190132449acdb531626c6c69084fd3db0c0f41703c1c5b3eaccf`. Normal unmount, worker exit, and owned-image eject succeeded with no surviving mount. This closes the nonroot block-device branch gap; actual root-opened descriptor delegation through the installed launcher is still a separate runtime observation.

**Current candidate: manifest revision 5.** The installed-helper run with revision 4 reached fresh GPT formatting and clean NTFS verification on its own root-owned image, then failed before an OS mount appeared. The launcher created the expected root-owned namespace and user-owned leaf, and unified logs showed that it executed `ntfs-3g`; the initial fixture report discarded the already-captured worker diagnostics. No physical device was touched. A minimal experiment established that Darwin `open("/dev/fd/N", O_RDWR)` rechecks vnode permissions: after an ordinary user opened a private file and changed its mode to `000`, `stat` and the held descriptor remained usable but reopening its descriptor alias failed `EACCES`. The root-owned disk node exposed this missing permission assumption in the old adapter.

The current three-hunk source patch has SHA-256 `3e9d19fc04a0bd134790e914bbd3936ec358243b231fd640f2907ef002f12c0d`. Its additional Darwin-only I/O branch duplicates descriptor 3 directly only for literal `/dev/fd/3`, requested access exactly `O_RDWR`, a writable inherited block descriptor, and matching device/inode/rdev identity. An invalid matching capability fails closed; other operands retain upstream `open`. Existing advisory locking, synchronization and close behavior remain intact. The production code does not change any device-node permissions. Independent native-provider review found no blocker.

| Current revision 5 identity | SHA-256 |
| --- | --- |
| Signed worker | `a6c181a5ac1ed01127d86438d87bc2ccbd1c84ed9d082818a95b477fdcfaf631` |
| Complete provider manifest | `f3aac5d5e1af86ac7fa0d0801a22206c86f58c9f94d996580cca3ceddb4acefe` |

Launcher, formatter, inspector and copied libfuse are unchanged. Complete revision 4 bytes and manifest are preserved under `.local/NTFS/provider-history/local2-named-block-candidate`. The signed revision 5 worker passed `block-mount-8kfke6mj`: the opt-in harness created and identified its own attached image, opened its exclusively held block descriptor, then changed **only that user-owned fixture node** to mode `000`. Descriptor-alias reopening failed `EACCES`, but the worker mounted writable as UID 501/GID 20 through `dup(3)`. The OS name was `LEXAR MEDIA`; 1,048,614 mounted and offline bytes matched SHA-256 `015bbfc387fa190132449acdb531626c6c69084fd3db0c0f41703c1c5b3eaccf`. Normal unmount and worker exit were zero, the original mode `0640` was restored through the held descriptor, and fixture cleanup completed. This proves the descriptor-permission correction. The replacement installed root-helper path subsequently passed the complete fixture lifecycle described below.

The fixed launcher accepts `mount-kernel UID GID TOKEN` from the authenticated root helper, with the admitted descriptor at FD 3. It creates only `/Volumes/TernDrive/<32-lowercase-hex-token>`, rejects reused names, drops supplemental groups and UID/GID before loading NTFS/FUSE code, closes unrelated descriptors, and executes fixed options in a clean environment. The helper must keep its whole-device pin and exclusive partition descriptor throughout the mount-worker lifetime. It must independently bind the requesting UID/group, journal the mutation, validate every protected artifact/dependency, and establish fresh-format health before launch. The launcher is not an admission or health service.

The new `FreshNTFSMountWorker` implementation validates fixed hashes and root-controlled ancestry for the launcher, engine, copied libfuse, official MFMount, its embedded Swift compatibility runtime, and the vendor mount helper. It checks the actual OS mount's source, owner, filesystem type, writable state, security flags, and filesystem ID. Its independent lifetime task drains bounded diagnostics and preserves descriptors on uncertainty; normal unmount must complete, the OS mount must disappear, and the worker must exit zero with diagnostic EOF before release. A separate explicit failed-start reconciliation releases only the supervisor descriptor duplicate after the child is reaped, diagnostic EOF is observed without errors, no mount was ever observed, and a fresh mount-table check remains absent. It never retries the mount or releases the executor's separate media leases. Blocking unmount uses a separate queue so it cannot starve the worker's diagnostic drain. The implementation passed integrated `HelperRuntime` build and standalone Swift 6 complete-concurrency type checking; those checks do not establish privileged runtime behavior.

Normal unmount now uses the public `vfsidctl`/`VFS_CTL_UMOUNT` interface through `vfs.generic.ctlbyfsid`, with the retained observed filesystem ID and zero flags. There is no pathname-unmount fallback in production. Published XNU source resolves that ID to a retained mount before `safedounmount`; this avoids replacing the target by swapping a path between inspection and the syscall. The owned ordinary-user probe `descriptor-image-49ur5hlv` resolved host MIB `[3, 0, 101, 65538]`, confirmed the 80-byte SDK request layout, and received `EPERM` without changing the mount. Its ordinary fixture cleanup, worker exit, and retained bytes passed. **The subsequent installed root-helper fixture passed this normal FSID-unmount path, clean worker exit and terminal eject.**

`descriptor-image-dlk9cl_9` passed with its recorded worker/formatter hashes and then-current launcher options. The original regular-file pathname was renamed and replaced before tools ran; formatter and actual kernel mount used inherited `/dev/fd/3`. UID 501 wrote and retained 1,048,626 bytes, SHA-256 `d924a559044a5290e939dcdd5a1cd7991f8ce3a4e805e1b1d7d8215e3ca43590`. The replacement image hash remained unchanged. Normal unmount and foreground worker exit were zero. This establishes regular-inode binding, independently of the earlier unpatched Finder subset.

The attached-image experiment exposed two distinct integration details: `mkntfs` refuses Darwin raw character descriptors without a force flag, and its `F_SETLK` conflicts with the advisory flock acquired by the parent's `O_EXLOCK`. An **exclusive block descriptor**, followed by `flock(LOCK_UN)` releasing only the advisory lock, passed with the unchanged formatter and no force flag. Competing raw reads/writes of that partition and an ordinary raw whole-device writer still returned `EBUSY` before formatting. The unchanged readonly `ntfsinfo --mft` then reported clean flags `0x0000`, NTFS 3.1, expected sector size, and the generated label. Every fixture detached normally.

The final `block-descriptor-dav8oj7n` run additionally read primary and backup boot sectors through the retained descriptor and required byte equality, NTFS signature, 512-byte sectors, the planned starting LBA, and BPB sector count equal to the partition's count minus the reserved backup sector. Both exclusion checks, actual formatting, clean inspection, geometry checks, and normal fixture cleanup passed. This is an owned virtual-device proof, not a physical-media result.

Published Apple IOStorageFamily `IOMediaBSDClient` source acquires the storage-exclusive open level in `dkopen` and retains it until `dkclose`; XNU `flock(LOCK_UN)` routes to advisory `VNOP_ADVLOCK`, not device close/open. This source inference agrees with the owned-image runtime result. It does not claim exclusion of hostile privileged writers or every explicit shared-lock access mode. The native lease and helper separately own that admission contract. No new NTFS lock-bypass patch was needed.

## Installed helper and authorized physical subset

The exact revision 5 payload passed the installed root-owned fixture job `52134FD5-FF51-4595-B99B-29F36C82138F`. Its report at `.local/installation/build3-owned-image-passed.json` records fresh GPT writing, NTFS formatting and inspection, a writable mount owned by the authenticated user, normal filesystem-ID unmount, worker exit and descriptor-bound eject. `normalCleanup` is true, `workerMayExist` is false and `physicalDeviceTouched` is false. This establishes the previously pending root-opened descriptor delegation and privileged unmount on the owned fixture.

Under the user's concrete whole-drive authorization, operation `B401AB1A-2FC7-4C2E-8BD2-A2E58934F1A8` then formatted the 124,623,257,600-byte Lexar as GPT with one NTFS data partition named **LEXAR MEDIA**. The helper's prepared plan, current identities and observed writable mount are recorded in `.local/installation/build3-lexar-formatted-mounted.json`. A separate UID 501 check created, wrote, synchronized, read, compared and deleted a generated file; `.local/installation/build3-lexar-user-write.json` records a writable volume, the expected OS name and mount filesystem ID `905969687:30`. This is a fresh-format subset on that specifically authorized device. No physical eject or Windows round trip has been claimed.

The user's first Finder copy returned **error −50** before creating its destination directory. Finder's CopyEngine log at local time 23:08:49 recorded `ChildCreateLock` → `paramErr` for a source root folder ending with ASCII space `U+0020`. The fixed `windows_names` option deliberately rejects trailing spaces: `ntfs_fuse_create` invokes strict `ntfs_forbidden_names`, and `unistr.c` returns `EINVAL` for that final character. After the user confirmed the exact source path, the parent workflow removed only that trailing character using a no-replacement rename. Eleven descendant names passed a bounded read-only Windows-name check. The user was told to retry; **successful completion of their copy has not yet been observed**. No provider options, process, mount or disk format changed to resolve this naming error.

## Passed local subsets

| Check | Result and scope |
| --- | --- |
| Offline source experiment | Both earlier formula candidate 2026.7.7 and selected 2026.9.18 built as arm64 user tools. No system installation was used for the first formatter experiment. |
| Current external-FUSE build | 2026.9.18 built against the extracted official 5.4.0 SDK with external FUSE, static libntfs-3g, normal macOS filename normalization, optional plugins disabled; `--version` also runs against the installed bridge. |
| Offline owned file | Fresh 64 MiB regular file; explicit 512-byte sectors; boot signature/sector extent independently checked; `MACNTFS_FIXTURE` label observed. Offline `ntfscp`/`ntfscat` round-tripped 1,048,603 bytes, SHA-256 `80c41a07ffd846b5dd1d73a954c9d0e4cbb8b61bd8accc182af5530bc6278a83`. No mount/Finder/Windows claim. |
| Kernel ordinary APIs | Fresh private image `kernel-image-gpg79z9o`; exact source mounted with OS filesystem `macfuse`, nodev/noexec/nosuid, mounted by terry. Foreground nonroot worker created/read/renamed/deleted user files; UID 501 observed; 1,048,610 bytes SHA-256 `1129184cb7ec72fc209371b6a254bd8513de8b7c9064b86826623268c9d09de7`. Normal unmount succeeded. |
| Persistence after normal unmount | A subsequent owned-image run read retained `/renamed.bin` with `ntfscat` after normal unmount and worker exit zero; SHA-256 matched `1129184cb7ec72fc209371b6a254bd8513de8b7c9064b86826623268c9d09de7`. |
| Finder and clean remount | `kernel-image-5idgv7gr`: Finder copied a generated corpus onto NTFS, renamed it, copied it back, and deleted the NTFS copy using AppleEvents. Returned bytes, ordinary-user retained bytes, post-unmount offline bytes, and bytes after the explicitly planned remount all matched SHA-256 `1129184cb7ec72fc209371b6a254bd8513de8b7c9064b86826623268c9d09de7`. Both normal unmounts and foreground-worker exits were zero. This tests actual Finder operations, not a screenshot or the app's transfer pipeline. |
| Pure provider policies | `swift test --package-path Packages/MacNTFSCore --filter NTFSProviderPolicyTests`: 14 tests passed, including five unsafe health states and eleven mandatory writable checks. Changed option-configuration revision also invalidates evidence. Synthetic records never qualify real providers. |

Reproducible commands and scripts are in [LocalSetup/NTFS](../../LocalSetup/NTFS/README.md). Detailed ignored local artifacts live under `LocalSetup/NTFS/.work`, including `fuse-build-result.json`, `latest-image-result.json`, and each private image directory's `result.json` and worker logs. The source archives and scripts remain available locally; logs do not contain the user's real-volume filenames.

The passing Finder preset additionally includes `local,auto_xattr,streams_interface=openxattr`. The earlier minimal preset failed the first Finder duplicate with error 100102, while ordinary APIs and remount hashes passed. The fixed kernel command proposal now records the passing preset. An intermediate AppleScript reference became stale after renaming its copied file; resolving the renamed item corrected that harness error. Neither failure is hidden in the retained local logs.

The persistent, reviewable [candidate evidence record](../../LocalSetup/NTFS/candidate-evidence.json) includes the exact build, Finder/remount, and unsafe-state observations. It distinguishes the installed fresh-format helper and physical write subset from incomplete physical-eject, existing-volume and Windows qualification; it is not a helper trust anchor.

## Synthetic unsafe-state observations

The separate `unsafe_state_probe.py --run-owned-unsafe-state-probe` harness constructed two new 64 MiB regular-file fixtures under `unsafe-state-kqjeh9o3`. It never wrote files through the resulting mounts. Both observations use the same worker/bridge/host identities above, with `norecover`, disabled broad defaults, and the nonroot kernel worker.

| Synthetic fixture | Actual engine behavior | Whole-image SHA-256 before and after |
| --- | --- | --- |
| Only `VOLUME_IS_DIRTY` set in bounded, verified `$Volume` record 3 and its mirror | **Mounted read-write** despite `norecover`; dirty flags remained set. This is a failed engine refusal assumption, not an app capability pass. | Unchanged: `5751247875df84284fff7b72fa69d4f9eaccf3c4ee408b21f649c9bce0d7dc81` |
| A 4,096-byte `hiberfil.sys` beginning with `hibr`, on otherwise clean NTFS | Refused write access and **fell back to read-only**. The requested writer must be reported unavailable even though a mount exists and the worker exits zero. | Unchanged: `ce7f262ed22a63b1ca0744f0c20301e5c25f7fde276330a78a9c349985e3b9ce` |

Both normal unmounts and workers exited zero; no fixture mount or worker remained. No repair, hibernation removal, read-write probe, forced unmount, or root execution occurred. These narrowly constructed cases do not simulate a real dirty logfile, interrupted Windows transaction, or genuine Windows hibernation image. The existing-volume policy independently denies dirty/hibernated/unknown input and has no qualified live health adapter. The narrow fresh-format path instead verifies newly initialized clean NTFS through its continuously held descriptor; this engine gap does not admit arbitrary existing volumes.

## FSKit observed blocker

An explicit `backend=fskit` attempt on `fskit-image-6km921pk` failed before an OS mount appeared:

```text
MFMount: MFMount(_:_:_:_:): File system extension not enabled
fuse: mount failed with error: 4
```

The worker exited **zero** and printed its internal “Mounted … (Read-Write)” line before this error. This is concrete evidence that neither exit zero nor that line establishes a usable OS mount. The harness rejected the result and no filesystem write probe ran; no live worker remained.

The supported next FSKit setup step is System Settings → General → Login Items & Extensions → File System Extensions, enabling macFUSE. The installed MFMount framework itself references `x-apple.systempreferences:com.apple.LoginItems-Settings.extension?ExtensionItems` and the `file-system-extensions` section. No script changes that user-owned setting. An enabled FSKit extension would still need the exact owned-image and lifetime tests.

## Source-grounded safety findings

These are upstream code/document observations, independently reviewed, not passed volume-health tests:

1. NTFS-3G enables recovery by default; the fixed proposal always uses `norecover`. It also uses `no_def_opts` to cancel upstream `allow_other`, `nonempty`, and `silent`, and `no_detach` to retain process supervision.
2. `norecover` does **not** independently reject `VOLUME_IS_DIRTY`. App policy separately requires positively established `.cleanSupported` health; `.dirty`, `.hibernated`, `.encrypted`, `.unsupportedFeatures`, and `.unknown` are unavailable. No general existing-volume health-inspection implementation has been qualified, so that capability remains disabled; the separately observed fresh-format workflow starts from initialized and verified clean media.
3. `ntfs-3g.probe --readwrite` calls a write-capable library mount path; that code may repair `$TXF_DATA`. It is not used as a harmless probe. Neither `ntfsfix`, recovery, `remove_hiberfile`, nor a forced write mount is used.
4. An unsafe mount attempt may become read-only. Requested access must be compared with actual OS mode and user-context behavior.
5. An on-volume `.NTFS-3G/UserMapping` can override UID/GID/masks. The fixed experimental options use `usermapping=/dev/null`; user ownership remains a separate qualification requirement.
6. Sector evidence stores exact logical/physical pairs. Unknown physical sectors and untested pair combinations fail closed. Formatting and existing-volume write mounting have independent check sets.

## Remaining gates

- FSKit enablement and runtime behavior, if it remains a desired backend.
- Broader Finder/metadata workloads beyond the passed generated corpus and the real app's transfer pipeline.
- Windows create/read/write/health-check round trip; no Windows fixture is available here.
- Dirty, hibernated, encrypted, unsupported-feature, and corrupted-volume refusal with an independently safe health inspection adapter.
- Broader protected-provider lifecycle and failure qualification beyond the passed installed fixture and fresh physical mount, including helper/logout/update cases and no unexpected write replay.
- Completion and normal eject of the user's current Lexar Finder copy; broader metadata/larger-workload, disconnect and failure qualification. The app transfer pipeline remains separate.

A successful image write is useful evidence for this exact local integration. It does not itself admit a physical device or enable everyday writable NTFS. The user's separate authorization for the named Lexar remains valid within its stated scope; no additional physical permission gate is inferred here.

## References

- [Official macFUSE 5.4.0 release and macOS 27 work](https://github.com/macfuse/macfuse/releases/tag/macfuse-5.4.0).
- [macFUSE supported setup](https://github.com/macfuse/macfuse/wiki/Getting-Started) and [mount options/owner access](https://github.com/macfuse/macfuse/wiki/Mount-Options).
- [Upstream NTFS-3G mount manual, selected revision](https://github.com/tuxera/ntfs-3g/blob/a784bbad0f3af595146427f27ed85ce0ea7e4257/src/ntfs-3g.8.in).
- [NTFS-3G volume mount/hibernation logic](https://github.com/tuxera/ntfs-3g/blob/a784bbad0f3af595146427f27ed85ce0ea7e4257/libntfs-3g/volume.c), [utility dirty-state check](https://github.com/tuxera/ntfs-3g/blob/a784bbad0f3af595146427f27ed85ce0ea7e4257/ntfsprogs/utils.c), and [probe implementation](https://github.com/tuxera/ntfs-3g/blob/a784bbad0f3af595146427f27ed85ce0ea7e4257/src/ntfs-3g.probe.c).
- [NTFS-3G 2026.7.7 → 2026.9.18 changes](https://github.com/tuxera/ntfs-3g/compare/2026.7.7...2026.9.18); the earlier formula pin is not the selected current candidate.
- [Reported FSKit issue #1192](https://github.com/macfuse/macfuse/issues/1192). Reports on other machines identified a risk; the local extension-not-enabled observation above is the evidence for this Mac.
- [Apple IOStorageFamily IOMediaBSDClient](https://github.com/apple-oss-distributions/IOStorageFamily/blob/main/IOMediaBSDClient.cpp), [XNU flock implementation](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_descrip.c), and [VNOP_ADVLOCK dispatch](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/vfs/kpi_vfs.c). Published source corroborates the distinct open-level and advisory-lock lifetimes; the exact beta host is separately checked with the owned-image experiment.
- [Apple Libc ACL access](https://github.com/apple-oss-distributions/Libc/blob/main/posix1e/acl_file.c) and [filesec property presence](https://github.com/apple-oss-distributions/Libc/blob/main/gen/filesec.c), grounding the absent-ACL launcher correction.
