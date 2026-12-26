# Personal helper setup

An unconfigured build is ad-hoc signed with empty peer requirements. Its setup state is `signingNotConfigured`; it cannot register or contact the privileged helper. A prepared personal identity permits protected installation. The implemented disk path is limited to fresh whole-disk GPT/NTFS formatting and its owned mount/eject lifetime, subject to independent target, protection, authorization, and artifact checks. Existing-volume NTFS writing remains unavailable.

## Verified signing alternatives

The ordinary-user [exact-build XPC probe](../../docs/evidence/signing-probe.md) passed. A second [local-certificate probe](../../docs/evidence/helper.md) demonstrated exact certificate-leaf requirements without adding a trust root or modifying the login keychain. Its code is [probe_local_certificate.py](probe_local_certificate.py):

```sh
python3 LocalSetup/Helper/probe_local_certificate.py
```

It uses a disposable keychain and a uniquely named user LaunchAgent, then removes both and restores the original user keychain search list. Its temporary keychain passwords are generated internally and never printed. This probe grants no privileged capability.

Do not embed reciprocal app/helper code hashes in both signed binaries: each embedded hash changes the other binary's signature, creating a circular dependency. Stable certificate-leaf requirements avoid that problem. The runtime also accepts a specifically constrained Apple signing team and exact product identifier, but that alternative has not been exercised here.

## Create the persistent personal identity

Run as the signed-in user:

```sh
python3 LocalSetup/Helper/prepare_local_identity.py
```

The script opens a native SecurityAgent dialog to choose the dedicated keychain's password. Enter it only in the macOS dialog. Key import or signing may require an additional macOS keychain approval. The password never enters Python, a command argument, repository files, or tool output. No password is requested through chat.

The identity is stored in `~/Library/Keychains/MacNTFS-Personal.keychain-db`. The private key is imported as non-exportable and scoped to `/usr/bin/codesign`; temporary generation files are private and removed. The script does not add trusted roots, change SIP/Gatekeeper, alter the login keychain, retain a changed search list, install the app, or register a daemon. It refuses to overwrite an existing identity. If setup fails, the newly created keychain remains available for diagnosis and is not silently destroyed.

Successful setup writes public facts only:

- `.local/helper-signing/identity.json`: certificate SHA-1, keychain location, and configuration path.
- `.local/helper-signing/LocalSigning.xcconfig`: signing identity and exact app/helper peer requirements.

The SHA-1 value is the certificate fingerprint syntax used by Apple's requirement language, not a content-verification algorithm for copied files or provider artifacts. Keep the private signing key secure; it identifies this personal application across rebuilds.

For later builds, unlock the dedicated keychain through native UI if needed:

```sh
security unlock-keychain -u "$HOME/Library/Keychains/MacNTFS-Personal.keychain-db"
python3 LocalSetup/build.py
```

The exact peer requirements are:

```text
identifier "personal.macntfs.app" and certificate leaf = H"CERTIFICATE_SHA1"
identifier "personal.macntfs.helper" and certificate leaf = H"CERTIFICATE_SHA1"
```

The app's `MacNTFSHelperRequirement` contains the second requirement; the helper's embedded `MacNTFSClientRequirement` contains the first. The code rejects empty, broad, wrong-identifier, and arbitrary requirement expressions. Both endpoints apply public `NSXPCConnection.setCodeSigningRequirement` before activation. The client separately checks the authenticated daemon's effective UID is root.

## Installed no-mutation qualification

A user-writable app in `~/Applications` is not a root execution trust anchor. Before registering the daemon, the specifically signed app/helper must be installed through a supported, visible administrative step at a protected location with protected ancestors and runtime dependencies. The local installation script is `LocalSetup/prepare_protected_install.py`; it stages the fixed `/Library/Application Support/TernDrive/TernDrive.app` bundle for visible Installer authorization. This protected installation and an authenticated root handshake have passed on the development host. A successful signing probe alone does not satisfy this step.

The app bundles `Contents/Library/LaunchDaemons/personal.macntfs.helper.plist`. Its `BundleProgram` is relative to the app bundle: `Contents/Library/HelperTools/MacNTFSHelper`. Registration uses `SMAppService.daemon(plistName:)`. Distinguish `notRegistered`, `requiresApproval`, `enabled`, and `notFound`; `enabled` alone does not prove the helper can authenticate or create its journal. User approval occurs in the system's Login Items settings.

