# Btrfs read-only macFUSE adaptation — 27 September 2026

Observed host: macOS **27.2 (`26B5091g`)**, arm64, ordinary UID 501, Xcode 27 /
Swift 6.4 toolchain. The implementation/research agents' exposed `turn_context`
metadata reported **`gpt-6-astra` / `ultra`**. No physical device, privileged
installation, helper registration or security setting was changed.

## Result

**PASS/SUBSET:** the adapted upstream Btrfs reader performs real ordinary-user
macFUSE mounts of clean, single-device owned images, including inherited
read-only block-descriptor access. Known file bytes, read-only refusal and normal
unmount/worker exit passed. This is a provider subset, not an installed GUI/helper
workflow, complete Btrfs compatibility or an existing-volume write capability.

The root installed app remains build 6/local7 unless the operational handover
records a later complete installation. These tests did not change that app.

## Source and runtime closure

Upstream is [`adam900710/btrfs-fuse` commit
`b03483b6cc0599c6a940042ff5d31434239b4874`](https://github.com/adam900710/btrfs-fuse/tree/b03483b6cc0599c6a940042ff5d31434239b4874).
Archive SHA-256:
`48ffc3c1758589e1779bc6ce802e43833e1f62dcece4955be58cc94e4a1cad4f`.
Root files carry MIT notices; bundled files also carry GPL notices. The complete
executable is not described as exclusively MIT. This is an adaptation of that
reader, not a new filesystem driver. macFUSE has separate terms and its current
kernel source is not part of this source review.

The [build recipe](../../LocalSetup/Linux/BtrfsMount/build.py) checks the pinned
archive, applies the [Darwin/read-only patch](../../LocalSetup/Linux/BtrfsMount/darwin-readonly.patch),
retains every compiled source/header hash, and builds in a new private directory.
The [worker contract](../../LocalSetup/Linux/BtrfsMount/README.md) accepts exactly
`--source-fd=3` and a private empty mountpoint. The source is validated
`O_RDONLY`; regular files serve fixtures and block devices serve the helper
contract. Source access uses `dup`/`pread`, never a device pathname reopen. Root
execution is refused. Fixed options are foreground, single-threaded,
`ro,nosuid,nodev,noexec,fsname=/dev/fd/3`.

The corrected candidate with the required icon is
`.local/LinuxProviders/btrfs-mount-build-y39ajioh/bin/terndrive-btrfs-ro`, SHA-256
`aeb0dd5f76b100e13507f5c52ab988f7533837de45bf9923c7c648ac879f7383`.
It links `@executable_path/../lib/libfuse3.4.dylib` and system libSystem. Copied
macFUSE3 bytes are unchanged, SHA-256
`7b3825d48db500917e3e0bf0f8f600b336482d8ca0e376887e63d32b0becd18a`.
The library still links the official MFMount framework and uses the vendor
`mount_macfuse`; their protected runtime closure remains required at deployment.
The source `/usr/local/lib` directory is group-writable and is not a root trust
anchor. The candidate has an ad-hoc test signature; dedicated personal signing
and exact signed-byte qualification are separate subsequent stages.

The fixed sibling `resources/BTRFS.icns` has SHA-256
`073802bfce592240c6b4003db44f54ad5fe7431560427de425796c3cc03a5d52`.
The worker validates the canonical resource path, regular-file type, ICNS header
and length and retains its read-only descriptor through `fuse_main`. macFUSE3's
built-in `modules=volicon,iconpath=<fixed resource>` module supplies the virtual
root icon and FinderInfo flag. Source analysis used macFUSE 5.4 Library-3 commit
`00e9044ac2b6349eab5cd9dc8792e1a0544e9e54`. The module later opens the same path;
production must therefore protect and pin that resource with the worker/library.
There is no client-supplied icon argument. Metadata-only inspection is icon-free.

## Admission and correctness changes

The reader admits only one device, CRC32C, 4096-byte sectors, 16384-byte nodes,
no pending log, compatible flags zero, read-only-compatible flags within `0x3`
and incompatible flags within `0x363`. The latter includes the ordinary
mixed-backref, default-subvolume, big-metadata, extended-reference,
skinny-metadata and no-holes definitions. SINGLE and same-device DUP mappings
are admitted; RAID, missing devices, unknown flags, seeds and error flags refuse.
Compression/encoded extents refuse and decompression code is not linked.
Unchecksummed regular data refuses reads. No repair, recovery or writable path
was added.

Fixes include EOF/short-read handling, capacity and overflow checks, root/item
size validation, node/leaf bounds and sorted-key checks, exact duplicate-map
checks, descriptor duplication, bounded retained map/root counts and callback
range adaptation. Arbitrary FUSE read offsets are aligned into bounded scratch
buffers and clipped to actual file length. Missing lookups return `ENOENT`.
The first mount exposed an upstream end-of-directory `ENOENT`, which was fixed
before the passing matrix. Invalid final accessor bounds terminate this
unprivileged reader rather than dereferencing outside a metadata block; that is
a worker failure requiring helper reconciliation, not an erase/recovery retry.

Independent traversal review found two additional defects in the preceding
candidate: negative `btrfs_next_leaf` errors could become successful zero-filled
holes, and a checksum-valid directory type 255 could index outside the inode-mode
table. The corrected candidate propagates negative errors, distinguishes normal
end-of-tree, rejects types outside 1–7 and independently bounds the conversion.
Both old failures were reproduced; three read-error/hole cases and five type-bound
cases pass against corrected code. Their retained proof is
`.local/LinuxProviders/btrfs-mount-build-y39ajioh/review-regression-proof.json`.
The reviewer closed both findings against the final source. A second independent
review covered the descriptor boundary, geometry, header provenance and icon path
without remaining actionable findings. Neither review is a complete malicious-image
audit. The build record now includes the actual macFUSE headers and checks their
hashes before and after compilation.

## Known-source fixtures

[The generator](../../Tests/ProviderQualification/Linux/btrfs_mount_fixture.py)
uses pinned Alpine aarch64 packages; all 11 package RSA signatures and their
signed payload hashes were verified against the pinned official signing key.
The network-disabled QEMU guest sees only a fresh 256 MiB regular image. It runs
`mkfs.btrfs 6.14-r0`, followed by
`btrfs check --readonly --check-data-csum`, then powers off normally. No host
root execution, host disk input or macOS image attachment is involved in this
fixture-generation step.

Formatter ELF SHA-256:
`a53f6d9dc0baa324e5a349e738b8d73c659f931df7c8be0513902556eaa411d3`.
Formatter package SHA-256:
`1cac864fe5d3585f4d0905d143464e2febf386216302d6a2fb0a900cb11eeced`.

Fixture contents include a **2,097,177-byte** regular payload, inline file, empty
file, nested file and relative symlink. Payload SHA-256:
`9e82d37213534a44e7559f8da74a379e4aba2a65598739df02ff37d960258b11`.
The generated superblocks carry incompat `0x361`, compat-ro `0x3`, zero log root,
one device, sector size 4096, node size 16384 and CRC32C.
The final icon fixture additionally contains a literal source `.VolumeIcon.icns`
marker. The mount exposes the host icon instead; unchanged complete image hashes
prove the marker and all original root metadata were preserved.

## Passing ordinary-file matrix

Record:
`.local/LinuxProviders/btrfs-mount-run-volvcjb8/report.json`.
Engine before dependency relocation:
`.local/LinuxProviders/btrfs-mount-build-59sbireu/terndrive-btrfs-ro`, SHA-256
`07beff4f10c2692519b2fb9dfe7445d8770762c761f91426100b10beda492a66`.
This is a distinct artifact from the later relocated candidate.

Two mounts (SINGLE and DUP metadata) each passed 16 grouped checks: observed
macfUSE/source/read-only flags, complete root enumeration, all four regular file
hashes and sizes, symlink target and followed bytes, seven unaligned/cross-sector/
EOF reads, missing-file `ENOENT`, and **`EROFS` for create, truncate, unlink,
rename, mkdir, chmod and xattr mutation**. Both normal unmounts succeeded, both
workers exited 0 and both complete image hashes remained unchanged.

All 13 negative cases refused without changing complete image hashes: pending
log, multiple devices, unknown incompatible/compatible/read-only-compatible
flags, seed flag, unsupported checksum, unsupported sector size, oversized
filesystem, short superblock, short device, bad superblock checksum and writable
inherited descriptor. Owned mutated test copies were removed after hashes were
recorded; they are not needed as host storage fixtures.

An earlier separate metadata-admission run also refused corrupted metadata
checksum, forged item count and forged item size with recomputed CRC32C:
`.local/LinuxProviders/btrfs-negative-icixo_5j/report.json`. Its 16 results
include a positive control and use the separately recorded preceding build;
that result is not silently attributed to newer bytes.

## Inherited block descriptor and cleanup

The first owned GPT attachment refused before launching a worker because the
harness expected diskutil's key `Whole`; this host supplies `WholeDisk`. Its
exact own image/partition association was verified and it was normally detached.

The corrected shared harness creates a fresh GPT image around a newly generated
Btrfs partition, attaches read-only without automount, verifies the backing image,
partition UUID/offset/size, whole relationship and whole/partition IOMedia IDs,
then opens an inherited `O_RDONLY` block partition descriptor plus a whole pin.

The preceding relocated candidate (`923951c4…`, before the two review fixes and
icon integration) passed **15 grouped block-source checks** at
`.local/LinuxProviders/owned-block-130c9e18-ccb6-4a8c-9b1c-61c8bdba6952/block-fixture.json`:
mount identity/flags, root enumeration, exact file bytes, symlink behavior, five
unaligned/EOF reads and all seven `EROFS` mutations. Normal FUSE unmount and
worker exit 0 passed. Both pins initially remained open, so ordinary
`hdiutil detach` correctly refused with **EBUSY / exit 16**. After that harness
process exited and released the pins, the exact owned image/partition UUID was
rebound and normal detach succeeded. The full GPT image SHA-256 remained
`7b791d740fd513b9a5400ef57ad8fbed528c3cb3a6f7619d6cc23efa6222805f`.

The corrected cleanup run **passed**, using those same preceding worker bytes:
`.local/LinuxProviders/owned-block-0e7fedb2-e78f-4ccf-9cd6-8f9f8c322e77/block-fixture.json`.
All 15 grouped checks passed, followed by normal FUSE unmount, worker exit 0,
retirement of the test pins, renewed exact image/GPT/IOMedia validation and
normal image detach. The backing-image association was then absent. Complete
GPT image SHA-256 before and after was
`634a063fb9a141eda2a57c97f269a537c34548d44c952a0340f5367c337a958b`.
The record explicitly labels this cleanup separately from production terminal
whole-descriptor eject.

The **final corrected icon candidate** (`aeb0dd5f…`) subsequently passed all
**16 grouped checks** at
`.local/LinuxProviders/owned-block-25ee0a5d-e724-41e7-b22e-2aad39b111ec/block-fixture.json`.
It verifies exact regular/symlink bytes, five unaligned/EOF reads, seven `EROFS`
mutations and the existing mount containment flags. Virtual `.VolumeIcon.icns`
matches the fixed asset hash, and root FinderInfo has custom-icon flag `0x0400`.
Normal unmount, worker exit 0 and normal owned-image detach all passed. Complete
GPT image SHA-256 before and after was
`b212b52d4fca11dd64424dde58d6e02f06c0ee659663cbab55d38b144230dfdf`.
The original source icon is preserved by this whole-image comparison. This final
run used a SINGLE-metadata fixture; the preceding regular matrix supplies the
separately identified DUP evidence. No newer DUP or negative matrix is claimed.

The machine-readable [qualification snapshot](btrfs-mount.json) binds the final
worker, library, icon, build record, block report, regression proof and preceding
evidence. Personal signing and a targeted exact-signed-byte block replay are still
pending. The harness's closed signed-local1 mode requires an exact manifest hash
and validates the complete fixed candidate before any attachment.

This establishes block-source reader behavior and ordinary image cleanup. It is
**not** a terminal-descriptor helper eject proof. The production helper's
consuming whole-descriptor eject and installed end-to-end workflow remain
separate qualification boundaries.

## Remaining scope

Compressed, encoded, unchecksummed, multiple-device and RAID combinations are
unavailable. Subvolumes/snapshots, large files/volumes, broader tree depths,
non-CRC32C checksums, other sector/node sizes, hostile-image coverage, installed
helper mount/eject, actual GUI/Finder interaction, physical hotplug and physical
media remain unqualified. Successful POSIX reads and an observed macFUSE mount
are not a claim that every Btrfs feature or Finder metadata operation works.
