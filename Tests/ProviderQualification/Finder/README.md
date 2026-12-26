# Installed Finder Service qualification

This is an **opt-in, ordinary-user, read-only image fixture**, prepared for installed build 7. Preparing these files is not an executed result. It neither registers Services nor sends a format request. Root coordinates its execution only after UI automation is finished and the exact complete replacement app is installed. Never use the Lexar or another physical drive for these steps.

The harness creates a unique 64 MiB HFS+ UDRW image in a private directory, attaches it read-only with automatic opening/checking disabled, and accepts only its generated case UUID for later observations and cleanup. It accepts no path, mount point, device, or existing-image argument. Every device action requires the same owned image association, whole-media IOMedia registry ID, local read-only HFS mount, and filesystem ID. The image is normally detached and removed only after its original hash is verified unchanged. Busy or uncertain cleanup is retained; there is no force or process-kill fallback.

`hdiutil attach` remains the compatibility command used by existing repository image harnesses. On this host its help prints a deprecation warning recommending `diskutil image attach`; this harness's actual run must still establish that the compatibility path works. No native filesystem-driver or NTFS provider code is exercised by this HFS+ fixture.

## Create the contained selection

Check that no fixture UI test is running. Verify the installed protected app version first. The harness itself refuses the wrong build, a user-writable/symlinked installation, a non-volume-only Service declaration, or a running development/fixture TernDrive executable.

```sh
python3 Tests/ProviderQualification/Finder/owned_service_fixture.py create \
  --run-owned-finder-service-fixture --expected-build 7
```

Retain the emitted case UUID, private evidence directory, exact volume name, mount path, device association, registry ID, and filesystem ID. The image lives at that case's `owned.dmg`; it is not a caller-selected file. Do not continue if creation or identity checks fail. The harness leaves diagnostics and any uncertain fixture in place.

All follow-up commands use the **actual emitted UUID**, not a historical disk locator. Replace `CASE_UUID` below with that exact value:

```sh
python3 Tests/ProviderQualification/Finder/owned_service_fixture.py snapshot \
  --run-owned-finder-service-fixture --case CASE_UUID --expected-build 7
```

A snapshot verifies the current installed bundle hash/signature and records running TernDrive process executable paths. It also rechecks the owned mount. It does not claim that the Service ran or that a menu was visible.

## Observe Finder and the installed app separately

Use existing available UI access. An optional read-only Accessibility check is:

```sh
/usr/bin/osascript -l JavaScript -e 'ObjC.import("ApplicationServices"); $.AXIsProcessTrusted()'
```

This does not prompt for permissions. A false result is a limit on scripted UI observation; do not request blanket permissions, restart Finder, or modify system settings to force this test. The user can perform the same visible Finder steps if needed. No new broad UI automation script is supplied because Finder's localized menu hierarchy and the current Accessibility authorization must be observed on the actual host.

For each case, save the exact selected fixture URL/name, before/after app snapshot paths, visible menu location/name, and a screenshot or UI observation of the resulting message. Treat manually observed UI facts as operator evidence, separate from the harness's machine observations.

1. **Already running:** launch the exact protected `/Library/Application Support/TernDrive/TernDrive.app`. Select the newly generated mounted image itself in Finder. Right-click its drive icon and locate **Services → Format as NTFS…**, or its observed top-level placement if macOS chooses that. Record actual placement. Invoke only this Service. TernDrive should activate Disk Operations and refuse the virtual image with “The selected volume is on a protected or unsupported device. It cannot be formatted here.” No prepared review or confirmation should appear. Record the exact message actually observed; another refusal proves a different boundary, not this expected helper-catalog result.
2. **Main window closed:** close only TernDrive's main window, leaving its process/menu bar running. Invoke the same Service for the same still-bound image. Confirm that TernDrive reopens the main window, selects Disk Operations, and gives the same virtual-device refusal. Take another harness snapshot to bind this observation to the protected process and unchanged image.
3. **Cold launch:** after confirming no operation is running, quit TernDrive normally. Confirm its process is absent in a harness snapshot. Invoke the Finder Service for the same image. Confirm that the exact protected build launches and eventually displays Disk Operations with the virtual-device refusal, even if startup first restores operation receipts. The original Finder selection must expire rather than continue if startup takes longer than its 30-second lifetime. Snapshot the launched process afterward. Any development copy launched by Services is a failed registration/identity result.
4. **Menu filtering:** select an ordinary existing folder in Finder and inspect its Services menu without invoking other actions. The volume-only Service should be absent. Selecting multiple items must not open a format review; the adapter independently rejects more than one pasteboard item. Record what Finder actually presents rather than inferring it from Info.plist.

Mounted images may not be displayed on the desktop under the current Finder preferences. If the fixture is only visible in a Finder window/sidebar, record that narrower result; do not change Finder's preferences silently or claim desktop coverage. Actual context-menu visibility is distinct from invocation through Finder's main Services menu.

`NSPerformService` is deliberately not used as a substitute. Invoking it from a standalone probe does not establish Finder context-menu filtering or placement. Apple's `pbs -dump_pboard` may help diagnose discovery, but its interface is a debugging aid, not part of production code. Do not edit Services caches or restart Finder. A disabled/absent Service is a recorded result requiring diagnosis.

This fixture must remain **ineligible** for production formatting. Never add a virtual-image override to the app just to obtain a positive review. Eligible-device policy and whole-device warning presentation are already covered by pure and isolated UI fixtures. Do not click Prepare, Erase, mount/eject controls, or any format confirmation during this installed Services test.

## Normal cleanup

Close Finder windows showing the fixture if they keep it busy, then use the same generated UUID:

```sh
python3 Tests/ProviderQualification/Finder/owned_service_fixture.py cleanup \
  --run-owned-finder-service-fixture --case CASE_UUID
```

Cleanup rechecks its exact association and current registry identity immediately before normal `hdiutil detach`; it does not claim atomic descriptor-based eject. It verifies no association remains, compares the complete original image hash, removes only its exact owned backing file, and retains `state.json`, read-only probe, and snapshots. If the image changed, the host rebooted with an association still present, or normal detach refuses, preserve the case for bounded recovery. Never retry a historical BSD locator or use force.

The harness's `finderMenuObserved` and `serviceCallbackObserved` fields intentionally remain false: only the separate actual UI observations establish those facts. This prevents a successful attach/snapshot/cleanup run from being mistaken for installed Finder integration success.
