#!/usr/bin/env python3
"""Prepare a fixed-destination personal Installer package; never installs or registers it.

The signed app is placed beneath root-controlled /Library/Application Support.
The ordinary-user build directory and ~/Applications are not root trust anchors.
"""
import hashlib
import argparse
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import stat
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
DESTINATION = Path('/Library/Application Support/TernDrive/TernDrive.app')
VOLUME_ICON = {
    'path': str(DESTINATION / 'Contents/Resources/NTFS.icns'),
    'sha256': '104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd',
    'maximumBytes': 2_097_152,
}
LOCAL7_MANIFEST_SHA = 'd19ef959b1a02eac231e1856dd2022e87af717b66d5087d42da4a0d4c50d7bba'
ICON_CANDIDATE_RECORD_SHA = '07ed317901937e4c30769f9a1dd02914b79585189b933fe5312269bfbf3ac9e8'
ICON_CANDIDATE_WORKER_SHA = 'b342114f37c3b99734a6bc12644bfb4dc5730697eceb22fe8b930b70abe6e413'
ICON_PATCH_SHA = '9949aefe6577a3325b45ba983d068092e53847012671f07461669b61476adf71'
ICON_QUALIFICATION_SHA = '92137fd7a12f6f19a234a0f8d6cc406b2e188c37e52a5b2094f12415c30ba6e0'
ICON_RAW_QUALIFICATION_SHA = '26ea01d953534c5998f195904ec9218e99b53af0378b6661dce22a9bec59c0f9'
LOCAL8_LAUNCHER_SOURCE_SHA = '6fd7e11bfa112f25be5ceb10c94a0d00914ace1ae14681f06cd77f36522b975f'
LOCAL8_LABEL_HEADER_SHA = 'cd029138296f2887d539191e0f3f8d9a30c0b5dacdccc875c8375caf50a03cf1'
BOOT_MEDIA_DESTINATIONS = {
    'tools/boot/bin/7zz': 'boot-media-local1/bin/7zz',
    'tools/boot/bin/wimlib-imagex': 'boot-media-local1/bin/wimlib-imagex',
    'tools/boot/lib/libwim.15.dylib': 'boot-media-local1/lib/libwim.15.dylib',
    'tools/boot/licenses/7zip.txt': 'boot-media-local1/licenses/7zip.txt',
    'tools/boot/licenses/wimlib-COPYING': 'boot-media-local1/licenses/wimlib-COPYING',
    'tools/boot/licenses/wimlib-COPYING.GPLv3': 'boot-media-local1/licenses/wimlib-COPYING.GPLv3',
    'tools/boot/licenses/wimlib-COPYING.LGPL': 'boot-media-local1/licenses/wimlib-COPYING.LGPL',
}


def run(arguments):
    subprocess.run(arguments, check=True)


def file_sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def boot_media_manifest_sha(manifest):
    artifacts = manifest.get('artifacts')
    if not isinstance(artifacts, dict):
        raise SystemExit('Existing-volume manifest has no reviewed boot-media closure.')
    selected = {name: artifacts[name] for name in BOOT_MEDIA_DESTINATIONS if name in artifacts}
    if set(selected) != set(BOOT_MEDIA_DESTINATIONS):
        raise SystemExit('The complete signed boot-media provider closure is required.')
    for name, destination in BOOT_MEDIA_DESTINATIONS.items():
        entry = selected[name]
        expected_signature = name not in {
            'tools/boot/licenses/7zip.txt',
            'tools/boot/licenses/wimlib-COPYING',
            'tools/boot/licenses/wimlib-COPYING.GPLv3',
            'tools/boot/licenses/wimlib-COPYING.LGPL',
        }
        if (entry.get('destination') != '/Library/Application Support/TernDrive/Providers/' + destination
                or entry.get('personalSignature') is not expected_signature):
            raise SystemExit('Boot-media artifact destination or signing policy changed: ' + name)
    canonical = json.dumps(selected, sort_keys=True, separators=(',', ':')).encode()
    return hashlib.sha256(canonical).hexdigest()


