# Native NTFS attributes and literal AppleDouble names — 27 September 2026

**Passed owned-image subset:** explicitly replacing `auto_xattr` with `native_xattr`, while retaining `streams_interface=openxattr`, preserved foreign literal `._` files and passed the tested Finder/native-metadata operations on macOS 27.2 (`26B5091g`), arm64, NTFS-3G 2026.9.18 and macFUSE 5.4.0's kernel backend. Removing `auto_xattr` alone did not solve the problem.

**Build 6 with local7 is now installed and verified** in the protected app location. The [installed evidence](build6-installed-272.json) records the authenticated helper and a separate root-owned disposable GPT/NTFS image lifecycle: format, writable user mount with native extended attributes observed, normal unmount, worker exit, eject and helper-reported normal cleanup. The post-test census found no NTFS worker or macFUSE mount. No physical device was touched.

The 30 Finder/native-API checks and 24 transfer cases below remain separate ordinary-user regular-image results. They do not establish positive installed GUI copy/capture integration, which remains unexercised.

## Three presets, different observed behavior

| Preset | Owned-fixture observation | Evidence |
| --- | --- | --- |
| `auto_xattr,streams_interface=openxattr` | Creating a directory replaced an unrelated, pre-existing literal `._folder` with 4096-byte AppleDouble metadata containing `com.apple.provenance`. The change occurred at `mkdirat`, before child copying or app-applied metadata. | Transfer fixtures `_m7uzhat`, `yubr9l7s`, `q5ulzxlo`; the first has `directory-metadata-offline-investigation.json`. |
| `streams_interface=openxattr`, without either xattr flag | Creating the directory deleted the foreign literal companion. Restoring userspace callbacks alone was insufficient. | Transfer fixture `3_pzkmv6`. |
| `native_xattr,streams_interface=openxattr` | Native attribute capability was valid and set. Tested literal companions retained their bytes through creation, attribute changes, rename and deletion of the corresponding file/directory. | Transfer fixtures `ld9kl8a2`, `134modfp`, passing small corpus `v_t4uk3h`, final large corpus `6osfs32k`; independent Finder fixture `wkj69g0k`. |

Transfer fixtures reside under `.build/provider-transfer-qualification/fixture-<suffix>/`. The intermediate native runs had a separate harness observation defect: Foundation directory enumeration filtered `._` names even though offline `ntfsls` showed those files remained present. The corrected harness uses raw descriptor directory enumeration: its small corpus passed 22 cases, and its final large corpus passed 24 cases with 285 matching offline hashes. Neither that observation defect nor the failed earlier presets should be silently relabeled as a passing run.

The fixed candidate options, with the same typed requesting-user IDs and validated volume label, are:

```text
rw,norecover,no_def_opts,no_detach,windows_names,nosuid,nodev,noexec,
uid=<requesting UID>,gid=<requesting GID>,fmask=0177,dmask=0077,
usermapping=/dev/null,local,native_xattr,streams_interface=openxattr,
volname=<validated label>
```

Only `auto_xattr` → `native_xattr` changes this preset. The security, ownership, Windows-name, recovery and foreground-worker controls remain unchanged. No engine rewrite was needed.

## Passed checks and exact artifacts

The [independent Finder/native-attribute harness](../../Tests/ProviderQualification/NTFS/native_xattrs_finder.py), with its [contained mount snapshot](../../Tests/ProviderQualification/NTFS/native_xattr_mount_snapshot.c), passed **30 checks**:

- Finder duplicated, renamed, copied back and deleted its own fixture folder. File data, user xattr, 32-byte FinderInfo, resource fork and directory xattr matched the source.
- Native file metadata survived a hard link and deletion of the original name. Directory metadata survived rename. API-created data, metadata and recorded modification times survived normal unmount and a separately observed read-only remount.
- Eight combinations covered files/directories, fresh/year-2000 companion timestamps, and literal companions created before/after the corresponding object. Both original and rename-destination literal companions retained bytes through create, native xattr set, rename and delete. OS-created `com.apple.provenance` was observed in all eight cases.
- Invalid Windows filenames and stream names were refused. Read-only creation returned `EROFS`. Both mounted instances reported valid native extended-attribute capability, normally unmounted and exited their foreground workers with status zero. The full image hash remained unchanged across read-only mounting.

Finder's round trip occurred during one writable mount; persistence across remount is independently demonstrated by the API-created fixtures. The initial Python harness attempt lacked `os` xattr methods and never reached Finder. The corrected harness uses bounded, no-follow calls to the public Darwin libc xattr ABI. Both attempts cleaned up normally; the failed attempt remains in the portable record. Independent Astra Ultra review found no remaining substantive issues.

