# Filesystem support and NTFS provider qualification

Status: provider contract with current-host evidence updated 27 September 2026. Typed provider policies and opt-in owned-image/file harnesses are implemented. The protected build-6/local7 NTFS stack passed its recorded freshly formatted owned-image subset; existing-volume writing and broader native/Linux operations retain separate gates. [The execution record](execution-tracker.md) and [handover](../handover.md) distinguish source, fixture, installed and physical-device evidence. Documentation research alone does not establish compatibility or integrity.

This is a **personal local utility**, not a redistribution project. The user's open-source preference selects **NTFS-3G and ntfsprogs as the NTFS engine**, with the existing **locally installed macFUSE kernel backend**. macFUSE has different licensing from NTFS-3G; the architecture does not pretend the entire stack is open source. Commercial distribution restrictions do not block this stated personal use. No project-owned filesystem bridge, full NTFS driver, publication, or broad OS support program is required. Qualification applies only to the exact recorded engine, bridge, backend, host and operation subset. Neither installing macFUSE nor finding FSKit alone supplies a working filesystem implementation.

The user's current priorities include **all three groups**: useful existing-NTFS access with honest write admission, additional **ext2/ext3/ext4 and Btrfs** capabilities, and polished native **exFAT/FAT32/APFS** workflows. These are active implementation goals with independent provider gates. Recognizing a format or displaying its badge does not enable formatting, mounting or copying to it.

## Current source/fixture overlay — 30 September 2026

The dated research paragraphs and original capability matrix below describe earlier milestones. The [polish handover](polish-handover.md) supersedes them where newer evidence exists; none of these source results upgrades installed build 6/local7.

| Capability | Latest observed subset | Current integration limit |
| --- | --- | --- |
| Fresh NTFS | Signed local8 24-case TransferKit matrix, 285 mounted/285 offline hashes | Full new installed helper-to-GUI path pending |
| Existing NTFS | Bounded candidate mounts/Finder copies, Windows 66-file read-only access and scoped Mac–Windows–Mac image round trip | Exact signed existing worker/transfer replay and compiled candidates/profile pending; generic Windows TxF writable state refused |
| ext2/ext3/ext4 | Actual ad-hoc read-only block mounts, icons/bytes, 24 write refusals, unchanged images | Final signed/protected integration pending; no native Linux formatting |
| Btrfs | Actual ad-hoc single-device read-only block/icon/byte subset | Final signed/protected integration pending; unsupported profiles/log states/multi-device recovery refused |
| BitLocker | Exact personally signed encrypted Windows image mounted read-only, 12 grouped checks, unchanged encrypted bytes | Production configuration/installed credential and lifecycle integration pending; no writable capability |
| Windows/Linux USB | UEFI Windows four-edition Setup and Alpine login; owned raw 512 MiB writer/readback/eject | Signed ISO tools, installed transport and physical flash pending; no completed unattended installation/Secure Boot claim |

Use the precise evidence and gates in the handover. Recognition, badges, source implementations and fixture success remain separate from installed operation readiness.

## Local support boundaries

The app manages supported, directly attached external HDDs, SSDs, USB flash drives, and card-reader media that macOS exposes as block devices. USB and Thunderbolt transports are candidates, not compatibility guarantees. “Any drive” is an aspiration, not a guarantee. Initial support targets the user's actual Mac, installed macOS build, and available test drives. Adding another OS, architecture, or geometry follows demonstrated need and local testing.

The host observed during planning is **Mac16,8, arm64, macOS 27.0 build 26A428**, with Xcode 27.0 build 27A5252f and Swift 6.4 (`swiftlang-6.4.0.33.1`, `clang-2100.3.33.1`). The initial app targets macOS 27 and Swift 6 language mode with strict concurrency. This records the starting environment; it is **not NTFS provider qualification**. Intel and older macOS versions are not acceptance obligations. macFUSE's upstream “macOS 12 or later” package label does not prove support for this exact macOS 27 build or the chosen NTFS-3G/backend combination.

On 27 September the host moved to **macOS 27.2 `26B5091g`**, with the same toolchain and SDK. New [native-provider evidence](evidence/native-provider.md) covers descriptor-bound FAT32/exFAT existing-partition reformats, retained block-partition pins across native mount/unmount, separate fresh APFS creation and HFS+ descriptor refusal. These ordinary-user owned-image results do not qualify privileged native helper dispatch or physical formatting; native production gates remain closed. APFS container editing remains excluded. Current [transfer evidence](evidence/transfers.md) distinguishes the new hard-link publication subset from earlier `RENAME_EXCL` failure. No Windows round trip has occurred.

