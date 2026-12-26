# Mac NTFS architecture

Status: implementation contract, written 2026-09-26. Implementation and contained validation are underway; [the execution record](docs/execution-tracker.md) distinguishes implemented/tested subsets from unresolved product gates. This document is not a claim that the full product is qualified. The user's chosen direction is a native Swift macOS GUI with an **open-source baseline for NTFS support**, built **for personal use, without redistribution**. Prefer an existing NTFS-3G/macFUSE integration over creating a filesystem driver.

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

Still excluded: NTFS encryption/compression administration, repair of corrupted filesystems, removal of Windows hibernation state, in-place filesystem conversion, secure erase, arbitrary device cloning, arbitrary partition editors, or a proprietary NTFS driver. The original v1 exclusions for BitLocker unlock and bootable installer creation were superseded by the user's explicit 27 September extension below. Quick formatting does not securely destroy prior data; the erase UI states this.

The user's 27 September extension adds a menu bar interface alongside the full window and automatic mounting of supported drives. Application-owned observation must survive closing the window. Source currently implements an explicit, one-use “Mount after formatting” continuation for a newly verified NTFS operation in the same live session. Normal native attachment mounting remains macOS-managed. Writable automount of existing NTFS requires independently qualified health admission, current attachment identity, provider ownership and lifetime; it remains unavailable. Preferences cannot bypass those gates or replay a mount after an uncertain result, reconnect or restart.

The subsequent authorized extension adds read-only ext-family/Btrfs providers, read-only BitLocker unlock, verified backups, per-drive rules, read-only health inspection, recovery from a regular image to a separate destination, storage/duplicate analysis, icon choices and a complete local installer app. These features keep separate capability and evidence gates. User-file work runs in the ordinary-user process; selecting an internal folder for recovery or analysis does not authorize raw access to or formatting of an internal disk. BitLocker secrets use a separate bounded credential channel, never journal records or process arguments. See the [current handover](handover.md) for implementation versus installed state.

The Bootable USB sidebar creates Linux hybrid media by preserving the authored raw layout, or prepares Windows UEFI/GPT/FAT32 media with large-WIM splitting. ISO parsing, extraction, Windows answer-file generation and staging run as the ordinary user. The helper accepts only a read-only, single-link regular-file descriptor, a bounded typed image descriptor and an eligible whole-device identity. It independently validates the image, issues an expiring source/target-bound plan, records the irreversible boundary, writes only its reviewed ranges and explicit trailing-clear region, reads them back and ejects through the retained device identity. It never accepts an arbitrary source path, command or destination path. Unknown commits are looked up, never replayed; after mutation begins, cancellation cannot terminate a write. Firmware combinations and actual boot results remain separately qualified. This is not an arbitrary cloning interface or a claim to all Rufus features; see [bootable USB](docs/bootable-usb.md).

Windows unattended options adapt the existing PXEase work without changing or starting PXEase. Windows edition/architecture comes from the inspected source. Selecting a PC installation disk automatically requires its own explicit option and confirmation; the default retains manual PC disk selection. The target PC's partition layout is distinct from the USB's partition map. An answer file that includes credentials is private staged content and may contain plaintext credentials; it is never placed in logs or the helper journal.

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

On 27 September the host was rechecked after reboot on macOS **27.2 `26B5091g`**. Xcode, Swift and selected SDK `26A5419a` were unchanged. Dated evidence distinguishes the new image tests from the earlier physical operation and installed build.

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

The diagram shows logical components, not a promise that every box needs a package or process. The GUI catalog is advisory. Before any privileged action, the helper discovers the target independently and applies its own policy. The UI cannot grant eligibility by setting a Boolean. Ordinary-user ejection can use public Disk Arbitration through a dedicated service that freshly validates the target/protection graph, drains app transfers, normally unmounts the complete descendant scope, and waits for OS-confirmed eject. It never elevates, force-unmounts, or treats a UI flag as target authority; any operation requiring privilege still uses the authenticated helper.

The NTFS mount worker's privilege model depends on the selected bridge. Open/configure the device with the least privilege its supported API permits, then drop unnecessary privileges where feasible. Record unavoidable root work and its attack surface during provider qualification. Never assume a provider process can be killed when the app quits: an active filesystem may still serve Finder I/O.

## 4. Proposed repository and module structure

The implementation follows this layout, with helper policy/journal runtime in the testable `HelperRuntime` package target and a `MacNTFSProbe` executable for read-only diagnostics and self-created file benchmarks. Keep a single Xcode app project with shared schemes for the application and daemon, and a local Swift package for reusable/testable modules. Do not introduce a project generator until there is a concrete need.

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

Generic interrupted-copy resumption remains deferred. The separately authorized backup engine supports verified incremental reruns and cancellation/resume through immutable file versions and a private bounded manifest. It verifies both source and existing destination bytes before skipping work. Reconnection requires a fresh current mount capability, uniquely matched helper device identity and the destination's retained folder/marker identity; finding a filename, volume UUID or `.partial` file alone never grants reuse. A per-drive rule may request a named backup only after this fresh validation. No disk format or boot write resumes automatically.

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
