#!/usr/bin/env python3
"""Prepare complete personal mount-provider payloads; never install, mount, or register."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess

REPO = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
OUTPUT = REPO / '.local/MountProviders/protected-existing-local1'
MANIFEST = OUTPUT.with_name(OUTPUT.name + '-manifest.json')
CERTIFICATE = '7294EFC385DC50FEABBD01A0253D99339B167F76'
KEYCHAIN = '/Users/terry/Library/Keychains/MacNTFS-Personal.keychain-db'
DESTINATIONS = {
    'tools/boot/bin/7zz': 'boot-media-local1/bin/7zz',
    'tools/boot/bin/wimlib-imagex': 'boot-media-local1/bin/wimlib-imagex',
    'tools/boot/lib/libwim.15.dylib': 'boot-media-local1/lib/libwim.15.dylib',
    'tools/boot/licenses/7zip.txt': 'boot-media-local1/licenses/7zip.txt',
    'tools/boot/licenses/wimlib-COPYING': 'boot-media-local1/licenses/wimlib-COPYING',
    'tools/boot/licenses/wimlib-COPYING.GPLv3': 'boot-media-local1/licenses/wimlib-COPYING.GPLv3',
    'tools/boot/licenses/wimlib-COPYING.LGPL': 'boot-media-local1/licenses/wimlib-COPYING.LGPL',
    'tools/recovery/bin/terndrive-photorec': 'photorec-local1/bin/terndrive-photorec',
    'bitlocker/bin/terndrive-bitlocker-ro': 'bitlocker-ro-local1/bin/terndrive-bitlocker-ro',
    'bitlocker/resources/NTFS.icns': 'bitlocker-ro-local1/resources/NTFS.icns',
    'bitlocker/lib/libfuse.2.dylib': 'bitlocker-ro-local1/lib/libfuse.2.dylib',
    'bitlocker/libexec/bitlocker-worker-launcher': 'bitlocker-ro-local1/libexec/bitlocker-worker-launcher',
    'tools/health/bin/terndrive-health-readonly': 'drive-health-7.5-local1/bin/terndrive-health-readonly',
    'ntfs/bin/ntfs-3g': 'NTFS/2026.9.18-existing1/bin/ntfs-3g',
    'ntfs/lib/libfuse.2.dylib': 'NTFS/2026.9.18-existing1/lib/libfuse.2.dylib',
    'ntfs/libexec/ntfs-existing-launcher': 'NTFS/2026.9.18-existing1/libexec/ntfs-existing-launcher',
    'linux/ext/bin/terndrive-ext-ro': 'linux-ro-local1/ext/bin/terndrive-ext-ro',
    'linux/ext/lib/libfuse.2.dylib': 'linux-ro-local1/ext/lib/libfuse.2.dylib',
    'linux/btrfs/bin/terndrive-btrfs-ro': 'linux-ro-local1/btrfs/bin/terndrive-btrfs-ro',
    'linux/btrfs/lib/libfuse3.4.dylib': 'linux-ro-local1/btrfs/lib/libfuse3.4.dylib',
    'linux/libexec/linux-worker-launcher': 'linux-ro-local1/libexec/linux-worker-launcher',
    'linux/ext/resources/EXT2.icns': 'linux-ro-local1/ext/resources/EXT2.icns',
    'linux/ext/resources/EXT3.icns': 'linux-ro-local1/ext/resources/EXT3.icns',
    'linux/ext/resources/EXT4.icns': 'linux-ro-local1/ext/resources/EXT4.icns',
    'linux/btrfs/resources/BTRFS.icns': 'linux-ro-local1/btrfs/resources/BTRFS.icns',
}
LICENSE_RESOURCES = frozenset({
    'tools/boot/licenses/7zip.txt',
    'tools/boot/licenses/wimlib-COPYING',
    'tools/boot/licenses/wimlib-COPYING.GPLv3',
    'tools/boot/licenses/wimlib-COPYING.LGPL',
})
PROTECTED = '/Library/Application Support/TernDrive/Providers/'


def sha(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def run(arguments):
    return subprocess.run(arguments, check=True, text=True, capture_output=True,
                          env={'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'LC_ALL': 'C'}).stdout


def code_directory_flags(path):
    result = subprocess.run(['/usr/bin/codesign', '--display', '--verbose=4', str(path)],
                            check=True, text=True, capture_output=True, timeout=30,
                            env={'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'LC_ALL': 'C'})
    details = result.stdout + result.stderr
    matches = re.findall(r'\bflags=0x([0-9a-fA-F]+)\(', details)
    if len(details) > 16_384 or len(matches) != 1:
        raise SystemExit('Cannot establish exact provider signing flags')
    return int(matches[0], 16)


def input_file(relative, expected):
    path = REPO / relative
    if Path(relative).is_absolute() or '..' in Path(relative).parts or path.resolve() != path:
        raise SystemExit('Reviewed input is not an exact repository-owned regular file')
    value = path.stat(follow_symlinks=False)
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
            or value.st_mode & (stat.S_ISUID | stat.S_ISGID) or sha(path) != expected):
        raise SystemExit('Reviewed input bytes or ownership changed: ' + relative)
    return path


def reviewed_inputs():
    path = HERE / 'reviewed-inputs.json'
    value = json.loads(path.read_bytes())
    if value.get('schema') != 1 or set(value['artifacts']) != set(DESTINATIONS):
        raise SystemExit('Reviewed provider inputs are incomplete')
    if value.get('readyForSigning') is not True or value.get('blockers'):
        raise SystemExit('Provider qualification is still pending; preserve the reviewed candidate inventory')
    for entry in value['artifacts'].values():
        if type(entry.get('sign')) is not bool:
            raise SystemExit('Every reviewed artifact needs an explicit signing policy')
        input_file(entry['source'], entry['sha256'])
    if not value.get('evidence'):
        raise SystemExit('Provider qualification evidence is required')
    for entry in value['evidence']:
        input_file(entry['path'], entry['sha256'])
    return value, sha(path)


def validate_payload(certificate=CERTIFICATE):
    """Used by the complete installer; the helper separately pins these exact signed bytes."""
    inputs, inputs_hash = reviewed_inputs()
    if MANIFEST.is_symlink():
        raise SystemExit('Mount provider manifest is a symlink')
    manifest = json.loads(MANIFEST.read_bytes())
    if (manifest.get('schema') != 1 or manifest.get('certificate') != certificate
            or manifest.get('reviewedInputsSHA256') != inputs_hash
            or set(manifest['artifacts']) != set(DESTINATIONS)):
        raise SystemExit('Mount provider manifest does not match reviewed inputs')
    entries = [OUTPUT, *OUTPUT.rglob('*')]
    if any(p.is_symlink() or not (p.is_dir() or p.is_file()) for p in entries):
        raise SystemExit('Unexpected item in provider payload')
    if {str(p.relative_to(OUTPUT)) for p in entries if p.is_file()} != set(DESTINATIONS):
        raise SystemExit('Unexpected provider artifact set')
    for relative, entry in manifest['artifacts'].items():
        path = OUTPUT / relative
        icon = relative.endswith('.icns')
        resource = relative in LICENSE_RESOURCES
        nonexecutable = icon or resource
        if (entry['destination'] != PROTECTED + DESTINATIONS[relative]
                or entry['kind'] != ('volumeIcon' if icon else 'resource' if resource else 'executable')
                or type(entry['personalSignature']) is not bool
                or entry['personalSignature'] != inputs['artifacts'][relative]['sign']
                or sha(path) != entry['sha256'] or stat.S_IMODE(path.stat().st_mode) != (0o644 if nonexecutable else 0o755)):
            raise SystemExit('Mount provider artifact changed')
        if resource:
            if (not 0 < path.stat().st_size <= 131_072 or entry['personalSignature']
                    or entry['sha256'] != inputs['artifacts'][relative]['sha256']):
                raise SystemExit('Invalid nonexecutable license resource')
            path.read_text(encoding='utf-8')
            continue
        if icon:
            data = path.read_bytes()
            if (not 8 <= len(data) <= 2_097_152 or data[:4] != b'icns'
                    or int.from_bytes(data[4:8], 'big') != len(data)
                    or entry['sha256'] != inputs['artifacts'][relative]['sha256'] or entry['personalSignature']):
                raise SystemExit('Invalid nonexecutable filesystem icon')
            continue
        arguments = ['/usr/bin/codesign', '--verify', '--strict']
        if entry['personalSignature']:
            arguments.append('-R=certificate leaf = H"' + certificate + '"')
        elif entry['sha256'] != inputs['artifacts'][relative]['sha256']:
            raise SystemExit('Preserved provider dependency changed')
        run(arguments + [str(path)])
        flags = code_directory_flags(path)
        if entry.get('codeDirectoryFlags') != flags or (entry['personalSignature'] and flags != 0):
            raise SystemExit('Provider signing flags differ from the qualified personal preset')
    return manifest


def prepare():
    if os.getuid() == 0 or os.getuid() != os.geteuid():
        raise SystemExit('Prepare providers as the ordinary signed-in user')
    inputs, inputs_hash = reviewed_inputs()
    if OUTPUT.exists() or OUTPUT.is_symlink() or MANIFEST.exists() or MANIFEST.is_symlink():
        raise SystemExit('Preserve existing signed candidate; use a new reviewed provider revision')
    OUTPUT.mkdir(parents=True, mode=0o700)
    manifest = {'schema': 1, 'certificate': CERTIFICATE, 'reviewedInputsSHA256': inputs_hash,
                'installed': False, 'artifacts': {}}
    for relative, entry in inputs['artifacts'].items():
        source = input_file(entry['source'], entry['sha256'])
        destination = OUTPUT / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, destination)
        icon = relative.endswith('.icns')
        resource = relative in LICENSE_RESOURCES
        nonexecutable = icon or resource
        os.chmod(destination, 0o644 if nonexecutable else 0o755)
        if sha(destination) != entry['sha256']:
            raise SystemExit('Provider changed while copying')
        personal = entry['sign']
        if nonexecutable and personal:
            raise SystemExit('Icons are nonexecutable, not signing targets')
        if personal:
            # Match the tested personal provider preset. Hardened Runtime library
            # validation rejects the reviewed macFUSE dependency closure before
            # main on this host; no entitlement or dependency re-signing bypass.
            run(['/usr/bin/codesign', '--force', '--sign', CERTIFICATE, '--keychain', KEYCHAIN,
                 '--options', '0', '--timestamp=none', str(destination)])
        if not nonexecutable:
            run(['/usr/bin/codesign', '--verify', '--strict', str(destination)])
        manifest['artifacts'][relative] = {
            'destination': PROTECTED + DESTINATIONS[relative], 'sha256': sha(destination),
            'personalSignature': personal,
            'kind': 'volumeIcon' if icon else 'resource' if resource else 'executable',
            'codeDirectoryFlags': None if nonexecutable else code_directory_flags(destination),
            'dependencies': None if nonexecutable else run(['/usr/bin/otool', '-L', str(destination)]),
        }
    with MANIFEST.open('x') as stream:
        json.dump(manifest, stream, indent=2)
        stream.write('\n')
    validate_payload()
    print(json.dumps({'manifest': str(MANIFEST), 'sha256': sha(MANIFEST), 'installed': False}))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--prepare-signed', action='store_true', required=True)
    parser.parse_args()
    prepare()
