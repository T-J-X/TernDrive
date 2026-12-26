# Exact-provider TransferKit image qualification

Current scope: **SUBSET — macOS 27.2 (`26B5091g`), arm64, macFUSE 5.4.0 kernel
backend, pinned NTFS-3G worker and libfuse bytes**. The earlier exclusive-rename
failure remains historical evidence in
[2026-09-26-exact-provider.json](Evidence/2026-09-26-exact-provider.json).
`renameatx_np(RENAME_EXCL)` returned `ENOSYS` on that provider; native filesystem
publication continues using exclusive rename.

The new NTFS strategy streams to an exclusively created temporary sibling,
flushes and optionally verifies bytes, publishes with `linkat(..., 0)`, verifies
the final identity against the retained descriptor, then removes the known
temporary name. Existing destinations are never replaced. The source is never
modified. Cancellation after publication preserves the completed-file receipt.

Run explicitly from the repository root:

```sh
python3 Tests/ProviderQualification/Transfer/qualify_owned_ntfs.py --run-owned-ntfs-transfer --native-xattrs
python3 Tests/ProviderQualification/Transfer/qualify_owned_ntfs.py --run-owned-ntfs-transfer --native-xattrs --large-corpus
```

These commands retain the historical provider selection and evidence. The
additional closed selections `fresh-local8` and `existing-local1` are **source
prepared and compile checked; their signed transfer matrices are pending**.
Their manifest SHA-256 constants are deliberately empty until the single
reviewed signed payloads have been staged. They refuse before creating a fixture
until those exact manifests are pinned. After that staging and allocation of
the shared owned-mount test slot, the commands are:

```sh
python3 Tests/ProviderQualification/Transfer/qualify_owned_ntfs.py --run-owned-ntfs-transfer --provider-revision fresh-local8 --native-xattrs --large-corpus
python3 Tests/ProviderQualification/Transfer/qualify_owned_ntfs.py --run-owned-ntfs-transfer --provider-revision existing-local1 --native-xattrs --large-corpus
```

Both selections require `--native-xattrs`, exact signed manifest/artifact
bindings, the dedicated personal signing identity and at least **22 GiB** free
host space for this corpus and the 8 GiB reserve. They require all **24 cases and
285 offline hashes**. The fresh worker comes only from
`.local/NTFS/protected-payload-local8`; the existing worker comes only from
`.local/MountProviders/protected-existing-local1/ntfs`. Both use the unchanged
reviewed formatter, inspector and libfuse. The checked launcher is recorded but
is not executed by this ordinary-user harness. No provider path, device, image,
hash or arbitrary mount option is accepted from the caller.

`--native-xattrs` is required for the newly qualified
`native_xattr,streams_interface=openxattr` preset. Without it, the harness still
uses the old `auto_xattr` preset for baseline comparisons. That preset can alter
foreign literal `._` companions during directory creation; removing `auto_xattr`
alone also failed. See the [three-preset evidence](../../../docs/evidence/ntfs-native-attributes.md).

Neither command accepts a target, device or path. The runner builds the actual
DiskDomain and TransferKit sources with Swift 6 complete concurrency checking in
a unique private `.build/provider-transfer-qualification/fixture-*` directory.
The standalone `@testable` probe constructs an internal qualification destination;
the normal public FUSE capture API is independently checked to remain refused.

The large corpus uses an 8 GiB owned image, a **4,294,971,393-byte** source and
**256 small files / 294,784 bytes**. The historical selection requires at least
12 GiB free host space; the signed selections require 22 GiB.
The source's sparse extents are copied as ordinary bytes with a receipt warning.
Mounted source/output SHA-256 comparison and independent offline `ntfscat`
hashes cover the large file and all 256 small files, plus retained fault-case
outputs. Source sparse layout is not preserved.

## Containment

The runner requires an ordinary user, exact staged artifact hashes and macFUSE
5.4.0. It creates its own 256 MiB or 8 GiB regular image with `O_EXCL` and
`O_NOFOLLOW`, verifies inode/device/owner/link count/size, and passes only its
inherited descriptor 3 to formatting, inspection, mount and offline tools.
For the historical and fresh-local8 selections there is no hdiutil attachment.
There is no physical-device access, privilege escalation, daemon change, forced
unmount, worker termination or device-node permission change.
`mkntfs --force` only permits this self-created regular file.

The existing-local1 selection requires the 8 GiB corpus. Its frozen guard
deliberately limits regular-file operands, so the runner copies the complete
fresh regular fixture into a newly created private GPT image, then attaches that
image with `hdiutil -nomount`. The adapter binds the exact image association,
IOMedia generation, partition UUID, offset and geometry before retaining an
exclusive writable block descriptor 3. It hashes every partition byte through
that descriptor before launching the worker, compares the original full image
hash, and retains the original regular file read-only on descriptor 5 for the
probe's independent identity checks. It opens no additional partition descriptor
that would conflict with Darwin's exclusive lease. The actual existing-volume
guard must emit its zero-write admission marker before the transfer starts.
Normal cleanup revalidates the same association, waits for unmount and worker
exit, closes the pins and detaches only that owned image; any live child or
worker prevents detachment. Failures retain their receipts and artifacts.

The owned inode, live worker, private mount namespace and captured FSID are
checked before normal `diskutil unmount`. This is a path-based Disk Arbitration
operation preceded by identity checks, not atomic FSID unmount. Earlier
`VFS_CTL_UMOUNT(flags=0)` returned `EPERM` as UID 501. Unknown state is retained.
The first 8 GiB attempt was safely refused by the older control's 256 MiB size
check; its worker descriptor/inode and FSID were independently rebound before
normal cleanup. The final runner binds the selected fixed capacity everywhere.

