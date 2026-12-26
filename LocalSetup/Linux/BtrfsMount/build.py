#!/usr/bin/env python3
"""Build pinned upstream Btrfs reader locally; never install or open a disk."""
import argparse
import hashlib
import json
import pathlib
import shutil
import subprocess
import tarfile
import tempfile
import urllib.request

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[2]
REVISION = 'b03483b6cc0599c6a940042ff5d31434239b4874'
ICON_HASH = '073802bfce592240c6b4003db44f54ad5fe7431560427de425796c3cc03a5d52'
FUSE_HASH = '7b3825d48db500917e3e0bf0f8f600b336482d8ca0e376887e63d32b0becd18a'
ARCHIVE_HASH = '48ffc3c1758589e1779bc6ce802e43833e1f62dcece4955be58cc94e4a1cad4f'

def digest(path):
    return hashlib.file_digest(path.open('rb'), 'sha256').hexdigest()

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build', action='store_true', required=True)
    args = parser.parse_args()
    cache = REPO / '.local/LinuxProviders'
    cache.mkdir(parents=True, exist_ok=True)
    archive = cache / f'btrfs-fuse-{REVISION}.tar.gz'
    if not archive.exists():
        with urllib.request.urlopen(f'https://codeload.github.com/adam900710/btrfs-fuse/tar.gz/{REVISION}') as r:
            data = r.read(16 * 1024 * 1024)
        if hashlib.sha256(data).hexdigest() != ARCHIVE_HASH:
            raise SystemExit('upstream archive hash mismatch')
        archive.write_bytes(data)
    if digest(archive) != ARCHIVE_HASH:
        raise SystemExit('upstream archive hash mismatch')
    build = pathlib.Path(tempfile.mkdtemp(prefix='btrfs-mount-build-', dir=cache))
    source = build / 'source'
    source.mkdir()
    with tarfile.open(archive) as tar:
        for member in tar.getmembers():
            parts = pathlib.PurePosixPath(member.name).parts
            if not parts or any(p in ('..', '') for p in parts):
                raise SystemExit('unsafe archive path')
            if len(parts) == 1:
                continue
            out = source.joinpath(*parts[1:])
            if member.isdir():
                out.mkdir(parents=True, exist_ok=True)
            elif member.isfile():
                out.parent.mkdir(parents=True, exist_ok=True)
                out.write_bytes(tar.extractfile(member).read())
            else:
                raise SystemExit('unsupported archive member')
    subprocess.run(['/usr/bin/patch', '-p1', '-i', str(HERE / 'darwin-readonly.patch')], cwd=source, check=True, stdout=subprocess.DEVNULL)
    # Fixed local overlays are copied so the complete compiled source is retained.
    for name in ('main.c', 'darwin.h', 'source.c', 'tree-check.c', 'volume-icon.h'):
        shutil.copyfile(HERE / name, source / ('terndrive-' + name if name == 'main.c' else name))
    files = ['terndrive-main.c', 'source.c', 'tree-check.c', 'accessors.c', 'hash.c',
             'messages.c', 'metadata.c', 'super.c', 'volumes.c', 'inode.c', 'data.c',
             'libs/crc32c.c', 'libs/rbtree.c', 'libs/raid56.c', 'libs/tables.c']
    (build / 'bin').mkdir()
    (build / 'lib').mkdir()
    (build / 'resources').mkdir()
    icon = REPO / 'LocalSetup/FilesystemIcons/Linux/BTRFS.icns'
    if digest(icon) != ICON_HASH:
        raise SystemExit('Btrfs volume icon bytes changed')
    shutil.copyfile(icon, build / 'resources/BTRFS.icns')
    (build / 'resources/BTRFS.icns').chmod(0o644)
    fuse_source = pathlib.Path('/usr/local/lib/libfuse3.4.dylib')
    if digest(fuse_source) != FUSE_HASH:
        raise SystemExit('unqualified macFUSE3 bytes')
    fuse_copy = build / 'lib/libfuse3.4.dylib'
    shutil.copyfile(fuse_source, fuse_copy)
    fuse_copy.chmod(0o755)
    if digest(fuse_copy) != FUSE_HASH:
        raise SystemExit('copied macFUSE3 bytes changed')
    output = build / 'bin/terndrive-btrfs-ro'
    fuse_headers = {str(p): digest(p) for p in sorted(pathlib.Path('/usr/local/include/fuse3').glob('*.h'))}
    command = ['/usr/bin/xcrun', 'clang', '-O2', '-g', '-D_FILE_OFFSET_BITS=64',
               '-I', str(source), '-I', '/usr/local/include/fuse3']
    command += [str(source / x) for x in files]
    command += ['-L', '/usr/local/lib', '-lfuse3', '-o', str(output)]
    subprocess.run(command, check=True)
    if fuse_headers != {str(p): digest(p) for p in sorted(pathlib.Path('/usr/local/include/fuse3').glob('*.h'))}:
        raise SystemExit('macFUSE header inputs changed during compilation')
    subprocess.run(['/usr/bin/install_name_tool', '-change', '/usr/local/lib/libfuse3.4.dylib',
                    '@executable_path/../lib/libfuse3.4.dylib', str(output)], check=True)
    # Test candidate only; dedicated personal signing occurs before deployment.
    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', '--timestamp=none', str(output)],
                   check=True, capture_output=True)
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', str(output)], check=True)
    regression_results = {}
    tests = REPO / 'Tests/ProviderQualification/Linux'
    for name, extras in [('read_error', ['messages.c']), ('tree_type', ['tree-check.c'])]:
        test_source = tests / ('btrfs_mount_' + name + '_test.c')
        test_binary = build / ('btrfs-' + name + '-regression')
        subprocess.run(['/usr/bin/xcrun', 'clang', '-O2', '-I', str(source), str(test_source)] +
                       [str(source / extra) for extra in extras] + ['-o', str(test_binary)], check=True)
        regression_results[name] = {'sourceSHA256': digest(test_source),
                                   'output': subprocess.check_output([str(test_binary)], text=True).strip()}
    record = {'schema': 1, 'revision': REVISION, 'archiveSHA256': ARCHIVE_HASH,
              'provider': str(output), 'providerSHA256': digest(output),
              'patchSHA256': digest(HERE / 'darwin-readonly.patch'),
              'macFUSEHeaderSHA256': fuse_headers,
              'volumeIconSHA256': digest(build / 'resources/BTRFS.icns'),
              'sourceHashes': {str(p.relative_to(source)): digest(p) for p in sorted(source.rglob('*')) if p.is_file()},
              'compileCommand': command,
              'dependencies': subprocess.check_output(['/usr/bin/otool', '-L', str(output)], text=True),
              'macFUSE3SHA256': digest(fuse_copy),
              'macFUSE3Path': str(fuse_copy),
              'signing': 'ad-hoc local qualification candidate',
              'regressions': regression_results,
              'installed': False}
    (build / 'build-record.json').write_text(json.dumps(record, indent=2) + '\n')
    print(json.dumps({'build': str(build), 'provider': str(output), 'sha256': record['providerSHA256']}))

if __name__ == '__main__':
    main()
