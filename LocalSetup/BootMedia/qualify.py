#!/usr/bin/env python3
"""Opt-in tiny owned-file proof. No root, device attachment, VM or physical I/O."""
import argparse
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import random
import re
import stat
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CACHE = ROOT / '.local/BootMedia'
INTERNAL_TMP = ROOT / '.local/CompletionChecks/TMP'
SIGNED_MANIFEST = Path('.local/MountProviders/protected-existing-local1-manifest.json')
SIGNED_PAYLOAD = Path('.local/MountProviders/protected-existing-local1')
REVIEWED_INPUTS = Path('LocalSetup/MountProviders/reviewed-inputs.json')
SIGNED_MANIFEST_SHA256 = 'aa0a6e55219522116484a4ac631291bbbb6f6591dfc9789173a3e2fb31d4397c'
REVIEWED_INPUTS_SHA256 = '9e6c1007cea6559ce60c9fb57688fdbb35cba0a17edd192cebf0cf4eb9b4e313'
PERSONAL_CERTIFICATE = '7294EFC385DC50FEABBD01A0253D99339B167F76'
SIGNED_ENV = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'LC_ALL': 'C', 'HOME': '/var/empty',
              'TMPDIR': str(INTERNAL_TMP)}
SIGNED_ARTIFACTS = {
    'bin/7zz': {'/usr/lib/libSystem.B.dylib', '/usr/lib/libc++.1.dylib'},
    'bin/wimlib-imagex': {'@executable_path/../lib/libwim.15.dylib', '/usr/lib/libSystem.B.dylib'},
    'lib/libwim.15.dylib': {'@rpath/libwim.15.dylib', '/usr/lib/libSystem.B.dylib'},
    'licenses/7zip.txt': None,
    'licenses/wimlib-COPYING': None,
    'licenses/wimlib-COPYING.GPLv3': None,
    'licenses/wimlib-COPYING.LGPL': None,
}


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


def _verify_signature(path, architectures):
    requirement = '-R=certificate leaf = H"' + PERSONAL_CERTIFICATE + '"'
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '--all-architectures', requirement, str(path)],
                   check=True, capture_output=True, timeout=30, env=SIGNED_ENV)
    for architecture in architectures:
        result = subprocess.run(['/usr/bin/codesign', '--display', '--verbose=4', '--architecture', architecture, str(path)],
                                check=True, capture_output=True, timeout=30, env=SIGNED_ENV)
        details = result.stdout + result.stderr
        flags = re.findall(rb'\bflags=0x([0-9a-fA-F]+)\(', details)
        if len(details) > 16_384 or len(flags) != 1 or int(flags[0], 16) != 0:
            raise ValueError('Signed tool differs from the reviewed flags-0 preset')


