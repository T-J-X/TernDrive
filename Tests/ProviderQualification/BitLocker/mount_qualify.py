#!/usr/bin/env python3
"""Opt-in read-only BitLocker mount proof using an owned Windows fixture and private secret broker."""
import argparse
import ctypes
import errno
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path, PurePosixPath
import resource
import socket
import stat
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[3]
BASE = ROOT / '.local/BitLocker'
ENV = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'LC_ALL': 'C', 'TMPDIR': '/tmp'}

def sha(path):
    with path.open('rb') as stream: return hashlib.file_digest(stream, 'sha256').hexdigest()

def signed_local1_worker(expected_manifest, baseline_worker, baseline_sha256):
    """Select only the closed personally signed payload; never accept a payload path."""
    assert len(expected_manifest) == 64 and all(c in '0123456789abcdef' for c in expected_manifest)
    manifest = ROOT/'.local/MountProviders/protected-existing-local1-manifest.json'
    assert manifest.resolve(strict=True) == manifest and sha(manifest) == expected_manifest
    spec = importlib.util.spec_from_file_location('terndrive_mount_prepare', ROOT/'LocalSetup/MountProviders/prepare.py')
    prepare = importlib.util.module_from_spec(spec); spec.loader.exec_module(prepare)
    validated = prepare.validate_payload()
    inputs, input_sha256 = prepare.reviewed_inputs()
    assert validated['reviewedInputsSHA256'] == input_sha256
    relative = 'bitlocker/bin/terndrive-bitlocker-ro'
    assert inputs['artifacts'][relative]['source'] == str(baseline_worker.relative_to(ROOT))
    assert inputs['artifacts'][relative]['sha256'] == baseline_sha256
    worker = ROOT/'.local/MountProviders/protected-existing-local1'/relative
    assert worker.resolve(strict=True) == worker and validated['artifacts'][relative]['personalSignature'] is True
    assert sha(worker) == validated['artifacts'][relative]['sha256'] and sha(manifest) == expected_manifest
    return worker, {'path': str(manifest), 'sha256': expected_manifest}

def verify_icon(mount, expected):
    assert sha(mount/'.VolumeIcon.icns') == expected
    libc = ctypes.CDLL('/usr/lib/libSystem.B.dylib', use_errno=True)
    get = libc.getxattr
    get.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p,
                   ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
    get.restype = ctypes.c_ssize_t
    value = ctypes.create_string_buffer(32)
    assert get(os.fsencode(mount), b'com.apple.FinderInfo', value, 32, 0, 0) == 32
    assert int.from_bytes(value.raw[8:10], 'big') & 0x400
    return {'iconSHA256': expected, 'rootFinderInfo': value.raw.hex()}

