# Original User Request

## 2026-10-18T16:55:03Z

Finish **TernDrive v1.0.0** (Build 11) in `/Users/terry/Documents/TernDrive` as a flagship, commercial-grade native Apple Silicon macOS storage & NTFS workstation, eliminating all generic SwiftUI form styling and layout clipping, while completing the dual `.pkg` + `.dmg` installer, Homebrew Cask, and Sparkle update distribution pipeline.

Working directory: `/Users/terry/Documents/TernDrive`
Integrity mode: development

## Requirements

### R1. Design System & Hero Hardware Dashboard (`terndrive-ui-design-system`)
- Create `App/Shared/DesignSystem/TernDriveDesignSystem.swift` providing reusable components:
  - `BentoCard` and `GlassSurfaceCard` for modern Apple Silicon hardware styling.
  - `SegmentedCapacityBar` with animated multi-segment visualization (Used, Available, Reserved) and color-coded legend.
  - `StatusBadgePill` (Emerald = Mounted Read-Write, Amber = Read-Only, Blue = Busy/Transferring, Neutral = Unmounted, Red = Refused/Dirty).
  - `FilesystemBadgeView` with color-coded vector badges for `NTFS`, `APFS`, `exFAT`, `FAT32`, `HFS+`, `ext4`, `Btrfs`, and `BitLocker`.
  - `TechnicalTelemetryDisclosure` compact expandable drawer for raw UUIDs, catalog epochs, boot-sector probes, and safety diagnostics.
- Redesign `WorkspaceView.swift` and `DeviceDetailView.swift`:
  - **Zero-Clipping Window & Sidebar**: Preserve `.windowToolbarStyle(.unified)` and traffic-light clearances (`minWidth: 880, minHeight: 600`). Upgrade `DeviceSidebarRow` with custom drive artwork, single-line middle-truncated volume names, compact filesystem pills, and a 4pt capacity micro-bar.
  - **Clean 28pt Hardware Status Strip**: Remove the inline `--ui-test-fixture` debug buttons from the persistent bottom `safeAreaInset` in `WorkspaceView.swift` into a compact popover/sheet or menu item, maintaining a clean 28–36pt strip while strictly preserving all `workspace.fixture.*` accessibility identifiers required by `MacNTFSUITests`.
  - **Hero Drive Header Card**: Render a full-width hero hardware card at the top of `DeviceDetailView` featuring drive icon, model/vendor subtitle, live mount status pill, `SegmentedCapacityBar`, primary quick actions (`Mount Read-Write`, `Open in Finder`, `Copy Files`, `Format…`, `Eject`), and collapsed `TechnicalTelemetryDisclosure`.
  - **Adaptive 2-Column Bento Grid**: Replace stacked `.formStyle(.grouped)` sections and walls of grey disclaimer prose with an adaptive grid (`LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 540), spacing: 16)], spacing: 16)`) of `BentoCard` views.

### R2. Feature Views Visual Overhaul & Sheet Polish (`terndrive-product-polish`)
- Upgrade all secondary workspace views to Bento dashboard cards:
  - `DriveHealthView.swift`: Visual temperature gauge, wear-level ring, power-on hours metric card, and read/write MB/s benchmark throughput bars instead of plain text lists.
  - `TransferView.swift`: Source-to-destination card header, live byte-level SHA-256 progress bar, throughput speed pill, and collapsible conflict/rename rules disclosure.
  - `DiskRecoveryView.swift`: Sector scan progress bar, file-type signature filter pills (`JPEG`, `PDF`, `MP4`, `ZIP`, `DOCX`), and PartitionDoctor MBR/GPT backup recovery cards.
  - `BootableUSBView.swift`: Step-by-step visual wizard cards (1. ISO Inspection -> 2. Target USB Verification -> 3. Unattended/WIM Provisioning Summary).
  - `StorageAnalyzerView.swift`: Visual proportional usage bars per directory/file tree node with instant search/filter.
- Sheet clipping audit: Update `FormatReviewView.swift` and modal confirmation sheets to use scrollable body content with pinned action footers so buttons and warnings never clip at the minimum `880x600` window size.

