# Windows-driver NTFS fixture qualification

Status: **SUBSET / OPEN — Windows-created bytes pass on Mac read-only;
512 MiB MacRW → Windows read/write/check → MacRO passes; 256 MiB check failed**,
27 September 2026. This is an isolated owned-image Windows interoperability
experiment. There is no physical-drive test or change to production admission.

## Source and applicable use

The [Microsoft Windows Server 2022 Evaluation download page](https://www.microsoft.com/en-us/evalcenter/download-windows-server-2022)
links the English evaluation ISO through LinkID 2195280. The resolved official
URL is:

`https://software-static.download.prss.microsoft.com/sg/download/888969d5-f34g-4e03-ac9d-1f9786c66749/SERVER_EVAL_x64FRE_en-us.iso`

Downloaded 27 September 2026: **5,044,094,976 bytes**, SHA-256
`3e4fa6d8507b554856fc9ca6079cc402df11a8b79344871669f0251535255325`.
This is the digest observed for the HTTPS-downloaded artifact, subsequently
pinned by the local harness; it is not presented as a separately published
Microsoft checksum. Response headers and exact resolved URL are retained in
`.local/WindowsQualification/server2022-download.json`.

The ISO's `sources/EI.CFG` says evaluation channel. Its WIM XML identifies image
1 as `Windows Server 2022 SERVERSTANDARDCORE`, installation type `Server Core`.
The XML was streamed from the ISO without a host mount or a second multi-gigabyte
WIM extraction and is retained as `install-wim-images.xml`.

This uses a genuine Server Core evaluation installation for filesystem testing.
Microsoft's page states that evaluation versions must activate over the internet
within the first 10 days to avoid automatic shutdown. This offline experiment
runs within that initial period; it does not alter activation or extend it.
There is no production use or redistribution of the Microsoft installation.

A smaller standalone WinPE route was considered and declined after reading the
English license embedded in the official ADK WinPE installer: its specific
Windows PE grant is for installing and recovering Windows operating systems.
The general assessment language was not treated as permission to use PE as a
standalone filesystem test operating system. The 1,951,784-byte official stub,
its extracted license, and provenance are retained locally; no large ADK payload
was downloaded. Windows Setup's PE stage here performs its intended OS install.

## Containment and planned assertions

The [harness](../../LocalSetup/WindowsQualification/README.md) runs as UID 501 on
macOS 27.2 / arm64, with QEMU 11.1.1 x86_64 TCG. The guest has 3 GiB RAM, 4 vCPUs,
no NIC, no host share, and no host block device. Only new private regular files
and the read-only ISO are attached. Unix-domain QMP and a serial output file are
local to the owned harness. Host free space is monitored; an 8 GiB reserve is
required and the guest pauses below 9 GiB rather than continuing to consume it.

The new 1 GiB fixture will have one MBR NTFS partition beginning at 1 MiB, with
512-byte sectors and 4096-byte allocation units. The Windows script binds its
size and virtual-disk serial, refuses the system/boot disk, and formats only a
RAW initial fixture. It records real Windows-created files, native driver
identity, file hashes, a dirty-state query and read-only `chkdsk`, then flushes,
offlines the fixture and shuts down. There are no repair flags.

Only after nonce-bound guest completion and QEMU exit may the fixture be copied
and its exact partition extracted for the NTFS agent. The pristine whole image
and full hashes are retained. Exclusive lease handoff, ordinary-user macFUSE
writes, normal unmount/worker exit, exact-extent merge, Windows hash verification,
Windows additional write and another clean check remain required.

## Observed progress

Two preboot failures were retained: macOS rejected an overlong Unix socket path,
and QEMU 11 required the serial property on the explicit `ide-hd` device rather
than the drive backend. These were corrected before guest execution. They are
not filesystem test outcomes.

A third setup attempt rejected the serializer's prefixed unattended XML. The
answer file was changed to Microsoft's canonical default namespace. That failed
attempt was shut down normally with guest `wpeutil shutdown`. Its owned data
image had no partitions/filesystem, but Windows had written a four-byte MBR disk
signature at bytes 440–443; it was not a zero-write stage. A fresh case was used.

Completed initial case: `8163318f-a0ea-4444-b439-414d0bdc664c`. QMP captured Windows Setup
installing Server Core after the answer-file correction. A recorded replacement
of the small read-only seed CD set explicit UTF-8 serial logging before the
specialize script copy, preserving Unicode file paths in the manifest. The
original and replacement seed hashes remain distinguishable.

The initial Windows phase completed at 04:17:44 UTC. The actual guest reported
Microsoft Windows Server 2022 Standard Evaluation build 20348. Its `ntfs.sys`
was version `10.0.20348.1 (WinBuild.160101.0800)`, with a valid Microsoft Windows
signature and SHA-256
`7239b0de123198736a743d83cdd1a08efb381424ff31bc1747173e9c15b1a56f`.

Passed initial assertions:

- Exactly two virtual disks: a 32 GiB system disk and the owned 1 GiB non-system,
  non-boot RAW fixture, with the expected separate serials.
- Native Windows format produced NTFS 3.1, **LFS 2.0**, 512-byte logical/physical
  sectors, 4096-byte clusters, and 1024-byte MFT records.
- One MBR partition at byte **1,048,576**, length **1,071,644,672**. Windows leaves
  an additional 1 MiB beyond that partition; the harness records the actual
  extent rather than assuming it consumes every remaining byte.
- Windows wrote and hashed **66 files**: an 8 MiB binary payload, 64 small records,
  and `WindowsOrigin/café-日本語.txt`. The Unicode path survived the UTF-8 log.
- `fsutil dirty query T:` explicitly reported `is NOT Dirty`. Read-only `chkdsk`
  exited 0, reported no problems/no further action, and found no bad file records,
  bad sectors, or orphaned files. No repair option was supplied.
- Windows flushed and offlined the data disk, emitted the matching nonce/phase
  completion records, shut down normally, and QEMU exited 0.

Whole-disk SHA-256 after exit:
`3c187129b5fc7f5a0510f6e73c8031f34d47e9dafbfff894f7601dde5b72806a`.
The independent-inode pristine APFS clone matched that full hash. The extracted
partition SHA-256 was
`fe4196fb466cac9f42dce22b017742ba808129e2d716c5cb2c515e3556089706`.
Its lease binds device/inode/size, whole-image identity/hash, and exact extent.

The NTFS agent received the exclusive extracted-partition lease for immutable
admission first. The strict guard subsequently rejected genuine Windows flag
and transaction metadata, as described below; this is not permission to bypass
it. macOS mutation of that default Windows-created fixture and its Windows
recheck remain pending. Complete serial events,
QEMU argv, source/seed identities, case state and lease are retained under
`.local/WindowsQualification/cases/8163318f-a0ea-4444-b439-414d0bdc664c/`.
No host image mount or physical-media operation was performed by this harness.

The first immutable macOS guard invocation returned exit 78 with
`volume-dirty-or-unsupported-flags`, **zero write attempts**, and the identical
before/after partition hash. Its combined token does not itself establish that
the Windows dirty bit is set; the guard initially required every volume flag to
be zero. `macos-inspection.json` records that refusal and the exact candidate
worker/probe hashes. No mount or writable fallback occurred. The NTFS agent is
investigating the specific flag while holding the exclusive lease.

The independent read-only probe subsequently identified the raw flags as
**0x0080 with the dirty bit clear**. The pinned NTFS-3G source does not name this
flag and its existing volume-flag update masks to `0xc03f`, which would discard
it. Therefore the first guard refusal is an actual Windows metadata compatibility
boundary; simply allowing the flag would not establish preservation. Source
review and a preserving implementation, followed by the real round trip, are
still required before treating this Windows-created volume as writable.

## Controlled 8.3-name policy experiment

An independent clone was used to test the NTFS reviewer's 8.3-name-policy
hypothesis. The original leased partition was not changed or mounted. Case
`d915f838-1140-4a3f-9f3a-697bd0301505` cloned both the closed system image and
pristine whole data image to new inodes, preserving their initial bytes.

Windows `fsutil 8dot3name query T:` reported volume state **1 / disabled**, with
registry state **2 / per-volume default**. The documented per-volume command
`fsutil 8dot3name set T: 0` succeeded; the subsequent query reported volume state
**0 / enabled**, while the registry state stayed **2**. No global policy was
changed. All 66 original file hashes still matched, the dirty bit remained clear,
read-only `chkdsk` found no problems, and the clone was offlined before normal
shutdown and QEMU exit 0.

The whole-image SHA-256 after that experiment was
`c4e0f6a61db9293d0e2eb7e0a08f2b2b6ac7e95863bcca441c1d09a9f0a70622`.
The bounded read-only `$Volume` diagnostic found flags **0**, versus **0x0080**
in the original default Windows volume. This establishes an observed transition
under a controlled Windows per-volume policy command; the public libyal document
had labelled that bit unknown. It is not a blanket permission to accept other
unknown bits or discard the flag when writing.

The reverse independent clone, `b21b0a39-03e8-439b-a25a-2513350b082d`, also
**passed**. Per-volume setting **1** changed the reported policy from enabled
to disabled while the registry stayed 2; the raw flags returned **0 → 0x0080**.
Again all 66 file hashes matched, Windows reported a clear dirty bit and clean
read-only `chkdsk`, and the disk was offlined before normal shutdown/exit 0.
The final whole-image hash was
`95ba352f24e7ca83f952450b5a4322680ccb40eb1d0feb193f3ff221cb904067`.
Both directions support the observed meaning of bit 0x0080 on this Windows
build and show that discarding it changes per-volume filename policy.

The NTFS agent separately mounted the **original unchanged** partition read-only
through the candidate macFUSE path, verified all **66 Windows file sizes and
SHA-256 values**, observed `EROFS` for a create attempt, and completed normal
unmount/worker exit 0. The full partition hash remained
`fe4196fb466cac9f42dce22b017742ba808129e2d716c5cb2c515e3556089706`.
`macos-readonly.json` records the exact candidate and mount evidence. This is
**Windows-created NTFS → Mac read-only PASS**, not writable admission.

Writable admission of the default Windows-created image remains pending because
resident transaction metadata also lies outside the current strict guard. A
separate known-admitted Mac-created NTFS fixture was used for Windows
read/write/check evidence below. Its result must not be conflated with admitting the
default Windows-created fixture or with a later writable Mac reattachment after
Windows has added its own metadata.

## Mac-created fixture: bytes pass, Windows check fails

Case `664b027b-e912-4e23-9678-f473a1d943d9` imported the explicit NTFS-agent
lease from `.build/existing-ntfs-fixtures/windows-roundtrip-n6rjwvbg/` into a
separate owned 1 GiB MBR image. The 256 MiB partition was copied byte for byte
at offset 1 MiB; neither its boot-sector fields nor its filesystem were changed
by the importer. Its original SHA-256 remained
`02ce3d3063cb4f226b3480254bc8348856153965e5d67bc895e92c94eb961136`.
The source fixture had previously passed the candidate's Mac write/remount
subset, including native attributes and three normal unmounts/worker exits.

The genuine Windows driver verified the sizes and SHA-256 values of **all five
default-stream files**, including `Unicode café 東京.txt`, the literal user file
`._preserved.bin`, and the Mac-created `renamed.bin`. Windows then wrote
`WindowsRoundTrip.txt` (127 bytes, SHA-256
`14990ac8c71c1a080735b4f64b0c94c44dd572e2bca95a49abb4f51d18cc92ce`).
The Windows dirty query reported **NOT Dirty**. This proves the recorded byte
read/write subset; it does not prove a clean filesystem round trip.

Read-only `chkdsk T:` exited **3** and reported:

> CHKDSK is adjusting the size of the log file.
> Windows has checked the file system and found problems.
> Please run chkdsk /scan to find the problems and queue them for repair.

No `/scan`, repair, force, or automatic retry was performed. The qualification
script stopped without `cleanOffline` or `success`. An explicit ordinary guest
`shutdown.exe /s /t 0` then completed and QEMU exited 0. The harness correctly
retained `uncertain-exit` for qualification rather than equating shutdown with
a clean Windows check. The exact output is in
`mac-origin-verify-events.json` and `mac-origin-verify-serial.jsonl` in that case.
The precheck filesystem report recorded NTFS 3.1, LFS 2.0, 512-byte sectors,
4096-byte clusters and 1024-byte records. A post-check filesystem report was
not captured; the guest was not reopened merely to collect it.

The whole output image SHA-256 is
`9b83f655a8e759e299fd29e6d85cd393bad218f77a484229778a37f5c92cb93e`.
After process exit, the unchanged MBR extent was extracted to a new quarantined
partition, SHA-256
`6fe5b927add61016ac7be23d203b75e457e6d90d0d37616778b2a61e1044b9dc`.
`quarantined-return-lease.json` grants the NTFS agent immutable diagnostics only;
`incoming-lease-release.json` returns its original incoming artifact unchanged.
No writable return mount is qualified by this result. The log-size mismatch is
an open compatibility finding requiring source/metadata investigation, not an
invitation to repair the fixture or relax the admission guard.

The NTFS source reviewer identified a specific unproven explanation: upstream
`mkntfs` chooses a 2 MiB journal through a 200 MiB volume, then switches to
`volume_size / 200`. For this 256 MiB fixture that gives the **1308 KiB** log
reported by Windows, smaller than the preceding threshold's allocation. An
independent larger fixture with a larger default journal is the next comparison.
This source calculation is a hypothesis about the failure, not a clean-check
result or permission to resize the failed image's journal.

## Independent 512 MiB comparison: Windows phase passes

Case `57c2ab33-4ab9-42a0-9783-a128541d5b00` imported the exact 512 MiB
lease from `.build/existing-ntfs-fixtures/windows-block-roundtrip-qr2peqmr/`.
Its source had passed the final candidate's three block-mount phases, normal
unmounts/worker exits and normal GPT image detach. Candidate worker SHA-256:
`83d2f2188a40781465ca4e4a2726b05cc4380423103e303e8099032d7306509b`.
The incoming partition remained unchanged at SHA-256
`879da188fbe77d7a6e9292116fbe3752bfc6ab50259f9ef412c8990a8b6fc377`.

Windows verified all five expected file sizes/hashes, including the Unicode
and literal `._` files. It wrote `WindowsRoundTrip.txt` (127 bytes, SHA-256
`3101bbfc495d590ac87643c082574a0d76b920d7e54ec75f6630d5a538051de0`).
The dirty bit was clear. Read-only `chkdsk T:` exited **0**, reported **no
problems / no further action required**, and reported a **2620 KiB** log file.
The guest flushed and offlined the fixture, emitted nonce-bound completion,
shut down normally, and QEMU exited 0. No repair or formatting occurred in this
verification phase. This comparison supports the journal-size hypothesis but
does not erase the smaller fixture's failed result.

The whole output image SHA-256 is
`c3295a1588bc080a27d445d7922150fb3c090ca0c1c7d17d06d89be1fcbea9eb`.
The independently extracted 512 MiB return partition SHA-256 is
`d7c686935fd88b9a813b6c07dc0591e8caaf76d39f224b2aa1d86c5ed14b6ddb`.
`windows-return-lease.json` binds its six expected files and permitted immutable
admission/read-only verification by the NTFS agent. That final Mac check **passed**:
all six sizes/hashes matched, creation failed with `EROFS`, normal unmount and
worker exit 0 completed, and the full return-partition hash remained unchanged.
The portable proof is
[the exact-engine round-trip record](../../Tests/ProviderQualification/NTFS/existing_windows_roundtrip_2026-09-27.json),
SHA-256 `5af6ca789cd09161e93f5da263f1c75e36b0af95c5aca0cb47c0477c4c3d0836`.
`macos-readonly-release.json` returned the exclusive clean-output lease.

Renewed writable admission still correctly refused `unsupported-attribute-type`
because Windows added resident transaction metadata. There was no writable
fallback. Thus this is **MacRW → Windows read/write/clean check → MacRO**, not
unrestricted MacRW reattachment after Windows. The original incoming lease was returned
unchanged with a separate release receipt. Case source and seed identity were
captured at startup; exact QEMU arguments and Windows events remain retained.

## Separate BitLocker fixture: Windows creation passes

Case `4c46ed15-d519-46bd-9107-78b13c80bf13` uses a new system clone and a
new 1 GiB RAW data image. The genuine Server Core guest initially reported the
built-in BitLocker feature available but not installed. Its feature-only phase
successfully installed BitLocker and Enhanced Storage, reported restart required
(3010), then shut down normally with QEMU exit 0. The complete RAW data image
remained unchanged at SHA-256
`49bc20df15e412a64472421e13fe86ff1c5165e18b2afccf160d4dc19fe68a14`.

The separate encryption phase used a fresh nonce and seed. It created a
256 MiB partition at byte 33,554,432 in the owned GPT image and encrypted it
with native Windows **XTS-AES128** and a generated password protector. Windows
reported **FullyEncrypted, 100%, Protection On**. The 71-byte text file and
1 MiB deterministic binary file matched their expected SHA-256 values; the
dirty bit was clear and both read-only `chkdsk` checks returned 0/no problems.
The data disk was offlined, the guest shut down normally, and QEMU exited 0.

Whole-image SHA-256:
`4c4bd1f123f622b6fc4206d782b11b4f65d3ac203ce7d0790edcf778d4d3caf0`.
The offline exported encrypted partition SHA-256 is
`066464597e98398300bfa7987cd4e9fcf4208c917e2b88ad07c58cee425fb941`;
fixture ID is `51961365-f763-4dd5-9b7d-c7d6df6f4a05`, record SHA-256
`1d3c9ed7525f13a4ea339633800dc0a6188cec97b8c650207dce6fbed0005142`.
The separate Mac read-only decryption test has its exclusive partition lease;
that outcome is not implied by successful Windows encryption.

[Portable Windows evidence](../../LocalSetup/WindowsQualification/Evidence/windows-bitlocker-2026-09-27.json)
retains the exact source/seed identities, safe guest events and export receipt.
The password has no evidence-file or command-line transport: a dedicated
nonlogged serial channel supplies a bounded same-user broker that locks and
wipes its credential page. This does not claim control over every internal
memory copy made by Windows. Source review and the synthetic four-request
private-broker transport test also passed before the actual guest run.

## Public Windows TxF observations

Independent case `9a7a98e5-af88-46c1-ade9-86c38d0cc178` cloned the original
pristine Windows whole image without touching its leased partition. The fixed
read-only module compiled in the genuine guest and verified the public SDK's
176-byte resource-manager and 48-byte metadata layouts. All 66 original file
sizes/hashes matched before querying.

Observed results on that clone:

- Root `FSCTL_TXFS_QUERY_RM_INFORMATION` succeeded: `RmState=2` (active),
  `TransactionCount=0`, `TopsUsed=0`, `TopsSize=1048576`, `TailLsn=1`,
  `CurrentLsn=1024`, `ArchiveTailLsn=0`, and two 2 MiB log containers.
- Root `FSCTL_TXFS_GET_METADATA_INFO` succeeded: both TxF ID halves were 0,
  locking GUID was null, `LastLsn=0`, and `TransactionState=0` (none).
- The volume-handle resource-manager query returned **87**
  (`ERROR_INVALID_PARAMETER`). The ordinary payload metadata query returned
  **6816** (`ERROR_NO_TXF_METADATA`). These are retained query results, not
  successful observations of zero fields. Symbolic names were checked against
  Microsoft's public `winerror.h`; the downloaded header identity is retained.

The dirty query and read-only `chkdsk` passed, followed by normal offline,
shutdown and QEMU exit 0. Whole-image SHA-256 changed from the original
`3c187129b5fc7f5a0510f6e73c8031f34d47e9dafbfff894f7601dde5b72806a`
to `e52f5b6c6604d091461df88f8eb0a4785bf64487e5eaa2140d5c5184d077503a`.
Windows mounting the clone may update metadata; no unchanged-image claim is
made. The independently exported return partition, SHA-256
`699a2f8b92c43a0ce5c6c0dfaa66e5d99d5adc8d7b79003d2db22eb5c9fd9ab8`,
is leased for immutable offline comparison only.

[Raw and parsed guest evidence](../../LocalSetup/WindowsQualification/Evidence/windows-txf-9a7a98e5-af88-46c1-ade9-86c38d0cc178.json)
has SHA-256 `e4905ec102694401acdfe743d3de5b5ee8eb59356d47aa606d13de49bcfc6993`.
[Error-name source identity](../../LocalSetup/WindowsQualification/Evidence/windows-txf-error-names.json)
is separate from the unchanged guest evidence. The active resource manager and
zero transaction count are observations of this mounted clone; they do not
prove an offline admission rule or authorize writing transaction metadata.
The separate [offline CLFS/TxF research](ntfs-clfs-offline-research.md) records
which fields correlate with this observation and why that correlation still
does not prove an inactive offline transaction state.
