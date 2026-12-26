<div align="center">
  <img src="App/Resources/Branding/TernDrive-icon-master.png" width="128" alt="TernDrive original teal app icon">
  <h1>TernDrive</h1>
  <p><strong>Native drive management, recovery and storage tools for macOS.</strong></p>
  <p>SwiftUI · Swift 6 · Apple Silicon · macOS 27.0</p>
  <p><a href="docs/filesystem-support.md">Filesystem support</a> · <a href="docs/cloud-fixture-validation.md">Build & validation</a> · <a href="docs/implementation-roadmap.md">Roadmap</a></p>
</div>

> **Private development / review candidate — 1.0.0 (build 11).** The latest recovered source is reviewed, not released. Current native macOS qualification, signed setup, and update verification remain open.

## A native approach to storage

TernDrive brings drive discovery and inspection, filesystem-specific workflows, storage utilities and recovery into one native SwiftUI workspace. Device identity and eligibility decisions are shared across app, providers and helper code rather than relying on generic filesystem access.

| Workspace | Source capabilities |
|---|---|
| Devices & filesystems | Native discovery, mount identity and protection policy; NTFS, exFAT, FAT and Linux filesystem provider work, with capabilities gated by qualification |
| Drive Health & storage | Health/eligibility views, storage analysis and reviewed benchmark workflows |
| Transfers & backups | User-context copying, collision-safe publication, optional verification and operation receipts |
| Recovery | Bounded carving, partial-result receipts, gallery previews and reviewed repair of disposable regular-file images |
| Bootable USB | ISO/El Torito inspection, checked image/layout preparation and unattended Windows configuration |
| macOS integration | SwiftUI desktop and menu-bar entry points, original app-icon variants, authenticated helper and personally signed installer/update work |

A checked structure is not proof of bootability or media integrity. Real external drives, unsupported providers and privileged operations require explicit qualification; internal and ambiguous targets remain protected. Consult the [filesystem matrix](docs/filesystem-support.md), [privilege model](docs/privileged-operations.md) and [validation plan](docs/validation-plan.md).

## A review-first workflow

<p align="center">
  <picture>
    <source media="(max-width: 820px)" srcset="docs/assets/workflow-narrow.svg">
    <img src="docs/assets/workflow-wide.svg" alt="TernDrive review-first workflow diagram" width="100%">
  </picture>
</p>

<sub>Conceptual workflow diagram, not an application screenshot.</sub>

## Checkout and build

The project targets macOS 27.0 on Apple Silicon, Swift 6 and strict concurrency. Open the checked-in [MacNTFS.xcodeproj](MacNTFS.xcodeproj/project.pbxproj) with a compatible native Xcode/SDK; the schemes retain the historical `Mac NTFS` and `MacNTFSHelper` names.

For non-destructive review on Linux with Swift 6.2+ and Python 3, run:

```sh
results="$(mktemp -d)"
python3 -IB scripts/test_fixtures.py --jobs 3 --report-dir "$results/fixtures"
cat "$results/fixtures/summary.json"
python3 -IB scripts/release_preflight.py     # currently expected to report release blockers
```

The Finder entry point can be inspected without installing:

```sh
./Install-TernDrive.command --help
./Install-TernDrive.command --dry-run
./Install-TernDrive.command --ad-hoc --dry-run
```

Do not aim fixtures or setup checks at a personal image, physical device, mounted volume or existing recovery directory. Native builds, actual helper registration, media actions, performance measurements and signed installation require a separately authorized Mac review. See the [native follow-up guide](docs/cloud-fixture-validation.md#repeat-on-an-authorized-mac).

## Validation snapshot

| Exact reviewed candidate | Result |
|---|---|
| Portable Swift/Python fixtures (Linux) | **606 passed · 0 failed · 1 Mac-only skip** |
| Finder launcher plan checks | Help and both dry-run modes passed |
| Source / Xcode project review | Apple-target syntax parsing and project graph checks completed; not a native typecheck |
| Release preflight | **Blocked**: valid Sparkle key/signature and matching macOS minimum required |
| Native acceptance | Physical media, protected installation/upgrade, provider and UI qualification still open |

The [fixture report](docs/cloud-fixture-validation.md) distinguishes measured results from future tests. Earlier installed versions in the [execution tracker](docs/execution-tracker.md) are historical and do not qualify build 11.

## Repository guide

- [App](App/) • native SwiftUI presentation and workflows.
- [MacNTFSCore](Packages/MacNTFSCore/) • filesystem policy, discovery, providers, recovery, transfers and helper-facing models.
- [LocalSetup](LocalSetup/) • native setup, helper and provider qualification.
- [Tests](Tests/) • app, UI and provider fixture coverage.
- [Scripts](scripts/) • isolated validation, release preflight and packaging.
- [Branding](docs/branding.md) • original icon identity and provenance.
- [Import provenance](docs/IMPORT_PROVENANCE.md) • recovered source, exact review revisions and review boundaries.

This private source review includes no new installer or physical-drive test result. Redistribution and native release qualification remain separate from the recovered source history.
