<picture>
  <source media="(max-width: 640px)" srcset="docs/assets/terndrive-narrow.svg" />
  <img src="docs/assets/terndrive-wide.svg" width="100%" alt="" />
</picture>

<div align="center">
  <h1>TernDrive</h1>
  <p><strong>Free NTFS access, drive management and recovery for macOS</strong></p>
  <p>Apple Silicon · macOS 27 · Native SwiftUI</p>
  <p>
    <a href="#using-an-ntfs-drive">NTFS</a> ·
    <a href="#inside-terndrive">App</a> ·
    <a href="#setup">Setup</a> ·
    <a href="#verification">Checks</a> ·
    <a href="#roadmap">Roadmap</a>
  </p>
</div>

> [!NOTE]
> **Private development build · 1.0.0 (11)**<br />
> No installer is published for this build. Mac hardware, the signed helper and filesystem providers still need qualification.

## Using an NTFS drive

**Getting files off the drive?** If macOS mounted it read-only, open it in Finder and copy readable files to your Mac. You can leave the drive as it is.

**Want to inspect it first?** Select a volume under **External Devices**. On eligible partitions, opt in to see sector, cluster and NTFS record sizes. Reading the boot header cannot establish filesystem health or enable writing.

**Need to copy files onto it?** Open **Existing Volumes**. The authenticated helper checks the drive, NTFS-3G and macFUSE. Switching from a read-only mount requires a normal unmount. In-app copying requires separate qualification of the exact provider build and a current destination check. TernDrive’s NTFS features are free. macFUSE has its own terms.

> [!WARNING]
> **Confirming a whole-drive format in Disk Operations erases the drive.** To keep its contents, use Existing Volumes.

## Inside TernDrive

**Discover** the drive and its mounted volumes. **Inspect** the selected volume and see which actions are eligible. **Confirm** the exact target and operation, then **verify** the result. If the drive changes, TernDrive checks the selection again.

<picture>
  <source media="(max-width: 820px)" srcset="docs/assets/workflow-narrow.svg" />
  <img src="docs/assets/workflow-wide.svg" width="100%" alt="TernDrive workflow. Identify the device and mount, inspect protection, review the operation and verify the result." />
</picture>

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

| Reviewed here | Still needs a Mac |
| --- | --- |
| **657** read-only checks passed on Linux, with no failures or skips (492 core, 27 installer, 106 app-model, 29 update-contract and 3 bundle-metadata). | Build and run the app and helper, then check the UI at both supported fixture sizes. |
| Finder help and both dry-run plans passed. Apple-target Swift syntax and the Xcode project graph were checked. | Verify signed setup, helper authentication, APFS topology and NTFS access on the intended macOS build. |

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
