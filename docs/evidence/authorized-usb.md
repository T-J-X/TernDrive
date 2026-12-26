# Authorized physical USB scope

The user identified the connected USB as available after copying all required files, then explicitly authorized deleting **all partitions** and formatting it as NTFS or the other supported filesystems. After the observed hardware and both partitions were stated in chat, the user confirmed this whole-drive scope. The current priority is **NTFS before copying media**.

## Original read-only observation

Observed 26 September 2026, 20:28 UTC; full local facts are in ignored `.local/authorized-lexar-observation.json`.

- Hardware: **Lexar USB Flash Drive**, USB transport, external physical storage.
- Capacity: **124,623,257,600 bytes**; 512-byte logical sectors.
- Observed whole-media IOMedia registry ID: **4294971072**; the BSD locator was `disk6` at observation time.
- First partition: **Ventoy**, actual **exFAT**, mounted at `/Volumes/Ventoy`; volume UUID `4EE99282-3BA2-327C-9E95-720FC25D9E6C`. The partition-table content identifier `Windows_NTFS` does not identify its actual filesystem.
- Second partition: **33,554,432 bytes**, type `0xEF`; its filesystem and label were not positively identified by the OS metadata.

The authorized scope includes removing both partitions and their current contents. No other physical disk is authorized. The requested first resulting filesystem is NTFS; the proposed new volume label is `LEXAR MEDIA`.

This record is user authorization, not an executable capability. Before a destructive call, the helper must independently bind the same current attachment, geometry, topology, protection state, and operation scope, then use the qualified identity-preserving execution boundary. A historical BSD name, registry ID, or this file alone cannot authorize a later replacement attachment.

At 20:35 UTC the USB had not been erased. Formatter and NTFS mount qualification were still proceeding on disposable fixtures.

## Authorized operation result — 26 September 2026

Following the installed build-3 root-owned-image qualification pass, the helper admitted one whole-device GPT/NTFS operation, **`B401AB1A-2FC7-4C2E-8BD2-A2E58934F1A8`**, against the independently observed Lexar whole-media registry identity **4294971072**, 124,623,257,600 bytes, with 512-byte logical and physical sectors. The prepared plan's digest was `d335db234d8d5bf28ac42365e89f9065b6f3968b994cd57e2dca63563ae75947`. The original whole disk and both original partition identities were included in its affected scope.

At **22:07:23 UTC**, durable sequence **8** reported **`mountedWritable`** after formatting and verification. The physical layout is now GPT with **one Microsoft Basic Data partition**, starting at **1,048,576 bytes**, length **124,621,160,448 bytes**, type GUID `EBD0A0A2-B9E5-4433-87C0-68B6B72699C7`. The previous Ventoy and `0xEF` partitions are gone. The resulting filesystem is fresh **NTFS**, labeled **`LEXAR MEDIA`**.

The observed mounted partition had registry ID **4295016444**, locator `disk6s1`, helper epoch `8E008ACE-2815-44CA-9EBC-5AB645BD8C2B`, attachment generation **42**, filesystem ID **`905969687:30`**, and owner **UID 501** at `/Volumes/TernDrive/355ea36e0c944bffade8665113f671f5`. These are recorded observations for this operation, not authority to act on a future pathname or replacement attachment.

The ordinary-user check recorded at **22:09:06 UTC** passed exclusive file creation, writing, `fsync`, read-back byte comparison and deletion on that exact mount. Foundation reported `LEXAR MEDIA`, read-only **false**, and filesystem capacity **124,621,156,352 bytes**. The parent ran `.local/installation/verify-lexar-user-write.swift`; results are archived in `.local/installation/build3-lexar-user-write.json`. The prepared plan and mounted operation are archived in `.local/installation/build3-lexar-formatted-mounted.json`; the live operation report is the fixed user temporary `TernDrive-lexar-operation.json`.

Finder was opened for the user's media copy. Its first attempt returned **error -50**. The Finder log at 23:08:49 Europe/London identified `ChildCreateLock` / `paramErr` for the source folder `Silo S03 `, whose name ended in one ASCII space. The fixed `windows_names` mount option intentionally rejects that Windows-incompatible destination name. After the user confirmed the source, the parent removed only that trailing character using `renamex_np` with `RENAME_EXCL`, checked 11 descendant names without finding another invalid candidate, and asked the user to retry. No driver option, mount or filesystem was changed for this correction.

**The manual media copy is not yet verified complete, and the physical drive has not been ejected.** The ordinary-user create/write/read-back/delete pass remains a separate, valid result. Offline physical read-back and Windows read/write/check have not been recorded. The helper and mount worker retain this operation's media lifetime until the user finishes copying and normal eject completes. The [execution record](../execution-tracker.md) and [helper evidence](helper.md) distinguish the passed owned-image eject from this still-mounted physical operation.

## Copy completed and device removed — final authorization state

The user confirmed completing the media copy and **ejecting and unplugging** the Lexar before reporting completion. OS logs show normal unmount at 22:26:57 UTC and removal at 22:27:00 UTC. The later helper eject request at 22:32:11 UTC returned `outcomeUnknown` (sequence 10), because the supervisor had not itself confirmed that earlier unmount. No NTFS worker or mount remained; the original media objects were inactive with retained handles. This reveals a helper reconciliation defect, not permission to retry against another attachment.

**The one-time whole-device erase authorization has been exercised. The Lexar now contains wanted media and must not be reused for destructive tests without new explicit authorization for a concretely identified target and scope.** No new physical test target is authorized. User-reported copy/eject does not establish full media checksum verification or Windows compatibility. See [the current handover](../../handover.md) for the retained-resource recovery task.