The earlier [read-only NTFS health experiment](evidence/ntfs-readonly-health.md) passed 21 synthetic cases with 19 unchanged whole-image hashes and zero write attempts. The new [allocated-MFT feature inventory](evidence/existing-ntfs-next.md) separately passed **19 owned-file cases**, including **17 unchanged complete image hashes** and zero attempted writes from either inspector. It detects additional synthetic encryption/compression/reparse and metadata-complexity markers that the earlier health subset did not inspect. A complete bounded record-header traversal is not full filesystem integrity or clean Windows transaction-state proof: every no-marker result still reports unknown writable health and `productionWriteEligible: false`. **Existing or reattached NTFS writing remains denied.**

The new [Linux-filesystem experiment](evidence/linux-filesystems.md) built pinned e2fsprogs 1.47.4 and passed **14 owned-file cases**: three ext2/ext3/ext4 exact file reads and eleven refusals, with all **14 complete before/after image hashes unchanged**. Modern ext4 defaults included extents, 64-bit feature fields and metadata checksums. The three accepted reads used inherited `O_RDONLY` descriptors for ordinary-user-owned regular files; a writable-descriptor negative case was refused. No image was attached and no Linux filesystem was mounted. Btrfs remains blocked by the selected reader's Darwin build and source-admission gaps. These results do not establish Finder access, physical formatting, writing or installed provider readiness.

The local7 native-attribute preset uses `native_xattr,streams_interface=openxattr`. Owned-image investigation found that older `auto_xattr` handling could overwrite literal `._` user files; merely removing that flag could delete them. Explicit native attributes passed 30 Finder/metadata/capability checks and 24 transfer cases with 285 offline hashes, including a file over 4 GiB. App transfers still omit NTFS extended attributes/resource forks with warnings. See [native-attribute evidence](evidence/ntfs-native-attributes.md) and the [current installed checkpoint](../handover.md); standalone provider passes do not establish installed GUI copy integration.

Version 1 excludes internal disks, the active startup disk and all its ancestors/descendants, recovery/system volumes, RAID members, Fusion/Core Storage arrangements, Windows Storage Spaces/dynamic disks, network shares, optical media, and ambiguous or unsupported device topologies. An external disk may still contain the active macOS startup system or valuable backup volumes; external classification never overrides the protected-device checks. Disk images belong to the development harness, not the default end-user device list. Hardware write protection, failing media, unusual sector geometry, bridge firmware, and device size can independently prevent a supported filesystem operation.

“Supported” means the exact operation passed local acceptance for the actual provider build, macOS build, architecture, geometry, and filesystem features in use. Capabilities are per operation and device, not a Boolean flag attached to a filesystem name. A deployment target merely permits launching on an OS; it does not qualify writable NTFS there.

## Filesystem capability matrix

"Native" below means macOS supplies the underlying implementation. Every native operation still requires app integration tests and runtime capability checks. "Gated" means disabled until the relevant provider qualification passes.

Current source recognizes Linux kinds only when the OS reports the exact `FilesystemType` token `ext2`, `ext3`, `ext4` or `btrfs`, ignoring letter case. The typed kind can drive a corresponding badge. It is not inferred from a volume label, a generic Linux partition GUID, an alias containing the name, or the presence of an engine. This does not add an on-disk Linux signature probe: a volume the OS does not identify remains unknown/other and must not receive a guessed badge. Recognition and source UI changes are distinct from installed-build qualification.

