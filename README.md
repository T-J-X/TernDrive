# TernDrive

**Cloud review of the October 20 source** uses 1.0.0 build 11. See [fixture validation and remaining Mac checks](docs/cloud-fixture-validation.md) for reproduction, release blockers and the two layout tests. Installation reports below are historical.

A native SwiftUI macOS utility for the owner's personal Mac, developed in the Mac NTFS repository. It contains live disk discovery, protected-device policy, a native device browser, user-context copying with optional byte verification, format-review screens, and an authenticated privileged helper.

**Version 0.1.0, build 6 with provider local7 is installed at the protected location.** Exact installed signatures and bytes are verified; the authenticated root helper/catalog check and installed owned-image NTFS workflow passed. Build 6 improves discovery responsiveness and fixes a demonstrated AppleDouble filename overwrite in the previous provider preset. The full product remains under implementation; general existing-NTFS writable mounting remains gated. Read [the current handover](handover.md) and [execution record](docs/execution-tracker.md) for current qualification and remaining work.

**Build 7 is under active implementation, not installed.** Existing NTFS and Linux mount engines now have actual owned-image evidence; the genuine Windows-created NTFS fixture passed read-only access, while its writable admission remains under investigation. The new source also includes Finder NTFS review, filesystem icons, six app-icon choices, polished menus, verified backups, recovery, drive tools and a Windows/Linux Bootable USB sidebar with unattended Windows options. A scoped Mac–Windows–Mac NTFS round trip and the disposable-image raw writer passed; generic Windows-created writable admission and final boot-media checks remain separate. These source and fixture results do not upgrade the installed build's capabilities. See [the current checkpoint](handover.md#latest-active-implementation-checkpoint--27-september-2026), [NTFS mounting evidence](docs/evidence/ntfs-existing-mount.md), [ext mounting evidence](docs/evidence/ext-mount.md), and [Btrfs evidence](docs/evidence/btrfs-mount.md).

## Polish program — 30 September 2026

The [full polish handover](docs/polish-handover.md) and [workboard](docs/polish-workboard.md) are the next implementation entrypoints. Build 6/local7 remains installed. Fresh local8 and unified provider/tool payloads are now signed and staged; exact signed local8 transfer and BitLocker image subsets passed. Final existing-NTFS/Linux/tool replays, closed production pins, complete build-7 installer and installed integration remain open. Historical snapshots below retain their original dates.

The program first fixes selected-drive handoff and capability/menu parity, then positive everyday journeys, useful results, accessibility/localization, performance and the complete double-click personal installer. [Project multi-agent configuration](.codex/config.toml) and [orchestration](docs/polish-orchestrator-prompt.md) / [implementation](docs/polish-worker-prompt.md) prompts preserve explicit ownership and Sol 6.1/Ultra/Fast defaults. See the operational handover for the new boot; old PIDs/epochs are historical.

## Installed build 6 — 27 September 2026

