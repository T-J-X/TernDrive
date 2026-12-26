# Implementation roadmap

Status: implementation underway. [The execution record](execution-tracker.md) maps jobs to implementation owners, tests, and unresolved gates; the requirements below remain the full acceptance criteria. This is a **personal-use app**, not a redistribution project. Milestones are dependency gates rather than calendar estimates. A finished native-only utility does not satisfy the requested NTFS-capable app.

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
