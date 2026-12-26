# ext2/ext3/ext4 and Btrfs provider feasibility

Observed **27 September 2026** on macOS **27.2 / 26B5091g**, arm64, ordinary user
UID 501. Work was limited to upstream source research, local builds, and owned
regular files. No physical disk was targeted or supplied to any tool; no image was
attached; no filesystem was mounted; no driver, helper, package, or security
setting was installed or changed. Existing NTFS write admission stays closed.

## Result and integration boundary

| Candidate | Observed local result | Product capability after this work |
| --- | --- | --- |
| e2fsprogs 1.47.4 `mke2fs`, libext2fs | **PASS/SUBSET:** native arm64 build; ext2/ext3/ext4 owned-file creation and exact file reads through an inherited read-only descriptor; 14 complete before/after image hashes unchanged | Reusable provider feasibility evidence only; physical formatting, Finder mounting, writes, helper integration and packaging remain unavailable |
| e2fsprogs 1.47.4 `fuse2fs` | **BLOCKED:** upstream Darwin compile error; source shows `ro,norecovery` does not guarantee immutable clean input | Must adapt and qualify before any read-only mount claim; no read-write admission |
| `adam900710/btrfs-fuse` | **BLOCKED:** unmodified Darwin syntax check fails; source admission and truncated-read hazards identified | Read-only candidate only; no local Btrfs read, mount, format or write qualification |

The current app may identify these filesystem names and explain readiness, but
this result does not justify an enabled Linux format/mount control. Linux
filesystems have separate read-only and read-write capabilities, just as NTFS
does. A working formatter does not supply a Finder mount.

## Exact sources and local build