### R3. Dual Installer (`.pkg` + `.dmg`), Homebrew Cask & Sparkle Update Stream (`terndrive-release-packaging`)
- Signed macOS Installer Package (`scripts/build-pkg.sh`):
  - Produce `TernDrive-1.0.0.pkg` via `pkgbuild` and `productbuild` (with `Distribution.xml` and `scripts/pkg/postinstall`).
  - Installs to `/Library/Application Support/TernDrive/TernDrive.app`, creates `/Applications/TernDrive.app` alias/symlink, and validates the bundled privileged helper and NTFS-3G/macFUSE runtime dependencies.
- Styled Disk Image (`scripts/package-release.sh`):
  - Produce both `TernDrive-1.0.0.dmg` and `TernDrive-1.0.0.pkg` alongside `TernDrive-1.0.0.sha256` in `.local/releases/v1.0.0/`.
  - Support both personal developer signing (`MacNTFS Personal Signing`) and unattended `--ad-hoc` fallback.
- Sparkle Auto-Update Stream & Publisher (`scripts/publish-update.sh`, `appcast.xml`, `Casks/terndrive.rb`):
  - Wire native "Check for Updates…" menu command and Settings view to `UpdaterService` (`appcast.xml` feed).
  - Implement `scripts/publish-update.sh` taking `--version 1.0.0 --build 11`, building release artifacts, computing SHA-256 and EdDSA feed signatures, updating `appcast.xml` and `Casks/terndrive.rb`, and outputting `gh release create` instructions.
  - Update `CURRENT_PROJECT_VERSION` in `Configuration/Base.xcconfig` to `11`.

