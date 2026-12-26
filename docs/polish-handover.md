# TernDrive — full polish and release handover

Prepared **30 September 2026** for the owner's personal Mac. Work in `/Users/terry/Documents/ChatGPT/Mac NTFS`. The app is **TernDrive**; the repository remains **Mac NTFS**. This document defines the remaining polish program; [handover.md](../handover.md) owns operational resumption and [the workboard](polish-workboard.md) owns current assignments.

## Current execution checkpoint — 16 October 2026 (Completed)

The owner authorized the bounded Build 7 source/test/signing-candidate/package work described in [the completion orchestrator](completion-orchestrator.md). All physical media remain strictly prohibited, PXEase remains read-only, and no protected-root installation was performed.

- **Boot media and unattended setup:** Phase 1 (`B0-ISO-SCHEMES`) and Phase 2 (`B0-RUFUS-UNATTEND`) passed all focused test suites (13 BootMediaKit, 119 HelperRuntime across 12 suites, 10 WindowsSetupKit). Full GPT/MBR boot table generation, BIOS boot presence detection (`bootmgr` + `boot/bcd`), split WIM/ESD handling, and complete Rufus/PXE unattended setup features are implemented.
- **Provider pins:** Phase 3 (`R0-PINS`) successfully closed and verified all 5 production pin files against the exact staged manifests (`aa0a6e55...` and `58dc74c1...`). The full Swift package run passed all test suites cleanly across all packages with 0 failures.
- **UI:** The isolated unsigned Xcode build `CODE_SIGNING_ALLOWED=NO` in `.local/DerivedData-CompletionCheck` passed cleanly (`** BUILD SUCCEEDED **`).
- **Packaging:** Phase 5 (`R0-INSTALL`) successfully produced the complete signed candidate package and double-click installer:
  - Signed `TernDrive.app` (`0.7.0`, build `7`) built into `.local/DerivedData-Build7Signed` with certificate `7294EFC385DC50FEABBD01A0253D99339B167F76` (App SHA-256 `20d6d8cf075944a88457d63dcc6b6b44bcf052b33191c64f625dd28871a9471f`, Helper SHA-256 `eff3d6e9186be954ac513f837dfb92c8b559cdf21e2f527f326961da847a6fd4`).
  - Staged `TernDrive-0.7.0-build-7.pkg` in `.local/InstallerBuild7/` (SHA-256 `f78d63bdbab1f76a83ddfe9aafab537fb3430a1bc95dc3b03a7afce0554a1493`) binding local8 NTFS, existing-local1, and boot-media manifests.
  - Assembled and signed `Install TernDrive.app` and `Install-TernDrive-0.7.0-build-7.zip` into `.local/Installer/Build7-Completed/` with `LocalSetup/Installer/build.py --sign`. All verification checks passed.

Current install state remains build 6/local7. This update supersedes older “not started” statements only for the source edits, focused checks, provider pin report, partial fixture UI run and signed build/package/installer candidate artifacts named above. The earlier dated installed/physical evidence is unchanged.

## Outcome and scope

Deliver a coherent native app with reliable device selection, understandable capabilities, formatting review, supported mounts, copying and backups, useful results, safe eject, polished window/menu-bar menus, six selectable bird icons, drive tools and bootable USB creation. Ship the complete app/helper/providers/tools through a double-click **Install TernDrive.app**, using the existing personal signing identity and protected installation.

For this project, **production quality** means an everyday reliable, accessible, responsive installation on the recorded Mac, with tested recovery and honest limitations. It does not mean public redistribution, a new filesystem driver, a public updater, Intel/old-macOS support or a claim to every Rufus feature. The macFUSE kernel source is not public; only available open-source components and documented interfaces were studied/adapted.

The user has authorized implementation, safe fixtures, coordination and complete local setup. **No physical destructive target is currently authorized. The Lexar contains wanted media.** Do not reuse its historical format/eject diagnostic or erase authorization. Do not delete unrelated files under the ambiguous earlier “pruning” request. PXEase at `/Users/terry/Documents/PXE` supplied Windows setup ideas; do not change it or start its services as part of this app.

