# TernDrive Build 7 Completion & Rufus/PXE Parity Orchestrator

**Date:** 2026-10-16  
**Target Release:** Signed Build 7 (`Install TernDrive.app` / `TernDrive.pkg`, `CFBundleVersion = 7`, `CFBundleShortVersionString = 0.7.0`)  
**Reference Parity:** `/Users/terry/Documents/PXE` (`IPXease` — `UnattendedPayloadSerializer.swift` & `UnattendedInstallModels.swift`)

## Execution checkpoint — 16 October 2026

| Phase | Current result | Evidence boundary |
| --- | --- | --- |
| 1 — B0-ISO-SCHEMES | **PASS, focused** | 13 BootMediaKit tests and 119 HelperRuntime tests passed after correcting four Linux icon destinations. Signed owned-file qualification is only the retained small 1 MiB split/readback subset; no new production-size, firmware or physical result. |
| 2 — B0-RUFUS-UNATTEND | **PASS, focused** | 10 WindowsSetupKit tests passed. `/Users/terry/Documents/PXE` remained read-only. |
| 3 — R0-PINS | **PARTIAL; package gate PASS on retry** | Pin/manifest binding report: `.local/CompletionChecks/Phase3-Pin-Closure-20261016.json`, SHA-256 `f4d3fc2b0e7b20149392d4b3175bfd650337809c12a75f897cfd63355ad6171d`. Full package rerun passed 443 tests with nine opt-in skips. Its first run had one simulated read-only mount assertion failure; the isolated case and full retry passed. Protected/installed provider integration remains open. |
| 4 — P0/P1 UI | **INCOMPLETE — XCUITest accessibility hang** | Fixture-only run used `--ui-testing-fixtures --fixture <name>`; `build-for-testing` passed. The retained rerun has one passed test and one canceled after XCUITest stopped responding during an Activity accessibility snapshot; 2 of 112 methods began. No full-suite, GUI or VoiceOver acceptance. |
| 5 — R0-INSTALL | **PASS — signed candidate artifacts only** | Signed `0.7.0`/build 7 app, complete package and signed `Install TernDrive.app` were built and digest-bound. Package SHA-256 `515f9b41836afcf8a1153ae74dd0d4c46c929a253033c4c5e31ec23fc566ca84`; installer ZIP SHA-256 `3190c7b875e63f2fedf6ffaa443abee5f028a2d3a763db4a5efd3961e08a6198`. The `.pkg` is not separately signed. Protected installation and post-install qualification were not performed. |

The owner resumed the bounded Build 7 software/package candidate work and approved/unlocked the native personal Keychain prompt. This is not authorization for physical media operations or installation into `/Library/Application Support/TernDrive`; current installed baseline remains Build 6/local7. Retained evidence, partial builds and failed result bundles are not overwritten. No credential was sent through chat or commands.

---

## 0. Non-Negotiable Safety, Trust & Ownership Invariants

1. **Connected Physical External HDD & Lexar Are Strictly Off-Limits (Simulate Only):**
   - The Lexar USB is disconnected, and **a larger physical external HDD is currently connected**.
   - **NEVER** touch, inspect, mount, unmount, format, flash, eject, or write build/scratch files to ANY connected physical external drive or `/Volumes/...` mount (including `/Volumes/1 Tussy` or any other external volume).
   - **All scratch/DerivedData/test directories MUST stay on the internal system disk** (`/Users/terry/Documents/ChatGPT/Mac NTFS/.local/` or internal Darwin `TMPDIR`).
   - **Simulate all disk, NTFS, transfer, and bootable-USB flows** using the explicit `--ui-testing-fixtures --fixture <name>` UI launch contract and internal-only in-memory/disposable fixtures.