## Results and limits

[Current native-xattr portable evidence](Evidence/2026-09-27-native-xattrs-link-publication.json)
records **24/24 passed cases**, **285/285 matching offline hashes**, normal
unmount, worker exit 0 and no remaining mount in `fixture-6osfs32k`. Its raw result
SHA-256 is `741114b7fbeb124ba3d9ce568271469073b6d7fd51c43f778aa5d4d3bb61fedd`.
The exercised `TransferFileSystem.swift` SHA-256 is
`251ecf19ad779e7ca81aefbac2edb6f6f752e0edecd4446f3142c9746a949cf3`.
The [earlier auto-xattr evidence](Evidence/2026-09-27-macos272-link-publication.json)
remains unchanged with its original 23 cases, 282 hashes and historical package
checks; it does not cover the subsequently identified literal-companion defect.
The current exercised cases include verified publication, late
ask/skip/keep-both conflicts, case and Unicode collisions, source replacement,
staging replacement before and after the final check, final-name replacement,
stream/post-link/post-publication cancellation, registry revocation, directory
replacement, deferred cleanup, invalid Windows names, directory metadata
omission with foreign literal-companion preservation, large files and file count.

The provider is case-sensitive. A pre-publication scan enforces the app's
Windows case-folding policy for known names. A case-equivalent writer arriving
between that scan and `linkat` can produce two entries; the post-link scan then
records **publicationUncertain** and preserves both writers. There is no atomic
cross-process Windows case-folding exclusion. A late canonical-Unicode collision
was refused by the actual provider.

Replacing the temporary name after the last identity check can make `linkat`
publish the replacement inode. The post-link identity check detects this and
records the actual final path as uncertain, leaves final bytes untouched, defers
foreign temporary cleanup and stops the job. It never rolls back by deleting the
final destination. The durable item journal now records remaining temporary names.
Such names are diagnostic references, not cleanup authority after reconnect.

Temporary cleanup is a checked `fstatat` followed by `unlinkat`; Darwin offers no
compare-and-delete operation here. It is **not** atomic protection against a
malicious same-UID process replacing the random private staging name in that
final interval. The provider qualification covers the recorded injected races
and ordinary application writers under that explicit limitation.

File bytes and timestamps are covered. The earlier `auto_xattr` attributes on the
staging name did not survive hard-link publication. The current app strategy
still deliberately omits file and directory extended attributes/resource forks
and records explicit warnings. Separate [Finder/native API checks](../NTFS/Evidence/2026-09-27-native-xattrs-finder.json)
passed 30 cases with native attributes; they do not change the app's copy policy
or migrate historical AppleDouble metadata.
Source mode `0640` becomes provider-masked `0600`; the worker now verifies and
warns about that mismatch. Ownership, ACLs and filesystem flags are not preserved.
This is not a metadata-preserving backup or an application-package migration.

The `captureFreshNTFSDestination` API is separately restricted to a current,
authenticated helper-owned fresh mount, exact protected provider artifacts,
helper-bound plan identity and this OS build. The app must obtain current helper
status and register that helper-issued mount directly. Historical receipts and
the generic `macfuse` type are insufficient. The owned-image probe exercises the
actual transfer implementation, **not** that installed helper admission path.
The new signed selections likewise do not exercise protected fresh/existing
capture, credential drop or installation. Their icon option uses the exact
reviewed repository asset; protected app-resource validation is a separate
runtime check.

Build 6 with local7 is now installed and independently recorded in the
[installed owned-image evidence](../../../docs/evidence/build6-installed-272.json).
The authenticated helper passed a separate root-owned GPT/NTFS fixture format,
user writable mount with native extended attributes observed, normal unmount,
worker exit, eject and helper-reported normal cleanup. The post-test census found
no NTFS worker or macFUSE mount; no physical device was touched.
The installed provider manifest SHA-256 is
`d19ef959b1a02eac231e1856dd2022e87af717b66d5087d42da4a0d4c50d7bba`;
the launcher SHA-256 is `7f746027feb87618631fb78ee5cf8f38813122550e07a1a226032c0f57785c7c`.
The standalone tested worker/formatter/inspector/libfuse bytes are unchanged.
Final provider-pin boundary checks passed 36 TransferKit and 35 HelperRuntime
tests. These later checks do not change the source hashes captured in the
standalone transfer record. Positive installed GUI copy/capture integration
remains unexercised.

No installed helper, credential-drop launcher, physical device, Finder UI,
Windows round trip, power loss or hardware unplug was exercised by this runner.
Registry revocation and pathname replacement are deterministic identity-loss
checks, not physical unplug qualification. The installed build-6 existing-volume
write gate remains closed. The separate existing-local1 candidate has only its
[recorded conservative admission subset](../../../docs/evidence/ntfs-existing-mount.md);
preparing this runner does not add qualification to it. Copy completion is
separate from safe device removal.

## Owned corpus cleanup

The six generated large backing/source/offline-output files from the two
earlier large runs were hashed and removed after renewed inode, mount, worker
and open-file checks to reclaim **17,352,744,960 allocated bytes**. All logs,
results, small safety corpora, receipts and build/source hashes remain. The
[cleanup audit](Evidence/2026-09-27-owned-corpus-cleanup.json) records each exact
path, inode, size and SHA-256; those earlier raw large corpora are no longer retained.
A separate [native-xattr corpus cleanup audit](Evidence/2026-09-27-native-corpus-cleanup.json)
now covers `6osfs32k`: three generated large files were hashed and removed after
exact inode/owner, normal-cleanup, mount and open-file checks, reclaiming
8,673,869,824 allocated bytes. Its passing result, logs, small corpora, source
and artifact identities remain unchanged; the raw large payloads are no longer retained.
