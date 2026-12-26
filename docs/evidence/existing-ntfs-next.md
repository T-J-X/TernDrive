# Existing NTFS: read-only access and feature inventory — 27 September 2026

**SUBSET:** a new qualification-only allocated-MFT feature inventory passed **19 owned-file cases**, including **17 unchanged complete image hashes** and zero attempted writes from either inspector. The host was macOS 27.2 (`26B5091g`), arm64, UID 501. No image was attached or mounted; no physical device, installed artifact, service registration or helper state changed. **Existing-volume writing remains denied.**

The smallest user-visible read-only milestone is to preserve and expose macOS's existing NTFS read-only mount, then qualify identity-bound native read-only mounting for eligible unmounted arrivals. A managed NTFS-3G read-only worker is a separate capability: its protected descriptor adapter currently accepts only writable descriptors. Neither that provider nor writable automount is enabled by this experiment.

## What the new experiment proves

The previous [schema-2 health inspector](ntfs-readonly-health.md) examines volume flags/version, root transaction metadata, hibernation and the logfile restart state. It deliberately reports `clean-synthetic-subset`, never production write eligibility. The new experiment runs that unchanged inspector alongside the [allocated-MFT inventory](../../Tests/ProviderQualification/NTFS/readonly_feature_inventory.c) on the same private image.

| Synthetic condition outside the earlier scope | Earlier health result | New inventory result |
| --- | --- | --- |
| Empty or populated ordinary fixture | Clean synthetic subset | No observed feature markers; writable health unknown |
| File-level encrypted flag or encrypted data-attribute flag | Clean synthetic subset | Encryption marker observed |
| Compressed attribute flag | Clean synthetic subset | Compression marker observed |
| Attribute-list or extension-record marker | Clean synthetic subset | Unqualified metadata complexity observed |
| Reparse file flag, WOF tag, unknown tag, nonresident reparse attribute | Clean synthetic subset | Reparse/unsupported-feature markers observed |
| Logged-utility stream or unknown attribute type in a user record | Clean synthetic subset | Unqualified feature observed |
| Corrupt user-file MFT record or attribute length | Clean synthetic subset | Unknown; allocated-record traversal incomplete |

These fixtures contain deliberately constructed markers, **not valid encrypted EFS files, WOF-compressed contents, attribute-list histories or Windows transaction histories**. The comparison demonstrates the old inspector's limited scope; it does not reveal a production admission bypass, because the existing Swift decoder already maps every clean subset to unknown writable health.

The new C program accepts no arguments and only fd 3 opened `O_RDONLY`, owned by the ordinary user, single-link, regular-file, 1 MiB–1 GiB. It duplicates that capability without reopening any pathname. Its custom library I/O rejects and counts write callbacks and refuses ioctl; the library opens `NTFS_MNT_RDONLY | NTFS_MNT_FORENSIC`. The inherited adapter uses the same containment design as the prior inspector, with a separate compilation unit so existing evidence source is preserved.

It reads the `$MFT` allocation bitmap and visits every allocated physical MFT record within a bound of 131,072 records. A set bit outside initialized MFT data, failed update-sequence/read, missing end marker, unsorted type, invalid record/attribute/name/value boundary or invalid residency produces unknown. Resident and nonresident attribute headers are counted; reparse tags are inspected only when resident and bounded. Nonresident reparse attributes remain unqualified.

`allocatedRecordTraversalComplete` means exactly that bounded physical-header traversal finished. It does **not** validate runlists, all data streams, directory indexes, namespace reachability, orphan records, allocation/bitmap agreement across files, compression/encryption contents, transaction consistency or every filesystem feature. Attribute lists and extension records are observed as unqualified complexity, not resolved into certified logical files. A no-marker result still has `conservativeWritableHealth: unknown` and `productionWriteEligible: false`.

The [harness](../../Tests/ProviderQualification/NTFS/qualify_readonly_feature_inventory.py) creates its own private files, supplies no caller-selected target, independently locates the named user-file record through the fixture's MFT runlist, verifies identity before and after tools, and hashes the full image around **both** read-only inspectors. Formatter/copy constructors run before that hash interval and are never killed to hurry cleanup. Each read-only inspector has the existing ten-second deadline. Root, writable descriptors, extra arguments, directories and missing descriptors are refused.

```sh
python3 Tests/ProviderQualification/NTFS/qualify_readonly_feature_inventory.py --run-owned-readonly-feature-inventory
```

The final raw result is `LocalSetup/NTFS/.work/readonly-mft-inventory-ai8maj0q/result.json`, SHA-256 `fd309c4ea6eaf2ab75704be3bc20a5be46e50a043fe0d070644997c29d9dca88`. The [portable result](../../Tests/ProviderQualification/NTFS/Evidence/2026-09-27-readonly-mft-inventory.json) has SHA-256 `e9b645f353473d5b0b40767fe70f9ecdd4d703bad4a0cb2c1fa70eeb1f96b8e5`. Two earlier successful runs are retained separately; the final result binds the completed 19-case harness.