## Verified baseline, separate from future work

The 30 September read-only audit found **0.1.0/build 6 + provider local7 installed**, and build-7 source with signed provider candidates staged. No signed build-7 full app, build-7 package or bound installer wrapper was found. The host remains **macOS 27.2 / `26B5091g`, arm64 Mac16,8**, Xcode **27.0 / `27A5252f`**, Swift **6.4**, SDK **`26A5419a`**.

| Installed artifact | SHA-256 |
| --- | --- |
| App executable | `53af8b0bc786d930dcfb7b5ee0dfd1462388884c983e3cba7bcebb3db7fb0568` |
| Helper | `3b7aca39d8da3a9a4f92c7a0a05a3aefd7b569006901e30452fc1b91cd7a18dd` |
| Local7 manifest | `d19ef959b1a02eac231e1856dd2022e87af717b66d5087d42da4a0d4c50d7bba` |
| Retained build-6 package | `29f322e0e2b5297cbec694a618d031d4602a6429d99a59058c481a8e90ca0702` |

The protected app is `/Library/Application Support/TernDrive/TernDrive.app`; `/Applications/TernDrive.app` is its Finder alias. Live app/helper signatures matched the existing personal certificate **`7294EFC385DC50FEABBD01A0253D99339B167F76`**. Preserve the dedicated keychain and normal locking behavior; passwords belong only in native macOS dialogs.

This Mac rebooted **29 September at 01:42:43 Europe/London**, boot UUID `656DCB76-FB1C-48E3-BBE7-209DACBE40A7`. At the audit snapshot the helper remained registered but was not running, with zero runs; no TernDrive/provider/tool process or macFUSE/NTFS mount was observed. Four Apple simulator/Metal toolchain images were attached. **These observations are not authenticated maintenance or permission to unregister.** Old epochs, PIDs and device locators are historical. Obtain the supported helper maintenance result immediately before an update.

Current retained validation is dated **27 September**, not a fresh 30 September test run:

- `.build/build7-expanded-core-final.log`: **417 executed tests**, nine explicit opt-in skips, all eleven suite runs passed. This supersedes the earlier discovered refresh race/failing log; preserve both records.
- `.build/build7-final-unsigned.log`: full unsigned app/helper build passed. This does not establish signed installed XPC.
- Source contains **48 UI test methods**. Earlier complete build-6 fixtures passed 38/38; later build-7 focused runs have separate XCResults. No current full 48-case pass is claimed.
- Installer source passed **20 Swift tests, 29 packaging tests** and check-only compilation, with no bound payload/signature in that check.

## Signed payloads already prepared — preserve them

| Candidate | Manifest SHA-256 | Exact current state |
| --- | --- | --- |
| `.local/NTFS/protected-payload-local8` | `58dc74c18fd98a7f42126dc6726cb6b9d74459a4fdf0d367e52248d12770facb` | Five artifacts rehashed/signature-checked; fresh provider pins already updated in source |
| `.local/MountProviders/protected-existing-local1` | `aa0a6e55219522116484a4ac631291bbbb6f6591dfc9789173a3e2fb31d4397c` | Twenty-five artifacts, dependency/signature policy and frozen source/evidence bindings validated |

The unified manifest binds `LocalSetup/MountProviders/reviewed-inputs.json` digest **`9e6c1007cea6559ce60c9fb57688fdbb35cba0a17edd192cebf0cf4eb9b4e313`**. Do not edit that inventory or hashed evidence to refresh prose. New qualification belongs in new evidence. Frozen source snapshots avoid a trust-pin/source-hash cycle.

Personally signed provider executables use the reviewed **flags-0** preset: blanket Hardened Runtime caused observed macFUSE/wimlib loader aborts with this personal identity. App/helper authentication and hardened settings remain separate. Preserved libraries keep their reviewed original signature/bytes; Btrfs's libfuse3 has a vendor signature. Do not “fix” this by disabling app authentication, resigning macFUSE or enabling injection.