### R4. Disk Safety Invariants & Verification Protocol (`mac-ntfs-disk-safety`)
- **Strict Physical Media Safety**: NEVER format, partition, unmount, or write to any physical external drive attached to the host (including `/Volumes/1 Tussy`, the user's Lexar USB, or any internal/system disk).
- All tests and verification must use `--ui-test-fixture`, fake disk graphs, or temporary disk image fixtures.

## Acceptance Criteria

### Core Subsystems & Safety
- [ ] `swift test --package-path Packages/MacNTFSCore` passes 100% of tests with 0 failures across all 12 suites (`NTFSBootSectorProbe`, `SwiftNTFSEngine`, `ParallelFileCarver`, `PartitionDoctor`, `MultiBootMediaEngine`, `DiskDomain`, `FilesystemProviders`, `RecoveryKit`, `BootMediaKit`, `TransferKit`, `HelperProtocol`, `HelperService`).
- [ ] Zero physical drives are touched or modified during builds and test executions.

### Design System & Layout
- [ ] `App/Shared/DesignSystem/TernDriveDesignSystem.swift` is created and compiles cleanly under Swift 6 strict concurrency.
- [ ] `DeviceDetailView.swift` displays the `HeroDriveHeaderCard` with quick actions and responsive Bento grid.
- [ ] `WorkspaceView.swift` bottom status bar is a compact 28–36pt strip; all fixture controls are moved to a collapsible diagnostics sheet/popover while preserving all `workspace.fixture.*` accessibility identifiers.
- [ ] App window and modal sheets (`FormatReviewView`, etc.) display zero layout or button clipping at both `1100x740` (default) and `880x600` (minimum).

### Feature Views Polish
- [ ] `DriveHealthView.swift` renders visual gauges and throughput bars.
- [ ] `TransferView.swift` renders visual progress and conflict management.
- [ ] `DiskRecoveryView.swift` renders signature filters and PartitionDoctor cards.
- [ ] `BootableUSBView.swift` renders the 3-step wizard cards.
- [ ] `StorageAnalyzerView.swift` renders proportional capacity breakdown.

### Release Packaging & Update Stream
- [ ] `Configuration/Base.xcconfig` is updated to `CURRENT_PROJECT_VERSION = 11` (`v1.0.0`).
- [ ] `scripts/build-pkg.sh` successfully generates a valid `TernDrive-1.0.0.pkg`.
- [ ] `scripts/package-release.sh` generates `TernDrive-1.0.0.pkg`, `TernDrive-1.0.0.dmg`, and `TernDrive-1.0.0.sha256`.
- [ ] `scripts/publish-update.sh --ad-hoc --version 1.0.0 --build 11` executes cleanly and updates `appcast.xml` and `Casks/terndrive.rb` with matching SHA-256 hashes.
- [ ] Sparkle "Check for Updates…" and Homebrew Cask point to consistent versioning and checksums.


## 2026-10-18T17:37:13Z

Explicit directive from the user: The product name is strictly "TernDrive" (never IPXease, PXEase, or MacNTFS in any user-facing UI, window title, menu bar item, receipt, notification, Cask formula, .pkg installer, or release artifact). Please enforce this across all workstreams and verification gates.


## 2026-10-19T15:39:50Z

Transform **TernDrive** in `/Users/terry/Documents/TernDrive` into a completely independent, clean-room native Swift macOS storage workstation, replacing external C tools with in-process Swift engines, connecting live GPT/MBR diagnosis and repair to the UI, adding pure Swift direct I/O storage benchmarking, and establishing a zero-Developer-ID local personal installation pipeline.

Working directory: `/Users/terry/Documents/TernDrive`
Integrity mode: development

## Requirements

### R1. In-Process Native Swift File Recovery (`ParallelFileCarver`)
- Wire `ParallelFileCarver.swift` directly into `RecoveryCoordinator.swift` and `RecoveryView.swift`:
  - Read sector blocks from the source descriptor in 4 MiB chunks with 64 KiB boundary overlap.
  - Carve files concurrently using background `TaskGroup` workers for `JPEG`, `PNG`, `PDF`, `MP4/MOV`, `ZIP/DOCX`, and `SQLite`.
  - Stream live carving progress and candidate counts directly to the UI without `posix_spawn` or external PhotoRec dependencies.
  - Reconstruct and write carved candidate files to the user's selected destination folder.

### R2. Interactive PartitionDoctor Diagnostic & 1-Click GPT Repair
- Wire `PartitionDoctor.swift` directly into `RecoveryView.swift` and `DeviceDetailView.swift`:
  - Dynamically analyze LBA 0 (MBR), LBA 1 (Primary GPT), and LBA `N-1` (Backup GPT) when a drive or image is selected.
  - Validate and display live CRC32 integrity, partition count, and table synchronization state.
  - Provide an interactive 1-click action to repair a damaged primary header from the backup table (or rebuild the backup table from the primary header).

### R3. Native Swift ISO9660 & El Torito Boot Catalog Parser
- Connect `ISO9660Parser.swift` in `Packages/MacNTFSCore/Sources/BootMediaKit`:
  - Parse System Area, Primary Volume Descriptor (`CD001`), Supplementary Volume Descriptor (Joliet), and Boot Record (`EL TORITO SPECIFICATION`).
  - Read validation and initial default boot entries to identify UEFI/BIOS boot catalog entries without shelling out to `7zz`.
  - Connect `ISO9660Parser` to `BootMediaView.swift` and `BootMediaModel.swift` for instant, zero-subprocess ISO inspection.

### R4. Direct I/O Pure Swift Storage Benchmark Engine
- Implement `StorageBenchmarkEngine` in `Packages/MacNTFSCore/Sources/DriveHealth`:
  - Pure Swift sequential read/write benchmarking using POSIX `open`, `fcntl(fd, F_NOCACHE, 1)` to bypass the unified macOS buffer cache, and aligned 1 MiB chunk buffers via `posix_memalign`.
  - Wire live read/write MB/s results into `DriveHealthView.swift`.
  - Ensure zero risk of data loss: read benchmarks operate on raw block devices non-destructively; write benchmarks operate on temporary files on mounted volumes.

### R5. Zero-Developer-ID Local Installation & Helper Setup
- Create a complete local personal deployment pipeline that operates without an Apple Developer ID or App Store:
  - Create `scripts/install-local.sh`: Builds ad-hoc or with personal certificate (`7294EFC385DC50FEABBD01A0253D99339B167F76`), strips Gatekeeper quarantine (`xattr -cr`), stages `/Applications/TernDrive.app`, installs the helper into `/Library/PrivilegedHelperTools` and `/Library/LaunchDaemons` with root ownership, and bootstraps the daemon via `launchctl bootstrap system`.
  - Create double-clickable `Install-TernDrive.command` in the project root for 1-click terminal setup.
  - Add an in-app fallback dialog/diagnostics drawer in `WorkspaceView.swift` providing 1-click command copying if the privileged helper ever needs re-registration.

### R6. Non-Negotiable Disk Safety Invariant
- NEVER format, partition, unmount, or write to any physical external drive attached to the host (including `/Volumes/1 Tussy`, the user's Lexar USB, or any internal system disk). All automated tests must use synthetic memory buffers or temporary disk image fixtures.

## Acceptance Criteria

### Core Subsystems & In-Process Carving
- [ ] `swift test --package-path Packages/MacNTFSCore` passes 100% of suites with 0 failures under Swift 6.4 strict concurrency.
- [ ] `RecoveryCoordinator` executes file carving completely in pure Swift using `ParallelFileCarver` without spawning external `photorec`.
- [ ] Carved candidate files are accurately written into the destination folder with proper extensions.

### PartitionDoctor Live Repair
- [ ] `PartitionDoctorCard` in `RecoveryView.swift` dynamically displays real Primary/Backup GPT status and CRC32 validity.
- [ ] 1-Click repair successfully restores a corrupted primary GPT from the backup table on test image fixtures.

### Native ISO9660 Parser & Storage Benchmarks
- [ ] `ISO9660Parser` parses ISO volume labels and El Torito boot catalogs in pure Swift.
- [ ] ISO inspection in `BootMediaView.swift` completes without calling `7zz`.
- [ ] Storage benchmarks measure direct unbuffered I/O throughput in pure Swift.

### Local Personal Deployment
- [ ] `scripts/install-local.sh` and `Install-TernDrive.command` build, strip quarantine, install to `/Applications/TernDrive.app`, and bootstrap the privileged helper.
- [ ] The app launches cleanly from `/Applications/TernDrive.app` without Gatekeeper warnings.
- [ ] Privileged helper communicates over authenticated XPC.


## 2026-10-20T03:19:24Z

We are continuing development of **TernDrive v1.1.0 / v1.2.0** in `/Users/terry/Documents/TernDrive` as a flagship, commercial-grade native Swift macOS storage & NTFS workstation with Liquid Glassmorphism and expanded clean-room reverse engineering.

Working directory: `/Users/terry/Documents/TernDrive`
Integrity mode: development

## Requirements

### R1. Liquid Glass Visual Polish Across All Workspaces (`terndrive-ui-design-system`)
- Ensure all secondary workspace views ([`DriveHealthView.swift`](file:///Users/terry/Documents/TernDrive/App/Features/Health/DriveHealthView.swift), [`TransferView.swift`](file:///Users/terry/Documents/TernDrive/App/Features/Transfers/TransferView.swift), [`RecoveryView.swift`](file:///Users/terry/Documents/TernDrive/App/Features/Recovery/RecoveryView.swift), [`BootMediaView.swift`](file:///Users/terry/Documents/TernDrive/App/Features/BootableUSB/BootMediaView.swift), [`StorageAnalyzerView.swift`](file:///Users/terry/Documents/TernDrive/App/Features/StorageAnalyzer/StorageAnalyzerView.swift)) leverage [`BentoCard`](file:///Users/terry/Documents/TernDrive/App/Shared/DesignSystem/TernDriveDesignSystem.swift#L240) and [`GlassSurfaceCard`](file:///Users/terry/Documents/TernDrive/App/Shared/DesignSystem/TernDriveDesignSystem.swift#L217) with full specular highlight gradient borders and `.ultraThinMaterial` depth.
- Add live Quick Look preview cards to the recovered files gallery in [`RecoveryView.swift`](file:///Users/terry/Documents/TernDrive/App/Features/Recovery/RecoveryView.swift) so carved JPEGs, PNGs, and PDFs can be previewed inline with a spacebar tap or thumbnail click.

### R2. Advanced Pure Swift Reverse Engineering: `FATBootSectorProbe` (`mac-ntfs-filesystem-provider`)
- Implement `FATBootSectorProbe.swift` in `Packages/MacNTFSCore/Sources/DiskDomain`:
  - Pure Swift binary parser for **FAT32 BIOS Parameter Block (BPB)**: bytes per sector, sectors per cluster, reserved sectors, FAT copies, root cluster, volume label, and filesystem type string.
  - Pure Swift binary parser for **exFAT Volume Boot Record (VBR)**: sector shift ($2^N$), cluster shift ($2^M$), FAT offset, cluster heap offset, and volume state flags ($0\text{x}0000$ clean, $0\text{x}0001$ active/dirty).
- Wire `FATBootSectorProbe` into [`DeviceDetailView.swift`](file:///Users/terry/Documents/TernDrive/App/Features/Devices/DeviceDetailView.swift) and `DeviceDetailModel.swift` for instant, zero-`diskutil` telemetry when FAT32/exFAT drives are selected.

### R3. Local Distribution & Release Packaging (`terndrive-release-packaging`)
- Verify [`Install-TernDrive.command`](file:///Users/terry/Documents/TernDrive/Install-TernDrive.command) and [`scripts/install-local.sh`](file:///Users/terry/Documents/TernDrive/scripts/install-local.sh) under local environment checks (ad-hoc / personal signing, Gatekeeper `xattr -cr` quarantine removal, root helper staging, and `launchctl bootstrap system`).
- Ensure [`Casks/terndrive.rb`](file:///Users/terry/Documents/TernDrive/Casks/terndrive.rb) and [`appcast.xml`](file:///Users/terry/Documents/TernDrive/appcast.xml) stay synchronized with current version metadata and release packaging scripts.

### R4. Verification, Zero-Clipping & Physical Disk Safety QA (`mac-ntfs-disk-safety`)
- Run `swift test --package-path Packages/MacNTFSCore` (must maintain 100% pass across all 43+ test suites).
- Build `TernDrive.app` and `MacNTFSHelper` cleanly in Xcode with zero errors.
- Verify zero clipping across all views at both default size ($1100 \times 740$) and minimum window size ($880 \times 600$).

### Hard Safety Invariant (Non-Negotiable)
- **NEVER format, partition, unmount, or write to any physical external drive attached to the host** (including `/Volumes/1 Tussy`, the user's Lexar USB, or any internal/system disk). All automated tests must use `--ui-test-fixture`, fake disk graphs, or temporary synthetic disk image fixtures.

## Acceptance Criteria

### Visual Polish & Quick Look
- [ ] All secondary views render with Liquid Glass `.ultraThinMaterial` and specular highlight borders.
- [ ] Carved candidate files in `RecoveryView.swift` support interactive Quick Look previews.

### Reverse-Engineered FAT/exFAT Probe
- [ ] `FATBootSectorProbe` parses FAT32 BPB and exFAT VBR structures in pure Swift with zero external subprocesses.
- [ ] Unit tests for `FATBootSectorProbe` pass 100% under Swift 6.4 strict concurrency.
- [ ] `DeviceDetailView` displays live cluster sizing and volume flags for FAT32 and exFAT volumes.

### Local Distribution & Packaging
- [ ] `Install-TernDrive.command` and `scripts/install-local.sh` pass dry-run and syntax verification.
- [ ] `Casks/terndrive.rb` and `appcast.xml` match version metadata.

### Verification & Safety
- [ ] `swift test --package-path Packages/MacNTFSCore` passes 100% of suites with 0 failures.
- [ ] `xcodebuild` compiles `TernDrive.app` and `MacNTFSHelper` with `** BUILD SUCCEEDED **`.
- [ ] Zero physical host drives were touched or modified.
