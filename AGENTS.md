# TernDrive contributor guide

TernDrive is a free, native Mac drive utility. Keep NTFS access free. Show the difference between recognizing a filesystem, inspecting it, observing a mount and qualifying an operation.

## Start here

1. Use private `T-J-X/TernDrive` on `main` as the source of truth. Check branch and review refs before starting and before handing off. Preserve signed history, existing fixes and uncommitted work. Work from an isolated checkout with one integration owner.
2. Read the [current task board](docs/execution-tracker.md), [skills index](skills.md) and [filesystem support matrix](docs/filesystem-support.md). Read [native Mac acceptance](docs/cloud-fixture-validation.md#repeat-on-an-authorized-mac) for the current physical-host queue. The [October handover](handover.md), [original master prompt](MASTER_PROMPT.md) and [starter prompt](STARTER_PROMPT.md) are historical only.
3. Check [build settings](Configuration/Base.xcconfig) and the package manifests. This source targets macOS 27 on Apple Silicon, Swift 6 language mode and complete strict concurrency. The package manifests require Swift tools 6.2 or later. Keep version and build numbers in the project settings.
4. Follow the [ownership map](docs/implementation-roadmap.md#parallel-ownership). Assign distinct files and tests. Agree on changes to shared domain types, XPC contracts, AppSession, strings and the Xcode project before editing. Have an independent reviewer check changes to identity, privilege and data integrity.

## Safety boundaries

- Keep automated review on simulated observations, in-memory buffers and injected operations. Never target an attached device, personal image, existing output directory or mounted volume. Do not run as root, install a helper, change storage settings, mount, unmount, eject, format or benchmark media. Owned-image and device qualification have separate approval and evidence requirements.
- Views are ordinary-user SwiftUI/AppKit clients. Isolate observable state on the main actor. Move blocking I/O, subprocesses and hashing off it. Keep domain values immutable and `Sendable`. Do not mask races with unsafe annotations.
- Preserve the helper's authenticated, bounded, versioned XPC operations and executable allowlist. Never add shell interpolation, arbitrary paths or privileged file copying. Require a current helper attachment, generation, scope, independent topology and protection checks before an operation. Recheck bindings after asynchronous work.
- Preserve the reviewed Darwin NTFS adapter’s literal `/dev/fd/3` operand, validated block-device FUSE classification and `dup(3)` after dropping privileges. Deny writes on dirty, hibernated, encrypted or TxF-uncertain volumes. Keep `norecover`, `native_xattr`, `streams_interface=openxattr` and `windows_names`. Never force recovery or remove the hibernation file.
- Treat detached image parsing, recovery, transfer and repair as separate operations. Evidence about bytes grants no path, mount, repair or publication authority. Check bounds, identity, cancellation and partial results with synthetic fixtures.

## Interface

Read both UI skills in [skills.md](skills.md). Reuse the [shared design system](App/Shared/DesignSystem/TernDriveDesignSystem.swift) for glass surfaces, continuous corners, light borders, soft shadows, hero cards, badges, adaptive grids and collapsed technical details. Keep the unified toolbar, TernDrive navigation titles, single-line sidebar rows, middle truncation, compact pills, 4 pt capacity bar and 28–36 pt status strip. Keep fixture controls and helper setup in collapsible sheets. Preserve `workspace.fixture.*` accessibility identifiers. Check both 880 × 600 and 1100 × 740 on a Mac.

## Verify and hand off

Run the [read-only fixture command](docs/cloud-fixture-validation.md#run-isolated-linux-checks) and `git diff --cached --check`. Record exact commands, failures, skipped tests and native gates. No fixtures establish real device support. Keep reports, build caches, private configuration and credentials out of Git.

For an owner-signed handoff, record the verified parent commit and tree, candidate tree, full-index source-only patch, SHA-256 and replay evidence. Target `review/terndrive-native-filesystems` for this work. Reconcile a changed parent before signing. Keep the owner's GPG key local. No unsigned owner commits, force pushes, automatic merges, installation, publication or release actions.