| Filesystem | Format a supported target | Read existing volume | Mount for normal Finder writes | Version 1 policy |
| --- | --- | --- | --- | --- |
| exFAT | Native formatter; app production formatting gated | Existing OS native mount; new app mount dispatch gated | OS native read/write; owned-image handoff subset passed | Core cross-platform priority; integrate qualified helper ownership/lifetime before enabling app mount/format dispatch |
| FAT32 | Native explicit FAT32 formatter; app production formatting gated | Existing OS native mount; new app mount dispatch gated | OS native read/write; owned-image handoff subset passed | Core legacy-device priority; retain file-size/geometry checks and native helper gates |
| FAT12/FAT16 | Native tooling can create these formats | Native mount where recognized | Native read/write where recognized | Detect/read where macOS supports them; creation deferred unless a concrete target requires it |
| APFS | Native tools; fresh owned-partition subset passed, production gated | Existing OS native mount | OS native read/write; new app mount/format dispatch gated | Core Mac-only priority; unencrypted fresh workflows only; container editing excluded |
| Mac OS Extended (HFS+, journaled) | Owned file-image creation passed; descriptor formatter refused | Native mount where recognized | Native read/write where recognized | Optional legacy Mac format; no device-path fallback around descriptor refusal |
| NTFS with Apple implementation | No supported built-in NTFS formatter | Native read-only mount | **No supported native write mount** | Display “Read only” accurately; never expose experimental Apple write flags |
| NTFS with NTFS-3G tools and local macFUSE | Protected fresh-NTFS operation has the recorded installed owned-image subset | Managed read-only descriptor worker not yet qualified | Explicit fresh-format continuation has the recorded subset; existing/reattached writes denied | Preserve local7 native attributes and exact operation evidence; no broad NTFS write/automount claim |
| NTFS through commercial vendor | Only if a documented licensed integration supplies it | Vendor-dependent | Vendor-dependent | Optional personal fallback if the selected engine cannot meet the need |
| BitLocker-encrypted NTFS | No creation of encrypted NTFS | No app-provided decryption | No | No unlock or preserved-content access; explicit eligible whole-device erase may replace it with a supported output format |
| ext2/ext3/ext4 | Pinned `mke2fs` owned-file creation passed; app/device formatting unavailable | Read-only libext2fs owned-file subset passed; actual mount unavailable | Unavailable | Requested additional formats; exact OS recognition only, then separately qualify a constrained read-only mount provider |
| Btrfs | Unavailable | Candidate source reviewed; Darwin build and admission blocked | Unavailable | Requested additional format; exact OS recognition only; no local Btrfs read/mount qualification |
| ReFS, ZFS, other unknown filesystems | No | No app-provided reader | No | Identify where possible; no implicit conversion or format offer based only on a failed probe |

APFS encryption, per-volume case-sensitive variants, APFS volume-group editing, arbitrary repartitioning, conversion without erasing, and NTFS repair are separate future features. The presence of corresponding system commands is not authorization to expose them.

The matrix describes output/access capabilities, not a requirement that old contents already use a supported filesystem. A known eligible external physical device containing ReFS, ext-family filesystems, BitLocker, or unrecognized filesystem data may undergo an explicitly confirmed whole-device erase to NTFS/FAT32/exFAT or another supported output. No unlock is needed to destroy encrypted contents. Failed probing never means empty or safe: display inaccessible/unknown existing data, preserve protection checks, and require known physical topology. Selected-partition reformat remains separately gated by qualified partition/type handling.

Apple documents built-in NTFS access as read-only [S2]. Formatting NTFS and mounting NTFS read/write are separate problems: `mkntfs` can create filesystem structures without providing a macOS filesystem driver [S7]. The app must not enable "Format and use NTFS" based only on finding that binary. A format-only diagnostic result is not completion of the user's requested NTFS workflow.

### Concrete existing-volume and Linux provider gates

Preserve and expose a live, identity-validated Apple NTFS read-only mount before considering a provider switch. Qualifying native read-only attachment mounting for eligible unmounted arrivals is a separate next step. A managed NTFS-3G read-only worker needs its own typed operation and an actual `O_RDONLY` descriptor adapter: the installed local7 launcher and Darwin descriptor/FUSE classification currently require `O_RDWR`. Merely adding a `ro` option cannot qualify that boundary. Keep current attachment binding, ordinary-user worker credentials, normal unmount/worker-exit/eject transitions and explicit uncertainty. The [existing-NTFS evidence](evidence/existing-ntfs-next.md) records the precise adapter changes and owned-image proof still needed. Automatic dispatch and existing-volume write admission remain unavailable.

For ext-family mounts, upstream fuse2fs 1.47.4 fails the unmodified Darwin build at a duplicate `EUCLEAN`/`EIO` switch case. More importantly, it starts with write access even for a requested `ro` mount; on clean input, `norecovery` does not prevent mount-count/time updates. The passing library experiment bypasses those paths with an inherited read-only descriptor and conservative feature/state checks. Before a Finder mount can be offered, adapt that immutable-source boundary, refuse unsupported/unclean/external-journal states, retain checksum validation and qualify actual mount flags, known file bytes, write refusal, normal unmount and worker exit. Read-write mounting is a separate capability; upstream fuse2fs does not use the journal for its writes.

