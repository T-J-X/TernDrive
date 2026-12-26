# Initial integration observations

Observed on 26 September 2026, macOS 27.0 (26A428), arm64 Mac16,8, Swift 6.4 / Xcode 27.0 (27A5252f). These are limited local measurements, not release qualification.

```sh
swift build --package-path Packages/MacNTFSCore --product MacNTFSProbe
Packages/MacNTFSCore/.build/debug/MacNTFSProbe discover
Packages/MacNTFSCore/.build/debug/MacNTFSProbe benchmark-owned-files
```

The read-only discovery smoke completed in 8.016 seconds, reporting 36 graph nodes, one physical disk, 15 observed mounts, 20 nodes with protection reasons, and no node with incomplete topology. Global protection completeness was **false**, matching the unresolved configured Time Machine destination. Counts reflect that instant, including other image attachments; they are not fixed assertions or a list of safe targets. The CLI prints no personal labels, serials, or mount paths.

The copy benchmark created its own private temporary fixture: one 64 MiB file and 256 files of 4 KiB, totaling 68,157,440 bytes and 257 regular files. Source and destination were sibling directories on the host's APFS storage. It supplied a synthetic registry identity confined to those directories, performed user-context copies, checked receipts, and deleted only its own fixture. No attached disk or NTFS provider was involved.

| Sequential warm single trial | Elapsed |
| --- | --- |
| TransferKit without checksum | 0.4154 seconds |
| TransferKit with SHA-256 | 0.4830 seconds |
| `/bin/cp -R` on the same dataset/filesystem | 0.0637 seconds |

The `cp` baseline may use APFS cloning and does not provide TransferKit's per-file integrity receipts or the same publication checks. These single trials show execution and an initial comparison; they do not establish sustained USB throughput, cache-independent speed, reliability budgets, or G9 acceptance. Hardware durability is not inferred from a hash or `fsync`.

An initial fixture run failed cleanly with `ENOTDIR` because Foundation's `resolvingSymlinksInPath()` retained the `/var` spelling on this host. Using `realpath` when creating the test fixture supplied its canonical `/private/var` ancestry; the copy service's no-follow checks remained intact.