2. **Primary Product Focus — NTFS on Mac + Modern 27.2 Liquid Glass UI:**
   - **NTFS on Mac is the hero workflow:** instant visibility of NTFS volumes, one-click writable/read-only mount & unmount, NTFS formatting, verified user-context file transfers to NTFS (with `windows_names` preflight), and safe whole-drive eject.
   - **Modern 27.2 UI (`macOS 27.2` / `iOS 27.2` aligned Liquid Glass design):**
     - Activate and follow the installed host skills:
       - `/Users/terry/.codex/skills/liquid-glass/SKILL.md` (and `references/availability-and-sdk27.md`, `references/appkit-and-mac-windows.md`, `references/material-and-variants.md`)
       - `/Users/terry/.agents/skills/swiftui-whats-new-27/SKILL.md`
       - `/Users/terry/.agents/skills/swiftui-specialist/SKILL.md`
       - `/Users/terry/.codex/skills/swift-best-practices/SKILL.md`
       - `.agents/skills/terndrive-product-polish/SKILL.md`
     - Apply genuine SDK 27 Liquid Glass idioms: `.buttonStyle(.glass)` / `.glassProminent`, `GlassEffectContainer`, `.glassEffect(.regular, in: .rect(cornerRadius: 16))` on functional floating chrome/status bars (never glass-on-glass, never `.if` modifier wrappers — use `.identity` when toggling, and always use trailing closures for `.overlay { ... }` / `.background { ... }` under SDK 27 `@ContentBuilder`), `.scrollContentBackground(.hidden)` on grouped forms over window chrome, and `backgroundExtensionEffect()` where appropriate.
3. **Read-Only Reference to `/Users/terry/Documents/PXE`:**
   - `/Users/terry/Documents/PXE` (`IPXease`) is a read-only reference for Windows unattended XML generation (`UnattendedPayloadSerializer.swift`, `UnattendedInstallModels.swift`). Never modify files or start network/PXE daemons in `/Users/terry/Documents/PXE`.
4. **Preserve Untracked Work:**
   - Never run `git clean`, `git reset --hard`, or delete untracked files in `/Users/terry/Documents/ChatGPT/Mac NTFS`.
5. **Root-Protected Installation & Personal Signing Anchor:**
   - Privileged execution (`personal.macntfs.helper` + `/Library/Application Support/TernDrive/Providers/...`) requires the dedicated personal code-signing identity (`7294EFC385DC50FEABBD01A0253D99339B167F76`, `TernDrive Personal Code Signing`) and root-owned (`0755`, no group/other write) installation under `/Library/Application Support/TernDrive/TernDrive.app`.
   - Never weaken `NSXPCConnection.setCodeSigningRequirement(_:)`, allow PATH fallbacks, or execute tools from `/opt/homebrew` or user-writable locations as root.
6. **Single Integration Owner:**
   - Execute phases sequentially or assign non-overlapping file sets (`BootMediaKit` vs. `WindowsSetupKit` vs. `App/Features/...`). Only one integration owner edits `MacNTFS.xcodeproj/project.pbxproj`, `App/Resources/Localizable.xcstrings`, and shared `OperationContracts`.

---

## Phase 1: Bootable USB — GPT & MBR Partition Schemes + ISO Modes (`B0-ISO-SCHEMES`)

### Objective
Enable flashing ISOs with explicit **GPT (UEFI)** or **MBR (BIOS / UEFI-CSM)** USB partition table layouts, inspect BIOS + UEFI bootability from source media, and handle oversized Windows media cleanly.

