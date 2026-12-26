---
name: terndrive-release-packaging
description: Build, sign, verify, and publish TernDrive release artifacts including the protected .pkg installer, styled .dmg disk image, Homebrew Cask (Casks/terndrive.rb), and Sparkle EdDSA update stream (appcast.xml). Use when working on packaging, installers, Homebrew distribution, or auto-updates.
---

# TernDrive Release Packaging, Homebrew Cask & Sparkle Update Stream

Use this skill when building, modifying, or verifying TernDrive's installation packages (`.pkg` and `.dmg`), Homebrew Cask (`Casks/terndrive.rb`), or Sparkle auto-update pipeline (`appcast.xml` and `UpdaterService.swift`).

## 1. Dual Artifact Architecture (`.pkg` + `.dmg`)

TernDrive ships two synchronized artifacts for every release (`v1.0.0`, build `N`):

1. **Protected macOS Installer Package (`TernDrive-<version>.pkg`)**:
   - Built via `LocalSetup/prepare_protected_install.py` and/or `scripts/build-pkg.sh` (`pkgbuild` + `productbuild`).
   - Installs the signed application to `/Library/Application Support/TernDrive/TernDrive.app`, creates the `/Applications/TernDrive.app` alias/link, and stages the verified privileged helper + provider payload (`/Library/Application Support/TernDrive/Providers/`).
   - Enforces preinstall quiescence checks (refuses to overwrite an active NTFS/Linux/BitLocker mount worker or running `TernDrive` process).
2. **Distributable Disk Image (`TernDrive-<version>.dmg`)**:
   - Built via `scripts/package-release.sh` using `hdiutil create -volname "TernDrive" -srcfolder ... -ov -format UDZO`.
   - Contains `TernDrive.app` (and `/Applications` symlink + optional `TernDrive-<version>.pkg` installer) for drag-and-drop or full-package installation.
   - Generates `TernDrive-<version>.sha256` with the exact lowercase SHA-256 digest of both `.dmg` and `.pkg`.

## 2. Code Signing Modes

- **Dedicated Personal Identity (Default for Protected Install)**:
  - Certificate SHA-1: `7294EFC385DC50FEABBD01A0253D99339B167F76` (`MacNTFS Personal Signing`) in `/Users/terry/Library/Keychains/MacNTFS-Personal.keychain-db`.
  - If the keychain is locked (`errSecInternalComponent`), prompt unlock via macOS SecurityAgent (`security unlock-keychain -u`) or use `--ad-hoc` for CI/unattended verification builds.
- **Ad-Hoc Mode (`--ad-hoc`)**:
  - Supported by `scripts/package-release.sh --ad-hoc` and `scripts/publish-update.sh --ad-hoc` so unattended builds and release pipeline tests never block on GUI keychain dialogs.

## 3. Sparkle Update Stream (`appcast.xml` + `UpdaterService.swift`)

1. **In-App Updater (`App/Services/UpdaterService.swift`)**:
   - Exposes `Check for Updates…` in the `TernDrive` application menu (`CommandGroup(after: .appInfo)`) and in the workspace/settings surface.
   - Reads `SUFeedURL` (`https://raw.githubusercontent.com/terry/TernDrive/main/appcast.xml`) and `SUPublicEDKey` from `Info.plist`.
2. **Feed Generation (`appcast.xml`)**:
   - Must contain valid `<item>` entries with `<sparkle:version>` matching `CURRENT_PROJECT_VERSION` (e.g., `11`), `<sparkle:shortVersionString>` matching `MARKETING_VERSION` (e.g., `1.0.0`), `<enclosure url="..." length="..." type="application/octet-stream" sparkle:edSignature="..." />`, and `<sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>`.

## 4. Homebrew Cask (`Casks/terndrive.rb`)

- Version format: `version "<MARKETING_VERSION>,<CURRENT_PROJECT_VERSION>"` (e.g., `version "1.0.0,11"`).
- `sha256` must match the exact SHA-256 of `TernDrive-<MARKETING_VERSION>.dmg`.
- Includes `livecheck` against `appcast.xml`, `depends_on macos: ">= :tahoe"`, `app "TernDrive.app"`, and complete `uninstall` + `zap` stanzas covering `personal.macntfs.helper` and `~/Library/*/personal.macntfs.app`.

## 5. Single-Command Update Publishing (`scripts/publish-update.sh`)

Whenever bumping a build or posting an update:
1. Update `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `Configuration/Base.xcconfig`.
2. Run `scripts/publish-update.sh` to:
   - Build `TernDrive.app` and `MacNTFSPrivilegedHelper`.
   - Package `TernDrive-<version>.pkg` and `TernDrive-<version>.dmg`.
   - Compute file byte lengths, SHA-256 digests, and EdDSA signatures.
   - Automatically rewrite `appcast.xml`, `Casks/terndrive.rb`, and `.local/build-identity-build-<N>.json`.
   - Print or execute the `gh release create v<version>` command to upload the artifacts to GitHub Releases.
