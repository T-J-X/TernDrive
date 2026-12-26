# Owned Windows NTFS qualification

This opt-in, ordinary-user harness runs a genuine Windows Server 2022 Evaluation
Core installation in QEMU. It exposes only a newly created 32 GiB sparse system
image, a newly created 1 GiB raw fixture, the official read-only installation ISO,
and a small read-only seed ISO. There is no guest NIC, host disk, host filesystem
share, host mount, forwarded port, privileged helper or activation workaround.

The independent data fixture is an MBR disk with one NTFS partition at 1 MiB,
512-byte logical sectors and 4096-byte allocation units. Guest-side size, serial,
boot/system status and disk-count checks precede the one-use RAW-to-NTFS format.
Windows writes ordinary files and records SHA-256, native `ntfs.sys` identity,
filesystem details, a dirty query and read-only `chkdsk`. It flushes, takes the
data disk offline, and shuts down. A successful QEMU exit alone is insufficient:
the nonce-bound guest success record must also be present.

Do not run this by default. The current run is supervised; the harness is not a
product feature or a general image launcher. It accepts generated case UUIDs,
not caller-chosen device or image paths. It requires an 8 GiB host free-space
reserve, pauses the guest below 9 GiB, and bounds the largest guest output file
to 12 GiB. A paused/failed run remains unqualified and must be investigated;
there is no automatic format retry or forced process termination.

```sh
python3 LocalSetup/WindowsQualification/download.py
python3 LocalSetup/WindowsQualification/owned_windows.py --run-owned-windows-fixture create
python3 LocalSetup/WindowsQualification/owned_windows.py --run-owned-windows-fixture run --case GENERATED-CASE-UUID
python3 LocalSetup/WindowsQualification/owned_windows.py --run-owned-windows-fixture extract --case GENERATED-CASE-UUID
```

The download helper refuses an existing file. The first command is unnecessary
when the recorded ISO already exists. `create` verifies its complete pinned
SHA-256. `extract` is available only after a successful first Windows phase; it
retains a pristine whole-disk copy and binds the extracted partition lease to
its inode, size, hash and exact MBR extent. No other process may open the fixture
while QEMU owns it. The NTFS qualification agent must inspect before writing and
return a normal-unmount/worker-exit receipt and final hash before merging or
restarting Windows. The `prepare-verify` command checks the release receipt and all original
Windows file expectations, merges exactly the leased extent, removes the
installation answer file from the verification seed, and enables a second
`run` phase. That phase verifies bytes, performs a Windows write, and repeats
the clean check. No round-trip pass is claimed until that phase completes.

Artifacts remain private under `.local/WindowsQualification/`. Generated guest
credentials are local test credentials in the private seed, never user account
credentials. Do not publish Microsoft binaries or the generated VM. See
[the evidence](../../docs/evidence/windows-fixture.md) for source, licensing,
exact artifact identity, observed results and remaining scope.

For the supervised Windows volume-flag investigation, `clone-flag --case UUID`
creates separate APFS clones and a fixed per-volume 8.3-policy experiment seed;
`reverse-flag` clones a completed experiment and requests the reverse setting.
Neither command changes the original leased partition. The fixed guest script
queries the per-volume/global states, changes only the named clone's per-volume
state, verifies the original corpus, checks and offlines the volume, and shuts
down. The generated guest-only test credential can be entered through the
bounded `guest_console.py` actions after visually confirming the guest password
prompt. It is never printed or passed in a process argument. The inherited
startup task rejects the new experiment nonce/phase before disk admission;
the experiment is launched explicitly from the owned guest console.

`inspect_flags.py --case UUID` reads only a cleanly completed experiment's owned
whole-image MBR, NTFS boot sector and fixed `$Volume` record, verifies fixups and
bounds, and records the volume flags. This is a diagnostic, not a provider
admission policy or repair tool.