### Current Gap Analysis
- `BootImageKind` in `Packages/MacNTFSCore/Sources/BootMediaKit/BootMediaValues.swift` only defines `.linuxHybrid` and `.windowsUEFIGPT`.
- `BootFAT32Image.create(...)` in `Packages/MacNTFSCore/Sources/BootMediaKit/BootFAT32Image.swift` always writes a Protective MBR (`0xEE`) + primary/backup GPT (`EFI PART`) with a single Microsoft Basic Data partition (`EBD0A0A2-B9E5-4433-87C0-68B6B72699C7`).
- `BootImageValidator.validate(...)` in `Packages/MacNTFSCore/Sources/BootMediaKit/BootImageValidator.swift` only accepts `.linuxHybrid` and `.windowsUEFIGPT` (requiring 2 ranges: `[0..<prefixByteCount]` and `[tailOffset..<tailOffset + 33*512]`).
- `BootMediaService.inspect(...)` in `Packages/MacNTFSCore/Sources/BootMediaKit/BootMediaService.swift` checks `efi/boot/bootx64.efi`, `efi/boot/bootia32.efi`, `efi/boot/bootaa64.efi`, and `boot/bcd`, but does not record whether BIOS boot (`bootmgr` + `boot/boot.sdi` / El Torito BIOS boot catalog) is present, and `BootMediaModel.inspect()` in `App/Features/BootMedia/BootMediaModel.swift` leaves `supportsBIOSBoot` as `false`.

### File Ownership & Implementation Tasks
1. **`Packages/MacNTFSCore/Sources/BootMediaKit/BootMediaValues.swift`:**
   - Add `BootPartitionScheme: String, Codable, Sendable, CaseIterable { case gpt, mbr }`.
   - Expand `BootImageKind` to include `.windowsMBR` (single active `0x0C` FAT32 LBA primary partition at LBA 2048, 1 contiguous hashed range `0..<prefixByteCount` with no backup GPT tail) and `.isoFAT32GPT` / `.isoFAT32MBR` for non-hybrid bootable ISOs that require partition-table + FAT32 extraction when selected by the user.
   - Add `supportsBIOSBoot: Bool` and `supportsUEFIBoot: Bool` to `BootMediaInspection`.
   - Update `BootImageDescriptor.validate()` so `.windowsMBR` validates a single range (`ranges.count == 1`, `ranges[0].offset == 0`, `ranges[0].byteCount <= logicalByteCount`, `ranges[0].byteCount >= (2048 + 32) * 512`).
2. **`Packages/MacNTFSCore/Sources/BootMediaKit/BootFAT32Image.swift`:**
   - Parameterize `BootFAT32Image.create(fd:capacity:scheme:files:control:writeContent:)` with `scheme: BootPartitionScheme = .gpt`.
   - When `scheme == .gpt`: preserve the existing Protective MBR + primary/backup GPT layout (`tailOffset = (sectors - 33) * 512`).
   - When `scheme == .mbr`:
     - Compute `partitionSectors = sectors - start` (no 33-sector backup GPT reservation at the end of the disk, capped at `UInt32.max`).
     - Write a standard MBR at LBA 0 (`offset: 0`, 512 bytes) with reviewed deterministic bootstrap code or zeroed code + unique 32-bit disk signature at offset `440..<444`, and Partition Entry 1 at offset `446..<462`: status `0x80` (active/bootable), partition type `0x0C` (FAT32 LBA), start LBA `2048`, sector count `UInt32(partitionSectors)`, and signature `0x55, 0xAA` at `510..<512`.
     - Return `Layout(prefixByteCount: prefix, tailOffset: 0)` with a single contiguous hashed prefix range.
3. **`Packages/MacNTFSCore/Sources/BootMediaKit/BootImageValidator.swift`:**
   - Add `case .windowsMBR:` to `BootImageValidator.validate(...)` and `validateWindows(...)`:
     - Verify MBR signature `0x55, 0xAA`, active flag `0x80`, type `0x0C` at entry 1 (`446`), zeroed entries 2–4 (`462..<510`), start LBA `2048`, and partition sector count `sectors - 2048`.
     - Run the exact same strict FAT32 BPB, FSInfo, mirrored FAT cluster-chain, and directory tree traversal validator (`validateWindowsFAT32Core`) used for GPT, ensuring zero unallocated data exists outside the hashed prefix range.