Fresh local8 worker is `11ac46330fb9a38613bf422f6493780c52696ffeb622146ed40467b0d25cc8bc`; launcher is `0291f044e15e42a7d9b3415c81aeb088f34e2080f02a7dde46531ecf873c08cb`. Its exact signed TransferKit run at `.build/provider-transfer-qualification/fixture-skkewcxu/result.json`, SHA **`4bafc6ea4036ad5930f88329ac1dd9fcf2796dadb1684c02e98cd469cd31f3f4`**, passed **24 cases, 285 mounted and 285 offline hashes**, large-file/small-file coverage and normal cleanup. This standalone run does not exercise the helper, launcher or protected GUI capture.

The exact personally signed BitLocker block report at `.local/BitLocker/owned-block-9f605057-5220-4e15-beca-d6bc5cdea664/report.json`, SHA **`4b8009c9582b63e6facc4d95198fdaafe166b882717b38c63fb55474b11408eb`**, passed **12 grouped checks**: correct-key read-only mount, wrong-key refusal, two file hashes, icon, six write refusals, unchanged encrypted source/GPT and normal unmount/worker exit/detach. The ephemeral credential broker was a completed fixture mechanism; do not assume it survives this boot or persist/reuse its secret. Recovery-password, installed XPC and physical-device cases remain separate.

## Feature inventory and completion boundaries

| Feature and primary files | Implemented / observed subset | Work before a release claim |
| --- | --- | --- |
| Devices, sidebar, protection — `App/Features/Devices`, `AppSession`, `CatalogPresentation` | Native discovery, hierarchy, eligibility, attachment generations and volume badges | Consistent target handoff, free space/provider facts, long-name/many-volume layout, useful loading/retry states |
| Format review — `HelperOperations`, `HelperOperationsView`, helper coordinators | Whole-device GPT/NTFS plan, typed name confirmation, expiry, authorization, durable commit lookup; fresh installed build-6 image subset | Fix sidebar-to-helper selection; newer installed acceptance; native FAT32/exFAT/APFS/HFS+ dispatch and simple-partition paths remain separately gated |
| Existing NTFS and automount — `ExistingMounts`, existing-volume executor, NTFS adapters | Candidate safe-state/refusal checks, owned block/regular mounts, Finder ten-media folder test **193 checks**, Windows image read-only **66 hashes**; automatic arrival dispatch/rules exist in source | Exact signed existing worker/launcher replay and separate app-copy matrix; compiled candidates/profile are closed; generic Windows TxF writing remains refused |
| Linux ext2/3/4 and Btrfs | Actual ad-hoc ordinary-user block mounts, hashes, icons, write refusal and unchanged images; Btrfs bounded single-device read-only subset | Final personally signed replays and protected integration; no Linux formatting, journal replay or multi-device recovery promise |
| Finder and icons — Finder Service, filesystem artwork, Settings | Whole-drive NTFS review Service; virtual NTFS/ext/Btrfs labels; six teal/midnight/ice/copper/forest/purple bird variants | Installed Service delivery/cold launch/current-target refusal; app/window/menu parity; Finder installed icon is primary teal, picker affects Dock/app switcher |
| Transfers — `TransferView`, `TransferKit` | Unprivileged descriptor-bound copy, verify, skip/keep-both, source/change/conflict checks, item receipts; exact fresh local8 matrix above | Actionable typed failures and compatibility choices, positive GUI capture/copy/eject, source drop, durable history; replacement stays closed without qualified publication |
| Backups — `Backups*`, TransferKit backup files | Verified incremental runs, cancellation/resume and explicit reconnection; **32 backup/analysis tests**, later capture-focused tests | Positive UI states, job management/version discovery, understandable partial results; existing NTFS capture remains independently gated |
| Drive rules — `DriveRules*`, helper rule policy | Bounded current catalog/identity-based preferences, Finder/backup actions, changed-epoch baselines | Available/inactive/missing-backup/refused-device fixtures and installed automatic arrival behavior; no startup replay of consumed/suppressed attachments |
| Health — `DriveHealth*`, read-only inspector | Bounded descriptor-bound SMART command policy and synthetic reports | Exact signed loader/report checks, production pin, installed supported/unsupported paths; no supported physical SMART result claimed |
| BitLocker — `BitLockerUnlock*`, `BitLockerAccess`, executor | Bounded in-memory secret pipe, lifecycle/discovery fixtures; actual encrypted Windows read-only signed proof above | Production configuration/pins, installed credential transport and normal lifecycle; no writes or persisted secrets |
| File recovery — `Recovery*`, `RecoveryKit` | PhotoRec ordinary-user regular-image adapter, recovered PNG/unchanged source/cancellation/destination-refusal runtime tests | Exact signed replay and pin, positive UI/results; source is a regular image and output a separate APFS/HFS+ filesystem, not arbitrary physical-disk recovery |
| Space/duplicates — `StorageAnalysis*` | Bounded no-follow inventory and hash-then-byte duplicate checks; no automatic deletion | Deliberate app-level lifetime across navigation, retained current report, usable reveal/cancel/partial output |
| Bootable USB — `BootMedia*`, `BootMediaKit`, `BootFlash*` | User-context ISO preparation, WIM split, bounded FAT/GPT validation, helper RO FileHandle transport and write-review state; owned **512 MiB** write/readback/eject; Windows four-edition Setup and Alpine login UEFI proofs | Signed-tool replay/pins, installed transport/flash acceptance, full answer-file tests; no completed unattended install, physical flash or Secure Boot claim |
| Activity, settings and menus | Format receipts and current-session transfer history, native commands/menu bar/helper settings | All operation families represented with owning-feature links, durable outcomes/redacted export, visible errors and consistent menu availability |
| Double-click installer — `LocalSetup/Installer` | Tested native flow, complete-package binding/protected hashes, normal close/maintenance/admin dialog/readiness states | Build actual full signed package/wrapper, exercise it and verify installed bytes; no hidden binary patch or user-writable root trust anchor |

