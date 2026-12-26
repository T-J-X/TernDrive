# Native UI and Xcode evidence

Observed 2026-09-26 on macOS 27.0 (`26A428`), arm64 Mac16,8, Xcode 27.0 (`27A5252f`), Swift 6.4. This is UI/build evidence; it does not qualify privileged installation, writable NTFS, physical formatting, or physical eject.

The 26 September sections below are historical snapshots. The [macOS 27.2 update](#macos-272-update) records the newer menu bar, format continuation, copy interface, and fixture results. See [handover.md](../../handover.md) for the separate installed-build state.

## Result

**PASS — native Debug app build and 11 XCTest UI fixture cases before the TernDrive rebrand.** That complete UI run finished at 21:19:08 Europe/London with 11 tests, zero failures, in 51.239 seconds. The user completed macOS's system-owned UI Automation authorization before this run.

```sh
xcodebuild -project MacNTFS.xcodeproj -scheme 'Mac NTFS' \
  -configuration Debug -derivedDataPath .build/xcode \
  -destination 'platform=macOS,arch=arm64' \
  -resultBundlePath .build/ui-final.xcresult test
```

Local artifacts are `.build/ui-final.log` and `.build/ui-final.xcresult`. The successful native mount/unmount integration build is recorded in `.build/ui-native-mount-build.log`. The branded app is now `.build/xcode/Build/Products/Debug/TernDrive.app`, executable `Contents/MacOS/TernDrive`. The project, shared scheme, internal bundle identifiers, and helper service identity remain unchanged. The branded build passed in `.build/terndrive-ui-build.log`; the subsequent copy-policy integration build passed in `.build/terndrive-copy-ready-build.log`.

The 11 passed fixture cases cover:

- Empty discovery and a visible read failure.
- Keyboard navigation to transfers and activity.
- Removal invalidating the selected attachment.
- NTFS mutation controls and format commit remaining disabled.
- Eject success appearing only after confirmation.
- Busy and unknown eject results never claiming safe removal.
- Reporting the observed read-only mount access.
- A mount access mismatch not claiming success.
- Volume unmount not claiming whole-device safe removal.

All disk operations in these UI cases are canned, explicitly identified fixture results. No test selected, mounted, unmounted, ejected, or formatted an existing physical drive. Backend policy and owned-image evidence remain separate.

## Implemented app surface

The checked-in Xcode project contains shared `Mac NTFS` and `MacNTFSHelper` schemes, the local Swift package, macOS 27 arm64 targets, Swift 6 language mode, and complete concurrency checking. It does not require a project generator. The app embeds the helper in `Contents/Library/HelperTools` and the launchd property list in `Contents/Library/LaunchDaemons`; embedding does not register the helper.

The native SwiftUI app includes:

- A device/volume sidebar with attachment-epoch/generation identities, protected-storage separation, details, and accessible empty/error states.
- A real read-only catalog subscription. `observationsCurrent` distinguishes stale mount observations from incomplete destructive-protection discovery. `CopyDestinationPolicy` accepts only exact current native writable mounts on eligible external physical ancestry; unrelated offline Time Machine uncertainty does not by itself block ordinary user-context copying. Stale observations still revoke admission. Format drafts remain subject to the stronger destructive-protection policy.
- Explicit whole-device and existing-partition format drafts, with no enabled destructive confirmation.
- Native read-only/writable mount and normal unmount presentation and service wiring. **Production requests are currently disabled** because the terminal device binding across detach/BSD-name replacement is not qualified. Fixtures display observed access and never equate unmount with safe removal. New NTFS mounts additionally require qualified provider routing.
- Whole-device eject presentation with target checks, normal-unmount service wiring, and the same production device-binding gate. App copy admission/draining tracks physical/volume attachment identities rather than a captured mount token, so token rotation cannot bypass a pending operation. Busy and unknown results remain distinct; a pending OS request blocks conflicting app actions without automatic replay.
- User-context native copy selection, conflict policy, optional byte verification, measured progress, safe-boundary cancellation, partial receipts, and session transfer history. NTFS/FUSE copying remains unavailable in the ordinary app.
- Dynamic helper registration/signing/protected-installation status and read-only NTFS installation inspection. The default ad-hoc build displays `Signing not configured`; signed builds outside the required protected installation report that prerequisite. Registration alone never enables privileged operations.
- An English string catalog synchronized from the compiler's extracted strings, native menus/keyboard shortcuts, and accessibility identifiers.

Quit waits for active copy cancellation and current disk-operation tasks. The application does not kill a formatter, force an unmount, or use a privileged file-copy interface.

## Branded live inspection and follow-up scope

A read-only launch of the signed TernDrive build at approximately 21:40 Europe/London displayed `Lexar USB Flash Drive` as hardware, `Ventoy` as the separate volume label, `exFAT`, `Writable mount observed`, and `/Volumes/Ventoy`. The volume-specific **Copy Files to This Volume…** action was enabled. A screenshot for this inspection was saved to `/var/folders/b_/1xj0gxys24l4cjnfzgjt0j_h0000gn/T/codex-shot-2026-09-26_21-40-07.png`. No source file was selected and no disk or file-write request was made. The app then quit normally before the protected installation build.

The subsequent Transfers screen briefly had no eligible destination while owned-image qualification was also active. A steady-state installed-app recheck remains necessary; this inspection does not establish an actual transfer. The initial discovery implementation revokes registrations globally on a DA notification until coherent reprobe, so unrelated image activity may interrupt admission.

A twelfth UI fixture, `backupUncertainCopy`, exercises a current writable external exFAT destination with `protectionComplete == false`. Its first focused UI run did **not execute tests**: another signed build held the shared Xcode build database (`.build/terndrive-copy-ui.log`). The domain owner separately passed six copy-policy tests, including the unrelated-protection-uncertainty case. Do not count the new UI fixture as passed until a later run records its result.

The app includes explicitly invoked local helper diagnostics: authenticated handshake/catalog, registration, scoped-format-right verification without a disk target, and quiescent unregistration through the helper's maintenance gate. Reports contain only bounded status/counters at the fixed user temporary `TernDrive-helper-smoke.json` path; authorization bearer forms are never persisted. These interfaces require separate installed-helper evidence.

At 22:04:05 Europe/London, `.build/ui-headless-build.log` recorded a successful full Debug build in the separate `.build/ui-validation` DerivedData directory. The setup entry point now dispatches through a direct AppKit application delegate before SwiftUI is constructed. It never creates `AppSession` for a diagnostic mode. A real invocation of the ad-hoc validation executable with `--helper-smoke` returned exit code 0 in 0.379 seconds, recorded `signingNotConfigured` plus the NSError domain/code, and performed no helper or media operation. This verifies prompt shutdown and fail-closed unsigned behavior, not successful privileged registration.

The installed older app responded to keyboard navigation, but label/coordinate clicks did not reliably change its selected detail. Explicit plain native button actions were added to the sidebar's device, volume, and workspace rows while preserving native List selection and stable attachment identity. The revised source builds; its focused UI interaction rerun is deferred until after the user's urgent drive task.

The user subsequently authorized a whole-device NTFS erase of the specifically identified Lexar. The app now contains a separate one-off execution client, `--format-lexar-smoke`, pinned to the fresh helper catalog's external physical `Lexar USB Flash Drive`, USB, 124,623,257,600 bytes, and registry entry 4,294,971,072. It accepts no target or option parameters. It validates the returned GPT/NTFS `LEXAR MEDIA` plan, obtains the product authorization right, creates an exclusive local commit-intent record, sends one commit, and follows the helper's durable status. It requests the helper-owned writable mount only after successful format verification. The right stays alive through the mount result. Relaunch refuses to automatically erase again when the commit-intent record exists.

`TernDrive-lexar-operation.json` separately preserves the returned operation ID and plan; setup reports do not overwrite it. The companion `--eject-lexar-smoke` authenticates again, queries that helper-owned operation, and requests typed normal unmount/eject without resolving an old BSD name. Only the explicit `.ejectedOwned` result claims safe removal. This source/build evidence does not claim that the physical operation or Finder copy has run; those results belong in the parent operation record.

## Failures found and corrected

The initial app packaging attempted to embed the helper beneath a repeated app-bundle directory. Codesign rejected that unsealed bundle root. The copy phases now use the correct bundle-relative `Contents/Library/...` paths, and the app signs/builds successfully.

The first UI-test runner inherited hardened runtime from production configuration; its ad-hoc test plug-in failed library validation before test execution. Hardened runtime is disabled **only for the UI-test target**, matching its injectable test-runner purpose. App/helper signing settings and peer checks were not weakened. The ordinary ad-hoc app/helper build still does not establish privileged deployment trust.

The first authorized UI run found that format/eject sheet containers did not expose their child buttons to accessibility. Explicit child containment fixed both sheets. The two affected flows passed targeted verification, followed by all 11 final cases. This was an actual accessibility defect, not merely a changed test selector.

## Remaining limits

VoiceOver end-to-end review, large text/localization layout coverage beyond English, restored operation history across app launches, installed privileged-helper readiness, and full real-media acceptance are not established by these fixtures. Native backend and NTFS compatibility claims must use their own evidence records. No physical-drive mutation authorization was requested or inferred during this work.

## Next-build helper operation interface — compiled, not run or installed

After the parent recorded installed build 3's owned-image pass and physical Lexar format/writable-mount success, the user began copying in Finder. The following GUI work was implemented without changing the installed app/helper or interfering with that copy. The later unsigned compilation is recorded below; this interface has not been launched or installed.

The next-build Disk Operations screen (Command-4) selects targets from the authenticated helper's own catalog, prepares only whole-device GPT/NTFS plans, displays affected contents and exact capacity, and requires typed hardware-name confirmation before the product authorization prompt. Local discovery identities are never translated into helper authority. Other format and partition scopes remain unavailable.

The app persists the complete canonical plan and distinct commit request ID before sending one commit. It stores no authorization bearer. Recovery binds the plan's recomputed digest to the helper's authoritative `status.planDigest`. A lost first reply without an operation ID remains unknown and blocks another erase: this helper version has no read-only lookup by commit request ID. Explicit typed pre-admission refusals are stored separately and allow a fresh user-reviewed request. Nothing automatically repeats an erase or writable mount.

Verified formatting, a writable mount, historical eject, and a fresh confirmed eject have separate presentations. Finder opening additionally checks the live OS mount table for the exact filesystem ID, path, owner, and writable access. Normal helper-owned eject can be requested after format-only success or retried after an uncertain/busy outcome; the helper retains final admission authority. New app copies pause, and existing app copies drain before the request. Generic Disk Arbitration controls cannot bypass an active or unresolved helper operation. Normal Quit retains the authorization lease through the helper's pre-write recheck, then disconnects observation without killing helper-owned work.

Seven additional UI cases are present, bringing the source suite to 19 cases. They cover sidebar navigation, format-versus-mount result separation, mount path presentation, unknown commit delivery, explicit pre-admission refusal, historical eject wording, and expired review. **These seven cases and the earlier backup-uncertainty case have not run.** Project property-list syntax, all 16 Swift source references, and whitespace were checked.

At **22:35:11 UTC on 2026-09-26**, the parent completed a full unsigned project build successfully in a separate DerivedData directory:

```sh
xcodebuild -project MacNTFS.xcodeproj -scheme 'Mac NTFS' \
  -configuration Debug -derivedDataPath .build/handover-validation \
  CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO build
```

The actual invocation used `/Applications/Xcode-beta 2.app/Contents/Developer/usr/bin/xcodebuild`. `.build/handover-validation.log` records `BUILD SUCCEEDED`, one Swift weak/strong capture warning at `HelperOperations.swift:141`, and an App Intents metadata warning because no App Intents dependency exists. Source was frozen after review; the warning was not silently fixed after the verified build. No tests, app launch, signing, installation, or device operation were performed by this validation. String-catalog extraction output has not been synchronized back into the checked-in catalog for these new strings. UI execution, recovery acceptance, and installed generic format/mount/eject acceptance remain unverified.

The user subsequently reported already ejecting and unplugging the Lexar through Finder/native UI. The later helper eject request therefore cannot establish a new safe-removal event; it retained an unknown operation with inactive device pins. Reconciling that external-unmount/removal lifetime is a priority handover gap. This next-build GUI has not been used to resolve it and must not automatically retry an operation against absent media.


## macOS 27.2 update

Observed **27 September 2026, 00:34–00:43 Europe/London** (26 September, 23:34–23:43 UTC) on macOS **27.2 (`26B5091g`)**, arm64, Xcode 27.0 (`27A5252f`), Swift 6.4. Execution and delegated implementation/review used **GPT-6 Astra / Ultra**, verified through agent `turn_context` metadata. Earlier macOS 27.0 results remain historical.

### Implemented source and behavior

- A native `MenuBarExtra` window sits alongside the full app window. It shares one `AppSession`, whose owned discovery task keeps running after the main window closes and stops during orderly quit. The status item starts observation even when macOS restores the app with its main window closed.
- The panel shows external devices and volumes, access state, recorded helper operations, busy/copy status, Finder/copy/eject controls, and app/settings/quit actions. Helper receipts explicitly say **Last recorded**; a journaled writable mount is not presented as a live mount. Native Finder access rechecks attachment and current filesystem ID, path, owner, and access mode. Native mount/eject dispatch remains gated.
- **Mount writable after formatting** is a default-on preference with a separate choice in each helper-generated review. Changing that reviewed choice clears the hardware-name confirmation. A nonpersistent `FreshFormatAutomountIntent` permits one mount continuation only for the same live, successful, verified format operation, current session/epoch and plan digest. Reconnect, status recovery, failed/unknown work, and app restart do not mount or format automatically. The scoped authorization lease survives mount admission, including manual mounting during Quit.
- Native attachment mounting remains managed by macOS. Settings explicitly state that automatic writing to existing NTFS contents is unavailable. The general attachment automount tracker is not connected to an unqualified native backend.
- **Copy Files…** on a current helper-owned NTFS receipt obtains fresh authenticated status and independent mount/attachment observation. The app preserves helper identities alongside native discovery, rechecks before each copy, and revokes the registry on uncertainty, disconnect, disappearance or replacement. Capture uses the exact qualified fresh-NTFS provider API; generic FUSE/existing-NTFS admission remains denied. The transfer interface explains metadata omissions, publication uncertainty and remaining temporary files. This bridge compiled and passed independent source review; the UI fixtures do not exercise a live privileged NTFS copy.
- Volume cards now have a full-row click target. Selecting another device or volume starts its details at the top. Native accessibility roles, menu dismissal, keyboard reopen, and English compiler-extracted strings were checked. The final catalog had **zero missing extracted app keys**.

### Executed UI results

All launches explicitly used `--fixture`, ignored restored test window state, and opened the main window through the native menu when needed. No fixture selected real media, requested helper registration, issued a physical disk operation, or copied user data.

| Run | Observed result | Scope |
| --- | --- | --- |
| `.build/gui-272-menu-smoke3.xcresult` | **PASS: 3/3**, zero failures, 32.465 seconds | Menu target selection, close-window/keyboard reopen, and review choice invalidating confirmation |
| `.build/gui-272-full37.xcresult` | **35 passed / 2 failed**, 266.594 seconds | Complete 37-case suite: all 31 existing cases and six new menu/review cases |
| `.build/gui-272-final7.xcresult` | **PASS: 7/7**, zero failures, 70.606 seconds | Both failed cases corrected, plus affected menu, review and helper-copy presentation checks |

The two full-suite failures were:

1. `testDuplicateDeviceNamesSelectTheirOwnVolumes`: the plain volume-card button did not receive a click in its central spacer. A rectangular full-row content shape fixes the actual click target; a selection-specific scroll identity also prevents retaining another selection’s offset.
2. `testMenuBarSettingsExplainsAutomaticMountScope`: the grouped macOS Settings form exposes a **Switch**, while the test queried a CheckBox. The test now verifies the native switch role.

The final focused run also passed `testMenuBarOpensDeviceInExistingWindowAndKeepsFixtureActionsDisabled`, `testMenuBarRemainsAfterClosingMainWindowAndCanReopenIt`, `testChangingReviewedAutoMountChoiceRequiresNewConfirmation`, `testMenuBarReportsUncertainOperationWithoutEnablingDiskActions`, and `testMountedFixtureShowsObservedPathWithoutSafeRemoval`. **A single post-fix full 37-case pass is not claimed.** All 37 cases have passing coverage across the full run and the focused correction run; preserve the individual run scopes.

Earlier menu smoke attempts exposed a status-item query using the wrong accessibility role, an ungrouped panel identifier overriding child identifiers, and restored closed-window state leaking between fixtures. These were corrected before smoke3. Their failed bundles remain `.build/gui-272-menu-smoke.xcresult` and `.build/gui-272-menu-smoke2.xcresult`.

The full-run command was:

```sh
xcodebuild -project MacNTFS.xcodeproj -scheme 'Mac NTFS' \
  -configuration Debug -derivedDataPath .build/gui-272 \
  -destination 'platform=macOS' -parallel-testing-enabled NO \
  -resultBundlePath .build/gui-272-full37.xcresult \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- \
  ENABLE_HARDENED_RUNTIME=NO ENABLE_DEBUG_DYLIB=NO test
```

The final run used the same fixture build settings, `.build/gui-272-final7.xcresult`, and seven `-only-testing:MacNTFSUITests/MacNTFSUITests/<case>` selectors for the cases listed above. Hardened-runtime/signing overrides apply only to this separate ad-hoc fixture validation invocation; they do not alter the protected installation’s build configuration or authenticate it for root operations. Logs use the corresponding `.log` names.

### Retained artifacts and limits

- Compact record: `.build/gui-272-evidence.json`.
- Source checkpoint hashes: `.build/gui-272-tested-source-hashes.json` (99 relevant source/configuration files captured after the focused UI run; subsequent separately reviewed helper-only changes retain their own build evidence).
- Final tested ad-hoc app executable: `.build/gui-272/Build/Products/Debug/TernDrive.app/Contents/MacOS/TernDrive`, SHA-256 **`090b0435d238f344cdbd615e4ec376877ec6a91cb203369d72bab287eaceefcd`**.
- Panel-only fixture screenshot: `.build/gui-272-menu-final.png`; exported from the final focused result bundle. It contains generated fixture volumes and excludes the personal desktop.
- The fresh-NTFS app bridge separately passed an unsigned build in `.build/ntfs-app-272`; `.build/ntfs-app-272.log` records no Swift errors or warnings. Later generation/admission safeguards also compiled in the final UI build.

This update establishes implemented source, compilation, native fixture interactions, and source review. It does not establish a protected installation, live GUI-to-helper format/mount/copy/eject execution, physical-media integrity, Windows interoperability, VoiceOver end-to-end acceptance, or broader localization coverage. Provider image tests, the final signed build, installation, and any installed recovery belong to their separate evidence records. The wanted Lexar contents were not touched by this GUI work.


## Discovery responsiveness follow-up — 27 September

**PASS: the complete 38-case fixture suite passed with zero failures** on macOS 27.2 (`26B5091g`) / Xcode 27.0 (`27A5252f`). The run finished at 00:52:53 UTC and took 264.493 seconds. This supersedes the earlier incomplete full-suite result only for the separately tested source and fixture behavior described here; the historical build-5 record above remains unchanged.

The source change keeps “Discovering devices…” visible while initial Disk Arbitration notifications invalidate an empty catalog. Loading ends only after a completed observation, including an explicit failed observation, has reached that snapshot revision. An older queued invalidation cannot consume a later completion. No stale snapshot becomes eligible for disk operations or copying. The shared read-only discovery changes and their measured 63–65% latency reduction are documented in [discovery evidence](discovery.md#macos-272-discovery-latency--27-september).

The new `testInitialDiscoveryRemainsLoadingInWindowAndMenuBar` launches the explicit `discovering` fixture and checks both native surfaces. All previous 37 cases also passed in this same run, including duplicate-name device selection, menu opening/closing and window lifetime, Settings, keyboard navigation, helper review expiry and confirmation, uncertain-operation recovery, copy admission and mount/eject outcome wording. Every launch used `--fixture <name> -ApplePersistenceIgnoreState YES`. No physical disk, real helper mutation, or installed copy workflow was exercised by XCUIAutomation.

Validation used a separate ad-hoc build in `.build/gui-discovery-272`. The installed build-5 GUI was gracefully closed only after checking its exact protected executable URL and PID; its helper and installed bytes were left untouched. After the suite, a public `NSWorkspace` query confirmed no TernDrive GUI remained running. The desktop was released to the installer owner.

Retained evidence:

- `.build/gui-discovery-272-build.log`: successful test build with strict Swift concurrency; only the existing helper stripping and absent-AppIntents metadata notices.
- `.build/gui-discovery-272-full38.xcresult`, `-full38.log` and `-full38-summary.json`: 38 passed, zero failed or skipped.
- `.build/gui-discovery-272-evidence.json`: host, result and ad-hoc app executable SHA-256 `b6afdbfd08f8d6a71e1d4d924e7aa3db631fd8decda0796f888660253bb736b8`.
- `.build/discovery-perf-272-source-hashes.json`: the changed AppSession, UI test and discovery source/test hashes. No new visible strings were introduced, so the existing string catalog covers this change.

This is source and fixture acceptance. A later signed build, protected installation, live GUI copying and physical/Windows interoperability retain their own evidence requirements.
