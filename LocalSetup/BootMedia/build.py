#!/usr/bin/env python3
"""Stage exact user-context boot-media tools. Never installs or touches media."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
CACHE = ROOT / '.local/BootMedia'
SEVEN_URL = 'https://www.7-zip.org/a/7z2501-mac.tar.xz'
SEVEN_ARCHIVE = '26aa75bc262bb10bf0805617b95569c3035c2c590a99f7db55c7e9607b2685e0'
SEVEN_BINARY = '5c2fd36f00a66f7787dcf1badd977d44a02b50063fe5678e1f19ff64797432ed'
WIM = Path('/opt/homebrew/Cellar/wimlib/1.14.5_2/bin/wimlib-imagex')
WIM_SHA = '25e55e8b58a324ec94b4b9dfe94e4315c349c1a02d71214007e9eb45fb95f4f8'
LIB = Path('/opt/homebrew/Cellar/wimlib/1.14.5_2/lib/libwim.15.dylib')
LIB_SHA = 'd61d9c222334a66cea693c274d798a8c0258a3da8153280273ebdddd8e61de2c'


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def check(path, expected):
    if sha(path) != expected:
        raise SystemExit(f'Pinned artifact changed: {path}')


def run(*args):
    return subprocess.run(args, check=True, text=True, capture_output=True).stdout


def main():
    CACHE.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(CACHE).free < 8 * 1024**3 + 64 * 1024**2:
        raise SystemExit('Preserve the 8 GiB free-space reserve.')
    archive = CACHE / '7z2501-mac.tar.xz'
    if not archive.exists():
        with urllib.request.urlopen(SEVEN_URL, timeout=45) as response:
            data = response.read(16 * 1024**2 + 1)
        if len(data) > 16 * 1024**2:
            raise SystemExit('Unexpected download size')
        archive.write_bytes(data)
    check(archive, SEVEN_ARCHIVE)
    check(WIM, WIM_SHA)
    check(LIB, LIB_SHA)
    stage = Path(tempfile.mkdtemp(prefix='candidate-', dir=CACHE))
    for name in ('bin', 'lib', 'licenses'):
        (stage / name).mkdir()
    with tarfile.open(archive) as source:
        for name, destination in [('7zz', 'bin/7zz'), ('License.txt', 'licenses/7zip.txt')]:
            member = source.getmember(name)
            if not member.isfile() or member.size > 32 * 1024**2:
                raise SystemExit('Unexpected archive member')
            (stage / destination).write_bytes(source.extractfile(member).read())
    (stage / 'bin/7zz').chmod(0o755)
    check(stage / 'bin/7zz', SEVEN_BINARY)
    shutil.copy2(WIM, stage / 'bin/wimlib-imagex')
    shutil.copy2(LIB, stage / 'lib/libwim.15.dylib')
    for name in ('COPYING', 'COPYING.GPLv3', 'COPYING.LGPL'):
        shutil.copyfile(WIM.parent.parent / name, stage / 'licenses' / ('wimlib-' + name))
    check(stage / 'bin/wimlib-imagex', WIM_SHA)
    check(stage / 'lib/libwim.15.dylib', LIB_SHA)
    run('/usr/bin/install_name_tool', '-change', str(LIB), '@executable_path/../lib/libwim.15.dylib', str(stage / 'bin/wimlib-imagex'))
    run('/usr/bin/install_name_tool', '-id', '@rpath/libwim.15.dylib', str(stage / 'lib/libwim.15.dylib'))
    # Relocation invalidates upstream local signatures; ad-hoc staging is not
    # production signing. The complete installer owner freezes signed hashes.
    for item in [stage / 'lib/libwim.15.dylib', stage / 'bin/wimlib-imagex']:
        run('/usr/bin/codesign', '--force', '--sign', '-', str(item))
    record = {'sevenZip': {'version': '25.01', 'url': SEVEN_URL, 'archiveSHA256': SEVEN_ARCHIVE},
              'wimlib': {'version': '1.14.5', 'sourceExecutableSHA256': WIM_SHA, 'sourceLibrarySHA256': LIB_SHA,
                         'source': 'existing local Homebrew artifact; user-context only'}, 'files': {}}
    for item in sorted((stage / 'bin').iterdir()) + sorted((stage / 'lib').iterdir()):
        deps = run('/usr/bin/otool', '-L', str(item))
        if '/opt/homebrew' in deps or '/usr/local' in deps:
            raise SystemExit('A runtime dependency still points outside the staged payload')
        record['files'][str(item.relative_to(stage))] = {'sha256': sha(item), 'dependencies': deps}
    for item in sorted((stage / 'licenses').iterdir()):
        record['files'][str(item.relative_to(stage))] = {'sha256': sha(item), 'kind': 'resource'}
    record['selfCheck'] = run(str(stage / 'bin/wimlib-imagex'), '--version').splitlines()[0]
    (stage / 'build-record.json').write_text(json.dumps(record, indent=2) + '\n')
    print(json.dumps({'stage': str(stage), 'recordSHA256': sha(stage / 'build-record.json'), 'files': record['files']}, indent=2))


if __name__ == '__main__':
    main()
