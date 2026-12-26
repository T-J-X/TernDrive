# Existing Windows NTFS: TxF admission research

2026-09-27. **Research only; the current write guard is unchanged.** This review used pinned public source and previously recorded immutable diagnostics. It did not open a disk image, mount a filesystem, write media, or start Windows.

The immediate compatibility obstacle is resident `$LOGGED_UTILITY_STREAM` (`0x100`) named `$TXF_DATA`, present on the root and `$Extend/$RmMetadata/$Txf` of the Windows-created fixture. A clean NTFS dirty bit and `$LogFile` do not, by themselves, classify the separate transactional resource manager. The current guard therefore still refuses this volume. The successful Windows/macOS read-only and round-trip subsets remain recorded in [existing mount evidence](ntfs-existing-mount.md).

## What the source establishes

* The pinned NTFS-3G 2026.9.18 archive SHA-256 is `bcf3cf301a79e42d330128ffb52d4cf615bd1d30c10a92d9d8d14f2bb4fcd9bf`. In the actual candidate source, `libntfs-3g/volume.c:853–913` repairs **nonresident** root `$TXF_DATA` by truncating and rewriting it. The resident branch does not perform that conversion. `attrib.c:3994–4006` separately forbids converting `$TXF_DATA` to nonresident form. Neither routine decodes TxF transaction state. Generic preservation of a resident attribute is plausible; inactivity is not established by those routines.
* Linux NTFS3 was read at commit [`fd179f8a05be3ccae366b9b96e176b51fbe54aab`](https://github.com/torvalds/linux/tree/fd179f8a05be3ccae366b9b96e176b51fbe54aab/fs/ntfs3). All direct `.c`/`.h` files in `fs/ntfs3` were searched. The sole `ATTR_LOGGED_UTILITY_STREAM` handling outside its enum is generic resident-attribute acceptance in [`fslog.c`](https://github.com/torvalds/linux/blob/fd179f8a05be3ccae366b9b96e176b51fbe54aab/fs/ntfs3/fslog.c#L2830). [`super.c`](https://github.com/torvalds/linux/blob/fd179f8a05be3ccae366b9b96e176b51fbe54aab/fs/ntfs3/super.c#L1406) loads/replays NTFS `$LogFile` before its writable mount decision. No TxF/KTM/CLFS inactivity parser was found in this source scope. NTFS3 mounting such a filesystem is not a reusable zero-write TxF admission proof.
* libfsntfs was pinned at [`84e98ff25092e2c422d392194783e22c9d280af9`](https://github.com/libyal/libfsntfs/tree/84e98ff25092e2c422d392194783e22c9d280af9). Its [56-byte TxF definition](https://github.com/libyal/libfsntfs/blob/84e98ff25092e2c422d392194783e22c9d280af9/libfsntfs/fsntfs_txf_data.h) and [format notes](https://github.com/libyal/libfsntfs/blob/84e98ff25092e2c422d392194783e22c9d280af9/documentation/New%20Technologies%20File%20System%20%28NTFS%29.asciidoc#L2589) retain unknown fields and uncertain flag semantics. The notes describe separate CLFS `KtmLog` and `TxfLog` streams, `$Tops` recovery metadata and undo data, and `$Txf` files retained for transactional deletion/overwrite. This is a forensic decoding aid, not an inactive-state validator.

Local source URL/hash inventories and licenses are retained in `.build/txf-admission-research/{linux,libfsntfs}-sources.json`; Linux source is GPL-2.0 and the consulted libfsntfs structure header is LGPL-3.0-or-later. No source was incorporated into the provider.

## Concrete layout mismatch

The original immutable diagnostic report is `.build/existing-ntfs-fixtures/windows-complete-metadata-wjqnx93h/result.json`, SHA-256 `c63b0ded65b7a6e8224eb6f429e9b86861cc3a3acb4684b6e77c0fdf95a2bd05`. It reports two resident 56-byte payloads, 95 allocated records, 309 attributes, zero write attempts, and unchanged complete image bytes. Its diagnostic bypass is explicitly **not** writable admission.

Applying libfsntfs's published RM-root offset of 6 to the recorded bytes gives:

| Payload | Published offset 6, interpreted as MFT reference | Observed offset 0, interpreted as MFT reference |
| --- | --- | --- |
| Root, record 5 | record 65,541, sequence 1 | record 5, sequence 5 |
| `$Txf`, record 31 | record 131,077, sequence 1 | record 5, sequence 5 |

The later full inventory establishes only 256 MFT record slots, so both published-layout references lie outside this MFT. The published decoder therefore does not identify the observed root. The offset-0 match is an observation, **not** a replacement layout specification. In particular, the aligned value 2 at root offset 48 must not be promoted to an “inactive” flag without an independent semantic oracle. The saved calculation is `.build/txf-admission-research/fixture-layout-comparison.json`; it only decodes the existing report, with no media access.

## The absent-log shortcut is ruled out

The engine owner's subsequent immutable full inventory is `.build/existing-ntfs-fixtures/windows-txf-inventory-ofu53jel/result.json`, SHA-256 `552eb058f6de84fa6508584085e95430fc70d9fec2cb533dca392d86b8baf4f0`. It covers all 95 allocated records and directory entries; its source is `O_RDONLY`, write attempts are zero, and complete image SHA-256 remains `fe4196fb466cac9f42dce22b017742ba808129e2d716c5cb2c515e3556089706`.

`$TxfLog` actually contains `$Tops`, `$TxfLog.blf` and both `$TxfLogContainer00000000000000000001`/`02` files. `$Txf` contains only its self/parent entries. Consequently, admitting a never-initialized RM merely because its log files are absent cannot solve this fixture. Empty `$Txf` alone does not classify the recovery state of the existing log/TOPS files.

## The next bounded experiment

The useful next step is to correlate the initialized log structures with the documented Windows RM state, rather than to admit a matching payload template.

1. Use the completed immutable allocated-MFT, stream, parent-reference and directory-index inventory as the structural baseline. Identify `$RmMetadata`, `$TxfLog` and `$Txf` by validated references and sequence numbers. A record number, path string, apparent empty directory, or absent name in a partial listing is insufficient. Account for extra resource managers, hard links, extension records and allocation. The NTFS engine workstream owns this inspection.
2. On a separately owned Windows clone, use the documented read-only `FSCTL_TXFS_QUERY_RM_INFORMATION` and `FSCTL_TXFS_GET_METADATA_INFO` calls as an oracle. Capture exact output sizes, RM state, transaction count, log range, `TopsUsed`, file TxF identifiers, locking transaction, last LSN and transaction state. Do not start/reset the RM merely to obtain an answer. Microsoft documents `ERROR_RM_NOT_ACTIVE` when the RM has not started. A query result is evidence at that instant; it is not an offline attestation for a later attachment.
3. Bind the oracle to a normal offline/shutdown snapshot and compare the **complete** read-only metadata inventory. Establish field meanings and distinguish never-started, initialized-but-idle, committed, rolled-back, active and prepared/in-doubt states using separately owned positive and negative fixtures. Clean NTFS `$LogFile` should be varied independently from TxF state. Do not intentionally crash or change a guest as part of this source-only task.
4. Only after a discriminating structure is demonstrated, propose a versioned bounded parser for that subset. Every unknown field, extra stream/RM, missing recovery component, unresolved file reference or unsupported state must continue to refuse. Preserve resident payload bytes verbatim. Continue refusing nonresident `$TXF_DATA`, `$EFS` and other utility stream names; accepting attribute type `0x100` generally would widen the gate incorrectly.

The public query contracts are retained under `.build/existing-ntfs-research/public-txf/microsoft-sources.json`. Microsoft's [RM query documentation](https://learn.microsoft.com/en-us/windows/win32/api/winioctl/ni-winioctl-fsctl_txfs_query_rm_information) and [output structure](https://learn.microsoft.com/en-us/windows/win32/api/winioctl/ns-winioctl-txfs_query_rm_information) distinguish an RM ready to accept transactions from the number active at query time. An active RM with zero active transactions is not the same statement as a never-started RM.

## Required admission and preservation cases

If the oracle supports a narrow parser, its adversarial tests should mutate individual fields and graph relationships, rather than only compare golden payloads: resident length/offset/name/flags, duplicate TxF attributes, wrong RM reference or sequence, unsupported versions, each state/LSN boundary, additional RM metadata, nonempty `$Txf`, malformed or unexpected CLFS/TOPS streams, and payloads moved into extension records. Each refusal must occur before the first writable open/callback and leave the complete owned image unchanged.

Actual writer qualification must then exercise ordinary file creation, overwrite, rename, deletion, directory expansion and root MFT pressure, checking every admitted TxF payload/stream byte before and after. Windows must subsequently verify all user-file bytes, query the RM again and pass read-only `chkdsk`. A negative TxF-state fixture must remain refused even when the ordinary NTFS journal is clean. None of these new writer cases has been run by this research task.

The original inventory also contains system metadata flags on records beyond the formatter's fixed system-record range. Any follow-on admission change must classify those records through validated metadata relationships and semantics; increasing a numeric record cutoff would be another unsupported template assumption.

At this checkpoint there is no defensible general offline TxF inactivity predicate in the reviewed sources. The simplest absent-log hypothesis is ruled out for the actual Windows fixture. The concrete next experiment is the Windows query oracle followed by bounded log/TOPS correlation; it is not yet an enabled provider capability.