def stage_existing_mount_providers(payload, certificate):
    spec = importlib.util.spec_from_file_location('terndrive_mount_payload', ROOT / 'LocalSetup/MountProviders/prepare.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    manifest = module.validate_payload(certificate)
    for relative, entry in manifest['artifacts'].items():
        source = module.OUTPUT / relative
        destination = payload / entry['destination'].lstrip('/')
        destination.parent.mkdir(parents=True, exist_ok=True)
        run(['/usr/bin/ditto', str(source), str(destination)])
        if file_sha(destination) != entry['sha256']:
            raise SystemExit('Existing-volume provider changed while staging')
    manifest_destination = payload / 'Library/Application Support/TernDrive/Providers/existing-local1-manifest.json'
    manifest_destination.write_bytes(module.MANIFEST.read_bytes())
    return file_sha(module.MANIFEST), boot_media_manifest_sha(manifest)


def validate_volume_icon(app):
    """The icon is an exact sealed app resource, never a client-selected path."""
    icon = app / 'Contents/Resources/NTFS.icns'
    info = icon.stat(follow_symlinks=False)
    if (icon.resolve() != icon or not stat.S_ISREG(info.st_mode) or info.st_mode & 0o7111 or
            not 0 < info.st_size <= VOLUME_ICON['maximumBytes'] or file_sha(icon) != VOLUME_ICON['sha256']):
        raise SystemExit('The complete signed application must contain the exact reviewed nonexecutable NTFS icon.')


def validate_volume_icon_provider(manifest):
    """Bind local8's two changed artifacts to source and the preserved local7 payload."""
    predecessor = ROOT / '.local/NTFS/protected-payload-local7-manifest.json'
    candidate = ROOT / '.build/volume-icon-candidate/candidate-t5hmtux_/build-result.json'
    proof = ROOT / 'Tests/ProviderQualification/NTFS/Evidence/2026-09-27-volume-icon.json'
    for path, expected in ((predecessor, LOCAL7_MANIFEST_SHA), (candidate, ICON_CANDIDATE_RECORD_SHA),
                           (proof, ICON_QUALIFICATION_SHA)):
        if path.is_symlink() or file_sha(path) != expected:
            raise SystemExit('Reviewed local8 source or qualification evidence changed.')
    if (manifest.get('localRevision') != 8 or
            manifest.get('kind') != 'reviewed-local-installer-input-not-client-assertion' or
            manifest.get('predecessorManifestSHA256') != LOCAL7_MANIFEST_SHA or
            manifest.get('fixedVolumeIcon') != VOLUME_ICON or
            manifest.get('volumeIconOptionPatchSHA256') != ICON_PATCH_SHA or
            file_sha(ROOT / 'LocalSetup/NTFS/volume-icon-option.patch') != ICON_PATCH_SHA or
            manifest.get('workerCandidateEvidenceSHA256') != ICON_CANDIDATE_RECORD_SHA or
            manifest.get('workerCandidateSHA256') != ICON_CANDIDATE_WORKER_SHA or
            manifest.get('workerCandidateSource') != json.loads(candidate.read_bytes()) or
            manifest.get('volumeIconQualificationSHA256') != ICON_QUALIFICATION_SHA or
            manifest.get('volumeIconRawQualificationSHA256') != ICON_RAW_QUALIFICATION_SHA or
            manifest.get('launcherSourceSHA256') != LOCAL8_LAUNCHER_SOURCE_SHA or
            file_sha(ROOT / 'LocalSetup/NTFS/Launcher/ntfs-worker-launcher.c') != LOCAL8_LAUNCHER_SOURCE_SHA or
            manifest.get('launcherLabelHeaderSHA256') != LOCAL8_LABEL_HEADER_SHA or
            file_sha(ROOT / 'LocalSetup/NTFS/Launcher/ntfs-mount-label.h') != LOCAL8_LABEL_HEADER_SHA):
        raise SystemExit('Unexpected local8 icon, source, signing or qualification contract.')
    old = {item['relativePath']: item for item in json.loads(predecessor.read_bytes())['artifacts']}
    current = {item['relativePath']: item for item in manifest['artifacts']}
    for name in ('sbin/mkntfs', 'bin/ntfsinfo', 'lib/libfuse.2.dylib'):
        if current.get(name) != old[name]:
            raise SystemExit('Local8 must preserve the exact signed formatter, inspector and libfuse artifacts.')


def validate_candidate_info(info, helper_requirement):
    """Check the signed candidate before creating any package staging output."""
    if not isinstance(info, dict) or info.get('LSMinimumSystemVersion') != '27.0':
        raise SystemExit('The application must declare LSMinimumSystemVersion 27.0.')
    if info.get('MacNTFSHelperRequirement') != helper_requirement:
        raise SystemExit('The application must embed the exact helper requirement.')
    version, build = info.get('CFBundleShortVersionString'), info.get('CFBundleVersion')
    if (not isinstance(version, str) or not re.fullmatch(r'[0-9]{1,10}(?:\.[0-9]{1,10}){0,2}', version)
            or not isinstance(build, str) or not re.fullmatch(r'[0-9]{1,10}', build)):
        raise SystemExit('Unexpected package version.')
    return version, build


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--with-ntfs', action='store_true', help='Include the exact locally reviewed NTFS provider payload')
    parser.add_argument('--with-existing-mounts', action='store_true', help='Include the reviewed NTFS and Linux existing-volume providers')
    parser.add_argument('--with-boot-media', action='store_true', help='Require and bind the complete signed boot-media-local1 provider closure')
    parser.add_argument('--ntfs-revision', choices=['initial', 'local2', 'local6', 'local7', 'local8'], default='local7')
    parser.add_argument('--app', type=Path,
                        default=ROOT / '.build/xcode/Build/Products/Debug/TernDrive.app',
                        help='Complete signed candidate built in its own directory')
    parser.add_argument('--output-dir', type=Path, default=ROOT / '.local/installation',
                        help='Output directory for the prepared package and receipt')
    options = parser.parse_args()
    if options.with_existing_mounts and (not options.with_ntfs or options.ntfs_revision != 'local8'):
        raise SystemExit('Existing-volume installation requires the complete local8 app/provider payload and volume icon')
    if options.with_boot_media and not options.with_existing_mounts:
        raise SystemExit('Boot-media provider staging is part of the complete reviewed existing-provider payload')
    if os.geteuid() == 0:
        raise SystemExit('Prepare this personal package as the signed-in user.')
    identity = json.loads((ROOT / '.local/helper-signing/identity.json').read_text())
    fingerprint = identity['certificate_sha1']
    if not re.fullmatch('[0-9A-F]{40}', fingerprint):
        raise SystemExit('Unexpected certificate fingerprint.')
    app = options.app.resolve()
    requirement = f'identifier "personal.macntfs.app" and certificate leaf = H"{fingerprint}"'
    helper_requirement = f'identifier "personal.macntfs.helper" and certificate leaf = H"{fingerprint}"'
    run(['/usr/bin/codesign', '--verify', '--deep', '--strict', '-R=' + requirement, str(app)])
    if options.with_ntfs and options.ntfs_revision == 'local8':
        validate_volume_icon(app)
    helper = app / 'Contents/Library/HelperTools/MacNTFSHelper'
    run(['/usr/bin/codesign', '--verify', '--strict', '-R=' + helper_requirement, str(helper)])
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    version, build = validate_candidate_info(info, helper_requirement)
    output = options.output_dir.resolve()
    output.mkdir(parents=True, exist_ok=True, mode=0o700)
    existing_alias_sha256 = ''
    existing_alias = Path('/Applications/TernDrive.app')
    if existing_alias.exists() or existing_alias.is_symlink():
        alias_stat = existing_alias.lstat()
        if existing_alias.is_symlink() or not existing_alias.is_file() or alias_stat.st_uid != 0 or alias_stat.st_mode & 0o022:
            raise SystemExit('Unrecognized Applications entry; preserve it rather than replacing it.')
        check_alias = '''import Foundation
let u = URL(fileURLWithPath: "/Applications/TernDrive.app")
guard try u.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile == true,
      try URL(resolvingAliasFileAt: u, options: [.withoutUI, .withoutMounting]).path == "/Library/Application Support/TernDrive/TernDrive.app" else { fatalError("Unrecognized Applications alias") }
'''
        run(['/usr/bin/xcrun', 'swift', '-e', check_alias])
        existing_alias_sha256 = hashlib.sha256(existing_alias.read_bytes()).hexdigest()
    package = output / f'TernDrive-{version}-build-{build}.pkg'
    if package.exists():
        raise SystemExit('Preserve the existing installer. Increment the build before preparing another candidate.')
    versioned_receipt = output / f'package-build-{build}.json'
    if versioned_receipt.exists() or versioned_receipt.is_symlink():
        raise SystemExit('Preserve the existing versioned package receipt.')
    with tempfile.TemporaryDirectory(prefix='staging-', dir=output) as staging:
        stage = Path(staging)
        payload = stage / 'payload'
        staged_app = payload / str(DESTINATION).lstrip('/')
        staged_app.parent.mkdir(parents=True)
        run(['/usr/bin/ditto', str(app), str(staged_app)])
        applications_alias = payload / 'Applications/TernDrive.app'
        applications_alias.parent.mkdir(parents=True)
        run(['/usr/bin/xcrun', 'swift', str(ROOT / 'LocalSetup/prepare_app_alias.swift'), str(applications_alias)])
        provider_manifest_sha256 = None
        if options.with_ntfs:
            suffix = '' if options.ntfs_revision == 'initial' else '-' + options.ntfs_revision
            provider_source = ROOT / ('.local/NTFS/protected-payload' + suffix)
            manifest_source = ROOT / ('.local/NTFS/protected-payload' + suffix + '-manifest.json')
            if manifest_source.is_symlink():
                raise SystemExit('Provider manifest must not be a symbolic link.')
            manifest_bytes = manifest_source.read_bytes()
            manifest = json.loads(manifest_bytes)
            fixed_provider = '/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18' + suffix
            expected = {'bin/ntfs-3g', 'sbin/mkntfs', 'bin/ntfsinfo',
                        'lib/libfuse.2.dylib', 'libexec/ntfs-worker-launcher'}
            if (manifest.get('destination') != fixed_provider or
                manifest.get('signingIdentitySHA1') != fingerprint or
                {item['relativePath'] for item in manifest['artifacts']} != expected or
                len(manifest['artifacts']) != len(expected)):
                raise SystemExit('Unexpected provider identity, paths, or artifact set.')
            if options.ntfs_revision == 'local8':
                validate_volume_icon_provider(manifest)
                validate_volume_icon(staged_app)
            observed_files = {str(path.relative_to(provider_source)) for path in provider_source.rglob('*') if path.is_file()}
            if observed_files != expected or any(path.is_symlink() for path in [provider_source, *provider_source.rglob('*')]):
                raise SystemExit('Unexpected file or symbolic link in provider payload.')
            provider_destination = payload / fixed_provider.lstrip('/')
            for artifact in manifest['artifacts']:
                source = provider_source / artifact['relativePath']
                if hashlib.sha256(source.read_bytes()).hexdigest() != artifact['sha256']:
                    raise SystemExit('Provider changed after the reviewed manifest was created.')
                run(['/usr/bin/codesign', '--verify', '--strict',
                     '-R=certificate leaf = H"' + fingerprint + '"', str(source)])
                destination = provider_destination / artifact['relativePath']
                destination.parent.mkdir(parents=True, exist_ok=True)
                run(['/usr/bin/ditto', str(source), str(destination)])
                if hashlib.sha256(destination.read_bytes()).hexdigest() != artifact['sha256']:
                    raise SystemExit('Provider changed while staging the installation.')
            (provider_destination / 'manifest.json').write_bytes(manifest_bytes)
            provider_manifest_sha256 = hashlib.sha256(manifest_bytes).hexdigest()
        existing_mount_manifest_sha256 = None
        boot_media_manifest_sha256 = None
        if options.with_existing_mounts:
            existing_mount_manifest_sha256, boot_media_manifest_sha256 = stage_existing_mount_providers(payload, fingerprint)
        run(['/bin/chmod', '-RN', str(payload)])
        # No payload symlinks, special files, or writable code can enter this first layout.
        for path in [payload, *payload.rglob('*')]:
            if path.is_symlink() or not (path.is_file() or path.is_dir()):
                raise SystemExit('Unsupported payload item: ' + str(path))
            os.chmod(path, 0o755 if path.is_dir() or os.access(path, os.X_OK) else 0o644)
        run(['/usr/bin/codesign', '--verify', '--deep', '--strict', '-R=' + requirement, str(staged_app)])
        if options.with_ntfs and options.ntfs_revision == 'local8':
            validate_volume_icon(staged_app)
        scripts = stage / 'scripts'
        scripts.mkdir()
        # All paths and the signing requirement are fixed by this reviewed local build.
        # An installed/running daemon must be quiesced through its lifecycle before an update.
        preinstall = scripts / 'preinstall'
        protected_parents = ['/Library', '/Library/Application Support', '/Library/Application Support/TernDrive']
        provider_tree = payload / 'Library/Application Support/TernDrive/Providers'
        if provider_tree.exists():
            protected_parents += ['/' + str(path.relative_to(payload))
                                  for path in [provider_tree, *sorted(provider_tree.rglob('*'))] if path.is_dir()]
        preinstall.write_text('''#!/bin/sh
set -eu
fail() { echo "TernDrive installation refused: $1" >&2; exit 1; }
for parent in ''' + ' '.join(shlex.quote(path) for path in protected_parents) + '''; do
    [ ! -L "$parent" ] || fail 'symbolic link in the protected installation path'
    if [ -e "$parent" ]; then
        [ -d "$parent" ] || fail 'installation parent is not a directory'
        [ "$(/usr/bin/stat -f '%u' "$parent")" = 0 ] || fail 'installation parent is not root-owned'
        [ "$(/bin/ls -lde "$parent" | /usr/bin/wc -l | /usr/bin/tr -d ' ')" = 1 ] || fail 'unexpected access-control list on installation parent'
        mode=$(/usr/bin/stat -f '%Lp' "$parent")
        [ $((0$mode & 022)) -eq 0 ] || fail 'installation parent is writable by another account'
    fi
done
target='/Library/Application Support/TernDrive/TernDrive.app'
[ ! -L "$target" ] || fail 'application destination is a symbolic link'
alias='/Applications/TernDrive.app'
expected_alias=''' + "'" + existing_alias_sha256 + "'" + '''
if [ -e "$alias" ] || [ -L "$alias" ]; then
    [ -n "$expected_alias" ] && [ -f "$alias" ] && [ ! -L "$alias" ] || fail 'unrecognized Applications entry'
    [ "$(/usr/bin/stat -f '%u' "$alias")" = 0 ] || fail 'Applications alias owner changed'
    [ "$(/usr/bin/shasum -a 256 "$alias" | /usr/bin/cut -d ' ' -f 1)" = "$expected_alias" ] || fail 'Applications alias changed'
fi
if /bin/launchctl print system/personal.macntfs.helper >/dev/null 2>&1; then
    fail 'registered helper must be safely unregistered before an application update'
fi
if /usr/bin/pgrep -x TernDrive >/dev/null 2>&1; then
    fail 'quit TernDrive after active operations finish, then retry installation'
fi
if /usr/bin/pgrep -f '/Library/Application Support/TernDrive/Providers/.*/bin/ntfs-3g' >/dev/null 2>&1; then
    fail 'unmount all TernDrive NTFS volumes cleanly before a provider update'
fi
if /usr/bin/pgrep -f '/Library/Application Support/TernDrive/Providers/linux-ro-local1/.*/bin/terndrive-(ext|btrfs)-ro' >/dev/null 2>&1; then
    fail 'unmount all TernDrive Linux volumes cleanly before a provider update'
fi
if /usr/bin/pgrep -f '/Library/Application Support/TernDrive/Providers/bitlocker-ro-local1/bin/terndrive-bitlocker-ro' >/dev/null 2>&1; then
    fail 'unmount all TernDrive BitLocker volumes cleanly before a provider update'
fi
if /usr/bin/pgrep -f '/Library/Application Support/TernDrive/Providers/(photorec-local1/bin/terndrive-photorec|boot-media-local1/bin/(7zz|wimlib-imagex)|drive-health-7.5-local1/bin/terndrive-health-readonly)' >/dev/null 2>&1; then
    fail 'wait for TernDrive recovery, media preparation and health inspection to finish before a provider update'
fi
if [ -e "$target" ]; then
    /usr/bin/codesign --verify --deep --strict -R=''' + "'" + requirement + "'" + ''' "$target" || fail 'existing application has a different signing identity'
fi
exit 0
''')
        os.chmod(preinstall, 0o755)
        components = stage / 'components.plist'
        with components.open('wb') as file:
            plistlib.dump([{'RootRelativeBundlePath': str(staged_app.relative_to(payload)),
                           'BundleIsRelocatable': False, 'BundleOverwriteAction': 'upgrade',
                           'BundleHasStrictIdentifier': True, 'BundleIsVersionChecked': False}], file)
        run(['/usr/bin/pkgbuild', '--root', str(payload), '--ownership', 'recommended',
             '--identifier', 'personal.macntfs.local-installation', '--version', str(info['CFBundleVersion']),
             '--component-plist', str(components), '--scripts', str(scripts), str(package)])
    evidence = {'package': str(package), 'sha256': hashlib.sha256(package.read_bytes()).hexdigest(),
                'destination': str(DESTINATION), 'certificate_sha1': fingerprint,
                'version': version, 'build': build, 'installed': False, 'service_registered': False,
                'ntfs_manifest_sha256': provider_manifest_sha256,
                'existing_mount_manifest_sha256': existing_mount_manifest_sha256,
                'boot_media_manifest_sha256': boot_media_manifest_sha256,
                'ntfs_volume_icon': VOLUME_ICON if options.with_ntfs and options.ntfs_revision == 'local8' else None,
                'note': 'Local personal package; install through macOS Installer. No driver or security-setting changes.'}
    with versioned_receipt.open('x') as receipt:
        receipt.write(json.dumps(evidence, indent=2) + '\n')
    # Keep an older generic receipt byte-for-byte intact; build N always consumes package-build-N.json.
    generic_receipt = output / 'package.json'
    if not generic_receipt.exists() and not generic_receipt.is_symlink():
        with generic_receipt.open('x') as receipt:
            receipt.write(json.dumps(evidence, indent=2) + '\n')
    print(json.dumps(evidence, indent=2))


if __name__ == '__main__':
    main()