The selected Btrfs read-only source requires Darwin type/byte-order portability work and dependency resolution. It also needs explicit feature/log-state admission, EOF handling for truncated reads, and retained-descriptor ownership instead of reopening saved device paths. Checksum, compression, subvolume and RAID code in the upstream reader is not macOS qualification; begin any future fixture proof with a bounded single-device read-only subset. Encryption, multi-device/RAID and missing-device recovery are not enabled. [Linux provider evidence](evidence/linux-filesystems.md) preserves exact sources, license distinctions, local compiler failures and the passed ext-family file subset.

## Format versus partition versus mount

The operation planner uses explicit scopes:

| User action | Storage effect | Required target and policy |
| --- | --- | --- |
| Mount read-only | Makes existing files accessible without permitting filesystem writes through the mount | Existing recognized volume; qualified read-only behavior |
| Enable writing / mount read/write | Uses a provider to expose an existing filesystem with write access | Existing clean compatible volume; provider and device checks; no formatting |
| Reformat selected partition | Replaces filesystem contents inside one existing ordinary partition | Selected eligible partition plus physical-parent identity; sibling contents preserved; no APFS container reinterpretation |
| Erase whole device | Replaces partition map and creates the selected new filesystem arrangement | Eligible physical whole disk; show all affected volumes and explicit scheme |
| Eject | Flushes/unmounts all relevant volumes and releases the device | Whole device; busy/dissent is an error to resolve, not permission for force |

`diskutil eraseVolume` and `eraseDisk` describe different destructive scopes [S4]. APFS volumes, containers, partitions, and physical disks are not interchangeable. For version 1, reformat-in-place is limited to supported simple partitions; complex APFS layouts require a separately designed operation or a clearly confirmed whole-device erase.

Formatting destroys access to existing data and is not a backup, filesystem conversion, or secure sanitization. Quick format does not promise that old data is unrecoverable. Full-device overwrites do not guarantee SSD/flash sanitization because controllers may remap physical storage. Secure erase is outside version 1.

Whole-device NTFS formatting requires both a valid partition table and NTFS structures in the intended partition. The formatter does not get to select or repartition a device independently. A helper-created plan must specify the physical device identity, partition type, offsets, size, filesystem, label, and formatter parameters. If partition creation succeeds and formatting fails, report “Incomplete format”; rediscover the device and require a new explicit operation. Do not claim rollback or automatically erase again.

## Filesystem choice and geometry

### FAT32 and exFAT

FAT32's maximum ordinary file size is **4,294,967,295 bytes (4 GiB minus one byte)**. A 4 GiB file does not fit, regardless of remaining free space. Warn at format selection and reject oversized files during any future in-app transfer preflight. Finder owns its own copy errors after a system mount.

The familiar 32 GB FAT32 boundary is an operating-system formatter/UI recommendation or restriction, not the FAT32 on-disk file-size limit or a universal volume-size limit. Apple recommends MS-DOS (FAT) for Windows volumes at or below 32 GB and exFAT above that [S1]. Windows formatter behavior varies by version and interface; do not hardcode “Windows cannot use FAT32 above 32 GB.” FAT32 volumes above that size require qualified geometry and a demonstrated target-device need. Prefer exFAT for general large-file exchange.

FAT32 and exFAT do not provide the same journaling, ownership, permission, and metadata semantics as NTFS or APFS [S8]. The UI must not promise that copying files preserves every Mac or Windows attribute. Labels, character restrictions, normalization, filename collisions, and timestamp precision belong in provider validation rather than generic string truncation.

When the user selects FAT32, choose a verified FAT32 format personality; do not accept a generic “MS-DOS” result that became FAT16 due to geometry. The system `newfs_msdos` manual documents explicit FAT types [S5]. After formatting, reprobe the actual result and report a mismatch as failure.

### Partition schemes and sector sizes