4. **`Packages/MacNTFSCore/Sources/BootMediaKit/BootMediaService.swift`:**
   - In `inspect(source:progress:)`: detect `supportsBIOSBoot` (`byName["bootmgr"] != nil && byName["boot/bcd"] != nil`) alongside `bootArchitectures` (`efi/boot/boot*.efi`).
   - In `prepareWindows(source:inspection:targetByteCount:scheme:answerFile:progress:)`: accept `scheme: BootPartitionScheme = .gpt`, pass `scheme` to `BootFAT32Image.create`, and construct `BootImageDescriptor` with `.windowsUEFIGPT` (2 ranges) or `.windowsMBR` (1 range + `trailingClearByteCount = min(targetByteCount - prefixByteCount, 1024 * 1024)` so any stale backup GPT on the target USB is wiped).
   - Support splitting or exporting oversized `sources/install.esd` (> 4 GiB) via `wimlib-imagex export` into split `.swm` parts on the private stage when `requiresWIMSplit` is true for an ESD image.
5. **`Packages/MacNTFSCore/Sources/HelperRuntime/BootFlashCoordinator.swift` & `BootFlashExecutor.swift`:**
   - Update `BootFlashCoordinator.supportedKinds` and `planBootFlash` to admit `.windowsMBR` (with `trailingClearByteCount = 1_048_576` to clear any prior backup GPT headers at the end of the target disk).
   - Verify `BootFlashExecutor` zeroes the trailing clear region and fsyncs/re-verifies both prefix and cleared tail on the owned raw-disk image.
6. **`App/Features/BootMedia/BootMediaModel.swift` & `BootMediaView.swift`:**
   - Add `usbPartitionScheme: BootPartitionScheme` picker (`GPT (UEFI)` vs. `MBR (BIOS or UEFI-CSM)`) to `BootMediaModel` and `BootMediaView`.
   - Wire `inspection.supportsBIOSBoot` into `windowsSetup.updateImages(images, supportsBIOSBoot: inspection.supportsBIOSBoot, mediaIdentity: inspection.sourceSHA256)`.

### Verification Gate
- `swift test --package-path Packages/MacNTFSCore --filter BootMediaKitTests`
- `swift test --package-path Packages/MacNTFSCore --filter HelperRuntimeTests`
- Owned-image end-to-end GPT and MBR flash + validator tests pass.

---

## Phase 2: Rufus-Level Windows Unattended & PXE (`IPXease`) Parity (`B0-RUFUS-UNATTEND`)

### Objective
Bring TernDrive's `WindowsSetupKit` and `WindowsSetupOptionsView` to full Rufus + `/Users/terry/Documents/PXE` (`IPXease`) parity so users can configure local accounts (with or without passwords, auto-logon, skipping Microsoft Account screens), hardware requirement bypasses, BitLocker encryption prevention, regional/locale inheritance or presets, optional product keys, and independent edition/disk automation.

### Reference Implementation in `/Users/terry/Documents/PXE`
- `Sources/PXEServiceKit/UnattendedPayloadSerializer.swift` (`serializeWindowsAutounattend`, `serializeAttendedWindowsSetup`, `windowsLocaleElements`, `windowsOOBEElements`, `windowsSpecializeElements`, `windowsLabConfigCommands`)
- `Sources/PXECore/UnattendedInstallModels.swift` (`WindowsUnattendConfiguration`, `LocalePreset`, `PartitionLayoutPolicy`, `installImageIndex`)

### Current Gap Analysis in TernDrive (`WindowsSetupKit`)
1. **Forced Edition Selection (`selectedImageIndex`):**
   - `WindowsSetupOptions` (`WindowsSetupOptions.swift:124`) requires `imageIndex: Int` (`(1...64).contains(options.imageIndex)`), and `WindowsSetupOptionsModel.makeAnswerFile()` throws `.invalidImage` unless a specific edition is chosen.
   - Rufus and PXE (`serializeAttendedWindowsSetup(automateImageSelection: false)`) allow `imageIndex: Int? = nil` when `destination == .chooseDuringSetup`, omitting `<ImageInstall>` (or `<MetaData wcm:action="add">`) so the user picks the Windows edition and target disk interactively in WindowsPE while still automating OOBE, local account creation, and hardware bypasses.
