# Immutable ext mount candidate

`build.py` creates a private ordinary-user build of pinned e2fsprogs 1.47.4
(`7ee1d505ef3b37831215f490411f346fe57e9053`) and copies the already reviewed
macFUSE 5.4 FUSE2 library. It installs nothing. The source archive and its
licences remain in the isolated build. The build record binds source, adapter,
compiler arguments, FUSE headers, library and output hashes.

The executable contract is fixed:

```
bin/terndrive-ext-ro --inspect-fd
bin/terndrive-ext-ro --mount /absolute/owned/empty/mountpoint
```

Both modes require inherited descriptor **3**, opened **O_RDONLY**, referring
to an owned single-link regular file or a block device with checked Darwin
`DKIOCGETBLOCKSIZE`/`DKIOCGETBLOCKCOUNT` geometry. Sizes are bounded from 1 MiB
through 8 TiB, with a separate group-count bound. Character/raw descriptors are
refused. No image/device path or FUSE options are accepted. The mount worker
runs in the foreground. A privileged production launcher must admit only the
helper-selected block descriptor and drop credentials before exec; the engine
rejects root. Engine descriptor admission does not replace helper attachment,
topology, protected-disk or operation-lifetime checks. Do not treat a local
candidate as installed support.

The mounted source name is `/dev/fd/3`; the worker never opens that pathname.
Only a bounded `pread` I/O manager can read source bytes. Every source write,
discard and zero request returns EROFS. FUSE mutation callbacks also return
EROFS. Fixed options include `ro,nosuid,nodev,noexec,default_permissions`;
there is no `allow_other`. Normal unmount ends the foreground worker.

The private mount presents UID/GID as the mounting user's IDs while preserving
file mode bits. This makes a Linux UID 1000 file with mode 0600 readable by the
Mac mount owner without changing source ownership. It does not reproduce
on-disk POSIX ownership. The FUSE mount remains restricted to its mounting user.

Mounting also requires a fixed `resources/EXT2.icns`, `EXT3.icns` or `EXT4.icns`
beside the actual executable's parent directory. The admitted feature set picks
the badge; no resource path or option comes from a caller. The resource must
be a canonical regular ICNS file with bounded size and a matching ICNS length.
The worker passes its path through macFUSE's fixed `volicon` option. The helper
separately validates the protected resource hashes before production launch.

The adapter replaces upstream main/init/destroy, removes journal recovery and
external-journal resolution, rejects unclean or unsupported state, retains
libext2fs checksum validation, and frees state without flushing. It removes
the upstream error-path flush and preserves partial-read failures. Internal
journals must have a clean, bounded, matching-UUID superblock with no journal
feature bits in this initial subset. The conservative filesystem feature
allowlist is in `adapter.h`; read-write support is unavailable.

Build and opt-in qualification:

```
python3 LocalSetup/Linux/ExtMount/build.py
python3 Tests/ProviderQualification/Linux/ext_mount_qualify.py --prepare-only
python3 Tests/ProviderQualification/Linux/ext_mount_qualify.py --run-owned-mounts
python3 Tests/ProviderQualification/Linux/ext_mount_block_qualify.py --run-owned-block-mounts
python3 Tests/ProviderQualification/Linux/ext_mount_block_qualify.py --run-owned-block-mounts --signed-local1
```

The mount commands use only fixtures they create. Coordinate the shared mount
slot first. It verifies exact file bytes, directory and symlink access, EROFS
write refusals, mount flags/owner/FSID, normal unmount, worker exit and unchanged
whole-image hashes. It never attaches physical devices, installs packages,
force-unmounts or kills a worker. A cleanup ambiguity preserves the fixture and
requires investigation of the recorded identity. The block harness wraps the
previously verified ext payloads in a newly created GPT regular image before
attaching it read-only and unmounted. It verifies the backing-image association,
GPT UUID/geometry and IOMedia registry identity and retains separate partition
and whole-device read-only descriptors through mount/unmount. Image cleanup
closes those pins after normal unmount and worker exit, revalidates the exact
owned association, and performs normal `hdiutil detach`; this is separate from
production terminal-descriptor eject. Actual result scope is recorded in
[`docs/evidence/ext-mount.md`](../../../docs/evidence/ext-mount.md).

`--signed-local1` is closed to the exact prepared local1 path and an explicitly
frozen manifest SHA-256 in the harness; it refuses before that hash is recorded.
It runs the signed payload in place, verifies the icons through the mounted
virtual icon file and FinderInfo flag, and never copies or re-signs executables.
