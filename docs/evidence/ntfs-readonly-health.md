# Existing NTFS read-only health research — 27 September 2026

**SUBSET:** the schema-2 qualification-only NTFS metadata inspector passed 21 owned-file cases on macOS 27.2, build `26B5091g`, arm64, as UID 501. All 19 cases with image files retained identical complete before/after SHA-256 hashes. Every report recorded zero attempted writes. No filesystem was mounted; no physical device, root process, installed artifact or protected provider was changed. The earlier 18-case schema-1 result is preserved below as historical evidence.

**Existing-volume writable NTFS remains unavailable.** These synthetic results do not qualify real Windows dirty logs, Fast Startup, hibernation, encryption, filesystem features, device ownership or Windows round trips. The inspector is deliberately limited to ordinary-user-owned regular files and always reports `productionWriteEligible: false`.

## Source findings and inspected boundary

The inspected source is the existing pinned NTFS-3G 2026.9.18 tree, recorded tag commit `a784bbad0f3af595146427f27ed85ce0ea7e4257`.

- `libntfs-3g/volume.c:1286`: read-only/forensic opening bypasses built-in hibernation and logfile checks. Opening successfully does not establish clean health.
- `libntfs-3g/volume.c:796`: the upstream hibernation checker rejects short files and `hibr`/`HIBR` signatures, but accepts an unfamiliar nonzero 4096-byte header. The owned-file matrix reproduced this (`upstreamHibernationResult: 0`). The new inspector returns `unknown` for that header.
- `libntfs-3g/volume.c:678` and `libntfs-3g/logfile.c:486`: the exported logfile checks inspect restart pages rather than every log record. The inspector calls the checks explicitly and refuses an invalid/unclean result and restart version 2.0, which upstream associates with cached Windows metadata.
- `libntfs-3g/volume.c:1308`: intended writable opening calls `fix_txf_data()` independently of `NTFS_MNT_RECOVER`. At lines 866–914, a nonresident root `AT_LOGGED_UTILITY_STREAM:$TXF_DATA` is read, truncated and rewritten to make it resident. Consequently `norecover` does not prohibit all mount-time metadata repair. This is a source finding; the new inspection must refuse the condition without exercising that repair.
- `src/ntfs-3g.probe.c:70`: the stock `--readwrite` probe calls `ntfs_mount` with flags zero and can enter the same repair path. Its name does not make it a read-only inspector. The stock read-only mode skips the hibernation/logfile checks.
- `ntfsprogs/ntfsck.c:662, 766`: `replay_log` and `check_volume` explicitly report unsupported functionality; allocation accounting remains a TODO. This unfinished tool is not an independent consistency certification shortcut.

[The C inspector](../../Tests/ProviderQualification/NTFS/readonly_health_probe.c) accepts no path or option arguments. It validates inherited fd 3 as an ordinary-user-owned, single-link regular file opened `O_RDONLY`, duplicates that descriptor, and provides bounded custom `ntfs_device_operations`. Writes return `EROFS` and increment a counter; ioctls are refused. The library opens with `NTFS_MNT_RDONLY | NTFS_MNT_FORENSIC`. The inspector separately examines NTFS version/volume flags, case-insensitive `hiberfil.sys`, logfile metadata and the BitLocker boot signature. Absence of the BitLocker signature does not prove absence of encryption or EFS.

## Earlier schema-1 owned-file matrix

The 18 cases cover clean metadata; dirty flag; lowercase/uppercase hibernation signatures; uppercase `HIBERFIL.SYS`; short, unfamiliar and all-zero hibernation headers; unsupported NTFS version/flags; synthetic BitLocker boot signature; corrupt boot/MFT/logfile; and read-write descriptor, extra-argument, directory-descriptor and missing-descriptor refusal.

The [harness](../../Tests/ProviderQualification/NTFS/qualify_readonly_health.py) creates its own private regular files and accepts no target parameter. It compiled the inspector with `-Wall -Wextra -Werror` against the existing identified static archive. It did not rebuild or qualify the macFUSE worker.

```sh
python3 Tests/ProviderQualification/NTFS/qualify_readonly_health.py --run-owned-readonly-health
```

The final raw result is `LocalSetup/NTFS/.work/readonly-health-zi8p2948/result.json`, SHA-256 `8e0c023ca06bb166f8f8e9dbc0c5cdd0d7ad94fba557ba7ff7f22bfe8ea5c329`. The [portable evidence](../../Tests/ProviderQualification/NTFS/Evidence/2026-09-27-readonly-health.json) retains the cases, artifact identities, source observations, independent review and an earlier failed harness transport attempt. Its SHA-256 is `9f823cf414777e9305db3550e12bcd00fad26115187697331f93ce0c558fde8d`.

