# BitLocker read-only implementation evidence

Recorded 2026-09-27 on macOS 27.2 (`26B5091g`), arm64, Xcode 27 / Swift 6.4. **The ad-hoc provider passed an actual read-only mount of a Windows-created encrypted partition through an inherited block descriptor.** Exact personally signed payload qualification and installed helper operation remain separate gates. No physical disk was touched. The disposable Windows fixture has a password protector whose credential is retained only by the bounded private broker.

## Implemented and compiled

[The provider](../../LocalSetup/BitLocker/README.md) composes pinned libbde decrypted reads with the existing NTFS-3G/macFUSE frontend. The encrypted source is inherited read-only; the password/recovery password arrives on a separate transient pipe. The launcher drops privilege before any encrypted metadata is parsed. No plaintext backing image, repair, forced unmount or writable BitLocker operation exists.

The native API, helper coordinator, root-protected nonsecret journal, identity-bound executor and boot recognizer are implemented. The separate XPC credential transport and native UI are integrated by the owning root/UI workstreams; their application-level validation is separate from this record. The positive provider subset below is separate from protected signed installation and authenticated helper operation.

Current private candidate: `.local/BitLocker/worker-o53izm9o`. Its immutable build record describes the pre-qualification state; the exact bytes are bound to the subsequent positive report below.

| Artifact | SHA-256 |
| --- | --- |
| `bin/terndrive-bitlocker-ro` | `8e93477d8f64259d93b644534fafb4096b636a9aaa8191ae17df46358abd932c` |
| `libexec/bitlocker-worker-launcher` | `0f36db48d0572dd68fee342ca8537235a0ee0e5e8417191ca2b7953123aaa629` |
| `lib/libfuse.2.dylib` | `e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655` |
| `resources/NTFS.icns` | `104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd` |
| `build-record.json` | `a86279f5a5a464fde8c37a6b9c5e38a8c7aac7182a74908611944c819dae192a` |
| Static merged `libbde.a` | `d1e8a0fec3def15edbd91e7d160c42f5cdcd4c38304e1a1d0bf9697a376458d9` |
| Library build record | `2818ac615563d0c5b76398b6b312dab27b4a40c4613c59b5ba9a0940dfdcba03` |

The library record is `.local/BitLocker/library-tznligku/build-record.json`. Build inputs are retained and hashed; the worker links the copied sibling FUSE library through `@executable_path/../lib`. The current code signature is ad hoc only. These user-writable candidates are not privileged trust anchors.

## Passed fixture checks

The earlier `worker-2ye1cmro` no-mount adapter refusal harness passed **18 cases** against its compiled `source-probe`: non-BDE data, writable source, short source, missing/non-pipe secret, empty/short/bad-magic frame, unknown type, nonzero reserved field, empty/oversized/NUL password, truncated payload, trailing byte, malformed recovery length/value and invalid UTF-8. All returned the bounded refusal exit code with no diagnostic output. The newly owned 16 MiB source's full SHA-256 was unchanged.

Report: `.local/BitLocker/source-negative-z44dm2f8/report.json`, SHA-256 `6255030bc3879dcfceea11774ff73a2285401a6932134601c43691d0f7bf14b4`. No image was attached or mounted.

Targeted Swift tests passed:

- Credential frame bounds, exact decoding, redacted descriptions and recovery-group checks.
- Durable pre-start acceptance with no secret in journal; duplicate request lookup without replay; principal isolation; normal unmount followed by full eject.
- Accepted startup failure versus retained uncertainty; different-boot independent recovery proof with no unlock replay; private journal round trip.
- Admission reserved before the first suspension, rejecting a concurrent unlock.
- Stale unmounted receipt eject refused before journal transition; current receipt remains usable.
- External normal unmount and positive media-termination settlement do not claim helper eject.
- A replacement attachment reusing the released source's BSD name does not revive its resources; an unavailable refresh withdraws old eject authority without blocking new work.
- Synthetic bounded FVE recognition and negative header mutations.
- Read-only encrypted partition admission; changed, protected, internal, mounted, stale, incomplete or malformed geometry rejected before OS access.

Commands used the isolated `.build/bitlocker-swift-check` scratch directory and the `BitLocker` / `BitLockerMountTargetTests` filters. Eighteen tests across four suites have passed; parameterized tests contain additional cases. The latest targeted lifecycle/admission run passed 11 tests in two suites in `.build/bitlocker-released-context-tests.log`. The authentic 512-byte Windows FVE header was then extracted read-only from the owned encrypted image, with SHA-256 `49576bb531795abddc9eb2b258c15cfbc231e16a28983c27a6096c473cb2ba10`. Its recognition and mutated-field refusals passed alongside the synthetic cases: three tests in `.build/bitlocker-authentic-header-tests.log`. The fixture and provenance are retained under `Packages/MacNTFSCore/Tests/DiskDiscoveryTests/Fixtures/BitLocker` and contain no credential.

The earlier `worker-2ye1cmro` actual worker also passed the no-argument refusal after dynamic dependency loading, and refused missing/malformed/symlinked mandatory icon resources before receiving any source descriptor: `.local/BitLocker/icon-negative-41k2t8ue/report.json`, SHA-256 `1c4dfdd026396bcacd8df7759359e6e3a49047451d5b1876a23d20a1dbadf3fd`. The final mounted icon passed the actual encrypted-volume check below.

