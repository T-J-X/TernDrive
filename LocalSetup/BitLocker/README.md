# Local read-only BitLocker provider

This directory builds an ordinary-user filesystem worker by placing libbde's decrypted reads behind NTFS-3G's existing device abstraction. It does not implement a new cryptographic algorithm or filesystem driver. The encrypted source is never opened by pathname, opened writable, repaired, or decrypted in place. No plaintext image is created.

**The current candidate passed actual read-only access to a Windows-created XTS-AES128 encrypted NTFS partition through an inherited block descriptor**, including file hashes, wrong-password refusal, read-only write errors and normal cleanup with unchanged encrypted bytes. Exact personally signed repetition and protected installed operation remain separate gates. See [the evidence record](../../docs/evidence/bitlocker-readonly.md).

## Source and dependencies

- libyal/libbde release `20260916`, upstream alpha: `https://github.com/libyal/libbde/releases/tag/20260916`. Release archive SHA-256 `22a27c81f7e8a513235c18d642889b690fefd34aa5ee687929103be62246da68`.
- NTFS-3G `2026.9.18`, the repository's existing pinned archive and Darwin descriptor patch. Archive SHA-256 `bcf3cf301a79e42d330128ffb52d4cf615bd1d30c10a92d9d8d14f2bb4fcd9bf`.
- The existing qualified macFUSE 2 ABI user library, copied byte-for-byte into the candidate. The host macFUSE 5.4 kernel backend remains a separate dependency with separate terms.

libbde is built statically with bundled dependencies, without OpenSSL, multi-thread support, Python bindings, verbose output or debug output. The worker uses NTFS-3G's single-thread FUSE loop. The candidate retains source/build records; this is a private local build, not a distribution packaging claim. Upstream library/engine licenses continue to apply.

## Fixed process contract

The authenticated root helper invokes the protected non-setuid launcher with exactly:

```
bitlocker-worker-launcher mount-readonly UID GID TOKEN32lowerhex
```

The launcher requires inherited FD 3 to be an `O_RDONLY` block descriptor and FD 4 to be an `O_RDONLY` FIFO. It creates only the operation-derived protected mountpoint, permanently drops UID/GID/supplementary groups, discards extra descriptors and uses a fixed environment. It then executes only:

```
/Library/Application Support/TernDrive/Providers/bitlocker-ro-local1/bin/terndrive-bitlocker-ro --source-fd=3 --secret-fd=4 /Volumes/TernDrive/TOKEN32lowerhex
```

No caller-supplied executable, source path, mountpoint, option string, secret argument or environment entry is accepted. The helper must validate the launcher, worker and sibling library against its protected dependency manifest before launch. Production accepts a currently admitted external physical partition and current whole-device identity, not an arbitrary image or BSD name.

The ordinary-user worker also accepts a same-user singly linked regular file through FD 3 for owned-image qualification. This is not an escape hatch in the root launcher. Both source kinds use `dup` and bounded `pread`, never `open("/dev/fd/3")`. The frontend fixes `ro,norecover,nosuid,nodev,noexec,windows_names,native_xattr,streams_interface=openxattr`; device writes return `EROFS`. The existing NTFS Darwin icon adapter presents a virtual NTFS desktop badge from the mandatory fixed sibling `resources/NTFS.icns`; it never writes an icon into the encrypted source. The protected dependency manifest must pin that icon too.

## Transient credential frame

FD 4 contains exactly an eight-byte header followed by a bounded UTF-8 payload and EOF:

| Bytes | Meaning |
| --- | --- |
| 0–3 | ASCII `BDE1` |
| 4 | `1`: password, `2`: recovery password |
| 5 | zero |
| 6–7 | unsigned big-endian payload byte count, 1–1024 |
| 8 onward | payload, no NUL or trailing bytes |

Recovery passwords use eight six-digit groups separated by hyphens, 55 bytes total. Swift validates each group's divisibility by 11 and range, and libbde independently validates the supplied recovery password.

The authenticated XPC credential frame is a separate transient argument, never part of the generic Codable request or operation journal. The helper writes it once to an anonymous pipe before launch. The worker disables core dumps, locks and wipes its temporary input buffer, closes FD 4 after consumption, and never prints libbde error backtraces. Swift and library internal copies are not claimed to have guaranteed secure-memory erasure. No Keychain persistence is implemented.

## Lifecycle

`BitLockerCoordinator` records nonsecret acceptance before opening device capabilities or launching a worker. It owns startup beyond GUI disconnect, serializes admission/reconciliation/finish, and resolves a lost reply by request ID without replaying the secret or unlock. Normal unmount, worker exit and whole-device eject are distinct states. Full eject revalidates current identity and uses the existing descriptor-consuming terminal eject boundary. Different-boot recovery requires an independent mount-absence proof; same-boot uncertainty remains blocked.

The boot-sector recognizer classifies only a bounded Windows 7+ FVE header and bounded metadata locations. Recognition is not proof of a supported protector, successful decryption, filesystem health, eligible media or safe mounting.

## Reproducible checks

`build-library.py --build` creates a private source/static-library candidate. `build-worker.py --build --library-record PATH --library-record-sha256 SHA256` requires the pinned record and builds a separate immutable worker/launcher candidate. Neither installs or signs with the user's personal identity.

The opt-in `Tests/ProviderQualification/BitLocker/source_negative.py --qualify-owned-regular-refusals --build-record PATH --build-record-sha256 SHA256` creates its own regular files, exercises only the library adapter, refuses arbitrary source arguments, and records whole-image hashes. It does not mount, attach or access physical media.

The encrypted-volume frontends are `mount_qualify.py --qualify-owned-encrypted-image` and `block_qualify.py --qualify-owned-encrypted-block` in the same qualification directory. Both require an exact hashed build record and a hashed Windows fixture record under the closed `.local/BitLocker/encrypted-fixture-UUID` layout; credentials come only from that fixture's private memory-only broker. The block frontend copies the known encrypted partition into a newly owned GPT file before attaching it read-only, pins its whole and partition identities, and uses only normal unmount, worker exit and owned-image detach. Its detach is harness cleanup, not production terminal-descriptor eject qualification. Neither frontend accepts an arbitrary device path. The ad-hoc block frontend passed its recorded encrypted-volume subset; the earlier regular-image frontend attempts stopped at parser refusals and are not mount successes.

Adding `--signed-local1 --manifest-sha256 SHA256` selects only the fixed complete staged payload after validating its personal signatures and exact manifest. It also binds the reviewed input worker to the supplied original build record. The actual mounted worker uses the signed bytes; the separate no-mount source probe remains the explicitly hashed original qualification tool. This mode never accepts a caller-selected payload directory.