Qualify handshake/catalog only first. Expected results are a fresh helper/session generation, the root peer UID, and `mutationAvailable == false`. The initial installed build rejected physical plans. The updated implementation has a narrow whole-disk GPT/NTFS path subject to independently current protection, identity, right, and fixed-artifact checks. A separate explicitly invoked owned-image qualification endpoint accepts no path or physical target. The root journal uses `/Library/Application Support/MacNTFS/Journal/operations.sqlite`, root ownership, restrictive permissions, no-follow directory traversal, SQLite transactions, full synchronization, and no stored authorization forms.

Do not uninstall or unregister a daemon with active operations or dependent mounts. The SDK documents that `SMAppService.unregister` kills the daemon. The app first requests authenticated maintenance admission, which freezes new work only after the helper confirms quiescence, then calls the asynchronous public unregister API. An active qualification or disk operation refuses this request. Never replace running provider dependencies. The helper has no root file-copy or arbitrary-command endpoint.

Positive product-specific Authorization Services rights, timeout/renewal behavior, installed negative peer tests, protected installation checks, and safe update/removal remain separate acceptance tests. A root handshake does not authorize an erase, and no physical media is authorized by this setup document.

The first positive authorization smoke diagnosed an SDK distinction: `.preAuthorize` can return success for rights it cannot preauthorize. The updated client demands actual authorization; the helper verifies the product’s explicit 180-second nonshared authenticated-administrator rule and rejects broader definitions. The installed positive check must pass before any format admission. The updated signed helper advertises only its narrow fresh GPT/NTFS operation; this is not evidence of full provider qualification.

The updated installed helper subsequently accepted that scoped right for its self-created image, completed GPT/NTFS formatting and clean inspection, then reported a failed writable mount. The failure remained owned by the helper; it was not reported as a physical-disk success. See [the helper evidence](../../docs/evidence/helper.md) for the exact limited result and reviewed fixture recovery.

## ServiceManagement updates on this host

On this macOS build, replacing the installed helper left a stale BTM/launch constraint even though `SMAppService.status` reported enabled. The unchanged new binary launched successfully after supported unregistration and re-registration against its newly approved record. Certificate and entitlement changes were unnecessary. Do not treat an `amfid` warning or the Login Items toggle alone as readiness evidence; require the authenticated root handshake.

New helper builds declare `MacNTFSStartupReceiptVersion = 1` in their secured embedded Info.plist. Before any XPC admission, they write and synchronize the root-owned `/Library/Application Support/TernDrive/helper-startup.json` containing only schema, exact helper SHA-256, and startup epoch. Normal authenticated maintenance freezes admission and proves no owned work before removing that receipt. A client can recover a pre-main registration failure only after validating the signed receipt contract, protected installed helper bytes, absent or different-build receipt, launchd `EX_CONFIG` with no PID, and absence of provider workers. An operational helper's matching receipt prevents this fallback. Receipt creation/removal still requires installed runtime qualification; compilation is not that proof.

These receipt and process checks are observations, not an atomic inhibition of launchd demand launch. The fallback is confined to an independently confirmed stable pre-main launch-constraint failure such as the observed stale registration. It must not become automatic recovery for a generally unreachable helper; a future general recovery flow needs an admission barrier spanning the unregister request.

The two older never-started builds and one observed failed self-created fixture have separately bounded recovery checks. They are not general alternatives to maintenance admission and accept no disk path, executable, or arbitrary job identifier.

Installed version 3 passed startup receipt publication and explicitly observed stale-registration recovery on 26 September at 22:03 UTC. Its receipt matched the installed helper's SHA-256 and fresh epoch. Ordinary quiescent receipt removal is still a separate runtime check.

The same installed version then passed the complete helper-created image workflow: GPT/NTFS formatting and clean inspection, descriptor delegation to the authenticated user, writable mount, normal unmount, worker exit, descriptor eject, and cleanup. The exact result and artifact identities are in [helper evidence](../../docs/evidence/helper.md). This establishes that bounded path on this host, not broad existing-volume NTFS or Windows interoperability qualification.
