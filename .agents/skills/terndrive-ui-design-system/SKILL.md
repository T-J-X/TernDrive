---
name: terndrive-ui-design-system
description: Design and implement TernDrive's flagship Apple Silicon hardware dashboard UI, Bento metric cards, segmented capacity bars, progressive technical disclosures, and zero-clipping window/sheet layouts. Use whenever modifying SwiftUI views, window chrome, sidebars, status bars, or visual components.
---

# TernDrive UI Design System & Zero-Clipping Architecture

Use this skill whenever designing, refactoring, or reviewing any SwiftUI surface in `App/`. TernDrive (`v1.0.0`) must look and feel like a flagship commercial Apple Silicon storage utility—never a generic vertical SwiftUI `Form` or wall of grey disclaimer prose.

## 1. Visual Hierarchy & Core Components (`App/Shared/DesignSystem/TernDriveDesignSystem.swift`)

Replace raw `.formStyle(.grouped)` sections and plain stacked `GroupBox` containers with the shared design system:

1. **`HeroDriveHeaderCard`**:
   - Rendered at the top of `DeviceDetailView` for the selected device or volume.
   - Displays:
     - Custom 3D-styled hardware/filesystem icon (`48x48`) and `FilesystemBadgeView` (`NTFS`, `APFS`, `exFAT`, `FAT32`, `HFS+`, `ext4`, `Btrfs`, `BitLocker`).
     - Device display name (`.title2.weight(.semibold)`), vendor/model/transport subtitle (`.subheadline.foregroundStyle(.secondary)`), and live `StatusBadgePill` (`Mounted Read-Write` in emerald, `Read-Only` in amber, `Busy` in blue, `Unmounted` in neutral, `Refused / Unsafe` in red).
     - `SegmentedCapacityBar`: Multi-segment horizontal bar (`10pt` height, rounded capsule) showing proportional **Used**, **Reserved/System**, and **Available** capacity with an inline byte/percentage legend.
     - **Primary Quick-Action Bar**: Prominent action buttons (`Mount Read-Write`, `Open in Finder`, `Copy Files`, `Format…`, `Eject`) using identical admission predicates as the window toolbar and menu bar.
2. **`BentoCard` & Adaptive 2-Column Grids**:
   - Wrap feature metrics and controls in `BentoCard(title:subtitle:systemImage:)` with subtle surface styling (`.regularMaterial` / `.thinMaterial` background, `14pt` continuous corner radius, `1pt` subtle border `Color.primary.opacity(0.08)`).
   - Lay out secondary cards using `LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 540), spacing: 16)], alignment: .leading, spacing: 16)` so cards flow into 2 columns on wide windows (`>= 960pt`) and collapse cleanly to 1 column on narrower splits without horizontal clipping.
3. **`TechnicalTelemetryDisclosure`**:
   - Never dump multi-paragraph defensive disclaimers, helper epoch UUIDs, attachment generations, or raw boot-sector hex fields directly into primary cards.
   - Place raw telemetry (`Disk Identifier`, `Attachment ID`, `Catalog Epoch`, `NTFS Boot Sector Probe` cluster/MFT metrics, and safety refusal reasons) inside a compact, collapsible `DisclosureGroup("Technical Telemetry & Safety Audit")`.

## 2. Zero-Clipping Geometry Rules

Every view must pass visual and XCUI geometry checks at both default (`1100x740`) and minimum (`880x600`) window sizes:

1. **Unified Window Chrome & Traffic Lights**:
   - `MacNTFSApp.swift` must preserve `.windowToolbarStyle(.unified)` and `.windowResizability(.contentMinSize)` with `minWidth: 880, minHeight: 600`.
   - `WorkspaceView.swift` must attach `.navigationTitle("TernDrive")` to `DeviceSidebar` and `.navigationTitle(detailTitle)` + `.navigationSubtitle(detailSubtitle)` to the detail pane so macOS natively insets the close/minimize/zoom traffic-light buttons with zero overlap.
2. **Sidebar Drive Rows (`DeviceSidebarRow`)**:
   - Use `.lineLimit(1)` + `.truncationMode(.middle)` on device and volume titles.
   - Include a compact `4pt` capacity micro-bar and a single-word pill badge (`NTFS`, `APFS`, `RO`, `RW`) rather than wrapping multi-line status sentences inside sidebar rows.
   - Enforce `.navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 340)`.
3. **Sleek 28pt Bottom Status Strip**:
   - The `.safeAreaInset(edge: .bottom)` bar in `WorkspaceView.swift` must remain a single-line `28pt`–`36pt` hardware status bar (helper connection dot, active background task summary, and a compact `"Diagnostics & Fixtures"` button when running with `--ui-test-fixture`).
   - Do **not** render 15+ wrapping rows of fixture buttons directly inside the persistent bottom bar; place fixture switches inside a popover, sheet, or collapsible drawer while keeping every `workspace.fixture.*` accessibility identifier discoverable for `MacNTFSUITests`.
4. **Modal Sheets (`FormatReviewView`, `TransferPreflightSheet`)**:
   - Wrap sheet body content in `ScrollView(.vertical)` with a pinned bottom action bar (`Cancel` / `Confirm`) separated by a `Divider()`, using `frame(minWidth: 540, idealWidth: 600, minHeight: 540, idealHeight: 640)`.
   - Never apply fixed heights that clip confirmation buttons when warning banners expand.

## 3. Accessibility & Test Identifier Preservation

Never break existing `MacNTFSUITests` identifiers when upgrading visual styling. Preserve:
- `workspace.sidebar`, `workspace.detail`, `workspace.status`, `workspace.modePicker`
- `workspace.toolbar.openInFinder`, `workspace.toolbar.copyFiles`, `workspace.toolbar.eject`, `workspace.toolbar.refresh`
- `workspace.fixture.*` controls (when `--ui-test-fixture` launch argument is active)
- `format.review.*`, `transfer.*`, `health.*`, `recovery.*`, `boot.*`, `analyzer.*`