Preserve the native NTFS preset **`native_xattr,streams_interface=openxattr,windows_names`**. Older automatic AppleDouble handling overwrote/deleted literal user `._` companions. The ten-media Finder test produced no companions and preserved unrelated ones; the historical TV filenames were never supplied, so identifying them as AppleDouble remains an inference. App transfers still disclose omitted NTFS xattrs/resource forks. Do not “clean” all dot files on a user's drive.

## First implementation slice: target correctness

Source inventory identified a release-blocking coherence gap: `AppSession.reviewSelectedDevice()` currently opens Disk Operations without handing off the selected device, while helper operations retain their own selection. Selecting sidebar device B after reviewing A can therefore leave A selected in the helper surface. This is a source finding to reproduce deterministically, not a claim that an erase occurred.

The worker should reuse existing fresh-helper resolution and topology checks, retain advisory intent only as intent, and clear prior target/review if mapping is ambiguous, protected, stale or changed. The exact authoritative target must be visible before the user prepares/confirms a plan. Do not invent identity by copying discovery UUIDs. Use the same complete `canReviewSelectedDevice` rule in detail buttons, commands and menus; current detail disabling checks only protection.

Acceptance: deterministic A→B selection; same-name/different-attachment replacement; protected/ambiguous mappings; expired or unavailable helper; active-operation/copy-drain refusal; no old plan retained. Exercise the positive path in explicit fixture mode and verify the exact displayed target. Do not call physical diagnostic flags.

## Prioritized polish program

### P0 — complete the everyday journey