def private(path, kind):
    info = path.lstat()
    assert kind(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o077
    assert path.resolve(strict=True) == path
    return info

class Secret:
    def __init__(self, directory):
        private(directory, stat.S_ISDIR)
        address = directory / 'cred.sock'
        info = address.lstat()
        assert stat.S_ISSOCK(info.st_mode) and info.st_uid == os.getuid() and address.resolve() == address
        self.buffer = bytearray(1033)
        self.region = (ctypes.c_ubyte * len(self.buffer)).from_buffer(self.buffer)
        self.libc = ctypes.CDLL('/usr/lib/libSystem.B.dylib', use_errno=True)
        self.libc.mlock.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
        self.libc.munlock.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
        self.length = 0
        assert self.libc.mlock(self.region, len(self.buffer)) == 0
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as stream:
                stream.settimeout(15)
                stream.connect(str(address)); stream.sendall(b'BDE1\n'); stream.shutdown(socket.SHUT_WR)
                while self.length < len(self.buffer):
                    count = stream.recv_into(memoryview(self.buffer)[self.length:])
                    if not count: break
                    self.length += count
            assert 9 <= self.length <= 1032 and self.buffer[:4] == b'BDE1'
            assert self.buffer[4] in (1, 2) and self.buffer[5] == 0
            count = self.buffer[6] * 256 + self.buffer[7]
            assert 1 <= count <= 1024 and self.length == 8 + count
            assert 0 not in memoryview(self.buffer)[8:self.length]
            assert self.buffer[4] != 2 or count == 55
        except BaseException:
            self.close(); raise
    def view(self): return memoryview(self.buffer)[:self.length]
    def close(self):
        ctypes.memset(self.region, 0, len(self.buffer))
        self.libc.munlock(self.region, len(self.buffer))
        self.length = 0

class Child:
    def __init__(self, executable, args, source, credential, log):
        read_secret, write_secret = os.pipe()
        copied = []
        try:
            assert os.write(write_secret, credential) == len(credential)
            os.close(write_secret); write_secret = -1
            for descriptor in (source, read_secret, log):
                copied.append(fcntl.fcntl(descriptor, fcntl.F_DUPFD_CLOEXEC, 10))
            actions = [(os.POSIX_SPAWN_DUP2, copied[0], 3), (os.POSIX_SPAWN_DUP2, copied[1], 4),
                       (os.POSIX_SPAWN_DUP2, copied[2], 1), (os.POSIX_SPAWN_DUP2, copied[2], 2)]
            actions += [(os.POSIX_SPAWN_CLOSE, item) for item in copied]
            self.pid = os.posix_spawn(str(executable), [str(executable), *args], ENV, file_actions=actions)
            self.status = None
        finally:
            for descriptor in [read_secret, write_secret, *copied]:
                if descriptor >= 0: os.close(descriptor)
    def poll(self):
        if self.status is None:
            pid, status = os.waitpid(self.pid, os.WNOHANG)
            if pid: self.status = os.waitstatus_to_exitcode(status)
        return self.status
    def wait(self, seconds):
        deadline = time.monotonic() + seconds
        while self.poll() is None and time.monotonic() < deadline: time.sleep(.05)
        if self.status is None: raise RuntimeError(f'Owned child PID {self.pid} retained; no signal sent')
        return self.status

def main(*, block_mode=False):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--qualify-owned-encrypted-block' if block_mode else '--qualify-owned-encrypted-image',
                        action='store_true', required=True)
    parser.add_argument('--fixture-record', type=Path, required=True)
    parser.add_argument('--fixture-record-sha256', required=True)
    parser.add_argument('--build-record', type=Path, required=True)
    parser.add_argument('--build-record-sha256', required=True)
    parser.add_argument('--signed-local1', action='store_true')
    parser.add_argument('--manifest-sha256')
    args = parser.parse_args()
    if args.signed_local1 != bool(args.manifest_sha256):
        raise SystemExit('Signed local1 requires its exact manifest SHA-256')
    if not os.getuid() or os.getuid() != os.geteuid(): raise SystemExit('Ordinary user required')
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    record_path = args.build_record.resolve(strict=True)
    assert BASE in record_path.parents and sha(record_path) == args.build_record_sha256
    build = json.loads(record_path.read_text())
    worker = Path(build['worker']).resolve(strict=True); probe = Path(build['probe']).resolve(strict=True)
    assert worker == record_path.parent/'bin/terndrive-bitlocker-ro' and sha(worker) == build['workerSHA256']
    assert probe == record_path.parent/'source-probe' and sha(probe) == build['probeSHA256']
    assert sha(record_path.parent/'lib/libfuse.2.dylib') == build['libfuseSHA256']
    assert build['volumeIcon'] == 'resources/NTFS.icns'
    assert sha(record_path.parent/build['volumeIcon']) == build['volumeIconSHA256']
    signed_manifest = None
    if args.signed_local1:
        worker, signed_manifest = signed_local1_worker(args.manifest_sha256, worker, build['workerSHA256'])
        assert sha(worker.parent.parent/'lib/libfuse.2.dylib') == build['libfuseSHA256']
        assert sha(worker.parent.parent/'resources/NTFS.icns') == build['volumeIconSHA256']
    fixture_path = args.fixture_record.resolve(strict=True)
    assert BASE in fixture_path.parents and sha(fixture_path) == args.fixture_record_sha256
    fixture = json.loads(fixture_path.read_text()); identifier = uuid.UUID(fixture['fixtureID'])
    expected_root = BASE / ('encrypted-fixture-' + str(identifier))
    assert fixture_path == expected_root/'fixture.json' and fixture['schema'] == 1 and fixture['guestCleanShutdown'] is True
    private(expected_root, stat.S_ISDIR)
    image = Path(fixture['image']); assert image == expected_root/'partition.img'
    info = private(image, stat.S_ISREG)
    assert info.st_nlink == 1 and 16*1024*1024 <= info.st_size <= 512*1024*1024
    assert sha(image) == fixture['imageSHA256']
    broker = Path(fixture['brokerDirectory']); assert broker == BASE / ('k-' + identifier.hex[:12])
    files = fixture['files']; assert 1 <= len(files) <= 128
    for entry in files:
        relative = PurePosixPath(entry['relativePath'])
        assert not relative.is_absolute() and str(relative) not in ('', '.') and '..' not in relative.parts
        assert len(entry['sha256']) == 64 and all(c in '0123456789abcdef' for c in entry['sha256'])
    block = None
    if block_mode:
        from block_fixture import OwnedBlockFixture
        block = OwnedBlockFixture.create(image, 'bitlocker', fixture['imageSHA256'])
        run, mount = block.root, block.mount
    else:
        run = Path(tempfile.mkdtemp(prefix='mount-', dir=BASE)).resolve()
        mount = run/'mount'; mount.mkdir(mode=0o700)
    observer = run/'observe'
    subprocess.run(['/usr/bin/xcrun', 'clang', '-std=c17', '-Wall', '-Wextra', '-Werror',
                    '-DOWNED_MOUNT=' + json.dumps(str(mount)),
                    str(ROOT/'Tests/ProviderQualification/Linux/ext_mount_observe.c'), '-o', str(observer)], check=True)
    result = {'schema': 1, 'passed': False, 'workerSHA256': sha(worker), 'buildRecordSHA256': sha(record_path),
              'fixtureRecordSHA256': sha(fixture_path), 'sourceSHA256Before': sha(image),
              'harnessSHA256': sha(Path(__file__).resolve()), 'normalUnmount': False, 'workerExit': None,
              'sourceKind': 'owned-block-partition' if block_mode else 'owned-regular-image',
              'signedManifest': signed_manifest, 'sourceProbeSHA256': sha(probe),
              'checks': [], 'physicalDeviceTouched': False}
    if block is not None:
        result['blockFixtureSHA256'] = sha(Path(__file__).with_name('block_fixture.py'))
    def save(): (run/'report.json').write_text(json.dumps(result, indent=2) + '\n')
    save(); print('RUN_DIRECTORY=' + str(run), flush=True)
    if block is not None:
        block.attach(); block.revalidate(); source = block.partition_fd
    else:
        source = os.open(image, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
        assert os.fstat(source).st_ino == info.st_ino and os.fstat(source).st_dev == info.st_dev
    secret = None; child = None; observed = None; probes = []
    try:
        secret = Secret(broker)
        # A generated nonmatching password is never derived from or logged with the real secret.
        payload = os.urandom(32).hex().encode()
        if secret.buffer[4] == 2:
            payload = '-'.join(f'{int.from_bytes(os.urandom(2), "big")*11:06d}' for _ in range(8)).encode()
        wrong = b'BDE1' + bytes([secret.buffer[4], 0]) + len(payload).to_bytes(2, 'big') + payload
        with (run/'wrong-credential.log').open('xb') as log:
            refused = Child(probe, [], source, wrong, log.fileno())
            probes.append(refused)
            assert refused.wait(40) == 81
        result['checks'].append('wrong matching-kind credential refused with fixed exit81')
        with (run/'source-probe.log').open('xb') as log:
            unlocked = Child(probe, [], source, secret.view(), log.fileno())
            probes.append(unlocked)
            assert unlocked.wait(40) == 0
        result['checks'].append('decrypted NTFS boot bytes')
        # A genuinely unlockable source makes this descriptor-mode refusal
        # distinguishable from an unrelated invalid-image parser refusal.
        if block is None:
            writable = os.open(image, os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC)
            try:
                assert os.fstat(writable).st_ino == info.st_ino and os.fstat(writable).st_dev == info.st_dev
                with (run/'writable-source-refusal.log').open('xb') as log:
                    refused = Child(probe, [], writable, secret.view(), log.fileno())
                    probes.append(refused)
                    assert refused.wait(10) == 65
            finally: os.close(writable)
            result['checks'].append('unlockable image refused through writable source descriptor')
        else: block.revalidate()
        with (run/'worker.log').open('xb') as log:
            child = Child(worker, ['--source-fd=3', '--secret-fd=4', str(mount)], source, secret.view(), log.fileno())
        result['workerPID'] = child.pid; save()
        secret.close(); secret = None
        for _ in range(800):
            if os.path.ismount(mount): break
            if child.poll() is not None: raise RuntimeError('Worker exited before mount')
            time.sleep(.05)
        else: raise RuntimeError('Mount not observed; child retained')
        observed = json.loads(subprocess.check_output([str(observer)], env=ENV))
        result['mountObservation'] = observed
        result['checks'].append('kernel RO owner/source/macFUSE/nosuid/nodev/noexec identity')
        result['volumeIcon'] = verify_icon(mount, build['volumeIconSHA256'])
        result['checks'].append('virtual NTFS desktop icon bytes and FinderInfo custom-icon bit')
        for entry in files:
            path = mount/entry['relativePath']
            assert path.resolve().is_relative_to(mount) and path.is_file() and sha(path) == entry['sha256']
            result['checks'].append('file SHA256 ' + entry['relativePath'])
        first = mount/files[0]['relativePath']
        actions = {'create': lambda: os.open(mount/'denied', os.O_CREAT|os.O_EXCL|os.O_WRONLY, 0o600),
                   'truncate': lambda: os.open(first, os.O_WRONLY|os.O_TRUNC),
                   'unlink': lambda: os.unlink(first), 'rename': lambda: os.rename(first, mount/'renamed'),
                   'mkdir': lambda: os.mkdir(mount/'denied-dir'), 'chmod': lambda: os.chmod(first, 0o600)}
        for name, action in actions.items():
            try:
                value = action()
                if isinstance(value, int): os.close(value)
                raise AssertionError(name + ' unexpectedly succeeded')
            except OSError as error:
                assert error.errno == errno.EROFS, (name, error.errno)
                result['checks'].append(name + ': EROFS')
    finally:
        if secret is not None: secret.close()
        try:
            if os.path.ismount(mount):
                if block is not None: block.revalidate()
                current = json.loads(subprocess.check_output([str(observer)], env=ENV))
                assert observed is not None and current == observed
                outcome = subprocess.run(['/usr/sbin/diskutil', 'unmount', str(mount)], env=ENV, capture_output=True, text=True)
                result['normalUnmount'] = outcome.returncode == 0 and not os.path.ismount(mount)
                result['unmountOutput'] = outcome.stdout + outcome.stderr
            if child is not None:
                try: result['workerExit'] = child.wait(10)
                except RuntimeError: result['retainedWorkerPID'] = child.pid
            if not os.path.ismount(mount) and (child is None or result['workerExit'] is not None):
                result['sourceSHA256After'] = sha(image)
        except BaseException:
            result['cleanupRefused'] = True
            if child is not None and child.poll() is None: result['retainedWorkerPID'] = child.pid
            raise
        finally:
            retained_probes = [probe.pid for probe in probes if probe.poll() is None]
            if retained_probes: result['retainedProbePIDs'] = retained_probes
            if block is None: os.close(source)
            try:
                if block is not None and not retained_probes and not os.path.ismount(mount) and (child is None or result['workerExit'] == 0):
                    block.detach()
                    result['ownedBlockCleanup'] = str(block.root/'block-fixture.json')
            except BaseException as error:
                result['cleanupRefused'] = True
                result['detachError'] = type(error).__name__
                result['retainedOwnedImage'] = str(block.image)
                raise
            finally: save()
    assert result['normalUnmount'] and result['workerExit'] == 0
    assert result['sourceSHA256After'] == result['sourceSHA256Before']
    result['passed'] = True; save()
    print(json.dumps({'passed': True, 'report': str(run/'report.json'), 'reportSHA256': sha(run/'report.json')}))

if __name__ == '__main__': main()
