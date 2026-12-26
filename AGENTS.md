# TernDrive — Instructions for Agents and Contributors (`v1.1.0` Master Baseline)

## 1. Project Identity, Workspace & Current State

**TernDrive** is a flagship native Swift macOS storage & NTFS workstation (`v1.1.0`, Build 12 baseline).
- **Canonical Working Directory**: `/Users/terry/Documents/TernDrive`
- **Target Platform**: macOS 27 (`arm64` Apple Silicon first), Xcode 27, Swift 6.4 language mode with complete strict concurrency checking.
- **Distribution Model**: Local Personal Workstation (Zero Apple Developer ID, No Mac App Store Dependency, Ad-hoc / Personal Signing + Gatekeeper quarantine stripping).
- **Core Capabilities**:
  - Format eligible external HDDs, SSDs, USB flash drives, and SD cards as **NTFS**, **APFS**, **exFAT**, **FAT32**, or **HFS+**.
  - Mount supported filesystems including **NTFS** (read-write via reviewed Darwin descriptor adapter with NTFS-3G + macFUSE; read-only via clean-room native Swift MFT inspection), **Linux ext2/ext3/ext4 & Btrfs** (read-only), and **BitLocker** volumes (read-only unlocked access).
  - High-integrity user-context file transfers with Windows-name preflight (`windows_names`), conflict resolution, and byte-level SHA-256 verification.
  - Drive Health & SMART telemetry + non-destructive direct unbuffered read/write benchmarking (`StorageBenchmarkEngine`).
  - In-process Disk Recovery & Parallel File Carving (`ParallelFileCarver`, 0 external `photorec` subprocesses) + MBR/GPT Backup Partition Table Doctor (`PartitionDoctor`, live CRC32 + 1-click in-place repair).
  - Bootable USB Studio (`MultiBootMediaEngine` & `ISO9660Parser`, 0 external `7zz` subprocesses) for Windows 11 (UEFI >4 GiB WIM splitting + unattended provisioning) and Linux hybrid ISOs.
  - Visual Storage Analyzer with proportional directory/file capacity breakdown.
  - Complete zero-Developer-ID deployment: double-clickable `Install-TernDrive.command`, `scripts/install-local.sh`, signed `.pkg` installer, styled `.dmg` disk image, Homebrew Cask (`Casks/terndrive.rb`), and Sparkle EdDSA update stream (`appcast.xml`).

### Seven Reverse-Engineered Native Swift Subsystems (`Packages/MacNTFSCore`)
Seven clean-room native Swift 6 subsystems are implemented and verified across 43 test suites (575 tests passed, 0 failures) in `Packages/MacNTFSCore`:
1. **`NTFSBootSectorProbe`** (`DiskDomain/NTFSBootSectorProbe.swift`): Zero-dependency binary parser for the 512-byte NTFS BIOS Parameter Block (`"NTFS    "` OEM ID, bytes/sector, sectors/cluster, MFT `$MFT` & `$MFTMirr` cluster offsets, total volume bytes, volume serial).
2. **`SwiftNTFSEngine`** (`FilesystemProviders/SwiftNTFSEngine.swift`): Clean-room native Swift NTFS MFT Record `0..N` reader (`FILE` magic, USA fixup array validation, `$STANDARD_INFORMATION` `0x10`, `$FILE_NAME` `0x30`, `$VOLUME_NAME` `0x60`, `$VOLUME_INFORMATION` `0x70` dirty/chkdsk flags, `$DATA` `0x80` resident & non-resident data-run decoder).
3. **`ParallelFileCarver`** (`RecoveryKit/ParallelFileCarver.swift`): Pure Swift lock-free parallel signature carver with 4 MiB streaming `pread` block reader, 64 KiB boundary overlap, offset deduplication, and `TaskGroup` multi-core concurrency for `JPEG`, `PNG`, `PDF`, `ZIP/DOCX/XLSX`, `MP4/MOV` (with 64-bit `largesize` atom parsing), and `SQLite`. Completely eliminates external `photorec`.
4. **`PartitionDoctor`** (`RecoveryKit/PartitionDoctor.swift`): Native Protective/Hybrid/Legacy MBR (`0x55AA`, UEFI 2.10 multi-`0xEE` corruption check), Primary GPT (LBA 1), and Backup GPT (LBA $N-1$) header & 16 KiB entry array inspector with IEEE 802.3 CRC32 verification, dynamic sector calculation, and atomic 1-click in-place repair (`repairPrimaryFromBackup` & `repairBackupFromPrimary`).
5. **`ISO9660Parser`** (`BootMediaKit/ISO9660Parser.swift`): Clean-room ECMA-119 Primary Volume Descriptor (`CD001`), Supplementary Volume Descriptor (Joliet UTF-16BE decoding), El Torito multi-platform boot catalog (UEFI vs. BIOS load LBAs), and Sector 0 isohybrid MBR inspector. Completely eliminates external `7zz`.
6. **`StorageBenchmarkEngine`** (`DriveHealth/StorageBenchmarkEngine.swift`): Direct unbuffered hardware throughput benchmarker bypassing macOS Unified Buffer Cache via Darwin `fcntl(fd, F_NOCACHE, 1)` and 4096-byte aligned 1 MiB chunk buffers (`posix_memalign`). Non-destructive raw block reads; ephemeral isolated scratch writes.
7. **`MultiBootMediaEngine`** (`BootMediaKit/MultiBootMediaEngine.swift`): Native boot catalog inspector, Windows 11 `install.wim` >4 GiB FAT32 split calculator (3,800 MiB `.swm` shards), and unattended `autounattend.xml` / `cloud-init` generator.

