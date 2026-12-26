# Offline TxF / CLFS source follow-up

2026-09-27. Research only. No provider source, admission rule, media, guest, mount or installed artifact was changed by this work. Public source was downloaded for reading; no downloaded parser was built, installed, imported or run. The local calculations read previously saved JSON reports only.

There is still no defensible offline clean/inactive TxF predicate in the reviewed implementations. Three additional projects provide useful structure and forensic decoding, but none implements a complete TxF/KTM recovery-state validator. The Windows oracle provides a concrete live-idle observation to correlate; it does not authorize writing a later attachment.

## Pinned implementations

| Source | What it implements | Limit relevant to admission |
| --- | --- | --- |
| [dissect.clfs](https://github.com/fox-it/dissect.clfs/tree/0c96c5b514563ce7529b70e43e2619b4b13c31e9), commit `0c96c5b514563ce7529b70e43e2619b4b13c31e9`, AGPL-3.0 | Persistent CLFS base/control/client/container structures; client LSN fields; opaque container record payloads | `BlockHeader` replaces sector fixups without verifying the stored checksum. Base iteration exposes normal and shadow records; it does not establish authoritative recovery state. No TxF/TOPS/KTM transaction-outcome decoder is present in the reviewed module. The container loop is forensic iteration, not a bounded admission proof. |
| [libfsclfs](https://github.com/libyal/libfsclfs/tree/9504e0f34ea95e7c8408dd3f104b8d5c201331a4), commit `9504e0f34ea95e7c8408dd3f104b8d5c201331a4`, LGPL-3.0-or-later | CLFS stores, streams, containers, owner pages and records; detailed format notes | README explicitly says experimental, format analysis only, with “Finish library” planned. Notes still call the block checksum unknown; the inspected block reader prints the checksum for debugging rather than checking it. Format notes describe dump-count ordering of shadow metadata, but there is no complete TxF/RM clean-state decision. |
| [libftxf](https://github.com/libyal/libftxf/tree/2d47293416ea54f46dca30e81ac31b8e9321c121), commit `2d47293416ea54f46dca30e81ac31b8e9321c121`, LGPL-3.0-or-later | Experimental individual TxF record decoding, including update-journal entry lists | Record header retains many unknown fields. Public record state stores only record size; no transaction table, prepared/in-doubt resolution, TOPS occupancy validation or RM checkpoint authority is implemented. Remaining name bounds TODOs further preclude treating it as a ready admission parser. |

Every consulted source URL, immutable commit and SHA-256 is recorded in `.build/txf-clfs-research/sources.json`, SHA-256 `c4c3170eb27bdb798ab7ff834b62a02e46b750500e15666d3cc0146302996a0b`. The key CLFS format document has SHA-256 `a95b07714e99a8038ade5290171c09ee0acc734e5bf30ba6441a5a913e5388a6`; the libftxf record decoder is `518a63a28279539854ae73372f2012ea711d9f0df22df8dfe8dc5c3a0168a129`. No code from these projects was incorporated into TernDrive.

The existing libfsntfs TOPS notes remain explicitly tentative: offsets 32 and 48 are labelled possible base/last-flushed LSN fields; offset 72 is “Restart LSN?”. They do not define an inactive-state flag. See the [prior research](ntfs-txf-admission-research.md) for its source pin and the resident `$TXF_DATA` layout mismatch.

## Saved-report observations

The immutable inventory `.build/existing-ntfs-fixtures/windows-txf-inventory-zm283i3p/result.json` has SHA-256 `d68c4ac42a4a112dcfcdf98c1aa387983c21bf2033ca5b654afa9e5202c40bb9`. It records the unchanged original image, zero write callbacks, the complete allocated MFT/directory inventory, per-stream SHA-256 and bounded prefixes.

- The entire 1 MiB `$Tops:$T` stream digest matches 1 MiB of zero bytes. The complete second 2 MiB log container likewise matches zero bytes. These conclusions use full-stream digests, not only their zero 4 KiB prefixes.
- The first 2 MiB log container is **not** zero: its prefix contains a CLFS block header with client ID 2 and nonzero record material. The 64 KiB base log file is also nonzero. Thus zero TOPS usage cannot stand in for absent transaction-log state.
- The 100-byte TOPS metadata GUID at offset 8 decodes to `9df5e806-ba64-11f1-b61d-cb744f2264c8`, matching the later Windows root-RM query's `RMName`. The raw unsigned 64-bit value at offset 32 is 1, matching that query's tail LSN. Offset 48 is also 1, whereas the live query's current LSN is 1024. This is a useful field-correlation observation across two separately bound snapshots, not a replacement format specification; “last flushed” and “current” need not denote the same event.

These calculations are retained in `.build/txf-clfs-research/saved-report-correlation.json`, SHA-256 `a0a66735b6f5b6308a068042d0de30a796df026d51fca5a228a84ec585b76e58`. No source image was opened to obtain them.

The Windows oracle is `LocalSetup/WindowsQualification/Evidence/windows-txf-9a7a98e5-af88-46c1-ade9-86c38d0cc178.json`, SHA-256 `e4905ec102694401acdfe743d3de5b5ee8eb59356d47aa606d13de49bcfc6993`. The separate guest owner records the corrected run's 66-file verification, clean dirty bit, read-only `chkdsk` exit 0, normal offline/shutdown and independent return-image lease; the earlier seed-phase failure remains in history. Its successful root query reports ACTIVE (2), zero active transactions, zero TOPS bytes used, 1 MiB TOPS capacity, tail/current/archive LSNs 1/1024/0 and two 2 MiB containers. Root-file metadata reports no locking transaction and transaction state NONE; an ordinary payload returns documented `ERROR_NO_TXF_METADATA` (6816). These file-specific results do not inventory all transaction participants or other resource managers.

## Public contract cross-check

The independent public-document review is `.build/txf-public-contract/findings.md`, SHA-256 `1dd4a9d232fda4a0c67a4a9aac1a89972ee4d2114b694873c8cb50a9ba775356`. Its manifest pins 26 Microsoft documents and their content hashes in `microsoft-sources.json`, SHA-256 `d7d99d136617f12d73b4f2c004e2d43f804d8ed734e9727409ebef5a12403662`.

- [KTM Recovery Processing](https://learn.microsoft.com/en-us/windows/win32/ktm/recovery-processing) explicitly permits resource managers to create or enlist in new transactions during recovery. A ready RM is therefore not, by itself, a documented recovery-complete signal.
- [TXFS_GET_METADATA_INFO_OUT](https://learn.microsoft.com/en-us/windows/win32/api/winioctl/ns-winioctl-txfs_get_metadata_info_out) describes the transaction locking the specified file and that file's last log record. Its structure is not a published serialization of the resident NTFS attribute.
- [CLFS terminology](https://learn.microsoft.com/en-us/windows-hardware/drivers/kernel/clfs-terminology) distinguishes recovery retention from archival retention. LSNs belong to a particular stream; values from `KtmLog` and `TxfLog` must not be compared as one sequence.
- The recorded flags `0x28010` include prefer availability, do-not-reset-next-start and growth by container count. Microsoft's [TxF glossary](https://learn.microsoft.com/en-us/windows/win32/fileio/glossary) documents that availability policy can abort transactions even when consistency could be lost. **No such abort was demonstrated in this fixture.** The policy is another reason not to treat an idle observation as proof of every historical distributed outcome.
- The saved oracle has no `FSCTL_TXFS_LIST_TRANSACTIONS` result. Do not describe a zero counter as a completed empty transaction enumeration. The enumeration itself is bounded to one RM and one query and may change between calls.

## Concrete remaining gap

A safe future parser would need independently established, versioned rules for authoritative CLFS metadata/shadow selection, torn-write and checksum validity, container ownership and complete LSN traversal, TxF/KTM checkpoint and transaction-table meaning, prepared/in-doubt outcomes, and TOPS live-page ownership. It must bind those rules to all on-volume resource managers and file references. A successful forensic record decode supplies only part of that evidence.

The live query's active count and per-file state are not documented offline attestations. A Windows-mounted clone may also complete recovery before it is queried. Matching the current idle example, matching its 56-byte resident attributes, finding empty `$Txf`, or finding all-zero TOPS data would not distinguish every unsupported recovery history.

The smallest useful continuation is the already-owned immutable post-shutdown inventory comparison, followed by separately owned, explicitly scoped transactional histories that distinguish commit, rollback, active and prepared/in-doubt state. A transaction-list query can improve the live oracle, but even an empty list does not replace offline validation. No guard loosening or additional writable capability is justified by this source review.
