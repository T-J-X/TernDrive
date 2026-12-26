# Btrfs read-only adapter

This is a Darwin/macFUSE3 adaptation of `adam900710/btrfs-fuse` at
`b03483b6cc0599c6a940042ff5d31434239b4874`, not a new filesystem driver.
Its pinned archive and complete patched source hashes are retained in each
private build record. Preserve the upstream MIT and bundled GPL notices.

```sh
python3 LocalSetup/Linux/BtrfsMount/build.py --build
```

The script creates a unique `.local/LinuxProviders/btrfs-mount-build-*` candidate;
it never installs anything or opens a disk. `bin/terndrive-btrfs-ro` links the
exact copied `lib/libfuse3.4.dylib` through
`@executable_path/../lib/libfuse3.4.dylib`. The library's original bytes and vendor
signature remain intact. The engine receives an ad-hoc test signature after
relocation. Dedicated personal signing, protected packaging and installed helper
qualification remain separate steps. The official MFMount framework and
`mount_macfuse` dependency closure must also be verified for root deployment.

Mounting requires the reviewed `resources/BTRFS.icns` sibling asset. The worker
derives its canonical path from its actual executable, validates the ICNS header
and length, and retains a read-only descriptor while running. The built-in
macFUSE3 `volicon` module supplies virtual root `.VolumeIcon.icns` bytes and the
FinderInfo custom-icon flag; it does not edit the Btrfs source. A literal source
file with that name is hidden during the mount and preserved on disk. Production
must protect and hash-pin the icon with the executable and library because the
module subsequently reads that fixed pathname. There is no client icon option.

Worker contract, after dropping privileges to the requesting user:

```
terndrive-btrfs-ro --source-fd=3 /absolute/private/empty/mountpoint
```

Descriptor 3 must be `O_RDONLY` and a regular fixture or block device. The
production launcher permits block devices only. The reader duplicates this
capability; it never reopens `/dev/fd/3` or a device pathname. Block capacity is
read through `DKIOCGETBLOCKSIZE`/`DKIOCGETBLOCKCOUNT`, with a power-of-two block
size from 512 through 65536. `--check-fd=3` alone performs read-only metadata
admission and exits without mounting or loading the icon. Neither interface
accepts arbitrary FUSE options. The worker refuses root execution and fixes
foreground, single-threaded `ro,nosuid,nodev,noexec,fsname=/dev/fd/3` mounting.

Initial subset: one device, CRC32C, 4096-byte sectors, 16384-byte nodes, no pending
log, no seed/error/unknown flags, incompatible feature mask at most `0x363`,
read-only-compatible mask at most `0x3`, and SINGLE or same-device DUP mappings.
All other profiles and missing devices refuse. Compression and encoded extents
are deliberately refused; decompression code is not linked. Unchecksummed data
extents refuse reads. Checksummed inline data, ordinary files, sparse/preallocated
extents, directories and symlinks retain upstream traversal. Subvolumes and broad
real-world geometries remain outside the recorded fixture qualification.

The patch adds source-capacity/EOF guards, exact checksum admission, leaf/node
item bounds, bounded map/root counts, safe callback byte-range adaptation and
end-of-directory handling. Negative next-leaf read errors propagate rather than
turning into zero-filled holes, and directory file types are bounded before
conversion. The build runs focused regressions for both reviewed defects and
records the actual macFUSE headers used. Bounds violations terminate the unprivileged reader;
they do not authorize a forced unmount or a writable recovery. The helper must
retain ownership and reconcile an unexpected worker failure.

Run only the explicitly opted-in harnesses:

```sh
python3 Tests/ProviderQualification/Linux/btrfs_mount_qualify.py --qualify-owned-images
python3 Tests/ProviderQualification/Linux/btrfs_mount_block.py --qualify-owned-block-image
```

Both create their own known-content regular fixtures. The second wraps a fresh
fixture in an owned GPT image, attaches it read-only without automount, binds its
image/partition identity and retains descriptors through FUSE unmount and worker
exit. It then retires the test pins, revalidates the owned image association and
detaches normally; this is not a production terminal-descriptor eject proof. Neither
accepts a disk or image target argument. See [the evidence](../../../docs/evidence/btrfs-mount.md)
for the exact successful binaries and remaining limits.

Both harnesses may select an already built candidate under `.local/LinuxProviders`
with the paired `--provider` and `--provider-sha256` arguments. The block harness
also has a closed `--signed-local1 --manifest-sha256 <reviewed hash>` mode for the
fixed `.local/MountProviders/protected-existing-local1` payload. It validates the
complete signed manifest and dependency set before creating any attachment.