- Use GPT for ordinary modern Mac/Windows data-drive presets. Offer MBR only for a clearly labeled compatibility preset and a qualified size/geometry combination. Apple Partition Map and hybrid MBR/GPT are outside version 1 [S3]. Formatting a data disk does not make it bootable.
- MBR's address fields are 32-bit sector counts/addresses. Its familiar approximately 2 TiB boundary assumes 512-byte logical sectors. A 4 KiB logical sector changes the arithmetic but does not establish compatibility with old TVs, consoles, firmware, or operating systems. Reject a scheme/geometry combination that cannot represent the intended extents; never truncate capacity.
- Distinguish logical sector size, physical sector size, allocation-unit size, and transfer alignment. Include 512n, 512e, and 4Kn only as each is qualified. Bridge-reported geometry may differ from drive-native geometry.
- Compute minimum/maximum format size and cluster-size choices using the selected formatter/version, filesystem rules, scheme, OS, and target compatibility preset. The theoretical filesystem maximum is not the app's supported maximum. Record tested bounds in the local qualification record.
- Do not let NTFS tool autodetection silently substitute 512-byte sectors when geometry is unknown. The upstream formatter documents such a fallback [S7]; the helper must require known geometry or deny the plan.
- Use formatter defaults only where those defaults are qualified for the selected geometry. Advanced cluster-size fields are deferred. The NTFS formatter's possible values and compression interactions vary with version; record the actual output rather than copying an internet table into UI logic.

## Practical personal NTFS baseline

### Selected engine: NTFS-3G and ntfsprogs

Upstream identifies NTFS-3G as a read/write NTFS implementation for macOS among other platforms. Its drivers, tools, and `libntfs-3g` are GPL-2.0-or-later; fuse-lite has a separate LGPL license [S6]. Pin a suitable source release or a documented trustworthy package, record the build and local path, and retain a reproducible setup recipe for the user's architecture. A Homebrew formula or third-party tap is a package candidate, not proof that its executable is compatible or safe to run as root. Verify provenance, ownership, dependencies, and version before qualification. Personal private use does not require publishing this app or its local changes.

Keep filesystem code out of the GUI and long-lived privileged helper. The helper owns identity validation and permission to access the selected raw partition; a narrowly scoped NTFS-3G worker handles filesystem work through the selected macFUSE backend. Any filesystem parser handles untrusted on-disk bytes. The provider cannot request arbitrary command execution from the helper. Privileged execution must use a pinned, protected dependency location, not blindly execute a user-writable package-manager binary; record and validate the complete dependency chain.

The GUI remains native Swift/SwiftUI while delegating filesystem mechanics to existing tools. Local signing and installation must satisfy the helper's and backend's actual requirements. There is no requirement to engineer a new NTFS implementation or an installer suitable for other people's Macs.

### Selected bridge: locally installed macFUSE

macFUSE supplies FUSE integration; NTFS-3G supplies NTFS. Use the official local macFUSE installation and a compatible NTFS-3G build as the first proof path. The official site currently advertises macFUSE 5.4.0 (7 September 2026), Apple silicon/Intel, and macOS 12 or later for the package [S10]. It has a kernel backend and an FSKit backend. These package-level statements do not establish NTFS compatibility on the user's current OS.

The original bridge-selection sequence below is retained for a changed stack.
The current macFUSE 5.4.0 kernel backend is already installed and approved, and
the protected fresh-NTFS subset is recorded above. The earlier FSKit attempt was
not qualified. Do not reinstall working dependencies or repeat setup merely
because this sequence describes the initial investigation.

1. Record the current macOS build, architecture, installed provider versions, source/package identity, paths, signatures, ownership, and other installed NTFS drivers. Do not install or activate an unknown combination merely because a command is present.
2. Determine whether the exact NTFS-3G build can use macFUSE's FSKit backend for raw-device NTFS on this host. If available, prefer it to avoid kernel-extension setup. Confirm actual backend selection rather than assuming a default.
3. If that combination is unsupported or fails the integrity proof, evaluate the macFUSE kernel backend on this host. Record its real setup requirements and obtain the user's decision if a security-policy change is necessary. Do not silently switch backends or settings.
4. On designated disposable media, prove clean formatting separately from existing-volume mounting, then perform Finder create/read/write/rename/delete, flush, clean eject, and Windows verification. Being able to list a directory is insufficient.
5. Select the working backend explicitly and save the local qualification record. Treat an unproved combination as unavailable; preserve native read-only NTFS access where safe.

The current macFUSE homepage promotes the FSKit backend for supported filesystems on macOS 26; its wiki and newer release notes contain different generations of feature detail. Pin and test the exact backend/version rather than treating documentation snapshots as guarantees [S11]. Apple's FSKit framework documentation lists macOS 15.4 availability [S9]; that does not mean this NTFS stack works on every OS from 15.4 onwards.

The kernel backend on Apple silicon can require Recovery, Reduced Security, user-approved kernel-extension loading, and restart. The FSKit backend avoids the kernel-extension security setup. Never claim that all macFUSE installs require Reduced Security, or that selecting FSKit automatically makes NTFS-3G work. Neither route requires the app to instruct users to disable SIP or Gatekeeper.