1. Finish target selection/admission above. Then align Devices, Existing Mounts, Transfer destinations and menu readiness with current capabilities. `DeviceDetailView` currently says existing NTFS mounting is unavailable while the conditional mount surface exists; empty transfer-destination wording also overstates lack of NTFS support. Express actual installed readiness and a useful next step.
2. Add deterministic positive feature fixtures, not only unavailable-helper/disabled-control tests. Cover select → prepare explicit review → observed mount → copy/verify receipt → normal full eject, plus busy, replacement and uncertain-result recovery. Preserve helper authority and no destructive replay.
3. Finish the missing signed provider/tool qualification and compiled trust integration below. UI appearance never justifies enabling a closed gate.

### P1 — useful results and complete feature behavior

- Transfer receipts currently omit ordinary `item.failure` details and show raw outcome names. Present incompatible Windows names, FAT32 >4,294,967,295-byte refusal, no space, source change, conflict and checksum/publication failures with clear actions. Keep skip/keep-both and explicit rename choices; do not silently rename or overwrite.
- `finderMessage` is displayed in the menu bar but not the initiating main-window surface. Show failed Finder opening where the user invoked it.
- Activity currently omits existing mounts, boot writes, BitLocker, backups and recovery. Define a bounded persisted outcome model with timestamps, feature links and redacted export; restore recorded transfer results. Keep mount access, copy completion, verification and safe removal distinct.
- Storage analysis owns its model in the view and cancels on disappearance. Choose a declared job lifetime, preserve reports across navigation where appropriate, and test cancellation without accidental loss.
- Add positive/refusal/result UI fixtures for backup jobs/reconnection, rules, SMART partial/unsupported, BitLocker credential refusal, recovery output replacement and USB preparation/write uncertainty. Technical qualification details belong in diagnostics disclosures; normal labels describe the user's action/state.
- Finish native drag/drop source selection and per-item name/conflict review if they improve the actual transfer flow. Keep sources unprivileged and bound destinations unchanged.

### P1/P2 — native visual quality, accessibility and performance

- Preserve the distinctive bird/drive icon language, consistent toolbar/sidebar typography/spacing, clear destructive hierarchy and polished context/command/menu-bar menus. Six variants must persist across launch. Respect reduced motion and system appearances; use Liquid Glass only where public supported APIs and native hierarchy help.
- Refresh the string catalog from the final source. The current catalog has English keys and incomplete newer statuses; make typed model errors/states localizable, add useful translator comments and locale-aware bytes/dates. Additional translations require real content; do not advertise unfinished languages.
- Verify full keyboard navigation, focus restoration, visible focus, VoiceOver grouping/labels/value changes and error/progress announcements. Check long labels, many volumes, constrained windows, increased text size/contrast, light/dark and reduced motion. Fixed-size format/eject sheets and the narrow menu panel need actual overflow checks.
- Measure launch/discovery latency, idle CPU/memory/descriptors, repeated navigation, large/tiny-file throughput and UI progress pressure. Per-file MainActor tasks/phase events are a profiling lead, not an observed bottleneck. Keep blocking disk/process work off MainActor and the cooperative executor; fix measured causes.

## Boot and Windows compatibility boundaries

Windows media currently uses **UEFI + GPT + FAT32 Microsoft Basic Data**, with large `install.wim` split into SWM parts. Typing it ESP previously reached Setup but failed media discovery; preserve that failure and the corrected four-edition proof. Linux hybrid images are copied verbatim to preserve their own boot layout. The Windows installation PC's MBR/GPT/disk settings are separate from the USB partition scheme.

Default Windows setup leaves PC target-disk selection manual. Unattended options and any advanced PC-disk erasure must be explicit in the answer-file review. Never infer target PC erase authorization from USB flashing. Keep passwords transient and disclose that an exported answer file may contain sensitive values. Do not add arbitrary command execution to make a “Rufus parity” checkbox work.

BIOS/CSM, Windows To Go, persistence, Secure Boot verification, broad ISO compatibility, unsupported-machine bypasses and completed zero-touch installation are not currently qualified. Treat requested Rufus-style options as individually designed/tested capabilities; never show a decorative enabled control that does nothing.

