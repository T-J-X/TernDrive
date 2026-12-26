# Privileged operations, disk identity, and recovery

Status: security contract for the owner's personal Mac; helper implementation is underway and privileged installation remains unqualified. [The execution record](execution-tracker.md) records passed subsets and blockers, including the [unprivileged mutual XPC signing proof](evidence/signing-probe.md). This document defines the security boundary and operation contract for the native Swift application. The initial deployment target is macOS 27. The observed host is macOS 27.0 build 26A428, arm64 Mac16,8, with Xcode 27.0 build 27A5252f and Swift 6.4 (`swiftlang-6.4.0.33.1`), using Swift 6 language mode. These exact versions are the first qualification target; the version numbers do not imply a stable toolchain or a passed test. Record the exact SDK and dependency builds alongside them. Wider OS or hardware qualification is outside the initial scope.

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