macFUSE's license differs from NTFS-3G's GPL license [S12]. It is an acceptable candidate for this personal local design, with the distinction recorded accurately. Its commercial distribution restrictions belong to a future redistribution decision, not the app's current acceptance gates.

### Optional alternatives, only if needed

FUSE-T documents user-space NFS/SMB/FSKit backends [S13], and its current binary license permits non-commercial use [S14]. It is an optional fallback research candidate. A network-style backend introduces its own Finder, permissions, visibility, caching, locking, disconnect, and local-service exposure concerns. All require qualification for raw-device NTFS use. Do not infer NTFS compatibility from its FUSE API claim or describe it as a wholly open-source dependency.

FSKit supplies a user-space filesystem-extension framework, not an NTFS driver [S9]. A project-owned bridge would be a substantial optional experiment only if existing providers fail and the user wants that engineering effort. It is **not a prerequisite for this app**, and building a new NTFS driver is outside the plan.

A locally licensed commercial NTFS driver can also be an optional fallback if the user later chooses it. Prefer documented integration or detection of system-level mounts. Do not silently take over another installed driver, rely on private vendor commands, or assume a retail license includes an SDK. No commercial provider is selected or qualified.

## Provider capability contract

At runtime, resolve capabilities from a validated provider manifest plus observed device/volume state. An installed executable, successful process exit, or filesystem label is not enough. A proposed record contains:

| Field | Meaning |
| --- | --- |
| Identity | Provider ID, exact version/build, source revision, executable hash and code-signing requirement |
| Platform bounds | Supported OS builds/versions, architecture, selected backend, required approvals/entitlements |
| Operations | Separate format, read-only mount, read/write mount, unmount, eject, health-probe support |
| Geometry/features | Qualified sector sizes, partition schemes, capacities, filesystem features, metadata semantics |
| Preconditions | Required clean state, protection flags, helper readiness, installation/approval state |
| Availability | `available`, `notInstalled`, `approvalRequired`, `unsupportedPlatform`, `unsupportedVolume`, `conflict`, `failedQualification`, or `unknown` |
| Evidence | Local qualification record, test runs, known limitations, invalidated combinations |

Unknown or mismatched evidence disables that operation. A provider update, changed backend, changed signature, or unsupported OS invalidates the previously cached writable capability. The UI explains why an action is unavailable and can still expose independently qualified native read-only access.

Resolve competing NTFS implementations before mounting. Never let two providers open the same raw volume for writing. A currently mounted Apple read-only NTFS volume must be unmounted successfully before a qualified writer acquires it. Scope any Disk Arbitration claim/approval coordination to the active operation; never install a global automount takeover or edit system files as an implementation shortcut. Confirm actual mount flags, filesystem/provider identity, and mount-to-device ancestry after mount. “Requested read/write” and “mounted writable” are different states.

Permission mapping must represent the requesting user, not make every file writable by everyone because a privileged process mounted it. NTFS-3G's upstream defaults need explicit review [S6]. Qualify owner mapping, ACL behavior, Finder writes from a standard user account, and absence of unintended cross-user access. Do not blindly add broad access options.

## Fail-closed existing-volume policy

| Detected condition | Required behavior |
| --- | --- |
| Clean, recognized, qualified NTFS feature set | Offer writing only through the qualified provider; keep native read-only available where safe |
| Dirty journal, improper shutdown, inconsistent metadata, or unknown cleanliness | Deny write mount; offer Windows repair/shutdown guidance; allow read-only only if separately determined safe |
| Hibernated Windows / Fast Startup state | Deny write mount; explain that Windows must resume and shut down fully; never delete the hibernation file |
| BitLocker or other unrecognized encryption | Deny preserved-content mount/write/decryption; do not ask for keys the app cannot use. A separately confirmed eligible whole-device erase may replace all contents; no implicit conversion or unlock |
| EFS-encrypted files, unsupported reparse points, WOF/plugin-dependent compression, or unknown NTFS features | Do not claim ordinary access or complete metadata preservation; deny unsafe writes/unsupported operations and surface a precise limitation |
| Hardware read-only, media failure, detached/replaced device, or identity mismatch | Stop or deny operation and rediscover; no automatic force/retry against a reused BSD disk number |
| Busy mount / competing driver | Explain and resolve conflict; no forced unmount as routine recovery |

