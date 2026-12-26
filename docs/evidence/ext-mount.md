# ext2/ext3/ext4 read-only mount evidence — 2026-09-27

**Observed: all three filesystems mounted through the macFUSE kernel backend,
served verified file bytes, refused writes, and unmounted normally as the
ordinary user.** This extends the earlier [library-only proof](linux-filesystems.md).
The final candidate also passed all three formats through inherited read-only
**block descriptors from owned GPT disk images**, including a Linux UID 1000
file with mode 0600 and the matching mounted volume icon/FinderInfo flag. It does not establish installed helper integration,
physical-device testing, Linux write support, or arbitrary ext feature compatibility.

The candidate adapts upstream e2fsprogs/fuse2fs 1.47.4 commit
[`7ee1d505ef3b37831215f490411f346fe57e9053`](https://github.com/tytso/e2fsprogs/tree/7ee1d505ef3b37831215f490411f346fe57e9053).
Its source archive SHA-256 is
`b29a35af359c2e1122cb298206cb64673e222a2028d1087a9b02fd4df04e4786`.
The build retains the complete source and upstream licence files: utilities
GPLv2, libext2fs/libe2p GNU Library GPLv2, libuuid BSD, libet MIT. It reuses the
reviewed macFUSE 5.4 FUSE2 library, whose separate terms remain applicable;
the macFUSE 5.4 kernel source is not public.

## Passed block-descriptor candidate

The current candidate is `.local/LinuxProviders/ext-mount-build-1d6bd25b-7596-4596-a51e-d5f0f49b3f62`. Root ran the final icon-enabled three-format block matrix; its log is `.build/ext-final-icons-block.log`.

- Worker `bin/terndrive-ext-ro`: SHA-256 `8c2719c7ae672d4b3695ae6416a3205d947c67a5a4946328b736ed7de65c3b0a`.
- FUSE2 `lib/libfuse.2.dylib`: SHA-256 `e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655`.
- `build-record.json`: SHA-256 `56b48755c6c23b6e38f2494ceb63201a41f9e83677b8acccbc3c33cd87ec8235`.
- [Portable combined evidence](../../Tests/ProviderQualification/Linux/ext_mount_block_evidence.json): SHA-256 `09b0ab0452350595204affa70c2e13e34a7439562ee33daddd5eb675f0e82ea8`. It embeds all three reports with original paths and hashes.

Each mount exposed the exact filesystem-specific `resources/EXT2.icns`, `EXT3.icns` or `EXT4.icns` as `.VolumeIcon.icns`, and the root FinderInfo custom-icon flag was present. Icons are required fixed sibling resources derived from the actual executable; no caller path is accepted. This is an ordinary-user candidate result, not a personally signed staging or installed helper result.

The [earlier pre-icon evidence](../../Tests/ProviderQualification/Linux/ext_mount_block_evidence_pre_icons.json) is preserved unchanged (SHA-256 `ae4af0a28153c04cb9915830ff17b5da35110e9348412a7de4f4f67d7e6bca6b`). It records worker `796ade03a05feda3261607cdf1acf8ebd2c5279ba5bea0c53cf4c970d6c401d4` and is not attributed to the current bytes.

The [block harness](../../Tests/ProviderQualification/Linux/ext_mount_block_qualify.py)
copied only the previous owned, verified ext fixtures, then used pinned debugfs
to set `/payload.bin` to Linux UID/GID 1000 and mode 0600 **before attachment**.
The [shared fixture utility](../../Tests/ProviderQualification/Linux/ext_mount_block_fixture.py)
created a fresh GPT image and copied that filesystem into its single Linux
partition at byte 1,048,576. It attached the image read-only and unmounted,
verified the exact hdiutil backing-image association, GPT UUID, size, partition
offset, disk-image transport and IOMedia registry IDs, then retained separate
O_RDONLY partition and whole-device block descriptors. FD 3 was passed directly
to the ordinary-user worker; no source pathname was reopened by the engine.

All three attached-image mounts passed exact payload, nested Unicode filename,
directory and relative-symlink reads; all 24 mutation attempts returned EROFS;
all source-I/O write counters were zero. The UID 1000/0600 source file appeared
as UID 501/GID 20, still mode 0600, and its bytes matched. The adapter presents
a private mount-owner view through getattr/fgetattr, with kernel permission
checking and no `allow_other`; it does not change on-disk ownership. Cross-user
access was not separately exercised with another account.

| Format | Original report directory below `.local/LinuxProviders/` | Entire GPT image SHA-256 before and after |
|---|---|---|
| ext2 | `owned-block-d288063b-08d2-4a4a-a58d-1259ba9ef379` | `51bf96f7a07f329b424236b34047cb969c1461e699dcd073093729ecf40d4b70` |
| ext3 | `owned-block-50fa923f-21bb-4d07-8e58-97dadfa03533` | `a69413b3e5cffa655b6b856f8b1adc5268401d2bc8e2d25e7c4d573f5fda2816` |
| ext4 | `owned-block-436c87b2-6dfa-4878-a3ad-59f02f59dad0` | `b1516f349b44f1e07e87062853e3925af3e19bfff170774bc03eba650c476f67` |

Each mount normally unmounted and its worker exited 0. Normal image detach
initially returned EBUSY while both block pins were open in the shared Btrfs
harness. The approved fixture cleanup therefore closes pins **after verified
normal FUSE unmount and worker exit**, revalidates the exact owned image/GPT/
IOMedia association, and performs normal `hdiutil detach`. All three final ext
images detached, disappeared from the image association catalog, and retained
their entire-image hashes. This is **owned-image cleanup, not production
terminal-descriptor eject qualification**. No force, root or physical action
was used.

The final adapter accepts O_RDONLY owned regular files or block descriptors
with checked `DKIOCGETBLOCKSIZE`/`DKIOCGETBLOCKCOUNT` geometry. It rejects raw/
character descriptors and bounds source size to 8 TiB and group count to 65,536.
Large-media support up to that bound is implemented but not tested by these
128 MiB partitions. The privileged launcher independently restricts production
input to a helper-selected block descriptor; its installation and complete
helper lifecycle remain separate gates. Independent source review found no
descriptor/write-boundary defect in the block adaptation or owner mapping.

The final build reuses hash-recorded libraries from the earlier clean source
build while extracting pinned headers into a new private directory; it does
not overwrite the earlier qualifying binary. Earlier disposable failed and
superseded build intermediates and two non-final fixture image sets were
removed to recover disk space, preserving logs, source changes and hashes in
`.local/LinuxProviders/ext-intermediate-cleanup-2026-09-27.json`. The final
regular-file and block-image evidence and candidates remain retained.

## Earlier regular-file candidate and run

- Build: `.local/LinuxProviders/ext-mount-build-5c5d2301-b7d9-42a0-8aa3-84a5c0312a77`.
- Worker: `bin/terndrive-ext-ro`, SHA-256
  `f62a995f0ba1315910b13948e0738352d2c2632b1dd8cd0b9fad6bdea0f550e8`.
- FUSE2 library: `lib/libfuse.2.dylib`, SHA-256
  `e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655`.
- Build record SHA-256:
  `5054f84259c02f1cb9d4c92d203dbf4783194364128c9bea945c8772e52e11c0`.
  It includes adapter/patched-source hashes, compiler arguments and the actual
  root-owned installed FUSE headers used by the compiler.
- Report: `.local/LinuxProviders/ext-mount-fixture-859fd496-6382-4089-8fc5-914472147815/report.json`,
  SHA-256 `8f99746224d5dad47bb21dde845e8b7024ac130fdfea5e9c91e0cc15cf8bb791`.
- Host: macOS 27.2 (`26B5091g`), arm64, macFUSE 5.4.0; worker credentials
  UID 501 / GID 20. No installation, helper operation or physical device action.

The [builder and adapter](../../LocalSetup/Linux/ExtMount/README.md) run as the
ordinary user. The [opt-in harness](../../Tests/ProviderQualification/Linux/ext_mount_qualify.py)
creates each disposable 128 MiB regular image itself, populates it with pinned
`mke2fs`, and passes only an inherited **O_RDONLY descriptor 3** to the worker.
The worker accepts `--mount <canonical-owned-empty-directory>` or
`--inspect-fd`; it accepts no source path or user-supplied mount options.

Each mounted instance was observed as source `/dev/fd/3`, filesystem `macfuse`,
owner 501, flags `read-only,nodev,nosuid,noexec` (`statfs` flags 31). The source
name is descriptive: no `/dev/fd/3` or device pathname is opened by the engine.

## Passed mounted operations

For **each** of ext2, ext3 and ext4:

- Read a 2,097,408-byte deterministic payload and compare every byte.
- Read a nested Unicode filename, enumerate directories, inspect symlinks and
  follow a relative symlink to the expected payload.
- Attempt create, overwrite/truncate, unlink, mkdir, rename, chmod, symlink and
  setxattr. All **24 total mutation attempts returned EROFS (30)**.
- Revalidate original image inode, mount FSID, owner and flags; perform normal
  `diskutil unmount`; observe mount disappearance and foreground worker exit 0.
- Observe **zero source-I/O write attempts** from the custom manager and an
  unchanged SHA-256 of the entire image.

| Image | SHA-256 before and after mount |
|---|---|
| ext2 | `5c49af5ab9f156477a70ed3adaaba4f6286424ec5c6c2fd2798e88086ef28392` |
| ext3 | `3a2ab0351ad2739d1276f4ecfc356d5f683158c231f07dabeb14982d3f821dd2` |
| ext4 | `486e44e80475acf2df810debeffd78700dc73e75921d36dc2a8db45c18fb169d` |

Normal unmount uses a path preceded by captured FSID and owned-image identity
checks inside a private fixture directory; it is not atomic FSID unmount. No
force unmount or worker termination was used. Fixture files remain for evidence.

The same run passed **11 admission cases**: three clean formats plus refusal of
unclean state, recovery-required state, external journal, encryption, MMP,
unknown incompatibility bit, bad ext4 superblock checksum, and an inherited
writable descriptor. These rejection cases did not mount. All admission image
hashes remained unchanged and all source-write counters were zero.

## Read-only implementation and limits

Upstream `-o ro` alone is insufficient: fuse2fs initially sets `EXT2_FLAG_RW`,
can alter clean-media mount metadata, can inspect/replay journals, and its
error translation path unconditionally flushes an error-dirtied superblock.
This adapter removes those paths. Its replacement main opens the library
without RW/exclusive/recovery flags through a custom **bounded pread-only I/O
manager**. The manager never writes, discards or zeroes source bytes. Every
mutating FUSE callback is also replaced with EROFS, and writing opens are
refused. Initialization and destruction do not reopen logs or flush the image.
Final cleanup uses `ext2fs_free`. Read errors after partial data remain errors.
The Darwin EUCLEAN/EIO duplicate-case and xattr callback ABI are adapted.

The library retains its checksum and feature checks. Admission additionally
requires clean/error-free/orphan-free state, a conservative feature allowlist,
bounded geometry, and no external journal. An internal journal must have the
expected inode, matching UUID, bounded block geometry, zero replay start/error,
and no journal feature bits in this first subset. It is read directly without
upstream journal recovery/check helpers. A source-only independent review found
no writable-source escape in this bounded scope; it also prompted the explicit
journal geometry/UUID and FUSE-header provenance checks before the final run.

This earlier candidate accepted only owned, single-link regular files from
1 MiB through 8 GiB; the final block adaptation is recorded above. Large media,
non-default journal features, encryption, MMP, unknown feature sets, concurrent
source modification, hot removal, helper recovery and installed Finder/UI
integration remain outside these results. Ext4 fixture coverage includes modern
extents, 64-bit block addressing, metadata checksums/checksum seed, flex groups,
directory indexing and clean orphan-file feature state; it is not blanket ext4
compatibility. Read-write capability remains unavailable.

An earlier run on candidate `89610075-ccff-4bac-b08c-591e320ca163` passed only
admission. The first mount run of the final candidate successfully read ext2
and normally unmounted after the harness encountered Python's absent
`os.setxattr` on Darwin; the harness now calls the public libc syscall through
`ctypes`. That incomplete run is retained separately and is not counted as the
three-format passing run above.
