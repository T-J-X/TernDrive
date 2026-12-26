#!/usr/bin/env python3
"""Opt-in proof using only a newly created raw fixture and APFS destination image."""
from pathlib import Path
import argparse
from dataclasses import dataclass
import hashlib
import json
import os
import plistlib
import re
import shutil
import stat
import struct
import subprocess
import tempfile
import uuid
import zlib

ROOT = Path(__file__).resolve().parents[2]
SIGNED_MANIFEST = Path('.local/MountProviders/protected-existing-local1-manifest.json')
SIGNED_PAYLOAD = Path('.local/MountProviders/protected-existing-local1')
REVIEWED_INPUTS = Path('LocalSetup/MountProviders/reviewed-inputs.json')
SIGNED_MANIFEST_SHA256 = 'aa0a6e55219522116484a4ac631291bbbb6f6591dfc9789173a3e2fb31d4397c'
REVIEWED_INPUTS_SHA256 = '9e6c1007cea6559ce60c9fb57688fdbb35cba0a17edd192cebf0cf4eb9b4e313'
PERSONAL_CERTIFICATE = '7294EFC385DC50FEABBD01A0253D99339B167F76'
SIGNED_WORKER = 'tools/recovery/bin/terndrive-photorec'
SIGNED_ENV = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'LC_ALL': 'C', 'HOME': '/var/empty'}


@dataclass(frozen=True)
class SignedFile:
    path: Path
    sha256: str
    identity: tuple
    ancestors: tuple


def _identity(value):
    return (value.st_dev, value.st_ino, value.st_mode, value.st_uid, value.st_gid,
            value.st_nlink, value.st_size, value.st_mtime_ns, value.st_ctime_ns)


def _open_signed_directory(path):
    path.relative_to(ROOT)
    if not path.is_absolute() or '..' in path.parts:
        raise ValueError('Signed input must be a fixed repository path')
    directory = os.open('/', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    ancestors = []
    current = Path('/')
    try:
        for component in path.parts[1:]:
            child = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC,
                            dir_fd=directory)
            os.close(directory)
            directory = child
            current /= component
            value = os.fstat(directory)
            if current == ROOT or ROOT in current.parents:
                if value.st_uid != os.getuid() or value.st_mode & 0o022:
                    raise ValueError('Signed input ancestor ownership or permissions changed')
            ancestors.append((str(current), value.st_dev, value.st_ino, value.st_uid, value.st_gid, value.st_mode))
        return directory, tuple(ancestors)
    except BaseException:
        os.close(directory)
        raise


def _read_signed_file(path):
    directory, ancestors = _open_signed_directory(path.parent)
    try:
        descriptor = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK,
                             dir_fd=directory)
        try:
            before = os.fstat(descriptor)
            if (not stat.S_ISREG(before.st_mode) or before.st_uid != os.getuid()
                    or before.st_nlink != 1 or stat.S_IMODE(before.st_mode) not in (0o644, 0o755)
                    or not 0 < before.st_size <= 64 * 1024**2):
                raise ValueError('Signed input is not an owned bounded regular file')
            contents = bytearray()
            while chunk := os.read(descriptor, 1024 * 1024):
                contents.extend(chunk)
                if len(contents) > before.st_size:
                    raise ValueError('Signed input grew during validation')
            if _identity(before) != _identity(os.fstat(descriptor)) or len(contents) != before.st_size:
                raise ValueError('Signed input changed during validation')
            return SignedFile(path, hashlib.sha256(contents).hexdigest(), _identity(before),
                              ancestors), bytes(contents)
        finally:
            os.close(descriptor)
    finally:
        os.close(directory)


def _validate_tree(stage, expected_files):
    expected_directories = {'.'}
    for name in expected_files:
        expected_directories.update(str(parent) for parent in Path(name).parents)
    observed_files = set()
    def visit(directory, relative):
        for name in os.listdir(directory):
            item = relative / name
            value = os.stat(name, dir_fd=directory, follow_symlinks=False)
            if stat.S_ISDIR(value.st_mode) and str(item) in expected_directories:
                child = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC,
                                dir_fd=directory)
                try:
                    if value.st_uid != os.getuid() or value.st_mode & 0o022:
                        raise ValueError('Runtime directory ownership or permissions changed')
                    visit(child, item)
                finally:
                    os.close(child)
            elif stat.S_ISREG(value.st_mode) and str(item) in expected_files:
                observed_files.add(str(item))
            else:
                raise ValueError('Unexpected or symlinked runtime closure item')
    directory, _ = _open_signed_directory(stage)
    try:
        visit(directory, Path('.'))
    finally:
        os.close(directory)
    if observed_files != expected_files:
        raise ValueError('Runtime closure has missing files')