NTFS-3G documents `recover` as a default that clears the Windows logfile and may cause inconsistencies; the baseline must explicitly choose and test `norecover` or equivalent no-repair behavior [S6]. The app must not use `remove_hiberfile`, force options, `ntfsfix`, or implicit repair to make a write mount succeed. A read-only fallback is a separately reported state, never success for “Enable writing.” A formatter's preflight/probe mode must also be shown to avoid mutation before it is used on the user's data drives.

## Qualification spike and local acceptance

All disk-writing tests below are future work on explicitly designated disposable media or isolated test images. This document does not authorize writes to attached user disks. Test fixtures must include independent expected hashes and Windows-generated volumes; malformed media testing runs with appropriate isolation.

| Gate | Proof required | Go/no-go rule |
| --- | --- | --- |
| Q0 — Local dependency readiness | Pinned NTFS-3G/ntfsprogs and official macFUSE identity, host architecture/build, trusted protected execution paths and dependencies, reproducible local setup notes | No-go if executable identity/ownership is unsafe, dependencies are missing, or actual host compatibility is unknown |
| Q1 — Mount path feasibility | On the user's Mac, configure the intended macFUSE backend; mount disposable NTFS; perform Finder create/read/write/rename/delete; cleanly unmount and remount | No-go if proof depends on undocumented/private hooks, uncontrolled shell execution, an unapproved security change, or an unavailable platform capability |
| Q2 — Identity and privilege safety | Standard-user GUI/helper boundary; wrong disk rejection; disconnect/reconnect and BSD-name reuse; mount races; locked/read-only media; authenticated XPC callers; controlled mount paths | Any unintended target write or privilege bypass blocks real-drive use |
| Q3 — Formatter interoperability | GPT/MBR cases needed by the user; relevant 512n/512e/4Kn geometry; quick format; labels; actual test-drive sizes; reprobe on Mac and Windows | Format is available only for tested combinations independently recognized correctly by both OSes |
| Q4 — Data and metadata integrity | Copy deterministic random data, empty files, many small files, >4 GiB files, deep trees, Unicode/collision cases; hash after flush, eject, remount and Windows round trip; verify required timestamps/attributes/ACL behavior | Zero unexplained content mismatch; unsupported semantics documented and blocked where necessary |
| Q5 — Failure behavior | Busy files, disk-full/ENOSPC, short writes, provider crash, app/helper restart, cable loss, sleep/wake, canceled mount, stale approval, dirty/hibernated/encrypted fixtures | No silent success, no automatic repair, no accidental replay; clear incomplete/unknown states and safe rediscovery |
| Q6 — Local setup and change qualification | Repeatable local helper/dependency setup, approval, update/uninstall behavior, coexistence with other installed drivers, and current-host version record | Capability enabled only for the tested tuple; relevant OS/provider/backend updates require a fresh smoke/integrity check; no unnecessary multi-OS certification |
| Q7 — Personal workflow acceptance | Finder visibility and ownership, responsive UI, bounded-memory copy workloads, useful sustained throughput, readable errors, clear limits | The NTFS workflow is complete only when format → write → flush → eject → Windows read passes on the user's test drive |

Q4 must distinguish features tested for ordinary file-copy interoperability from full Windows NTFS semantics. A successful regular-file test does not qualify EFS, NTFS ACL fidelity, alternate data streams, sparse files, hard links, junctions, reparse points, compression plugins, or application-specific locking. Make each feature an explicit tested capability, documented limitation, or exclusion.

Qualification evidence includes source revisions, build flags, binary hashes/signatures, provider/backend choice, hardware and USB bridge identifiers, logical/physical sector sizes, partition map, OS builds, input fixture identity, operation logs, hashes before/after the Windows round trip, and the adjudicated outcome. Redact personal filenames and serial numbers in exported diagnostics.

**NTFS local acceptance:** enable the personal format-and-write workflow after Q0–Q7 pass for the selected NTFS-3G/macFUSE combination on the user's Mac. Native FAT32/exFAT/APFS milestones are useful but do not complete the user's NTFS goal. If the primary combination fails, record the failure and investigate an existing alternative backend/provider. Do not turn that failure into an automatic requirement to build a custom NTFS driver or quietly substitute exFAT.

## Optional future redistribution considerations

This section has no effect on the stated personal-use completion criteria. If the user later distributes the app, revisit the dependency source inventory, corresponding-source/license obligations, code signing/notarization, packaging, updates, and supported-host scope at that time. Process isolation is not automatically an exemption from GPL obligations. macFUSE's current license restricts commercial binary bundling and explicitly includes automated download/installation in commercial software without prior written permission [S12]. FUSE-T's current binary license likewise requires commercial licensing for commercial use/bundling [S14]. Do not claim either complete stack is wholly open source. These concerns are future distribution work, not a reason to replace the practical personal setup with a new bridge.

