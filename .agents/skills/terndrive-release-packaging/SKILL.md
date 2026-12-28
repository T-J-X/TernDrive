---
name: terndrive-release-packaging
description: Review TernDrive's personal installer, package and disk image, Homebrew Cask, and Sparkle-compatible update metadata.
---

# TernDrive packaging and updates

Read [the setup and validation guide](../../../docs/cloud-fixture-validation.md#personal-setup-and-local-release-preparation) and the [installation and release checklist](../../../docs/validation-plan.md#installation-and-release-checklist). Apply [helper security](../mac-ntfs-helper-security/SKILL.md) when changing protected setup.

## Safe review

From the repository root, check the Finder entry point and metadata without building, signing or installing.

```sh
./Install-TernDrive.command --help
./Install-TernDrive.command --dry-run
./Install-TernDrive.command --ad-hoc --dry-run
python3 -IB -m unittest discover -v -s Tests/Release -p test_update_contract.py
python3 -IB LocalSetup/Installer/Tests/test_packaging.py BundleMetadataTests -v
python3 -IB scripts/release_preflight.py --signing-inputs
python3 -IB scripts/release_preflight.py
```

Record preflight failures as release blockers. Dry runs show plans only. Leave signing, installation and native qualification to a separately authorized Mac session. Keep private keys with the owner.

## Protected setup and package review

- `Install-TernDrive.command` delegates through `scripts/install-local.sh` to `scripts/pkg/protected_release.py`. Preserve the ordinary user context and explicit approval in the signed installer. Ad hoc setup supports discovery only.
- New personal packages require an existing protected app for the Finder alias. A first installation needs separate review. Preserve the ownership, alias, helper and active-process checks in `LocalSetup/prepare_protected_install.py`.
- `scripts/build-pkg.sh` prepares a component PKG and a personally signed installer. The component has no independent product signature. Keep the installer bound to the reviewed app, embedded helper, package digest and receipt in `LocalSetup/Installer/build.py`.
- `scripts/package-release.sh` adds a verified DMG containing the app and signed installer, plus a SHA-256 manifest covering the DMG and PKG. Preserve prior candidates and receipts. For retries, compare against independently retained digests.

## Update metadata

- Match version, build, architecture and minimum macOS to `Configuration/Base.xcconfig`. Check the feed URL and public key against `Configuration/App-Info.plist` and the built app. Confirm the intended distribution owner before changing URLs. Keep both automatic update flags off. Without the owner’s public key, the release channel stays disabled. The parser checks signature encoding only. Use CryptoKit to verify the final bytes on a Mac.
- `scripts/publish-update.sh` delegates local preparation to `scripts/pkg/prepare_update.py`. It requires personal signing and a local Sparkle signer, then verifies the DMG signature with `scripts/verify-update.swift`. Review `appcast.xml` and `Casks/terndrive.rb` against the same DMG. Keep protected installation management out of the Cask.
- Advance version and build together. Use an independently recorded DMG digest for a retry. Inspect retained artifacts and config, feed and Cask together after interruption. Keep metadata recovery separate from installed app and helper rollback.
- Compare the ZIP with the signed wrapper inventory, then verify the actual extracted signature, launcher permissions and bound package on an authorized Mac.
- The script never uploads a release. `App/Composition/UpdateManager.swift` provides an advisory check and opens the configured release page. It never installs an update.
