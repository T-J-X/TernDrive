# Native filesystem provider evidence

Status: **PASSED OWNED-IMAGE SUBSETS; PRODUCTION NATIVE FORMATTING BLOCKED**. Updated 2026-09-27.

## 2026-09-27 native mount handoff with retained descriptors

The new opt-in [native pin-handoff harness](../../Tests/ProviderQualification/Native/qualify_native_pin_handoff.py)
passed **FAT32 and exFAT** on macOS 27.2 `26B5091g`, as ordinary user **501**.
It reuses the private, freshly generated 512 MiB image and fixed two-partition
fixture described below: a 256 MiB target, a 128 MiB nonzero sibling, and no caller-supplied
device or path. No physical target, root operation, installed binary, helper
registration, or system setting changed.

Each case formatted through the existing exclusive **raw partition** descriptor,
then retained the whole raw read pin while closing the exclusive target and
opening a **block partition read-only** pin. Independent image association,
whole/partition IOMedia registry IDs, parent/extent, node inode/device numbers,
and descriptor access flags were checked after this handoff and before/after
every public Disk Arbitration request. Read-only acquisition is not mutation;
any intervening replacement is refused before dispatch.

Both pins survived all five callbacks: writable mount, target unmount, read-only
mount, target unmount, and whole-device unmount. Callback-time descriptor facts
matched their originals. `fstatfs` independently observed the exact source device,
native `msdos`/`exfat` filesystem, filesystem ID, mount path, requested access, and
owner UID 501. Ordinary-user creation/write/`fsync` of the 1,048,832-byte corpus
passed; its SHA-256 matched after native read-only remount. Complete sibling,
both GPT copies, and all bytes outside the target matched before/after format
and after the mount cycle; independently observed extents/types also matched.

Cleanup normally unmounted the whole owned image while both pins remained live,
then closed them and acquired/revalidated an exclusive whole raw descriptor.
Terminal consuming `DKIOCEJECT` succeeded; the image association disappeared and
only the exact retained generated file was removed. No pathname-addressed eject
fallback exists. An accepted DA request is waited for without killing it or
discarding its callback/pins at a deadline.

- [Passing two-case report](../../Tests/ProviderQualification/Native/Evidence/2026-09-27-272-native-pin-handoff.json).
- [Initial raw-partition-pin refusal and exact-fixture recovery](../../Tests/ProviderQualification/Native/Evidence/2026-09-27-272-native-raw-pin-refusal.json).

The first FAT32 experiment retained a **raw** target read descriptor. Native
mounting returned success, but `fstat` on that raw partition descriptor then
returned `EBADF`; the raw whole pin remained usable. A subsequent normal unmount
with another raw target pin reproduced the result. This did not justify reopening
names and assuming retention. A new **block** target pin instead survived native
mount and unmount; that exact first fixture was normally unmounted and descriptor
ejected with independently revalidated original registry IDs. Its failed record
and successful cleanup remain explicit. The final two-case report uses new images.

Seven new [pure containment tests](../../Tests/ProviderQualification/Native/test_pin_handoff_containment.py)
passed: changed registry, changed node identity, write-capable mount pins, unknown
DA operations, and absent opt-in/arbitrary target arguments are refused. Closed
output pipes and run-loop wrapper errors cannot end an accepted callback wait.
Independent review identified that logging-error ownership path; it was corrected
and the final two-format image run passed again. These tests are separate from
the real filesystem results.

```sh
python3 -m unittest discover -s Tests/ProviderQualification/Native -p test_pin_handoff_containment.py -v
python3 Tests/ProviderQualification/Native/qualify_native_pin_handoff.py --run-owned-images
```

### Upstream retention source and remaining limits

