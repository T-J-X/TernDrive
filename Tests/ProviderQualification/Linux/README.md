# Linux filesystem owned-file qualification

This opt-in harness builds pinned e2fsprogs tools and tests **regular files owned by
the harness**. It never attaches a disk image, mounts a filesystem, supplies a disk
device node to a tool, installs a package, registers a helper, or changes macFUSE. It refuses root
execution and has no input-image or device-path argument.

From the repository root, with Python 3.11 or newer and the selected Xcode tools:

```sh
python3 Tests/ProviderQualification/Linux/prepare-tools.py --build-owned-tools
python3 Tests/ProviderQualification/Linux/qualify-owned-files.py --run-owned-files
```

The first command downloads the upstream commit archive only when absent, checks
the fixed SHA-256, verifies 2,333 extracted source files against that archive, and
builds in a fresh `.local/LinuxProviders/e2fsprogs-build-<UUID>` directory,
preserving previous runs. There is no `make install`. The unused installation prefix is deliberate. The configure invocation
uses a relative source path and `MAKE=/usr/bin/make`, because this checkout and
the selected Xcode app have spaces in their paths.

The second command verifies the recorded local research artifacts, source headers
and generated headers, then creates a
new private UUID directory under `.local/LinuxProviders`. It formats three
128 MiB regular files as ext2/ext3/ext4, each containing a generated 2,097,408-byte
file. Its C probe accepts only an inherited ordinary-user-owned regular-file
descriptor opened `O_RDONLY`; `unixfd_io_manager` does not reopen a source path.
The probe uses the real libext2fs parser and reads the generated file, retaining
metadata checksum validation. It does not run e2fsck, inspect an external
journal, replay a journal, flush, or repair. The feature allowlist is deliberately
limited to the tested creation profiles.

Fourteen cases compare complete image SHA-256 before and after each probe:

- ext2/ext3/ext4 clean file reads, with exact byte comparison.
- Refusal of unclean state, error state, recovery-required state, orphan list,
  external-journal device, encryption feature, MMP, unknown incompatible and
  read-only-compatible features, invalid ext4 superblock checksum, and a writable
  inherited descriptor.

Negative feature/state cases use modified copies of an ext2 fixture without
metadata checksums so each intended admission check can be isolated. They are
synthetic flags, not evidence for a real crashed Linux journal or encrypted
filesystem. The checksum-negative case separately modifies the real ext4 image.

`report.json` records build/source identities, host, exact cases and hashes.
Images/logs remain as ordinary files in the printed run directory; there are no
attached-media resources to settle. A read-probe timeout is bounded and applies
only to that ordinary-user read process. Format commands are not killed by a
generic timeout.

This is an **owned-file format/read-only-library subset**, not an installed
provider, mount qualification, production device admission, complete ext4 health
check, or Btrfs implementation. See [the evidence and concrete next
steps](../../../docs/evidence/linux-filesystems.md).
