# Read-only drive health

This source implements a bounded SMART observation for a helper-admitted external physical whole device. It does not enable SMART, change controller settings, start or cancel self-tests, repair a filesystem, mount, unmount, or eject media. A SMART passing result is a device self-assessment, not a guarantee of future reliability.

## Source and compiled candidate

Upstream is smartmontools **7.5**, release archive SHA-256 `690b83ca331378da9ea0d9d61008c4b22dde391387b9bbad7f29387f2595f76e`, fetched from the upstream SourceForge release. The build verifies that digest, patches exact source boundaries, retains the resulting complete source, and builds only the inspector. Host autotools and Homebrew libraries are not required. The original CLI entry is renamed; an independent closed entry supplies only `--json=c --info --health --attributes` and one internal device sentinel. External drive databases are disabled; the release's built-in database remains part of the compiled source.

The initial unsigned local candidate is `.local/DriveHealth/candidate-af0u3u2q/bin/terndrive-health-readonly`, SHA-256 `d702dab5dba00892c4af5e9dbfde2d4695f2ca14ae18ac54cdd705be39b0fe37`. Its build record is `.local/DriveHealth/candidate-af0u3u2q/build-record.json`, SHA-256 `9303581a1aee314f76b86cf35eef0893f59f214d42780002c49f7b84c20ca9e4`. Dedicated personal signing changes the final artifact identity; the installed helper must pin those final bytes. Only Apple CoreFoundation, IOKit, libc++, and libSystem are dynamic dependencies.

## Closed execution and identity

The production worker accepts exactly:

```
terndrive-health-readonly inspect POSITIVE_DECIMAL_REGISTRY_ENTRY_ID
```

It requires real/effective root and inherited **FD3 opened O_RDONLY on a whole block device**. The caller supplies no path, executable, options, device type, database, or arbitrary offset. `--self-check` is a separate metadata-only command which never looks up or opens media.

Darwin smartmontools does not read SMART through its apparent `/dev/diskN` operand. Upstream resolves an IOKit service and invokes its ATA/NVMe user-client interface. The local adapter replaces both discovery/open lookups with public `IORegistryEntryIDMatching`/`IOServiceGetMatchingService` and matches the active IOMedia to FD3's major/minor and independently read block capacity. It requires the `Whole` property and keeps the original media service reference. It repeats the binding check before each controller command and after the whole query. It never reopens the source path. Parent traversal is bounded to 64 entries and releases temporary references.

The low-level allowlist admits ATA IDENTIFY, SMART READ DATA, SMART READ THRESHOLDS, and SMART RETURN STATUS, plus NVMe Identify and the 512-byte SMART/Health Information log page 0x02. The Darwin implementations of SMART writes, enable/disable, autosave, offline/self-test, and ATA SET FEATURES have been removed from the compiled adapter. No SCSI/SAT bridge fallback or type guessing is exposed. An external USB bridge without a native SMART interface is normally **unsupported**. Failure to create an interface or other unclassified failures remain **unavailable**.

The helper's new `DriveHealthExecutor` independently admits current complete topology, excludes internal/protected/unknown targets, validates the root-protected executable chain, denying grant ACLs and writable ancestors, and checks the complete binary SHA-256. It retains a `NativeDeviceLease` and validates the attachment before and after the query. The coordinator must reserve against disk mutation and maintenance for this entire lifetime; the parent integration owns that wiring.

The process uses a fixed environment and direct `posix_spawn`. Disk and pipe write descriptors are moved above FD9 before mapping child FD0...3. Captured output is bounded to 256 KiB JSON plus 16 KiB diagnostics. Only this read-only inspector has a 30-second TERM / 31-second KILL policy; the helper waits for child settlement before releasing its pin. An uninterruptible OS call can delay settlement rather than falsely free ownership. Raw provider output and device serials are not returned over IPC or persisted.

## Application contract

`driveHealth(target: DiskIdentity)` returns `DriveHealthReport`: exact target, observation time, provider version, reported/unsupported/unavailable outcome, passed/failing/unknown self-assessment, optional temperature, power-on hours, power cycles, NVMe endurance used/spare/critical bits, bounded ATA attributes, and typed warnings. Missing values stay absent. Endurance consumed above 100% is preserved. Raw ATA attributes remain explicitly vendor-specific, and partial/disabled observations cannot be presented as passing health.

`DriveHealthModel` accepts an injected typed async query; `DriveHealthView` receives the helper-selected identity and availability explanation. Views contain no disk or process calls. Selection changes clear stale reports; a late reply cannot be applied to a replacement device. Presentation cancellation does not terminate helper ownership prematurely.

## Checks and limits

On 2026-09-27, local checks passed:

- Native C++ build and metadata-only self-check; seven ordinary-user closed-argument/refusal cases.
- Command policy: 196,608 ATA combinations and 65,536 NVMe opcode/page combinations, plus registry integer boundaries.
- The actual production source guard refused ordinary files, character devices (`/dev/null`), pipes, and sockets before any IOKit lookup.
- Nine Swift tests for actual ATA/NVMe metrics, unsupported and incomplete observations, endurance above 100%, malformed/oversized output, attachment changes and protected descendants, and response privacy/bounds.
- `HelperRuntime` target build and standalone Swift 6 native view/model type-check.
- The production process functions, extracted into an explicitly separate **regular-file-only test harness**, passed all eight closed-standard-descriptor combinations. Its harmless child verified FD3 contents and both output pipes. The same harness checks output truncation and TERM-resistant timeout/reaping. Production still admits block devices only.

Run the source-only checks with `python3 LocalSetup/DriveHealth/build.py --build`, the two C/C++ probe sources, `python3 LocalSetup/DriveHealth/process-probe.py`, and the `DriveHealthTests` Swift test filter. Build and process evidence is retained under `.local/DriveHealth`; [evidence.json](evidence.json) records exact identities.

No physical device has been probed by this work. No root, signing, installation, driver or security-setting action was performed. Native bridge compatibility and installed positive SMART results require separate qualification of the final protected artifact. A successful build or mock reading is not hardware-health evidence.