Build 6 includes the native window/menu bar, explicit mount-after-format continuation, helper recovery and exact-provider NTFS copy integration. Cold ordinary-user discovery measured **6.0–6.3 seconds**, compared with **16.93 seconds** for the preserved baseline, with the same 36-node inventory and complete protection. Initial discovery stays visibly loading until an observation completes. See [discovery evidence](docs/evidence/discovery.md#macos-272-discovery-latency--27-september).

The previous `auto_xattr` provider preset could overwrite or remove an unrelated literal `._` file when its corresponding directory was created. The local7 launcher instead requests `native_xattr,streams_interface=openxattr`; its worker, formatter, inspector and libfuse bytes are unchanged. Owned-image checks preserved literal companion files and passed Finder/native-attribute operations. The app also now applies its metadata-omission policy to directories as well as files. It still omits NTFS xattrs/resource forks with receipt warnings; provider support does not establish full metadata fidelity. See [native-attribute evidence](docs/evidence/ntfs-native-attributes.md).

The protected installation is `/Library/Application Support/TernDrive/TernDrive.app`; `/Applications/TernDrive.app` is its Finder alias. The complete versioned installer is retained separately.

| Artifact | SHA-256 |
| --- | --- |
| Installed app executable | `53af8b0bc786d930dcfb7b5ee0dfd1462388884c983e3cba7bcebb3db7fb0568` |
| Installed helper | `3b7aca39d8da3a9a4f92c7a0a05a3aefd7b569006901e30452fc1b91cd7a18dd` |
| Installed local7 manifest | `d19ef959b1a02eac231e1856dd2022e87af717b66d5087d42da4a0d4c50d7bba` |
| Installed local7 launcher | `7f746027feb87618631fb78ee5cf8f38813122550e07a1a226032c0f57785c7c` |
| Complete `TernDrive-0.1.0-build-6.pkg` | `29f322e0e2b5297cbec694a618d031d4602a6429d99a59058c481a8e90ca0702` |

Installed verification covered 22 protected artifact/ancestor locations, all five provider artifacts and exact signatures (`.local/installation/build6-installed-identity.json`). The authenticated protocol-1 helper and authoritative catalog check passed with **36 nodes and complete protection**, invocation `87EF6DAD-C343-4A26-BE6E-0CA4BEAB183C` (`.local/installation/build6-handshake-retry.json`). Its 01:05:02 UTC timestamp records invocation start.

**The installed build-6 owned-image qualification passed**, first observed complete at 01:06:13 UTC: GPT creation, fresh NTFS verification, an ordinary-user writable mount with native extended-attribute capability, normal unmount, worker exit, descriptor-bound eject and cleanup. The 01:06:45 UTC checkpoint found no qualification image association, macFUSE mount or NTFS worker, and observed the exact protected GUI open with one window. Temporary installer staging was removed; the original complete package is retained. See the [portable installed build-6 result](docs/evidence/build6-installed-272.json).

The image result observed partition retirement and whole-media termination with the terminal descriptor retained; it does not qualify physical unplug with both original leases held. Root fixture-file cleanup is attested by the authenticated helper. Positive installed GUI copying, broader physical-device coverage and Windows interoperability remain open.

## Historical installation evidence

The prior build-5/local6 installation and its successful owned-image format/mount/eject result remain recorded in the [portable build-5 result](docs/evidence/build5-installed-272.json) and [handover](handover.md). Its complete versioned installer is retained. The earlier one-time legacy journal settlement and abandoned-image cleanup are complete; [recovery evidence](docs/evidence/reboot-recovery.md) preserves that history. Do not repeat those maintenance actions or re-register build 3.

**Historical physical subset — 26 September 2026, macOS 27.0/build 3:** the authorized Lexar was formatted as one GPT NTFS data partition named **LEXAR MEDIA** and mounted writable at 22:07:23 UTC. An ordinary-user create/write/fsync/read-back/delete check passed. A Windows-incompatible trailing space in a source folder name was corrected; the user then confirmed completing the media copy, ejecting and unplugging the drive. These results do not qualify newer binaries. Full-copy byte verification and Windows validation remain open, and no further Lexar erase is authorized.

## Build and run

The development host was rechecked on 27 September: macOS **27.2 (`26B5091g`)**, arm64 Mac16,8, Xcode 27.0 (`27A5252f`), Swift 6.4. The selected SDK remains macOS 27.0 (`26A5419a`). Targets use macOS 27, Swift 6 language mode, and complete concurrency checking. Earlier 27.0 evidence remains historical. No package manager or project generator is required for the app.

For the current state, start with [the handover](handover.md). Use its latest deployment checkpoint before changing registration or installed bytes. To compile source without replacing or signing the installed app:

```sh
xcodebuild -project MacNTFS.xcodeproj -scheme 'Mac NTFS' \
  -configuration Debug -derivedDataPath .build/handover-validation \
  CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO build
```

`LocalSetup/build.py` builds the signed app and embedded helper and checks signatures; its optional `--install` mode installs an ordinary-user app in `~/Applications`. It preserves an existing recognized app as a dated previous version and refuses replacement while that installed app is running. A prepared local signing identity is used when present; otherwise the ad-hoc build cannot register its helper. This user-writable app location is **not** a root execution trust anchor. The personal privileged installation instead resides at `/Library/Application Support/TernDrive/TernDrive.app`, installed with the reviewed local Installer package.

Use separate output directories for package and fixture tests; preserve `.build/install-build6`, `.build/install-build5` and earlier signed candidates:

```sh
swift test --package-path Packages/MacNTFSCore --scratch-path .build/core-validation
xcodebuild -project MacNTFS.xcodeproj -scheme 'Mac NTFS' \
  -configuration Debug -derivedDataPath .build/local-ui-tests \
  -destination 'platform=macOS' -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- \
  ENABLE_HARDENED_RUNTIME=NO ENABLE_DEBUG_DYLIB=NO test
```

Shared schemes remain `Mac NTFS` and `MacNTFSHelper`. The unsigned build above produces `.build/handover-validation/Build/Products/Debug/TernDrive.app`. Fixture UI examples use `open ... --args --fixture empty`, `discovering`, `multiple`, `error`, `readOnly`, `ejectSuccess`, `ejectBusy`, or `ejectUnknown`. Fixture controls never select real media. These ad-hoc signing/runtime overrides apply only to the separate fixture build. See [UI evidence](docs/evidence/ui.md#discovery-responsiveness-follow-up--27-september) for the recorded runs.

Current build-6 source validation on macOS 27.2 passed **214 executed core tests**; four opt-in live/image cases were skipped (218 cases in the summed suite summaries). The complete fixture UI run passed **38/38**. The updated native-xattr NTFS transfer matrix separately passed **24/24 cases and 285 mounted/offline hash comparisons**, including a 4,294,971,393-byte file. The independent Finder/native-attribute harness passed **30 checks**. These package, UI and provider-fixture results have separate artifact bindings and do not establish installed helper-to-GUI copying or Windows compatibility. Earlier build-5 and local6 results remain dated historical evidence.

## Installed build-6 behavior and limits

- The native menu bar provides current device information, Finder access, applicable copy/eject controls, Settings and access to the full window. Observation continues after the window closes. “Mount after formatting” is an explicit one-use choice for a newly verified NTFS operation; reconnecting an existing NTFS drive does not automatically grant write access.
- Discovery uses Disk Arbitration, IOKit, structured native observations, attachment generations, APFS ancestry, and backup-protection checks. Internal, system, recovery, backup, ambiguous, and unsupported backing stores are ineligible. The current host's offline Time Machine destination is positively correlated through protected, schema-checked local preferences and documented `tmutil` identifiers; unsupported schemas fail closed.
- The ordinary-user Disk Arbitration eject implementation is gated because its pathname handoff does not retain device identity atomically. The fresh-NTFS helper path retains validated media descriptors through format, mount, normal unmount, and terminal device eject. Busy or uncertain outcomes never display “Safe to remove.” No force-unmount fallback exists.
- Copy uses descriptor-relative, no-follow traversal; actual mount identity; exclusive temporary files; no-replace publication; source-change checks; bounded workers; optional SHA-256; and item receipts. Ask, skip, and keep-both preserve existing destinations. Atomic replacement is unavailable. Unsupported links/types and metadata omissions are reported. Hard-link NTFS publication passed the macOS 27.2 owned-image matrix, including a file over 4 GiB. Its public capture path requires a current helper-owned fresh mount and exact protected provider identity; generic FUSE remains denied. NTFS file and directory extended attributes/resource forks are omitted with warnings. The installed build-6 capture gate requires local7 and the qualified host. See [transfer evidence](docs/evidence/transfers.md).
- Native FAT32/exFAT/APFS/HFS+ provider plans and independent result checks exist; production native formatting remains gated. On macOS 27.2, FAT32/exFAT descriptor-based populated-partition reformat passed two cycles with sibling/GPT preservation; fresh APFS descriptor creation passed separately, while HFS+ descriptor formatting refused. See [native provider evidence](docs/evidence/native-provider.md). The historical build-3 Lexar result covers one whole-device GPT/NTFS operation, not these native workflows or installed build 6.
- The helper has bounded versioned XPC, exact peer-signature requirements, scoped authorization checks, expiring plans, idempotency, a durable SQLite journal, cancellation boundaries, and no destructive replay. Build 6 includes typed external-removal reconciliation and passed the installed owned-image workflow above. Earlier image passes retain their own build and host bindings; the separate one-time legacy recovery is complete. These distinguish external removal from helper-confirmed safe eject. Ordinary file copying never runs as root.
- Historical NTFS-3G 2026.9.18/macFUSE 5.4.0 kernel-backend evidence on macOS 27.0 includes owned-image Finder operations, byte verification, clean unmount/remount checks and the fresh physical Lexar result. Current macOS 27.2 transfer evidence is scoped separately above. Existing-volume NTFS writing remains denied: `norecover` did not reject a dirty-only fixture. The [read-only health probe](docs/evidence/ntfs-readonly-health.md) passed 21 synthetic cases without qualifying existing-volume writing. Helper-controlled physical eject, full media byte verification, physical offline read-back and a Windows round trip remain unestablished.

The user explicitly authorized erasing all partitions on the identified Lexar USB Flash Drive (124,623,257,600 bytes) and requested NTFS first. That one-time authorization has been exercised. The drive now contains wanted media and is no longer a sacrificial test target; no further erase is authorized. The app does not repair NTFS, remove Windows hibernation data, enable private Apple NTFS writes, disable SIP/Gatekeeper, or build a new filesystem driver.

## Diagnostics and contained probes

```sh
swift run --package-path Packages/MacNTFSCore MacNTFSProbe discover
swift run --package-path Packages/MacNTFSCore MacNTFSProbe benchmark-owned-files
python3 Tests/SigningProbe/run.py
```

The discovery probe prints redacted counts. The benchmark creates and removes only its own private files on the host filesystem. The signing probe creates a temporary ordinary-user no-op XPC service and tests valid and invalid exact-build peers; it does not qualify a root helper. Image/provider harnesses are opt-in and document their own containment requirements. Default tests never format physical media.

## Design and evidence

| Document | Purpose |
| --- | --- |
| [Current handover](handover.md) and [new-chat prompt](STARTER_PROMPT.md) | Exact installed/source state, safe resumption and priority backlog |
| [Execution record](docs/execution-tracker.md) | Current implementation, actual checks, and unresolved gates |
| [Architecture](ARCHITECTURE.md) | Native UX, boundaries, state, and lifetime contracts |
| [Filesystem support](docs/filesystem-support.md) | Formats, provider capabilities, NTFS qualification |
| [Privileged operations](docs/privileged-operations.md) | Authentication, authorization, target identity, and recovery |
| [Validation plan](docs/validation-plan.md) | Full acceptance requirements |
| [Roadmap](docs/implementation-roadmap.md) | Milestone criteria |
| [Contributor instructions](AGENTS.md) and [skills](skills.md) | Repository conventions and domain guidance |
| [Original master prompt](MASTER_PROMPT.md) | Implementation assignment and historical source snapshots |

This is a personal local utility. Public redistribution, notarized distribution packaging, Intel support, and a public updater are outside scope. macFUSE has separate terms from the open-source NTFS-3G engine.