---

## 2. Liquid Glass Design System & Zero-Clipping Mandate

TernDrive must look and feel like a **Flagship Apple Silicon Hardware Dashboard with Liquid Glassmorphism**, never a generic SwiftUI form utility or a wall of grey prose. Read and activate [`.agents/skills/terndrive-ui-design-system/SKILL.md`](.agents/skills/terndrive-ui-design-system/SKILL.md) and [`.agents/skills/terndrive-product-polish/SKILL.md`](.agents/skills/terndrive-product-polish/SKILL.md) for all UI work.

1. **Liquid Glassmorphism Card Hierarchy**:
   - Use `GlassSurfaceCard`, `BentoCard`, `HeroDriveHeaderCard`, `SegmentedCapacityBar`, `StatusBadgePill`, and `FilesystemBadgeView` from `App/Shared/DesignSystem/TernDriveDesignSystem.swift`.
   - **Glass Foundation**: Always use `.ultraThinMaterial` backdrops inside continuous squircle shapes (`RoundedRectangle(cornerRadius: ..., style: .continuous)`).
   - **Specular Highlight Gradient**: Add an angled light-catching border stroke:
     ```swift
     .overlay(
         RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
             .strokeBorder(
                 LinearGradient(
                     colors: [Color.white.opacity(0.40), Color.white.opacity(0.12), Color.clear, Color.white.opacity(0.10)],
                     startPoint: .topLeading,
                     endPoint: .bottomTrailing
                 ),
                 lineWidth: 1
             )
     )
     ```
   - **Ambient Depth**: Soft, multi-layered ambient shadows (`.shadow(color: Color.black.opacity(0.06...0.08), radius: 8...12, y: 3...4)`).
   - **Adaptive Multi-Column Bento Grids**: Use `LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 540), spacing: 16)], spacing: 16)` so cards utilize horizontal space cleanly.
   - Collapse technical details inside `TechnicalTelemetryDisclosure` (`DisclosureGroup`).
2. **Zero-Clipping Window, Sidebar & Status Bar Geometry**:
   - Preserve `.windowToolbarStyle(.unified)` and `minWidth: 880, minHeight: 600` (`defaultSize(width: 1100, height: 740)`).
   - Attach `.navigationTitle("TernDrive")` to sidebar and detail panes so macOS window controls never clip.
   - Sidebar drive rows must use `.lineLimit(1)`, `.truncationMode(.middle)`, compact filesystem/status pills, and a `4pt` capacity micro-bar.
   - Keep the bottom status bar (`WorkspaceStatus`) a sleek `28pt`–`36pt` single-line strip. Keep `--ui-test-fixture` controls and helper re-registration inside collapsible sheets while preserving all `workspace.fixture.*` accessibility identifiers.

---

## 3. Zero-Developer-ID Local Installation & Release Pipeline

Read and activate [`.agents/skills/terndrive-release-packaging/SKILL.md`](.agents/skills/terndrive-release-packaging/SKILL.md) when modifying installers, signing, Cask formulas, or helper deployment.