2. **Local Account Creation (`HideLocalAccountScreen`, Passwordless Accounts, Auto-Logon):**
   - `WindowsAnswerFileGenerator.validate` (`WindowsAnswerFileGenerator.swift:126`) currently rejects empty passwords (`guard !credentials.password.isEmpty`) and requires confirmation even when the user wants a passwordless Rufus-style local account.
   - `<OOBE>` in `WindowsAnswerFileGenerator.swift:81-87` omits `<HideLocalAccountScreen>true</HideLocalAccountScreen>` when a local account is created, which can cause Windows 11 24H2 OOBE to prompt for security questions or a second account.
   - Missing optional `<AutoLogon>` (`<Enabled>true</Enabled>`, `<LogonCount>1</LogonCount>` or configurable count, `<Username>`, `<Password>`) in `oobeSystem`.
3. **Optional Product Key & Edition Key Support:**
   - `WindowsAnswerFileGenerator.swift:32` only writes `<ProductKey><Key></Key><WillShowUI>Never</WillShowUI></ProductKey>` when `skipProductKey` is true, with no option to supply an explicit 25-character retail/MAK/KMS product key (`XXXXX-XXXXX-XXXXX-XXXXX-XXXXX`) as supported in PXE (`UnattendedPayloadSerializer.swift:115`).
4. **Regional / Locale Presets & macOS Host Locale Inheritance:**
   - Rufus offers *"Set regional options to the same values as this user's"* and PXE offers `LocalePreset` (`en-GB`, `en-US`, `de-DE`, `fr-FR`, `es-ES`, etc.). TernDrive currently requires manual text entry of raw Windows input locale codes (`0809:00000809`) and Windows time zone names (`GMT Standard Time`).
5. **FirstLogonCommands & BitLocker (`PreventDeviceEncryption`):**
   - TernDrive already writes `PreventDeviceEncryption` in `oobeSystem` (`WindowsAnswerFileGenerator.swift:92`). Adding optional `disableBitLockerAutoEncryptionInSpecialize` (`reg add "HKLM\SYSTEM\CurrentControlSet\Control\BitLocker" /v PreventDeviceEncryption /t REG_DWORD /d 1 /f` in `specialize` `RunSynchronous`, matching Rufus) ensures Windows 11 24H2 Home/Pro respects encryption opt-out before OOBE begins.

