# TernDrive Project Skills & Multi-Agent Working Guide (`v1.1.0` Master Baseline)

This catalog defines the repository-local skills and platform guidance for developing, testing, reverse-engineering, and maintaining **TernDrive** (`v1.1.0`, Build 12) in `/Users/terry/Documents/TernDrive`.

Conforms to the open **Agent Skills Standard** (`agentskills.io` / `SKILL.md` format) and modern open-source Apple Silicon agent practices (such as `swift-6-agent-skill` and `Swift-Concurrency-Agent-Skill`).

---

## 1. Repository-Local Skills (`.agents/skills/`)

| Skill | Activate For | Expected Deliverable & Verification |
| :--- | :--- | :--- |
| [terndrive-ui-design-system](.agents/skills/terndrive-ui-design-system/SKILL.md) | Designing or refactoring SwiftUI views with **Liquid Glassmorphism** (`.ultraThinMaterial`, squircle curvature, angled specular gradient borders, soft ambient depth shadows), Bento cards, hero cards, segmented capacity bars, and zero-clipping window/sheet geometry | Flagship Apple Silicon hardware dashboard UI with zero clipping at both `1100x740` and `880x600`, passing all `MacNTFSUITests` accessibility identifiers. |
| [terndrive-product-polish](.agents/skills/terndrive-product-polish/SKILL.md) | End-to-end workflow coherence across sidebar, hero card, unified toolbar, menu bar, and modal sheets; in-process file carving and live PartitionDoctor repair UI; non-destructive direct I/O benchmark displays; accessibility & localization | Unified admission state across all surfaces, sleek 30pt hardware status bar with collapsible diagnostics drawer, and passing UI tests. |
| [terndrive-release-packaging](.agents/skills/terndrive-release-packaging/SKILL.md) | Zero-Developer-ID local installation (`Install-TernDrive.command`, `scripts/install-local.sh`, Gatekeeper `xattr -cr` quarantine removal, root launchd daemon registration), `.pkg` and `.dmg` packaging, `Casks/terndrive.rb`, and Sparkle `appcast.xml` | Verified local installation without Gatekeeper errors, signed `.pkg` + `.dmg` artifacts, and passing package verification. |
| [mac-ntfs-disk-safety](.agents/skills/mac-ntfs-disk-safety/SKILL.md) | Device discovery, attachment/generation identity, whole-disk vs. partition scope, format plans, `NTFSBootSectorProbe`, `PartitionDoctor` GPT/MBR diagnosis & 1-click in-place repair, and mount/unmount/eject admission | Strict physical-disk safety (zero host drive mutation), helper-verified attachment identity, and passing `DiskDomainTests` & `RecoveryKitTests`. |
| [mac-ntfs-filesystem-provider](.agents/skills/mac-ntfs-filesystem-provider/SKILL.md) | NTFS-3G + macFUSE writable mounting, clean-room `SwiftNTFSEngine` MFT inspection, `ISO9660Parser` (0 external 7zz), `StorageBenchmarkEngine` (direct I/O `F_NOCACHE`), Linux ext4/Btrfs & BitLocker read-only providers, and `ParallelFileCarver` | Verified provider capability decisions and passing `FilesystemProvidersTests`, `BootMediaKitTests`, `DriveHealthTests`, and `RecoveryKitTests`. |
| [mac-ntfs-helper-security](.agents/skills/mac-ntfs-helper-security/SKILL.md) | `ServiceManagement` daemon, authenticated XPC (`setCodeSigningRequirement`), scoped `AuthorizationServices`, protected installation layout (`ProtectedInstallation.swift`), and operation journaling | Verified code-signing requirements, protected dependency closure, and passing `HelperProtocolTests` & `HelperServiceTests`. |
| [mac-ntfs-transfer-integrity](.agents/skills/mac-ntfs-transfer-integrity/SKILL.md) | User-context file copying, `windows_names` preflight (trailing spaces/dots, reserved names), FAT32 4 GiB limits, conflict resolution, and byte-level SHA-256 verification | Preserved source files, destination mount-identity binding, and passing `TransferKitTests`. |

---

## 2. Seven Reverse-Engineered Native Swift Subsystems

All seven subsystems are located in `Packages/MacNTFSCore` and tested across 43 test suites (575 tests passing, 0 failures):