1. **Zero-Developer-ID Local Installation**:
   - `Install-TernDrive.command`: Double-clickable root setup script in Finder with execute permissions (`chmod +x`).
   - `scripts/install-local.sh`: Builds ad-hoc or with personal certificate (`7294EFC385DC50FEABBD01A0253D99339B167F76`), strips Gatekeeper quarantine (`/usr/bin/xattr -cr "$APP_BUNDLE"`), stages `/Applications/TernDrive.app`, installs helper to `/Library/PrivilegedHelperTools` (`0755 root:wheel`), installs daemon plist to `/Library/LaunchDaemons` (`0644 root:wheel`), and bootstraps via `launchctl bootstrap system`.
   - In-app `HelperDiagnosticsSheet` provides 1-click clipboard copying of the setup command if helper re-registration is needed.
2. **Dual Artifact Release (`.pkg` + `.dmg`)**:
   - Every release produces both `TernDrive-<version>.pkg` (for protected installation) and `TernDrive-<version>.dmg` (styled disk image), accompanied by `TernDrive-<version>.sha256`.
3. **Homebrew Cask (`Casks/terndrive.rb`) & Sparkle Stream (`appcast.xml`)**:
   - Maintained in lockstep with `MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`, and the release artifact SHA-256.

---

## 4. Architecture & Disk-Safety Invariants (Non-Negotiable)

1. **Physical Drive Protection**:
   - **NEVER format, partition, unmount, or write to any physical external drive attached to the host** (such as `/Volumes/1 Tussy`, the user's Lexar USB, or any internal/system disk) during automated testing or agent execution.
   - All automated tests must use `--ui-test-fixture`, fake disk graphs, or self-contained temporary disk image fixtures.
2. **Strict Separation of Privilege**:
   - SwiftUI/AppKit GUI runs as the signed-in user (`@MainActor @Observable` view models). Views never invoke raw disk tools directly.
   - Pure domain values/policies (`Packages/MacNTFSCore`) are immutable `Sendable` types independent of UI and privilege.
   - The `ServiceManagement` helper (`MacNTFSHelper`) exposes bounded, versioned, typed operations over authenticated XPC (`NSXPCConnection.setCodeSigningRequirement(_:)`). Root file copying, shell interpolation, and arbitrary executable paths are forbidden.
3. **Device Identity & Admission**:
   - Bind operations to a current helper-issued attachment/generation plus independently discovered topology.
   - Deny NTFS writing on dirty, hibernated, TxF-uncertain, or encrypted volumes (`norecover` + `native_xattr,streams_interface=openxattr,windows_names`). Never run `ntfsfix` or `remove_hiberfile` to force writable mounts.
   - Preserve the reviewed Darwin descriptor adapter (`/dev/fd/3` literal operand, Darwin FUSE block classification, and `dup(3)` after root-to-user drop).

---

## 5. Multi-Agent Teamwork Coordination

When running with **Teamwork** (`/teamwork-preview`), divide ownership cleanly across workstreams:

1. **Workstream 1 — UI Design System & Hero Dashboard**:
   - Owns `App/Shared/DesignSystem/TernDriveDesignSystem.swift`, `App/Features/Devices/WorkspaceView.swift`, `App/Features/Devices/DeviceDetailView.swift`, and `App/Features/HelperOperations/HelperOperationsView.swift`.
2. **Workstream 2 — Feature Views & Sheet Polish**:
   - Owns `App/Features/Health/DriveHealthView.swift`, `App/Features/Transfers/TransferView.swift`, `App/Features/Recovery/DiskRecoveryView.swift`, `App/Features/BootableUSB/BootableUSBView.swift`, `App/Features/StorageAnalyzer/StorageAnalyzerView.swift`, `App/Features/Activity/ActivityView.swift`, and `App/Features/Format/FormatReviewView.swift`.
3. **Workstream 3 — Packaging, Local Installer & Release Pipeline**:
   - Owns `scripts/install-local.sh`, `Install-TernDrive.command`, `scripts/build-pkg.sh`, `scripts/package-release.sh`, `scripts/publish-update.sh`, `Casks/terndrive.rb`, `appcast.xml`, `App/Services/UpdaterService.swift`, and `Configuration/Base.xcconfig`.
4. **Workstream 4 — Verification, Safety & Test QA**:
   - Runs `swift test --package-path Packages/MacNTFSCore` (must pass 100% of suites) and isolated builds (`-derivedDataPath .local/DerivedData-<workstream>`).