The [previously pinned Apple IOStorage source](../../Tests/ProviderQualification/Native/Evidence/2026-09-26-iostorage-source.json)
was reread with its exact `IOMediaBSDClient.cpp` SHA-256 verified. In that revision,
ordinary [termination](https://github.com/apple-oss-distributions/IOStorageFamily/blob/7edb88fbae296fb7c8ce2f64e115e116e566d51c/IOMediaBSDClient.cpp#L393-L404)
marks an open minor obsolete rather than removing it. Such non-orphaned minors
remain assigned and continue to [retain their anchor](https://github.com/apple-oss-distributions/IOStorageFamily/blob/7edb88fbae296fb7c8ce2f64e115e116e566d51c/IOMediaBSDClient.cpp#L3879-L3898)
until the relevant last close. A whole descriptor preserves its whole minor and
disk-unit anchor; a partition descriptor separately preserves its minor. Merely
retaining an `io_service_t` or `DADiskRef` does not increment BSD open counts.

`DKIOCEJECT` and `DKIOCFORMAT` are different: they explicitly mark the issuing
slot orphaned. The upstream [minor-update path](https://github.com/apple-oss-distributions/IOStorageFamily/blob/7edb88fbae296fb7c8ce2f64e115e116e566d51c/IOMediaBSDClient.cpp#L3773-L3833)
can rebind an obsolete orphaned slot before that FD closes. The harness therefore
consumes its terminal eject descriptor, and never calls `DKIOCFORMAT`.

These are **upstream source conclusions**, not proof that the current host is
built from those bytes. The passing host test proves coexistence across these
normal native mount/unmount callbacks; it does **not** inject external removal,
hot-plug/name reuse, or a competing privileged repartition. Root/helper execution,
authenticated-principal ownership handoff, broader sizes/sectors, busy/timeout
faults, physical media, Finder/app transfer integration and Windows round trips
remain separate qualifications. Native production gates were not changed.

The concrete next executor can use the existing typed FAT32/exFAT partition plan,
raw descriptor formatting, and this separately validated block-pin mount lifetime
inside the existing durable coordinator. It must preserve the ordinary-user
ownership result when integrated with the privileged helper; this user-context
test alone does not qualify a root-originated native mount.

## 2026-09-27 macOS 27.2 descriptor partition proof

Observed runtime: macOS **27.2 `26B5091g`**, arm64; Xcode 27.0 `27A5252f`,
Swift 6.4 `swiftlang-6.4.0.33.1`. These new records do not relabel the older
27.0 evidence. The parent verified this implementation agent's session metadata
as `gpt-6-astra`, effort `ultra`.

The new [descriptor harness](../../Tests/ProviderQualification/Native/qualify_descriptor_partitions.py)
creates a private, nonce-named **512 MiB raw file**. While unattached, it writes a
fixed GPT with a 256 MiB target at byte 1,048,576 and a 128 MiB sibling at byte
270,532,608. Every sibling byte contains nonce-derived nonzero data. The target
already has the correct GPT type; no type/geometry changes are part of the format.
The sibling is a data-bearing unformatted fixture partition, not a claimed mounted
filesystem preservation test.

After binding the exact image association, whole and target registry identities,
geometry and descriptor device/inode/rdev, the harness retains a read-only whole
raw descriptor and an `O_EXLOCK` raw target descriptor. Native formatter children
inherit **only `/dev/fd/3` as the target operand**, with fixed argv/environment,
and are waited for without a kill timeout. A durable commitment marker precedes
launch; a precommit stop launches nothing. Competing target readers/writers and
whole writers returned `EBUSY` before and after formatting. Whole readers are
allowed by the read pin. This does not claim universal exclusion against explicit
shared-lock or hostile privileged writers.

| Case on 27.2 | Observed result |
| --- | --- |
| FAT32 `newfs_msdos -F 32 -v FATPROOF /dev/fd/3` | Passed initial format, user write, normal unmount/read-only remount/hash, **second reformat of the populated filesystem**, old-corpus removal and another verified write/remount cycle |
| exFAT `newfs_exfat -R -v EXFATPROOF /dev/fd/3` | Passed the same two cycles; `-R` derives fresh layout rather than retaining old exFAT parameters |
| Journaled HFS+ `newfs_hfs -J -v HFSPROOF /dev/fd/3` | Refused, exit 1: `cannot create filesystem on /dev/r3: No such file or directory`; no pathname fallback |
| APFS `newfs_apfs -i -v APFSPROOF /dev/fd/3` | Separate fresh-partition feasibility passed with an unencrypted synthesized volume, user write and verified read-only remount; **existing APFS container editing was not tested or enabled** |

For each successful cycle, SHA-256 of the **complete sibling**, protective MBR
and primary GPT, backup GPT, and **all bytes outside the target partition** matched
before/after formatting and after the mount cycle. Partition extents and types
matched independently observed IOMedia/diskutil layouts. The 1,048,832-byte corpus
matched `dd7e5c49d123e860c8bb7016bada722b5d0baa37ef8b19d5e270cf2a3000c31d`
after read-only remount. Normal unmount/eject and owned-file deletion succeeded
for the passing and refused cases; no physical media, root action, registration,
installed helper or installed provider was changed.

Exact reports:

- [FAT32/exFAT two-cycle proof and HFS+ refusal](../../Tests/ProviderQualification/Native/Evidence/2026-09-27-272-descriptor-partitions.json).
- [APFS fresh-partition proof](../../Tests/ProviderQualification/Native/Evidence/2026-09-27-272-apfs-descriptor.json).
- [Initial APFS mount measurement failure](../../Tests/ProviderQualification/Native/Evidence/2026-09-27-272-apfs-store-mount-refusal.json): formatting and preservation passed, but trying to mount the physical store was refused. The corrected harness discovers the exact synthesized volume backed by the owned image, then mounts that volume.
- [Whole-file creation baseline on 27.2](../../Tests/ProviderQualification/Native/Evidence/2026-09-27-272-owned-file-images.json): all four native formats passed ordinary-user writes, read-only remount/hash and normal eject through the existing `hdiutil create` file-addressed harness. In particular, HFS+ file-image creation passes while its raw descriptor formatter remains blocked.

Apple's public [newfs_hfs source](https://github.com/apple-oss-distributions/hfs/blob/main/newfs_hfs/newfs_hfs.c)
strips the operand to its basename and prepends `/dev/r`; the local manual and
usage expose no supported writable regular-file/descriptor mode. Source fetched
for this comparison had SHA-256
`af2c68ca6d5ea469982d085ea231734a3d4b7867ddb4324ede321acd1a4807c3`.
This is source corroboration of the observed refusal, not proof that the host
binary was built from that exact source revision. Apple's binary was not patched.

`NativeDescriptorFormatPlanner` now produces typed fd-3-only FAT32/exFAT commands
for existing partitions whose GPT type already matches. It rejects whole-device
scope, type changes even when reviewed, HFS+, APFS and NTFS; it does not execute
processes or enable physical formatting. APFS remains a separate feasibility
result until a reviewed lifecycle distinguishes fresh creation from excluded
container editing. Native helper integration and protected installed execution
remain unqualified. The current path-addressed native plans and production DA
gates were not relaxed.

Validation: **13 Python containment/fixture tests passed**; a separate
`.build/native-272` Swift build and **35 FilesystemProviders tests passed**. The
new tests cover fixed GPT header/table CRCs, exact two-partition geometry, full
sibling/backup-map hash coverage, attached-file construction refusal, no-launch
precommit cancellation, fd-only command construction, scope refusal and type-change
refusal. No mocked test result is counted as filesystem qualification.

Reproduce only on new owned images, as the ordinary user:

```sh
python3 -m unittest discover -s Tests/ProviderQualification/Native -p 'test_*containment.py' -v
python3 Tests/ProviderQualification/Native/qualify_descriptor_partitions.py --run-owned-images
python3 Tests/ProviderQualification/Native/qualify_descriptor_partitions.py --run-owned-images --apfs-descriptor-probe
swift test --package-path Packages/MacNTFSCore --scratch-path .build/native-272 --filter FilesystemProvidersTests
```

The three-format run intentionally exits nonzero while HFS+ refuses the descriptor;
inspect per-case results. No caller-supplied target/path, root mode or physical
device option exists. The accepted subset is 512-byte logical sectors, these
image sizes and tool hashes, user-context image mounts and these labels. It is
not privileged helper execution, physical-device qualification, Finder/app copy
testing, power-loss behavior or Windows FAT32/exFAT interoperability.

## Historical 2026-09-26 host and tools

Before and after the user's reboot: macOS 27.0 `26A428`, arm64; Xcode 27.0
`27A5252f`; Swift 6.4 `swiftlang-6.4.0.33.1`, Clang `2100.3.33.1`.
`/usr/sbin/diskutil` SHA-256:
`81c90e225c6c28f812d2f2563be7fefa630266b592ca2fe02fe590fd67fca5ac`.
The implementation/review agent's actual runtime metadata reports `gpt-6-astra`
with `ultra`, rechecked after resumption.

The installed native tools advertise explicit FAT32, exFAT, APFS, and journaled
HFS+ personalities. The manual distinguishes whole-disk from partition erase,
documents normal Disk Arbitration dissent, and describes `mount readOnly`.
Availability and “ownership required” wording do not prove physical-device
exclusion. Disk Arbitration claims remain cooperative.

## Current reproducible image proof

Run from the repository root as the signed-in user:

```sh
python3 -m unittest discover -s Tests/ProviderQualification/Native -p test_containment.py -v
python3 Tests/ProviderQualification/Native/qualify_owned_images.py --run-owned-images
```

Eight non-destructive containment tests passed. They reject inode/symlink
replacement, unrelated image association, reused BSD names with changed registry
identity, physical media behind a matching locator, and cleanup after lost
identity. Destructive device commands are refused even with apparently valid
identity and even when the caller omits a destructive flag.

Four whole-image cases passed using the revised file-addressed creation path:

| Filesystem | Image creation | Write/flush/read-only remount/hash | Normal unmount/eject |
| --- | --- | --- | --- |
| FAT32 | Passed; exact FAT32 personality | Passed | Passed |
| exFAT | Passed | Passed | Passed |
| APFS | Passed; unencrypted single volume | Passed | Passed |
| Journaled HFS+ | Passed | Passed | Passed |

The [current machine record](../../Tests/ProviderQualification/Native/Evidence/2026-09-26-owned-file-images.json)
contains the exact harness hash, generated fixture identities, commands, actual
filesystem/mount observations, media extents, hashes, and successful cleanup.

Each fixture is a newly generated 512 MiB image in a private directory. Formatting
uses `hdiutil create -size 512m -layout GPTSPUD -fs … -type UDIF` addressed only to
its new **file path**. No `eraseDisk`, `eraseVolume`, or `partitionDisk` command can
execute through the current harness. Selected-partition execution is blocked.

The 1,048,832-byte deterministic corpus has SHA-256
`dd7e5c49d123e860c8bb7016bada722b5d0baa37ef8b19d5e270cf2a3000c31d`.
Ordinary user file APIs wrote the bytes, `fsync` flushed them, and the hash was
verified after normal unmount and explicit read-only remount. This does not test
the app's transfer service, Finder, or Windows interoperability.

No target paths, devices, mount destinations, or arbitrary options are accepted.
The harness binds file inode/private permissions, exact `hdiutil` image association,
whole IOMedia registry ID, virtual Disk Image classification, and media size,
revalidating before device actions and cleanup. Writes use an open directory and
verify its live mount/device mapping. Signals request stopping after the current
case; no arbitrary format timeout kills a child. Lost identity retains uncertain
artifacts. macOS 27 deprecates `hdiutil` creation/attachment in favor of `diskutil
image`; these still-available interfaces are the exact ones tested here.

## Shared Disk Arbitration boundary

The opt-in Swift test creates and identifies its own ExFAT image and invokes the
same internal OS backend as production policy:

```sh
MACNTFS_RUN_OWNED_IMAGE_EJECT=1 swift test --package-path Packages/MacNTFSCore \
  --filter ownedImageNormalDiskArbitrationEject
```

The extended test passed after reboot in 2.974 seconds. It observed the initial
writable mount, normally unmounted the partition, mounted it read-only and checked
`fstatfs`'s `MNT_RDONLY` flag and actual source device, normally unmounted again,
mounted it read-write and checked the cleared flag, then unmounted the whole image.
Wrong registry identity was refused; the OS eject callback succeeded, the image
association disappeared, and the owned file was removed. The
[test output](../../Tests/ProviderQualification/Native/Evidence/2026-09-26-da-mount-eject.txt)
records this exact shared-backend run.

Production policy still rejects virtual images. The fixture reaches only the
shared OS boundary through `@testable import`; it adds no production image bypass.
DA reports protocol `Virtual Interface` and model `Disk Image`, whereas diskutil
reports `BusProtocol = Disk Image`. An initial guard incorrectly equated these
schemas and safely refused before issuing DA operations. Uncertain fixtures were
retained without forced device-name cleanup.

## Historical observations and harness correction

The [earlier seven-case record](../../Tests/ProviderQualification/Native/Evidence/2026-09-26-owned-images.json)
preserves observed whole-image and selected-partition bytes/layout results.
FAT32/exFAT/HFS+ selected-partition cases preserved both extents and sibling bytes;
HFS+ changed only its reviewed target type to Apple_HFS.

**Those device-format runs are not accepted as safety qualification.** Independent
review reproduced the interval between final device-name revalidation and a tool
reopening `/dev/diskN`. Retaining the backing file does not retain an attachment:
concurrent detach/name reuse could redirect a destructive call. The current
harness removes that execution path entirely. Physical and selected-partition
formatting stay blocked pending a qualified ownership contract. No replacement
event or data mismatch was observed in the actual runs, and no physical disk was
intentionally formatted or ejected.

Earlier harness assertions exposed schema/measurement differences: this host uses
`WritableVolume`, not `ReadOnlyVolume`/`Mounted`; filesystem `TotalSize` can be smaller
than the partition's media size. Preservation uses IOMedia `Base`/`Size`. These
were measurement corrections, not failed corpus hashes.

## Swift implementation and remaining scope

`FilesystemProviders/Native` contains typed advisory format/mount/unmount/eject
plans, conservative labels, geometry/scope checks, reviewed type changes, and
independent result verification. It contains no privileged executor. Whole-format
plans accept only the exact observed 512 MiB/512-byte GPT layout; arbitrary
reviewed extents cannot be paired with a command that ignores them. Physical
formatting readiness remains false.

All ten native provider Swift tests passed (including seven label arguments),
covering commitment/cancellation metadata, scope/type/geometry refusals, exact
whole-map review, prohibited native NTFS writing, attachment/filesystem mismatch,
sibling preservation, distinct mount outcomes, and bounded plist parsing. The
filtered run also passed one NTFS planner test and related domain/discovery tests.

Plans require durable commitment before destructive launch and do not permit
arbitrary formatter termination. Verification separates formatting from writable
mounting and rejects changed attachment/provider, FAT personality, label, scheme,
media geometry, sibling layout, target type, and volume identity. Swift test
results are distinct from real-image evidence.

Open: full physical formatting execution; selected-partition execution; APFS
partition/container editing; hot-plug/power-loss and busy-media races; other
capacities/schemes/labels/sectors; privileged helper deployment; Windows FAT32/exFAT
round trips; NTFS support. The narrow image results do not pass those gates.
See [filesystem support](../filesystem-support.md),
[privileged operations](../privileged-operations.md), and [validation](../validation-plan.md).

## Descriptor ownership follow-up

The later helper implementation uses retained device descriptors. This supersedes
the earlier statement that no executor exists; it does not retrospectively qualify
the old pathname-addressed harness. `NativeDeviceLease` opens the independently
observed media, checks the opened device type/device number, public SDK geometry,
exact IOMedia registry ID, and partition parent/base/size. Formatter children receive
only an inherited descriptor operand. The helper retains the whole-media pin and
selected partition descriptor through each worker's lifetime.

[Pinned Apple IOStorage source](../../Tests/ProviderQualification/Native/Evidence/2026-09-26-iostorage-source.json)
shows that outstanding opens retain obsolete minors and their anchor until close.
`dkopen` records `O_EXLOCK` as IOMedia exclusive access. `DKIOCFORMAT` is prohibited:
it has separate orphan/rebind semantics. Terminal `DKIOCEJECT` consumes and closes
the lease on both success and failure because it can orphan the minor. This is
upstream source evidence, complemented by the following local image observations.

- Exclusive raw opens rejected competing ordinary readers/writers with `EBUSY`;
  inherited-descriptor GPT inspection and native formatter dry runs succeeded.
- [Actual exFAT partition formatting](../../Tests/ProviderQualification/Native/Evidence/2026-09-26-descriptor-partition-format.json)
  succeeded with a retained whole read pin and exclusive selected partition FD.
  Deterministic bytes survived normal unmount/read-only remount.
- [Parent exclusion checks](../../Tests/ProviderQualification/Native/Evidence/2026-09-26-descriptor-parent-exclusion.json)
  rejected ordinary whole-device writers. Deliberate `O_SHLOCK` raw writers can
  bypass this exclusion: this remains a cooperative boundary, not protection
  against arbitrary privileged competing writers.
- [NTFS no-force formatting](../../Tests/ProviderQualification/Native/Evidence/2026-09-26-descriptor-ntfs-format.json)
  succeeded through a block-device FD using the frozen mkntfs/ntfsinfo artifacts.
  Releasing the separate advisory `flock` allowed NTFS's `F_SETLK`; the IOMedia
  exclusive open still rejected competing raw opens. Clean flags were observed.
- [Exclusive whole-media access](../../Tests/ProviderQualification/Native/Evidence/2026-09-26-exclusive-whole-topology.json)
  legitimately retires partition IOMedia nodes and republishes them with new IDs
  after close. The executor consequently retains only a read pin during plan
  revalidation and acquires the exclusive whole descriptor after durable commitment.

The actual Swift lease passed within the owned-image DA fixture, including a
duplicated descriptor, boot-sector read, competing-open refusal, wrong registry
refusal and closed-lease refusal. Independent Astra Ultra review found no remaining
descriptor lifetime or unsafe-dispatch defect in the reviewed planner/executor.
The full signed root GPT-to-NTFS operation remains a separate execution result.

[Apple GPT source](../../Tests/ProviderQualification/Native/Evidence/2026-09-26-gpt-source.json)
preserves `/dev/fd/N` and uses descriptor I/O. Subsequent source review corrected
an initial root-permission inference: this upstream revision unconditionally gates
destructive verbs on `csr_check(CSR_ALLOW_APPLE_INTERNAL)`, with no target argument.
The observed unprivileged refusal is consistent with that gate; the exact installed
root-owned fixture run must distinguish host binary behavior. SIP will not be disabled.
`gpt create -f` deliberately replaces an MBR under whole-disk erase authorization;
it is distinct from global `gpt -f`, which requests shared opens and is prohibited.
The root qualification routine accepts no target input, creates a private owned
512 MiB image, journals before GPT writes, verifies NTFS on the same descriptor,
and uses consuming descriptor ejection. Compilation alone does not pass that run.


The final fixed GPT implementation passed the [real owned-image descriptor test](../../Tests/ProviderQualification/Native/Evidence/2026-09-26-fixed-gpt-descriptor-proof.txt)
in 2.293 seconds. It writes a single reviewed Microsoft Basic Data GPT partition,
clears the first and last 1 MiB inside that new data extent to prevent stale
filesystem automount, writes/checks both GPT copies and protective MBR, flushes
filesystem/device caches, and reads back the exact bytes. Apple’s independent
read-only GPT inspector accepted both headers/tables; IOMedia reported the exact
reviewed extent. Normal unmount and terminal descriptor eject completed, and the
image association and backing file were removed. Five pure tests additionally
check independent Python/zlib golden CRCs, GUID byte order, bounds, backup layout,
and geometry refusals. This is a fixed partition-table writer, not an arbitrary
LBA write interface, filesystem driver, or secure erase.

Two earlier versions of the image test passed GPT readback but retained fixtures
after stale ExFAT metadata automatically remounted during reprobe. That observation
caused the bounded signature clearing and an additional normal-unmount boundary
before NTFS formatting. An initial test assertion also expected Apple’s human type
alias; this host’s GPT inspector reports the actual Microsoft Basic Data GUID.
No physical disk operation is implied by these owned-image results.


Both earlier retained image fixtures were subsequently normally unmounted and
ejected using newly validated **exclusive whole-media descriptors**, then removed.
A whole read pin could return `EBUSY` while an unmounted partition driver remained
open. Production fresh-volume ejection therefore waits for its mount worker to
exit, closes the selected partition lease, validates and replaces the whole read
pin with an exclusive whole lease, and consumes that descriptor with `DKIOCEJECT`.
Busy consumers are refused; no force option exists. Failed ejection retains the
operation plan for explicit retry against the original registry identity. The
final helper build passed, and 20 focused coordinator/planner checks passed. A
final `hdiutil info` observation found no native qualification images attached.
