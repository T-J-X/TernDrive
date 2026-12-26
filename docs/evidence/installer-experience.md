# Native complete-package installer — 2026-09-27

Status: **source implemented and fixture-tested; final signed package binding, double-click runtime and installed update qualification pending**. This work does not change the protected build-6/local7 installation or any mounted media.

The entry point is a foreground native AppKit `Install TernDrive.app`, assembled by [`LocalSetup/Installer/build.py`](../../LocalSetup/Installer/build.py). It embeds one complete versioned `TernDrive.pkg` and the final app icon. The repository Swift binding is deliberately `nil`; source checks do not produce an install-ready app. Final packaging requires the exact complete package, explicit SHA-256, package receipt, personally signed app, icon and new output directory. It verifies the expanded package's complete app inventory and NTFS/existing-mount provider manifests and files before generating a binding in isolated source staging. No production source file is rewritten. A signed release can be zipped; unsigned review builds produce no distribution zip.

## Update flow and trust

1. The ordinary-user installer checks its own personal signature and compiled package hash. It stages the package in a newly created mode-0700 `/private/tmp/TernDriveInstall-<UUID>` directory and verifies the staged bytes again. Its log and preserved setup reports stay in this user-owned directory.
2. An existing installation must be the exact protected `/Library/Application Support/TernDrive/TernDrive.app`, with root-owned, non-writable, non-symlink ancestors/content and no unexpected ACLs. App and helper signatures must match personal certificate `7294EFC385DC50FEABBD01A0253D99339B167F76` and their distinct bundle identifiers. Other running app copies are refused.
3. The installer validates each running app's public dynamic code identity and executable location, checks its AppKit process/launch identity, requests normal `NSRunningApplication.terminate()`, and waits at most 25 seconds. It never force-quits. The app's existing termination flow owns transfer draining.
4. It launches only the verified installed executable with `--helper-unregister-smoke`. That installed app speaks its own helper protocol, including build 6's old protocol, authenticates the helper, requests `beginMaintenance`, and invokes supported ServiceManagement unregistration only after positive quiescence. A missing GUI or PID does not authorize unregistration. Busy/uncertain helpers stop the update and expose **Open TernDrive** plus **Try Again** so the user can eject first. A positive `notRegistered` ServiceManagement report with unavailable service is an already-unregistered state, not a claim that maintenance ran.
5. The native administrator dialog runs a fixed script. Root creates its own new mode-0700 temporary directory, copies the staged package there, makes it mode 0600, verifies its compiled SHA-256 in a clean environment, and runs `/usr/sbin/installer -pkg <protected-copy> -target /` with a clean environment. Root deletes only its generated package and empty directory. Hash-checking the root-owned copy closes the ordinary-user staging replacement window. The complete package's own preinstall independently refuses registered helpers, running apps/workers and unsafe protected paths. There is no arbitrary command, provider path or root file-copy IPC endpoint.
6. After Installer succeeds, the wrapper checks installed app/helper hashes against the compiled binding and verifies protected paths and signatures again. It invokes the new app's supported `--helper-register-smoke`, then `--helper-smoke` for authenticated handshake/catalog readiness. Required Login Items approval, failed readiness and completed package installation are reported separately. It opens the verified protected app. There is no generic BTM retry or recovery bypass.

Each setup child has a 60-second result bound. A child still running is retained and blocks another setup request; it is never killed. Cancellation is cooperative before the administrator installation boundary. If cancellation follows successful quiescent unregistration, the wrapper can restore registration only after verifying the unchanged old app/helper hashes and signatures. An uncertain/failed package install never triggers speculative old-helper restoration. Closing the installer is blocked while its current flow is active.

## Legacy report compatibility

A harmless Foundation-only probe on this host demonstrated that `FileManager.default.temporaryDirectory` ignores an overridden child `TMPDIR`; the old app writes `TernDrive-helper-smoke.json` in the normal per-user temporary directory. The installer therefore preserves the previous report, records its ID, captures each child's stdout/stderr in a new private file, and requires the exact success report-path marker, matching mode, new invocation UUID and timestamp within that child's interval. Report files must be bounded mode-0600 ordinary-user regular files with no symlink/hard-link substitution. It preserves the accepted result in the private installer log directory.

The legacy command has no caller-provided nonce/report-location interface, so this is bounded compatibility evidence rather than a new authenticated IPC contract. The package preinstall remains the independent privileged replacement guard. No preexisting diagnostic report is deleted or repurposed as fresh evidence.

## Checks and remaining runtime work

Safe source checks:

```sh
swift test --package-path LocalSetup/Installer --scratch-path .build/installer-ui/swift-check
python3 -m unittest discover -s LocalSetup/Installer/Tests -p 'test_packaging.py'
python3 LocalSetup/Installer/build.py --check-only
```

The final source run passed **20 Swift tests in two suites** and **29 Python tests**. The Swift fixtures cover package refusal before app actions, normal-quit timeout, busy helper, fresh-install/update ordering, cancellation restoration, no cancellation after the Installer boundary, exact-byte refusal before registration, truthful approval readiness, fixed root copy/hash/install ordering, path/digest injection, and stale/replayed/wrong-mode/missing-marker reports. The Python fixtures cover complete package/receipt/provider inventories, binding generation, immutable source staging, output preservation and zip contents. The isolated release source build passed with no payload binding, signing, app bundle or zip. Compilation uses Swift 6 language mode and the macOS 27 target; blocking filesystem/signature/AppleScript work runs on a dedicated dispatch executor, and process waits suspend.

Observed checks are recorded in `.build/installer-ui/`: `swift-tests-final.log`, `packaging-tests.log`, and `check-only-final.log`. No installed app was terminated, helper registered/unregistered, administrator prompt opened, package installed, keychain accessed or device touched during these source checks.

Before calling the experience qualified, bind and sign the final complete package and icon, verify the resulting zip/app seals, and exercise the real double-click update with positively quiescent helper resources. Confirm normal cancellation, busy-helper refusal, native administrator interaction, exact installed hashes, supported registration/handshake and opening the new protected app. The final installer must be rebuilt when the final app/helper/provider bytes change. New provider-manifest families added by later feature work must also be included in the complete-payload validator.
