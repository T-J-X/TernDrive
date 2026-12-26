# TernDrive • fixture checks and remaining Mac qualification

The recovered October 20 working files target **1.0.0 build 11**, Apple Silicon, macOS 27.0 and Swift 6. The source settings in `Configuration/Base.xcconfig`, Cask version and appcast version agree. Earlier installation records, the October 16 handover (build 8) and the October 19 contributor guides (1.1.0 build 12) describe different snapshots. Keep that history separate from the current source, build evidence and installed state. This pass produced a review branch only.

## Run isolated Linux checks

Use Swift 6.2 or newer and Python 3. The cloud run used Swift 6.4.4 on Linux x86_64. From the repository root, choose a new path for the reports.

```sh
results="$(mktemp -d)"
python3 -IB scripts/test_fixtures.py --jobs 3 --report-dir "$results/fixtures"
cat "$results/fixtures/summary.json"
python3 -IB scripts/release_preflight.py
```

The fixture runner limits the inherited environment, uses disposable home, cache and build paths, and disables automatic Swift package resolution. It checks the real Finder launcher with `--help`, `--dry-run` and `--ad-hoc --dry-run`. It also checks shell syntax, Python packaging and release tests, the Linux subsets of both Swift packages, and selected production app models compiled from copies of the source files. Swift tests enable complete strict concurrency and treat warnings as errors. A nonempty Swift Testing document must match the case count. An empty XCTest report is insufficient. One Python test requires CryptoKit on a Mac. Unrecognized skips fail the run.

Keep `summary.json`, the logs and Swift Testing XML together. Temporary files, sparse synthetic images, simulated mount observations and injected operations are permitted in this workflow. Never point the tests at a device, a mounted volume, a personal image, or an existing recovery directory.

The separate release preflight currently **exits 1**. The checked-in public update key is invalid, the historical appcast requires macOS 26.0 while the project requires 27.0, and its signature field is not a 64-byte Ed25519 signature. Regenerate the feed from a verified signed release on a Mac. Do not substitute a checksum or a fixture key. A successful metadata check alone cannot prove a signature or remote ownership.

## What the checks cover

| Area | Evidence and limits |
| --- | --- |
| Filesystem policy | Synthetic NTFS and FAT metadata, exFAT flags, target generation, registry identity, provider qualification, automatic mount state, transfer names and path boundaries. Drive inspection is opt-in. Real device reads and writes are outside this run. |
| Recovery | A native carving worker reads regular-file fixtures with injected volume identities. Aggregate candidate bytes cannot exceed the input size, including overlapping extents. This limit covers logical file bytes. Free space can also be consumed by directory entries, allocation overhead or other processes. Tests check selection, output integrity, partial runs, bounded gallery pages and temporary preview cleanup. Preview copies are explicit and limited to 16 MiB per file. Quick Look rendering needs macOS. |
| Partition repair | The reviewed operation uses a single-link regular raw image with 512-byte sectors. It rechecks the file, both copies and checksums under an advisory lock, consumes approval once and reads back the result. A lock cannot control an unrelated process that ignores it. Live device repair is unavailable in the UI. |
| Bootable USB | Synthetic ISO records, catalog bounds, source digests, and FAT32 image layout checks. Extracted GPT and MBR media require UEFI files. MBR alone cannot supply BIOS boot code. Presence and structure do not prove firmware execution or payload authenticity. |
| Performance | Eligibility, explicit consent and scratch-file behavior are tested with fixtures. The benchmark requires a reviewed mounted volume and does not fall back to a host temporary directory. No benchmark ran on a drive. |
| Helper and updates | Pure installation, session, authorization and setup policies plus offline appcast parsing. The update interface is advisory and opens a configured listing only on request. XPC, Service Management, code signing, networking and installation require separate verification. |

## Repeat on an authorized Mac

These are **future checks**, requiring an Apple Silicon Mac with the matching macOS 27 SDK, Xcode and a reviewed developer checkout. Inspect the build phases and package tests first. Keep device and owned-image integration opt-ins disabled. No live device, install or helper registration is required for the two layout tests.