The separate `import_mac_origin.py --run-owned-windows-fixture --system-case UUID --fixture block512`
path accepts only the explicitly pinned five-file Mac qualification leases
(`mac256` and `block512`) in the harness source. It preserves the incoming partition and copies its exact bytes
into a new owned MBR container. `mac_origin_verify.ps1` has no format path:
Windows verifies the expected bytes, writes one return file, runs a read-only
check, offlines the data disk and shuts down. After that successful run,
`export_mac_return.py --run-owned-windows-fixture --case UUID` checks the guest
evidence and extracts a separate return partition for immutable admission and
read-only verification. Windows interoperability for this subset does not
establish writable support for default Windows-created transaction metadata.

The failed 256 MiB run has a distinct one-case `export_failed_check.py` path.
It can export only a quarantined diagnostic artifact; it does not change the
failed case state or issue a clean-return lease. The successful-return exporter
was checked to refuse that case before creating any output.

## Owned BitLocker fixture

The separate opt-in `prepare_bitlocker.py` path creates a new system clone and
new RAW data image. `bitlocker_feature.ps1` enables only the guest's built-in
BitLocker feature and shuts down, allowing a normal next boot. It never formats
the data image. After that clean phase, `stage_bitlocker_encryption.py` stages a
new nonce and the bounded `bitlocker_initialize.ps1` script. That script creates
one 256 MiB NTFS data partition at 32 MiB in its owned GPT image, writes two
deterministic files, and enables XTS-AES128 with a generated password protector.
It verifies encryption status, bytes, dirty state and read-only `chkdsk`, then
offlines the disk and shuts down normally. No forced dismount or repair exists.

The generated password uses a dedicated **nonlogged COM2** socket and the
`secret_broker.py` process. The broker stores its bounded frame in a locked
memory page, disables core dumps, verifies same-UID peers, and permits at most
four private requests over a mode-0600 socket in a new mode-0700 directory. It
wipes that page on normal completion or graceful termination. No secret is
accepted in argv/environment or written to evidence, a journal, or a credential
file. This describes the harness transport; it is not a claim about every
internal memory copy made by Windows or its cryptography APIs.

`test_secret_broker.py --run-synthetic-broker-check` exercises the handshake,
frame/EOF equality, four-request limit and socket cleanup without a Windows
guest or disk image. It is a transport test, not encryption qualification.
After genuine guest success and process exit, `export_bitlocker.py` validates
the GPT bounds/checksums and encrypted partition signature, then creates the
agreed `.local/BitLocker/encrypted-fixture-UUID/fixture.json` plus partition image
for the separate read-only provider test. Its record contains no credential or
credential hash. Actual run results must be recorded separately from this
source-level procedure.

## Public Windows transaction-state observations

`prepare_txf_observation.py --prepare-owned-txf-observation` creates independent
clones of the pinned pristine Windows data image and a closed system image. It
does not reopen the original leased partition. The fixed `txf_observe.ps1`
wrapper verifies all 66 original files before invoking `txf_queries.ps1`.
That module uses only public `FSCTL_TXFS_QUERY_RM_INFORMATION` and
`FSCTL_TXFS_GET_METADATA_INFO` calls through read-only handles. It records SDK
structure sizes, raw returned bytes, all defined fields and native errors.
Resource-manager-not-active and unsupported-query results remain evidence;
the harness never starts, resets or repairs a resource manager to change them.

The query script then checks the dirty bit and filesystem, offlines the clone
and shuts down. Windows mounting the clone can itself update metadata, so the
before/after whole-image hashes must be retained rather than claiming an
unchanged image. These observations do not establish writable admission. The
recorded 27 September run compiled the module and captured both successful
queries and native error results. `export_txf_observation.py` requires its
nonce-bound clean completion, original corpus verification and clean checks
before extracting the exact return extent for an immutable comparison lease.
See the linked Windows evidence for the actual state and retained raw bytes.
