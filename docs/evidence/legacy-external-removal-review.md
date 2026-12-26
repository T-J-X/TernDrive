# Installed build-3 external-removal maintenance review

Reviewed 26 September 2026. **Status: read-only observations and a reviewed, bounded recovery design; no maintenance execution is claimed by this record.** The [handover](../../handover.md) remains the operational entrypoint. The Lexar contains the user's media and is not an authorized test target.

This review concerns only installed helper SHA-256 `d08955f046f9af7b122b77b03d58871f00243afb9480e181d9b50f845df3093c`, startup epoch `8E008ACE-2815-44CA-9EBC-5AB645BD8C2B`, and operation `B401AB1A-2FC7-4C2E-8BD2-A2E58934F1A8`. It is not a general unreachable-helper bypass.

## Observed evidence

The installed app executable still hashes to `14d81dc5342ddfb44855af342bdfb73bf714da6a41dbba60006088f322af41de`. The protected helper and preserved signed `.build/xcode/Build/Products/Debug/TernDrive.app` helper both have the exact hash above. Root `lsof` identifies the executing helper's text as protected inode `128635032`, size `4,769,520`. `launchctl print system/personal.macntfs.helper` reported PID `59034`, one run, no exit, the same build-3 parent, and an active Mach service. The protected startup receipt contains the matching helper hash and epoch. None of these observations alone establishes quiescence.

The parent collected read-only administrator evidence using native system authentication; no password entered chat or command arguments. Raw records are retained locally:

| Evidence | Local capture | SHA-256 |
| --- | --- | --- |
| Complete production journal row | `.build/legacy-review/journal.txt` | `0245316e4df191d9fd908acb215f7ce61440aa69126f9b891dd968b1073745ed` |
| Helper descriptor census | `.build/legacy-review/helper_handles.txt` | `1aca0337aced2f7624017a1e5eaa77a947d0ce1ec6bf53cd14a36cdf7a03cb13` |
| Process census | `.build/legacy-review/processes.txt` | `473bb9f7f368afe1e274fa92b1d5a53e6c51fe877c63c35e5e30b2eaf343bc3a` |
| Preserved fixture metadata | `.build/legacy-review/fixture_stat.txt` | `e1c6c0c94a7d16d52d3cc0ccee720b00a7eb51c22a4a59e66a686f00ab749ca8` |
| Preserved fixture ownership/ACL listing | `.build/legacy-review/fixture_acl.txt` | `d4ad05cd407aea5a9a90c2769634d4417ad6de08a70fab9e5f5157719defcc00` |

These captures are evidence, not inputs trusted by a privileged runtime. The journal capture's hash is the report hash, **not the hash of the original SQLite `record` BLOB**; capture the latter separately before migration.

The journal contains exactly one operation. Its request is `84674755-42E0-4356-82B3-22E2ED520448`, principal is UID `501` / audit session `100022`, canonical commit digest is `abe1a7fd167353d36e3560832eb03fdc59eb6cddcd8c461e9965afcbcc3dc97c`, and plan digest is `d335db234d8d5bf28ac42365e89f9065b6f3968b994cd57e2dca63563ae75947`. It has `mutationMayHaveBegun: true`, `workerMayExist: true`, phase `outcomeUnknown`, and ten events. Sequence 8 is `mountedWritable`; sequence 9 is the first helper `unmountingOwned`; sequence 10 is `outcomeUnknown`. The user-confirmed external unmount/removal preceded sequence 9.

Root `lsof` found only these disk descriptors: FD 4, read-only `/dev/rdisk6`; FD 5 and FD 10, writable `/dev/disk6s1`. There were **no PIPE descriptors** and no helper children or provider workers. This independently supports an exited worker and closed diagnostic reader; it does not expose the old supervisor's private `waitpid` status and must not be called a directly observed clean child exit.

Read-only `ioreg -r -c IOMedia -l -w0` positively showed:

- Whole media `4294971072` (`0x100000ec0`): `!registered`, `!matched`, `inactive`, `Open=Yes`.
- Mounted partition `4295016444` (`0x10000bffc`): `!registered`, `!matched`, `inactive`, `Open=Yes`.
- No TernDrive/macFUSE mount remained. The historical mount path is `/Volumes/TernDrive/355ea36e0c944bffade8665113f671f5`, token `355ea36e0c944bffade8665113f671f5`, filesystem ID `905969687:30`.

The public SDK did not supply an `IOServiceGetState` declaration in the reviewed interfaces. A fixed-command, bounded parser of the exact original IOMedia header IDs and separate comma-delimited state tokens can reproduce this observed-host evidence. Require exactly one matching header for each ID and all three negative/retired states. Do not search merely for the substring `active`, which also occurs in `inactive`, and do not substitute absent BSD names for positive retirement evidence.

## Why admission remains denied during the final checks

Two independent read-only reviews reached the same conclusion for the legacy implementation. The proof is a continuing state invariant, not an assumption that two identical snapshots prevent races:

1. `OperationCoordinator.commit` requires `retainedOperations.isEmpty`, then sets `admissionInProgress` before its first suspension. The original format's `activeOperation` lasts through resource retention and its final durable transition. A second formatter cannot have been admitted alongside this retained operation.
2. New owned-image qualification requires `canQuiesce`, which also requires no retained operation. Existing qualification reconciliation can normally eject/delete its own fixture, but the physical commit required no qualification task or qualification uncertainty. Retention prevents a later qualification from introducing either. Thus this separate endpoint cannot start fixture mutation in the reviewed state.
3. `beginFreshMount` requires phase `succeeded`. The recorded `outcomeUnknown` does not qualify. Cancellation of this terminal record returns its status without clearing resources.
4. The only legacy endpoint that can remove this retained-operation barrier is successful `beginFreshUnmount`: `FreshNTFSExecutor.unmountFresh` must finish and `hasRetainedResources()` must be false.
5. `FreshNTFSMountWorker.normalUnmount` returns uncertainty when the owned mount is absent without the supervisor's own successful normal unmount. Its background refresh cannot release the duplicate descriptor without that successful-unmount flag, a reaped clean child exit, and output EOF. The complete event history shows no earlier helper unmount before the external removal.
6. Even if that worker condition had already settled, the executor must revalidate the original whole-media identity before terminal descriptor-bound eject and clearing `retainedPlan`. The positively unregistered original media cannot satisfy the matching-service identity check. A replacement BSD locator has a different registry identity and is refused.
7. Restart loads `workerMayExist` into the retained set before the listener starts. No destructive operation is replayed.

Another client may prepare a plan, read the catalog, or retry the old unmount. A retry could append sequence 11/12, so equal journal snapshots are not themselves a lock. It cannot start a formatter/mount worker or remove this barrier while the original objects remain retired and the owned mount is absent. Any such journal change invalidates the **fixed migration predicate** below and requires another review.

The reviewed bodies were read before concurrent implementation edits. Their old line ranges were coordinator `323–340`, `384–425`, `428–480`; mount worker `115–145`, `187–214`; executor `174–200`; and native lease `167–231`. These are historical references, not stable line links into newer source. The preserved signed build and original object/debug-line artifacts exist, but no claim of a new bit-for-bit source rebuild or source-content checksum binding is made.

## Bounded supported maintenance procedure

Prepare and validate the complete signed replacement candidate before interrupting the installed service. The ordinary-user diagnostic must be fixed to this helper hash, epoch, operation/request/plan, principal, mount identity, and ten-event status. It must not accept arbitrary operations, devices, executable paths, or a caller assertion of quiescence.

Immediately before public `SMAppService.unregister`, require all of the following:

- Protected installation and executing helper identity still match the exact reviewed build; the same authenticated helper epoch and exact operation status are returned before and after observation.
- The original whole and partition IDs are positively inactive, unregistered and unmatched. Absence alone refuses this pre-unregister path.
- A successful OS mount-table read finds no matching token, historical path, original filesystem ID anywhere, or other TernDrive mount. A read failure is a refusal.
- Complete process observation finds no NTFS worker/launcher/macFUSE mount helper. The independently collected root census has no remaining child/output pipe and no unrelated media handles.
- No alternate erase, writable mount, forced unmount, journal deletion, `SIGSTOP`, or launchctl removal is part of the diagnostic.

