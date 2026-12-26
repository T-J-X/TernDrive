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