| Artifact | SHA-256 |
| --- | --- |
| Inspector source | `73a7d633f0f82f019de7a7891a8f6377fe4dd2b04dcf23b1df10899c0c583c5b` |
| Inspector binary | `94b9c125c027bc5be96aa3c4abed5292fe997bffdd0588088052001abf86ed45` |
| Static NTFS library | `f22751a3cd87f0f911512e6b7397fb42697147a4c706d49bf850684404901749` |
| Final harness source | `02a192e60c4b50a02cf00f9222c2f070c6e6c6dfe17b94157567dee016454922` |

## Schema-2 transaction-metadata extension

The 21-case run adds resident, nonresident and malformed root `$TXF_DATA` to the earlier matrix; the clean fixture already proves the absent case. `txfData` is a required closed result field (`not-checked`, `absent`, `resident`, `nonresident`, `unknown`). Nonresident metadata returns `refused-unsupported` with `root-txf-data-nonresident`; any open/lookup/close error other than an absent attribute returns unknown. Only absent/resident can continue to the existing hibernation and logfile checks. Residency alone does not validate TxF contents or transactional consistency.

The fixture constructor uses `ntfscp` to create a root logged-utility stream named `$TXF_DATX`. An independent, deliberately narrow fixture decoder verifies the record identity, update-sequence fixups, attribute bounds, residency, simple runlist and complete payload. It then changes exactly one UTF-16 name character to `$TXF_DATA`. The malformed fixture additionally sets a compression flag without its required compression unit; upstream attribute opening returns `EIO`. No writable NTFS tool opens the image after the rename. This avoids the engine normalizing the very condition being tested. These are synthetic storage-layout fixtures, not valid Windows transaction histories.

The inspector remains `O_RDONLY`, refuses write callbacks, and now has a ten-second qualification-harness deadline. The successful raw result is `LocalSetup/NTFS/.work/readonly-health-zugp0er_/result.json`, SHA-256 `4540cd8713db6f5cf6c41ee1774e9692944312ea5f6269fa221a27079f416549`. The [schema-2 portable evidence](../../Tests/ProviderQualification/NTFS/Evidence/2026-09-27-readonly-health-txf.json) has SHA-256 `872658b39a62a065cb1380f6579a5bce0da0c662e2165efdb20095f90547e0e0`. Independent review of the C inspector, fixture construction and recorded result found no substantive issue; it also verified the current source hashes against the completed run. Implementation and review runtime metadata were verified as `gpt-6-astra`, `ultra`.

| Schema-2 artifact | SHA-256 |
| --- | --- |
| Inspector source | `43b15fe7660bd7a06462895d516eb62adbac9da0e3df6424a0cc4535ac85760b` |
| Inspector binary | `5e8bc596ac7a85a7d13c68651e1bfa83864ad1e46b3aa5c35d5ae0701ba4f47c` |
| Harness source | `c90dba7ccc3cd06d7e39611cdcede75e170b2d306ff096c3a1a4bff8d54af154` |
| Existing static NTFS library | `f22751a3cd87f0f911512e6b7397fb42697147a4c706d49bf850684404901749` |

The strict Swift decoder now requires schema 2 and `readonly-owned-file-v2`; it deliberately rejects schema-1 reports rather than supplying an invented transaction-metadata result. Missing/null/unknown values and false clean claims fail closed. A passing subset still maps to unknown writable health. Five focused inspection/scope tests passed in `.build/readonly-health-txf-tests.log`; independent review of the decoder found no substantive issue.

## Swift source and automatic mounting

[ExistingNTFSInspection.swift](../../Packages/MacNTFSCore/Sources/HelperRuntime/ExistingNTFSInspection.swift) adds an inert read-only inspection scope for a current, simple, external NTFS partition and a bounded strict report decoder. It rejects stale/protected/replaced topology and an existing writable mount. The decoder rejects duplicate/unknown fields, write attempts, changed schemas and inconsistent clean claims. A clean synthetic subset always maps to **unknown** for writable admission. There is no new XPC endpoint, privileged execution or production device inspector.

[FreshFormatAutomountIntent](../../Packages/MacNTFSCore/Sources/OperationContracts/FreshFormatAutomountIntent.swift) is a nonpersistent, one-use policy integrated into the live GUI format continuation. The review's explicit **Mount after formatting** choice may trigger the existing separately authorized mount only after the same operation reports verified format success with the same plan digest, helper epoch and client session. It is consumed before dispatch; uncertainty, failure, disconnection, status recovery and application restart cannot replay it. This is automatic mounting of a freshly formatted retained operation, not automatic writable mounting of arbitrary existing NTFS drives.