def _json_object(contents):
    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError('Duplicate signed manifest key')
            result[key] = value
        return result
    if len(contents) > 256 * 1024:
        raise ValueError('Signed manifest is oversized')
    return json.loads(contents, object_pairs_hook=unique_object)


def _verify_signature(path):
    requirement = '-R=certificate leaf = H"' + PERSONAL_CERTIFICATE + '"'
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '--all-architectures', requirement, str(path)],
                   check=True, capture_output=True, timeout=30, env=SIGNED_ENV)
    result = subprocess.run(['/usr/bin/codesign', '--display', '--verbose=4', '--architecture', 'arm64', str(path)],
                            check=True, capture_output=True, timeout=30, env=SIGNED_ENV)
    details = result.stdout + result.stderr
    flags = re.findall(rb'\bflags=0x([0-9a-fA-F]+)\(', details)
    if len(details) > 16_384 or len(flags) != 1 or int(flags[0], 16) != 0:
        raise ValueError('Signed worker differs from the reviewed flags-0 preset')


@dataclass(frozen=True)
class SignedSelection:
    worker: Path
    files: tuple

    def revalidate(self):
        _validate_tree(ROOT / SIGNED_PAYLOAD / 'tools/recovery', {'bin/terndrive-photorec'})
        for expected in self.files:
            observed, _ = _read_signed_file(expected.path)
            if observed != expected:
                raise ValueError('Signed selection was replaced or changed: ' + str(expected.path))

    def binding(self):
        return {'path': str(ROOT / SIGNED_MANIFEST), 'sha256': SIGNED_MANIFEST_SHA256,
                'reviewedInputsSHA256': REVIEWED_INPUTS_SHA256, 'certificate': PERSONAL_CERTIFICATE,
                'artifacts': {SIGNED_WORKER: self.files[-1].sha256}, 'codeDirectoryFlags': 0,
                'installed': False}


def signed_local1_selection():
    """Read-only admission for one fixed signed worker, never installation authority."""
    if os.getuid() == 0 or os.getuid() != os.geteuid():
        raise ValueError('Ordinary user only')
    manifest_file, contents = _read_signed_file(ROOT / SIGNED_MANIFEST)
    if manifest_file.sha256 != SIGNED_MANIFEST_SHA256 or stat.S_IMODE(manifest_file.identity[2]) != 0o644:
        raise ValueError('Signed local1 manifest identity mismatch')
    manifest = _json_object(contents)
    if (set(manifest) != {'schema', 'certificate', 'reviewedInputsSHA256', 'installed', 'artifacts'}
            or type(manifest.get('schema')) is not int or manifest['schema'] != 1
            or manifest.get('certificate') != PERSONAL_CERTIFICATE
            or manifest.get('reviewedInputsSHA256') != REVIEWED_INPUTS_SHA256
            or manifest.get('installed') is not False or type(manifest.get('artifacts')) is not dict):
        raise ValueError('Signed local1 manifest schema or trust policy mismatch')
    inputs_file, contents = _read_signed_file(ROOT / REVIEWED_INPUTS)
    if inputs_file.sha256 != REVIEWED_INPUTS_SHA256 or stat.S_IMODE(inputs_file.identity[2]) != 0o644:
        raise ValueError('Frozen reviewed inputs changed')
    inputs = _json_object(contents)
    if (type(inputs.get('schema')) is not int or inputs['schema'] != 1
            or inputs.get('readyForSigning') is not True or inputs.get('blockers') != []
            or type(inputs.get('artifacts')) is not dict):
        raise ValueError('Frozen reviewed inputs are not ready')
    relevant = {name for name in manifest['artifacts'] if name.startswith('tools/recovery/')}
    if relevant != {SIGNED_WORKER}:
        raise ValueError('Recovery runtime closure is incomplete or unexpected')
    entry = manifest['artifacts'][SIGNED_WORKER]
    reviewed = inputs['artifacts'].get(SIGNED_WORKER, {})
    if (entry.get('destination') != '/Library/Application Support/TernDrive/Providers/photorec-local1/bin/terndrive-photorec'
            or entry.get('kind') != 'executable' or entry.get('personalSignature') is not True
            or type(entry.get('codeDirectoryFlags')) is not int or entry['codeDirectoryFlags'] != 0
            or reviewed.get('sign') is not True or reviewed.get('provider') != 'recovery'):
        raise ValueError('Recovery artifact signing policy mismatch')
    dependencies = entry.get('dependencies')
    expected_dependencies = {'/usr/lib/libz.1.dylib', '/usr/lib/libSystem.B.dylib'}
    if (not isinstance(dependencies, str) or {line.strip().split(' (compatibility version ')[0]
            for line in dependencies.splitlines() if line.startswith('\t')} != expected_dependencies):
        raise ValueError('Recovery runtime dependency closure mismatch')
    worker_file, _ = _read_signed_file(ROOT / SIGNED_PAYLOAD / SIGNED_WORKER)
    if worker_file.sha256 != entry.get('sha256') or stat.S_IMODE(worker_file.identity[2]) != 0o755:
        raise ValueError('Signed recovery worker identity mismatch')
    selection = SignedSelection(worker_file.path, (manifest_file, inputs_file, worker_file))
    selection.revalidate()
    _verify_signature(selection.worker)
    selection.revalidate()
    return selection