| Artifact | SHA-256 |
| --- | --- |
| Inventory source | `45e271e772d1b5b6b3dfa1311a1ba80d4de0f0205725debdf3523626c43b0d81` |
| Inventory binary | `a8c0a1f45c94eb7566e943c4441076c8edb35f69dbd0e5ee16c0d5d236b144d2` |
| Final harness source | `77295f6956765f249f2f1a14be5e9b50e51bbe3d2f4722867f40365e7055baeb` |
| Existing static NTFS library | `f22751a3cd87f0f911512e6b7397fb42697147a4c706d49bf850684404901749` |

Both inspectors compiled with `-std=c17 -Wall -Wextra -Werror` against the existing identified static archive. This run did not rebuild the worker or qualify macFUSE. The library is the retained NTFS-3G 2026.9.18 build; upstream tag commit `a784bbad0f3af595146427f27ed85ce0ea7e4257` and archive SHA-256 `bcf3cf301a79e42d330128ffb52d4cf615bd1d30c10a92d9d8d14f2bb4fcd9bf` remain the recorded provenance.

Independent review found no actionable issue in the C descriptor/parser bounds, fixture containment, synthetic-marker claims or option-policy change. The reviewer also verified all final case results, both inspectors' zero-write reports, current source hashes, retained-result hash and portable-evidence hash. No additional execution or media operation was performed by that review.

## Concrete read-only mount work

Source observations in that retained engine:

- `libntfs-3g/volume.c:1286` skips hibernation/logfile recovery and `fix_txf_data()` when `NTFS_MNT_RDONLY` is set. `libntfs-3g/inode.c:1396` skips atime updates on a read-only volume. An actual `O_RDONLY` backing descriptor provides an independent write barrier.
- The protected local7 launcher requires fd 3 with `O_RDWR`. The Darwin `dup(3)` branch in `libntfs-3g/unix_io.c:147` and ordinary-FUSE classification in `src/ntfs-3g.c:4443` also require `O_RDWR`. Adding `ro` alone cannot establish a working protected read-only descriptor path; it would fall back to a device-node reopen after the UID drop or the unsupported fuseblk path.
- The exact source configuration has `DISABLE_PLUGINS=1`. WOF support cannot be inferred from upstream plugin availability; reparse-file open/read paths return `EOPNOTSUPP` for unsupported content.

A future managed RO provider therefore needs a separately typed read-only launch operation, matching `O_RDONLY` descriptor acceptance and validated `dup(3)`/ordinary-FUSE classification, and its own exact-build evidence. It must preserve `native_xattr,streams_interface=openxattr`, `norecover`, `windows_names`, fixed owner mapping, fixed protected mountpoint creation and ordinary-user worker credentials. Never pass an `O_RDWR` descriptor merely because the requested mount flag is `ro`.

Qualify that boundary first on self-owned populated images: compare complete image hashes, assert observed mount flags and user ownership, read known file bytes, verify writes fail, unmount normally and wait for the owned worker to exit. Test changed attachment, external removal, busy mounts and GUI disconnect independently. Observe an existing Apple read-only mount without replacing it automatically. Arrival tracking must baseline startup devices, consume each exact attachment before dispatch, suppress manual unmount/eject and never retry an uncertain request.

These are proposed next steps. This file does not claim a new XPC endpoint, mounted read-only provider, enabled arrival dispatch or installed qualification.

## Production writable gates still open

Dirty flags, hibernation/unknown headers, cached/unclean logfiles, nonresident root `$TXF_DATA`, encryption and unsupported features remain refusals. `norecover` alone does not cover dirty-bit acceptance or the mount-time root TxF conversion. A full header inventory narrows evidence gaps but cannot prove a clean Windows transaction state or filesystem-wide integrity. Real Windows unsafe-state fixtures and Windows write/read/check round trips remain necessary before broad existing-volume write admission; no hidden journal replay, hibernation removal or repair is authorized.

## Generic option-policy correction

The unused generic [command policy](../../Packages/MacNTFSCore/Sources/FilesystemProviders/NTFS/NTFSCommandPolicy.swift) still emitted `auto_xattr` for the kernel backend. It now emits `native_xattr,streams_interface=openxattr`, matching local7's demonstrated preservation of literal user `._` files, and increments `configurationRevision` from 1 to 2. This changes source proposals; it does not replace the installed launcher.

Focused [provider policy tests](../../Packages/MacNTFSCore/Tests/FilesystemProvidersTests/NTFS/NTFSProviderTests.swift) passed: both read-only and read-write proposals retain the correct access flag, Windows-name restrictions, disabled recovery, owner restrictions and native attributes; old AppleDouble/recovery options are absent. The separate changed-stack/revision test passed. Logs are `.build/existing-inventory-policy-tests.log` (two tests, including a two-argument case) and `.build/existing-inventory-revision-tests.log` (one test). No other source scope or installed behavior was qualified by those tests.