## Review corrections

A no-media worker launch exposed an incorrect initial relocation assumption: the frozen macFUSE library uses `@rpath/libfuse.2.dylib`, not an absolute `/usr/local/lib` install name. The first icon-refusal attempt ended in dyld before application entry. The corrected builder rewrites the observed install name to the fixed sibling library, asserts all dependencies and actually runs the worker through its closed-argument refusal. Earlier static adapter successes did not exercise the dynamic filesystem worker. No mount was attempted in the failed check.

Independent source review identified and prompted fixes for stale eject receipts, same-boot external-unmount reconciliation, and wrong-password classification. Eject authority now depends on the current in-memory helper context, never a historical phase. Live status uses the existing worker identity/clean-exit proof; external removal additionally requires exact original IOKit termination events and repeated catalog absence. Wrong credentials have a fixed secret-free exit code only when libbde parsed a matching supported protector but the volume remained locked; parser/layout failures remain distinct. The final actual encrypted fixture proved the fixed wrong-password exit code and correct-key decryption.

A follow-on review found that BSD-name reuse after a clean unmount could falsely recreate retained-resource uncertainty. The released-context branch now excludes original attachment/registry identities while allowing a replacement BSD locator. If a read-only refresh cannot confirm a released context, it withdraws transient eject authority and preserves the known unmounted/no-resource state. The stricter repeated absence proof remains unchanged while actual capabilities or a worker are retained.

The prior compiled adapter also passed pure C callback overflow/short-read/write-refusal and launcher grammar tests; report `.local/BitLocker/bounds-mdpoulyb/report.json`, SHA-256 `18d9e48ca051b6d0cbe1dca77af5c5d84b4a88e8e93951be65b120588ff623cb`. That report binds the prior candidate explicitly. The synthetic private-socket-to-anonymous-pipe transport and temporary-buffer wipe passed against the earlier qbj80knf source probe without mounting: `.local/BitLocker/transport-q5xx4e1b/report.json`, SHA-256 `c92075c048e5c1a21c4941ee63e1bb1e52d4df056412b4d7c686353835e4a6f7`; subsequent harness edits only strengthen failed-cleanup reporting and have been syntax checked.

## Passed actual encrypted block mount

Portable frozen evidence: [bitlocker-readonly.json](bitlocker-readonly.json), SHA-256 `0a70162871a04008e5a6b548afe90a9324c584995074bb38a583292c13273143`. It includes the exact build, Windows provenance, mount report, cleanup report and preserved unsuccessful parser attempts.

The independently owned Windows Server Core fixture is a 256 MiB NTFS partition encrypted with a password protector and used-space-only XTS-AES128. Windows reported `FullyEncrypted`, 100%, protection `On`; both deterministic file hashes matched, dirty state was clear, and both read-only `chkdsk` checks returned zero with no problems. The guest took the data disk offline and shut down normally before export. The password passed over nonlogged COM2 into the private memory-only broker and then through an anonymous pipe; it is absent from commands, logs, journals and fixture records.

The final `worker-o53izm9o` passed twelve grouped checks through an actual inherited `O_RDONLY` BLOCK descriptor:

- Wrong password returned fixed exit 81; the correct password decrypted an NTFS boot sector.
- Kernel mount identity matched macFUSE, the requesting user, `/dev/fd/3`, read-only, `nosuid`, `nodev` and `noexec`.
- Both Windows file SHA-256 hashes matched, including the 1 MiB binary pattern.
- The virtual NTFS icon matched the pinned icon hash and root FinderInfo contained the custom-icon bit.
- Create, truncate, unlink, rename, mkdir and chmod each returned `EROFS`.
- Normal unmount completed, the worker exited zero, and the owned GPT image detached normally.

Report: `.local/BitLocker/owned-block-35d06165-81d8-4691-91aa-98b2a8fa24bb/report.json`, SHA-256 `e6051a6aa2701c2ef437f0d1fd63853a024a0254a68a2c3180d1c22efe13ae97`. Cleanup report SHA-256 is `624dfde7ed987839db13f70ff0c9df796a326202a70caccd0a5e905e6b2926bd`. The encrypted source SHA-256 remained `066464597e98398300bfa7987cd4e9fcf4208c917e2b88ad07c58cee425fb941`; the complete GPT backing file remained `d64749d765d8dd8d23a60346f11d6b0e7209c4fef5c99e8848905e837fa1286a`. No worker, mount or attachment remained after the run. This normal harness image cleanup is not production terminal-descriptor eject qualification.

Two earlier regular-image attempts unlocked the source in the library probe but the filesystem frontend refused its fixed arguments before mounting: generic `-f` and explicit `fsname` are unsupported by NTFS-3G. The final frontend uses recognized `no_detach` and lets NTFS-3G derive `fsname` from the fixed descriptor operand. The full worker then passed a no-mount non-BDE preflight through the actual parser and source adapter before consuming another real credential. Both unsuccessful attempts retained unchanged source hashes and exited normally; their reports remain in the portable evidence. They are not regular-image mount successes.

## Remaining qualification

The exact personally signed staged worker will repeat the owned block proof. Protected installed helper operation, physical-device qualification, recovery-password unlock and other BitLocker variants remain unqualified. Production target admission continues to reject virtual images; no installed-helper positive is inferred from this standalone owned-image test. No writable unlock, in-place decrypt, repair or forced unmount is implemented.
