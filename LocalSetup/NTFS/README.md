# Local NTFS candidate setup

This is a personal-use experiment on the recorded Mac. The app's everyday NTFS mutation controls remain disabled until the full safety and Windows evidence passes. See [observed results](../../docs/evidence/ntfs-feasibility.md).

## Selected experimental stack

- NTFS-3G **2026.9.18**, upstream tag commit `a784bbad0f3af595146427f27ed85ce0ea7e4257`; GPL-2.0-or-later.
- Official macFUSE **5.4.0**, with separately licensed libfuse 2.9.9, MFMount 2.3/build 5, and FSKit extensions 2.0/build 11.
- macOS **27.0, 26A428**, arm64. The kernel backend has passed an owned regular-image subset. The first explicit FSKit attempt failed because its file-system extension is not enabled; kernel approval and FSKit enablement are separate.
- Owned-image experiments run as the signed-in user. A separately signed protected candidate is staged for the supported local Installer; staging is not proof of installed trust or helper execution. Exact revisions and hashes are in the evidence record.

## Official installation

The downloaded files are local ignored artifacts:

- `.local/NTFS/macfuse-5.4.0.dmg`, SHA-256 `861814f0ac7fa8f6547ea40cdd49a36ac84bcc7d34f38a1fa74e8cf68b0401c5`.
- `.local/NTFS/Install-macFUSE-5.4.0.pkg`, SHA-256 `aff74591d86b2852ee98fb485a6fdc817459425d5efb00f3460fb771524c384b`.