def parse_arguments(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run-owned-images', action='store_true', required=True)
    providers = parser.add_mutually_exclusive_group(required=True)
    providers.add_argument('--provider-build', type=Path)
    providers.add_argument('--signed-local1', action='store_true', help='Use only the frozen personally signed unified worker')
    parser.add_argument('--swift-runtime', action='store_true', help='Run already-built opt-in RecoveryKit tests against this owned fixture')
    return parser.parse_args(arguments)

def sha(path): return hashlib.sha256(path.read_bytes()).hexdigest()
def run(arguments):
    result = subprocess.run(arguments, capture_output=True)
    if result.returncode:
        raise RuntimeError(f'{arguments[0]} {arguments[1]} failed: {result.stderr.decode(errors="replace")}')
    return result
def png():
    def chunk(kind, data): return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    rows = b''.join(b'\0' + bytes((x * 13 + y * 7) % 256 for x in range(192)) for y in range(64))
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 64, 64, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b'')

def main():
    args = parse_arguments()
    if os.getuid() == 0: raise ValueError('Ordinary user only')
    if shutil.disk_usage('/private/tmp').free < 8 * 1024**3 + 256 * 1024**2: raise ValueError('Preserve at least 8 GiB host free space')
    base = (ROOT / '.local/RecoveryProviders').resolve()
    signed = signed_local1_selection() if args.signed_local1 else None
    if signed:
        worker = signed.worker
    else:
        build = args.provider_build.resolve()
        assert build.parent == base and build.name.startswith('photorec-build-')
        manifest = json.loads((build / 'build.json').read_text())
        worker = build / 'bin/terndrive-photorec'
        assert sha(worker) == manifest['binarySHA256']
    directory = Path(tempfile.mkdtemp(prefix='TernDriveRecoveryProof-', dir='/private/tmp'))
    evidence = base / ('proof-' + str(uuid.uuid4())); evidence.mkdir()
    report = {'workerSHA256': sha(worker), 'directory': str(directory), 'checks': {}, 'normalDetach': False, 'physicalDeviceTouched': False}
    if signed:
        report['signedManifest'] = signed.binding()
    device = None
    source = directory / 'source.img'
    known = png()
    with source.open('wb') as stream:
        stream.truncate(16 * 1024 * 1024); stream.seek(8192); stream.write(known)
    (evidence / 'expected.png').write_bytes(known)
    (directory / 'expected.png').write_bytes(known)
    before = sha(source); report['sourceSHA256Before'] = before
    def invoke(destination, *, writable=False, extra=False):
        if signed:
            signed.revalidate()
        src = os.open(source, os.O_RDWR if writable else os.O_RDONLY)
        out = os.open(destination, os.O_RDONLY | os.O_DIRECTORY)
        src_copy = os.dup(src); out_copy = os.dup(out)
        def descriptors():
            os.dup2(src_copy, 3); os.dup2(out_copy, 4)
        try:
            return subprocess.run([str(worker), '--recover-image', *(['extra'] if extra else [])], preexec_fn=descriptors,
                                  pass_fds=(src_copy, out_copy, 3, 4), capture_output=True,
                                  env={'PATH':'/usr/bin:/bin:/usr/sbin:/sbin','LC_ALL':'C'}, timeout=120)
        finally:
            for descriptor in (src, out, src_copy, out_copy): os.close(descriptor)
    try:
        same = directory / 'same-filesystem'; same.mkdir(mode=0o700)
        result = invoke(same)
        report['checks']['sameFilesystemRefused'] = result.returncode == 78 and not list(same.iterdir())
        image = directory / 'destination.dmg'
        run(['/usr/bin/hdiutil','create','-size','128m','-fs','APFS','-volname','TernDriveRecoveryProof',str(image)])
        mount = directory / 'mounted'; mount.mkdir()
        attached = plistlib.loads(run(['/usr/bin/hdiutil','attach','-plist','-nobrowse','-mountpoint',str(mount),str(image)]).stdout)
        entities = attached['system-entities']
        assert any(item.get('mount-point') == str(mount) for item in entities)
        device = next(item['dev-entry'] for item in entities if item.get('dev-entry','').startswith('/dev/disk') and item.get('content-hint') == 'GUID_partition_scheme')
        output = mount / 'carved'; output.mkdir(mode=0o700)
        refused = invoke(output, writable=True)
        report['checks']['writableSourceRefused'] = refused.returncode == 78 and not list(output.iterdir())
        refused = invoke(output, extra=True)
        report['checks']['arbitraryArgumentsRefused'] = refused.returncode == 78 and not list(output.iterdir())
        result = invoke(output)
        (evidence / 'worker.stdout').write_bytes(result.stdout)
        (evidence / 'worker.stderr').write_bytes(result.stderr)
        report['workerExit'] = result.returncode
        candidates = [path for path in output.rglob('*') if path.is_file() and path.suffix == '.png']
        report['checks']['exactPNGRecovered'] = any(path.read_bytes() == known for path in candidates)
        report['checks']['completedZeroSourceWrites'] = result.returncode == 0 and b'TERNDRIVE_RECOVERY_RESULT_V1 completed=1' in result.stdout and b'source_write_attempts=0' in result.stdout
        shutil.copytree(output, evidence / 'carved')
        if args.swift_runtime:
            if signed:
                signed.revalidate()
            env = dict(SIGNED_ENV) if signed else dict(os.environ)
            env.update(TERNDRIVE_RECOVERY_OWNED_PROOF='1', TERNDRIVE_RECOVERY_PROOF_DIRECTORY=str(directory),
                       TERNDRIVE_RECOVERY_PROOF_WORKER=str(worker))
            tested = subprocess.run(['/usr/bin/xcrun','swift','test','--package-path',str(ROOT/'Packages/MacNTFSCore'),
                                     '--scratch-path',str(ROOT/'.build/recovery-runtime'),'--skip-build','--filter','RecoveryOwnedImageTests'],
                                    env=env, capture_output=True, timeout=180)
            (evidence / 'swift-runtime.log').write_bytes(tested.stdout + tested.stderr)
            report['checks']['swiftRuntimeTests'] = tested.returncode == 0 and b'with 4 tests' in tested.stdout + tested.stderr and b'passed' in tested.stdout + tested.stderr
    finally:
        report['sourceSHA256After'] = sha(source)
        report['checks']['sourceUnchanged'] = report['sourceSHA256After'] == before
        if device is not None:
            # Only this invocation's new attachment is detached, normally, after all worker FDs close.
            mappings = plistlib.loads(run(['/usr/bin/hdiutil','info','-plist']).stdout)['images']
            assert any(Path(item.get('image-path','')).resolve() == (directory/'destination.dmg').resolve()
                       and any(entity.get('dev-entry') == device for entity in item.get('system-entities',[])) for item in mappings)
            run(['/usr/bin/hdiutil','detach',device]); report['normalDetach'] = True
        (evidence / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        print(json.dumps(report, indent=2))
        print('Evidence: ' + str(evidence))
    if not all(report['checks'].values()) or not report['normalDetach']: raise SystemExit('Owned-image proof failed; evidence preserved.')

if __name__ == '__main__': main()