Invoke only supported asynchronous ServiceManagement unregistration. Repeated status checks bind the action to the known state; the legacy retention invariant is what keeps write admission closed while the call is pending. If any condition changes, refuse. Unregistration is removal of a dead-resource owner, **not helper-confirmed physical eject**.

After the call succeeds, independently confirm that the exact old process instance exited, the service is absent, no provider worker or matching mount exists, and the retired original objects/handles have been released. Preserve a separate result receipt. Failure or ambiguous completion leaves the journal unchanged and blocks installation/migration until resolved.

## Exact one-time journal settlement after unregistration

The smallest reviewed settlement is a separately executed, root-owned fixed migration, not a general helper bypass endpoint or automatic startup repair. It may use a protected reviewed maintenance implementation or the system SQLite tool with fixed transaction input. It must not execute a user-writable arbitrary privileged script.

Before committing, save the exact old row bytes and metadata, SHA-256, fixed helper hash/epoch, old process identity, successful supported-unregistration result, and post-exit observations in an exclusively created, no-follow, root-owned mode-0600 receipt beneath protected ancestry. Synchronize the receipt before changing the journal. It contains no authorization bearer material. Keep evidence of the old mount in this receipt and the prior operation history.

Inside `BEGIN IMMEDIATE`, reread and require exactly one production operation and exact equality with the frozen original `record` BLOB plus all unchanged columns. In addition verify: the operation/request/principal/commit digest above; original plan/epoch and mount identities; ten monotonically numbered events ending `unmountingOwned`/`outcomeUnknown`; `workerMayExist == true`; and `mutationMayHaveBegun == true`. Compare the original bytes, not a re-encoded JSON report. Any mismatch rolls back.

The only record changes are: append event 11 `externallyRemoved` with the actual settlement time; set current phase to `externallyRemoved`; clear current `mount`; set `workerMayExist` false. Preserve the operation/request IDs, principal, canonical and plan digests, full plan, previous ten events, and `mutationMayHaveBegun: true`. Require exactly one updated row and successful durable commit; retain a receipt of both before/after record hashes. Reopening the journal must confirm that exact result before replacement registration.

This says **externally removed; obsolete resources released by reviewed legacy maintenance**. It does not assert a clean worker exit observed through the new endpoint, independently verified user copies, Windows compatibility, or helper-confirmed safe eject. The old build does not understand the new phase and must not be re-registered. The replacement helper should load this settled history through ordinary recovery without replaying any operation.

## Separate preserved image

The failed build-2 fixture remains separate from the physical operation: `/Library/Application Support/TernDrive/Qualification/94AFE0B7-1C71-4D3E-960E-9E26DD0DBBCA/owned.dmg`. `hdiutil info -plist` binds that exact root-owned 536,870,912-byte read/write image to whole registry ID `4295013458` (`0x10000b452`), `/dev/disk13`, and partition `/dev/disk13s1`. Whole and partition were active and `Open=No`; neither was mounted. The root image inode is `128613731`, regular mode 0600; parent directories are root-owned mode 0700 without a listed ACL.

No detach/delete was performed in this review. Recheck protected ancestry, no-follow file identity, exact image association, current registry/geometry and absence of consumers before its separately scoped normal cleanup. A historical `disk13` string alone is never cleanup authority. Prefer the existing descriptor-bound terminal image-eject pattern when available; do not add a force option or treat image cleanup as a prerequisite for settling the unrelated physical journal row.

## Review/runtime scope

The reviewer `/root/legacy_review` and independent `/root/legacy_review/legacy_admission_proof` performed no media or service mutation. This document is the reviewer's only repository source/document change. The parent owns maintenance implementation and execution.

Runtime `turn_context` metadata was independently read for rollout IDs `01a0dfe7-bd73-7202-855f-62830c6d2689` and `01a0dfe9-540b-7640-a032-dd642bebb6ed`; both report `model: gpt-6-astra`, `effort: ultra`. Source review and OS observation support the bounded design above. They do not constitute a passed installed maintenance or replacement test.
