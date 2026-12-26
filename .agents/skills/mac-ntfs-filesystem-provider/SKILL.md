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