The selected ext-family source is upstream [e2fsprogs v1.47.4,
commit `7ee1d505ef3b37831215f490411f346fe57e9053`](https://github.com/tytso/e2fsprogs/tree/7ee1d505ef3b37831215f490411f346fe57e9053).
The GitHub commit archive SHA-256 is
`b29a35af359c2e1122cb298206cb64673e222a2028d1087a9b02fd4df04e4786`.
This is a pinned HTTPS upstream archive and recorded local hash, not a verified
release-signature claim. The preparation script checked 2,333 extracted regular
source files against the pinned archive before building. Independent review then
required a fresh build directory, retained source/generated-header hashes, and
verification of those inputs before compiling the probe. No source patch was
applied to the e2fsprogs library or formatter used by the successful proof.

Upstream [NOTICE](https://github.com/tytso/e2fsprogs/blob/7ee1d505ef3b37831215f490411f346fe57e9053/NOTICE)
describes the utilities as GPLv2, libext2fs/libe2p as GNU Library GPLv2, libuuid
as BSD-style, and libet/libss as MIT-style. Preserve file-level licenses and the
upstream archive. Personal local experiments do not turn the provider into a
public redistribution project.

The validated build uses Clang `-O2`, disables NLS, ELF shared libraries, the
generic fsck wrapper and fuse2fs, and executes `make` without `install`. Its
build directory is a new `.local/LinuxProviders/e2fsprogs-build-<UUID>`; the
reproducible recipe is
[prepare-tools.py](../../Tests/ProviderQualification/Linux/prepare-tools.py).
The final `mke2fs` links only `/usr/lib/libSystem.B.dylib` on this host. macFUSE's
existing FUSE 2.9.9 and FUSE 3.18.2 headers/libraries were present, but this
successful library proof does not use either mount bridge.

| Artifact | SHA-256 |
| --- | --- |
| `mke2fs` | `622859f913656fafff5f0a1c03ec56c51efca8061fa19d1e9b2fd19c17d5e879` |
| `dumpe2fs` | `fef2998d1166d21f9a055e464f8f2fd54bf7c06d600727c7fbd8e5bc6b263d69` |
| `libext2fs.a` | `86d7f08f649beb19224811b8410c2c058b7a5c42e17823d163302a07a1a3b90c` |
| Read-only probe | `bc57acd78c6bfb35b5f27ba23ffb2729a75a7cfd124cdfda809a03bebeaab8f8` |
| Local build record | `475d700f8a74aa64bf3b5d4c3228f48a199ff3f670458c56e358e5756d473353` |

The first full upstream fuse2fs build failed at `misc/fuse2fs.c:5120`: Darwin's
fallback defines `EUCLEAN` as `EIO`, then both occur as cases in one switch.
That diagnostic is retained in
`.local/LinuxProviders/e2fsprogs-build-relative/build-make-path.log`. A
conditional case would resolve this specific compiler failure; it would not
resolve the source-write behavior below. The successful final build explicitly
disables fuse2fs.

## Passed ext-family owned-file subset

The final fresh build is
`.local/LinuxProviders/e2fsprogs-build-052e9c5a-d41a-4709-9195-2139a0a9a49e`.
The final run is
`.local/LinuxProviders/owned-files-facc3dab-45ce-4c13-a5fb-fdb58b7da73d/report.json`.
Its [opt-in harness](../../Tests/ProviderQualification/Linux/README.md) accepts no
device/image argument. It creates each image itself, never attaches it, and runs
only as the ordinary user. All **14/14** cases passed and every complete image
SHA-256 was unchanged by its read probe. A separate added-header negative
check passed: an unrecorded header in the build include directory was refused
before compilation; its temporary test file was then removed. Independent
source review closed both build-provenance findings after the fixes.

Three clean 128 MiB fixtures, each with 4096-byte blocks, returned exactly the
generated **2,097,408 bytes**. Payload SHA-256:
`ad4707187ce2c9c3d16909bd20eb1c440fa9d2717bff5b836db2d32f997da4d2`.

| Format | Observed feature masks: compatible / incompatible / read-only-compatible |
| --- | --- |
| ext2 | `0x38 / 0x2 / 0x3` |
| ext3 | `0x3c / 0x2 / 0x3` |
| ext4 | `0x103c / 0x22c2 / 0x46b` |

The ext4 fixture uses current pinned `mke2fs.conf` defaults, including extents,
64-bit feature fields, metadata checksums, checksum seed, flex groups and an
orphan file. This tests a small volume carrying those features; it does not
qualify large physical block addresses, every extent-tree shape, all sector
geometries, casefold/encryption/verity/inline-data/bigalloc, or Linux round trips.

Eleven negative cases refused: unclean state, error state, journal recovery flag,
nonzero orphan list, external-journal device, encryption feature, MMP, unknown
incompatible bit, unknown read-only-compatible bit, damaged ext4 superblock
checksum, and an inherited writable descriptor. Most state/feature negatives
are deliberately synthetic ext2-superblock mutations so each admission gate is
isolated from checksums. They are not dirty real-world ext4 transaction logs.

The [C probe](../../Tests/ProviderQualification/Linux/readonly-ext-probe.c) uses
upstream `unixfd_io_manager` with an already-open `O_RDONLY` ordinary-user-owned
regular file. It passes no `EXT2_FLAG_RW`, `FORCE`, checksum-ignore or recovery
flag, never opens an external journal, and frees the library state without
flushing it. It checks the observed library write flag and reads only a fixed generated file.
The kernel descriptor access
mode and full-image comparisons establish source immutability for these cases;
the experiment did not instrument or count every attempted write syscall. The
fixed-corpus test is not hostile-input resource containment: libext2fs reads and
allocates group descriptors before this probe checks total filesystem size. A
production parser needs process resource bounds and hostile-geometry fixtures.

## Why unmodified FUSE engines are not ready

These are pinned **source-review findings**, separate from the successful local
library tests.

- [e2fsprogs fuse2fs main](https://github.com/tytso/e2fsprogs/blob/7ee1d505ef3b37831215f490411f346fe57e9053/misc/fuse2fs.c#L4679)
  starts with `EXT2_FLAG_RW` even for a requested `ro` mount. `norecovery` clears
  that flag only inside the recovery-required branch. A clean filesystem can
  reach the mount-count/time and valid-state writes near line 4896. The
  read-only mount option alone is therefore insufficient.
- The same main routine calls `ext2fs_check_ext3_journal` on clean journaled
  sources. The [journal implementation](https://github.com/tytso/e2fsprogs/blob/7ee1d505ef3b37831215f490411f346fe57e9053/debugfs/journal.c)
  can resolve an external journal through another path and can mark metadata
  dirty. A strict one-descriptor reader must refuse external journals and avoid
  recovery/repair paths before calling those functions.
- [gerard/ext4fuse commit `6b23d8dfa66f100cae754da9ec72992c87033671`](https://github.com/gerard/ext4fuse/tree/6b23d8dfa66f100cae754da9ec72992c87033671)
  is an older GPLv2/FUSE2 reader. Its read-only opening is useful, but the
  superblock path checks magic without enforcing modern feature masks or
  journal-recovery admission. A broad modern-ext4 promise would exceed that
  source.
- [alperakcan/fuse-ext2 commit `ae35afb9ab08d87c66c1e021df792b3a7c4308b0`](https://github.com/alperakcan/fuse-ext2/tree/ae35afb9ab08d87c66c1e021df792b3a7c4308b0)
  probes with `EXT2_FLAG_RW` before parsing the read-only options. It is not a
  drop-in immutable-source solution either.

The smallest useful next implementation is a constrained adaptation of the
current fuse2fs reader: force an inherited read-only descriptor from initial
open, refuse incompatible/unclean/error/orphan/external-journal/MMP states,
exclude journal recovery and source writes, retain checksum validation, and
first qualify an ordinary-user mount of a private clean regular file. Production
use additionally needs the helper's attachment identity, descriptor lifetime,
protected artifact closure, real mount observation, normal unmount, worker exit
and eject integration. Do not substitute a `/dev/diskN` reopen or root worker.
Writing remains a separate future provider decision: upstream fuse2fs warns
that it does not use the journal for writes.

## Btrfs source feasibility

The reviewed upstream reader is
[`adam900710/btrfs-fuse`, commit `b03483b6cc0599c6a940042ff5d31434239b4874`](https://github.com/adam900710/btrfs-fuse/tree/b03483b6cc0599c6a940042ff5d31434239b4874),
committed 5 July 2026. The retained archive SHA-256 is
`48ffc3c1758589e1779bc6ce802e43833e1f62dcece4955be58cc94e4a1cad4f`.
Its root sources are MIT-licensed; its bundled library/test files include
GPL-2.0-only and GPL-2.0-or-later code. The whole executable must not be described
as purely MIT.

**Upstream/source capabilities:** FUSE3 read-only callbacks, read-only device
opens, CRC32C/XXHASH/SHA256/BLAKE2 checksums, metadata/data verification paths,
zlib/zstd/optional-LZO decompression, subvolume traversal, and multi-device/RAID
mapping code. The README says xattr/fattr are missing and subvolumes share the
FUSE mount's `st_dev`. These are implementation claims, not passed macOS tests.
Unchecksummed Btrfs data extents can exist; a successful read cannot promise that
all source content has an on-disk checksum.

**Observed local compiler boundary:** compiling unmodified `main.c` with the
installed FUSE3 includes failed because `accessors.h` includes unavailable
`byteswap.h`. `compat.h` also depends on Linux/asm types. Meson's dependencies
include uuid, libb2, libcrypto, libxxhash, zlib, zstd and FUSE3; xxhash/pkg-config
were not installed in the checked local prefix. Several other compression/hash
libraries were already present, but no missing package was installed.
Diagnostic: `.local/LinuxProviders/btrfs-darwin-syntax.log`.

**Concrete source gaps before a contained read-only mount:**

1. `super.c:btrfs_read_from_disk` advances by `pread`'s return without handling
   zero. An unexpected EOF can leave its loop running forever. Bound reads to
   the owned descriptor's size and handle short/zero reads explicitly.
2. Supported feature masks are declared in `ondisk_format.h`, but the checked
   superblock routine does not enforce them. A nonzero log root is alignment
   checked, not replayed or refused. Admit only an explicitly supported clean
   subset; do not expose a possibly stale tree as a complete healthy volume.
3. `volumes.c` first opens the supplied path read-only, then opens saved device
   paths again while assembling the filesystem. The production helper's identity
   contract requires a retained descriptor adapter. Begin with one device and
   reject multi-device, missing-device, RAID, seed and encryption combinations;
   the current app's physical topology rules already exclude RAID.

The next bounded Btrfs step is a Darwin portability patch plus these reader
admission fixes, then ordinary-file fixtures generated by a trusted Btrfs
formatter and known compression/checksum/subvolume cases. No compatible macOS
Btrfs formatter or write engine was built or tested here. Creating a new Btrfs
driver is not implied by selecting Btrfs in the product scope.