| Evidence/artifact | SHA-256 |
| --- | --- |
| [30-check portable evidence](../../Tests/ProviderQualification/NTFS/Evidence/2026-09-27-native-xattrs-finder.json) | `2b7f3e42aac3e61938e03eb2c8d9e42017fe1040cee246856dbfa25dd7cf5224` |
| Finder raw result, `.build/provider-native-xattrs/fixture-wkj69g0k/result.json` | `daef4be499ced65174631abd64c6fe2474e2fdf3fcff2108466428e1ef7d1d6a` |
| [24-case TransferKit portable evidence](../../Tests/ProviderQualification/Transfer/Evidence/2026-09-27-native-xattrs-link-publication.json) | `4cebc0a76a390987a8d05ac506a8ef4fb5d945e0911378566cf2197d3f0f8f1b` |
| Final TransferKit raw result, `.build/provider-transfer-qualification/fixture-6osfs32k/result.json` | `741114b7fbeb124ba3d9ce568271469073b6d7fd51c43f778aa5d4d3bb61fedd` |
| Exercised `TransferFileSystem.swift` | `251ecf19ad779e7ca81aefbac2edb6f6f752e0edecd4446f3142c9746a949cf3` |
| Unchanged NTFS worker | `a6c181a5ac1ed01127d86438d87bc2ccbd1c84ed9d082818a95b477fdcfaf631` |
| Unchanged protected-payload libfuse | `e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655` |

The final TransferKit run includes a 4,294,971,393-byte file and 256 small files totaling 294,784 bytes on an 8 GiB owned image. All 24 cases and 285 independent offline hashes passed, with normal unmount, worker exit zero and no remaining mount. The standalone qualification destination did not exercise the production launcher, protected helper or positive production fresh-NTFS capture. The exact run's source hashes remain recorded even when provider pins subsequently change.

The installed local7 manifest has SHA-256 `d19ef959b1a02eac231e1856dd2022e87af717b66d5087d42da4a0d4c50d7bba`; its launcher is `7f746027feb87618631fb78ee5cf8f38813122550e07a1a226032c0f57785c7c`. Worker, formatter, inspector and libfuse hashes match the standalone exercised artifacts. Exact app/helper signatures, protected identities and the installed lifecycle result are retained in the linked build-6 evidence.

The transfer experiment requires the explicit new preset flag:

```sh
python3 Tests/ProviderQualification/Transfer/qualify_owned_ntfs.py --run-owned-ntfs-transfer --native-xattrs --large-corpus
```

Without `--native-xattrs`, that harness retains the old `auto_xattr` preset for historical baseline comparisons. Its earlier evidence is preserved separately; the default is not the newly qualified preset.

To repeat only the self-owned Finder experiment:

```sh
python3 Tests/ProviderQualification/NTFS/native_xattrs_finder.py --run-owned-native-xattrs-finder
```

This accepts no target path/device, attaches no image as a disk, runs without root and never force-unmounts or kills a filesystem worker. It requires the exact recorded staged artifacts and installed macFUSE version. Finder operations address only its private fixture; coordinate them with other GUI tests.

## Source explanation and limits

The [official macFUSE option documentation](https://github.com/macfuse/macfuse/wiki/Mount-Options#auto_xattr) says `auto_xattr` suppresses userspace xattr callbacks and uses AppleDouble. The macFUSE 5.4.0 release tree `4852a23cf56e2e9ace90ff669c68b5f860dc1d82` pins Library-2 commit [`fe59bf43f1a2f249ed8d82c7d28739121ee703a2`](https://github.com/macfuse/library/blob/fe59bf43f1a2f249ed8d82c7d28739121ee703a2/lib/mount_darwin.c#L155), whose Darwin option table forwards `native_xattr`.

Historical open kext commit [`534773bd3135f04b7f6fb801faa2f8991daf4a6b`](https://github.com/osxfuse/kext/blob/534773bd3135f04b7f6fb801faa2f8991daf4a6b/osxfuse/fuse_vfsops.c#L905) advertises `VOL_CAP_INT_EXTENDED_ATTR` only for that explicit flag. Public XNU commit [`f6217f891ac0bb64f3d375211650a4c1ff8ca1ea`](https://github.com/apple-oss-distributions/xnu/blob/f6217f891ac0bb64f3d375211650a4c1ff8ca1ea/bsd/vfs/vfs_syscalls.c#L1855) uses the capability to enable `MNTK_EXTENDED_ATTRS`; its non-native create/remove/rename paths couple operations to literal `._` siblings without an application ownership token. The current macFUSE 5.4 kernel and exact macOS 27.2 provenance policy are closed source. Older public code explains the mechanism; the current owned-fixture observations establish the tested behavior.

Pinned NTFS-3G commit `a784bbad0f3af595146427f27ed85ce0ea7e4257`, with `HAVE_SETXATTR=1`, registers native Darwin xattr callbacks. `src/ntfs-3g.c:3075–3145,3433` and `src/ntfs-3g_common.c:755` map ordinary open-namespace attribute names to named `AT_DATA` streams on the same file/directory. Recognized `system.ntfs_*` keys are special metadata interfaces, so arbitrary xattr names are not universally interchangeable. ResourceFork replacement has nontruncating semantics; the test explicitly removes and recreates it to shrink. These results do not qualify every value size, error path or stream feature.

**The app's copy policy still omits xattrs and resource forks.** Native provider support does not change that policy or establish full Finder/Windows metadata fidelity. There is no migration of historical AppleDouble metadata, no Windows round-trip result and no newly enabled writable mounting of existing NTFS volumes. Do not delete, hide, rename aside or restore a foreign literal companion as a workaround. Preserve the [existing-volume health restrictions](ntfs-readonly-health.md), the exact provider/host qualification and the [installed/source distinction](../../handover.md).
