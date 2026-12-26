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