@dataclass(frozen=True)
class SignedSelection:
    stage: Path
    files: tuple

    def revalidate(self):
        _validate_tree(self.stage, set(SIGNED_ARTIFACTS))
        for expected in self.files:
            observed, _ = _read_signed_file(expected.path)
            if observed != expected:
                raise ValueError('Signed selection was replaced or changed: ' + str(expected.path))

    def binding(self):
        return {'path': str(ROOT / SIGNED_MANIFEST), 'sha256': SIGNED_MANIFEST_SHA256,
                'reviewedInputsSHA256': REVIEWED_INPUTS_SHA256, 'certificate': PERSONAL_CERTIFICATE,
                'artifacts': {str(entry.path.relative_to(ROOT / SIGNED_PAYLOAD)): entry.sha256
                              for entry in self.files[2:]}, 'codeDirectoryFlags': 0, 'installed': False}

    def prepare_probe_stage(self, case):
        """Make an owned byte-identical view for the original build-record based probe."""
        if case.parent != CACHE or not case.name.startswith('qualification-'):
            raise ValueError('Only the newly owned qualification directory is accepted')
        self.revalidate()
        stage = case / 'signed-tools'
        record = {'schema': 1, 'signedManifest': self.binding(), 'files': {}}
        copied = []
        case_directory, _ = _open_signed_directory(case)
        try:
            if os.listdir(case_directory):
                raise ValueError('Signed-tool view requires a fresh empty qualification directory')
            os.mkdir('signed-tools', mode=0o700, dir_fd=case_directory)
            stage_directory = os.open('signed-tools', os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC,
                                      dir_fd=case_directory)
            try:
                for expected in self.files[2:]:
                    observed, contents = _read_signed_file(expected.path)
                    if observed != expected:
                        raise ValueError('Signed tool changed before copying')
                    relative = expected.path.relative_to(self.stage)
                    if relative.parts[0] not in os.listdir(stage_directory):
                        os.mkdir(relative.parts[0], mode=0o700, dir_fd=stage_directory)
                    destination_directory = os.open(relative.parts[0], os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC,
                                                    dir_fd=stage_directory)
                    try:
                        descriptor = os.open(relative.name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                                             0o600, dir_fd=destination_directory)
                        with os.fdopen(descriptor, 'wb') as output:
                            output.write(contents)
                            os.fchmod(output.fileno(), stat.S_IMODE(expected.identity[2]))
                    finally:
                        os.close(destination_directory)
                    snapshot, _ = _read_signed_file(stage / relative)
                    if snapshot.sha256 != expected.sha256:
                        raise ValueError('Owned signed-tool view is not byte-identical')
                    copied.append(snapshot)
                    record['files'][str(relative)] = {'sha256': snapshot.sha256}
                descriptor = os.open('build-record.json', os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC,
                                     0o600, dir_fd=stage_directory)
                with os.fdopen(descriptor, 'w') as output:
                    output.write(json.dumps(record, indent=2) + '\n')
                    os.fchmod(output.fileno(), 0o644)
            finally:
                os.close(stage_directory)
        finally:
            os.close(case_directory)
        record_path = stage / 'build-record.json'
        copied.append(_read_signed_file(record_path)[0])
        _validate_tree(stage, set(SIGNED_ARTIFACTS) | {'build-record.json'})
        self.revalidate()
        return stage, tuple(copied)


def signed_local1_selection():
    """Read-only admission for the fixed signed boot tools and their local closure."""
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
    relevant = {name for name in manifest['artifacts'] if name.startswith('tools/boot/')}
    if relevant != {'tools/boot/' + name for name in SIGNED_ARTIFACTS}:
        raise ValueError('Boot runtime closure is incomplete or unexpected')
    files = [manifest_file, inputs_file]
    stage = ROOT / SIGNED_PAYLOAD / 'tools/boot'
    for relative, expected_dependencies in SIGNED_ARTIFACTS.items():
        name = 'tools/boot/' + relative
        entry = manifest['artifacts'][name]
        reviewed = inputs['artifacts'].get(name, {})
        executable = expected_dependencies is not None
        if (entry.get('destination') != '/Library/Application Support/TernDrive/Providers/boot-media-local1/' + relative
                or entry.get('kind') != ('executable' if executable else 'resource')
                or entry.get('personalSignature') is not executable or reviewed.get('sign') is not executable
                or reviewed.get('provider') != 'boot'):
            raise ValueError('Boot artifact signing policy mismatch')
        dependencies = entry.get('dependencies')
        if executable:
            if (type(entry.get('codeDirectoryFlags')) is not int or entry['codeDirectoryFlags'] != 0
                    or not isinstance(dependencies, str) or {line.strip().split(' (compatibility version ')[0]
                        for line in dependencies.splitlines() if line.startswith('\t')} != expected_dependencies):
                raise ValueError('Boot runtime dependency or signing preset mismatch')
        elif (entry.get('codeDirectoryFlags') is not None or dependencies is not None
              or entry.get('sha256') != reviewed.get('sha256')):
            raise ValueError('Original boot license resource changed')
        artifact_file, contents = _read_signed_file(stage / relative)
        if (artifact_file.sha256 != entry.get('sha256')
                or stat.S_IMODE(artifact_file.identity[2]) != (0o755 if executable else 0o644)):
            raise ValueError('Signed boot artifact identity mismatch')
        if not executable:
            if len(contents) > 131_072:
                raise ValueError('Boot license resource is oversized')
            contents.decode('utf-8')
        files.append(artifact_file)
    selection = SignedSelection(stage, tuple(files))
    selection.revalidate()
    for entry in files[2:]:
        if entry.path.parent.name != 'licenses':
            architectures = ('arm64', 'x86_64') if entry.path.name == '7zz' else ('arm64',)
            _verify_signature(entry.path, architectures)
    selection.revalidate()
    return selection