[AutomaticMountPolicy.swift](../../Packages/MacNTFSCore/Sources/DiskDomain/AutomaticMountPolicy.swift) contains future native-arrival admission/deduplication rules, with startup baselining and manual-unmount suppression. It is currently not connected to native disk dispatch. Native OS-managed mounts remain observed by the app; the unqualified native DA identity boundary was not enabled by this work.

Focused checks passed in `.build/automount-health-tests.log` (5 arrival-policy tests and 3 fresh-format tests, including 7 unsafe-phase arguments) and `.build/automount-health-inspection-tests.log` (4 inspection/schema/scope tests). Independent C/harness and Swift decoder reviews reported no substantive findings. Implementation and delegated review runtime metadata were verified as `gpt-6-astra`, `ultra`.

These results establish source and owned-file/pure-test subsets. They do not establish installed automatic-mount behavior, new physical-device qualification or complete NTFS health admission. Keep the earlier [NTFS feasibility evidence](ntfs-feasibility.md) and [current handover](../../handover.md) distinct from this run.

## Remaining checks grounded in the pinned source

The current probe does **not** enumerate every file or stream. `encryption: not-detected` describes only its boot-signature check. It does not prove absence of EFS, BitLocker conversion states or unsupported file features.

| Feature | Engine behavior | Consequence for future admission |
| --- | --- | --- |
| EFS | `libntfs-3g/attrib.c:1011, 1874` refuses ordinary encrypted reads/writes unless the special raw backup mode applies. The inspected creation path does not establish Windows EFS directory inheritance. | Inventory encrypted attributes/directories. Do not infer that one file's `EACCES` protects encryption expectations for newly created files. |
| Standard compression and sparse streams | `attrib.c:536, 1000` validates supported compression modes/units; `attrib.c:1148` supplies zeros for sparse holes. Sparse status can differ between named and unnamed streams. | These are per-stream capabilities, not intrinsic whole-volume corruption. Inspect all streams and qualify actual byte behavior before accepting the feature combination. |
| WOF, deduplication and other reparse points | The exact worker was built with plugins disabled. `src/ntfs-3g.c:1513, 1578, 1666` rejects affected plugin-dependent file operations with `EOPNOTSUPP`. | A successfully mounted volume can contain inaccessible files. Detect tags and distinguish feature support from mount health. |
| Unknown attributes | Loading `$AttrDef` at `volume.c:1238` does not inspect every attribute or prove it is understood. | Incomplete or unknown feature coverage must remain unknown. |

The next useful owned-file experiments are nonempty restart pages (clean/dirty 1.1 and cached-metadata 2.0), then a bounded allocation/feature inventory. Use the existing MFT bitmap, `ntfs_file_record_read`, `ntfs_inode_open` and `ntfs_attrs_walk`, with explicit record/read/time limits and error propagation. Do not copy the utility iterator's skip-on-inode-error behavior into a completeness claim. Cross-linked/out-of-range runs, bitmap disagreements and malformed allocated records can be constructed in owned images without touching physical media. An inventory is still not a complete filesystem checker.

Real Windows-generated hibernation/Fast Startup logs, EFS inheritance, BitLocker conversion, compressed/sparse content and Windows read/write/check round trips remain separate evidence. They can use disposable Windows VM disks; they do not inherently require a sacrificial physical drive. Synthetic markers establish classification, not those Windows semantics.

Live inspection also needs a separately qualified descriptor boundary. `NativeDeviceLease` currently offers an `O_RDONLY` identity pin or an `O_RDWR | O_EXLOCK` mutation lease. Duplicating the latter does not make it read-only. Reusing the fresh executor's descriptor without addressing this would weaken the new probe's kernel-enforced read-only contract. No live device integration is introduced here.

## macFUSE source scope

The official `macfuse-5.4.0` tag points its open source `Library-2` submodule to [fe59bf43](https://github.com/macfuse/library/tree/fe59bf43f1a2f249ed8d82c7d28739121ee703a2) and `Mount` submodule to [68f082dc](https://github.com/macfuse/mount/tree/68f082dc7b6b51aefdf99fafdb8ed1c74928b79a). These references were read from the official repository on 27 September 2026; no installed bridge was rebuilt or changed.

At that library revision, `lib/mount_darwin.c:662` selects the FSKit branch only for `backend=fskit`; the other branch uses the kernel mount path. `Mount/Mounter.swift:277` handles backend/service communication. These bridge paths do not supply NTFS health validation. Source availability for these components does not establish that the entire macFUSE stack has the same license, nor prove that rebuilding them reproduces the installed signed bytes. The existing exact binary/backend evidence remains authoritative for local operation.
