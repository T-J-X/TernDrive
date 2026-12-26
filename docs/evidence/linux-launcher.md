# Linux read-only worker launcher — 27 September 2026

Status: source implemented and ordinary-user pure checks passed. No root launch,
installation, media attachment or mount was performed by these checks. Build
6/local7 remains the protected installation until a separately recorded complete
replacement. Worker/backend qualification is recorded separately in
[Linux filesystem evidence](linux-filesystems.md).

The closed, non-setuid [launcher](../../LocalSetup/Linux/Launcher/linux-worker-launcher.c)
accepts exactly `mount-readonly {ext|btrfs} UID GID TOKEN`. UID must be nonzero
unsigned decimal, GID unsigned decimal, neither may equal `UINT32_MAX`, and TOKEN
must contain exactly 32 lowercase hexadecimal characters. There are no caller
paths, executable names, mount flags, environment options or regular-file bypass.
The [pure contract](../../LocalSetup/Linux/Launcher/linux-launch-contract.h) is
shared with its tests.

| Kind | Fixed protected worker | Fixed worker arguments |
| --- | --- | --- |
| `ext` | `/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/bin/terndrive-ext-ro` | `--mount /Volumes/TernDrive/TOKEN` |
| `btrfs` | `/Library/Application Support/TernDrive/Providers/linux-ro-local1/btrfs/bin/terndrive-btrfs-ro` | `--source-fd=3 /Volumes/TernDrive/TOKEN` |

Descriptor 3 must already be open `O_RDONLY`, with a **block device**
mode from `fstat`, matching both workers and the helper's integration. The launcher never reopens a
device name or `/dev/fd/3`, and never reads filesystem bytes. An
`S_IFBLK` check does not establish disk identity: the authenticated helper must
bind attachment, generation, parent/protection graph, device geometry, admission
and exclusion to that descriptor. Production refuses character devices and
ordinary regular files. Worker fixture builds remain
separate from this production launcher.

The helper must validate the complete protected provider payload and dependency
closure before launch and supply a fixed launch environment. The launcher's own
observed linked dependency is only `/usr/lib/libSystem.B.dylib`; worker libraries
and macFUSE are separate dependencies. Fixed worker paths alone do not validate
their bytes, signatures, dependencies, installation or readiness.

The launcher opens `/Volumes` and the fixed `TernDrive` directory with no-follow
directory descriptors. Both must be root-owned, not group/world writable, and
have no granting ACL entry; ACL enumeration is bounded to 128 entries. A missing
fixed namespace can be created by the root helper launch. Each token must be
newly created, initially root-owned, then assigned to the requested UID/GID with
mode `0700`. A prior token, symlink or granting ACL fails closed. The read-only
`--self-check` inspects `/Volumes` and an existing namespace but creates nothing.

Before loading a filesystem parser, the launcher disables core dumps, changes
working directory to `/`, retains only the requested primary group, sets the
requested real/effective UID and GID, verifies the sole group, and closes all
inherited descriptors above 3. Only standard input/output/error and admitted
descriptor 3 survive. The foreground worker receives a fixed environment and
fixed arguments. Its own code fixes `ro,nosuid,nodev,noexec`; the helper still
must observe the actual mount flags, owner, identity and live worker before
reporting a mounted filesystem.

The group choice is deliberate. Apple's public
[XNU `setgroups1` source](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_prot.c)
normalizes a zero-length list to one group with GID 0. `setgroups(1, &requestedGID)`
retains exactly the intended primary group and opts out of memberd supplementary
group expansion. This is an upstream-source observation, not a claim that the
public source equals every byte of the installed 27.2 kernel. The credential-drop
branch has compiled but has not yet been exercised as root for this launcher.

Failure cleanup is bounded. Before permanent UID drop, the launcher can remove
only its newly created token after matching its recorded device/inode and using
`unlinkat(..., AT_REMOVEDIR)`. Nonempty directories, replacements and symlinks are
preserved. It never traverses contents or recursively deletes anything. After
UID drop, including worker `execve` failure, the helper owns reconciliation and
empty-token cleanup: the ordinary user cannot remove a token entry from the
root-owned namespace. Direct `execve` preserves the supervised PID; no root
supervisor parent is retained. Worker exit alone does not prove unmount or safe
device removal.

Run the contained checks as the ordinary user:

```sh
python3 Tests/ProviderQualification/Linux/launcher_contract_probe.py
```

The 27 September run passed **569 argument cases, 40 synthetic descriptor cases,
six actual non-device descriptor refusals, nine cleanup cases, ordinary-user
production-launch refusal and read-only namespace self-check**. Actual descriptor
fixtures were owned regular files, a pipe, a socket pair and a private directory;
no disk device was opened. Cleanup cases use ordinary-user-owned temporary
directories and substitute only the observed effective UID to exercise the
bounded cleanup function; they do not run the production entrypoint as root.
All private fixture contents were removed. These tests do not qualify mount
operation, root-to-user handoff, worker parser safety or physical media.

Compilation used C17, macOS 27 deployment, stack protection and
`-Wall -Wextra -Werror -Wconversion -Wformat=2 -Wshadow -Wstrict-prototypes`.
The unsigned result is retained at
`.build/linux-launcher/pure-heobuqm9/result.json`.

| Artifact for this run | SHA-256 |
| --- | --- |
| Launcher source | `b92d9e9f65d59bbb616a63fc779622c8951a0cf964a4b5ace1289c4075b6a331` |
| Contract header | `00dec3321e664cbd8733eebfbb4505b81f8f56a8af3571790b78bc718b546654` |
| Unsigned launcher | `0098a5519e506627df089e936924f0857646040e93e0438f670cb1089ccbd273` |

Signing and complete package assembly will produce separately identified bytes.
No installed-readiness claim follows from this source or pure-test result.
