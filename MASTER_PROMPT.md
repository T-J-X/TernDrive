# Mac NTFS — complete implementation master prompt

> [!NOTE]
> **Historical and non-authoritative.** This document records an earlier local development snapshot. Its model, filesystem permissions, installed build and release claims do not apply to the current signed source. Start with [AGENTS.md](AGENTS.md), the [current work board](docs/execution-tracker.md#current-work-board) and [native Mac acceptance](docs/cloud-fixture-validation.md#repeat-on-an-authorized-mac). TernDrive remains free; do not treat old approvals or embedded prompts as current authorization.

Prepared 2026-09-26 for a new chat in `/Users/terry/Documents/ChatGPT/Mac NTFS`.

## Execution assignment

**Implement the application described below. This is an instruction to build, test, and integrate it, not to write another plan.** Use **GPT-6 Astra with Ultra reasoning** (`gpt-6-astra`, `ultra`) for the primary implementation chat and every delegated implementation/review agent. Configure actual runtime controls where available; mentioning the model in this document does not select it. Do not silently substitute another model or effort. If that exact setting is unavailable, report the specific limitation rather than claiming execution under it.

The user wants a full native Swift macOS GUI that can format HDDs/SSDs/USB drives/cards to NTFS, FAT32, exFAT, and appropriate Mac filesystems, and mount supported volumes so files can be copied to them, including ordinary Finder writes to NTFS. This app is **for the owner's personal use, not redistribution**. The user selected an open-source NTFS baseline and then clarified that commercial distribution concerns should not constrain the local app. Start with NTFS-3G and an existing compatible local macFUSE integration. Do not write a new NTFS driver or impose a custom FSKit bridge by default.

The requested outcome is a working locally installed application with a native device browser, format flow, mount/unmount/eject, Finder integration, user-context file transfers, truthful progress/results, and a qualified NTFS write path on the owner's Mac. Native-only formatting is a useful intermediate milestone, not completion of the request.

## Start here and retain context

1. Work in the project path above. Inspect current Git state and files; preserve existing work. At handoff creation this is an initial repository with documentation only and no commits, app, tests, or build targets.
2. Read `AGENTS.md`, `skills.md`, the whole `ARCHITECTURE.md`, and the four supporting documents. Full snapshots are embedded below. Live repository files are authoritative if implementation has already updated them; use the snapshots as the starting contract, not stale instructions to overwrite newer work.
3. Read the four local project skill entrypoints. Apply each to the matching job below. All four are embedded in this prompt; they are repository-local, not dependencies that need global installation.
4. Use the relevant installed platform guidance listed below when that work begins. Do not load unrelated skills just because they exist in the user's environment.
5. Verify the actual host/toolchain/provider state before claiming support. Create a concise execution tracker and keep pass/fail/blocked evidence current as implementation proceeds.
6. Begin the M0 compatibility/security spikes and M1 native fixture shell in parallel. Continue independent implementation while a provider, system approval, hardware test, or Windows test is pending.

Observed host at architecture time: macOS **27.0, build 26A428**, **arm64, Mac16,8**; Xcode **27.0, build 27A5252f**; Apple Swift **6.4**, `swiftlang-6.4.0.33.1`, `clang-2100.3.33.1`. Initial deployment target: macOS 27, Swift 6 language mode, complete concurrency checking. These are observed facts, not proof that a bridge works or that this toolchain is a stable public release. Older macOS versions and Intel builds are not requirements for this personal app.

## How to work

- Persist through implementation, integration, relevant tests, and fixing failures. Do not stop at scaffolding, a proposed plan, a mock screenshot, or an untested format command.
- Make routine reversible implementation decisions autonomously within this design. Do not ask the owner to approve every milestone, document, helper interface, or fixture test.
- Delegate independent jobs using Astra Ultra with explicit file ownership and the context listed for each job. Agree on shared domain/IPC contracts before parallel edits. Keep one integration owner for the overall app.
- Avoid broad premature frameworks. SwiftUI/AppKit for native UI; pure Swift domain policy; actors for owned state; Disk Arbitration/IOKit for discovery; ServiceManagement/Security/XPC for narrowly privileged operations; existing providers for filesystem work.
- Build a usable app even while NTFS feasibility is unresolved, but disable unavailable capabilities with a precise reason. Do not falsely label native read-only NTFS as writable.
- If an underlying provider cannot work on this host, collect the concrete evidence, attempt reasonable compatible integration alternatives, and continue the independent app work. Do not silently change to a proprietary engine or hide the blocker.
- Test the installed helper/signing arrangement and backend dependency paths, not just an app launched from Xcode. Personal use removes distribution work; it does not remove peer authentication or device identity checks.
- Give short progress updates about decisions, demonstrated behavior, and remaining uncertainty. Avoid repeated unchanged status messages.

## Authorization boundaries that matter

The owner authorizes implementation of this personal app and the new implementation chat. No particular physical drive has been authorized for destruction. Source edits, builds, read-only investigation, and contained fixture tests can proceed. A destructive physical test requires an exact identified sacrificial target and scope. Preserve existing target authorization while it remains valid and unchanged; do not repeatedly ask for the same approval.

Use supported user-visible provider/helper setup. When macOS requires credentials, an approval, Recovery action, or reboot, prepare the concrete setup and explain the exact required user action. Do not disable SIP/Gatekeeper, secretly alter system security settings, or invent successful installation. Do not let a setup blocker stop unrelated implementation. Never use the system disk, a backup disk, or an attached user drive as an automated fixture.

Unknown existing filesystem contents can be erased only through a separately confirmed whole-device operation on an independently eligible physical target. A failed probe never means empty. NTFS dirty/hibernated/BitLocker states block preserved-content writing/unlocking; they do not authorize repair or removal of Windows hibernation data.

## Skills and section-specific context

Project skill paths are relative to this repository:

| Skill | Load for jobs | Core context |
| --- | --- | --- |
| `.agents/skills/mac-ntfs-disk-safety/SKILL.md` | J0, J2, J3, J4, J5, J7 | Identity, target protection, scope, commit/cancel, detach and eject |
| `.agents/skills/mac-ntfs-filesystem-provider/SKILL.md` | J0, J4, J5, J7, J8 | Engine/bridge identity, format capabilities, mount semantics, dirty-state policy |
| `.agents/skills/mac-ntfs-helper-security/SKILL.md` | J0, J3, J4, J5, J8 | Local signing, authenticated XPC, authorization, trusted artifacts, service lifetime |
| `.agents/skills/mac-ntfs-transfer-integrity/SKILL.md` | J6, J7 | Copy confinement, limits, publication/conflicts, metadata, verification and cleanup |

Installed platform guidance known at handoff creation:

| Skill and local source | Load when |
| --- | --- |
| `swift-development` — `/Users/terry/.codex/skills/swift-best-practices/SKILL.md` | All Swift implementation; use project/user platform scope over generic minimum-OS advice |
| `swiftui-specialist` — `/Users/terry/.agents/skills/swiftui-specialist/SKILL.md` | J1/J7 UI, then its specific dataflow/structure/ForEach/localization references |
| `swiftui-whats-new-27` — `/Users/terry/.agents/skills/swiftui-whats-new-27/SKILL.md` | SDK 27 behaviors, deprecations, macros, and new API adoption |
| `swift-concurrency-expert` — `/Users/terry/.codex/skills/swift-concurrency-expert/SKILL.md` | J2/J3/J5/J6 callback/task/actor isolation and strict-concurrency diagnostics |
| `swiftui-performance-audit` — `/Users/terry/.codex/skills/swiftui-performance-audit/SKILL.md` | J7 measured stalls, excess updates, or UI responsiveness investigation |
| `modernize-tests` — `/Users/terry/.agents/skills/modernize-tests/SKILL.md` | J2/J7 test design where its Swift Testing guidance applies |

These external skills are optional environment resources, not copied into the repository. Read the selected entrypoint and only the references relevant to the current section. If a path moved, locate its available counterpart. The project remains self-contained through its architecture and local skills; do not install global skills or use unrelated PXEase/game-porting workflows.

## Jobs and acceptance criteria

### J0 — Prove the local backend and privilege assumptions

**Context:** architecture sections 2–5 and 11; filesystem support in full; privileged operations sections on local deployment, identity, and backend execution; roadmap M0; all relevant provider/helper/disk skills.

Read-only inspect actual NTFS tooling, macFUSE version/backend, linked libraries, architecture, host compatibility, and signing availability. Determine a trusted reproducible NTFS-3G package/build. Prefer a proven FSKit backend where the exact integration works; evaluate the supported kernel backend where necessary rather than assuming either one works on macOS 27. Establish the exact local setup and approval requirements.

Prove a minimal provider workflow on an explicitly owned disposable image: format, mount read-write, user-context byte writes, flush, unmount, and independent verification. Prove helper mutual authentication, scoped authorization, target identity and exclusion with fake/image targets. Record gaps without using real disks as shortcuts.

**Done when:** actual local integration and trust contracts have evidence, or the precise blocker is documented alongside completed independent app work. A package name or successful compile is not NTFS readiness.

### J1 — Scaffold the native app and fixture-based UI

**Context:** architecture sections 1–6; roadmap M1; AGENTS Swift/UI conventions; Swift development and SwiftUI specialist guidance.

Create a normal Xcode project with app/helper target structure, shared schemes, local Swift package, macOS 27 deployment, strict Swift 6 checking, and actual documented build/test commands. Implement native window/sidebar/details, fixture-driven device rows, stable selection, capability reasons, provider readiness, activity, settings, format and transfer screens. Use small views and feature-specific MainActor Observation models. No raw tool invocation from views.

**Done when:** the app builds/runs, UI fixtures exercise empty/error/multiple-device states, accessibility and keyboard use work, and mutation controls remain disabled unless a real qualified service is ready.

### J2 — Implement disk discovery, domain policy, and plans

**Context:** architecture sections 4–5 and 7–8; privileged identity/protection sections; validation sections 2–3; disk-safety and Swift concurrency skills.

Build Disk Arbitration/IOKit discovery, attachment epochs, physical/partition/APFS ancestry, current mount identities, explicit operation scopes, and capability decisions. Protect internal/startup/recovery/configured or active Time Machine and backup-role volumes with physical-ancestor deny propagation. Do not confuse existing unsupported contents with an unknown physical topology.

Implement pure plan/state policies and meaningful Swift Testing fixtures for hot-plug name reuse, cloned UUIDs/serials, APFS backing stores, backup siblings, geometry arithmetic, stale plans, and cancel/commit boundaries.

**Done when:** discovery is live and read-only, identity/policy tests pass, and eligibility never relies on UI flags, a label, or `diskN` alone.

### J3 — Implement the locally signed privileged helper

**Context:** privileged operations in full; architecture sections 3–5, 7, 10–11; validation sections 4–6; helper-security and disk-safety skills.

Implement ServiceManagement setup/status, tested local signing, public mutual XPC peer enforcement, bounded schemas, protocol negotiation, scoped Authorization Services rights, immutable expiring plans, idempotency, durable journal, locks, sequenced events, status recovery, and a closed operation API. Keep root execution paths and dependencies protected. No generic command runner or root file-copy endpoint.

Define provider process/mount lifetime independent of UI; handle helper restart, logout, update, removal, and crash without replaying writes or killing live filesystems to satisfy UI cancellation.

**Done when:** authenticated installed-helper tests and rejection cases pass, forged/stale requests fail, reconnect does not duplicate work, and no physical erase was needed to test the privilege boundary.

### J4 — Implement native format/mount/eject providers

**Context:** filesystem matrix/scopes/geometry; architecture sections 7–8; privileged execution contract; roadmap M3; disk-safety, provider, and helper skills.

Implement qualified FAT32/exFAT/APFS/HFS+ output operations through Apple-supported paths. Handle whole-device erase versus simple-partition reformat explicitly, preserve siblings and extents for the latter, unmount normally, mark the destructive boundary, verify resulting structures, and distinguish format success from mount success. Add mount/unmount/eject and Finder opening.

**Done when:** owned-image tests and safety/failure scenarios pass; physical behavior remains unclaimed until authorized sacrificial-media checks pass.

### J5 — Implement NTFS formatting and Finder-visible writing

**Context:** filesystem support in full; architecture sections 7–8 and 11; mount supervisor/trusted backend design; validation NTFS interoperability; provider/helper/disk-safety skills.

Integrate the exact proven NTFS-3G/macFUSE combination. Pin supported options; qualify no-repair behavior and refuse dirty/hibernated/unsupported writes. Coordinate switching from Apple's existing read-only mount without overlapping writers or force unmount. Observe actual mount provider/mode/owner and keep the mount served when the GUI exits. Format NTFS includes a valid partition layout and filesystem creation; neither one substitutes for the other.

**Done when:** both Finder and the app can write on the qualified local stack, verify bytes, cleanly eject/reconnect, and pass the required Windows round trip. If Windows/media is unavailable, state that exact unverified gate; do not invent a pass.

### J6 — Implement user-context copying and integrity

**Context:** architecture section 9; transfer validation cases; transfer-integrity skill; Swift concurrency guidance.

Implement native source selection/drop, destination mount anchoring, incremental enumeration, limits/free-space estimates, FAT32/name/case/Unicode checks, conflict handling, bounded workers, temporary siblings, safe publication, optional verification, metadata reporting, progress, and cancellation. Originals remain intact. Replacement must satisfy the documented publication contract or fall back to keep-both/skip/conflict; an identity check followed by rename is not compare-and-replace.

**Done when:** source changes, destination disappearances/replacements, no-space, unsupported metadata, links, late conflicts, and interrupted cleanup have tested truthful outcomes. No root copying and no writes into an abandoned mountpoint.

### J7 — Integrate UX, test failures, and measure behavior

**Context:** architecture UX/errors/performance; validation plan in full; roadmap M5/M6; relevant local skills and SwiftUI/Testing guidance.

Wire real services into the native app, preserve fixture/previews for development, finish format review and state-specific cancellation, copy receipts, helper/provider setup explanations, activity recovery, accessibility, and local diagnostics. Run appropriate unit/integration/UI checks and fix real failures. Measure responsiveness and copy throughput against a same-device baseline; do not invent target results.

Use independent Astra Ultra review of raw-device safety, XPC trust, asynchronous resource lifetime, and transfer publication. Keep code and documentation aligned with the final behavior.

**Done when:** build and appropriate tests pass, UX reports actual state, and the evidence distinguishes implemented features from unqualified hardware/provider behavior.

### J8 — Install the personal build and complete the handoff

**Context:** architecture section 11; privileged local setup; validation local-install/readiness gates; roadmap M6; helper/provider skills.

Prepare/install the locally signed app/helper and protected provider artifacts through the tested setup. Complete system-owned user approvals where required. Document exact versions, local build/launch/update/uninstall commands, supported operations, known limitations, and evidence. Requalify affected integration after OS/SDK/provider changes.

No public installer, distribution entitlement project, notarization service, Intel build program, cloud component, or commercial publishing work is required. Do not erase a real drive until its exact target/scope is authorized.

**Done when:** the owner can launch the app locally and use the verified workflows, or the remaining external/system/hardware dependency is precisely identified after all independent implementation has been completed. Report the final installed location and actual tests, not a capability promise.

## Required final implementation report

State what works, where the app is installed or how to run the built app, the actual build/test commands and outcomes, exact NTFS engine/bridge/backend identity, observed writable/Finder behavior, and remaining unverified cases. Keep real-data safety and model-setting claims truthful. Do not describe the architecture-writing session as having built or qualified the app.

## Embedded project context

The following sections contain complete source snapshots of the architecture, agent instructions, skill catalog, supporting plans, and every project-local skill at handoff time. Paths and hashes identify their origins. Fenced contents are literal source documents; relative links inside them resolve from their original source file. Consult live files first if work has continued since these snapshots were created.

### Source snapshot: AGENTS.md

Live source: [AGENTS.md](AGENTS.md)

SHA-256: `cd1639bee84b2ff6f80f380dafb66df8df872c09fca5f6762bf2419a4d2fd53f`

````markdown
# Instructions for agents and contributors

## Project intent and current state

Mac NTFS is a **personal-use native Swift macOS GUI**, not a redistribution project. The goal is to format eligible external HDDs/SSDs/USB drives/cards, mount supported filesystems, copy files—including to NTFS—and eject safely. NTFS-3G with a compatible local macFUSE installation is the first NTFS integration candidate. The engine is open source; macFUSE has separate terms. Do not turn private local use into a commercial packaging or new filesystem-driver project.

The repository currently contains architecture and project skills only. No app, helper, package manifest, executable backend, test suite, or build scheme exists. Do not claim that an implementation or disk operation has been tested. The directory layout in the architecture is a proposal.

Observed development host on 2026-09-26: macOS 27.0 (`26A428`), `arm64`, Mac16,8; Xcode 27.0 (`27A5252f`); Swift 6.4 (`swiftlang-6.4.0.33.1`, `clang-2100.3.33.1`). Target macOS 27 first and use Swift 6 language mode with complete concurrency checking. Provider compatibility is unqualified. Record/recheck actual versions after toolchain or OS updates; do not infer stability or compatibility from a version number.

## Read the relevant design

- Start with [README.md](README.md) and [ARCHITECTURE.md](ARCHITECTURE.md).
- Use [skills.md](skills.md) to select only the project skills relevant to the change.
- Read [filesystem support](docs/filesystem-support.md) for formats, NTFS integration, limits, and capabilities.
- Read [privileged operations](docs/privileged-operations.md) for helper, XPC, authorization, device identity, and operation lifetime.
- Read [validation plan](docs/validation-plan.md) for meaningful test cases and evidence.
- Use [implementation roadmap](docs/implementation-roadmap.md) for sequencing; do not build UI promises around an unproven NTFS backend.

User instructions control scope. Keep documents synchronized when decisions change. Where the architecture is deliberately unresolved, run the smallest relevant feasibility check and record the observed result rather than inventing an API or claiming support. Do not add approval gates to ordinary documentation, refactoring, builds, or safe fixture tests.

## Architecture boundaries

1. SwiftUI/AppKit GUI runs as the signed-in user. Feature-specific `@MainActor @Observable` models own presentation state. Views never invoke raw disk tools.
2. Pure domain values/policies remain independent of UI, privilege, and process execution. Use explicit immutable `Sendable` values across isolation and process boundaries.
3. Discovery uses Disk Arbitration/IOKit and attachment generations. The privileged helper independently discovers and validates targets; UI eligibility is advisory.
4. The ServiceManagement helper exposes bounded, versioned, typed operations over authenticated XPC. Root file copying, arbitrary commands, and arbitrary executable/mount paths are forbidden interfaces.
5. Providers advertise format/read-only/read-write capabilities separately. A mounted path or installed tool does not establish writable NTFS support.
6. The helper supervises disk operations and provider lifetime beyond a GUI disconnect. The user-context transfer service handles ordinary files.
7. The default v1 scopes are whole-disk erase and existing simple-partition reformat. Preserve sibling extents and partition-map geometry for the latter; any necessary target type metadata change must be explicit in the reviewed plan. APFS container editing, internal disks, repair, cloning, conversion, and secure erase are excluded.

Use the smallest number of modules that preserves these boundaries. Do not add web views, Electron, React, a cloud service, a plugin marketplace, or a dependency-injection framework without a concrete requirement.

## Disk-operation invariants

- A BSD name, label, mount path, UUID, or USB serial alone is not device identity. Bind work to a current helper-issued attachment/generation plus independently discovered topology, and revalidate at use.
- Internal, system, startup, recovery, backup, ambiguous, or unsupported physical backing stores are ineligible. External does not mean safe; macOS can boot from external media.
- A format plan identifies the exact device, operation scope, affected descendants, scheme, filesystem, label/options, provider build, expiry, and client/session. A changed target or plan invalidates its confirmation.
- Unmount all affected descendants normally; refuse busy media. No force-unmount shortcut. App locks and `DADiskClaim` are cooperative controls, not proof of universal raw-device exclusion.
- Persist the irreversible boundary before the first potentially destructive provider call. Once committed, cancellation is provider-specific; never kill a formatter merely to stop a progress UI.
- Treat interrupted results as uncertain until independently observed. Never automatically replay an erase, repair, or writable mount after a crash.
- Deny NTFS writing on dirty, hibernated, encrypted, unsupported, or unknown state. Explicitly review NTFS-3G's recovery defaults; qualify `norecover` behavior. Do not use `remove_hiberfile`, forced recovery, `ntfsfix`, or private Apple NTFS-write workarounds.
- File copying remains unprivileged and bound to the destination mount identity. Never write to a stale `/Volumes/...` directory after a volume disappears, or clean up files on a replacement attachment.

## Authorization and local setup

Writing architecture, implementing software, and running non-destructive tests do not authorize formatting a physical device. Physical destructive tests require a concrete identified sacrificial target and authorized scope. Existing explicit authorization applies while those facts remain unchanged; do not repeatedly ask for the same approval. A vague “test it” or a historical `diskN` is not a target binding.

Documentation work does not require installing a driver, registering a daemon, changing security settings, or attaching/formatting media. During implementation, make any required setup concrete and explain which system action is needed. Use supported local signing and ServiceManagement mechanisms; do not weaken helper authentication to avoid diagnosing setup.

Use public `NSXPCConnection.setCodeSigningRequirement(_:)` or another verified public mechanism for message-bound peer checks. Do not invent a public `NSXPCConnection.auditToken` property, use a private selector, or rely on a PID-to-process lookup alone. Code identity and authorization rights are separate requirements.

Root may execute only allowlisted, validated artifacts from protected locations with protected runtime dependencies. A user-writable app bundle, Homebrew prefix, downloads folder, or client-provided hash/path is not a privileged trust anchor. No shell interpolation, PATH lookup, inherited injection environment, or arbitrary command flags.

Personal use does not require a public installer, notarization pipeline, paid Developer ID distribution identity, universal binary, SBOM program, or public update server. It does require a tested local signing/trust arrangement and a provider that works on this Mac. Do not disable SIP or Gatekeeper as an integration shortcut. Any provider-specific Recovery/security setup remains a visible system prerequisite, never an automated hidden step.

## Swift and native UI conventions

- Use current public Swift/macOS APIs verified against the selected SDK. Match availability to the macOS 27 deployment target; do not assume a new API solves an untested integration problem.
- Prefer SwiftUI with small dedicated views, stable model identities, native navigation/sheets/menus, string catalogs, semantic accessibility, and AppKit for system interactions.
- Keep synchronous disk/process/file I/O away from MainActor and the cooperative concurrency executor. `async` alone does not move blocking work to a background thread.
- Give every task, stream, XPC connection, child process, file descriptor, and mount a clear owner and termination/recovery policy.
- Use explicit cancellation boundaries and exactly-once continuation completion. Do not hide concurrency errors using broad `@unchecked Sendable`, `nonisolated(unsafe)`, semaphores, or detached tasks.
- Inject protocols at real OS/process boundaries. Do not create a protocol, actor, or view model for every trivial value or stateless function.
- Use structured errors and truthful progress. “Formatted,” “Mounted writable,” “Copy complete,” and “Safe to remove” are different outcomes.

When relevant platform skills are available, use Swift development and the appropriate Apple SwiftUI/concurrency references. Their absence on another machine does not make the repository unusable; the project skills below are self-contained through their linked design documents.

## Validation and evidence

There are no build/test commands yet. Do not run imaginary schemes or fabricate results. When the project is scaffolded, document actual commands, toolchain, and shared schemes in README.

Use Swift Testing for pure policies/state transitions and XCTest/XCUIAutomation for UI flows. Test high-impact invariants rather than mirroring implementation details. Image integration tests must be opt-in, create/identify their own disposable fixtures, and refuse arbitrary paths/devices. Default automation must never erase physical disks. Use fake graphs for protected-disk negative tests.

Before trusting writable NTFS, test the exact engine/bridge/backend on this host, normal Finder writes, dirty/hibernated refusal, disconnect/lifetime cases, clean eject, and Windows read/write/check round trips. Mocks, successful builds, format exit codes, and screenshots do not establish filesystem integrity.

For documentation changes, check links, consistency, status labels, and skill frontmatter. Do not create an application test suite solely to test prose. Report what changed, what was actually checked, and any unresolved compatibility issue. Maintain a distinction between **observed host fact**, **upstream statement**, **proposed design**, and **passed local test**.

## Collaboration and file ownership

Parallelize independent UI, provider research, tests, and documentation with clear file ownership. Coordinate shared domain/IPC/state-machine changes before editing them from multiple agents. Keep work in the current suitable checkout, preserve unrelated changes, and do not publish or commit unless requested or already authorized.

For the implementation handoff requested in this session, the user explicitly selected **GPT-6 Astra with Ultra reasoning** (`gpt-6-astra`, `ultra`) for execution, including delegated implementation/review work. Configure the actual chat/agent controls accordingly and do not silently substitute another model or effort. Text inside a prompt is not proof that a chat's runtime settings changed; verify where the platform exposes them.

The canonical instruction filename is `AGENTS.md`; the requested skills catalog is `skills.md`. Avoid case-only duplicates, which do not coexist reliably on common macOS filesystems.
````

### Source snapshot: skills.md

Live source: [skills.md](skills.md)

SHA-256: `2ee317bb53c5f942248a49abc311fb68074e8572c167217039c0b20c2acd020f`

````markdown
# Project skills

These repository-local skills capture the disk-specific decisions that general Swift guidance will not supply. Read the matching `SKILL.md` when its trigger applies; they link to the architecture for details. This catalog is documentation, while each `.agents/skills/<name>/SKILL.md` is an actionable skill entrypoint.

The app is for personal use on the observed macOS 27 Apple silicon host. The NTFS baseline is NTFS-3G with a compatible local macFUSE installation. No skill grants permission to erase a real device or introduces a public-distribution requirement.

## Local skills

| Skill | Use it for | Main result |
| --- | --- | --- |
| [mac-ntfs-disk-safety](.agents/skills/mac-ntfs-disk-safety/SKILL.md) | Disk discovery/identity, eligibility, format scope, operation plans, cancellation, hot-plug, mount/eject admission | Exact target/scope contract and tested state transitions |
| [mac-ntfs-filesystem-provider](.agents/skills/mac-ntfs-filesystem-provider/SKILL.md) | NTFS-3G/macFUSE, native format adapters, provider setup, capabilities, geometry, mount semantics, compatibility | Qualified capability decision tied to actual provider/host state |
| [mac-ntfs-helper-security](.agents/skills/mac-ntfs-helper-security/SKILL.md) | ServiceManagement, XPC, authorization, local signing/setup, trusted execution, journal and worker lifetime | Narrow privilege boundary with verified peer/target/artifact trust |
| [mac-ntfs-transfer-integrity](.agents/skills/mac-ntfs-transfer-integrity/SKILL.md) | In-app copies, verification, FAT32 limits, filenames, conflicts, metadata, partial files, cancellation | User-context transfer with truthful per-item outcomes and no stale-mount writes |

Apply multiple skills only where the change crosses their boundaries. A SwiftUI layout change does not need all four. A format action usually needs disk safety and helper security; a new NTFS mount integration usually needs filesystem provider, helper security, and the relevant disk-safety sections.

## Complementary platform guidance

When installed in the development environment, these existing skills are useful. They are optional environment resources, not vendored dependencies or absolute paths required to work on this repository.

| Guidance | Relevant work |
| --- | --- |
| `swift-development` | Swift API design, language mode, isolation, resource ownership |
| `swiftui-specialist` | Native view composition, Observation, stable lists, localization |
| `swiftui-whats-new-27` | Verify SDK 27 behavior/deprecations when adopting those APIs |
| `swift-concurrency-expert` | Actor/task/callback races or strict-concurrency diagnostics |
| `swiftui-performance-audit` | Measured main-thread stalls or excessive UI invalidation |
| `modernize-tests` | Swift Testing design or migration when test code exists |

Use Apple's public documentation and the selected SDK for concrete API availability. Do not copy project-specific PXEase instructions into this unrelated app. A new skill is justified by a repeated decision or failure mode, not just by a new folder or feature.

## Skill maintenance

- Keep each entrypoint scoped to its domain; preserve the personal-use context and existing task authorization.
- Put shared requirements in the architecture and link to them rather than reproducing long policies in every skill.
- Record a provider/OS-specific finding with version and evidence; do not convert one failure into a universal limitation.
- Change capability or operation policy in both the canonical design and the relevant tests/skill when implementation evidence justifies it.
- Validate `name`/`description` YAML frontmatter, relative links, and realistic behavior after substantive changes. The skill creator's `quick_validate.py` can check structural validity when available; independent scenario review checks the decisions it cannot test.

New project skills belong here under `.agents/skills/`. Do not install or alter global user skills as part of ordinary repository work.
````

### Source snapshot: README.md

Live source: [README.md](README.md)

SHA-256: `28db95fe6c1fb925beb4e8e372c18b91fecc631120e16f2a2922168437b96bd0`

````markdown
# Mac NTFS

A planned native Swift macOS application for personal use: format external drives, mount supported filesystems, and copy files to them—including NTFS when a qualified write provider is available. Public redistribution is outside the current scope.

**Current status: architecture and contributor instructions only.** There is no application, helper, filesystem provider, build target, or completed hardware qualification in this repository yet. The working product name is **Mac NTFS**.

## Product direction

- Native SwiftUI desktop interface with AppKit integration where needed.
- Format eligible external HDDs, SSDs, USB drives, and SD cards as NTFS, FAT32, exFAT, APFS, or Mac OS Extended, subject to each provider's capabilities.
- Mount, unmount, safely eject, open in Finder, and copy files with visible progress and error reporting.
- Use Apple's filesystem support for native formats; start NTFS integration with the open-source NTFS-3G engine and a compatible local macFUSE installation.
- Keep administrative work in an authenticated, narrowly scoped helper. Ordinary browsing and copying run as the signed-in user.

“Any drive” is a product aspiration, not a compatibility guarantee. The first usable build targets eligible external physical drives. Internal/system disks, unsupported storage layouts, encrypted NTFS access/unlocking, and unsafe write mounts are excluded. An explicitly confirmed whole-device erase can replace unsupported or encrypted existing contents when the physical device and output format are independently eligible. macOS normally mounts NTFS read-only; SwiftUI alone cannot add NTFS write support. The NTFS provider must pass compatibility and integrity checks on this Mac before it handles valuable data. macFUSE has separate licensing from NTFS-3G; the complete stack is not described as wholly open source.

## Documentation

| Document | Purpose |
| --- | --- |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Product scope, native UX, modules, data flow, operation models, copy behavior, and decisions |
| [Filesystem support](docs/filesystem-support.md) | Capability matrix, open-source NTFS options, dependency constraints, and qualification gates |
| [Privileged operations](docs/privileged-operations.md) | Helper installation, XPC authentication, authorization, device identity, and destructive-operation safety |
| [Validation plan](docs/validation-plan.md) | Unit/integration/UI tests, sacrificial-media tests, Windows interoperability, and personal-use acceptance |
| [Implementation roadmap](docs/implementation-roadmap.md) | Dependency-ordered milestones and acceptance criteria |
| [AGENTS.md](AGENTS.md) | Repository instructions for coding agents and contributors |
| [skills.md](skills.md) | Project skill catalog and guidance on when to use each skill |
| [MASTER_PROMPT.md](MASTER_PROMPT.md) | Complete implementation handoff: work packages, per-job context, and embedded snapshots of all project instructions and skills |

## Proposed platform

Target this Mac first: **macOS 27.0 (26A428), Apple silicon (Mac16,8), Xcode 27.0 (27A5252f), Swift 6.4**, observed on 2026-09-26. Use Swift 6 language mode, SwiftUI, Foundation, Disk Arbitration, IOKit, ServiceManagement, and Security. Build and install locally with a tested signing setup for the app/helper. Developer ID distribution, notarized installers, Intel builds, and a public update service are not requirements. NTFS compatibility with this exact host is not yet established.

There are no setup or build commands yet. The roadmap defines the first implementation steps; no disk needs to be erased to review or extend these documents.
````

### Source snapshot: ARCHITECTURE.md

Live source: [ARCHITECTURE.md](ARCHITECTURE.md)

SHA-256: `a0cf7273c327fde3a5c2198baed69e1a3838da50f140372f10f2f1d8e3fa2db0`

````markdown
# Mac NTFS architecture

Status: proposed design, not an implemented or qualified product. Written 2026-09-26. The user's chosen direction is a native Swift macOS GUI with an **open-source baseline for NTFS support**, built **for personal use, without redistribution**. Prefer an existing NTFS-3G/macFUSE integration over creating a filesystem driver.

## 1. Goals and boundaries

Provide one understandable place to select an external disk, see what it contains, choose a supported format, mount a volume with an explicit access mode, copy files, and eject safely. Native Finder access is essential: a successfully mounted writable NTFS volume should support ordinary file access by other applications, not just an app-specific upload API.

The interface and application orchestration are Swift. Existing filesystem implementations may contain C or other languages and run in separate processes or OS-managed components. A pure Swift reimplementation of NTFS is outside this project.

### First complete personal build

| Included | Boundary |
| --- | --- |
| Enumerate external USB, Thunderbolt, and other OS-exposed physical block devices | A connection type alone does not establish eligibility; topology and media properties must be understood |
| Identify HDDs, SSDs, flash drives, SD cards, partitions, and volumes | Hardware details may be absent or unreliable; display unknown rather than fabricate |
| Erase an eligible whole disk and create one data volume | Show every affected partition/container; include provider-required reserved partitions in the plan |
| Format an eligible existing standalone partition | Preserve its partition map; resizing, APFS container surgery, and partition editing are excluded |
| FAT32, exFAT, APFS, Mac OS Extended, and NTFS choices | Enable only combinations qualified for the selected device and installed provider |
| Mount read-only or read-write, unmount, eject, and open in Finder | NTFS read-write requires a qualified third-party implementation |
| Copy files/folders to writable mounted volumes | Copy, not move; preserve originals and report compatibility or metadata losses |
| Local operation history and redacted diagnostic export | No account, cloud service, or automatic telemetry required |

Internal disks are visible only in a clearly separated, non-actionable information view if useful; v1 never formats or changes their mount state. Reject boot/system/recovery storage, configured or active Time Machine destinations and identified APFS backup-role volumes, unknown ownership, unsupported RAID/Fusion/multi-store topology, network shares, and read-only hardware. Resolve protected backup volumes to their physical ancestors, protecting sibling partitions too. Disk images are test fixtures through a separate test harness, not generally eligible production targets. Never infer that an external disk is safe: macOS can boot from an external disk.

Not in v1: BitLocker unlock, NTFS encryption/compression administration, repair of corrupted filesystems, removal of Windows hibernation state, in-place filesystem conversion, secure erase, cloning, bootable installer creation, arbitrary partition editors, background auto-mount on attachment, or a proprietary NTFS driver. Quick formatting does not securely destroy prior data; the erase UI states this.

Unsupported existing filesystem contents do not themselves prohibit whole-device erase. A known eligible external device containing ext4, ReFS, BitLocker, or unreadable filesystem data may be deliberately erased into a supported output format after physical topology/protection checks and explicit whole-device confirmation. Display inaccessible contents as unknown, not empty. Encryption unlock and safe writing to the old filesystem are separate capabilities. Unknown physical topology still blocks erasure; selected-partition reformat additionally needs a qualified partition/type-handling path.

## 2. Architecture decisions

| Decision | Reason and consequence |
| --- | --- |
| SwiftUI desktop app, with AppKit bridges | Native windows, menus, keyboard behavior, file panels, drag-and-drop, Finder, and accessibility |
| macOS 27 target; Swift 6.4 compiler in language mode 6 | Match this Mac first; pin the exact observed builds and requalify after updates |
| Local Xcode build and local installation, with tested app/helper signing | No App Store, commercial packaging, notarization, or public updater is required for this task |
| App Sandbox disabled for this local disk-utility design | The GUI is still an ordinary user process; TCC and filesystem access restrictions still apply |
| Separate ServiceManagement daemon with authenticated XPC | Root access is isolated from UI, arbitrary file copy, and general scripting |
| Native providers for Apple's supported formats | Prefer documented OS operations and structured results over new filesystem code |
| NTFS-3G with a compatible locally installed macFUSE is the first integration candidate | Open-source engine preference and practical personal setup; qualify the selected bridge/backend on macOS 27 |
| Provider capabilities are runtime data | Installation, OS, architecture, license, health, media geometry, and volume state all affect availability |
| No private Apple NTFS-write workaround | Do not depend on unsupported mount flags or system modifications |
| Explicit operation state machine and durable helper journal | User-facing progress, reconnect, idempotency, and crash recovery must agree |
| First version serializes app-managed disk mutations globally | Reduces multi-device failure complexity; later concurrency requires evidence and topology-aware scheduling |
| No destructive operation resumes automatically after a crash | An interrupted formatter may have already modified media; rediscover and require a new plan |

For provider alternatives and applicable personal-use terms, see [Filesystem support](docs/filesystem-support.md). macFUSE has a different license from NTFS-3G, so describe the engine as open source without claiming the entire bridge stack is. Redistribution restrictions are future considerations, not a blocker imposed on this personal project.

Read-only inspection found macOS 27.0 build `26A428`, architecture `arm64`, hardware model `Mac16,8`, Xcode 27.0 build `27A5252f`, and Swift 6.4 (`swiftlang-6.4.0.33.1`, `clang-2100.3.33.1`). These are development-host facts, not proof of provider support or a statement that the toolchain is a stable public release. There is no current requirement to support older macOS versions or Intel Macs.

## 3. Processes and trust boundaries

```mermaid
flowchart TB
    Person[User] --> UI[Native SwiftUI app]
    UI --> State[MainActor presentation models]
    State --> Catalog[Disk catalog and capability resolver]
    Catalog --> DA[Disk Arbitration and IOKit]
    State --> Transfers[User-context transfer service]
    Transfers --> VFS[Mounted filesystem]
    State --> Client[Typed helper client]
    Client <-->|Authenticated versioned XPC| Helper[Privileged helper]
    Helper --> Policy[Identity and authorization policy]
    Policy --> Ops[Operation coordinator and journal]
    Ops --> Native[Allowlisted Apple disk operations]
    Ops --> NTFS[Qualified NTFS formatter and mount supervisor]
    NTFS --> Bridge[Qualified filesystem bridge]
    Bridge --> VFS
    Native --> Device[Eligible block device]
    Bridge --> Device
    Finder[Finder and other user apps] --> VFS
```

The diagram shows logical components, not a promise that every box needs a package or process. The GUI catalog is advisory. Before any privileged action, the helper discovers the target independently and applies its own policy. The UI cannot grant eligibility by setting a Boolean.

The NTFS mount worker's privilege model depends on the selected bridge. Open/configure the device with the least privilege its supported API permits, then drop unnecessary privileges where feasible. Record unavoidable root work and its attack surface during provider qualification. Never assume a provider process can be killed when the app quits: an active filesystem may still serve Finder I/O.

## 4. Proposed repository and module structure

The following is the **future implementation layout**; these targets do not exist yet. Keep a single Xcode app project with shared schemes for the application and daemon, and a local Swift package for reusable/testable modules. Do not introduce a project generator until there is a concrete need.

```text
MacNTFS.xcodeproj/
App/
  MacNTFSApp.swift
  Composition/                 Dependency construction and service lifetime
  Features/
    Devices/                   Sidebar, details, capabilities
    Format/                    Scope, options, review, progress
    Mount/                     Access mode and provider readiness
    Transfers/                 Copy plans, conflicts, progress
    Activity/                  Operations, failures, diagnostics
    Settings/                  Provider status and preferences
  Resources/                   Assets and string catalogs
Helper/
  Service/                     XPC listener and authenticated sessions
  Policy/                      Authorization and target eligibility
  Operations/                  Durable operation coordinator
  Providers/                   Root-side execution adapters
  Persistence/                 Journal and mount ownership records
Packages/MacNTFSCore/
  Package.swift
  Sources/
    DiskDomain/                Immutable values and pure policies
    DiskDiscovery/             DA/IOKit adapters
    FilesystemProviders/       Capabilities and provider manifests
    OperationContracts/       IPC DTOs, versions, bounded decoding
    HelperClient/              XPC client and reconnection
    TransferKit/               User-context copy implementation
  Tests/                       Swift Testing suites and fixtures
Tests/
  AppUITests/                  XCTest/XCUIAutomation
  HelperIntegrationTests/      Installed test helper; disposable images
  ProviderQualification/       Reproducible evidence harness
Configuration/                 Entitlements, build configs, launchd plist
LocalSetup/                    Local signing, trusted backend setup, version manifest
docs/
.agents/skills/
```

Dependency direction: `DiskDomain` has no SwiftUI, XPC, process-launch, or disk-mutation dependencies. `OperationContracts` depends only on shared value/schema definitions. Discovery and providers depend on the domain, never on app views. The helper imports neither SwiftUI nor TransferKit. App composition injects concrete services; views use presentation models and typed actions. Share validation rules for usability, but enforce them independently in the helper. Do not share a generic privileged process runner with the app.

### Ownership and concurrency

| Component | Isolation and responsibilities |
| --- | --- |
| `AppSession`, device/format/transfer presentation models | `@MainActor @Observable`; small feature-specific state, immutable snapshots, no blocking I/O |
| `DiskCatalog` | Actor owning the attachment registry, generations, normalized topology, and snapshot stream |
| `CapabilityResolver` | Pure policy over snapshots and provider status; no hidden installs or I/O |
| `HelperConnection` | Explicit connection lifecycle and request correlation; bridge XPC callbacks exactly once |
| Helper `OperationCoordinator` | Actor owning admissions, locks, state transitions, authorization bindings, and journal updates |
| `MountSupervisor` | Helper-owned mount worker lifecycle, access mode, health, user/session ownership, clean shutdown |
| `TransferCoordinator` | User-process actor scheduling jobs, checkpoints, conflicts, and cancellation |
| Process and copy workers | Bounded blocking-I/O executor or dedicated worker process; not MainActor or actor executors blocked by synchronous I/O |

Bridge Disk Arbitration/IOKit C callbacks on defined queues into Sendable value snapshots. Do not move unreviewed raw framework objects across isolation boundaries. Use structured task ownership and explicit shutdown; an actor does not itself create a background I/O thread. The UI consumes coalesced progress at a bounded cadence and fetches a full snapshot after event gaps.

## 5. Domain model and contracts

These names describe contracts, not compiled Swift declarations.

| Value | Required information |
| --- | --- |
| `DiskIdentity` | Helper-issued attachment ID and generation; current BSD name as a locator; media registry identity, transport/location, serial if present, size, sector geometry, whole-media parent relationship |
| `DiskSnapshot` | Discovery revision, identity, internal/removable/writable properties, topology, protected-role reasons, partitions, and unknown fields |
| `VolumeSnapshot` | Parent lineage, partition/container and filesystem UUIDs when available, filesystem type, mount identity/path, mount flags, free space, health, encryption status |
| `FilesystemKind` | Explicit supported formats/variants; case-sensitive and encrypted variants require distinct capabilities |
| `ProviderDescriptor` | Stable ID, version/build digest, source/license provenance, supported OS/architecture, implementation/bridge, health and approval state |
| `CapabilityDecision` | Operation, eligible/ineligible/unknown state, reason code, required setup, allowed schemes/geometries and limits |
| `FormatDraft` | Target selection, whole-disk or partition scope, filesystem, scheme if applicable, label, qualified options |
| `PreparedOperation` | Helper-issued single-use plan ID, canonical plan digest, target generation/topology revision, provider identity, affected descendants, authorization requirement, expiry |
| `OperationRecord` | Operation/request IDs, owning client/user, plan digest, state, event sequence, durable commit marker, outcome, bounded diagnostic references |
| `MountSession` | Mount ID/generation, target identity, owner UID, provider build, access mode, mountpoint/worker identity, health |
| `TransferPlan` | User-owned source handles/references, destination mount identity, relative destination, conflict/name/metadata policy, size estimate, verification choice |
| `TransferReceipt` | Per-item created/skipped/failed state, bytes, integrity result, metadata warnings, destination identity, and completion/ejection state |

Neither a BSD name (`disk4`) nor a volume label/UUID is sufficient identity. Names can be reused after unplugging, UUIDs can be cloned, and serial numbers can be absent or duplicated. A format plan becomes invalid after detach, topology change, helper restart, provider replacement, or expiry. Persisted identities aid diagnosis; they never authorize a future mutation.

### Conceptual helper API

| Request | Contract |
| --- | --- |
| `handshake` | Protocol/capability negotiation and mutual service identity checks |
| `snapshot` | Helper-derived disk/provider state with revision |
| `prepareFormat` | Validate a bounded draft and issue an immutable, expiring plan; no disk writes |
| `commitFormat` | Bind plan, client identity, explicit user intent, authorization, and idempotency key; revalidate and commit at most once |
| `requestMount` / `requestUnmount` / `requestEject` | Typed policy-controlled operations on an attachment/mount identity; no arbitrary mount arguments or paths |
| `operationStatus` / `eventsSince` | Reconnect to an owned operation; bounded event history with gap detection |
| `requestCancellation` | Return accepted-before-commit, deferred-to-safe-point, or unavailable with reason |
| `providerStatus` | Readiness, approved version, OS/architecture compatibility, and actionable setup reason |

The actual NSXPC interface uses explicitly whitelisted secure-coding classes or bounded versioned `Data` envelopes. Swift protocols and `Codable` values do not automatically become an NSXPC interface. Cap message sizes, string lengths, collections, and in-flight requests; reject unknown required fields and incompatible versions. Progress subscriptions can be dropped and re-established without repeating a mutation. See [Privileged operations](docs/privileged-operations.md) for the authoritative wire/security design.

## 6. Native app experience

Use a standard resizable macOS window with `NavigationSplitView`. The sidebar groups physical devices and their volumes; the detail area shows identity, capacity, filesystem, mount access, provider state, and available actions. Select stable attachment IDs, not array positions or editable labels. Device rows are small dedicated views. Keep selection and format-sheet state independent of high-frequency transfer progress.

Core screens:

1. **Devices:** empty state, live attachment/removal, disk-to-volume hierarchy, eligibility and mounted read-only/read-write status.
2. **Volume details:** free space, provider, Mount, Unmount, Open in Finder, Copy Files, and Eject. Display the observed mount mode.
3. **Format flow:** select scope, format/scheme/label, review exact affected device and all data loss, then explicit confirmation and system authorization.
4. **Copy flow:** choose or drop sources, resolve compatibility/conflicts, start, inspect progress and a per-item result summary.
5. **Activity:** durable disk operations and user transfer jobs, reconnect/recovery state, actionable errors, redacted diagnostic export.
6. **Settings:** provider readiness, version and supported system combinations, helper status, verification preference, local history retention.

Use native toolbars, sheets, menus, SF Symbols, standard materials, and semantic colors. A future Liquid Glass treatment must be availability-gated and should not alter the interaction model. No custom visual theme or animation framework is needed for the first implementation.

Format review shows model, capacity, connection/location where known, current volumes, whole-disk versus selected-partition scope, resulting scheme/filesystem, and a plain-language erase warning. Require a deliberate confirmation bound to the prepared plan; a typed drive name can supplement this but is not a security mechanism. If anything materially changes, dismiss approval and prepare a fresh plan. Label editing does not influence which device is targeted.

Keyboard access, VoiceOver labels, logical focus, non-color status distinctions, reduced-motion support, resizable layouts, and string catalogs are acceptance criteria. Format capacities with locale-aware units and distinguish decimal storage capacity from binary file sizes where relevant. Show FAT32's single-file limit before a large copy begins. Avoid unhelpful progress percentages for backend phases that do not expose measured work.

### Readiness and failures

The app remains useful in discovery mode without the helper or NTFS provider. Use precise states such as “Read-only,” “NTFS writing needs a provider,” “System approval required,” “Unsupported on this macOS version,” “Drive is in use,” and “Operation interrupted.” Setup is an explicit flow with verified artifacts and system-owned approval. Never auto-install drivers when a disk appears. Do not ask for Full Disk Access globally when a user-selected file or folder is sufficient.

## 7. Formatting lifecycle

```mermaid
stateDiagram-v2
    [*] --> Draft
    Draft --> Prepared: helper validates and plans
    Prepared --> Authorized: user confirms exact plan
    Authorized --> Acquiring: scoped right checked
    Acquiring --> Quiescing: target and descendants locked
    Quiescing --> Revalidating: ordinary unmount succeeds
    Revalidating --> Committing: current identity and exclusion proved
    Committing --> Verifying: destructive phase completed
    Verifying --> Mounting: on-disk result matches plan
    Mounting --> Succeeded: expected mount observed
    Draft --> Cancelled
    Prepared --> Cancelled
    Acquiring --> Cancelled
    Quiescing --> Cancelled
    Revalidating --> Cancelled
    Committing --> NeedsAttention: failure or interruption
    Verifying --> NeedsAttention: result uncertain
    Mounting --> NeedsAttention: formatted but mount failed
```

Validation failures at any precommit state produce a typed failure and release resources. Cancellation before commit is acknowledged only after cleanup finishes; denied/expired authorization is also a precommit outcome. An unchanged pre-existing volume may be remounted best-effort after a precommit failure, with any failure reported. A disconnect invalidates the attachment and terminates admission; a postcommit disconnect is an uncertain result.

The commit marker is persisted before the first potentially destructive provider call, including partition-map writes. This can conservatively mark a request as uncertain even if no write occurred; it must never cause automatic replay. Once commit starts, do not equate Swift task cancellation, an XPC timeout, or closing the window with permission to kill the formatter. Show “Finishing disk changes” if interruption is unsafe. A qualified backend may provide a documented safe checkpoint; otherwise wait for exit or report loss of contact without initiating another write.

Whole-disk NTFS formatting includes partition-map creation and an NTFS formatter; native partition setup is not proof that NTFS formatting succeeded. Verify the resulting topology, filesystem signature, expected capacity/label where supported, and provider result before mounting. A successful erase followed by a mount failure must say “Formatted; mount failed,” preserving the real outcome. Formatting has no rollback.

## 8. Mount, Finder, and eject lifecycle

1. Inspect the current filesystem, dirty/hibernated/encrypted state, provider capability, and target generation. Read-only and read-write are separate requested modes.
2. If NTFS is already mounted by macOS read-only, explain that switching access requires unmounting. Refuse if ordinary unmount reports busy; do not force it.
3. The helper creates or selects a safe mountpoint and starts the qualified provider with fixed, validated options. Control Disk Arbitration races through the provider's supported lifecycle; never allow overlapping mounts/writers.
4. Observe the actual mounted filesystem identity, owner, access flags, provider health, and expected path. A successful process exit or writable-looking directory is insufficient evidence of a writable NTFS mount.
5. Return a mount session to the GUI; `NSWorkspace` opens the observed URL in Finder. User-context file APIs perform copies through the normal filesystem.
6. On unmount/eject, stop admitting app copies, drain owned transfers, request flush and normal unmount through the provider, then eject the physical disk only after all descendant volumes unmount. Finder or another process may keep it busy; show that outcome.

Quitting the app stops/cleans up its own transfers at safe boundaries; it does not abruptly unmount volumes in use by Finder. Helper/mount supervisor lifetime is independent of the UI connection. On sign-out, helper update, OS shutdown, worker death, or surprise unplug, use the documented provider policy; never silently downgrade a requested read-write operation to apparent success in read-only mode. These cases are qualification requirements, not presumed bridge features.

## 9. File transfer design

Use a dedicated user-context copy service built on appropriate Foundation and native file APIs. Do not send source/destination paths to root for convenience. Select sources with native file panels or drag-and-drop; keep user-granted references as needed, handle TCC denials, and do not log source contents or full paths by default.

### Planning and execution

- Capture the destination **mount identity and attachment generation**, not just `/Volumes/Name`. Revalidate during execution; a disappeared mount must not turn into writes to an ordinary directory on the system disk.
- Anchor directory traversal to verified directory handles and filesystem identity. Avoid following symlinks in destination ancestors; use descriptor-relative operations/no-follow checks where required. Provider support for these semantics is tested. GUI preflight alone cannot prevent path races.
- Enumerate incrementally with bounded memory. Estimate total work and free space, including temporary files, replacement headroom, metadata, and files that may change while being copied. Treat estimates as advisory because other apps can write concurrently.
- Preflight destination limits: FAT32 maximum file size 4,294,967,295 bytes, filename restrictions, path length, case-folding/Unicode collisions, and provider-specific limits. Offer rename/skip choices or a different format recommendation; never silently mangle names.
- Default conflict behavior is ask, with explicit skip, keep both, or replace policies. Resolve conflicts at the actual write boundary as well as during planning. A new file appearing during the copy must not be overwritten using stale approval.
- Write each regular file to an exclusively created temporary sibling, stream in bounded chunks, close/flush as supported, verify if requested, then publish with qualified same-filesystem rename semantics. Use no-replace publication for new files. Identity revalidation followed by atomic rename is not an atomic compare-and-replace: another process can change the destination between those calls. Enable replacement under the promised identity-preservation contract only when the provider/publication mechanism proves it. Otherwise offer keep-both, skip, or a conflict result; do not delete the original first or claim that a last identity check closes the race.
- Preserve original destination files until replacement can commit safely. Folder copies are collections of per-file transactions, not one atomic operation. Completed files remain after cancellation; report partial results clearly.
- Preserve supported metadata explicitly: timestamps, modes where meaningful, extended attributes/resource forks, and relevant Finder information. NTFS/FAT32/exFAT semantics differ from APFS. Report unsupported metadata and any chosen AppleDouble policy. Do not promise NTFS ACL, alternate-stream, or sparse-file fidelity without tested provider support.
- In v1, detect symlinks, aliases, hard links, special files, and package bundles during planning. Never recursively dereference links implicitly. Copy packages as directory trees; offer an explicit skip or a supported preserve-link policy for links, with Windows portability limitations. Reject unsupported device/FIFO/socket files.
- Detect source changes using opened-file identity and before/after metadata; invalidate verification and report changed sources. A live source is not a consistent snapshot. Keep checksum verification optional and clearly scoped to bytes read and the finalized destination.
- Cancellation stops new items, reaches a safe boundary for the current item, closes handles, and removes only job-owned temporary files on the same verified mount. Cleanup after disconnect is deferred; never delete matching filenames on a newly attached volume.

Use bounded concurrency, initially one large-file stream per destination, with measured tuning later. Progress separates enumeration, copying, verification, and finalization; aggregate bytes and counts without generating an event for every buffer. `TransferKit` must not infer durable hardware persistence from a checksum or process completion. “Copy complete” and “Safe to remove” are distinct states.

Automatic transfer resumption is deferred. A future resume feature must validate source identity, partial-file ownership, destination generation, and a persisted chunk manifest; merely finding a `.partial` file is insufficient.

## 10. Storage, observability, and privacy

| Store | Owner and policy |
| --- | --- |
| App preferences | User preferences; selected verification options and display settings |
| User activity database | App Application Support; user-only permissions; bounded retention; no credentials or file contents |
| Helper journal | Root-owned Application Support location; restrictive permissions; SQLite transactions with durable commit boundaries; no arbitrary UI-supplied paths |
| Mount ownership records | Helper-private records tied to live provider/session identity; rediscovered after restart |
| Provider manifests | Locally trusted, version-pinned metadata with exact source/version/hash, applicable terms, capability allowlist, and qualification references |
| Diagnostic logs | Unified logging with privacy annotations; structured reason codes and operation IDs; bounded/redacted provider output |

Journal enough state to distinguish admitted, precommit, committed, completed, and uncertain outcomes. The helper is authoritative for privileged operations; the app stores a presentation history, not a second execution authority. On reconnect, resynchronize by operation ID and event sequence. On helper restart, reconcile live mounts and device state; expired authorization and prepared plans are discarded. Never reconstruct an erase command from an old log entry.

Define error categories: authorization denied/expired, helper unavailable/incompatible, provider absent/unapproved/incompatible, target changed/protected/busy, media read-only/removed, filesystem unsafe, insufficient space, name/metadata incompatibility, I/O failure, verification failure, and interrupted/unknown outcome. Errors contain a safe explanation, recommended next action, retry classification, and diagnostic ID. “Retry” after a destructive failure starts a newly reviewed plan.

Do not persist Authorization Services external forms, passwords, or encryption keys. Diagnostic export is user-initiated and previewable; redact serials, labels, paths, and user identifiers by default. No remote error reporting in the initial architecture.

## 11. Personal installation and updates

Build the app locally in Xcode and install it at a stable location. The app bundle contains the helper service metadata required by `SMAppService`; the local setup must establish trusted, non-user-writable execution locations for privileged provider artifacts. Details and verification belong in [Privileged operations](docs/privileged-operations.md). Root must not execute a replaceable engine downloaded into a user's directory or directly trust a writable Homebrew prefix.

Use distinct bundle/service identifiers and a tested local signing identity with explicit peer code requirements. An Apple Development identity can be used if available; qualify any alternative local signing route against ServiceManagement and XPC on this host. Paid Developer ID distribution and notarization are not assumed prerequisites. Signing is still relevant to privileged peer identity. A build with authentication disabled is not an acceptable shortcut. Test the installed app/helper, not just an Xcode-launched GUI.

Install the chosen bridge using its supported personal setup flow. Record the engine, bridge/backend, linked libraries, source revision or trusted package provenance, artifact hashes, required OS approvals, and actual behavior on this Mac in a small dependency manifest. Building NTFS-3G from source or using a maintained package is a feasibility choice; do not assume a particular Homebrew formula exists or supports this OS. Stage root-executed artifacts through a reviewed local setup mechanism with protected dependencies.

Rebuild/update manually in the first version. Defer app/helper/provider replacement while disk changes or active mounts need those binaries. Recheck the affected qualification cases after OS, Xcode, engine, or bridge updates. There is no public updater, installer service, account, licensing server, or publication pipeline. Uninstall only project-owned services/artifacts after clean unmount; preserve shared providers used by other applications.

If public distribution is requested later, separately design Developer ID signing, notarization, redistribution/source-license compliance, package provenance/SBOM, supported-platform coverage, and authenticated updates. These are not current delivery gates.

## 12. Verification and delivery

Read [Validation plan](docs/validation-plan.md) for the evidence matrix and [Implementation roadmap](docs/implementation-roadmap.md) for dependency-ordered milestones. Unit tests exercise pure policy and state transitions. Installed-helper tests use strictly owned disposable images. Hardware qualification uses explicitly authorized sacrificial media. Windows interoperability verifies that an NTFS drive remains useful on its target platform, even for a personal app.

Initial performance budgets are measurements to establish during implementation: main-thread stalls, attachment-to-display latency, bounded idle CPU and memory, progress delivery latency, transfer throughput against native file-copy baselines, small-file behavior, and verification overhead. Do not publish invented numbers. Record machine, OS build, bridge/engine version, device/connection, dataset, and verification mode with results.

### Open decisions before personal use

| Decision | Resolution point |
| --- | --- |
| NTFS-3G and compatible macFUSE backend on this Mac | Feasibility milestone; blocks safe NTFS use until proved |
| FSKit versus kernel backend for the selected bridge | Test exact supported integration and required setup; do not assume either works on macOS 27 |
| Local build/package source and trusted backend installation | Record exact artifacts and protect any code executed as root |
| This Mac's Apple silicon provider behavior | Qualify this host; add Intel or older systems only if subsequently needed |
| Which FAT32 geometries and partition-map combinations are supported | Validate Apple tool/backend and target-device interoperability |
| Exclusive target access during each raw-write backend call | Safety spike; block that backend if identity/exclusion cannot be established |
| Exact local signing/installation path and backend trust model | Installed helper milestone before physical-media testing |
| User-context metadata and link-preservation defaults | Transfer milestone with explicit compatibility tests |

No unresolved item licenses a silent fallback. If the chosen NTFS integration cannot work on this Mac, report the result and evaluate a compatible adapter without claiming success. Creating a new FSKit filesystem bridge is a future engineering option, not a prerequisite imposed on the personal app. Native-format milestones are useful development increments, but do not constitute completion of the requested NTFS app.
````

### Source snapshot: docs/filesystem-support.md

Live source: [docs/filesystem-support.md](docs/filesystem-support.md)

SHA-256: `1e0f3cf9ddddc33a24606a87b36e623a90cddb59c9af1761167cfb6b47eb154d`

````markdown
# Filesystem support and NTFS provider qualification

Status: proposed architecture, 26 September 2026. No formatter, driver, bridge, or disk operation has been implemented or qualified in this repository. Documentation research establishes upstream capabilities; it does not establish this app's compatibility or data integrity.

This is a **personal local utility**, not a redistribution project. The user's open-source preference selects **NTFS-3G and ntfsprogs as the NTFS engine**, with a compatible **locally installed macFUSE** as the practical first mount candidate. macFUSE has different licensing from NTFS-3G; the architecture does not pretend the entire stack is open source. Commercial distribution restrictions do not block this stated personal use. No project-owned filesystem bridge, full NTFS driver, publication, or broad OS support program is required. The exact NTFS-3G/macFUSE/backend combination still needs proof on the user's Mac before writing important data. Neither installing macFUSE nor finding FSKit alone supplies a working NTFS implementation.

## Local support boundaries

The app manages supported, directly attached external HDDs, SSDs, USB flash drives, and card-reader media that macOS exposes as block devices. USB and Thunderbolt transports are candidates, not compatibility guarantees. “Any drive” is an aspiration, not a guarantee. Initial support targets the user's actual Mac, installed macOS build, and available test drives. Adding another OS, architecture, or geometry follows demonstrated need and local testing.

The host observed during planning is **Mac16,8, arm64, macOS 27.0 build 26A428**, with Xcode 27.0 build 27A5252f and Swift 6.4 (`swiftlang-6.4.0.33.1`, `clang-2100.3.33.1`). The initial app targets macOS 27 and Swift 6 language mode with strict concurrency. This records the starting environment; it is **not NTFS provider qualification**. Intel and older macOS versions are not acceptance obligations. macFUSE's upstream “macOS 12 or later” package label does not prove support for this exact macOS 27 build or the chosen NTFS-3G/backend combination.

Version 1 excludes internal disks, the active startup disk and all its ancestors/descendants, recovery/system volumes, RAID members, Fusion/Core Storage arrangements, Windows Storage Spaces/dynamic disks, network shares, optical media, and ambiguous or unsupported device topologies. An external disk may still contain the active macOS startup system or valuable backup volumes; external classification never overrides the protected-device checks. Disk images belong to the development harness, not the default end-user device list. Hardware write protection, failing media, unusual sector geometry, bridge firmware, and device size can independently prevent a supported filesystem operation.

“Supported” means the exact operation passed local acceptance for the actual provider build, macOS build, architecture, geometry, and filesystem features in use. Capabilities are per operation and device, not a Boolean flag attached to a filesystem name. A deployment target merely permits launching on an OS; it does not qualify writable NTFS there.

## Filesystem capability matrix

“Native” below means macOS supplies the underlying implementation. Every native operation still requires app integration tests and runtime capability checks. “Gated” means disabled until the relevant provider qualification passes.

| Filesystem | Format a supported target | Read existing volume | Mount for normal Finder writes | Version 1 policy |
| --- | --- | --- | --- | --- |
| exFAT | Native formatter | Native mount | Native read/write mount | Core cross-platform option; no NTFS dependency |
| FAT32 | Native FAT formatter with explicit FAT32 personality/validated parameters | Native mount | Native read/write mount | Core legacy-device option; show file-size limit |
| FAT12/FAT16 | Native tooling can create these formats | Native mount where recognized | Native read/write where recognized | Detect/read where macOS supports them; creation deferred unless a concrete target requires it |
| APFS | Native formatter/container tools | Native mount | Native read/write mount | Core Mac-only option, restricted to qualified unencrypted external-device workflows |
| Mac OS Extended (HFS+, journaled) | Native tooling, subject to runtime availability | Native mount | Native read/write mount | Optional legacy Mac format, enabled only where host tooling and local qualification support it |
| NTFS with Apple implementation | No supported built-in NTFS formatter | Native read-only mount | **No supported native write mount** | Display “Read only” accurately; never expose experimental Apple write flags |
| NTFS with NTFS-3G tools and local macFUSE | `mkntfs`/`mkfs.ntfs` candidate, independently gated | Provider-dependent | Provider/backend-dependent, gated | Primary candidate for the requested personal workflow; current-host qualification OPEN |
| NTFS through commercial vendor | Only if a documented licensed integration supplies it | Vendor-dependent | Vendor-dependent | Optional personal fallback if the selected engine cannot meet the need |
| BitLocker-encrypted NTFS | No creation of encrypted NTFS | No app-provided decryption | No | No unlock or preserved-content access; explicit eligible whole-device erase may replace it with a supported output format |
| ReFS, ext2/3/4, Btrfs, ZFS, other unknown filesystems | No | No app-provided reader | No | Identify where possible; no implicit conversion or format offer based only on a failed probe |

APFS encryption, per-volume case-sensitive variants, APFS volume-group editing, arbitrary repartitioning, conversion without erasing, and NTFS repair are separate future features. The presence of corresponding system commands is not authorization to expose them.

The matrix describes output/access capabilities, not a requirement that old contents already use a supported filesystem. A known eligible external physical device containing ReFS, ext-family filesystems, BitLocker, or unrecognized filesystem data may undergo an explicitly confirmed whole-device erase to NTFS/FAT32/exFAT or another supported output. No unlock is needed to destroy encrypted contents. Failed probing never means empty or safe: display inaccessible/unknown existing data, preserve protection checks, and require known physical topology. Selected-partition reformat remains separately gated by qualified partition/type handling.

Apple documents built-in NTFS access as read-only [S2]. Formatting NTFS and mounting NTFS read/write are separate problems: `mkntfs` can create filesystem structures without providing a macOS filesystem driver [S7]. The app must not enable “Format and use NTFS” based only on finding that binary. A format-only diagnostic result is not completion of the user's requested NTFS workflow.

## Format versus partition versus mount

The operation planner uses explicit scopes:

| User action | Storage effect | Required target and policy |
| --- | --- | --- |
| Mount read-only | Makes existing files accessible without permitting filesystem writes through the mount | Existing recognized volume; qualified read-only behavior |
| Enable writing / mount read/write | Uses a provider to expose an existing filesystem with write access | Existing clean compatible volume; provider and device checks; no formatting |
| Reformat selected partition | Replaces filesystem contents inside one existing ordinary partition | Selected eligible partition plus physical-parent identity; sibling contents preserved; no APFS container reinterpretation |
| Erase whole device | Replaces partition map and creates the selected new filesystem arrangement | Eligible physical whole disk; show all affected volumes and explicit scheme |
| Eject | Flushes/unmounts all relevant volumes and releases the device | Whole device; busy/dissent is an error to resolve, not permission for force |

`diskutil eraseVolume` and `eraseDisk` describe different destructive scopes [S4]. APFS volumes, containers, partitions, and physical disks are not interchangeable. For version 1, reformat-in-place is limited to supported simple partitions; complex APFS layouts require a separately designed operation or a clearly confirmed whole-device erase.

Formatting destroys access to existing data and is not a backup, filesystem conversion, or secure sanitization. Quick format does not promise that old data is unrecoverable. Full-device overwrites do not guarantee SSD/flash sanitization because controllers may remap physical storage. Secure erase is outside version 1.

Whole-device NTFS formatting requires both a valid partition table and NTFS structures in the intended partition. The formatter does not get to select or repartition a device independently. A helper-created plan must specify the physical device identity, partition type, offsets, size, filesystem, label, and formatter parameters. If partition creation succeeds and formatting fails, report “Incomplete format”; rediscover the device and require a new explicit operation. Do not claim rollback or automatically erase again.

## Filesystem choice and geometry

### FAT32 and exFAT

FAT32's maximum ordinary file size is **4,294,967,295 bytes (4 GiB minus one byte)**. A 4 GiB file does not fit, regardless of remaining free space. Warn at format selection and reject oversized files during any future in-app transfer preflight. Finder owns its own copy errors after a system mount.

The familiar 32 GB FAT32 boundary is an operating-system formatter/UI recommendation or restriction, not the FAT32 on-disk file-size limit or a universal volume-size limit. Apple recommends MS-DOS (FAT) for Windows volumes at or below 32 GB and exFAT above that [S1]. Windows formatter behavior varies by version and interface; do not hardcode “Windows cannot use FAT32 above 32 GB.” FAT32 volumes above that size require qualified geometry and a demonstrated target-device need. Prefer exFAT for general large-file exchange.

FAT32 and exFAT do not provide the same journaling, ownership, permission, and metadata semantics as NTFS or APFS [S8]. The UI must not promise that copying files preserves every Mac or Windows attribute. Labels, character restrictions, normalization, filename collisions, and timestamp precision belong in provider validation rather than generic string truncation.

When the user selects FAT32, choose a verified FAT32 format personality; do not accept a generic “MS-DOS” result that became FAT16 due to geometry. The system `newfs_msdos` manual documents explicit FAT types [S5]. After formatting, reprobe the actual result and report a mismatch as failure.

### Partition schemes and sector sizes

- Use GPT for ordinary modern Mac/Windows data-drive presets. Offer MBR only for a clearly labeled compatibility preset and a qualified size/geometry combination. Apple Partition Map and hybrid MBR/GPT are outside version 1 [S3]. Formatting a data disk does not make it bootable.
- MBR's address fields are 32-bit sector counts/addresses. Its familiar approximately 2 TiB boundary assumes 512-byte logical sectors. A 4 KiB logical sector changes the arithmetic but does not establish compatibility with old TVs, consoles, firmware, or operating systems. Reject a scheme/geometry combination that cannot represent the intended extents; never truncate capacity.
- Distinguish logical sector size, physical sector size, allocation-unit size, and transfer alignment. Include 512n, 512e, and 4Kn only as each is qualified. Bridge-reported geometry may differ from drive-native geometry.
- Compute minimum/maximum format size and cluster-size choices using the selected formatter/version, filesystem rules, scheme, OS, and target compatibility preset. The theoretical filesystem maximum is not the app's supported maximum. Record tested bounds in the local qualification record.
- Do not let NTFS tool autodetection silently substitute 512-byte sectors when geometry is unknown. The upstream formatter documents such a fallback [S7]; the helper must require known geometry or deny the plan.
- Use formatter defaults only where those defaults are qualified for the selected geometry. Advanced cluster-size fields are deferred. The NTFS formatter's possible values and compression interactions vary with version; record the actual output rather than copying an internet table into UI logic.

## Practical personal NTFS baseline

### Selected engine: NTFS-3G and ntfsprogs

Upstream identifies NTFS-3G as a read/write NTFS implementation for macOS among other platforms. Its drivers, tools, and `libntfs-3g` are GPL-2.0-or-later; fuse-lite has a separate LGPL license [S6]. Pin a suitable source release or a documented trustworthy package, record the build and local path, and retain a reproducible setup recipe for the user's architecture. A Homebrew formula or third-party tap is a package candidate, not proof that its executable is compatible or safe to run as root. Verify provenance, ownership, dependencies, and version before qualification. Personal private use does not require publishing this app or its local changes.

Keep filesystem code out of the GUI and long-lived privileged helper. The helper owns identity validation and permission to access the selected raw partition; a narrowly scoped NTFS-3G worker handles filesystem work through the selected macFUSE backend. Any filesystem parser handles untrusted on-disk bytes. The provider cannot request arbitrary command execution from the helper. Privileged execution must use a pinned, protected dependency location, not blindly execute a user-writable package-manager binary; record and validate the complete dependency chain.

The GUI remains native Swift/SwiftUI while delegating filesystem mechanics to existing tools. Local signing and installation must satisfy the helper's and backend's actual requirements. There is no requirement to engineer a new NTFS implementation or an installer suitable for other people's Macs.

### Primary mount candidate: locally installed macFUSE

macFUSE supplies FUSE integration; NTFS-3G supplies NTFS. Use the official local macFUSE installation and a compatible NTFS-3G build as the first proof path. The official site currently advertises macFUSE 5.4.0 (7 September 2026), Apple silicon/Intel, and macOS 12 or later for the package [S10]. It has a kernel backend and an FSKit backend. These package-level statements do not establish NTFS compatibility on the user's current OS.

The qualification spike proceeds in this order:

1. Record the current macOS build, architecture, installed provider versions, source/package identity, paths, signatures, ownership, and other installed NTFS drivers. Do not install or activate an unknown combination merely because a command is present.
2. Determine whether the exact NTFS-3G build can use macFUSE's FSKit backend for raw-device NTFS on this host. If available, prefer it to avoid kernel-extension setup. Confirm actual backend selection rather than assuming a default.
3. If that combination is unsupported or fails the integrity proof, evaluate the macFUSE kernel backend on this host. Record its real setup requirements and obtain the user's decision if a security-policy change is necessary. Do not silently switch backends or settings.
4. On designated disposable media, prove clean formatting separately from existing-volume mounting, then perform Finder create/read/write/rename/delete, flush, clean eject, and Windows verification. Being able to list a directory is insufficient.
5. Select the working backend explicitly and save the local qualification record. Treat an unproved combination as unavailable; preserve native read-only NTFS access where safe.

The current macFUSE homepage promotes the FSKit backend for supported filesystems on macOS 26; its wiki and newer release notes contain different generations of feature detail. Pin and test the exact backend/version rather than treating documentation snapshots as guarantees [S11]. Apple's FSKit framework documentation lists macOS 15.4 availability [S9]; that does not mean this NTFS stack works on every OS from 15.4 onwards.

The kernel backend on Apple silicon can require Recovery, Reduced Security, user-approved kernel-extension loading, and restart. The FSKit backend avoids the kernel-extension security setup. Never claim that all macFUSE installs require Reduced Security, or that selecting FSKit automatically makes NTFS-3G work. Neither route requires the app to instruct users to disable SIP or Gatekeeper.

macFUSE's license differs from NTFS-3G's GPL license [S12]. It is an acceptable candidate for this personal local design, with the distinction recorded accurately. Its commercial distribution restrictions belong to a future redistribution decision, not the app's current acceptance gates.

### Optional alternatives, only if needed

FUSE-T documents user-space NFS/SMB/FSKit backends [S13], and its current binary license permits non-commercial use [S14]. It is an optional fallback research candidate. A network-style backend introduces its own Finder, permissions, visibility, caching, locking, disconnect, and local-service exposure concerns. All require qualification for raw-device NTFS use. Do not infer NTFS compatibility from its FUSE API claim or describe it as a wholly open-source dependency.

FSKit supplies a user-space filesystem-extension framework, not an NTFS driver [S9]. A project-owned bridge would be a substantial optional experiment only if existing providers fail and the user wants that engineering effort. It is **not a prerequisite for this app**, and building a new NTFS driver is outside the plan.

A locally licensed commercial NTFS driver can also be an optional fallback if the user later chooses it. Prefer documented integration or detection of system-level mounts. Do not silently take over another installed driver, rely on private vendor commands, or assume a retail license includes an SDK. No commercial provider is selected or qualified.

## Provider capability contract

At runtime, resolve capabilities from a validated provider manifest plus observed device/volume state. An installed executable, successful process exit, or filesystem label is not enough. A proposed record contains:

| Field | Meaning |
| --- | --- |
| Identity | Provider ID, exact version/build, source revision, executable hash and code-signing requirement |
| Platform bounds | Supported OS builds/versions, architecture, selected backend, required approvals/entitlements |
| Operations | Separate format, read-only mount, read/write mount, unmount, eject, health-probe support |
| Geometry/features | Qualified sector sizes, partition schemes, capacities, filesystem features, metadata semantics |
| Preconditions | Required clean state, protection flags, helper readiness, installation/approval state |
| Availability | `available`, `notInstalled`, `approvalRequired`, `unsupportedPlatform`, `unsupportedVolume`, `conflict`, `failedQualification`, or `unknown` |
| Evidence | Local qualification record, test runs, known limitations, invalidated combinations |

Unknown or mismatched evidence disables that operation. A provider update, changed backend, changed signature, or unsupported OS invalidates the previously cached writable capability. The UI explains why an action is unavailable and can still expose independently qualified native read-only access.

Resolve competing NTFS implementations before mounting. Never let two providers open the same raw volume for writing. A currently mounted Apple read-only NTFS volume must be unmounted successfully before a qualified writer acquires it. Scope any Disk Arbitration claim/approval coordination to the active operation; never install a global automount takeover or edit system files as an implementation shortcut. Confirm actual mount flags, filesystem/provider identity, and mount-to-device ancestry after mount. “Requested read/write” and “mounted writable” are different states.

Permission mapping must represent the requesting user, not make every file writable by everyone because a privileged process mounted it. NTFS-3G's upstream defaults need explicit review [S6]. Qualify owner mapping, ACL behavior, Finder writes from a standard user account, and absence of unintended cross-user access. Do not blindly add broad access options.

## Fail-closed existing-volume policy

| Detected condition | Required behavior |
| --- | --- |
| Clean, recognized, qualified NTFS feature set | Offer writing only through the qualified provider; keep native read-only available where safe |
| Dirty journal, improper shutdown, inconsistent metadata, or unknown cleanliness | Deny write mount; offer Windows repair/shutdown guidance; allow read-only only if separately determined safe |
| Hibernated Windows / Fast Startup state | Deny write mount; explain that Windows must resume and shut down fully; never delete the hibernation file |
| BitLocker or other unrecognized encryption | Deny preserved-content mount/write/decryption; do not ask for keys the app cannot use. A separately confirmed eligible whole-device erase may replace all contents; no implicit conversion or unlock |
| EFS-encrypted files, unsupported reparse points, WOF/plugin-dependent compression, or unknown NTFS features | Do not claim ordinary access or complete metadata preservation; deny unsafe writes/unsupported operations and surface a precise limitation |
| Hardware read-only, media failure, detached/replaced device, or identity mismatch | Stop or deny operation and rediscover; no automatic force/retry against a reused BSD disk number |
| Busy mount / competing driver | Explain and resolve conflict; no forced unmount as routine recovery |

NTFS-3G documents `recover` as a default that clears the Windows logfile and may cause inconsistencies; the baseline must explicitly choose and test `norecover` or equivalent no-repair behavior [S6]. The app must not use `remove_hiberfile`, force options, `ntfsfix`, or implicit repair to make a write mount succeed. A read-only fallback is a separately reported state, never success for “Enable writing.” A formatter's preflight/probe mode must also be shown to avoid mutation before it is used on the user's data drives.

## Qualification spike and local acceptance

All disk-writing tests below are future work on explicitly designated disposable media or isolated test images. This document does not authorize writes to attached user disks. Test fixtures must include independent expected hashes and Windows-generated volumes; malformed media testing runs with appropriate isolation.

| Gate | Proof required | Go/no-go rule |
| --- | --- | --- |
| Q0 — Local dependency readiness | Pinned NTFS-3G/ntfsprogs and official macFUSE identity, host architecture/build, trusted protected execution paths and dependencies, reproducible local setup notes | No-go if executable identity/ownership is unsafe, dependencies are missing, or actual host compatibility is unknown |
| Q1 — Mount path feasibility | On the user's Mac, configure the intended macFUSE backend; mount disposable NTFS; perform Finder create/read/write/rename/delete; cleanly unmount and remount | No-go if proof depends on undocumented/private hooks, uncontrolled shell execution, an unapproved security change, or an unavailable platform capability |
| Q2 — Identity and privilege safety | Standard-user GUI/helper boundary; wrong disk rejection; disconnect/reconnect and BSD-name reuse; mount races; locked/read-only media; authenticated XPC callers; controlled mount paths | Any unintended target write or privilege bypass blocks real-drive use |
| Q3 — Formatter interoperability | GPT/MBR cases needed by the user; relevant 512n/512e/4Kn geometry; quick format; labels; actual test-drive sizes; reprobe on Mac and Windows | Format is available only for tested combinations independently recognized correctly by both OSes |
| Q4 — Data and metadata integrity | Copy deterministic random data, empty files, many small files, >4 GiB files, deep trees, Unicode/collision cases; hash after flush, eject, remount and Windows round trip; verify required timestamps/attributes/ACL behavior | Zero unexplained content mismatch; unsupported semantics documented and blocked where necessary |
| Q5 — Failure behavior | Busy files, disk-full/ENOSPC, short writes, provider crash, app/helper restart, cable loss, sleep/wake, canceled mount, stale approval, dirty/hibernated/encrypted fixtures | No silent success, no automatic repair, no accidental replay; clear incomplete/unknown states and safe rediscovery |
| Q6 — Local setup and change qualification | Repeatable local helper/dependency setup, approval, update/uninstall behavior, coexistence with other installed drivers, and current-host version record | Capability enabled only for the tested tuple; relevant OS/provider/backend updates require a fresh smoke/integrity check; no unnecessary multi-OS certification |
| Q7 — Personal workflow acceptance | Finder visibility and ownership, responsive UI, bounded-memory copy workloads, useful sustained throughput, readable errors, clear limits | The NTFS workflow is complete only when format → write → flush → eject → Windows read passes on the user's test drive |

Q4 must distinguish features tested for ordinary file-copy interoperability from full Windows NTFS semantics. A successful regular-file test does not qualify EFS, NTFS ACL fidelity, alternate data streams, sparse files, hard links, junctions, reparse points, compression plugins, or application-specific locking. Make each feature an explicit tested capability, documented limitation, or exclusion.

Qualification evidence includes source revisions, build flags, binary hashes/signatures, provider/backend choice, hardware and USB bridge identifiers, logical/physical sector sizes, partition map, OS builds, input fixture identity, operation logs, hashes before/after the Windows round trip, and the adjudicated outcome. Redact personal filenames and serial numbers in exported diagnostics.

**NTFS local acceptance:** enable the personal format-and-write workflow after Q0–Q7 pass for the selected NTFS-3G/macFUSE combination on the user's Mac. Native FAT32/exFAT/APFS milestones are useful but do not complete the user's NTFS goal. If the primary combination fails, record the failure and investigate an existing alternative backend/provider. Do not turn that failure into an automatic requirement to build a custom NTFS driver or quietly substitute exFAT.

## Optional future redistribution considerations

This section has no effect on the stated personal-use completion criteria. If the user later distributes the app, revisit the dependency source inventory, corresponding-source/license obligations, code signing/notarization, packaging, updates, and supported-host scope at that time. Process isolation is not automatically an exemption from GPL obligations. macFUSE's current license restricts commercial binary bundling and explicitly includes automated download/installation in commercial software without prior written permission [S12]. FUSE-T's current binary license likewise requires commercial licensing for commercial use/bundling [S14]. Do not claim either complete stack is wholly open source. These concerns are future distribution work, not a reason to replace the practical personal setup with a new bridge.

## Source ledger

Sources were read on **26 September 2026**. Links to moving branches/wiki pages can change; qualification must archive/pin the exact source and license documents used. No downloaded package was installed and no disk was mounted, formatted, repaired, or otherwise written during this research.

| ID | Source | What it establishes / limit |
| --- | --- | --- |
| S1 | [Apple: File system formats available in Disk Utility](https://support.apple.com/guide/disk-utility/file-system-formats-dsku19ed921c/mac) | APFS, FAT/exFAT and the 32 GB recommendation; not an exhaustive current `diskutil` capability matrix |
| S2 | [Apple: If you can’t move or copy an item](https://support.apple.com/guide/mac-help/if-you-cant-move-or-copy-an-item-mchlp1770/mac) | Explicitly describes built-in Mac NTFS drives as read-only |
| S3 | [Apple: Partition schemes available in Disk Utility](https://support.apple.com/guide/disk-utility/partition-schemes-disk-utility-mac-dsku1c614201/mac) | GPT, MBR, APM purposes; device-specific capacity compatibility still needs qualification |
| S4 | Local Apple `diskutil(8)` manual, read using `man diskutil` | `listFilesystems -plist`, `eraseDisk`, `eraseVolume`, APFS distinctions; no commands from the manual were executed |
| S5 | Local Apple `newfs_msdos(8)` manual, read using `man newfs_msdos` | Explicit FAT12/16/32 selector and sector/cluster parameters; this host's manual reports macOS 27.0 and is not proof for every supported OS |
| S6 | [NTFS-3G README](https://github.com/tuxera/ntfs-3g/blob/a784bbad0f3af595146427f27ed85ce0ea7e4257/README) and [mount manual](https://github.com/tuxera/ntfs-3g/blob/a784bbad0f3af595146427f27ed85ce0ea7e4257/src/ntfs-3g.8.in) | Engine license, feature statements, hibernation, `norecover`, dangerous default recovery behavior; fetched `edge` resolved to this revision, not yet a selected local build |
| S7 | [NTFS-3G mkntfs manual](https://github.com/tuxera/ntfs-3g/blob/a784bbad0f3af595146427f27ed85ce0ea7e4257/ntfsprogs/mkntfs.8.in) | Formatter purpose, quick format, geometry options/fallbacks; not macOS build/runtime qualification |
| S8 | [Microsoft: File system functionality comparison](https://learn.microsoft.com/en-us/windows/win32/fileio/filesystem-functionality-comparison) | FAT32 file-size category and filesystem semantics; broad theoretical tables are not app-supported capacity promises |
| S9 | [Apple: FSKit](https://developer.apple.com/documentation/fskit) | User-space filesystem app extensions, framework availability and resource model; supplies no ready-made NTFS writer |
| S10 | [macFUSE home](https://macfuse.github.io/) and [5.4.0 release notes](https://macfuse.github.io/2026/09/07/macfuse-5.4.0.html) | Current upstream package/backends and changing FSKit behavior; release existence does not qualify the app |
| S11 | [macFUSE Getting Started](https://github.com/macfuse/macfuse/wiki/Getting-Started) and [FUSE Backends](https://github.com/macfuse/macfuse/wiki/FUSE-Backends) | Backend distinction, kernel setup and FSKit limitations; cross-check version-specific release notes because wiki details may lag |
| S12 | [macFUSE license](https://github.com/macfuse/macfuse/blob/release/macfuse/LICENSE.txt) | License distinction and commercial bundling/automated-install restriction; not a blocker for this stated personal local setup |
| S13 | [FUSE-T README](https://github.com/macos-fuse-t/fuse-t/blob/main/README.md) | Candidate backend architecture and feature claims; no NTFS compatibility evidence obtained |
| S14 | [FUSE-T binary license](https://github.com/macos-fuse-t/fuse-t/blob/main/License.txt) | Commercial licensing requirement; does not establish complete implementation source availability |

Outstanding work is a trusted NTFS-3G build/package and macFUSE backend proven together on the user's actual macOS build, protected local dependency setup, live provider conflict handling, and the hardware/integrity checks above. These remain OPEN rather than being inferred from upstream marketing or generic API availability. A project-owned FSKit bridge and public redistribution are not on the critical path.
````

### Source snapshot: docs/privileged-operations.md

Live source: [docs/privileged-operations.md](docs/privileged-operations.md)

SHA-256: `e6018d68719349c0d76aad270ab04fd2e5b21cd1142d81baa8773e62b8439e32`

````markdown
# Privileged operations, disk identity, and recovery

Status: proposed architecture for the owner's personal Mac, not an implemented or qualified disk utility. This document defines the security boundary and operation contract for the native Swift application. The initial deployment target is macOS 27. The observed host is macOS 27.0 build 26A428, arm64 Mac16,8, with Xcode 27.0 build 27A5252f and Swift 6.4 (`swiftlang-6.4.0.33.1`), using Swift 6 language mode. These exact versions are the first qualification target; the version numbers do not imply a stable toolchain or a passed test. Record the exact SDK and dependency builds alongside them. Wider OS or hardware qualification is outside the initial scope.

The application must never claim that an unsupported filesystem, an unqualified NTFS mount provider, or an unidentified device is safe to modify. A disabled capability with an explanation is a valid product result.

## 1. Deployment and privilege boundary

Build and install a native app locally for personal use. Developer ID distribution, notarization, App Store review, universal binaries, and a redistribution compliance package are not prerequisites. The GUI runs as the signed-in user and never relaunches itself as root. The design does not assume App Sandbox can provide general raw-device formatting. Ordinary macOS privacy, file permission, and removable-volume access requirements still apply.

Sign the app and helper with a stable, locally usable identity and test their designated requirements together. Apple Development signing is the first option when available; a paid Developer ID certificate is not assumed. The exact signing arrangement must be verified with `SMAppService` registration, launch, and mutual XPC checks on this Mac before being accepted. If no suitable development identity is available, investigate a supported local signing arrangement as a bounded implementation task. Do not declare that an ad-hoc signature works without proof, disable peer verification, or grant every locally signed program access as a fallback. Hardened runtime is a useful default where compatible with the selected local build and dependencies, not a demand to notarize a personal build.

Use `SMAppService.daemon(plistName:)` for the bundled launch daemon, with the app's daemon property list in the supported bundle location and a stable launchd Mach service name. Service Management approval, a registered service, and permission to erase a disk are three separate conditions. Surface `SMAppService` registration status and user approval requirements in the GUI. Do not loop registration attempts, copy a helper into privileged directories manually, or run an installation shell script as a fallback.

The helper owns privileged disk discovery used for decisions, operation policy, authorization checks, exclusive operation coordination, backend execution, and durable operation records. The app owns presentation, destination selection, and file copying. If a mount backend requires a userspace daemon, that daemon has an explicit lifecycle independent of the GUI.

| Component | Authority | Prohibited responsibilities |
| --- | --- | --- |
| SwiftUI/AppKit app | User's files and user session; read-only disk observation | Raw-device writes, root shell, root file copying |
| Disk operation helper | Approved disk operations on eligible targets | Arbitrary commands, arbitrary root file reads/writes, accepting client executable paths |
| Filesystem provider | Narrow formatter or mount capability declared in its manifest | Choosing a different target, downloading code, interpreting an arbitrary command line |
| User-context transfer service | Copying to an already mounted, user-writable filesystem | Elevating permissions to bypass a failed copy |
| Disk Arbitration and OS disk services | System disk coordination and mount state | Serving as proof that the human confirmed an erase |

The open-source NTFS engine is a separate dependency from the macOS mounting bridge. NTFS-3G does not by itself supply a Finder-visible writable mount on macOS. The first personal-use provider candidate is NTFS-3G plus a locally installed, compatible macFUSE build. Verify the exact macOS version, host architecture, bridge/backend mode, required OS approval, and write behavior. macFUSE is not relabeled as open source, and local use does not imply permission to redistribute it. FUSE-T or another bridge is a fallback investigation if the first candidate fails host qualification. No dependency or driver is installed by this architecture-writing task.

## 2. Authenticate the connection, then authorize the operation

### Mutual XPC authentication

Use a typed `NSXPCConnection` interface to the daemon's Mach service. Before activating each connection, both endpoints set a built-in, tested code-signing requirement through public `setCodeSigningRequirement(_:)`. The helper permits the designated application identifier and the selected stable local signing identity; the app requires the designated helper identifier and the corresponding signing identity. With Apple Development signing, constrain the expected signing identity/team and identifiers. Any alternative local signing scheme needs an equally specific, verified requirement. Trusting any app signed by the same team, any ad-hoc signature, or any program in a particular directory is insufficient. Isolate experimental helper builds with a separate service name so they cannot replace or access the accepted personal installation accidentally.

This API is available from macOS 13 and enforces the peer requirement when new messages arrive. It avoids authenticating a PID and later talking to a different process after PID reuse. Do not authenticate with only a process identifier, an executable path, a claimed bundle identifier, or a string sent by the client.

The public Foundation API does not expose an `NSXPCConnection.auditToken` property. Do not use a private selector or KVC to obtain one. If a later transport needs direct audit-token evaluation, it must obtain a kernel-provided audit token through a supported public API and evaluate code identity from that token, with its availability and message binding verified. Never reconstruct an equivalent by looking up a PID.

Read peer EUID and audit session identifier from the accepted connection, not request fields. The app also verifies that the authenticated daemon is running with its expected root identity. Bind each operation to that authenticated session and a helper-issued connection/session generation. The GUI supplies no authoritative username or UID. Reject mutation requests from a disallowed session, an invalidated connection, an incompatible protocol version, or a peer that has not passed the handshake. A new login or reconnect receives a new generation; persisted operation status can be recovered after fresh authentication, while old commit tokens remain invalid.

### Scoped Authorization Services rights

Define product-specific rights for destructive formatting and for any mount/eject operation that needs privilege. Do not use a single “run anything as administrator” right. Right names and policy definitions are helper-owned constants, provisioned and tested through supported Authorization Services APIs; the client cannot select or redefine a right. Merely installing the daemon does not confer these rights forever.

1. The helper prepares and returns a bounded operation plan for an eligible target.
2. The app displays the exact scope, affected volumes, filesystem, capacity, and irreversible consequences. Erase requires explicit confirmation tied to this plan.
3. The app uses Authorization Services to request the applicable right through the system authentication UI and exports the authorization reference.
4. The authenticated request carries an `AuthorizationExternalForm` of exactly the expected size. The helper reconstructs it with `AuthorizationCreateFromExternalForm` and calls `AuthorizationCopyRights` for its own required right before accepting the operation. It checks again at the mutation boundary if preparation/unmounting could outlast authorization. The GUI's reported success is never authority. If authorization is no longer valid, fail before the first write and require renewed authorization; do not stop an already mutating formatter when a credential subsequently expires.
5. If rights are absent, expired, denied, or require renewed interaction, the helper returns a typed authorization result and the app returns through system authentication. Do not cache an `isAdmin` Boolean. The implementation must qualify the preauthorization/final-authorization flags and right timeout against supported macOS versions, including zero-timeout rights.

The external form is a short-lived bearer capability, not a disk-specific authorization signature. It must travel only over the authenticated connection and must never be logged or journaled. A helper-owned, single-use plan token binds the operation parameters, principal/session, generation, target epoch, and expiration. Both the right check and the plan check are required. Neither proves the user selected the intended physical drive; the confirmation UI and identity checks address that separate failure mode.

## 3. Bounded IPC contract

The following names describe contracts, not compilable Swift API declarations. Keep public transport declarations Objective-C compatible; Swift enums and structs do not automatically become valid NSXPC messages. Use a small `NSSecureCoding` DTO schema and explicit `NSXPCInterface` allowed-class sets, or a single bounded encoded payload with strict schema decoding. Do not deserialize arbitrary object graphs.

| Request | Important input | Helper response |
| --- | --- | --- |
| `handshake` | Supported protocol versions | Selected version, helper build, session generation, provider capabilities |
| `listEligibleDisks` | Bounded filter | Helper-issued handles, observed topology, eligibility/rejection reasons |
| `prepareOperation` | Disk handle, typed operation/options, client request ID | Short-lived plan, affected descendants, confirmation facts, required right |
| `commitOperation` | Plan token, request ID, authorization external form | Durable operation ID or typed rejection |
| `operationStatus` | Operation ID and last event sequence | Bounded snapshot and subsequent events |
| `cancelOperation` | Operation ID | Cancelled before commit, cancellation pending, or cannot safely cancel |
| `mount`, `unmount`, `eject` | Prepared target/capability-specific plan | Operation ID and verified result |

Transport limits are explicit constants tested at both ends: maximum message bytes, string lengths, array counts, event window size, concurrent connections, pending plans, request rate, and outstanding requests per principal. Filesystem labels receive filesystem-specific byte and character validation; never use a volume label as a trusted directory path. Reject unknown enum values, duplicate fields, extra options, stale generations, and unsupported schema versions.

The daemon permits one active mutation in the initial personal build. Maintain a separate per-physical-device operation lease so partition requests cannot bypass a whole-device operation. Actor isolation serializes state transitions; it does not make external disk operations atomic. Never hold an actor's mutable assumptions across `await` without revalidating them. Main-thread UI work, blocking authorization calls, subprocess I/O, and disk callbacks have explicit execution contexts.

A `(principal, request ID)` identifies an attempt. Persist its canonical parameter digest and operation ID before acknowledging acceptance. An identical retry returns the existing result/status; reuse with different parameters is an error. A disconnected client must query status instead of inventing a new request and retrying an erase. Exactly-once execution across arbitrary power failure is not promised: an ambiguous accepted operation becomes `outcomeUnknown`, and no destructive replay occurs automatically.

## 4. Eligibility and disk identity

The v1 product supports directly attached external physical drives that pass policy and a qualified provider's checks. It does not mean every object represented by a `/dev/disk*` name. Internal media, the startup disk, current boot/root storage, system/recovery volumes, unsupported virtual/RAID/multipath topologies, and ambiguously classified storage are ineligible. External media containing the running system remain protected. Hardware write protection and media errors are capability failures, not prompts to bypass policy.

Test disk images are eligible only through a dedicated integration harness with explicit test mode and generated test-image provenance. The normal personal app does not accept a client flag that changes an internal or arbitrary virtual disk into an allowed target. Never use the owner's attached drives as automated test fixtures.

### Helper-owned identity record

`disk4` and `disk4s1` are transient lookup results. Partition UUIDs, filesystem UUIDs, labels, bridge serial numbers, and physical capacity are not individually durable proof of identity. They can be missing, duplicated, cloned, spoofed, or changed by formatting. Store a composite observation:

- Helper-generated opaque handle, daemon generation, attachment epoch, and observation revision.
- Current I/O Registry media object identity and ancestry/topology, whole-media relationship, transport, removable/external characteristics, capacity, block size, and read/write status.
- Available manufacturer/model/serial facts as supplementary evidence; USB bridges may omit or duplicate them.
- Current BSD device mapping and device-node metadata, used only while bound to the live observation.
- Partition/container/physical-store relationships and current mounts, including APFS synthesized disks and their physical backing stores.

The helper builds a protection graph from live OS topology: the mounted root and Data volume, their APFS container/physical stores, boot/recovery relationships, and all physical ancestors. Include configured or active local Time Machine destinations and identified APFS backup-role volumes. Qualify a read-only source for Time Machine destination metadata on this host (for example, the documented structured output of the host's `tmutil destinationinfo` interface), resolve destination volume identities to current backing stores, and combine it with observed backup roles/activity. Volume names or a folder named “Backups” are not authoritative detection. Missing/ambiguous destination-to-media mapping is an eligibility uncertainty for implicated targets, not permission to erase them. Recompute when configuration, attachment, or backup activity changes.

A deny decision propagates to the whole physical device and descendants, including ordinary data partitions that share a physical disk with a protected backup volume. A display label such as “external,” a UI filter, or `DADiskCopyWholeDisk` alone cannot fully establish eligibility for synthesized APFS storage. Unknown backing stores or incomplete topology fail closed. Removing protection from an old backup disk is a separate explicit future policy change, not an implicit force option.

Detach, media replacement, topology change, or helper restart invalidates prepared plans and outstanding disk handles. Reattaching an apparently identical drive requires rediscovery and a new confirmation. The journal keeps historical identity facts for explanation; it never uses them to select a newly attached disk for automatic recovery writes.

### Close the validation-to-use window

1. Resolve the helper-issued handle to its live attachment and enumerate every descendant and physical ancestor needed for policy.
2. Acquire the helper's operation lease, then perform the provider's qualified Disk Arbitration claim/unmount sequence. A denied claim or unmount stops preparation.
3. Suppress competing automount for the exact operation target through supported, narrowly scoped Disk Arbitration policy where available. Do not install a global mount veto.
4. Confirm all affected mounted descendants are unmounted and no disallowed state or media change appeared.
5. Acquire the provider's qualified exclusive access/operation ownership and revalidate the device mapping, live object, protection graph, and plan immediately at the mutation boundary. Prefer a provider that operates on an already validated open handle where its API supports that contract.
6. Keep the operation lease and required OS claims/ownership until writes, probing, and final state reconciliation complete.

An in-process lock prevents only this app's operations from racing. `DADiskClaim` coordinates Disk Arbitration clients; it is not a universal kernel lock against another process opening a raw device. Unmounted also does not mean exclusively owned. A formatter that accepts only a pathname needs a reviewed, provider-specific strategy for resolving/opening that path without silently switching targets. The qualification must show how the OS disk operation prevents conflicting use and how a disappearing or reused device is detected. If the provider cannot meet this contract, its destructive capability stays disabled. Final checking alone must not be described as eliminating every race.

Another privileged administrator or compromised kernel can defeat these controls. The app does not claim to defend against an attacker who already controls the operating system. This limit does not justify accepting avoidable races with normal mount activity, hot-plug events, or unrelated user processes.

## 5. Formatting sequence and irreversible boundary

The initial personal app has two distinct formatting workflows, each gated by provider support:

| Workflow | Allowed scope | Required invariant |
| --- | --- | --- |
| Erase whole device | Replace the partition map and filesystem layout on the selected eligible external physical device | Enumerate and confirm every affected descendant; unmount all of them before mutation |
| Reformat an existing simple standalone partition | Replace the filesystem within the selected ordinary GPT/MBR partition | Preserve partition start/length, sibling partitions, and partition scheme; any required change to the selected partition's type metadata must be explicit in the plan and supported by the provider |

Reformatting a partition uses its own operation type and exact extent/identity checks. Its physical parent remains protected by the helper's per-device lease, while its approved write scope remains the selected partition and any explicitly planned type metadata. Unmount the affected target and any additional scope the provider demonstrably requires; do not silently erase or force-unmount siblings. A provider that cannot preserve the layout must reject that reformat request. Verify preserved sibling layout and target extents after completion. Never promote an unsupported partition reformat into a whole-device erase.

APFS volume/container surgery, resizing, live filesystem conversion, synthesized storage, and RAID layouts are excluded from this simple-partition workflow. The topology graph still resolves them to enforce whole-device protection. Erasing an otherwise eligible external physical device that happens to contain an APFS container is a whole-device plan affecting all of that container's descendants; it is not an in-place APFS edit.

```mermaid
sequenceDiagram
    actor User
    participant App as User app
    participant Helper as Privileged helper
    participant OS as Disk Arbitration / OS
    participant Provider as Qualified formatter
    App->>Helper: Prepare typed device/partition format request
    Helper->>OS: Discover identity and protection graph
    Helper-->>App: Expiring plan and affected volumes
    App->>User: Show exact affected-device/partition confirmation
    User->>App: Confirm and authorize
    App->>Helper: Commit token + scoped authorization
    Helper->>Helper: Authenticate, authorize, journal intent
    Helper->>OS: Claim and unmount affected scope
    Helper->>Provider: Acquire qualified operation ownership
    Helper->>Helper: Revalidate identity and policy
    Helper->>Helper: Persist mutation-start record
    Helper->>Provider: Execute fixed typed operation
    Provider-->>Helper: Exit/result and bounded progress
    Helper->>OS: Rediscover and verify expected layout
    Helper-->>App: Verified result or recovery-required state
```

The operation state machine includes `prepared`, `awaitingAuthorization`, `accepted`, `unmounting`, `readyToMutate`, `mutating`, `verifying`, and terminal results `succeeded`, `cancelledBeforeMutation`, `failedBeforeMutation`, `failedAfterMutation`, or `outcomeUnknown`. Additional mount results describe writable/read-only state independently from format success. Preparation expires; operation records do not expire while active.

Before mutation, cancellation releases claims, discards the plan, and best-effort restores only mounts that this operation changed on the same still-attached identity. Once the helper durably marks the operation as about to mutate and invokes a destructive provider, treat cancellation as unsafe unless the provider documents a safe interruption point. Do not send an unconditional kill signal to make a progress sheet disappear. The UI says when the operation must finish. An I/O hang enters a documented provider escalation path and may end in unknown outcome; it must not be called a clean cancellation.

Never promise rollback after partition-table or filesystem metadata writes. A quick format is not a secure erase and does not guarantee data sanitization. A failed or unplugged drive may be partially formatted. A recovery screen explains the observed state and offers fresh discovery or a newly confirmed erase; it does not automatically “repair” or retry destructive steps.

Verify the new partition map, expected filesystem, sizes, and mount state from independent OS/provider observations before reporting success. A successful subprocess exit is insufficient. Formatting success and mount success are separate results: a valid filesystem can exist even if mounting failed.

## 6. Writable NTFS mounting and file transfer

macOS's native NTFS mount is generally read-only. A writable request must explicitly choose a qualified writable provider. Never report “ready to copy” merely because a mount path exists.

For an eligible NTFS volume, observe any existing Apple read-only mount, identify the same physical backing device, and prepare a replacement-mount plan. After authorization, unmount that volume cleanly; a busy volume produces an actionable error. Do not force-unmount by default. Coordinate scoped automount suppression, acquire the provider's required ownership, revalidate the same attachment, and mount exactly once with the approved backend. The provider must refuse unsafe dirty or Windows-hibernated volumes according to its documented policy. Never automatically remove Windows hibernation data, replay an unsupported journal, or force writable access to make copying possible.

The helper chooses a collision-resistant mount destination under a fixed managed namespace; it does not accept an arbitrary client mount path. Directory creation and cleanup use parent-directory handles and no-follow checks so a user-created symlink cannot redirect root writes. The mount and provider access policy grant only the intended user/session the supported access, with explicit treatment of Finder, ownership mapping, permissions, and multiuser access. The mount namespace and permissions are part of provider qualification.

After mounting, verify filesystem/provider identity, target identity, mount path, effective read/write mode, and the requesting user's ability to access it. If an actual write probe is needed, it is a documented user-context action on an app-created temporary file with cleanup; it is never performed as root on an arbitrary user file. Do not run a silent write probe during read-only browsing. Surface failure as a truthful capability result.

The app's transfer pipeline then copies files using user-context filesystem APIs. A privileged helper never receives source or destination file paths for a general-purpose copy. Permission errors, loss of access, disconnects, and out-of-space conditions remain explicit transfer outcomes. Eject cancels or finishes the app's pending transfers, requests a clean unmount, and ejects only after the OS confirms it can do so. Other applications holding files open can still prevent safe ejection.

## 7. Mount and helper lifetime

| Event | Required behavior |
| --- | --- |
| GUI quits or crashes | Active format continues under the helper where safe. A qualified mounted filesystem remains serviced by its managed provider, and Finder access continues. Reopening the app reconnects to status. |
| GUI XPC disconnects | Prepared plans become unusable; accepted operations and live mounts are not implicitly cancelled. Authenticate again before returning private operation details. |
| User logs out | Reject new requests from the departed session; retire its pending plans. Request clean unmount of its managed volumes according to provider policy. If busy or unsafe to stop, keep required mount service alive with existing restrictions and record the unresolved cleanup; never kill it merely to satisfy logout bookkeeping. |
| Fast user switching | Mount ownership remains with its originating session. Do not silently transfer privileges or operation records to the new foreground user. |
| Helper restarts | Reconstruct status from the journal and live OS/provider state. Invalidate prior generations. Never infer a failed format should be run again. |
| Provider crashes | Report degraded/unavailable mount; reconcile OS state and preserve evidence. Do not blindly restart a writable mount or force-unmount a possibly active filesystem. |
| App/helper update | Block the upgrade while destructive work is active. Quiesce and cleanly unmount managed volumes if the update replaces their running provider. Do not replace binaries still required by live mounts. |
| Service removal | Refuse normal removal while operations or owned mounts need it; finish/quiesce first. Report cleanup failure without force termination. |
| Drive is unplugged | Invalidate target handles immediately, stop new I/O, record the best-known outcome, and reconcile mount/process resources without touching a replacement device. |

Prefer foreground provider processes supervised by the helper or a deliberate launchd-managed service; prohibit opaque double-forking that loses ownership. Record a provider generation and verified instance identity, not just a PID. Scope signals and cleanup to the owned instance to avoid killing a reused PID. Long-running mount processes require independent, qualified survival/reconnection behavior if the operation helper itself restarts. If the provider cannot support this, a controlled unmount is a prerequisite for helper restart and an unexpected restart is a recovery case.

Do not unregister/re-register the helper for every operation. Compatibility negotiation permits safe status recovery across versions; mutation requires an exactly supported app/helper/provider combination. Journal migrations are versioned, reversible where practical, and completed before accepting new operations.

## 8. Trusted backend execution

All executable choices are fixed by the accepted local provider manifest. Allowlist an exact Apple system tool or a reviewed, installed backend and version; the GUI chooses a filesystem capability, not a path. Invoke it directly with an argument array and a minimal fixed environment. Never invoke a shell, interpolate a command string, search `PATH`, inherit dynamic-library injection variables, or accept arbitrary flags, plugin paths, scripts, working directories, or environment entries.

Root-executed third-party code must reside in a root-controlled, non-user-writable installed location with protected parent directories, and have verified expected signing identity and/or a trusted local manifest hash plus all relevant dependencies. A package manager can supply build inputs, but user-writable Homebrew prefixes are not valid privileged backend execution locations. Stage the selected NTFS backend and its full runtime dependency closure into a pinned, root-owned version directory through a reviewed one-time local installation step, or use another deployment that demonstrably meets the same constraint. Account for library install names, runtime search paths, bridge libraries, executable architecture, and signing after any binary changes; copying one executable is insufficient. The staging mechanism accepts only the agreed component manifest and destinations, not arbitrary GUI-supplied source/destination paths.

User-writable app bundles, temporary files, download directories, and writable dynamic-library paths likewise cannot supply code executed by root. A signature check of a path followed by execution of a replaceable path has its own race; installation and runtime ownership policy must prevent replacement. Hashes supplied by the client prove nothing. New package-manager versions become separate candidates; they do not silently update the accepted privileged runtime.

Service Management's supported bundle layout and the protected local application/backend installation locations need a working installation proof on this host before real-device use. The local setup may include an explicitly reviewed, authenticated installation step; the disk-operation helper remains a closed disk API, not a generic root copier. If a chosen backend cannot operate safely from its protected location, choose another backend or qualify a different layout. Local macFUSE/bridge installation is a distinct, user-visible prerequisite using its supported installer and required OS approval. Do not silently change startup security policy or bypass OS approval to make a bridge load.

Filesystem labels and numeric sizes remain typed data even when placed into an argument array. Validate them and ensure the backend's option parsing cannot treat a label as an option. Device names are resolved by the helper from its current identity record. Consume structured output when available; parse version-specific unstructured output only in a bounded adapter. Limit stdout/stderr, drain them concurrently, distinguish launch failure from process exit, and keep subprocess execution off the main actor.

Timeout policy is phase-aware. A timeout before destructive launch can fail cleanly. A timeout during mutation marks an unresolved operation and invokes provider-specific recovery policy. Arbitrary timeout termination is not a safe generic strategy.

## 9. Journal, diagnostics, and adversarial cases

Keep operation records in a root-owned application support directory with restrictive permissions and protected parent directories. Use transactional persistence with durable writes before acknowledging acceptance and before mutation starts. Persist schema version, operation ID/request digest, authenticated principal/session metadata, historical identity facts, canonical plan, provider/build version, state transitions, monotonic event sequence, and best-known result. Persist neither authorization external forms nor credentials. Bound retention and diagnostic output; redact serial numbers, labels, and user paths in ordinary logs.

On daemon launch, reconcile incomplete records against live OS state and verified owned provider instances. `accepted` without mutation evidence can be a failed-before-mutation record only when the implementation can establish that no destructive invocation began. A crash around the mutation boundary remains unknown. A crash after provider success but before journal completion may be resolved by independent verification, without re-execution. Retain enough evidence to explain the decision.

| Threat or failure | Control | Required negative test |
| --- | --- | --- |
| Unrelated app sends privileged XPC | Mutual message-bound signing requirements; strict protocol | Wrong bundle ID, wrong signing identity/team, unapproved experimental build, helper impersonation |
| Valid client asks for arbitrary root action | Closed operation schema; scoped rights; helper policy | Unknown command, path, option, right name, and oversized payload |
| Stale erase confirmation targets a reused `diskN` | Attachment epochs, topology revalidation, final provider ownership | Unplug A, attach B with reused device name, submit A's plan |
| External boot disk is mistaken for safe removable media | Helper-built backing-store protection graph | Boot/root on external APFS, container/synthesized-device selections |
| Mount or format races another operation | Per-device lease, OS coordination, provider exclusion | Duplicate requests, OS automount, another disk client, busy descendants |
| Authorization is replayed or UI lies about rights | Helper right check plus expiring one-use plan bound to session | Missing/expired right, token reuse, cross-session submission |
| Disk metadata attacks parsing or root paths | Bounded parsing, validated labels, managed no-follow paths | Malformed labels, control characters, huge metadata, symlink collisions |
| Backend or dependency is replaced | Protected installation paths and verified local manifest identity | User-writable executable/library, wrong hash/signature, path replacement |
| Helper crashes after starting erase | Durable state and no automatic replay | Crash injection at each journal/launch boundary |
| Provider exits while Finder has files open | Explicit mount supervision and recovery state | GUI quit, helper restart, logout, backend crash during transfer |

Unit tests use fake disk graphs, authorization results, clocks, and providers. Integration tests use disposable disk images and explicit destructive-test fixtures. Physical USB qualification requires an identified sacrificial device and a human-reviewed run plan. A successful disk-image test does not establish hot-plug safety, physical topology handling, bridge reliability, or writable NTFS compatibility.

## 10. Primary references and implementation gates

The API descriptions below were checked against Apple documentation on 2026-09-26. Current SDK headers are useful for API availability, but compatibility must be demonstrated with the exact host and toolchain selected for personal use.

- [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice): supported bundled helper registration and status.
- [NSXPCConnection.setCodeSigningRequirement](https://developer.apple.com/documentation/foundation/nsxpcconnection/setcodesigningrequirement(_:)): public peer code-signing enforcement; introduced in macOS 13.
- [Code Signing Requirement Language](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/RequirementLang/RequirementLang.html): build-time signing requirement construction and validation.
- [AuthorizationCreateFromExternalForm](https://developer.apple.com/documentation/security/authorizationcreatefromexternalform(_:_:)) and [AuthorizationCopyRights](https://developer.apple.com/documentation/security/authorizationcopyrights(_:_:_:_:_:)): reconstruct and check an authorization reference in the helper.
- [Disk Arbitration](https://developer.apple.com/documentation/diskarbitration) and [DADiskClaim](https://developer.apple.com/documentation/diskarbitration/dadiskclaim(_:_:_:_:_:_:)): disk observation and cooperative operation coordination.
- [Hardened Runtime](https://developer.apple.com/documentation/security/hardened-runtime): optional local build hardening to qualify with the selected dependencies.

Before enabling real-device mutation, prove local signing and registration, the protected installation layout, mutual XPC requirements, scoped-right behavior, physical protection graph, backend identity/exclusion contract, claim/unmount/automount sequence, and failure recovery on the owner's exact host configuration. Before enabling writable NTFS, additionally qualify the exact NTFS-3G/macFUSE versions and backend mode, OS approvals, concurrent Finder access, mount ownership, dirty/hibernated refusal, clean eject, and mount-service survival. Recheck affected behavior after macOS, toolchain, helper, or provider changes. These are personal acceptance gates for an implementation, not statements that the present documentation has already passed them.

## Optional future distribution

If the owner later chooses to share or publish the app, revisit Developer ID signing, [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), updater trust, redistribution permissions and source obligations, and qualification across advertised systems. These are outside the current personal-use scope and must not block the local prototype.
````

### Source snapshot: docs/validation-plan.md

Live source: [docs/validation-plan.md](docs/validation-plan.md)

SHA-256: `0b2f8fcbdb846ef426ac7ce63530e12393c935d32c5ac29627973b1bfc62c480`

````markdown
# Validation and personal-use readiness plan

Status: architecture plan only. No test, backend qualification, physical-device operation, or readiness gate has been executed by writing this document. Every gate below starts **PLANNED**. The goal is reliable private use on the owner's Mac and intended drives, not public distribution. A filesystem or provider is usable only after its corresponding evidence passes for that setup.

## 1. Acceptance model

The application must prove both filesystem interoperability and control over which device is changed. A successful formatter exit code is insufficient evidence that a drive is correctly formatted, and a successful mount is insufficient evidence that NTFS writes are safe.

V1 covers eligible external physical disks and their supported partitions. Internal disks, the current startup disk and its backing storage, ambiguous device identities, and unsupported storage arrangements are excluded. Automated destructive integration work is confined to disposable images created and owned by a dedicated harness. Physical media testing requires a separate, explicit target authorization.

Use these evidence states consistently:

| State | Meaning |
| --- | --- |
| PLANNED | A test or requirement exists; execution evidence does not. |
| BLOCKED | Execution cannot proceed; record the missing prerequisite. |
| PASS | All declared assertions passed for the identified build, host, backend, and target. |
| FAIL | An assertion failed or a safety invariant was violated. |
| SUBSET | Only a named portion was tested; this does not satisfy the complete gate. |
| NOT APPLICABLE | A documented personal-use scope decision excludes the check and records the reason. |

Record app/helper hashes, source revision, toolchain, host OS version and build, CPU architecture, backend identities, test-case revision, timestamps, logs, expected results, actual results, and any exclusions. Retesting a new app, helper, backend, driver, entitlement set, or materially different OS build produces new evidence. Old results remain historical, not automatically transferable.

## 2. Layers and environments

| Layer | Runner and environment | Main evidence |
| --- | --- | --- |
| Domain | Swift Testing; no real device access | Deterministic planning, eligibility, identity, capability, and state-machine assertions. |
| Boundary integration | Test XPC service and controlled subprocess doubles | Authentication, protocol validation, failure handling, process supervision, and privilege boundaries. |
| Image integration | Controlled local runs with an owned disposable-image harness | Actual partitioning, formatting, mounting, copying, unmounting, and verification on image-backed targets. |
| UI | XCTest/XCUITest plus manual accessibility checks | User-visible states, confirmation accuracy, keyboard and assistive-technology behavior. |
| Local installation | The owner's Mac with the intended locally installed backend | Local signing, helper authentication/approval, permissions, dependencies, updates, and uninstall behavior. |
| Interoperability | Recorded Windows host or VM and sacrificial external media | Windows recognition, read/write consistency, filesystem health, safe eject, and reconnect. |
| Performance | The owner's Mac and representative intended drives | Measured throughput, latency, memory, responsiveness, and recovery behavior. |

Keep pure domain tests independent of AppKit, Disk Arbitration, launchd, drivers, root privileges, and developer-machine disks. Use Swift Testing for those tests; use XCTest where required by UI automation. Target macOS 27 with Swift 6 language mode and strict concurrency checking. The first qualification target is the observed personal host below; older OS versions and other architectures are outside the current test commitment. Run sanitizer variants where supported and meaningful; concurrency checking does not replace lifecycle and cancellation tests.

## 3. Device identity and operation planning

Build fixtures from sanitized discovery records and synthetic topologies. Do not attempt destructive negative tests against a real startup or internal disk.

Required domain cases:

- An external physical disk with a supported layout can produce an explicit whole-disk or volume plan. The plan makes the data-loss scope visible and does not silently widen it.
- An eligible external physical disk containing an unsupported/encrypted filesystem can produce an explicit whole-device erase into a supported format without claiming the old contents are empty, readable, or unlocked. Unknown physical topology still fails. Selected-partition reformat requires independent partition/type-handling qualification.
- An internal disk, startup disk, APFS physical store backing the startup volume, startup container sibling, protected recovery storage, virtual device outside the test harness, and ambiguous bridge topology are rejected by default.
- Configured/active local Time Machine destinations and APFS backup-role volumes protect their physical backing disks and sibling partitions. Include an unmounted configured destination, changed destination configuration, ambiguous/cloned destination identity, missing mapping, and a normal folder named “Backups” that is not an authoritative protection signal.
- Eligibility is recomputed from fresh discovery; a UI flag, disk name, `/dev/diskN` string, volume UUID, or caller-provided `isExternal` value is never sufficient authority.
- A device disconnecting and a different device appearing under the same BSD identifier invalidates the operation. Identical vendor strings, missing serials, duplicate serials, UUID changes after formatting, and USB bridges that conceal identifiers all receive explicit coverage.
- Reconnection begins a new attachment generation. A stale selection or authorization never silently follows a replacement disk. If identity cannot be safely established, the operation is blocked.
- The supported filesystem, partition scheme, volume size, sector size, allocation options, label, and provider version determine capabilities. Unsupported combinations fail before confirmation.
- Partition boundaries and capacity arithmetic handle overflow, zero or truncated sizes, unusual logical/physical sector sizes, alignment requirements, and near-limit values.
- FAT32 checks use its actual maximum individual file size of 4 GiB minus 1 byte. Do not turn a formatter's policy restriction into a claimed filesystem size limit.
- A plan is immutable after confirmation. Changes to filesystem, scope, label, target generation, or backend require a new plan and confirmation.
- Active plans serialize conflicting operations on the same physical device, including operations requested from separate app windows or clients.

Use generated event sequences to exercise discovery, selection, authorization, unmount, commit, verification, failure, and reconnect. Assert safety properties against an independent reference model, including: no mutation without a current authorization; no operation on a replacement target; and no terminal success before verification completes.

## 4. Privileged helper and XPC boundary

Run protocol tests with an unprivileged test service first. Automated tests requiring the actual locally installed privileged helper use owned image targets only. Local signing must provide a verifiable app/helper identity; personal use does not justify trusting every local process.

| Attack or failure | Required outcome |
| --- | --- |
| Unsigned caller, wrong signing identity, modified app, unexpected bundle identity, or untrusted launch context | Connection or operation rejected using kernel-supplied peer identity and the configured code-signing requirement. Caller-supplied identity strings are ignored. |
| Correctly signed but incompatible app/helper protocol version | Explicit compatibility error; no speculative decoding or mutation. |
| Stolen, expired, reused, malformed, or cross-client authorization | Rejected. Authorization is bound to its intended operation, target generation, plan, and validity window. |
| Repeated operation ID after a lost reply | Query or reconcile the existing operation; never run it twice. A duplicate ID with different content is rejected. |
| Caller swaps the disk after confirmation or during unmount | Fresh helper-side identity checks fail before mutation. |
| Caller supplies raw device paths, arbitrary mount paths, executable paths, arguments, environment, shell fragments, or command names | Rejected by the typed allowlist boundary; no generic privileged command execution. |
| Symlink or permission change in a backend path | Reject any backend that fails trusted location, ownership, identity, or integrity policy. |
| Executable replaced between validation and launch | Fail closed or use the implementation's reviewed identity-preserving launch strategy; document residual OS limitations. |
| Oversized, truncated, deeply nested, unexpected, or invalid encoded messages | Bounded decoding and an explicit error; no crash, allocation runaway, or mutation. |
| Concurrent requests race for a target | At most one conflicting operation commits. |
| XPC connection closes, app exits, or client task is cancelled | Helper follows the documented operation state; disconnect alone is not authority to kill a committed formatter. |
| Helper restart loses volatile state | Inspect and report an interrupted or unknown operation; do not replay destructive requests. |

Verify authorization refusal, cancellation, expiration, helper approval pending, helper disabled by the user, revoked rights, and denied permissions. UI confirmation and system authorization serve different purposes; tests must require the correct combination. Where Authorization Services external forms are used, include replay and invalidation coverage rather than assuming possession is sufficient.

Assert that subprocesses receive fixed argument arrays, a minimal controlled environment, bounded output capture, and explicit timeout handling. Exercise early exit, nonzero exit, excessive stderr, malformed progress, a hung process, a surviving child process, and inconsistent postconditions. A subprocess exit code must never bypass target verification.

The helper must not provide an arbitrary root file-copy API. Normal user file transfers run with the user's identity. Verify that neither the GUI nor a crafted XPC request can use formatting or mounting to gain general privileged reads or writes.

## 5. Disposable-image harness

No automated test job, whether local or in optional CI, may format a physical disk. Do not infer safety from a device being removable, unused, unmounted, or having an expected BSD name.

The image harness must:

1. Create a fresh sparse image under a private test directory and record its canonical path, owner, image identity, attachment identity, and session nonce.
2. Issue an unforgeable, short-lived test capability tied to that exact image and attachment generation. A filename, environment variable, or user-supplied boolean is not a capability.
3. Resolve the attachment to its full backing-device graph and verify that every permitted mutation remains within the owned image. Unexpected physical backing or identity changes abort the run.
4. Recheck the target immediately before destructive work. Detached and reattached images require a new authorization.
5. Impose capacity, time, and concurrency limits; ensure the host has sufficient space before writing. Sparse virtual capacity does not reserve real free space.
6. Keep image-target support confined to a reviewed test transport or test build. The everyday app must not accept a general bypass token or expose an unrestricted virtual-device exception.
7. Clean up only recorded owned attachments and files. If cleanup identity is uncertain, leave the artifact for inspection and fail the run instead of broadening deletion or detach scope.

Exercise GPT and MBR only where the selected filesystem/provider and product policy support them; empty and prepartitioned images; different sector sizes where faithfully emulated; disk-full conditions; read-only backing; truncated images; mount conflicts; and provider failures. Validate resulting partition tables and filesystem signatures independently from the formatter adapter.

Image success cannot establish USB bridge behavior, real hardware hotplug handling, physical sector behavior, or power-loss durability. Those remain physical-media gates.

## 6. Commit, cancellation, and interruption

The state machine must expose a precise commit boundary: the first operation that can modify the selected media. Test the real ordering used by each formatter and partitioning tool; do not assume every provider commits at the same stage.

- Before commit, cancellation prevents new mutation and releases owned resources. Include cancellation during authentication, device refresh, busy-volume checks, and unmount preparation.
- At the commit boundary, cancellation and operation dispatch are serialized so exactly one outcome is observable. A cancelled task must not leave an untracked mutation running.
- After commit, the UI must state whether cancellation is unavailable or whether only a provider-defined safe boundary can be requested. Do not equate Swift task cancellation, process termination, or XPC invalidation with safe rollback.
- Kill the app before and after commit; disconnect XPC; terminate or crash the helper; crash the backend; and simulate host restart. Reopening the app reports the known or uncertain state without automatic replay.
- Verify that recovery records identify the original target and operation but do not act as reusable authorization. A reused BSD identifier must not receive a recovery action.
- Inject loss of the source, destination, and target media; mount revocation; sleep/wake; failed unmount; and out-of-space errors. Each result states what completed, what is unknown, and what the user can inspect next.
- On sacrificial media only, test physical disconnect and controlled power-loss scenarios. Do not claim atomic formatting, universal power-loss safety, or automatic data recovery. Filesystem checks and subsequent read/write behavior determine the observed outcome.

The journal is an audit and reconciliation aid. It is not proof that a command did or did not modify media when the helper died before recording a result. Unknown outcomes must remain explicit.

## 7. Mounting and user file transfer

Cover native read-only NTFS, qualified read/write NTFS, missing backend, incompatible backend, missing driver approval, unsupported OS, read-only hardware, dirty NTFS, and Windows-hibernated volumes. Unsafe NTFS states must not trigger automatic force-mount, journal removal, hibernation-file removal, or repair. Detection must come from backend/filesystem evidence, not a guessed label.

After a successful mount, independently verify the actual mount mode and filesystem identity. Present read-only status accurately. Verify mount ownership, user access, mount point conflicts, remount behavior, safe eject, busy-file errors, and external changes initiated in Finder or Disk Utility.

File-copy fixtures must include:

- Empty files; large files; zero-length directories; deep trees; many small files; and files immediately below, at, and above the FAT32 individual-file limit. Oversized files must receive a useful preflight result without partial surprise.
- Existing destinations, same-path copies, source contained by destination, destination contained by source, case-only filename differences, Unicode normalization equivalents, and names legal on the source but unsupported on the destination or by Windows.
- Destination capability-dependent case behavior. Do not assume all NTFS mounts have identical case semantics or that host-side filename acceptance guarantees Windows usability.
- Reserved Windows names and characters, trailing spaces/dots, path-length limits, and invalid encodings where the source permits them. No silent filename rewriting or overwriting.
- Symbolic links, symlink loops, package directories, hard links, sparse files, alternate data streams, extended attributes, resource forks, ACLs, flags, and timestamps. For each metadata category, state whether it is preserved, transformed, omitted with notice, or unsupported; do not claim full macOS metadata fidelity across filesystems.
- Files changed during transfer; disappearing sources; permission failures; destination full; I/O errors; external ejection; and copy cancellation. Completed-file counts, partial files, retry scope, and cleanup must match documented policy.
- Symlink replacement between preflight and open, mount changes beneath a path, and destination traversal outside the chosen directory. Apply the reviewed containment policy at the actual open/write boundary.
- A deterministic competing replacement between final destination-identity checking and publication. Atomic rename alone is not compare-and-replace; the proven publication mechanism or no-replace/conflict fallback must preserve unapproved intervening data.

Assert user identity and permissions at every copy boundary. Access to a volume does not authorize overwriting unrelated user files. File replacement and collision choices must be explicit and preserve the default non-overwrite policy. If partial-file staging or atomic renames are used, verify their actual behavior on each provider and same-volume constraints.

Verify data with cryptographic hashes on both sides for the interoperability corpus. Hash comparison establishes byte equality for the tested files, not filesystem-wide durability or metadata equivalence. Verify reported metadata separately.

## 8. NTFS interoperability and local backend qualification

The first personal-use candidate is the open-source NTFS-3G engine with a compatible, locally installed macFUSE version. NTFS-3G alone is not a complete macOS writable-mount stack. Record the actual macFUSE version and transport used; compatibility must be demonstrated on the owner's current Mac. An entirely open-source bridge is not a requirement for this private tool, and building a project-owned FSKit filesystem is not the baseline.

Neither availability nor compatibility is assumed from a product name. Record the exact macFUSE package, NTFS-3G build, patches, build options, architecture, signatures, installer provenance, and applicable local-use terms. Qualification covers the actual stack and its installation/approval experience. Public redistribution rights, a universal binary, and a commercial deployment path are outside this personal-use gate. Writable NTFS stays unavailable for everyday use until the local stack qualifies.

The mandatory Windows round trip is:

1. Start with a recorded sacrificial disk or image, partition and format it using the candidate macOS app, and record the actual layout and format parameters.
2. Mount on macOS with the candidate NTFS write backend; create, read, rename, replace, and delete the test corpus; hash retained files; flush and safely eject.
3. Attach on the intended Windows machine or a recorded Windows test VM. Verify partition recognition, labels, capacity, directory listing, and hashes; run a recorded `chkdsk` validation and retain complete output and exit status. If repair is required, the original health gate fails even if a later repaired filesystem works.
4. On Windows, write additional corpus files and perform supported rename, replacement, and deletion operations. Flush and safely eject.
5. Reconnect on macOS, verify all expected bytes and metadata policy, perform another write cycle, safely eject, reconnect on Windows, and repeat the health and hash checks.
6. Repeat for a Windows-created NTFS volume accessed through the macOS app. Include dirty and hibernation-state fixtures to establish that unsafe write mounts are refused.

For virtualized Windows, document the hypervisor, Windows build, disk attachment mode, controller, and any raw-image conversion. Avoid presenting changes in container-file hashes as evidence of filesystem corruption. Keep the guest test disk distinct from the guest boot disk. An image-only Windows result proves that tested image workflow; it does not establish the USB bridge and physical-drive workflow. Before using actual cross-platform drives, complete the round trip on sacrificial media through the intended connection.

Record corpus revision, per-file hashes, partition layout, firmware/bridge identity for physical media, cache/eject behavior, macOS and Windows logs, and precise reproduction steps. FAT32 and exFAT require bidirectional Windows read/write/eject checks as well. APFS and HFS+ qualification is macOS-specific; the UI must not suggest native Windows compatibility for them.

NTFS writable support stays unavailable for an unqualified local OS/architecture/backend combination. Qualification work can run on owned images and explicitly authorized sacrificial media; selecting an experimental backend does not authorize writing valuable data before that evidence exists.

## 9. Sacrificial physical-media campaign

Physical formatting is a manually supervised test activity on media set aside for data loss. The operator explicitly authorizes the selected target for that test session after reviewing model, capacity, serial when available, connection, partition scope, and all data-loss effects. Generic approval to run a test suite is not target authorization.

Use sacrificial examples of the drives and connections the owner actually intends to use: USB flash media, external HDDs or SSDs, and relevant bridges, hubs, or docks. Record hardware identities, sector sizes, capacities, and connection paths. There is no requirement to purchase a broad hardware lab; a tested USB flash drive does not establish every HDD/bridge combination.

Required scenarios include normal format/mount/copy/eject, busy volumes, unplug before commit, unplug during execution, repeated reconnect, device-node reuse, multiple identical enclosures, concurrent Finder access, insufficient power where safely reproducible, sleep/wake, and controlled power loss. Destructive fault injection must remain on the authorized sacrificial target. Protection against internal/startup selection is exercised through fixtures and non-mutating eligibility checks, never by attempting an actual erase.

## 10. Local installation and dependency record

Start with the owner's observed Mac and toolchain, recorded during architecture preparation:

| Component | Observed identity |
| --- | --- |
| Mac | Mac16,8; arm64 |
| macOS | 27.0; build 26A428 |
| Xcode | 27.0; build 27A5252f |
| Swift | 6.4; swiftlang-6.4.0.33.1 |
| Clang | 2100.3.33.1 |
| Deployment target | macOS 27 |
| Swift language mode | 6, with strict concurrency checking |

These are host observations, not successful app or NTFS qualification. NTFS-3G/macFUSE support on this exact macOS 27 build remains **PLANNED** and unqualified. Add configuration rows only for additional machines or setups the owner intends to use:

| macOS version + build | CPU architecture | App + helper identity | Backend + driver identity | Native formats | NTFS format | NTFS read/write | Install/upgrade/eject | Evidence status |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 27.0 / 26A428 | arm64 / Mac16,8 | Local candidate hashes required | Exact locally installed versions/builds required | PLANNED | PLANNED | PLANNED | PLANNED | PLANNED |

Do not substitute the SDK version for the runtime OS. Only the actual host architecture is required; neither an Intel matrix nor a universal build is mandatory unless another intended Mac needs it. Label translated execution when used. Requalify affected operations after OS, SDK/toolchain, NTFS-3G, or macFUSE changes; keep exact beta build identities where applicable. A replacement provider needs its own local qualification.

Validate the locally built and installed app with its actual helper and backend. Developer ID distribution, notarization, a downloaded DMG, and clean-machine public-installer qualification are not mandatory for this private tool. A stable local signing arrangement and the helper's authentication checks remain mandatory:

- Local installation, first launch, any quarantine behavior that actually applies, helper registration/approval, exact embedded helper identity, local code-signing requirements, expected entitlements, and backend verification.
- Dependency absent, damaged, wrong architecture, outdated, conflicting, awaiting user approval, or replaced after preflight. Installation and approval state must produce precise UI guidance and capability gating.
- App update, helper protocol skew, interrupted update, previous-version helper, OS update, driver update, and rollback to a supported combination. Updates must not replace active executables beneath a media operation.
- The owner's actual login/authorization flow, denied authorization, app moved after installation, relocated or duplicated app copies, helper disabled, and uninstall/reinstall. Multiple-user and standard-user scenarios are needed only if those are intended usage, while rejection of unauthorized callers is always required.
- Uninstall detaches only resources owned by the product under the documented policy and removes only its own helper/artifacts. Shared third-party drivers or tools are not silently removed.
- Offline core operation, privacy-preserving logs, bounded log retention, redacted exported diagnostics, and absence of copied file contents or credentials in support bundles.

Record where locally installed dependencies came from, their exact identities, and any relevant personal-use installation terms. A public-distribution compliance program, redistribution gate, and SBOM publication are outside scope. Do not silently install another provider or alter machine security policy when the candidate stack fails compatibility checks.

## 11. UI, accessibility, and localization

Use a fake discovery/provider layer for repeatable UI automation. Required flows include no drives, multiple similar drives, read-only NTFS, backend unavailable, driver approval pending, eligible format, scope change, authorization denied, operation failure, cancellation before commit, committed operation, unexpected disconnect, copy conflict, successful eject, and interrupted-operation recovery.

The final confirmation must show the freshly validated target, full affected scope, filesystem, and data-loss consequence. Test long disk names, duplicate names, missing serials, dynamically changing capacity/discovery state, and disappearance while confirmation is open. A disabled destructive action must have an understandable reason.

Verify keyboard-only navigation, predictable focus restoration, visible focus, VoiceOver labels and progress announcements, accessible tables and device hierarchy, error announcements, reduced motion, increased contrast, light/dark appearance, scalable text, and layouts at supported window sizes. Color and animation must not be the only state indicators.

Verify Unicode volume names, long names, the owner's regional number/date formats, and pluralized transfer counts. Add pseudolocalization, long translations, and right-to-left layout checks if those languages are introduced; shipping multiple languages is not a personal-use requirement. Destructive wording must remain unambiguous. Progress text distinguishes preparation, active mutation, verification, and indeterminate waits rather than fabricating percentages.

## 12. Performance and reliability measurements

Set practical acceptance budgets before treating the app as ready for everyday use, based on the owner's hardware and workload. This document contains no measured baseline or promised throughput.

For every result, record hardware, media, bridge, connection speed, OS, filesystem, backend versions, free space, corpus, caching conditions, thermal state, repetitions, and measurement method. Separate initial/warm runs and report variability rather than a single best value.

Measure:

- Device discovery latency and UI update latency during hotplug bursts.
- Main-thread stalls and input responsiveness during discovery, format output, large directory enumeration, and copying.
- Format duration by filesystem and capacity; distinguish quick-format behavior from any separately supported full initialization.
- Sequential copy throughput, many-small-file throughput, metadata overhead, source enumeration time, and optional verification overhead.
- Peak and sustained app/helper/backend memory, CPU use, open descriptors, thread/task counts, and growth during repeated mount/copy/eject cycles.
- Cancellation response before commit, time to surface disconnect, time to safe eject after writes, and recovery-state reconstruction after restart.
- Effect of concurrent reads, Finder activity, low free space, slow media, and backend backpressure.

Compare against a clearly identified relevant native or direct-backend baseline using the same workload. A backend bottleneck and a GUI scheduling problem require different remedies. Instrument measured regressions; do not add performance assertions that merely mirror implementation details or depend on uncontrolled CI timing.

## 13. Automated checks and readiness gates

Local automated checks run pure Swift tests, protocol/adapter tests with doubles, static checks, and deterministic UI smoke tests where supported. CI is optional and uses the same physical-disk prohibition. Image integration runs only with harness ownership checks. Local-installation, sacrificial-media, and Windows checks produce separate readiness evidence. No automated job can broaden target scope after a failure.

| Gate | Required acceptance evidence | Initial state |
| --- | --- | --- |
| G1 — Core correctness | Domain/state-machine tests pass; target identity, scope, arithmetic, and capability invariants covered. | PLANNED |
| G2 — Privilege boundary | Peer authentication, authorization, replay, path/executable validation, protocol skew, and duplicate-operation tests pass. | PLANNED |
| G3 — Image operations | Qualified formats complete and independently verify on owned images; harness containment checks pass. | PLANNED |
| G4 — Interruption safety | Commit/cancel races, app/helper/backend termination, hotplug, and recovery tests pass with no automatic replay. | PLANNED |
| G5 — Filesystem interoperability | Windows NTFS round trip and health checks pass for the intended local stack; FAT32/exFAT checks pass for intended cross-platform use. | PLANNED |
| G6 — Intended physical devices | Explicitly authorized sacrificial-media cases pass for intended drive/connection types; limitations recorded. | PLANNED |
| G7 — Local installation | Actual locally signed app, authenticated helper, installed backend, approval, update, and uninstall checks pass on the owner's Mac. | PLANNED |
| G8 — User experience | Core UI flows, accessibility, intended locale, and accurate error/progress states pass. | PLANNED |
| G9 — Performance | Measurements satisfy reviewed budgets; reliability runs show no unexplained resource growth or corruption. | PLANNED |
| G10 — Local dependency identity | Exact installed NTFS-3G/macFUSE versions, provenance, applicable personal-use terms, and compatibility are recorded. | PLANNED |

Everyday writable NTFS use requires G5 and applicable safety/install gates to pass for the owner's combination. A blocked NTFS provider may remain disabled while verified native-format features are used. That narrower scope is recorded explicitly and is not a passed NTFS gate. Additional OS versions, CPU architectures, and Windows builds need testing only when they become intended usage.

Any unexpected write to an unauthorized target, target identity substitution, privilege-boundary bypass, unreported data corruption, or automatic destructive replay blocks everyday use. Triage records must preserve original failing artifacts and record whether a fix requires repeating other affected gates.

## 14. Decisions and evidence still required

- Select the exact locally installed NTFS-3G/macFUSE combination and qualify it on the owner's Mac. An all-open-source bridge and project-owned FSKit implementation are not prerequisites.
- Establish the actual installation/approval steps, local signing identity, and compatibility of the chosen stack without silently changing machine security policy.
- Finalize provider-specific commit boundaries, safe cancellation behavior, filename/metadata policy, and mounted-volume ownership rules.
- Preserve the recorded macOS 27 host/toolchain identity; select the intended Windows target, sacrificial drives, local image-harness configuration, and interoperability corpus.
- Set measured-performance acceptance budgets and the required duration/repetitions of reliability runs.
- Create the implementation and test harness, then collect evidence. No gate is satisfied by this architecture document itself.
````

### Source snapshot: docs/implementation-roadmap.md

Live source: [docs/implementation-roadmap.md](docs/implementation-roadmap.md)

SHA-256: `52023f2569fb0fc8d0ba5c17559b96d72edc0dd7b347d9d1c31f4ed4c0f5ff2b`

````markdown
# Implementation roadmap

Status: all milestones planned; none passed. This repository currently contains documents only. This is a **personal-use app**, not a redistribution project. Milestones are dependency gates rather than calendar estimates. A finished native-only utility does not satisfy the requested NTFS-capable app.

## M0 — Prove the NTFS and privilege foundations

Start this feasibility work early because safe NTFS write support on this Mac remains unproven. The fixture-based native shell in M1 can proceed in parallel.

Deliver:

- A working candidate based on NTFS-3G and a compatible locally installed macFUSE backend, including exact versions, dependencies, personal-use terms, setup, and user approvals. Try an existing integration first; a new FSKit bridge is not the baseline.
- A minimal reproducible proof on the owner's current Mac using an isolated, owned disposable image: detect it, format NTFS, mount read-write, copy bytes through normal user file APIs, flush, unmount, and verify independently on Windows. A second clean Mac is not required.
- An installed development helper proof for mutual XPC authentication, scoped authorization, target-generation validation, and helper rejection of forged clients/requests.
- A backend-specific proof of target identity and exclusion during destructive calls, including Disk Arbitration remount races and device detach/name reuse. A cooperating app lock alone is insufficient.
- A decision record for the chosen bridge/backend on this Mac: macOS 27.0 (26A428), arm64 Mac16,8; Xcode 27.0 (27A5252f), Swift 6.4. Record the actual tested integration and its limitations.

Pass when the chosen local integration works and the evidence supports its operation semantics. The NTFS engine remains open source; macFUSE's separate terms do not create a public-distribution requirement for a personal build. If blocked, retain the evidence and evaluate a compatible integration; do not claim NTFS support from a successful compile. Read-only research and image fixtures can proceed independently of hardware authorization.

## M1 — Native shell and read-only discovery

Depends on the proposed module boundaries; may proceed in parallel with the research portion of M0.

Deliver an Xcode project, local Swift package, shared schemes, the observed toolchain pin, macOS 27 deployment target, Swift 6 strict-concurrency settings, and a native SwiftUI device browser using injected fixture catalogs first. Add Disk Arbitration/IOKit discovery, attachment generations, topology, stable selection, capability reasons, provider readiness, and accessible empty/error states. Root operations remain disabled.

Pass when attachment/removal and duplicate-name fixtures update correctly, a new attachment cannot inherit an old selection/plan, internal and protected disks are non-actionable, UI tests pass, and the real catalog performs only read-only inspection. Document the actual build/test commands once targets exist.

## M2 — Authenticated helper and recoverable operations

Depends on M0's privilege decisions and M1's contracts.

Deliver the signed ServiceManagement daemon, bounded/versioned XPC protocol, mutual code identity checks, per-request authorization, helper-side independent discovery/policy, immutable prepared plans, idempotency, lock ownership, durable journal, reconnectable progress, and lifecycle/uninstall behavior. Exercise operations against fake backends and isolated image fixtures.

Pass when forged/stale/replayed/incompatible requests fail safely, a restarted GUI reconnects without duplicating execution, helper restart never replays destructive work, prepared plans expire correctly, and installation/approval failures produce actionable UI. Physical-device writing remains behind the explicit qualification workflow.

## M3 — Native formatting, mount, and eject

Depends on M2 and the native-provider identity/exclusion proof.

Deliver whole-disk single-data-volume and eligible standalone-partition workflows for qualified FAT32, exFAT, APFS, and Mac OS Extended configurations. Add format option validation, exact-scope review, ordinary descendant unmount, commit boundary, on-disk verification, optional mount, and distinct partial outcomes. Add user-requested mount/unmount/eject and Finder opening.

Pass owned-image integration tests, malformed/unknown-topology negative cases, cancellation boundaries, busy-volume behavior, and crash/disconnect cases. Then validate on a specifically identified sacrificial external device within an explicitly authorized scope. Reuse valid existing authorization when target, scope, and relevant facts remain unchanged; request new authorization only when they change or it expires. Do not test protected-disk rejection by attempting to erase a real system disk.

## M4 — Qualified NTFS provider and Finder write access

Depends on M0, M2, and M3's common lifecycle.

Deliver the pinned/licensed engine and bridge packaging, provider setup/readiness UI, NTFS formatter, read-only-to-read-write switch, mount supervisor, dirty/hibernated/encrypted refusal paths, worker health, observed mount access checks, and clean eject behavior. Make provider limitations visible in capability results.

Pass Windows create/read/write/check/reconnect verification, macOS Finder and app interoperability, large/small-file data tests, actual provider failure cases, and app quit/session shutdown/helper update behavior on this host. An NTFS volume being listed, or a formatter exiting successfully, is not enough. Add more OS/architecture combinations only when another machine becomes an intended target.

## M5 — User-context transfer workflow

Depends on M1; native-volume work can proceed while M4 is underway. Final NTFS qualification depends on M4.

Deliver file panels/drop support, destination mount identity, incremental planning, FAT32/name/path preflight, conflict policies, bounded copy workers, per-file temporary-and-publish semantics, source mutation detection, optional byte verification, metadata reports, cancellation, and clear partial results. Original source files are preserved.

Pass destination unmount/path replacement attacks, late conflicts, symlink and Unicode cases, full-disk behavior, source changes, metadata limitations, huge directory trees, and interrupted copy cleanup. Compare measured throughput and resource use with a native copy baseline on the same device/dataset.

## M6 — Install and trust the personal app

Depends on all prior milestones for the enabled feature set.

Deliver a reproducible locally signed build, tested helper registration/approval, protected backend installation, a concise version/provenance manifest, manual update/uninstall instructions, accessibility review, user help, redacted diagnostics, and an acceptance record tied to the exact installed build.

Pass the [validation plan](validation-plan.md), with independent review of device safety and privilege boundaries. Enable only verified format/mount combinations. Distinguish format support, read-only mounting, and read-write mounting. Notarization, a public installer, an update server, Intel builds, and redistribution compliance work are deferred unless the user later wants to share the app.

## Parallel ownership

| Workstream | Owns | Dependency boundary |
| --- | --- | --- |
| Native app | SwiftUI features, presentation models, accessibility, UI tests | Consumes stable domain/contracts; no raw disk operations |
| Discovery and policy | Identity, topology, capabilities, pure validation | Coordinates schema changes with helper and providers |
| Helper and security | XPC, authorization, durable operations, trust/install lifecycle | Sole owner of privileged operation admission |
| Filesystem providers | Native/NTFS integration, manifests, qualification | May not bypass helper policy or weaken capability checks |
| Transfers | User-context copy/verify/conflict behavior | Uses mounted-volume identity and shared operation admission |
| Quality and local setup | Test fixtures, evidence, local signing/setup, compatibility | Reports observed results; does not infer support from passing mocks |

Delegate independent tasks with explicit file ownership. Agree on domain/IPC contract changes before implementation streams diverge. One integration owner resolves cross-module behavior and verifies the installed build; avoid broad concurrent edits to shared state-machine or authorization code.

## Completion evidence

Each milestone report records the exact commit/build, toolchain and OS build, provider versions/hashes, test commands, fixtures or sacrificial device identity, observed results, limitations, and unresolved failures. Use planned, passed, failed, or blocked status. A design document, screenshot, successful compilation, or mock test cannot substitute for real filesystem behavior.

The first complete end-to-end acceptance scenario is: connect an eligible external drive; inspect its identity and contents; explicitly erase it as NTFS; observe a writable mounted volume; copy representative files using both the app and Finder; verify content; eject safely; read/write and check it on Windows; reconnect to macOS without corruption. Repeat equivalent relevant scenarios for FAT32/exFAT and qualified Mac formats.
````

### Source snapshot: .agents/skills/mac-ntfs-disk-safety/SKILL.md

Live source: [.agents/skills/mac-ntfs-disk-safety/SKILL.md](.agents/skills/mac-ntfs-disk-safety/SKILL.md)

SHA-256: `59eca893ff7f56f9c258c26369cbaba694fe0dd40b10fa9c0d3df193810fc254`

````markdown
---
name: mac-ntfs-disk-safety
description: Design, implement, or review Mac NTFS device identity, formatting scope, disk-operation plans, cancellation, hot-plug behavior, and mount or eject admission. Use for code that can select or mutate a disk, not ordinary UI styling.
---

# Disk selection and operation safety

Read [architecture sections 5–8](../../../ARCHITECTURE.md) and the relevant identity/lifecycle sections of [privileged operations](../../../docs/privileged-operations.md). Use the [validation plan](../../../docs/validation-plan.md) for adversarial cases.

## Establish the actual scope

Separate whole-disk erase, existing simple-partition reformat, mount-mode change, unmount, and whole-device eject. A partition request cannot become a whole-device erase after a provider error. Resolve physical backing stores and every affected descendant. Internal, active boot/system/recovery, backup, unknown, and unsupported topologies fail eligibility even when a UI calls them external.

The GUI's selection is an intent. Bind helper work to its own live attachment identity, epoch, topology revision, plan digest, and provider build. BSD names, labels, volume UUIDs, and serials are supplementary locators/evidence; none alone authorizes a write. Detach, replacement, topology change, provider change, and helper restart invalidate stale plans.

## Implement the transition, not just the command

1. Prepare a bounded immutable plan and show the exact affected scope and data loss.
2. Bind confirmation and authorization to that current plan and authenticated session. Reuse existing authorization only within its original valid scope.
3. Acquire operation ownership, unmount normally, and revalidate identity/protection immediately before the provider's write boundary. A local lock or Disk Arbitration claim alone is not universal raw-device exclusion; require the selected backend's tested strategy.
4. Durably mark potential mutation before the first partition/filesystem write. Treat subsequent cancellation, timeout, disconnect, and process failure according to the provider's safe interruption contract.
5. Reprobe the outcome. Report precommit failure, partial/uncertain format, successful format with failed mount, and fully usable mount distinctly. Never automatically replay destructive work.

Do not add forced unmount, implicit repair, hidden repartition, or a generic process-kill timeout to make the happy path pass. Eject must account for all descendant mounts and active app transfers; another application's busy volume is a real refusal.

## Validate proportionally

Use pure graph/state-machine fixtures for boot protection, disk-name reuse, duplicate serials/UUIDs, races, stale confirmation, and every commit/cancel boundary. Exercise integration only with a harness-owned disposable image until a concrete sacrificial physical target and scope are authorized. Documentation and code work do not need repeated permission requests.

For review, identify the exact invariant, triggering event sequence, affected target, and smallest reproducible proof. For implementation, report the changed transition and tests actually run. Do not imply that mock success proves physical-device safety.
````

### Source snapshot: .agents/skills/mac-ntfs-filesystem-provider/SKILL.md

Live source: [.agents/skills/mac-ntfs-filesystem-provider/SKILL.md](.agents/skills/mac-ntfs-filesystem-provider/SKILL.md)

SHA-256: `30658aeba474d9dc1cf277327164556d10a8e6d3967320594bc480c24b71ef1b`

````markdown
---
name: mac-ntfs-filesystem-provider
description: Integrate or review Mac NTFS filesystem providers, including NTFS-3G with macFUSE, native format tools, provider readiness, sector and scheme limits, and read-only versus writable mount behavior. Use for filesystem backend changes or compatibility investigation.
---

# Filesystem provider integration

Read [filesystem support](../../../docs/filesystem-support.md) and the provider/mount sections of [architecture](../../../ARCHITECTURE.md). Consult [validation](../../../docs/validation-plan.md) for the relevant capability's evidence.

This is a personal app. Start with NTFS-3G/ntfsprogs and an existing compatible local macFUSE integration. macFUSE is separately licensed; do not label the entire stack wholly open source or impose commercial redistribution work on private use. A new FSKit bridge is an optional future project, not the default solution. FSKit/macFUSE supplies integration; it does not supply an NTFS engine by itself.

## Resolve a capability honestly

- Capture the actual host OS/build/architecture, engine and bridge versions/hashes, selected bridge backend, linked libraries, installation/approval state, and relevant source provenance.
- Separate format, read-only mount, read-write mount, health inspection, unmount, and eject. An installed binary or successful formatter is insufficient for write mounting.
- Evaluate media geometry, partition scheme, dirty/hibernated/encrypted state, filesystem features, competing mounts, and requesting-user permissions.
- Default unknown combinations to unavailable with a specific reason. Never inherit old writable qualification after an engine/backend/OS change without reviewing affected evidence.

Do not assume macFUSE's FSKit backend supports the selected NTFS-3G build, or that every macFUSE setup requires a kernel extension. Prove the exact integration on the macOS 27 host. Document any required user-visible system setup without bypassing platform protections.

## Backend invariants

Keep raw filesystem work out of the UI. Supply typed parameters to a helper-owned, allowlisted adapter. Handle native structured results where available and contain version-specific process-output parsing within the adapter. Reprobe actual output, including FAT32 versus FAT16 and partition geometry.

For existing NTFS, explicitly qualify `norecover` behavior; do not rely on NTFS-3G's recovery defaults. Refuse dirty/hibernated/BitLocker/unknown unsafe writing. Never delete hibernation data, force writes, invoke automatic repair, or enable unsupported Apple NTFS write flags. Independently safe read-only access can remain available with an accurate label.

Observe native read-only mounts before switching providers. Unmount cleanly, coordinate the specific target's mount lifecycle, acquire qualified ownership, and confirm actual device/provider/access mode afterward. Enforce owner mapping for the intended user; broad world-writable mount flags are not a permissions solution.

FAT32 files must fit within 4,294,967,295 bytes. The familiar 32 GB formatter/UI boundary is not a universal filesystem-size limit. Qualify larger volumes, logical/physical sectors, MBR/GPT limits, and target-device behavior; never advertise theoretical maxima as tested support.

## Evidence and output

Prefer the smallest disposable-image proof first; then run approved sacrificial-media and Windows interoperability checks. Record requested versus observed mount mode, byte results, clean eject, reconnect, and errors. State whether each finding is an upstream claim, a proposal, or a passed local test. If the bridge does not work, preserve the native app architecture and report the concrete blocker instead of pretending Finder writes are implemented.
````

### Source snapshot: .agents/skills/mac-ntfs-helper-security/SKILL.md

Live source: [.agents/skills/mac-ntfs-helper-security/SKILL.md](.agents/skills/mac-ntfs-helper-security/SKILL.md)

SHA-256: `1d85c1f50ad31fbafb3aceab10e369d2172da4ffa0afd7e1f027affb4eeaa4f0`

````markdown
---
name: mac-ntfs-helper-security
description: Design or review Mac NTFS ServiceManagement helper setup, authenticated XPC, scoped authorization, trusted backend execution, operation journaling, and mount-worker lifetime. Use when changing the privilege boundary or local helper installation.
---

# Privileged helper boundary

Read [privileged operations](../../../docs/privileged-operations.md), the process/contracts sections of [architecture](../../../ARCHITECTURE.md), and the relevant [validation cases](../../../docs/validation-plan.md).

The personal-use app needs a working locally signed app/helper pair, not a public distribution pipeline. Qualify the actual signing identity and ServiceManagement flow on this host. Do not substitute unauthenticated IPC or root shell scripts for a failing setup. A paid Developer ID account or notarization is not an architectural prerequisite for local use.

## Trace one request end to end

Check peer identity, schema bounds, protocol compatibility, client/session ownership, operation authorization, target identity, provider trust, execution, durable result, and reconnect behavior. A secure XPC listener does not make arbitrary client requests safe.

- Prefer public message-bound peer enforcement such as `NSXPCConnection.setCodeSigningRequirement(_:)` before resume, configured for both peers. Public Foundation does not expose an `auditToken` property on `NSXPCConnection`; never invent one or use PID lookup alone.
- Code signing identifies a peer; scoped Authorization Services rights permit an operation. Bind a one-use expiring helper plan to the authenticated session, canonical request, target epoch, provider, and right. Do not persist authorization external forms or secrets.
- Use a small typed operation API. Decode explicitly allowed classes or bounded versioned envelopes. Reject caller-supplied command names, executable paths, mount destinations, environment entries, and arbitrary flags.
- Generate mountpoints in a protected namespace using no-follow directory handling. Never let labels become root paths or options.
- Execute only pinned allowlisted system tools or approved root-controlled backend artifacts with protected dependencies. A user-writable Homebrew binary, app bundle, or dynamic library is not safe merely because its hash matched earlier. Use direct argument arrays and a fixed environment, never a shell.
- Keep normal file copying in the user process. Permission problems are not a reason to add a general root-copy endpoint.

## Own the operation lifetime

Durably record admission and potential mutation before acknowledging the corresponding transitions. Use idempotency keys and canonical request digests so reconnect cannot duplicate execution. Stream bounded sequenced events; resnapshot after a gap. Helper restart invalidates plans and reconciles live state without replaying writes.

Keep mount workers supervised independently of GUI lifetime. A provider PID alone is not instance identity. Define clean unmount, user logout, update, uninstall, provider crash, helper restart, and device removal behavior. Do not replace or terminate an active filesystem dependency to complete an update.

## Verification

Use fake authorization/target providers and installed test-helper fixtures for wrong-signature clients, spoofed helper, malformed IPC, replay, stale target, symlink mountpoints, replaceable backend libraries, and crashes around the durable commit boundary. No physical disk is required for these negative tests. Record public API availability and observed local setup behavior separately from assumptions.
````

### Source snapshot: .agents/skills/mac-ntfs-transfer-integrity/SKILL.md

Live source: [.agents/skills/mac-ntfs-transfer-integrity/SKILL.md](.agents/skills/mac-ntfs-transfer-integrity/SKILL.md)

SHA-256: `755aafcbb9f4ac290e2d2f628ebf77d47021aabe70c7dce25d2165340d482894`

````markdown
---
name: mac-ntfs-transfer-integrity
description: Implement or review Mac NTFS user-context file copying, destination mount identity, filename and FAT32 limits, conflict resolution, metadata handling, byte verification, temporary files, and cancellation. Use for transfer correctness or copy failures.
---

# User-context transfer integrity

Read [architecture section 9](../../../ARCHITECTURE.md) and the transfer cases in the [validation plan](../../../docs/validation-plan.md). The mounted filesystem is provided by the OS or qualified provider; the transfer service never becomes a privileged raw-filesystem writer.

## Protect the source and destination

Capture destination mount identity and attachment generation, then anchor traversal to verified directory handles and filesystem identity. Recheck at write/publication/cleanup boundaries. A vanished mount must not redirect writes into the underlying `/Volumes` directory or a replacement disk. Avoid following destination-ancestor symlinks; test the actual provider's descriptor-relative semantics.

Copy preserves originals. Enumerate incrementally, bound memory/I/O concurrency, and preflight free space, FAT32's 4,294,967,295-byte file limit, target name/path rules, case/Unicode collisions, and unsupported file types. Free-space and source-size estimates can change while the job runs.

Default conflicts to an explicit decision. Revalidate at publication so a file created after preflight is not silently overwritten. Preserve source symlinks only under a supported explicit policy, otherwise report/skip them; never follow them implicitly. Treat packages as directories, identify hard-link/metadata limits, and reject unsupported special files.

## Commit per file

Create a job-owned temporary sibling exclusively, stream with bounded buffers, close/flush as supported, optionally verify bytes, and publish using qualified same-filesystem rename semantics. Use no-replace semantics for new destinations. Rechecking an approved destination identity and then renaming is not an atomic compare-and-replace; another writer can change the path between the calls. Enable identity-preserving replacement only with a proven publication mechanism; otherwise return a conflict or offer keep-both/skip. Never delete the old destination before proving a safe replacement method. A folder is not one atomic transaction.

Keep per-item receipts for created/skipped/failed files, verification and metadata warnings, and remaining temporary files. Detect source changes with opened-file identity and before/after observations; invalidate a clean verification claim when the source changed. A checksum does not prove hardware persistence or full metadata fidelity.

On cancellation, stop new work, finish or abandon the current item at a safe boundary, close handles, and clean up only known job-owned files on the same verified attachment. Completed files remain. Defer cleanup if identity is lost. Do not automatically resume from a matching filename after reconnect.

## Test actual failure modes

Cover FAT32 oversize files, late conflicts, case/Unicode collisions, source mutation, full disk, destination unmount/path replacement, symlink escape, corrupted copy verification, metadata loss, and cancellation before/after publication. Inject a destination replacement specifically between final identity checking and publication; preserve the intervening file by the proven mechanism or conflict fallback. Verify originals survive failed replacement. Use injected faults and temporary fixture directories/images; never copy confidential user data as a test corpus.

Report “Copy complete” separately from “Safe to remove.” Ejection drains app jobs and still respects other applications holding files open. Keep byte progress, verification, and finalization distinct without blocking the main actor.
````
