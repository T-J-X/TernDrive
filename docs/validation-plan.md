# Validation and personal-use readiness plan

Status: acceptance contract. The initial gate states below are historical starting states; use [the execution record](execution-tracker.md) for actual current outcomes and linked evidence. Implementation, pure tests, and contained image validation began on 26 September 2026. No physical media have been authorized for destructive testing. The goal is reliable private use on the owner's Mac and intended drives, not public distribution. A filesystem or provider is usable only after its corresponding evidence passes for that setup.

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

### Installation and release checklist

Record the candidate tree, app version and build, macOS build, CPU, signing identities and artifact digests with each result. Keep these checks independent. A successful upgrade or dry run cannot establish first installation. The personal setup gate and optional distribution checks have different scopes.

| Check | Current state | Evidence required on an authorized Mac |
| --- | --- | --- |
| Clean first install and first launch | **Blocked for new package preparation on a clean host** | Start with no protected app, alias or service. Use only a separately reviewed, already-bound installer. Check refusal of unauthorized installation. After explicit approval, verify installed app and embedded helper against the binding, the protected path and ownership, the Applications alias after a fresh Finder launch, and the user-facing helper approval state. Record app opening, helper readiness and filesystem capability separately. |
| Existing installation, upgrade and rollback | **Pending** | Identify the old trusted app and helper. Confirm active work blocks replacement. Check cancelled authorization, interrupted setup, protocol skew and the verified upgraded pair. Interrupt the unregister reply and confirm an unknown registration is queried before retry, with no automatic restoration or replacement. Demonstrate recovery to a supported known-good combination and recheck both identities. Restoring a registration alone cannot prove binary rollback. |
| Native package and signing | **Pending** | Verify the signed installer wrapper, reviewed component digest, app, embedded helper, designated requirements and entitlements. Compare the native `ditto` ZIP against the signed wrapper. After extraction, verify the full inventory, launcher mode `0755`, bound PKG digest and code signatures again. The personal component PKG has no independent product signature. If a distribution channel is later approved, verify its required package signature, notarization, stapling and Gatekeeper assessment on the exact delivered artifacts before claiming those properties. |
| Updater and channel | **Blocked** | Confirm the distribution owner and exact URLs. Check the installed macOS 27.0 minimum, matching source and embedded public keys, manual-only settings and release version. Run the CryptoKit positive and negative cases. Verify the signature over the final DMG against the owner’s independently trusted key. Check a new version and build, a pinned retry, a changed package or manifest, interrupted metadata rollback and preservation of owner edits. From Settings with the main window closed, verify one inline result. Reopen the window, test the menu alert and compatible link, then confirm no stale action survives a failed check. The advisory interface never installs an update. |

**Why first install stays open.** [Personal package preparation](../scripts/pkg/protected_release.py) checks the existing directory chain through `/Library/Application Support/TernDrive/TernDrive.app`. [Alias generation](../LocalSetup/prepare_app_alias.swift) requires that fixed root-owned directory, denies group or other write access and checks the staged bookmark. Never substitute a placeholder or weaken those checks. A clean source checkout cannot create its own initial protected target through this flow.

The [bound installer flow](../LocalSetup/Installer/Sources/InstallerCore/InstallerFlow.swift) allows a missing previous app and skips unregistering it. The [installer service](../LocalSetup/Installer/Sources/InstallerCore/InstallerService.swift) opens the protected bundle directly. Its success alone cannot prove that a packaged alias resolves from Applications on a clean host. Review that case separately before recommending first setup. A fresh-host package creation path remains outside this contract.

The package carries a Finder bookmark made on the build host. The [preinstall checks](../LocalSetup/prepare_protected_install.py) compare an existing alias with the retained digest. Include a second host with a different valid alias. Record any refusal, verify that its previous installation survives, and do not overwrite the alias to force a pass. On the clean host quit the app first, launch from Applications, and confirm the resolved executable and helper identities. A successful registration, an approval prompt and a live authenticated catalog are different observations.

Before replacement, preserve the trusted version, app and helper hashes, registration state and recovery package. Deny administrator approval after quiescence and verify restoration only for that unchanged previous pair. Interrupt verification separately. If replacement may have begun, withhold launch and inspect the installed bytes independently. Test a separately approved rollback using the retained trusted pair, then recheck Finder, Service Management, authenticated protocol, pending receipts and owned resources. Do not assume that restoring a registration reverts installed binaries.

Portable evidence is limited to the [launcher plans and in-memory checks](cloud-fixture-validation.md#run-isolated-linux-checks). The Linux installer target excludes the system service, trust implementation and executable. Synthetic callbacks test state transitions only. The update tests use local metadata and injected responses.

### Native drive acceptance order

1. **Build and fixture UI.** Record the exact signed tree, Apple Silicon model, macOS build, Xcode and SDK. Run [the isolated commands](cloud-fixture-validation.md#repeat-on-an-authorized-mac) and retain result bundles. Exercise 880 × 600 and 1100 × 740. For the README, use only an authorized, reviewed fixture capture of Drive Health or Storage Analysis, labeled as sample data.
2. **Identity and privilege.** Verify both signed peers, the helper protocol and the Service Management state. Deny wrong or disconnected peers, cancellation, expired consent, changed selection, competing work and shutdown before submission. Interrupt a first reply and recover its exact intent without replay. During copy drain replace the mount, refresh the catalog or disconnect XPC. Confirm that only a new clean eject in the original session can indicate safe removal. Deliver Disk Arbitration changes both before and after the final helper reply. A stale confirmation must read “Previously Ejected” instead of offering “Safe to remove”. Record busy, unmounted, externally removed and uncertain outcomes separately.
3. **Approved disposable images.** Use a separate harness-owned test environment. Start read-only. Confirm APFS parent stores, volume roles, duplicate identities, encryption and backup protection. Compare native NTFS read-only discovery with the pinned engine and bridge on this exact OS build. Refuse writes for dirty, hibernated, encrypted, uncertain TxF or otherwise unqualified volumes. Keep the reviewed descriptor, privilege-drop and no-recovery behavior. A parsed header or successful app launch proves none of these.
4. **Separate write and physical approvals.** Only with explicit approval on the named test image, run the [interoperability matrix](#8-ntfs-interoperability-and-local-backend-qualification). Record corpus hashes before and after copy, flush, clean eject, reconnect and Windows read-back. Keep the [sacrificial device campaign](#9-sacrificial-physical-media-campaign) separate, with exact target, scope and stop conditions. No personal data or previously named media is authorized by this checklist.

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
| G7 — Local installation | Check [first install and first launch separately from upgrade and rollback](#installation-and-release-checklist). Verify the locally signed app, authenticated helper, installed backend, approval and removal. | OPEN |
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