## Source ledger

Sources were read on **26 September 2026**. Links to moving branches/wiki pages can change; qualification must archive/pin the exact source and license documents used. No downloaded package was installed and no disk was mounted, formatted, repaired, or otherwise written during this research.

| ID | Source | What it establishes / limit |
| --- | --- | --- |
| S1 | [Apple: File system formats available in Disk Utility](https://support.apple.com/guide/disk-utility/file-system-formats-dsku19ed921c/mac) | APFS, FAT/exFAT and the 32 GB recommendation; not an exhaustive current `diskutil` capability matrix |
| S2 | [Apple: If you can’t move or copy an item](https://support.apple.com/guide/mac-help/if-you-cant-move-or-copy-an-item-mchlp1770/mac) | Explicitly describes built-in Mac NTFS drives as read-only |
| S3 | [Apple: Partition schemes available in Disk Utility](https://support.apple.com/guide/disk-utility/partition-schemes-disk-utility-mac-dsku1c614201/mac) | GPT, MBR, APM purposes; device-specific capacity compatibility still needs qualification |
| S4 | Local Apple `diskutil(8)` manual, read using `man diskutil` | `listFilesystems -plist`, `eraseDisk`, `eraseVolume`, APFS distinctions; no commands from the manual were executed |
| S5 | Local Apple `newfs_msdos(8)` manual, read using `man newfs_msdos` | Explicit FAT12/16/32 selector and sector/cluster parameters; this host's manual reports macOS 27.0 and is not proof for every supported OS |
| S6 | [NTFS-3G README](https://github.com/tuxera/ntfs-3g/blob/a784bbad0f3af595146427f27ed85ce0ea7e4257/README) and [mount manual](https://github.com/tuxera/ntfs-3g/blob/a784bbad0f3af595146427f27ed85ce0ea7e4257/src/ntfs-3g.8.in) | Engine license, feature statements, hibernation, `norecover`, dangerous default recovery behavior; fetched `edge` resolved to this revision, not yet a selected local build |
| S7 | [NTFS-3G mkntfs manual](https://github.com/tuxera/ntfs-3g/blob/a784bbad0f3af595146427f27ed85ce0ea7e4257/ntfsprogs/mkntfs.8.in) | Formatter purpose, quick format, geometry options/fallbacks; not macOS build/runtime qualification |
| S8 | [Microsoft: File system functionality comparison](https://learn.microsoft.com/en-us/windows/win32/fileio/filesystem-functionality-comparison) | FAT32 file-size category and filesystem semantics; broad theoretical tables are not app-supported capacity promises |
| S9 | [Apple: FSKit](https://developer.apple.com/documentation/fskit) | User-space filesystem app extensions, framework availability and resource model; supplies no ready-made NTFS writer |
| S10 | [macFUSE home](https://macfuse.github.io/) and [5.4.0 release notes](https://macfuse.github.io/2026/09/07/macfuse-5.4.0.html) | Current upstream package/backends and changing FSKit behavior; release existence does not qualify the app |
| S11 | [macFUSE Getting Started](https://github.com/macfuse/macfuse/wiki/Getting-Started) and [FUSE Backends](https://github.com/macfuse/macfuse/wiki/FUSE-Backends) | Backend distinction, kernel setup and FSKit limitations; cross-check version-specific release notes because wiki details may lag |
| S12 | [macFUSE license](https://github.com/macfuse/macfuse/blob/release/macfuse/LICENSE.txt) | License distinction and commercial bundling/automated-install restriction; not a blocker for this stated personal local setup |
| S13 | [FUSE-T README](https://github.com/macos-fuse-t/fuse-t/blob/main/README.md) | Candidate backend architecture and feature claims; no NTFS compatibility evidence obtained |
| S14 | [FUSE-T binary license](https://github.com/macos-fuse-t/fuse-t/blob/main/License.txt) | Commercial licensing requirement; does not establish complete implementation source availability |

Outstanding work is a trusted NTFS-3G build/package and macFUSE backend proven together on the user's actual macOS build, protected local dependency setup, live provider conflict handling, and the hardware/integrity checks above. These remain OPEN rather than being inferred from upstream marketing or generic API availability. A project-owned FSKit bridge and public redistribution are not on the critical path.