def parse_arguments(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run-owned-fixtures', action='store_true', required=True)
    stages = parser.add_mutually_exclusive_group(required=True)
    stages.add_argument('--tool-stage', type=Path)
    stages.add_argument('--signed-local1', action='store_true', help='Use only the frozen personally signed unified tools')
    return parser.parse_args(arguments)


def run(args, log=None, *, environment=None):
    result = subprocess.run([str(argument) for argument in args], check=True, capture_output=True, env=environment)
    if log:
        with log.open('ab') as output:
            output.write(result.stdout + result.stderr)
    return result.stdout


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    args = parse_arguments()
    scratch = INTERNAL_TMP.lstat()
    local = (ROOT / '.local').lstat()
    cache = CACHE.lstat()
    if (not stat.S_ISDIR(scratch.st_mode) or stat.S_ISLNK(scratch.st_mode)
            or scratch.st_uid != os.getuid() or stat.S_IMODE(scratch.st_mode) != 0o700
            or not stat.S_ISDIR(local.st_mode) or stat.S_ISLNK(local.st_mode)
            or not stat.S_ISDIR(cache.st_mode) or stat.S_ISLNK(cache.st_mode)
            or cache.st_uid != os.getuid() or scratch.st_dev != local.st_dev or cache.st_dev != local.st_dev):
        raise SystemExit('Boot-media probe scratch must be private and on the internal .local volume')
    signed = signed_local1_selection() if args.signed_local1 else None
    stage = signed.stage if signed else args.tool_stage.resolve()
    if not signed and (stage.parent != CACHE.resolve() or not stage.name.startswith('candidate-') or os.geteuid() == 0):
        raise SystemExit('Only an ordinary-user staged local tool candidate is accepted.')
    case = Path(tempfile.mkdtemp(prefix='qualification-', dir=CACHE))
    copied = ()
    if signed:
        stage, copied = signed.prepare_probe_stage(case)
    def checked_run(arguments, log=None):
        if signed:
            signed.revalidate()
            _validate_tree(stage, set(SIGNED_ARTIFACTS) | {'build-record.json'})
            for expected in copied:
                observed, _ = _read_signed_file(expected.path)
                if observed != expected:
                    raise ValueError('Owned signed-tool view was replaced or changed')
        return run(arguments, log, environment=SIGNED_ENV if signed else None)
    log = case / 'commands.log'
    probe = case / 'probe'
    checked_run(['/usr/bin/xcrun', 'swiftc', '-swift-version', '6', '-strict-concurrency=complete', '-parse-as-library',
         *sorted((ROOT / 'Packages/MacNTFSCore/Sources/BootMediaKit').glob('*.swift')),
         ROOT / 'LocalSetup/BootMedia/probe.swift', '-o', probe], log)
    tree = case / 'tree'
    for name in ['efi/boot', 'sources', 'boot']:
        (tree / name).mkdir(parents=True)
    (tree / 'efi/boot/bootx64.efi').write_bytes(b'Owned fixture only; not a bootable PE executable.\n')
    (tree / 'sources/boot.wim').write_bytes(b'Owned WinPE placeholder; not firmware qualification.\n')
    (tree / 'boot/bcd').write_bytes(b'Owned BCD fixture.\n')
    source = case / 'wim-source'
    source.mkdir()
    for index in range(32):
        (source / f'payload-{index:02d}.bin').write_bytes(random.Random(index).randbytes(512 * 1024))
    wim = tree / 'sources/install.wim'
    tool = stage / 'bin/wimlib-imagex'
    checked_run([tool, 'capture', source, wim, 'Windows Fixture', '--compress=none'], log)
    checked_run([tool, 'info', wim, '1', '--image-property', 'WINDOWS/ARCH=9'], log)
    initial = sha(wim)
    split = case / 'split'
    split.mkdir()
    checked_run([tool, 'split', wim, split / 'install.swm', '1', '--check'], log)
    parts = sorted(split.glob('*.swm'))
    assert len(parts) > 1
    restored = case / 'restored'
    restored.mkdir()
    checked_run([tool, 'apply', split / 'install.swm', '1', restored, '--ref=' + str(split / 'install*.swm'), '--check'], log)
    for item in source.iterdir():
        assert sha(item) == sha(restored / item.name)
    assert sha(wim) == initial
    iso = case / 'fixture.iso'
    checked_run(['/opt/homebrew/bin/xorriso', '-as', 'mkisofs', '-J', '-R', '-V', 'TERNDRIVE_FIXTURE', '-o', iso, tree], log)
    checked_run([probe, 'prepare-fixture', iso, stage, case / 'prepared.json'], log)
    prepared = json.loads((case / 'prepared.json').read_text())
    image = Path(prepared['preparedURL'])
    descriptor = prepared['descriptor']
    prefix = descriptor['ranges'][0]['byteCount']
    partition = case / 'partition-fat32.img'
    with image.open('rb') as src, partition.open('xb') as dst:
        src.seek(2048 * 512)
        boot = src.read(512)
        dst.truncate(int.from_bytes(boot[32:36], 'little') * 512)
        src.seek(2048 * 512)
        dst.write(src.read(prefix - 2048 * 512))
    checked_run(['/sbin/fsck_msdos', '-n', partition], log)
    verified = []
    for item in sorted(tree.rglob('*')):
        if item.is_file():
            relative = str(item.relative_to(tree))
            contents = checked_run([stage / 'bin/7zz', 'x', '-tFAT', '-so', '-spd', '--', partition, relative])
            assert contents == item.read_bytes()
            verified.append({'path': relative, 'sha256': hashlib.sha256(contents).hexdigest()})
    record = {'sourceWIMUnchanged': True, 'splitParts': len(parts), 'restoredFiles': 32,
              'fixtureSplitMiB': 1, 'productionSplitMiB': 3800, 'fsckReadOnlyPassed': True,
              'fatFilesVerified': verified, 'imageDescriptor': descriptor,
              'targetIO': 'internal regular-file fixtures only', 'deviceNodesOpened': False,
              'filesystemsMounted': False, 'installationOrFlashPerformed': False,
              'qualificationHarnessSHA256': sha(Path(__file__).resolve()),
              'probeSourceSHA256': sha(ROOT / 'LocalSetup/BootMedia/probe.swift'),
              'toolBuildRecordSHA256': sha(stage / 'build-record.json'),
              'sourceHashes': {str(p.relative_to(ROOT)): sha(p) for p in sorted((ROOT / 'Packages/MacNTFSCore/Sources/BootMediaKit').glob('*.swift'))}}
    if signed:
        signed.revalidate()
        record['signedManifest'] = signed.binding()
        record['signedToolView'] = str(stage)
    (case / 'result.json').write_text(json.dumps(record, indent=2) + '\n')
    print(case / 'result.json')


if __name__ == '__main__':
    main()