### File Ownership & Implementation Tasks
1. **`Packages/MacNTFSCore/Sources/WindowsSetupKit/WindowsSetupOptions.swift`:**
   - Change `public var imageIndex: Int` to `public var imageIndex: Int?` (required when `destination` is `.eraseReviewedDisk`, optional when `destination` is `.chooseDuringSetup`).
   - Add `WindowsLocalePreset` enum (`.matchMacHost`, `.ukEnglish`, `.usEnglish`, `.german`, `.french`, `.spanish`, `.custom`) that maps cleanly to validated `(uiLanguage, systemLocale, userLocale, inputLocale, timeZone)` tuples.
   - Expand `WindowsAccountChoice.localAccount` (or `WindowsLocalAccountConfiguration`) with:
     - `username: String`
     - `fullName: String`
     - `administrator: Bool`
     - `allowEmptyPassword: Bool` (default `false`; when `true`, allows empty `WindowsAccountCredentials(password: "")`)
     - `autoLogonCount: Int` (`0` = disabled, `1...99` = emit `<AutoLogon>` in `oobeSystem`)
     - `passwordNeverExpires: Bool` (emits bounded `FirstLogonCommands` `cmd /c net accounts /maxpwage:unlimited` when enabled, matching Rufus's *"Set password to never expire"* checkbox).
   - Add `public enum WindowsProductKeyPolicy: Equatable, Sendable { case skipDuringSetup, askDuringSetup, explicitKey(String) }`.
2. **`Packages/MacNTFSCore/Sources/WindowsSetupKit/WindowsAnswerFileGenerator.swift`:**
   - When `options.imageIndex` is `nil` (and `destination == .chooseDuringSetup`), omit `<ImageInstall>` from `windowsPE` `Microsoft-Windows-Setup` so Windows Setup shows the edition selector if multiple editions exist while still running `LabConfig` bypasses and `UserData`.
   - When `account` is `.localAccount`:
     - Emit `<HideLocalAccountScreen>true</HideLocalAccountScreen>` alongside `<HideOnlineAccountScreens>true</HideOnlineAccountScreens>` in `<OOBE>`.
     - Allow empty password when `allowEmptyPassword == true`.
     - Emit `<AutoLogon>` when `autoLogonCount > 0`.
     - Emit `<FirstLogonCommands><SynchronousCommand wcm:action="add"><Order>1</Order><CommandLine>cmd /c net accounts /maxpwage:unlimited</CommandLine></SynchronousCommand></FirstLogonCommands>` when `passwordNeverExpires == true`.
   - In `specialize`: when `compatibility.preventAutomaticDeviceEncryption` is true, also emit a `Microsoft-Windows-Deployment` `RunSynchronous` command setting `HKLM\SYSTEM\CurrentControlSet\Control\BitLocker\PreventDeviceEncryption = 1` (in addition to `<PreventDeviceEncryption>true</PreventDeviceEncryption>` in `oobeSystem`).
   - Validate `WindowsProductKeyPolicy.explicitKey` against strict `^[A-Z0-9]{5}(-[A-Z0-9]{5}){4}$` before emitting `<Key>...</Key>`.
   - Update `parseRoundTrip(_:)` XML parser to verify every new element and reject malformed combinations.
3. **`App/Features/BootMedia/WindowsSetupOptionsModel.swift` & `WindowsSetupOptionsView.swift`:**
   - Add Rufus-style checkboxes and controls:
     - **Edition Selection:** *"Choose edition during Windows Setup"* vs. specific WIM edition picker.
     - **Local Account:** Username, Full Name, Password (optional when *"Allow blank password"* is checked), *"Add user to Administrators"*, *"Auto-logon on first boot"*, and *"Set password to never expire"*.
     - **Regional Options:** *"Use this Mac's regional settings"* / Preset picker (`United Kingdom`, `United States`, etc.) with expandable custom overrides.
     - **Hardware & Privacy Bypasses:** TPM 2.0, Secure Boot, 4 GB RAM, 64 GB Storage, CPU check, Disable BitLocker automatic device encryption, Skip Microsoft account (`HideOnlineAccountScreens` + `HideWirelessSetupInOOBE`), Disable Windows privacy/telemetry questions (`ProtectYourPC = 3`).
     - **Target PC Partitioning:** Interactive vs. Automatic erase with explicit **UEFI (GPT)** or **BIOS (MBR)** disk layout (`supportsBIOSBoot` unlocked when source ISO contains BIOS bootmgr).

### Verification Gate
- `swift test --package-path Packages/MacNTFSCore --filter WindowsSetupKitTests`
- Round-trip XML validation tests for:
  1. Attended disk/edition + unattended Rufus-style passwordless local admin account + TPM/SecureBoot/BitLocker bypasses.
  2. Fully automated UEFI-GPT and BIOS-MBR disk erase + explicit product key + passworded local account + `passwordNeverExpires` + `autoLogonCount`.

---

## Phase 3: Production Provider Qualification & Pin Closure (`R0-PINS`)

### Objective
Execute the signed local qualification harnesses on the current macOS 27.2 host (`26B5101f` / current `sw_vers`) using disposable owned disk images, verify SHA-256 digests and team/cert anchors, and populate the 5 fail-closed production pins.

### Closed Pins to Populate
1. **Boot Media Toolchain (`Packages/MacNTFSCore/Sources/BootMediaKit/BootMediaIO.swift:10`):**
   - Run:
     ```bash
     python3 LocalSetup/BootMedia/qualify.py --sign-identity "7294EFC385DC50FEABBD01A0253D99339B167F76"
     ```
   - Verify stage in `.local/BootMedia/boot-media-local1` (`bin/7zz`, `bin/wimlib-imagex`, `lib/libwim.15.dylib`).
   - Populate `BootMediaToolchain.installedQualified` with the verified root-protected `/Library/Application Support/TernDrive/Providers/boot-media-local1` paths and exact SHA-256 hashes.
2. **Existing-Volume Mount Providers (`Packages/MacNTFSCore/Sources/HelperRuntime/ReviewedExistingMountProviders.swift:6`):**
   - Verify `.local/MountProviders/protected-existing-local1/manifest.json` and `.local/NTFS/protected-payload-local8/manifest.json`.
   - Run the owned-image read-only and bounded safe-NTFS writable mount qualification checks.
   - Populate `ReviewedExistingMountProviders.candidates` with the verified `ExistingMountProviderConfiguration` entries (NTFS read-only & bounded safe-state read-write, ext2/3/4 read-only, Btrfs read-only).
3. **Existing-Volume NTFS Transfer Pin (`Packages/MacNTFSCore/Sources/TransferKit/TransferExistingNTFSQualification.swift:7`):**
   - Run `MACNTFS_RUN_NTFS_TRANSFER_MATRIX=1` against the signed `.local/NTFS/protected-payload-local8` payload on a disposable owned NTFS disk image.
   - Populate `TransferExistingNTFSQualification.qualifiedProfile` with the verified `ExistingNTFSTransferProfile` (providerBuildID, launcherSHA256, ntfs3gSHA256, ntfsprobeSHA256, macFUSEVersion).
4. **Drive Health Provider (`Packages/MacNTFSCore/Sources/HelperRuntime/ReviewedDriveHealthProvider.swift:6`):**
   - Verify `smartctl` signed binary hash in `/Library/Application Support/TernDrive/Providers/smartmontools-local1/sbin/smartctl` (staged in `.local/MountProviders/protected-existing-local1`).
   - Populate `ReviewedDriveHealthProvider.configuration`.
5. **Recovery Provider (`Packages/MacNTFSCore/Sources/RecoveryKit/RecoveryProvider.swift:8`):**
   - Verify `ddrescue` signed binary hash in `/Library/Application Support/TernDrive/Providers/ddrescue-local1/bin/ddrescue`.
   - Populate `RecoveryProviderIdentity.qualifiedSHA256`.

### Verification Gate
- `swift test --package-path Packages/MacNTFSCore` passes with all 5 production pins populated and validated against their manifest tests.

---

## Phase 4: UI/UX Polish, Activity History & Fixture Acceptance (`P0` / `P1`)

### Objective
Close all remaining workboard items from `docs/polish-workboard.md` so the user-facing GUI reflects the enabled capabilities truthfully and passes all fixture UI tests.

### Workstream Checklist
1. **`P0-SELECT` (`App/AppModel.swift`, `App/Views/WorkspaceView.swift`, `App/Views/FormatSheet.swift`):**
   - Ensure sidebar selection resolves against a fresh authoritative helper catalog and invalidates any stale format review from a previous drive.
2. **`P0-READY` (`App/Views/ProviderStatusView.swift`, `App/Features/BootMedia/BootMediaView.swift`, `App/Features/Recovery/RecoveryView.swift`):**
   - Update readiness badges and explanations so they accurately reflect the newly populated Build 7 provider pins (and clearly distinguish "Staged in repo / ready to install via `Install TernDrive.app`" vs. "Active in `/Library/Application Support/TernDrive`").
3. **`P0-JOURNEY` & `P1-RESULTS` (`App/Views/DriveWorkspaceComponents.swift`, `App/Views/PartitionDetailView.swift`):**
   - Verify primary action hierarchy: Format, Mount/Unmount, Copy Files, Bootable USB, Eject Whole Drive.
   - Ensure outcome receipts clearly distinguish: *Formatted*, *Mounted Writable*, *Mounted Read-Only*, *Copy Verified*, *Bootable USB Flashed & Ejected*, and *Externally Removed*.
4. **`P1-ACTIVITY` & `P1-ACCESS` (`App/Views/HistoryAndDiagnosticsViews.swift`):**
   - Group persisted journal history into Active vs. Previous Sessions with clear status badges and VoiceOver labels.

### Verification Gate
- Isolated unsigned Xcode build & UI fixture suite:
  ```bash
  xcodebuild -project MacNTFS.xcodeproj -scheme 'Mac NTFS' \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath .local/DerivedData-CompletionCheck \
    CODE_SIGNING_ALLOWED=NO test
  ```

---

## Phase 5: Complete Versioned Signed Packaging & Installer Release (`R0-INSTALL` & `R0-CLAIMS`)

### Objective
Produce the complete signed Build 7 application, unified provider payload package (`TernDrive.pkg`), and native macOS installer application (`Install TernDrive.app`). Installation and post-install verification are separately gated; this execution ends after artifact verification and does not modify `/Library/Application Support/TernDrive`.

### Execution Steps
1. **Confirm Version Metadata (`Configuration/Base.xcconfig`):**
   - Verify `MARKETING_VERSION = 0.7.0` and `CURRENT_PROJECT_VERSION = 7`.
2. **Build Signed App & Helper (`LocalSetup/build.py`):**
   ```bash
   python3 LocalSetup/build.py
   ```
   - This run produced signed candidate C at `.local/Build/Build7-20261016-c/Build/Products/Debug/TernDrive.app`, version `0.7.0`, build `7`, with the embedded helper signed by `7294EFC385DC50FEABBD01A0253D99339B167F76`.
3. **Ensure Unified Protected Payload Stage Incorporates All Providers (`LocalSetup/prepare_protected_install.py`):**
   - Verify `LocalSetup/prepare_protected_install.py` packages:
     - `TernDrive.app` (`/Library/Application Support/TernDrive/TernDrive.app`)
     - `ntfs-local8` (`/Library/Application Support/TernDrive/Providers/ntfs-local8`)
     - `existing-mounts-local1`, `e2fsprogs-local1`, `btrfs-local1`, `dislocker-local1`, `smartmontools-local1`, `ddrescue-local1`
     - `boot-media-local1` (`/Library/Application Support/TernDrive/Providers/boot-media-local1` containing signed `7zz`, `wimlib-imagex`, `libwim.15.dylib`)
   - Run:
     ```bash
     python3 LocalSetup/prepare_protected_install.py \
       --with-ntfs --ntfs-revision local8 \
       --with-existing-mounts \
       --with-boot-media
     ```
   - This run produced `.local/installation/TernDrive-0.7.0-build-7.pkg` and `.local/installation/package-build-7.json`; the package is not separately signed.
4. **Build Signed `Install TernDrive.app` (`LocalSetup/Installer/build.py`):**
   ```bash
   python3 LocalSetup/Installer/build.py --sign
   ```
   - This run produced `.local/Installer/Build7-20261016-c/Install TernDrive.app` and `Install-TernDrive-0.7.0-build-7.zip`; the signed installer verifies the package digest recorded in the receipt.
5. **Separately Authorized Protected Installation (not performed in this run):**
   - Verify no active helper operations or live NTFS-3G workers exist.
   - Launch `Install TernDrive.app` (or run `/usr/sbin/installer -pkg ... -target /` via standard macOS authorization dialog) to install Build 7 to `/Library/Application Support/TernDrive/TernDrive.app` and refresh `/Applications/TernDrive.app`.
6. **Post-Install Verification (`R0-CLAIMS`, not performed in this run):**
   - Verify installed `CFBundleVersion == 7`, `codesign -dvv`, root:wheel `0755` permissions on `/Library/Application Support/TernDrive`, authenticated XPC handshake, and disposable owned-image format/mount/flash/eject smoke check.
   - Record dated evidence in `handover.md`, `docs/polish-handover.md`, and `docs/execution-tracker.md`.
