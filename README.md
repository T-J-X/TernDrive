<picture>
  <source media="(max-width: 640px)" srcset="docs/assets/terndrive-narrow.svg" />
  <img src="docs/assets/terndrive-wide.svg" width="100%" alt="" />
</picture>

<div align="center">
  <h1>TernDrive</h1>
  <p><strong>Choose the right drive.</strong></p>
  <p>Inspect NTFS volumes, verify copies and review recovery options.<br />
  Apple silicon · macOS 27 · SwiftUI</p>
  <p>
    <a href="#two-drives-one-name">Drives</a> ·
    <a href="#using-an-ntfs-drive">NTFS</a> ·
    <a href="#inside-terndrive">Tools</a> ·
    <a href="#setup">Setup</a> ·
    <a href="#verification">Checks</a>
  </p>
</div>

> **Development source · 1.0.0 (11)**<br />
> No installer is published. The signed helper and filesystem providers still need testing on Mac hardware.

## Two drives, one name

Both USB drives in this [simulated list](App/Composition/AppSession.swift#L1266-L1270) are called
**Portable SSD**. The file you need is on **Archive**.

| Device | Volume | Mount |
| :--- | :--- | :--- |
| Fixture A<br>1 TB | **Archive**<br>NTFS | Read-only |
| Fixture B<br>500 GB | **Travel**<br>exFAT | Not mounted |

Choose **Fixture A**. Finder can copy the file to your Mac while Archive stays read-only.
The [selection test](Tests/AppUITests/MacNTFSUITests.swift#L1890-L1901) checks that choosing Fixture B
shows Travel and keeps Archive’s path out of view.

## Using an NTFS drive

In **External Devices**, compare the device locator and capacity, then select
the volume. If you only need files from a readable drive, leave its mount as it is.

**Inspect the format.** On an eligible partition, you can read the NTFS
boot sector. In the [sample partition](Packages/MacNTFSCore/Tests/DiskDiscoveryTests/NTFSBootSectorProbeTests.swift#L47-L61),
eight 512-byte sectors make one 4 KiB cluster. Each file record is 1 KiB.
These sizes describe the layout. The check leaves write access unchanged
and cannot establish drive health.

**Write to an existing drive.** Open **Existing Volumes**. The authenticated helper checks the drive, NTFS-3G and macFUSE. Switching from a read-only mount requires a normal unmount. In-app copying requires separate qualification of the exact provider build and a current destination check. TernDrive’s NTFS features are free. macFUSE has its own terms.

> [!WARNING]
> **Confirming a whole-drive format in Disk Operations erases the drive.** To keep its contents, use Existing Volumes.

## Inside TernDrive

Start with the physical device, then inspect the selected volume.
Check which actions are available, confirm the exact target and verify the result.
If the drive changes, TernDrive checks the selection again.

<picture>
  <source media="(max-width: 820px)" srcset="docs/assets/workflow-narrow.svg" />
  <img src="docs/assets/workflow-wide.svg" width="100%" alt="TernDrive workflow. Identify the device and mount, inspect protection, review the operation and verify the result." />
</picture>
<p align="center"><sub>Illustrated workflow · <a href="docs/privileged-operations.md">When the helper is needed</a></sub></p>

| Workspace | Features in development |
| --- | --- |
| [Devices](App/Features/Devices/) | Inspect NTFS, FAT and exFAT metadata. Follow APFS volumes back to their physical stores and see which targets are protected. |
| [Transfers](App/Features/Transfers/) and [backups](App/Features/Backups/) | Check Windows filenames, verify copies and keep earlier backup versions. Review partial results before resuming. |
| [Drive Health](App/Features/DriveHealth/) and [Storage Analysis](App/Features/StorageAnalysis/) | Read SMART warnings, find large folders and compare possible duplicates byte by byte. |
| [Recover Files](App/Features/Recovery/) | Inspect a detached image, preview recovered candidates and review partition tables on a disposable image copy. |
| [Bootable USB](docs/bootable-usb.md) | Inspect ISO and El Torito records, review media layouts and prepare Windows setup options. Bootability needs a firmware test. |

Read the [filesystem matrix](docs/filesystem-support.md) for Linux read-only providers, BitLocker and native Mac formats. Recognition, mounting and copying have separate checks. The [privilege model](docs/privileged-operations.md) explains which operations belong to the helper.

## Setup

Open [MacNTFS.xcodeproj](MacNTFS.xcodeproj/project.pbxproj) on an Apple Silicon Mac with Xcode 27 and the matching SDK. The app uses Swift 6 with complete concurrency checking. The app and helper schemes retain the names `Mac NTFS` and `MacNTFSHelper`. Start with the [fixture build and launch guide](docs/cloud-fixture-validation.md#repeat-on-an-authorized-mac).

**Preview Finder setup** from the checkout without installing anything.

```sh
./Install-TernDrive.command --help
./Install-TernDrive.command --dry-run
./Install-TernDrive.command \
  --ad-hoc --dry-run
```

The ad hoc path is for discovery only. Creating a personal signed package requires an existing protected installation for the Finder alias. [Clean first install and first launch](docs/validation-plan.md#installation-and-release-checklist) remain unverified. Read [personal setup](docs/cloud-fixture-validation.md#personal-setup-and-local-release-preparation) before using the launcher.

## Verification

**Portable checks.** The [Linux review](docs/cloud-fixture-validation.md) recorded
**657 passes** with no failures or skips. It covered 492 core, 27 installer,
106 app-model, 29 update-contract and 3 bundle-metadata checks. Finder help
and both dry-run plans passed. The review also checked Apple-target Swift
syntax and the Xcode project graph.

**Still needs a Mac.** Build the current app and helper. Check both window
sizes, signed setup, helper authentication, APFS topology and NTFS access
on the intended macOS build. See the [roadmap](#roadmap).

<details>
<summary><strong>What did the earlier Mac interface tests show?</strong></summary>

On [27 September 2026](docs/evidence/ui.md#discovery-responsiveness-follow-up--27-september),
an earlier macOS 27.2 build passed 38 interface tests using simulated devices.
They covered discovery in the window and menu bar, selection between identically
named drives and keyboard navigation. These tests left physical drives untouched.
The signed helper still needs testing on hardware.

</details>

<details>
<summary><strong>Run the read-only checks on Linux</strong></summary>

Use Swift 6.2 or newer and Python 3. The runner uses synthetic data, isolated build paths and a fresh report directory. Keep devices, mounted volumes and personal images out of the tests.

```sh
results="$(mktemp -d)"
python3 -IB scripts/test_fixtures.py \
  --native-read-only --jobs 3 \
  --report-dir "$results/fixtures"
cat "$results/fixtures/summary.json"
```

The [fixture report](docs/cloud-fixture-validation.md) explains the selection and limits. The [imported review](docs/IMPORT_PROVENANCE.md) separately recorded 606 passes and one Mac-only skip in the broader offline suite.

</details>

<details>
<summary><strong>Check release readiness</strong></summary>

```sh
python3 -IB scripts/release_preflight.py
```

**Update checks are disabled in this source build.** The [app](Configuration/App-Info.plist) has no release public key and the [historical feed](appcast.xml) has no verified signature. The app, installer, feed and Cask target [macOS 27](Configuration/Base.xcconfig). Preflight exits 1 until the owner supplies genuine signing inputs and regenerates the feed. See the [release checklist](docs/validation-plan.md#installation-and-release-checklist) for the separate channel, signing and Mac qualification gates.

</details>

## Roadmap

1. **Portable checks** · Make uncertainty visible when a drive disconnects or a mount changes. Check refresh, cancellation and safe-removal messages against simulated events.
2. **Native acceptance** · Verify the app, signed helper and provider combinations on the intended Mac. Keep owned-image tests separate from physical media checks.
3. **Installation** · Verify first setup, upgrade, removal and signed update metadata against the [validation plan](docs/validation-plan.md).

[Current tasks](docs/execution-tracker.md) · [Implementation roadmap](docs/implementation-roadmap.md) · [Contributor guide](AGENTS.md)

---

<p align="center">
  <a href="App/">App</a> &nbsp;·&nbsp;
  <a href="Packages/MacNTFSCore/">Swift core</a> &nbsp;·&nbsp;
  <a href="Helper/">Helper</a> &nbsp;·&nbsp;
  <a href="LocalSetup/">Local setup</a> &nbsp;·&nbsp;
  <a href="Tests/">Tests</a> &nbsp;·&nbsp;
  <a href="scripts/">Scripts</a> &nbsp;·&nbsp;
  <a href="docs/branding.md">Branding</a> &nbsp;·&nbsp;
  <a href="App/Resources/Branding/TernDrive-icon-master.png">App icon</a>
</p>