## Remaining provider and release integration

These exact source gates are still closed at the baseline:

| File / gate | Required evidence before enabling |
| --- | --- |
| `HelperRuntime/ReviewedExistingMountProviders.swift` — `candidates = []` | Exact personally signed NTFS/ext/Btrfs/BitLocker worker/launcher/bridge closure, host and descriptor scope; installed artifact validation |
| `TransferKit/TransferExistingNTFSQualification.swift` — `qualifiedProfile = nil` | Separate signed existing-volume TransferKit publication/verification/cancellation matrix, matching provider identity and all nine protected artifact roles |
| `HelperRuntime/ReviewedDriveHealthProvider.swift` — configuration nil | Exact signed read-only SMART provider checks and protected pin |
| `RecoveryKit/RecoveryProvider.swift` — digest nil | Exact signed ordinary-image PhotoRec replay and protected pin |
| `BootMediaKit/BootMediaIO.swift` — installed toolchain nil | Exact signed 7zz/wimlib/library meaningful preparation/split/validation replay and protected closure |

The owned-image raw boot writer gate is independently true for the recorded host. That is not ISO-tool readiness, firmware qualification or installed FileHandle transport proof. Fresh local8 pins are already updated; do not rerun staging just because old prose calls it pending.

The unified existing NTFS signed worker is `28ee4da47b6b8a55fa7b88068fa891faf05f1a8cabbb43d76856fa4b13641800`. The baseline audit found no retained signed existing-NTFS transfer replay or signed ext/Btrfs/recovery/boot replay. Run only missing/affected checks, in closed owned harnesses, with one mount owner at a time. The existing transfer matrix requires its owned 8 GiB block fixture because the regular-image guard remains bounded; do not widen that guard to make testing easier.

Generic Windows-created NTFS writing remains blocked by TxF/CLFS state uncertainty. [The public Windows oracle](evidence/windows-fixture.md), [TxF admission research](evidence/ntfs-txf-admission-research.md) and [offline parser research](evidence/ntfs-clfs-offline-research.md) distinguish live idle transaction counts from offline safe-state proof. Reviewed open-source forensic parsers do not establish a complete inactive/recovery predicate. Keep unknown, dirty, hibernated, encrypted or unsupported state refused; no force, repair, `ntfsfix`, hibernation deletion or private Apple write workaround.

New NTFS whole devices require **at least 512 MiB**, after the observed 256 MiB Windows log-size failure. The final 512 MiB partition round trip passed Windows hashes, a new Windows file, `chkdsk` exit 0 and Mac return hashes. This is a scoped image result, not universal integrity or an exact 510 MiB partition qualification.

## Complete installer and installed acceptance sequence

1. Close P0 behavior and affected reviews. Finish missing signed provider/tool checks; fill only justified compiled trust pins. Keep frozen inventories unchanged and record new evidence separately.
2. Run focused tests and build the complete source. The current build number is **7**; if a candidate is already frozen or installed by then, choose a new complete version rather than overwriting it. Preserve earlier signed builds/packages and use separate unsigned/UI scratch paths.
3. Build/sign a complete app/helper and package all providers/tools:

   ```sh
   python3 LocalSetup/build.py --derived-data-path .build/install-build7
   python3 LocalSetup/prepare_protected_install.py \
     --app .build/install-build7/Build/Products/Debug/TernDrive.app \
     --with-ntfs --ntfs-revision local8 --with-existing-mounts
   ```

   These commands prepare a candidate; they do not establish installation. Do not use `LocalSetup/build.py --install` for the protected root installation.

