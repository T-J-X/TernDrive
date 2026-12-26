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
