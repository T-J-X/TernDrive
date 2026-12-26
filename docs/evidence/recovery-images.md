# Read-only image recovery — 2026-09-27

Status: **source compiled; ordinary-user owned-image subset passed; protected installation pending**. This is file-signature carving of a regular flat disk-image file. It is not physical-drive recovery, filesystem repair, restoration of original names/folders, or a promise that every recovered candidate is intact. The production provider pin remains unset until the complete installer contains the final personally signed bytes.

The observed host is macOS 27.2 (`26B5091g`), arm64, with Xcode 27 and Swift 6.4. All media used here were newly created disposable fixtures. No helper registration, privileged installation, physical device, Lexar content, signing/keychain, or GUI automation was used.

## Exact inputs

PhotoRec/TestDisk 7.2 source was downloaded from `https://www.cgsecurity.org/testdisk-7.2.tar.bz2`. Its SHA-256 is `f8343be20cb4001c5d91a2e3bcd918398f00ae6d8310894a5a9f2feb813c283f`, independently compared with the Homebrew source formula. The retained source archive and patched build are under `.local/RecoveryProviders/`; PhotoRec is GPL-2.0-or-later.

The unsigned tested executable is `.local/RecoveryProviders/photorec-build-97e8257f-1d56-4502-af1a-7d861930cef1/bin/terndrive-photorec`, SHA-256 `0e2d78466ca3c9110016acd6ed682d415415bb5823c4c52a0b893f6de0fec202`. Its only dynamic dependencies are the system `/usr/lib/libz.1.dylib` and `/usr/lib/libSystem.B.dylib`. [The concrete staging inventory](../../LocalSetup/Recovery/provider-inputs.json) records its fixed destination, source identity and adapter hashes. Signing changes the executable hash; this unsigned hash must not be substituted for the final protected-provider pin.

## Implemented boundary

`RecoveryCoordinator` owns one worker, its cancellation state and retained descriptors until the child has exited and been reaped. Blocking file/process work runs on a dedicated queue. The source is a regular flat image opened read-only with no-follow traversal, bounded to 512 bytes–1 TiB; known compressed/container headers are refused. No device node or arbitrary worker arguments are accepted. The adapter duplicates inherited fd3, uses bounded `pread`, and rejects/counts every upstream source-write callback. Source inode, length and change timestamps are observed throughout. The fixture additionally compares the entire source SHA-256 before and after.

The user explicitly chooses an APFS/HFS+ output folder on a different filesystem from the source image. The folder can be on the Mac's internal volume: this grants ordinary file-output authority only, never helper disk-operation authority. A one-use capture retains its directory descriptor and records the live filesystem identity. The run consumes the capture and releases its descriptor before returning. Each new explicit start must capture again. Internal output is not published as a helper/transfer disk target.

Each job creates a new private directory exclusively. The worker inherits only the retained image/output handles as fd3/fd4, runs as the signed-in ordinary user, uses a fixed environment and fixed PhotoRec scan command, and never enumerates physical disks or loads user PhotoRec configuration. Generated output files use descriptor-relative exclusive creation; reopening checks the recorded inode before truncating a file created by this job. Traversed subdirectories must have been created by the worker. The adapter denies **all output unlink and rename calls**: incomplete and rejected candidates remain, with generated names, rather than risking deletion or rename through a changed pathname. Output is bounded to approximately 100,000 candidates and files below 4 GiB; an exhausted limit produces an incomplete result.

Output filesystem, retained inode and named parent are checked during the run. The patched upstream stop flag and every declaration use `volatile sig_atomic_t` for POSIX signal safety. Cancellation sends one cooperative stop signal to the unreaped child and waits for its actual exit. It does not force-kill a worker or remove partial results. Finder access reopens the recorded output and verifies its inode and filesystem. A moved/replaced output path, stale filesystem or discovery identity is refused. Directory-enumeration errors make final counts unavailable and the receipt incomplete, rather than treating an I/O failure as end-of-directory.

Read volume can exceed image size because carving revisits regions. The UI therefore reports measured bytes read, not a fabricated completion percentage. A completed scan is distinct from validated content of every candidate. Interrupted work is never automatically resumed.

## Passed evidence

Focused source checks: 9 admission tests passed in `.build/recovery-tests-final.log`; the four owned-image tests are disabled in default testing. Tests cover read-only source descriptors, source changes, symlinks/nonregular inputs, compressed formats, stale filesystem IDs, revoked Finder access, released capture tokens, folder replacement and bounded worker-result parsing.

The actual proof is `.local/RecoveryProviders/proof-1d86ab84-e90b-41eb-bdd6-b66d56d9de2f/report.json`, with worker output and Swift runtime log alongside it. A newly generated 16 MiB image contains a known PNG. A newly created 128 MiB APFS destination is attached by the harness and normally detached after all workers/descriptors close. Passed checks:

- The fixed worker recovered byte-identical PNG content, exited 0, and reported completed scan with zero source-write attempts.
- Same-filesystem output, writable source FD and extra command arguments were refused before output creation.
- The source whole-file SHA-256 remained `b4e5a8cae42719c33bb7d98a05ad3dc6d18938fc7f53621342701eff5235dddb`.
- Four actual Swift runtime tests passed: complete receipt and revalidated Finder access; cancellation that drains the real worker; output-path replacement without redirected writes or Finder access; and source image on the owned APFS volume recovering into a captured internal-Mac folder with exact recovered bytes and unchanged source hash.
- Normal detach completed; no physical media was touched. Failed builds/proofs are retained separately.

Earlier candidates recovered exact PNG bytes but correctly failed completion because upstream device-alignment probes were inappropriate for a fixed regular image. The final adapter uses bounded regular-file `pread`; the passing result above applies only to the recorded candidate. Two earlier Swift harness runs failed before exercising the coordinator because Foundation standardized `/private/tmp` into the `/tmp` symlink; the harness now preserves its explicitly created canonical fixture path. Those failures are preserved and are not passing evidence.

An independent source review covered retained read-only input, descriptor-relative output, cancellation/reaping and the main reachable upstream output paths. Its two findings—directory enumeration error handling and the signal stop flag's C type—were fixed, re-reviewed and included in the final passing run. This was an adapter/lifecycle review, not a full security audit of PhotoRec's file-format parsers.

Safe default check:

```sh
swift test --package-path Packages/MacNTFSCore --scratch-path .build/recovery-runtime --filter RecoveryAdmissionTests
```

The media harness is opt-in and accepts only a verified local build under `.local/RecoveryProviders/photorec-build-*`. It creates its own source and destination images, preserves at least 8 GiB host free space plus its fixture allowance, and performs only normal detach of the exact newly attached image. It is not a general command for an existing image or device. Final signed/protected provider, full GUI flow, physical-source recovery and broader format/content coverage remain separate gates.
