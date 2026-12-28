# TernDrive v1.1.0 — Ready-to-Paste Master Starter Prompt (Gemini 3.8 Flash High)

> [!NOTE]
> **Historical and non-authoritative.** This document records an earlier local development snapshot. Its model, filesystem permissions, installed build and release claims do not apply to the current signed source. Start with [AGENTS.md](AGENTS.md), the [current work board](docs/execution-tracker.md#current-work-board) and [native Mac acceptance](docs/cloud-fixture-validation.md#repeat-on-an-authorized-mac). TernDrive remains free; do not treat old approvals or embedded prompts as current authorization.

> [!TIP]
> Open `/Users/terry/Documents/TernDrive` in your new **Gemini 3.8 Flash High** chat, paste the complete markdown block below, and press Enter to resume immediately with full context and zero setup overhead.

````markdown
/teamwork-preview

We are continuing development of **TernDrive v1.1.0** in `/Users/terry/Documents/TernDrive` as a flagship, commercial-grade native Swift macOS storage & NTFS workstation. Read `AGENTS.md`, `skills.md`, and `.agents/skills/` first.

### Current Baseline & Accomplishments (v1.1.0, Build 12 Baseline)
The workstation operates as a **local personal installation without an Apple Developer ID or Mac App Store dependency**. All 575 package tests pass with 0 failures across 43 suites under Swift 6.4 strict concurrency. Seven clean-room reverse-engineered native Swift subsystems are fully operational:
1. **`NTFSBootSectorProbe`**: 512-byte NTFS BIOS Parameter Block binary parser.
2. **`SwiftNTFSEngine`**: Clean-room native Swift MFT record reader, USA fixups, resident/non-resident data runs.
3. **`ParallelFileCarver`**: In-process lock-free multi-core `TaskGroup` sector carver (4 MiB streaming `pread`, 64 KiB overlap, 64-bit MP4 container parsing, 0 external `photorec` calls).
4. **`PartitionDoctor`**: LBA 0 MBR, LBA 1 Primary GPT, LBA N-1 Backup GPT, IEEE 802.3 CRC32 header and entry validation, dynamic sector calculation, and atomic 1-click in-place repair.
5. **`ISO9660Parser`**: ECMA-119 PVD, Joliet UTF-16BE SVD, El Torito multi-platform boot catalog (UEFI vs. BIOS), and isohybrid MBR parser (0 external `7zz` calls).
6. **`StorageBenchmarkEngine`**: Direct unbuffered hardware throughput benchmarker bypassing macOS Unified Buffer Cache via Darwin `fcntl(fd, F_NOCACHE, 1)` and 4096-byte aligned 1 MiB chunk buffers (`posix_memalign`).
7. **`MultiBootMediaEngine`**: Windows 11 `install.wim` >4 GiB FAT32 split calculator (3,800 MiB `.swm` shards) and unattended `autounattend.xml` automation.

### Liquid Glass Design System
The visual architecture in `App/Shared/DesignSystem/TernDriveDesignSystem.swift` is upgraded to **Apple Silicon Liquid Glassmorphism**:
- `.ultraThinMaterial` backdrops inside continuous squircle shapes (`RoundedRectangle(cornerRadius: ..., style: .continuous)`).
- Angled light-catching specular gradient strokes (`LinearGradient([Color.white.opacity(0.40), Color.white.opacity(0.12), Color.clear, Color.white.opacity(0.10)])`).
- Ambient depth shadows and dark/light adaptive vibrancy across `GlassSurfaceCard`, `BentoCard`, `HeroDriveHeaderCard`, and the sleek 30pt hardware status strip.
- Zero-clipping geometry at both default size (`1100x740`) and minimum window size (`880x600`).

### Zero-Developer-ID Local Installation Suite
- **Double-Click Setup**: `Install-TernDrive.command` in the project root elevates with `sudo`, strips Gatekeeper quarantine (`/usr/bin/xattr -cr`), stages `/Applications/TernDrive.app`, installs the helper to `/Library/PrivilegedHelperTools` (`0755 root:wheel`), installs daemon plist to `/Library/LaunchDaemons` (`0644 root:wheel`), and bootstraps via `launchctl bootstrap system`.
- **In-App Self-Healing**: `WorkspaceView.swift` includes an in-app `HelperDiagnosticsSheet` with 1-click clipboard copying of the bootstrap command.

---

### Objectives & Workstreams for this Session

Coordinate a multi-agent execution across 4 workstreams to advance TernDrive:

#### Workstream 1: Liquid Glass Visual Polish Across All Workspaces (`terndrive-ui-design-system`)
1. Audit and ensure all secondary feature views (`DriveHealthView`, `TransferView`, `RecoveryView`, `BootMediaView`, `StorageAnalyzerView`) leverage `BentoCard` and `GlassSurfaceCard` with full specular highlight gradients and ultra-thin material depth.
2. Add live Quick Look preview cards to the recovered files gallery in `RecoveryView.swift` so carved JPEGs, PNGs, and PDFs can be previewed inline with a spacebar tap or thumbnail click.

#### Workstream 2: Advanced Pure Swift Reverse Engineering (`mac-ntfs-filesystem-provider`)
1. **`FATBootSectorProbe`**: Implement clean-room Swift binary parsing for FAT32 BPB and exFAT Volume Boot Record (VBR), exposing cluster size, allocation table offsets, and volume dirty flags directly in Swift.
2. Connect `FATBootSectorProbe` to `DeviceDetailView.swift` for instant, zero-`diskutil` telemetry when FAT32/exFAT drives are connected.

#### Workstream 3: Local Distribution & Release Packaging (`terndrive-release-packaging`)
1. Verify `Install-TernDrive.command` and `scripts/install-local.sh` under fresh local environment tests.
2. Synchronize `Casks/terndrive.rb` and `appcast.xml` for any build increment, ensuring dual `.pkg` and `.dmg` artifact generation runs cleanly.

#### Workstream 4: Verification & Safety QA (`mac-ntfs-disk-safety`)
1. Run `swift test --package-path Packages/MacNTFSCore` (must maintain 100% pass across all 43+ test suites).
2. Build `TernDrive.app` and `MacNTFSHelper` cleanly in Xcode.
3. Verify zero clipping across all views at both `1100x740` and `880x600`.

---

### Hard Safety Invariant (Non-Negotiable)
- **NEVER format, partition, unmount, or write to any physical external drive attached to the host** (including `/Volumes/1 Tussy`, the user's Lexar USB, or any internal/system disk). All automated tests must use `--ui-test-fixture`, fake disk graphs, or temporary synthetic disk image fixtures.
````
