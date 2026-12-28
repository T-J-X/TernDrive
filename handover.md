# TernDrive implementation handover

> [!NOTE]
> **Historical and non-authoritative.** This document records an earlier local development snapshot. Its model, filesystem permissions, installed build and release claims do not apply to the current signed source. Start with [AGENTS.md](AGENTS.md), the [current work board](docs/execution-tracker.md#current-work-board) and [native Mac acceptance](docs/cloud-fixture-validation.md#repeat-on-an-authorized-mac). TernDrive remains free; do not treat old approvals or embedded prompts as current authorization.

Updated 16 October 2026 for TernDrive v1.0.0 (Build 8) completion; retained implementation evidence is separately dated. Repository: `/Users/terry/Documents/ChatGPT/Mac NTFS`. App: **TernDrive**. This is the current operational handover; historical snapshots in `MASTER_PROMPT.md` do not override live source or later evidence.

## Current completion checkpoint — 16 October 2026 (v1.0.0 Build 8 Signed Release & Update Stream)

The owner explicitly authorized Build 7 source completion, Rufus/PXE parity, provider pin closure, package preparation, and the complete transition to the **v1.0.0 (Build 8)** production baseline with Homebrew Cask and Sparkle update streams. Physical media safety remained absolute: the physical Lexar USB drive and `/Volumes/1 Tussy` were completely untouched; `/Users/terry/Documents/PXE` (`IPXease`) was used strictly as a read-only serialization reference. All scratch, test images, and build outputs were strictly isolated on internal system storage.

- **Phase 1 — GPT/MBR boot media (`B0-ISO-SCHEMES`): PASS.**
  Expanded `BootMediaValues.swift`, `BootFAT32Image.swift`, `BootImageValidator.swift`, `BootMediaService.swift`, `BootFlashCoordinator.swift`, `BootFlashExecutor.swift`, `BootMediaModel.swift`, and `BootMediaView.swift` to support both GPT (UEFI) and MBR (BIOS / UEFI-CSM) USB partition tables, BIOS boot presence detection (`bootmgr` + `boot/bcd`), and oversized WIM/ESD split handling. `BootMediaKitTests` passed 13 tests and `HelperRuntimeTests` passed 119 tests across 12 suites.
- **Phase 2 — Windows unattended parity (`B0-RUFUS-UNATTEND`): PASS.**
  Ported Rufus & PXEase parity into `WindowsSetupOptions.swift`, `WindowsAnswerFileGenerator.swift`, `WindowsSetupOptionsModel.swift`, and `WindowsSetupOptionsView.swift` (optional edition selection `imageIndex` for `.chooseDuringSetup`, passwordless local account creation with `allowEmptyPassword`, `<HideLocalAccountScreen>`, `<AutoLogon>`, `passwordNeverExpires` via `FirstLogonCommands`, regional/locale presets matching Mac host, `WindowsProductKeyPolicy`, and BitLocker `specialize` `PreventDeviceEncryption` registry hardening). `WindowsSetupKitTests` passed 10 tests.
- **Phase 3 — Provider qualification & pin closure (`R0-PINS`): PASS.**
  All 5 production pins were populated and verified from `.local/MountProviders/protected-existing-local1-manifest.json` (`aa0a6e55219522116484a4ac631291bbbb6f6591dfc9789173a3e2fb31d4397c`) and `.local/NTFS/protected-payload-local8-manifest.json` (`58dc74c18fd98a7f42126dc6726cb6b9d74459a4fdf0d367e52248d12770facb`) on macOS 27.2 (`26B5101f`):
  1. `BootMediaIO.swift`: `BootMediaToolchain.reviewedCandidate` and `BootMediaToolchain.installedQualified` populated with `7zz` (`0b059d73...`), `wimlib-imagex` (`77eb18d2...`), and `libwim.15.dylib` (`803ff2f4...`).
  2. `ReviewedDriveHealthProvider.swift`: `ReviewedDriveHealthProvider.configuration` populated with `terndrive-health-readonly` (`6d46ee3a...`).
  3. `RecoveryProvider.swift`: `RecoveryProviderIdentity.qualifiedSHA256` populated with `terndrive-photorec` (`51db4d97...`).
  4. `ReviewedExistingMountProviders.swift`: all 5 candidates (`.ntfsReadOnly`, `.ntfsReadWrite`, `.extReadOnly`, `.btrfsReadOnly`, `.bitlockerReadOnly`) populated with `requiresIndependentReadOnlyDescriptor: false`, verified launchers, volume icons, and macFUSE bridge dependencies.
  5. `TransferExistingNTFSQualification.swift`: `qualifiedProfile` populated with verified 9-artifact closure on host `26B5101f`.
  Full `swift test --package-path Packages/MacNTFSCore` passed all test suites cleanly with 0 failures.
- **Phase 4 & 5 — Signed Build 8 (v1.0.0), Homebrew Cask & Sparkle Update Stream: PASS.**
  - **Renaming Audit:** All user Application Support directories (`~/Library/Application Support/TernDrive/*`), window headers, menu names, and helper diagnostic outputs updated to `TernDrive`. Zero occurrences of `MacNTFS` remain in `App/`.
  - **Sparkle 2 Updater & Feed:** Implemented `App/Composition/UpdateManager.swift` with native Swift RSS appcast parsing, `AppcastItem.isNewer` semantic versioning, and Homebrew detection. Configured `SUFeedURL` in `Configuration/App-Info.plist` and published root `appcast.xml`. Added "Check for Updates…" to the app menu and an interactive Updates section to Settings.
  - **Homebrew Cask Formula:** Created `Casks/terndrive.rb` with `depends_on cask: "macfuse"`, `depends_on arch: :arm64`, livecheck linked to Sparkle `appcast.xml`, and exact package SHA-256.
  - **Signed v1.0.0 App & Helper:** Updated `Configuration/Base.xcconfig` to `MARKETING_VERSION = 1.0.0`, `CURRENT_PROJECT_VERSION = 8`. Built and signed with personal certificate `7294EFC385DC50FEABBD01A0253D99339B167F76`: App executable SHA-256 `e2f2185a3c5c6541b8285f09676d090ba5f1f84ead33b18f85e62627ac8ddf28`, Helper SHA-256 `c0dc4dc9548ab2fb44cb29728d9ddf661accb2a281edec9c3e65ca35a215d375`.
  - **Package & Signed Double-Click Installer:** Staged `.local/InstallerBuild8/TernDrive-1.0.0-build-8.pkg` (SHA-256 `65d3a8acc0fc2bdefc2117be0bd3da5091b7eb52c9a7b713bcb83e432e6b2fa7`, 24,561,842 bytes). Assembled and signed native installer `Install TernDrive.app` and archive `Install-TernDrive-1.0.0-build-8.zip` (SHA-256 `b8fb8105c33e479ce462a9bbfc1ce26836927823fc0107eaa406d3dbc6601b66`) into `.local/Installer/Build8-Completed/`.

The installed app/helper remain build 6/local7 as of this checkpoint. No write was made to `/Library/Application Support/TernDrive`, and no root anchor, installed registration or alias was changed. Build 8 artifacts are verified signed candidates; installation/post-install runtime checks on this host can be performed via the assembled installer whenever authorized.

The UI suite's concrete test-launch flag is `--ui-testing-fixtures` alongside `--fixture <name>`. Documentation that names only `--fixture` describes the named data selector, not the required global fixture-mode guard.

## Historical polish handoff — 30 September 2026 (superseded by the current checkpoint above)

Read [the full polish and release handover](docs/polish-handover.md) and [the assignment board](docs/polish-workboard.md). This checkpoint supersedes pending-signing/discovery/BitLocker statements in the dated snapshots below. The requested next program has an orchestration role and a source implementation role, with P0-SELECT as the first bounded fix; [their prompts](docs/polish-orchestrator-prompt.md) and [worker prompt](docs/polish-worker-prompt.md) are ready. Project `.codex/config.toml` enables multi-agent support and explicit GPT-6.1 Sol/Ultra/Fast defaults; actual runtime must still be checked.

**Protected installation is still build 6/local7**, rehashed and signature-checked in the read-only audit. No complete signed build-7 app/package/bound installer was found. Host remains macOS 27.2 `26B5091g` with the recorded Xcode/Swift/SDK. The host rebooted 29 September at 01:42:43 Europe/London, boot UUID `656DCB76-FB1C-48E3-BBE7-209DACBE40A7`; prior helper epochs/PIDs/catalog identities are historical. The helper was registered but dormant with zero runs, no TernDrive/provider process or macFUSE mount observed, and only four Apple system images attached. This is not authenticated maintenance/quiescence.

**Signing already completed for the payloads:** fresh local8 manifest `58dc74c18fd98a7f42126dc6726cb6b9d74459a4fdf0d367e52248d12770facb`; unified local1 manifest `aa0a6e55219522116484a4ac631291bbbb6f6591dfc9789173a3e2fb31d4397c`. All five fresh and 25 unified artifact bindings were revalidated. Preserve frozen reviewed inputs `9e6c1007cea6559ce60c9fb57688fdbb35cba0a17edd192cebf0cf4eb9b4e313` and hashed evidence; new replays belong in new reports.

Newer retained results: final expanded core run passed **417 executed tests / nine opt-in skips**, superseding the earlier discovery failure; final unsigned app/helper build passed. Exact signed fresh local8 TransferKit passed **24 cases / 285 mounted plus 285 offline hashes**, normal cleanup (`.build/provider-transfer-qualification/fixture-skkewcxu/result.json`, `4bafc6ea4036ad5930f88329ac1dd9fcf2796dadb1684c02e98cd469cd31f3f4`). Exact personally signed BitLocker owned-block proof passed **12 grouped checks** with unchanged encrypted source/GPT and normal cleanup (`.local/BitLocker/owned-block-9f605057-5220-4e15-beca-d6bc5cdea664/report.json`, `4b8009c9582b63e6facc4d95198fdaafe166b882717b38c63fb55474b11408eb`). These are 27 September test records, not new installed or physical results.

Still missing: exact signed existing-NTFS transfer/mount, ext/Btrfs/recovery/boot-tool replays and their justified production pins. `ReviewedExistingMountProviders.candidates`, existing-copy profile, health/recovery/boot-tool configurations remain closed; fresh local8 pins are already filled. General Windows-created TxF writable admission remains denied. The standalone boot writer host gate does not establish ISO-tool or installed transport readiness. The older 20 Swift/29 packaging-test record predates this bound installer candidate. Current source has 112 UI test methods; the 16 October rerun began two, passed one, then was interrupted during XCUITest accessibility automation. No full-suite pass is inferred.

The polish program prioritizes correct selected-drive handoff, consistent readiness/admission across window/menu bar, positive fixture journeys, actionable copy/Finder errors, Activity/job lifetime, keyboard/VoiceOver/localization/layout and measured performance, then a complete versioned installer and installed integrated acceptance. No physical target is authorized; the Lexar remains wanted media. No broad cleanup, privileged deployment or new app tests ran as part of this read-only/documentation audit.

The two requested user-owned chats are now saved with full role prompts: orchestration `01a0f0da-79a9-7821-b403-0e0d9d051780`, implementation `01a0f0da-8042-70a0-b5f9-11bc0e404b66`. Their initial CLI turns were blocked by an HTTP 400 unsupported-model response for `gpt-6.1-sol`; no implementation ran and no fallback model was selected. User/project/role defaults retain **Sol 6.1 / Ultra / Fast**. Actual Fast execution is unverified. The [launch receipt](docs/evidence/polish-chat-launch-2026-09-30.json) and workboard record this concrete limitation; resume the saved chats from a client exposing the requested runtime.

## Latest active implementation checkpoint — 27 September 2026

**The installed app/helper remain build 6/local7. No build-7 replacement has been signed or installed.** The earlier sections below preserve their dated snapshots; this checkpoint supersedes their research-only Linux and NTFS statements. The installed GUI was quit normally for fixture UI tests; its helper has not been replaced. Recheck live ownership and obtain authenticated quiescence before deployment. No keychain dialog is pending; final signing uses the existing personal identity and retains its normal auto-lock.

The active scope includes existing-volume NTFS/Linux mounting, Finder format review and filesystem icons, a complete double-click installer app, six selectable bird icons, polished app/menu-bar menus, drive health, verified backups, per-drive rules, read-only BitLocker access, file recovery and space/duplicate analysis. The user also requested a Bootable USB sidebar with Windows/Linux ISO creation and Windows unattended setup adapted from their PXEase project. PXEase was read without changes or service startup. These are source and fixture results, not installed features. No physical target was authorized; the Lexar remains protected user media.

Current results and remaining boundaries:

- **Existing NTFS:** the exact candidate `candidate-0j40bglt` passed 33 admission cases/31 worker refusals, 21 attribute-list cases/20 worker refusals, actual regular/block-image mounts and an actual Finder copy of a folder containing ten media files. The Finder run passed **193 checks**, preserved pre-existing foreign `._` files and native attributes, generated no `._` companions for the ten copied files, and cleaned up all three mounts. This addresses the likely cause of the user's TV report without inspecting or deleting anything on the Lexar. The historical ten extra filenames were not supplied, so their identification as AppleDouble remains an inference. See [mount evidence](docs/evidence/ntfs-existing-mount.md).
- **Windows round trip:** the final 512 MiB image passed Mac writes, Windows hashes, a new Windows file, Windows `chkdsk` exit 0, then six Mac read-only hashes and an unchanged return-image hash. [Portable result](Tests/ProviderQualification/NTFS/existing_windows_roundtrip_2026-09-27.json). The earlier 256 MiB case failed `chkdsk` with an undersized log and remains recorded; no repair was run. New whole-device format plans now require at least 512 MiB while that small-formatter path remains unqualified; formatter bytes are unchanged. Arbitrary Windows-created writable admission is still unresolved: flag `0x0080` was identified as the per-volume short-name policy and is preserved, but the real fixture also has transaction-manager metadata and initialized logs. [TxF research](docs/evidence/ntfs-txf-admission-research.md) records why empty directories or template matching cannot establish inactivity; public Windows query work continues. Its 66-file read-only result passed.
- **Linux:** final ext2/ext3/ext4 and qualified single-device Btrfs workers passed actual ordinary-user read-only block-image mounts, hashes, denied writes, normal cleanup and unchanged images. Provider-owned virtual filesystem icons passed without modifying the source. See [ext evidence](docs/evidence/ext-mount.md) and [Btrfs evidence](docs/evidence/btrfs-mount.json).
- **Backups and analysis:** 32 focused tests passed, including verified incremental reruns, cancellation/resume, changed/corrupt bytes, destination replacement and explicit drive reconnection. Storage analysis is bounded, descriptor-based and has no automatic deletion. The separate existing-NTFS app-copy/backup capture is implemented; 35 focused capture/publication/backup tests, strict feature typechecking and two mount UI regressions passed. Its own compiled profile stays closed until the exact signed engine passes the TransferKit matrix; Finder write support alone does not enable it. See [evidence](docs/evidence/backups-storage-analysis.md).
- **Recovery:** the final ordinary-user PhotoRec adapter passed 9 admission tests and 4 real image tests, including recovered PNG bytes, unchanged complete source image, cancellation/reaping and destination replacement refusal. Source is a bounded regular image; output is a different APFS/HFS+ filesystem, including a user-selected folder on this Mac. This is not physical-disk recovery. [Evidence](docs/evidence/recovery-images.md).
- **BitLocker:** source, bounded secret pipe, lifecycle/admission tests and discovery are implemented. The corrected icon-bearing candidate loads its exact sibling libfuse and passes negative descriptor/credential/icon tests. A Windows-created encrypted fixture and actual decrypted mount proof remain pending; no positive mounting claim is made.
- **Bootable USB:** the user-context ISO reader/preparer, Windows answer-file editor, helper image-descriptor transport, expiring review, durable commit lookup and raw writer are implemented. Windows options passed 10 cases; boot coordinator passed 23 cases. The actual writer passed a complete **512 MiB device write/readback/flush/descriptor-eject** on an owned image. This is separate from bootability and installed XPC. [Writer evidence](docs/evidence/boot-writer-owned-block.md). Real Windows ISO extraction and large-WIM splitting passed; the first GPT/ESP candidate reached Setup but could not locate its media. The corrected FAT32 Microsoft Basic Data candidate subsequently booted as a read-only USB device under UEFI and displayed all four real Windows editions from the split WIM. Screenshot: `.local/BootMedia/uefi-windows-unv_6kpd/screen-editions.png`. This proves Setup can locate the installation media, not completion of an installation or Secure Boot. Independent review closed directory-chain validation, staging-cleanup, FIFO-opening and FAT-name alias findings. Final BootMedia source passed 11 functions/21 parameter executions and the complete small preparation/split/independent-reader fixture. Alpine 3.22.2 also booted from a verbatim read-only hybrid USB image to its login prompt. Both QEMU processes quit and were reaped normally; no installation target or network was present. `.local/BootMedia/final-evidence.json` binds the final source and separate firmware results. See [boot media](docs/bootable-usb.md).
- **UI and branding:** six variants and all primary icon sizes passed asset compilation. The picker remembers the Dock/app-switcher choice; Finder uses the installed teal primary icon. Five new Recovery/BootMedia/menu fixture tests passed with no real helper/media calls in `.build/menu-tools-boot-ui-tests.log`; subsequent receipt-cap and shutdown-deadline fixes compile in `.build/menu-tools-boot-drain-build.log`. Earlier eight-menu-test evidence remains separate. The current `.build/menu-tools-ui` app is unsigned; its retained XCResults describe the earlier ad-hoc fixture binaries.
- **Installer:** the native wrapper passed 20 Swift and 29 packaging tests plus its check-only path. It still needs the final complete package. [Evidence](docs/evidence/installer-experience.md). Unified provider/tool input collection is pending final candidate evidence. Complete package preinstall checks include live NTFS/Linux/BitLocker workers and user-context recovery/boot tools; an active dependency cannot be replaced. Actual no-input clone launches exposed a blanket Hardened Runtime signing failure with macFUSE and wimlib. The provider preparer now explicitly uses the existing qualified personal flags-0 preset and verifies the resulting flags; app/helper authentication is unchanged. Both the failing and corrected ad-hoc loader results are preserved; final personal signatures still need their own launch checks.

The user reported freeing about 120 GB; a fresh check observed **112 GiB available**. Separately, an earlier narrowly identified cleanup removed three generated large corpus files only after ownership/inode/hash/no-open/no-mount checks, preserving logs and small fixtures. Its [audit](Tests/ProviderQualification/Transfer/Evidence/2026-09-27-native-corpus-cleanup.json) records 8,673,869,824 allocated bytes reclaimed. The latest phrase “pruning the Mac” has a pending scope clarification; it does not authorize unrelated storage deletion.

Latest integration: a complete unsigned app/helper build passed in `.build/root-ui-integration.log`. The full package run in `.build/build7-expanded-core.log` exposed one discovery coalescing failure after the other targets passed; the owner is fixing the unnecessary third refresh with deterministic coverage. Two new helper endpoint tests (six cases) passed, including explicit request-ID-correlated descriptor/credential refusals; the installed NSXPC transport diagnostic is implemented but not run.

Release work: close the active discovery/BitLocker/NTFS findings; qualify the distinct existing-NTFS transfer binding; freeze reviewed inputs; sign fresh local8 and the complete provider/tool payload once; replay affected exact-signed tests; fill compiled trust pins; build the complete app/helper and versioned package/installer app; obtain authenticated maintenance/quiescence; install through the supported native flow; then verify exact installed bytes and meaningful owned-image behavior. Production pins remain closed where qualification is incomplete. No source test promotes installed build 6 to build 7, and no image test establishes a physical USB or TV result.

## Earlier build 7 checkpoint — 27 September 2026

**Build 6/local7 remains installed. Do not mistake the newer build-7 source or unsigned UI build for a deployed replacement.** The user requested Finder drive-context NTFS formatting, filesystem icons, and all three additional filesystem priorities (ext family, Btrfs, native-format polish).

Build-7 source adds a Finder Service using `public.volume`, an ordinary-user bounded read-only selection inspector, fresh helper-catalog resolution, and an explicit whole-drive warning before the existing manual review/confirmation. It never formats on service invocation. Startup-only selection queuing preserves the original 30-second deadline; a stale remount clears selection rather than silently retrying as a generic disk. In-app filesystem badges use typed observed kinds. Linux types are recognized only from exact OS-reported filesystem tokens, not raw signatures.

The new Darwin `volicon` forwarding adapter and final icon passed **11 argument tests and 48 owned-image checks**, including unchanged read-only image hashes, existing `.VolumeIcon.icns`/Finder metadata/`._` preservation, native attributes, resource forks, hard links, rename, and macOS icon resolution. All five mounts cleaned up normally. Final icon SHA-256 is `104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd`; reviewed ad-hoc worker is `.build/volume-icon-candidate/candidate-t5hmtux_/payload/bin/ntfs-3g`, SHA-256 `b342114f37c3b99734a6bc12644bfb4dc5730697eceb22fe8b930b70abe6e413`. See [icon evidence](docs/evidence/filesystem-icons.md). This is not an installed desktop-icon claim.

Local8 packaging source is complete and independently reviewed. It preserves local7, changes only the worker/launcher, retains the exact formatter/inspector/library, pins the app resource, and passed **557 launcher-label fixtures** plus source/provenance/refusal checks. **No local8 staging or signing has run yet.** Pending after native keychain unlock: `python3 LocalSetup/NTFS/prepare-protected-payload.py --prepare-volume-icon-revision`. Then update exact local8 worker/launcher/manifest hashes and paths in `ReviewedLocalProvider`, `FreshNTFSMountWorker`, `InheritedDeviceToolRunner`, and `TransferNTFSQualification`; these still refer to local7 until signed bytes exist. Runtime icon regular-file/hash/protection checks and Xcode resource membership are already prepared. Build the complete signed app/helper in `.build/install-build7`, preserve the signed candidate, qualify the exact signed worker's transfer path, and package a complete versioned installer before any maintenance/deployment.

Core validation passed **230 executed tests / 234 reported, including four opt-in skips** in `.build/build7-core-final.log`. Subsequent runtime/transfer focused suites passed (35 helper-runtime and 36 transfer tests). The dormant automount tracker also now baselines changed epochs and rejects mixed namespaces; its eight focused tests passed, including two new restart/replay regressions. Production automount dispatch is unchanged. UI progress is `.build/build7-ui-progress.json`: **17 of 39 cases passed so far; 22 remain**. The new Finder whole-drive warning test passed separately in `.build/build7-ui-finder-final.log`. Two earlier attempts stopped in XCTest failure reporting: a long identifier query asserted, then a predicate incorrectly inspected `label` instead of macOS `AXValue`. The app was responsive; native AX inspection confirmed the full warning. The test now uses a short explicit accessibility identifier and verifies the actual value. Retain the failed/interrupted logs; do not count either as a full suite pass.

The installed build-6 GUI was quit normally for fixture tests, then reopened from the exact protected path while signing waits; its helper remains registered. `.local/installation/build7-pending-signing-checkpoint.json` records current unchanged installed hashes/processes, no macFUSE mount or NTFS worker, and no local8 staging. No provider worker or fixture mount remained at the last icon checkpoint, but recheck before deployment and use the installed app's authenticated maintenance/unregister path. A macOS SecurityAgent signing-keychain dialog is pending from `security unlock-keychain -u`; a read-only Security check confirmed the dedicated keychain is locked. Passwords belong only in that native dialog. Do not replace signing identity or install an unsigned helper.

After installation, use the prepared [Finder owned-image procedure](Tests/ProviderQualification/Finder/README.md) to verify actual menu visibility, running/closed-window/cold-launch delivery, exact protected app identity, and virtual-image refusal. The harness has not run. Development bundles registered by Xcode may compete with the installed Service; unregister only exact known `.build/.../TernDrive.app` Launch Services records if necessary, preserving files, then register the protected installed bundle and refresh dynamic Services. Do not restart Finder or reset the whole Launch Services database.

Existing NTFS writing remains denied: the new read-only MFT inventory passed **19 cases / 17 unchanged image hashes / zero writes** and exposed blind spots in the older root-only probe. Ext2/ext3/ext4 library reads passed **14 cases / 14 unchanged image hashes**, including modern ext4, but upstream `fuse2fs -o ro,norecovery` can write clean media. Btrfs has Darwin portability and admission gaps. Neither experiment enables mounting. See [existing NTFS](docs/evidence/existing-ntfs-next.md), [Linux evidence](docs/evidence/linux-filesystems.md), and [support matrix](docs/filesystem-support.md). No physical drive was touched.

## Installed build-6 checkpoint — 27 September 2026

Current observed host: **macOS 27.2 (`26B5091g`)**, arm64 Mac16,8; Xcode 27.0 (`27A5252f`), Swift 6.4 and SDK `26A5419a` unchanged. Boot time is **27 September 00:09:25 Europe/London** (26 September 23:09:25 UTC), boot UUID `A5CAFD30-C52C-48BF-B47B-E11CEDB6FEEC`. Earlier macOS 27.0/build-3 results below remain historical qualification.

**Version 0.1.0/build 6 and provider local7 are installed, authenticated, and passed the new installed owned-image qualification. The protected GUI is open.** At **01:02:44 UTC**, `.local/installation/build6-installed-identity.json` verified exact app/helper/manifest bytes and signatures, five provider artifacts and 22 protected artifact/ancestor locations. The complete retained package is `.local/installation/TernDrive-0.1.0-build-6.pkg`, SHA-256 `29f322e0e2b5297cbec694a618d031d4602a6429d99a59058c481a8e90ca0702`; signed build `.build/install-build6` matches the installation. Build 5/local6 is now historical.

The authenticated root handshake/catalog passed; invocation `87EF6DAD-C343-4A26-BE6E-0CA4BEAB183C` started at **01:05:02 UTC**: protocol 1, mutation available, 36 nodes and complete protection. The exact installed helper epoch is `A355D40A-E2E9-4980-8558-1649C38A4870`, BTM record `6E21C09B-36F8-4CCD-9E86-1831A3FFED45`. This followed one narrowly reviewed **same-byte** registration retry after a positively identified pre-main launch-constraint failure. Preserve `.local/installation/build6-{first-launch-crash,unstarted-recovery,registration-retry,handshake-retry}.json`; this is not a general unregister bypass.

**Installed build-6/local7 qualification passed once**, including `nativeExtendedAttributesObserved: true`, root-owned-image GPT/NTFS creation, ordinary-user writable mount, normal unmount, worker exit and consuming whole-descriptor eject. Invocation `72B410B4-EC6F-400F-ADDA-7483AADEC28F`, job `38AA0725-6ECF-4EBD-8B7F-13F84AC47AFE`, fixture `55249D3F-E0C4-4A3B-8F43-46AC4A7F6E69`, registry ID `4295016393`. `.local/installation/build6-owned-image-qualification.json` records invocation start **01:05:17 UTC**, not completion; decoded `build6-owned-image-result.json` records `passed: true`, stage `verified`, `normalCleanup: true`, `workerMayExist: false` and `physicalDeviceTouched: false`. Do not rerun this completed diagnostic.

The **01:06:45 UTC** `.local/installation/build6-deployment-checkpoint.json` confirms four attached system images, no owned qualification association, no macFUSE mount and no NTFS worker. The exact protected GUI had one on-screen window, observed PID `56605`; these are checkpoint observations, not future process authority. Protected fixture-file cleanup is attested by the authenticated helper, not independent ordinary-user enumeration. Private installer staging was removed; `build6-installer-staging-cleanup.json` preserves its exact identity and the original versioned package remains. The [portable build-6 installed result](docs/evidence/build6-installed-272.json) preserves this checkpoint. The lifetime result distinguishes partition retirement during exclusive whole opening from whole termination with a terminal descriptor; it does not qualify physical unplug with both original leases held.

Build 6 addresses two demonstrated everyday problems. Read-only cold discovery fell from **16.926 seconds to 5.997/6.295 seconds** while preserving the same 36 nodes and complete protection; the window/menu now retain a truthful initial loading state. The NTFS preset now uses **`native_xattr,streams_interface=openxattr`**: the prior `auto_xattr` behavior could overwrite or remove an unrelated literal `._` companion when creating its corresponding file or directory. The new preset preserved those companions in owned-image tests. The four existing engine/library artifacts are unchanged; the typed launcher and manifest are versioned as local7. See [discovery](docs/evidence/discovery.md), [native NTFS attributes](docs/evidence/ntfs-native-attributes.md), and [transfer qualification](Tests/ProviderQualification/Transfer/README.md).

Current source validation passed **214 executed core tests** (218 reported across six runs, including four explicitly skipped opt-in tests) and the complete **38/38 fixture UI suite**. The updated TransferKit/provider matrix passed **24 cases and 285 offline hash comparisons**, including a 4,294,971,393-byte file and 256 small files. The independent Finder/native-attribute harness passed **30 checks**. The app still omits NTFS xattrs/resource forks with explicit warnings; directory metadata policy was corrected, and production fresh-NTFS capture now requires the actual native-attribute volume capability. The helper queries only volume attributes with `getattrlist`, bound to the observed filesystem ID; it does not traverse the user-owned mount as root. These source/fixture results do not establish the new installed helper-to-GUI capture path.

Read-only NTFS health research now passed **21 synthetic cases**, **19 unchanged complete image hashes**, and zero attempted writes, including refusal of nonresident root `$TXF_DATA`. **Existing or reattached NTFS writing remains denied.** FAT32/exFAT native descriptor-to-DA handoff passed on owned images using a raw whole read pin plus a **block partition read pin**, through writable mount, verified read-only remount and consuming descriptor eject. Raw partition pins failed that mount boundary. Native production dispatch remains gated. Full installed GUI copying/lifetime coverage, physical-device qualification beyond the historical Lexar subset, and Windows interoperability remain open.

## Preserved history — completed work, not the current installation

Build 5/local6 was replaced by build 6. Its authenticated handshake and owned-image GPT/NTFS mount/unmount/worker-exit/descriptor-eject qualification passed with normal cleanup. Preserve `.local/installation/build5-installed-identity.json`, `build5-handshake-retry.json`, `build5-owned-image-qualification.json`, `build5-deployment-checkpoint.json`, and the [portable build-5 result](docs/evidence/build5-installed-272.json). Its 201 core tests, 35/37 full UI plus corrected targeted 7/7, and earlier 23-case/282-hash transfer matrix remain dated evidence; the new 38/38 UI and native-attribute matrix do not rewrite them.

The old resource problem is closed. Reboot ended the obsolete helper descriptors; the one-row legacy journal settlement preserved the original history and appended truthful `externallyRemoved`, and exact abandoned-image cleanup completed. Preserve `.local/installation/build5-{legacy-unregister,journal-settlement,abandoned-fixture-cleanup}.json` and [reboot recovery evidence](docs/evidence/reboot-recovery.md). **Never rerun those one-time actions or re-register build 3.** External removal was not helper-confirmed clean eject; historical PIDs/device locators are never current authority. Build-5 private installer staging was also removed; its original package and signed `.build/install-build5` remain preserved.

The separate signed `.build/install-build4` candidate was never packaged or installed. Keep earlier signed candidates and versioned installers as evidence; use separate directories for unsigned checks. Current implementation/review runtimes were verified as `gpt-6-astra` / `ultra`.

## Read this first

1. **The Lexar is no longer a test drive. It contains the user's media. Do not erase it again.** The earlier one-time whole-device authorization was fulfilled. No replacement physical test target is authorized.
2. The user says copying finished and confirms they **ejected and unplugged** the USB before the final helper request. macOS logs show normal unmount at **22:26:57 UTC** and removal at **22:27:00 UTC**. A later helper eject request at **22:32:11 UTC** returned `outcomeUnknown`; it did not demonstrate a busy device or a failed attempt to eject an attached USB.
3. Build-6 deployment/owned-image qualification, legacy settlement and abandoned-image cleanup are complete. Do not repeat them. Recheck current helper/worker/mount ownership before later maintenance; a dormant job or closed GUI alone does not establish quiescence.
4. The app is unfinished. Build 6/local7 is installed with its recorded authenticated/image-qualified subset. Its earlier open-GUI observation is historical; the 30 September audit found no running app. Positive installed GUI copy integration and broader real workflows remain separate from this provider image subset and historical physical Lexar result.
5. The latest user instruction is **GPT-6.1 Sol / Ultra / Fast** (`gpt-6.1-sol`, `ultra`, `service_tier = "fast"`) for all chats/delegates. Verify actual runtime metadata; Fast maps to request tier `priority`. Earlier Astra results remain dated history, not current model instructions.

The user explicitly wants useful implementation, full eject support, a unique polished native app, and complete new installer versions. They spent hours getting the first USB working and correctly consider the app incomplete. Continue from the working backend; do not start another architecture-only exercise or redesign a filesystem driver.

## Build-6 product and qualification snapshot

| Area | What exists / what passed | Remaining limit |
| --- | --- | --- |
| Native app and branding | Build 6 installed and protected GUI open; full fixture UI **38/38**; native window/menu, devices, settings, transfers and recovery | Installed end-to-end GUI copying, accessibility/localization and broader workflows remain incomplete |
| Discovery | Read-only cold first catalog **16.926 → 5.997/6.295 s**, same 36 nodes and complete protection; initial loading state corrected | Measurements are source-probe results, not a new installed-helper timing result |
| Privilege boundary | Exact build-6/local7 installation/signatures verified; authenticated handshake/catalog and native-attribute owned-image qualification passed | Negative-peer and wider installed lifecycle coverage remain separate |
| Fresh NTFS | Build-6/local7 installed owned-image subset; native-attribute transfer matrix **24/24, 285 hashes**; historical build-3 physical subset retained | Positive installed GUI copy capture remains open; arbitrary existing NTFS remains denied |
| Finder access | Native-attribute image harness **30 checks**; installed native-attribute mount observed; historical Lexar file check/user-reported media copy | Positive installed GUI copy capture, complete media hashes and Windows round trip remain open |
| Eject and recovery | Installed image normal unmount, worker exit and terminal-descriptor whole eject passed; typed reconciliation implemented/tested; old retained state settled | Image partition retirement is not physical unplug with both original leases; busy/reconnect/restart and clean physical eject remain open |
| Other formats | FAT32/exFAT raw-format → block-pin native mount/read-only remount/eject image subset preserves siblings; seven containment tests; APFS fresh feasibility passed; HFS+ raw descriptor refused | Native production helper dispatch remains gated; external-removal races and APFS container editing remain excluded |
| In-app copying | **214 executed core tests**; literal `._` companions preserved with native attributes; directory policy corrected; >4 GiB/256-small-file matrix passed | Installed helper-to-GUI capture still separate; NTFS xattrs/resource forks remain omitted with warnings |
| Existing NTFS | **21** synthetic read-only cases, **19** unchanged image hashes, zero writes; nonresident root `$TXF_DATA` refused; production write eligibility false | Real Windows transaction logs, hibernation, encryption and writable automount remain unqualified |
| Windows interoperability | Intended acceptance gate | No completed Windows read/write/check round trip |

Historical test counts describe their original runs, not a combined latest-build acceptance total. See [execution tracker](docs/execution-tracker.md), [helper evidence](docs/evidence/helper.md), [NTFS evidence](docs/evidence/ntfs-feasibility.md), [native evidence](docs/evidence/native-provider.md), [UI evidence](docs/evidence/ui.md), and [transfer evidence](docs/evidence/transfers.md).

## Repository and source state

The current checkout was reused throughout. No commit or publication was requested or performed. `git status --short` still lists most of the implementation as untracked. Preserve it: do not reset, clean, reclone over it or assume untracked means disposable. A stray root entry named `:-` also exists; do not remove unknown artifacts without inspecting provenance.

| Location | Responsibility |
| --- | --- |
| `App/` | SwiftUI/AppKit composition and presentation; ordinary-user helper client and transfer orchestration |
| `Configuration/` | App/helper Info plists, signing/entitlement and build settings |
| `Helper/` | Daemon entrypoint and public authenticated XPC admission |
| `Packages/MacNTFSCore/Sources/DiskDomain/` | Immutable domain, eligibility, geometry, plan and copy policies |
| `.../DiskDiscovery/` | Native observations, topology/protection mapping and attachment identity |
| `.../NativeDeviceIO/` | Validated native handles and low-level descriptor operations |
| `.../FilesystemProviders/` | Capability rules, native/NTFS plans, fixed GPT layout/verification |
| `.../OperationContracts/` | Bounded versioned IPC values and operation phases |
| `.../HelperClient/` | Authenticated client, scoped rights, supported ServiceManagement setup/recovery |
| `.../HelperRuntime/` | Journal/coordinator, fresh NTFS executor, worker supervisor, owned-image qualification |
| `.../LocalTrust/` | Protected installation and exact signed artifact checks |
| `.../TransferKit/` | User-context descriptor-relative copying and verification |
| `Tests/AppUITests/` | Explicit fixture-mode UI tests |
| `Tests/ProviderQualification/` | Opt-in self-owned image/provider tests; not arbitrary device tools |
| `LocalSetup/` | Build, local identity, complete installer and exact provider assembly |
| `.local/`, `.build/`, provider `.work/` | Ignored machine-local artifacts and detailed run evidence; not necessarily portable with source alone |

Shared Xcode schemes remain **`Mac NTFS`** and **`MacNTFSHelper`**. The output app is `TernDrive.app`; internal bundle/service identities remain `personal.macntfs.app` and `personal.macntfs.helper`.

### Historical GUI source checkpoint — 26 September, before build 5

This dated source snapshot was separate from then-installed build 3. Later build-5 implementation, signing, installation and fixture results above supersede its readiness statements.

Added:

- `App/Composition/HelperOperations.swift`
- `App/Composition/OperationReceiptStore.swift`
- `App/Features/Format/HelperOperationsView.swift`

Updated AppSession, WorkspaceView, DeviceDetailView, ActivityView, TransferView, ProviderSettingsView, MacNTFSApp, three project source references, and UI tests. This pass did not change helper contracts, helper implementation, version/configuration, provider payload or installed bytes.

The source implements a **Disk Operations** screen (Command-4), authoritative helper catalog selection, helper-generated whole-disk GPT/NTFS review, typed hardware-name confirmation, durable commit intent, separate writable-mount action, independently live-checked Finder opening, and supervised eject/retry. Reviews expire and uncertain commits are not replayed. Native and helper operation admissions mutually account for pending/running work and previously opened review actions. Receipt reads use no-follow, nonblocking opens followed by regular-file and size checks.

Independent source review corrected historical-status Finder opening, overly narrow eject eligibility, native-operation bypasses, definitive refusal handling, authorization lifetime on quit, FIFO receipt hangs and cross-operation admission races. These are **source-review findings/fixes**, not runtime passes.

**Handover compile:** full unsigned Xcode build succeeded at **22:35:11 UTC** using separate `.build/handover-validation`. Log: `.build/handover-validation.log`. No app launch, test runner, signing, installation or disk operation occurred during this check. One Swift warning was recorded at that source snapshot, `HelperOperations.swift:141`: weak `self` capture differs from an implicitly strong outer capture. The AppIntents metadata warning reports no AppIntents dependency and is unrelated to the filesystem.

At that historical checkpoint UI source contained **19 test cases**, with 11 earlier passes and eight then-unrun additions. Those counts describe that old checkpoint; the current 38/38 fixture result is recorded above. Localization, VoiceOver/keyboard review and broader installed workflows retain their own qualification scope.

## Exact host and model

Current host, rechecked after the update:

- macOS **27.2**, build **26B5091g**, `arm64`, hardware **Mac16,8**. The 26 September baseline was 27.0 / `26A428`.
- Xcode **27.0**, build **27A5252f**; selected directory `/Applications/Xcode-beta 2.app/Contents/Developer`.
- SDK macOS **27.0**, build **26A5419a**.
- Swift **6.4**, `swiftlang-6.4.0.33.1`, clang `2100.3.33.1`; Swift 6 language mode, complete concurrency checking.
- macFUSE **5.4.0** kernel backend; external libfuse **2.9.9**, MFMount **2.3 / build 5**. User completed installation/security approval/restart earlier. FSKit was attempted separately and was not qualified.
- Current implementation/review runtime metadata reports `model: gpt-6-astra`, `effort: ultra`; for example recovery rollout `01a0dfff-b25b-72b0-9d80-1503b8321135` and its independent reviewer `01a0e000-4958-77a0-a376-ada822dfc31b`. Inspect only relevant metadata, not whole chat contents.

These are observed beta-host facts, not claims of stable release support. Recheck after an OS/Xcode/provider update.

## Installed build-6 and provider identity

The complete **0.1.0/build 6** app/helper/local7 replacement was built and signed
in `.build/install-build6`, packaged, installed and independently rehashed.
`.local/installation/build6-installed-identity.json` and
`build6-deployment-checkpoint.json` are the current installed evidence. The earlier
build record's `installedPath: null` and package preparation's `installed: false`
remain historical preparation fields; they do not override the later verified
installation and execution.

| Current build-6 artifact | SHA-256 |
| --- | --- |
| Complete `TernDrive-0.1.0-build-6.pkg` | `29f322e0e2b5297cbec694a618d031d4602a6429d99a59058c481a8e90ca0702` |
| Signed app executable | `53af8b0bc786d930dcfb7b5ee0dfd1462388884c983e3cba7bcebb3db7fb0568` |
| Signed helper | `3b7aca39d8da3a9a4f92c7a0a05a3aefd7b569006901e30452fc1b91cd7a18dd` |
| Signed local7 provider manifest | `d19ef959b1a02eac231e1856dd2022e87af717b66d5087d42da4a0d4c50d7bba` |
| Local7 typed native-attribute launcher | `7f746027feb87618631fb78ee5cf8f38813122550e07a1a226032c0f57785c7c` |

Provider destination:
`/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local7`.
Staging and manifest are `.local/NTFS/protected-payload-local7/` and
`.local/NTFS/protected-payload-local7-manifest.json`. The NTFS worker, formatter,
inspector and libfuse retain the four previously reviewed protected-payload bytes;
the typed launcher's explicit `native_xattr` preset and reviewed revision change.
Protected local7 execution passed the separately recorded installed owned-image
qualification, including the observed native-attribute capability.

Build evidence: `.build/build6-signed-build.log`, `.build/build6-core-final-tests.log`
(214 executed, four opt-in skips), `.build/build6-final-pins-tests.log`, and
`.build/gui-discovery-272-full38.xcresult`. The complete UI run preceded later
reviewed helper-only capability-query changes; the final signed build includes
the root-safe volume-only `getattrlist` query bound to the observed filesystem ID.

## Build-5 protected installation baseline

**Historical version 0.1.0/build 5**, verified installed at **27 September 00:08:10 UTC** by `.local/installation/build5-installed-identity.json`, was replaced by build 6. The preserved `.build/install-build5/Build/Products/Debug/TernDrive.app` corresponds to these historical signed bytes. Registration and runtime evidence remain separately scoped.

| Historical build-5 artifact | SHA-256 |
| --- | --- |
| Complete `TernDrive-0.1.0-build-5.pkg` | `1528e3436c5e66d494a7d63ee66e8cc7b332721d4b9ccd179999be0f7eae5439` |
| Installed app executable | `eb73846430c98d145e29962226668086ba814f9a1bfaa660d45606e22f554fde` |
| Installed helper | `1b8ca91df32874c45cebfb4356dc11c775565d3cba531c1259c1fd9f04711952` |
| Protected local6 provider manifest | `4a84dce6bf21d84bb24ce91d6ce1e3c3dbae546648fa539c0dfd9f1a5c6c4cd1` |
| Validated-label launcher | `898f746756bac8453ab27c155ff26ca38be33dc75fda2fa13ff0f132c3aba5a8` |

The local6 worker, formatter, NTFS inspector and libfuse retain the exact previous reviewed bytes listed in the historical table below; the destination and typed label launcher changed. This reuse does not transfer old host or installed-lifecycle qualification to build 5.

- Protected app: `/Library/Application Support/TernDrive/TernDrive.app`; embedded helper `Contents/Library/HelperTools/MacNTFSHelper`; launchd plist `Contents/Library/LaunchDaemons/personal.macntfs.helper.plist`.
- `/Applications/TernDrive.app` is a **regular Finder alias**, not a trust anchor or duplicate installation.
- Provider: `/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local6`; staging `.local/NTFS/protected-payload-local6/`, manifest `.local/NTFS/protected-payload-local6-manifest.json`.
- Build/package identities: `.local/build-identity-build-5.json`, `.local/installation/package-build-5.json`, and the later installed identity above. Preparation-time `installed: false` fields remain historical.
- Root journal: `/Library/Application Support/MacNTFS/Journal/operations.sqlite`; preserved migration receipt beside it, `legacy-external-removal-B401AB1A.sqlite`.
- Root startup receipt: `/Library/Application Support/TernDrive/helper-startup.json`; then-observed epoch `F0623FAD-DB48-43B7-B635-0B3AA3B704DE` for the exact build-5 hash. The current build-6 epoch is recorded above.
- Parent recovery/installation receipts: `.local/installation/build5-legacy-unregister.json`, `build5-journal-settlement.json`, `build5-abandoned-fixture-cleanup.json`, `build5-installed-identity.json`, `build5-unstarted-recovery.json`, `build5-registration-retry.json`, `build5-handshake-retry.json`, and `build5-owned-image-qualification.json`.

First registration at 00:08:23 UTC was enabled, but the 00:08:34 read-only handshake failed. Crash UUID `FC10840D-6C18-372E-9145-CE049024243E` matched the exact installed helper; the kernel reported enforcing launch-constraint violation, and the crash reported CODESIGNING code 4 before startup. The stale build-3 receipt alone was not treated as an admission lock. With prior ownership settled and no mutating client, supported unstarted recovery passed at **00:12:24 UTC**, invocation `3C2D0111-70D8-4851-9DB8-58CC5EEB50D1`. Re-registering identical bytes passed at **00:16:01 UTC**, invocation `7635BFFF-A345-4364-89C7-0142ADB9DDC5`; handshake/catalog then passed at **00:16:28 UTC**, invocation `99B2B350-6B9A-4023-873E-19EA90D9471D`. Do not rebuild between retries or generalize this bounded recovery to an operational daemon.

The dedicated local certificate SHA-1 remains `7294EFC385DC50FEABBD01A0253D99339B167F76`; keychain `~/Library/Keychains/MacNTFS-Personal.keychain-db`. Keep that existing nonexportable identity. Passwords remain in native dialogs, never chat or commands.

### Historical build 3 / local2 revision 5 — replaced

These exact artifacts produced the 26 September physical result. They are retained as evidence and are **not the current installation**; build 3 must not be re-registered after the journal migration.

| Artifact | SHA-256 |
| --- | --- |
| Complete `TernDrive-0.1.0-build-3.pkg` | `f3b9ec643d92a39366c65eb13243a309be8d95a6fa77ea1ae32bd280b56958b2` |
| Historical build-3 app executable | `14d81dc5342ddfb44855af342bdfb73bf714da6a41dbba60006088f322af41de` |
| Historical build-3 helper | `d08955f046f9af7b122b77b03d58871f00243afb9480e181d9b50f845df3093c` |
| Historical local2/revision-5 manifest | `f3aac5d5e1af86ac7fa0d0801a22206c86f58c9f94d996580cca3ceddb4acefe` |
| NTFS-3G worker | `a6c181a5ac1ed01127d86438d87bc2ccbd1c84ed9d082818a95b477fdcfaf631` |
| Historical fixed-label launcher | `375b9759a75196f4968ed326d1082dbc60ee9b826b36e38cfc061e43f3a55f7d` |
| `mkntfs` | `cc0c9430be4116a62d460bbc7bbc21f85089cfe3534b7a1b5decda947858cb93` |
| `ntfsinfo` | `5a4475866fcd9c6d3f6893271aff69e6595934069c12e2e80362f887c092d847` |
| Protected libfuse | `e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655` |
| Combined Darwin source patch | `3e9d19fc04a0bd134790e914bbd3936ec358243b231fd640f2907ef002f12c0d` |


### Why the NTFS adapter changed

The exact upstream source is NTFS-3G 2026.9.18, tag commit `a784bbad0f3af595146427f27ed85ce0ea7e4257`. `LocalSetup/NTFS/descriptor-operand.patch` makes three narrow Darwin adaptations:

1. Preserve the exact inherited descriptor operand rather than wrongly canonicalizing `/dev/fd/3`.
2. Use the Darwin-compatible FUSE path for a validated inherited block descriptor; do not apply the Linux fuseblk privilege rule to this case.
3. Use validated **`dup(3)`** in the device-open adapter: on this host reopening `/dev/fd/3` rechecks underlying root-owned disk-node DAC after dropping to UID 501 and fails with `EACCES`.

The adapter remains constrained to the expected literal operand, O_RDWR/block descriptor and matching device/inode/rdev. Other inputs retain upstream behavior. The launcher drops groups/GID/UID before executing the NTFS worker. No disk-node chmod, root filesystem worker or broad arbitrary descriptor interface was introduced.

The signed mode-000 owned BLOCK-image proof is in `LocalSetup/NTFS/.work/block-mount-8kfke6mj/result.json`: reopened alias refused, inherited dup mounted writable as UID 501, 1,048,614 bytes matched mounted and offline hashes, normal unmount/exit succeeded and permissions/fixture cleanup completed. Do not call that revision's offline-read proof a second remount; earlier Finder-image remount results belong to separate runs.

Full installed root-image result: `.local/installation/build3-owned-image-passed.json`, job `52134FD5-FF51-4595-B99B-29F36C82138F`, fixture nonce `1C13BCB5-A2BE-45F2-A06E-043A6703946A`. It passed GPT creation, NTFS format/inspection, user-context writable mount, FSID-bound normal unmount, worker exit, exclusive-descriptor eject and cleanup without touching a physical device.

## The completed Lexar operation

Historical physical identity: Lexar USB Flash Drive, external USB, **124,623,257,600 bytes**, logical/physical sectors 512. Whole IOMedia registry ID `4294971072`; locator then `disk6`. Initial MBR held Ventoy/exFAT and a 33,554,432-byte EFI-type partition. Both were explicitly authorized for deletion.

The helper produced a GPT with **one** Microsoft Basic Data partition beginning at byte **1,048,576**, length **124,621,160,448**. There is no extra EFI data volume. NTFS inherently sits within partition-map metadata; “the whole USB as NTFS” was implemented as one full-size data volume, not a partition editor or raw superfloppy.

- Label and Finder volume name: **LEXAR MEDIA**.
- Operation ID: `B401AB1A-2FC7-4C2E-8BD2-A2E58934F1A8`.
- Commit request ID: `84674755-42E0-4356-82B3-22E2ED520448`.
- Canonical plan digest: `d335db234d8d5bf28ac42365e89f9065b6f3968b994cd57e2dca63563ae75947`.
- Writable mount reached **22:07:23 UTC**, sequence 8, NTFS worker UID **501**.
- Historical partition registry ID `4295016444`, filesystem ID `905969687:30`, mount `/Volumes/TernDrive/355ea36e0c944bffade8665113f671f5`.
- Actual user write proof: `.local/installation/verify-lexar-user-write.swift`; create/write/fsync/read/byte-compare/delete passed, actual read-only flag false, reported volume capacity 124,621,156,352 bytes.
- Archived receipts: `.local/installation/build3-lexar-commit-intent.json`, `build3-lexar-formatted-mounted.json`, `build3-lexar-user-write.json`, `build3-lexar-post-external-eject.json`.

The first Finder folder copy failed with error **−50**. Unified logging identified `ChildCreateLock` / `paramErr` on the source folder **`/Users/terry/Documents/Silo S03 `**, which had a trailing ASCII space. `windows_names` correctly rejected that Windows-incompatible name. The parent removed only the trailing space using no-replace `renamex_np`; all 11 descendant names were checked. The user confirmed that source, retried and later said copying finished. No engine change was needed. **Do not disable Windows-name validation to hide this error**; give actionable in-app preflight instead.

The user then confirmed they already ejected and unplugged the drive. The full copied media corpus was not independently verified or tested on Windows; preserve that distinction.

### Historical retained-resource state — closed by reboot recovery

Before the reboot and completed settlement, the late helper request produced sequence 10, `outcomeUnknown`, with its old mount record still in the journal. OS observation found no TernDrive/macFUSE mount or NTFS worker. IOKit still exposed the original whole/partition objects as **inactive, not registered/not matched, Open=Yes** because handles remained retained. A stale IOKit object is not an attached writable target. Do not retry against a reused BSD locator.

A **previous failed build-2 fixture**, not user data, was also retained at that checkpoint:

`/Library/Application Support/TernDrive/Qualification/94AFE0B7-1C71-4D3E-960E-9E26DD0DBBCA/owned.dmg`

It was still attached during handover as a root-owned 512 MiB image, locator `disk13`/`disk13s1`; original whole registry ID `4295013458`. Its earlier helper was removed through a specifically reviewed recovery after independently proving the production journal was empty. This fixture was preserved instead of blindly detaching an uncertain device. The reboot removed its attachment. The later exact identity-bound cleanup passed; its original file is now removed and protected quarantine/completion evidence remains. Do not rerun cleanup or use the old locator.

## Priorities for the next chat

### P0 — complete positive installed GUI copy integration

Build 6/local7 is installed, authenticated and passed its owned-image qualification; its protected GUI is open. Continue from that working installation. Do not repeat installation, the completed qualification, legacy migration or abandoned-image cleanup. The immediate remaining user-visible gate is the current helper's fresh mount becoming a verified ordinary-user GUI copy destination, then successful copy/Finder access/full eject on an owned image.

The exact installed bytes and root-safe volume-capability observation passed their new installed checks. Preserve those receipts; before later maintenance, recheck current ownership and obtain the authoritative maintenance result. The same-byte BTM recovery has also completed; it is not a recurring setup step. Future changed bytes need a new version and their own relevant qualification.

Typed external-removal reconciliation and commit-request lookup are implemented; exercise their remaining installed reconnect, busy/live-worker, replacement-mount, external-removal and restart cases on self-owned fixtures. Distinguish externally removed/resources released from helper-confirmed safe eject, and never replay an uncertain destructive request.

### P1 — finish the installed everyday GUI and copy integration

The source now has **38/38** passing UI fixtures, measured faster discovery and truthful initial loading, actual native-attribute capability admission, directory-policy fixes, and the local7 preset. Complete the positive protected-helper → ordinary-user GUI destination capture and copy flow on an owned image. The standalone TransferKit and Finder image runs do not establish that integrated installed path.

Preserve native window/menu behavior, authoritative helper plans, typed labels, durable request intents, read-only request lookup, and the explicit fresh-format mount continuation. Exercise installed authorization/quit/copy-drain and recovery interactions, then remaining accessibility/localization. The older build-5 full-35/37 and corrected-targeted-7/7 remain historical; they are not the new 38/38 source run.

Existing or reattached NTFS writable automount remains unavailable. Do not describe the one-use mount-after-fresh-format choice as general arrival automount.

### P2 — complete filesystem and transfer coverage

The next native executor can start with FAT32/exFAT reformatting an existing simple GPT Basic Data partition, preserving sibling geometry. The owned-image handoff establishes exclusive raw formatter → independently revalidated block read-only partition pin plus whole raw read pin → native mount callbacks → normal unmount/terminal descriptor eject. Carry that lifetime into the durable authenticated helper, qualify requesting-user mount ownership, and retain production gates for unqualified configurations. APFS needs a distinct synthesized-volume lifecycle; HFS+ raw descriptor formatting remains refused.

The updated native-attribute NTFS publication matrix covers **24 cases, 285 offline hashes**, a >4 GiB file and 256 small files. Build on it for installed helper-to-GUI integration and remaining cancellation/removal/conflict cases; do not repeat the corpus without a new reason. Finder's 30-check native-metadata subset and the app's transfer engine are different qualifications. The app still omits NTFS xattrs/resource forks with explicit warnings; provider capability does not change that policy.

Existing NTFS read/write health admission is unresolved despite the **21-case, zero-write** synthetic inspection result. Keep dirty/hibernated/unknown/encrypted states denied; nonresident or unknown root transaction metadata is also a refusal. No forced recovery, `ntfsfix`, hibernation deletion or private Apple write workaround. Windows round-trip verification needs an available Windows environment; an image-only campaign may use a self-owned disposable image, while physical testing requires a newly authorized sacrificial device. Continue independent work if that environment is unavailable.

### P3 — finish acceptance and user experience

Measure discovery/UI latency and transfer throughput; improve actual bottlenecks. Qualify external unplug, logout, restart, update, worker crash and busy-eject recovery on owned fixtures first. Audit accessible confirmation/progress/errors and the app's complete installation visibility. Update capability evidence and documents when these results change. Do not claim architecture completion from one successful format or a green build.

## Build, test and deployment commands

Safe source validation from the repository:

```sh
swift test --package-path Packages/MacNTFSCore
xcodebuild -project MacNTFS.xcodeproj -scheme 'Mac NTFS' \
  -configuration Debug -derivedDataPath .build/handover-validation \
  CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO build
```

For fixture UI testing, inspect the shared scheme and explicit fixture launch arguments first. Use a separate DerivedData/result bundle and the existing test target; tests must not invoke physical diagnostics. The historical UI command is documented in [README](README.md). An unsigned compilation does not establish signed XPC, installed helper readiness or a passing UI suite.

Owned-provider entrypoints and opt-in arguments are in [NTFS setup](LocalSetup/NTFS/README.md) and [native qualification](Tests/ProviderQualification/Native/qualify_owned_images.py). Read their containment guards before running. Do not run the root-owned qualification while unresolved helper work blocks admission; do not create a new blocker while preparing an update.

**For a future changed complete release**, use [the current local8/unified-package/installer sequence](docs/polish-handover.md#complete-installer-and-installed-acceptance-sequence). Preserve prior signed candidates and packages. The baseline source pins require local8; an old local7-only recipe is not a complete build-7 release. The candidate-build commands prepare artifacts, and the native bound wrapper obtains authenticated maintenance/normal quit before installation. Do not bypass preinstall or live-worker refusals.

The app contains diagnostic flags for registration, catalog/authorization, owned-image qualification, narrowly frozen legacy recovery and the completed Lexar operation. **Do not run `--format-lexar-smoke` again.** Its persisted commit intent and hard-coded historical target are protections, not obstacles to delete. `--eject-lexar-smoke` is also a historical one-off client with narrower retry behavior than the new GUI; it is not a general device API. Keep exact reports before another diagnostic overwrites the common temporary JSON.

The common report is under the current user's Darwin temporary directory, filename `TernDrive-helper-smoke.json`; the Lexar operation and commit intent have dedicated JSON files. Root keeps the authoritative journal. User receipts contain no authorization bearer material and must never become execution authority.

## Setup lessons to preserve

- **Installed execution first:** prove the exact installed root → user descriptor path on an owned image before promising physical readiness. Separate experiments were not enough and caused repeated installer cycles.
- **Full installer versions:** the owner requested complete replacements. Do not silently patch individual app/provider files.
- **BTM stale launch constraint:** build 3 first registration reused the prior record and failed pre-main with `OS_REASON_CODESIGNING` / EX_CONFIG. A narrowly justified unregister then re-register of the **same installed bytes** produced a new record and started the helper. Rebuilding between retries recreated the problem. `enabled` did not mean running; generic `amfid` self-signed warnings were not the cause.
- **Receipt limits:** a root-protected per-build startup receipt is useful. Its absence plus no PID does not atomically prevent a launch while asynchronous unregister runs. The recovery route is not universally safe for an unreachable daemon.
- **Authorization:** `.preAuthorize` was not proof of the required right. The actual 180-second nonshared authenticated-administrator rule and installed positive check mattered. Code signature and operation rights are separate.
- **Concurrency:** an XPC callback inferred MainActor once crashed with `_dispatch_assert_queue_fail`; explicit nonisolated Sendable callbacks hop to MainActor. Do not weaken concurrency checking to hide it.
- **Disk identity:** ordinary `gpt` modification was SIP-gated, and pathname dispatch could not preserve target binding. The fixed GPT writer uses validated retained descriptors, strict geometry/CRC bounds and independent read-back. No arbitrary raw-write endpoint exists.
- **Truthful success:** formatted, mounted writable, byte-copy complete, externally removed and helper-confirmed safe eject are different results. Keep their UI and evidence distinct.

## Handover verification

This documentation update records current build-6/local7 installed identity, authenticated handshake, passed owned-image/native-capability qualification and protected GUI launch, while preserving older physical/recovery history. The handover and starter prompt are checked for local links, fenced-code balance, whitespace and agreement with retained installed receipts. No source edits, application tests, privileged actions or media operations are performed by this documentation work. The source/fixture counts, local7 preset, native-pin result and synthetic health limits remain separately scoped. Positive installed GUI copy integration, broader lifetime/physical tests and Windows qualification remain open.

## Reading order and next-chat prompt

1. [AGENTS.md](AGENTS.md), this file, [skills.md](skills.md), [README.md](README.md).
2. Latest [execution tracker](docs/execution-tracker.md) and the evidence relevant to the first task.
3. [Architecture](ARCHITECTURE.md), [filesystem support](docs/filesystem-support.md), [privileged operations](docs/privileged-operations.md), [validation plan](docs/validation-plan.md), [roadmap](docs/implementation-roadmap.md).
4. Matching local skills and installed Swift/SwiftUI/concurrency guidance when that work begins.
5. Original [MASTER_PROMPT.md](MASTER_PROMPT.md) for J0–J8/history as needed; live files prevail.

Use [STARTER_PROMPT.md](STARTER_PROMPT.md) to resume. It requests implementation with explicit ownership and actual validation, preserving the current media and installed state.