4. Use the generated package receipt/digest and actual final ICNS to assemble `LocalSetup/Installer/build.py` with `--package`, `--package-sha256`, `--package-receipt`, `--app`, `--icon`, a **new** `--output` directory and `--sign`. Never paste a placeholder digest into a release. Validate wrapper binding, complete package contents/signatures, correct icon, full provider/tool manifests and preserved licenses.
5. Immediately before replacement, recheck live ownership and obtain authenticated maintenance/quiescence through the installed app. Close it normally. The native installer must refuse busy/live/unknown ownership and keep passwords in macOS SecurityAgent/Installer. Do not kill workers, force unmount or turn the earlier BTM recovery into a general bypass.
6. Verify exact installed app/helper/provider hashes, protected ancestors/ACLs/dependency closure, `/Applications` alias, new build number, registration and authenticated root handshake. `enabled` is not proof of helper launch. Diagnose a changed build once, then retry the **same bytes** only if justified by its exact evidence.
7. Exercise the new installed FileHandle diagnostic `--helper-boot-filehandle-smoke` (bounded private regular file/synthetic impossible target, no device mutation), installed owned-image fresh flow, GUI destination capture/copy/verify/Finder opening, supported existing read-only/writable subsets, normal full eject, busy/uncertain/reconnect/restart handling and Finder Service cold/warm delivery. Do not rerun the completed historical Lexar or legacy settlement clients.
8. Record a release table with **source / compiled / fixture / signed-provider / installed / firmware / physical / Windows** results. Physical testing remains an open limitation unless a newly identified sacrificial device is authorized. Provide complete installer artifact and user-visible limitations, not a hidden patch.

## Two-chat coordination and file ownership

- **Orchestration chat:** owns [the workboard](polish-workboard.md), sequence, boundary decisions, review and release claims. Starts with a bounded baseline/assignment turn; delegates independent review. It does not edit App files simultaneously with the worker.
- **Implementation chat:** owns the assigned source slice and [its report](polish-worker-report.md). Starts with P0-SELECT, completes focused validation, reports exact files/results and then moves to the next assigned slice.
- One integration owner for `AppSession`, shared admission/domain/IPC, `Tests/AppUITests/MacNTFSUITests.swift`, PBX membership and `Localizable.xcstrings`. Split independent tool views only after defining shared changes. Serialize mount fixtures, UI automation, signing and installation; use separate build directories.
- Actual Sol 6.1/Ultra/Fast settings must be verified. Project [config](../.codex/config.toml) enables multi-agent support and records those defaults; it does not retroactively change an already running chat. Use available thread tools for user-owned chats; if unavailable, use the documented app-server protocol and record returned IDs/settings. Do not call a subagent a new sidebar chat without evidence.
- [Orchestration prompt](polish-orchestrator-prompt.md) and [implementation prompt](polish-worker-prompt.md) are complete launch instructions. Board/report coordination works when cross-chat message tools are absent. Do not poll indefinitely or duplicate the active worker.

## Definition of done and evidence discipline

The work is complete when the actual candidate provides coherent selection and truthful capabilities, positive everyday journeys, useful recoverable errors/results, stable job lifetimes, keyboard/VoiceOver/localized presentation, responsive native menus/views, and a verified complete installed personal release. Every material gate has passed scoped evidence or an accurately stated limitation; no green screenshot substitutes for filesystem integrity.

Documentation must agree across `AGENTS.md`, `skills.md`, operational handover, README and support matrix. Historical results remain dated. No commit/publication, broad cleanup, platform-security changes or physical erasure follow merely from this handover. The source audit and documentation checks themselves are read-only evidence, not a new application/provider test run.


## Launch outcome — 30 September 2026

Both requested user-owned chats were created and persisted through the documented public app-server protocol, with the complete prompts. [The launch receipt](evidence/polish-chat-launch-2026-09-30.json) records their IDs, returned model/effort metadata and failed first-turn status. The installed CLI's backend rejected `gpt-6.1-sol` for its ChatGPT login. Model/effort configuration is verified; successful inference and Fast execution are not. Keep Sol 6.1/Ultra/Fast and resume the same saved chats in a client that exposes them. No automatic source polish began during this handoff; the first assignment remains P0-SELECT.