The [official release](https://github.com/macfuse/macfuse/releases/tag/macfuse-5.4.0) supplied the DMG and matching release-asset hash. `pkgutil --check-signature` identifies **Developer ID Installer: Benjamin Fleischer (3T5GSNBU6W)**, an Apple-notarized package; `spctl --assess --type install` accepted it. Use its supported Installer UI, not a copied binary or shell installation shortcut. The user installed and approved macFUSE, then rebooted during this session. The installed receipt and library hash were rechecked afterward.

For FSKit, the supported setup is System Settings → General → Login Items & Extensions → File System Extensions, enabling macFUSE's file-system extensions. The installed MFMount framework points to `x-apple.systempreferences:com.apple.LoginItems-Settings.extension?ExtensionItems`. Its installed IDs are `io.macfuse.app.fsmodule.macfuse` and `io.macfuse.app.fsmodule.macfuse-local`. Their presence is not proof they are enabled; the actual mount error is the evidence.

The [official setup guide](https://github.com/macfuse/macfuse/wiki/Getting-Started) distinguishes FSKit from the kernel backend. FSKit does not require Recovery security changes. Kernel use on Apple silicon can require Reduced Security, third-party kernel-extension approval, and restart. Those steps belong to the user and the supported system UI. This session did not disable SIP or Gatekeeper or change security policy through scripts. Do not mechanically append `27` to a kernel-extension path: the installed package has extension directories `12`, `14`, and `26`; macFUSE selects the appropriate one.

## Reproduce the contained builds

Run from the repository as the ordinary signed-in user. Python 3.12 or newer is needed for safe archive extraction (`3.14.7` was used). Build scripts never call `make install`, register a driver, or execute as root.

```sh
python3 LocalSetup/NTFS/build-source-candidate.py --build-source-candidate
python3 LocalSetup/NTFS/build-fuse-candidate.py --build-external-fuse-candidate
```

The first script builds a local `pkgconf` and the earlier 2026.7.7 formula candidate's offline tools. The second builds the selected 2026.9.18 with `--with-fuse=external` against the SDK extracted from the exact verified official package. It preserves normal macOS filename normalization, disables optional reparse plugins, and statically incorporates libntfs-3g. It records the worker hash, configure arguments, and linked libraries in `.work/fuse-build-result.json`.

The source-only `--version` check uses explicit user-process library lookup into the extracted SDK. Installed-backend tests use a fixed environment with no `DYLD_*` injection. Neither mechanism supplies privileged artifact trust. `.work/` and its logs, generated files, and disposable image files are ignored local evidence, not redistributed dependencies.

## Reproduce owned-file checks

These harnesses accept no arbitrary device, existing image, mountpoint, or output path. Each creates its own private directory and new regular file with exclusive creation, refuses root, never attaches a physical or BSD device, and never uses forced unmount or repair. Formatter `--force` is used only because `mkntfs` otherwise rejects a regular file; production command policy does not emit it.

```sh
python3 Tests/ProviderQualification/NTFS/owned_image_probe.py --run-owned-image
python3 Tests/ProviderQualification/NTFS/fskit_owned_image.py --run-owned-image-fskit
python3 Tests/ProviderQualification/NTFS/fskit_owned_image.py --run-owned-image-kernel --verify-remount
python3 Tests/ProviderQualification/NTFS/fskit_owned_image.py --run-owned-image-kernel --finder-probe --verify-remount --finder-metadata-options
python3 Tests/ProviderQualification/NTFS/unsafe_state_probe.py --run-owned-unsafe-state-probe
python3 Tests/ProviderQualification/NTFS/descriptor_owned_image.py --run-owned-descriptor-kernel --use-protected-payload
python3 Tests/ProviderQualification/NTFS/block_descriptor_owned_image.py --run-owned-block-descriptor
swift test --package-path Packages/MacNTFSCore --filter NTFSProviderPolicyTests
```

Select a backend explicitly; the harness never falls back automatically. Kernel testing requires the user's completed system approval. The optional Finder probe can trigger macOS Automation authorization for Finder. It duplicates, renames, reads back, and deletes only a generated corpus file on the owned image. It never empties the Trash or acts on the user's attached drives.

A failed mount can return exit zero and print an internal “Mounted” log line; the harness instead checks the actual OS mount, exact image source, provider, user ownership, real byte writes, persistence, normal unmount, and foreground-worker termination. A failed or uncertain cleanup preserves any live worker and logs its PID. Investigate that exact fixture instead of blindly restarting or killing it.

The passing Finder kernel preset uses `local,auto_xattr,streams_interface=openxattr` in addition to the fixed no-repair/user-access options. The synthetic unsafe-state harness observes engine behavior only: the dirty flag alone was accepted read-write, while a synthetic hibernation signature fell back to read-only. Both full-image hashes remained unchanged during those observe-only mounts. These results require the app's independent unsafe-state denial; they do not qualify real Windows dirty or hibernated volumes.

The block-descriptor harness is the sole exception to the no-attachment description: it creates its own private 512 MiB image, attaches that exact image, verifies current IOMedia identity, holds the whole device open, and obtains a partition block descriptor with `O_EXLOCK`. It releases the redundant advisory flock, verifies ordinary competing partition and whole-device raw access is still refused, then formats only through the retained descriptor with no force flag. It accepts no existing image or device argument. The engine's exact FD 3 canonicalization patch and fixed privileged launcher are documented in the feasibility evidence.

`prepare-protected-payload.py --prepare-local2-launcher` prepares the reviewed second local revision without changing frozen original artifacts. It copies the verified engine closure, builds/signs only the updated fixed-path launcher, and writes a separate manifest for `/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local2`. It never installs or runs a root operation. An existing staged revision is not overwritten. The app's local Installer assembly validates and copies those exact bytes; it must not resign them after fixture testing.

## Bounded volume labels, revision 6

The next launcher accepts `mount-kernel UID GID TOKEN LABEL`. The helper passes an `NTFSMountLabel` created from the reviewed plan; the C launcher independently validates strict UTF-8, at most 32 UTF-16 units and 128 UTF-8 bytes, and rejects NTFS-reserved characters, commas, and C0/C1 controls before creating a mountpoint. Labels are preserved without trimming or truncation. Only the helper-issued random token determines the mount path. A comma is refused because it would delimit another FUSE option.

The frozen revision-5 `protected-payload-local2` directory and manifest remain unchanged. Revision 6 is staged separately at `.local/NTFS/protected-payload-local6`, targeting `/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local6`. Only the launcher bytes changed; the worker, formatter, inspector, and libfuse hashes remain identical. [Label evidence](label-revision6-evidence.json) records the signed candidate and pure checks. Staging and signing do not establish installed root execution or qualify additional NTFS operations.

```sh
python3 Tests/ProviderQualification/NTFS/launcher_label_probe.py
swift test --package-path Packages/MacNTFSCore --scratch-path .build/provider-transfer/swift --filter 'NTFSMountLabelTests|NTFSProviderPolicyTests'
```

The launcher probe compiles only a pure validator and an unsigned launcher, then runs 556 argument fixtures without media access. The Swift run passed 17 tests in the provider and label suites. The unsigned staging mode is `prepare-protected-payload.py --stage-unsigned-bounded-label-revision`; it writes an explicitly non-installer manifest. The signed mode is `--prepare-bounded-label-revision`, uses the existing dedicated identity, and never replaces an existing revision-6 output. Both modes preserve revision 5. The complete helper candidate must pin the signed local6 launcher and manifest before installation; a local2 launcher does not accept the new argument contract.

## Remaining qualification

The tested image is not a physical drive. Root-controlled installation/dependency closure, raw-device identity/exclusion, independently safe health inspection, dirty/hibernated/encrypted/unsupported refusal, app/helper lifetime, actual user-data transfers, Windows read/write/check round trips, and authorized hardware tests remain separate gates. `norecover` is required but does not reject the independent dirty-volume flag by itself. `ntfs-3g.probe --readwrite` is not a read-only health query and is never used here.
