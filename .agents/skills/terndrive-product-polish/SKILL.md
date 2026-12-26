---
name: terndrive-product-polish
description: Polish TernDrive's native workflows, Bento dashboard cards, capability wording, menus, receipts, accessibility, zero-clipping geometry, and v1.0.0 release acceptance. Use for coordinated app polish or user-facing TernDrive workflow changes.
---

# TernDrive Product Polish & Workflow Coherence

Read [AGENTS.md](../../../AGENTS.md), [skills.md](../../../skills.md), and pair this skill with [terndrive-ui-design-system](../terndrive-ui-design-system/SKILL.md) whenever touching SwiftUI views.

## 1. Unified User-Visible Contract & Zero Clipping

1. **Single Admission Truth Across Every Surface**:
   - Trace each action (`Mount Read-Write`, `Open in Finder`, `Copy Files`, `Format…`, `Eject`, `Refresh`) across the sidebar context menu, `HeroDriveHeaderCard` quick actions, unified window `.toolbar`, macOS menu bar commands, and `MenuBarExtra`.
   - A button's enabled state and its action handler must evaluate the exact same admission predicate against the fresh authoritative helper catalog.
   - If device identity cannot be resolved uniquely on selection change, clear stale review state immediately and show a concise next step.
2. **Visual Hardware Dashboard Over Wall-of-Text Forms**:
   - Never present raw `.formStyle(.grouped)` lists with long defensive paragraphs.
   - Present capability readiness using `StatusBadgePill`, `FilesystemBadgeView`, `SegmentedCapacityBar`, and `BentoCard` containers.
   - Collapse raw UUIDs, catalog epochs, boot-sector offsets, and detailed refusal diagnostics inside `TechnicalTelemetryDisclosure` (`DisclosureGroup`).
3. **Actionable Receipts & Progress**:
   - Distinguish copied bytes, verified bytes, skipped items, incompatible Windows names (e.g. trailing spaces/periods under `windows_names`), and final safe-removal confirmation.
   - Surface Finder or mount errors directly in the initiating card with a one-click recovery or inspection action.

## 2. Native macOS Ergonomics & Layout Integrity

- Keep `@MainActor @Observable` models responsible for presentation state while all synchronous disk/process/file I/O runs off the main actor.
- Guarantee zero clipping at both `1100x740` (default) and `880x600` (minimum) window dimensions:
  - Unified toolbar (`windowToolbarStyle(.unified)`) with native traffic-light clearance.
  - Sidebar rows (`DeviceSidebarRow`) with `.lineLimit(1)`, `.truncationMode(.middle)`, compact pills, and `4pt` capacity micro-bars.
  - Sleek `28pt` single-line bottom status bar (`WorkspaceStatus`), moving `--ui-test-fixture` harness buttons into a collapsible diagnostics popover/drawer while keeping all `workspace.fixture.*` accessibility identifiers intact.
  - Scrollable modal sheets (`FormatReviewView`, `TransferPreflightSheet`) with pinned action footers.

## 3. Verification Discipline

- Exercise positive and refusal journeys with deterministic `--ui-test-fixture` launch arguments in `MacNTFSUITests`.
- Verify both `swift test --package-path Packages/MacNTFSCore` (12 suites) and `xcodebuild` app + UI test targets using isolated `-derivedDataPath` directories.
- Never format, unmount, or mutate any physical external disk attached to the development host.