```sh
unset MACNTFS_RUN_READ_ONLY_DISCOVERY MACNTFS_RUN_OWNED_IMAGE_EJECT
unset TERNDRIVE_BOOT_OWNED_BLOCK_PROOF TERNDRIVE_RECOVERY_OWNED_PROOF
work="$(mktemp -d)"
swift test --package-path Packages/MacNTFSCore --scratch-path "$work/core"
swift test --package-path LocalSetup/Installer --scratch-path "$work/installer"
python3 -IB -m unittest discover -v -s Tests/Release -p 'test_*.py'
xcodebuild -project MacNTFS.xcodeproj -scheme MacNTFSHelper \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$work/helper" build
xcodebuild -project MacNTFS.xcodeproj -scheme 'Mac NTFS' \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$work/app" build
xcodebuild -project MacNTFS.xcodeproj -scheme 'Mac NTFS' \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$work/app" \
  -resultBundlePath "$work/layout.xcresult" \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testMinimumFixtureWindowLayout \
  -only-testing:MacNTFSUITests/MacNTFSUITests/testStandardFixtureWindowLayout test
```

For interactive fixture inspection, use launch arguments `--ui-testing-fixtures --fixture empty --fixture-window-size=880x600` or change the size to `1100x740`. Add `--show-fixture-controls` only to expose the test controls. Malformed or incomplete fixture selectors stay in fixture mode. The XCTest cases in `Tests/AppUITests/MacNTFSUITests.swift` check the window dimensions and horizontal bounds of selected controls in Devices, Drive Health, Backups, Storage Analysis, Recovery and Bootable USB. Inspect the window attachments for clipping, toolbar and traffic-light clearance, sidebar layout and line wrapping. Also check other panes, keyboard navigation, VoiceOver, long localized labels and nonempty fixtures. These checks alone cannot certify the entire UI.

## Personal setup and local release preparation

The safe entry-point checks are reproducible without touching an installation.

```sh
./Install-TernDrive.command --help
./Install-TernDrive.command --dry-run
./Install-TernDrive.command --ad-hoc --dry-run
```

**Preparing a new protected personal package is an upgrade workflow.** The signed-in user's alias generator in `LocalSetup/prepare_app_alias.swift` needs the existing root-owned app at `/Library/Application Support/TernDrive/TernDrive.app`. The launcher checks this prerequisite before building a new protected candidate. A clean Mac needs a separately reviewed first-install path. Do not create a placeholder or relax the alias ownership rules.

On the intended Mac, ordinary Finder setup goes through `scripts/install-local.sh` and `scripts/pkg/protected_release.py`. It prepares or verifies a personally signed Release candidate, verifies its embedded helper and opens the signed native installer for review and authorization. The versioned wrapper is `.local/releases/v1.0.0/build-11/installer/Install TernDrive.app`. A retained candidate requires matching evidence. If preparation failed before producing any package, `--skip-build` can reuse the matching Release build and evidence. Preserve partial nonempty candidates for investigation. Ad-hoc mode and the Cask provide discovery only. Do not substitute a Cask copy for an existing protected alias. The protected service uses the embedded helper and `BundleProgram`. Keep registration and maintenance in the installer and Service Management workflow.

`scripts/build-pkg.sh` prepares the complete personal package and signed installer. The component PKG has no independent product signature. Use the signed wrapper for protected setup. `scripts/package-release.sh` also prepares the DMG and checksums.

If Finder setup or a package-only build already produced a signed wrapper, `scripts/package-release.sh --reviewed-pkg-sha256 <digest>` can add the missing DMG and manifest. Supply an independently retained digest for the reviewed PKG. The retry validates the app, embedded helper, candidate records, signed wrapper and package bytes. It preserves an existing matching PKG and refuses to replace a DMG or manifest. A failed image build can use the same retry with the retained versioned PKG after review.

`scripts/publish-update.sh` prepares local metadata only. It requires a local Sparkle signer supplied via `--sign-update`, checks the embedded configuration and verifies the DMG signature with CryptoKit. A retry via `--reviewed-dmg-sha256` requires a previously reviewed digest. Confirm the actual private repository and feed owner separately before any external distribution. The configured web URLs establish no Git remote.

## Qualification status

Follow [the acceptance gates](validation-plan.md) and [execution record](execution-tracker.md). This run certifies no release gate.

- G1 core correctness, G2 privilege boundary, G4 interruption safety and G8 user experience have partial portable coverage. Repeat with Apple frameworks, live process boundaries, cancellations, interrupted work, and actual UI rendering before closing them.
- G3 owned-image operations, G5 Windows and filesystem interoperability and G6 intended physical devices require separate authorization and environment-specific evidence. No physical device work is part of this pass.
- G7 local installation requires actual signed setup, approval, upgrade and removal. G9 performance needs measurements. G10 requires pinned NTFS-3G and macFUSE identities, compatibility and license review. Keep writable NTFS gated for any unqualified combination.