```mermaid
flowchart TD
    subgraph Core ["Packages/MacNTFSCore (Pure Swift 6.4)"]
        S1["1. NTFSBootSectorProbe (512-byte BPB parser)"]
        S2["2. SwiftNTFSEngine (Clean-room MFT record & runlist decoder)"]
        S3["3. ParallelFileCarver (In-process multi-core carver, 0 photorec)"]
        S4["4. PartitionDoctor (LBA 0/1/N-1 CRC32 & 1-click repair)"]
        S5["5. ISO9660Parser (ECMA-119 PVD, Joliet, El Torito, 0 7zz)"]
        S6["6. StorageBenchmarkEngine (Direct I/O F_NOCACHE benchmarker)"]
        S7["7. MultiBootMediaEngine (WIM >4 GiB splitting & unattended XML)"]
    end
```

1. **`NTFSBootSectorProbe`**: Parses 512-byte NTFS BPB, cluster size, MFT `$MFT` & `$MFTMirr` cluster offsets, and volume serial.
2. **`SwiftNTFSEngine`**: Clean-room NTFS MFT reader (`FILE` magic, USA fixups, `$STANDARD_INFORMATION`, `$FILE_NAME`, `$VOLUME_INFORMATION` dirty flags, resident & non-resident data-runs).
3. **`ParallelFileCarver`**: 4 MiB streaming `pread` reader with 64 KiB boundary overlap, offset deduplication, and `TaskGroup` multi-core concurrency across JPEG, PNG, PDF, MP4/MOV (64-bit atom parsing), ZIP/DOCX/XLSX, and SQLite.
4. **`PartitionDoctor`**: LBA 0 MBR, LBA 1 Primary GPT, and LBA $N-1$ Backup GPT inspection with IEEE 802.3 CRC32 verification, dynamic sector calculation, and atomic in-place repair (`repairPrimaryFromBackup` & `repairBackupFromPrimary`).
5. **`ISO9660Parser`**: ECMA-119 PVD, Joliet UTF-16BE SVD, El Torito multi-platform boot catalog (UEFI vs. BIOS load LBAs), and Sector 0 isohybrid MBR inspection.
6. **`StorageBenchmarkEngine`**: Direct unbuffered hardware throughput benchmarker bypassing macOS Unified Buffer Cache via Darwin `fcntl(fd, F_NOCACHE, 1)` and 4096-byte aligned 1 MiB chunk buffers (`posix_memalign`).
7. **`MultiBootMediaEngine`**: Windows 11 `install.wim` >4 GiB FAT32 split calculator (3,800 MiB `.swm` shards) and unattended `autounattend.xml` automation.

---

## 3. Selecting the Right Skill Combination by Task

| Task / Workstream | Required Project Skills | Verification Command |
| :--- | :--- | :--- |
| **WS1: Hero Drive Card, Liquid Glass System & Chrome** | `terndrive-ui-design-system` + `terndrive-product-polish` | `xcodebuild -project MacNTFS.xcodeproj -scheme "Mac NTFS" -derivedDataPath .local/DerivedData-ui build` |
| **WS2: Secondary Feature Dashboards (Health, Transfer, Recovery, Boot, Analyzer)** | `terndrive-ui-design-system` + `terndrive-product-polish` | `xcodebuild -project MacNTFS.xcodeproj -scheme "Mac NTFS" test` |
| **WS3: Zero-Developer-ID Local Setup, Installer & Packaging** | `terndrive-release-packaging` + `mac-ntfs-helper-security` | `bash -n scripts/install-local.sh Install-TernDrive.command` + `./scripts/install-local.sh --dry-run` |
| **WS4: Native Swift Core Subsystems (`MacNTFSCore`)** | `mac-ntfs-disk-safety` + `mac-ntfs-filesystem-provider` + `mac-ntfs-transfer-integrity` | `swift test --package-path Packages/MacNTFSCore` |

---

## 4. Core Engineering & Concurrency Rules

1. **Swift 6 Strict Concurrency**:
   - Views and `@Observable` presentation models are `@MainActor`-isolated.
   - All blocking disk, file, cryptographic hashing, and subprocess I/O must run on background actors or dispatch queues.
   - Do not use broad `@unchecked Sendable`, `nonisolated(unsafe)`, or raw semaphores to mask data races.
2. **Build Isolation**:
   - Always pass an explicit `-derivedDataPath` (e.g., `.local/DerivedData-<name>`) when running `xcodebuild` so concurrent agents never contend on the same Xcode build database.
3. **Physical Media Safety (Hard Invariant)**:
   - **NEVER format, partition, unmount, or write to any physical external drive attached to the host** (such as `/Volumes/1 Tussy`, the user's Lexar USB, or any internal/system disk). Use `--ui-test-fixture` for UI automation and synthetic in-memory or temporary disk image fixtures for provider tests.
