#!/usr/bin/env python3
"""Opt-in, no-mount BitLocker adapter refusal checks using newly owned regular files."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import select
import stat
import tempfile
import time

ROOT = Path(__file__).resolve().parents[3]
BASE = ROOT / '.local/BitLocker'

def sha(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()

def frame(payload, kind=1):
    return b'BDE1' + bytes([kind, 0]) + len(payload).to_bytes(2, 'big') + payload

def run(probe, source, payload, *, writable=False, secret_kind='pipe'):
    opened = []
    try:
        target = os.open(source, os.O_RDWR if writable else os.O_RDONLY)
        opened.append(target)
        target_copy = fcntl.fcntl(target, fcntl.F_DUPFD_CLOEXEC, 10)
        opened.append(target_copy)
        read_secret, write_secret = os.pipe()
        opened += [read_secret, write_secret]
        if payload:
            assert os.write(write_secret, payload) == len(payload)
        os.close(write_secret); opened.remove(write_secret)
        if secret_kind == 'pipe': secret = read_secret
        elif secret_kind == 'regular': secret = target
        elif secret_kind == 'closed': secret = None
        else: raise AssertionError('Invalid fixture mode')
        secret_copy = None if secret is None else fcntl.fcntl(secret, fcntl.F_DUPFD_CLOEXEC, 10)
        if secret_copy is not None: opened.append(secret_copy)
        output_read, output_write = os.pipe()
        opened += [output_read, output_write]
        output_copy = fcntl.fcntl(output_write, fcntl.F_DUPFD_CLOEXEC, 10)
        opened.append(output_copy)
        actions = [(os.POSIX_SPAWN_DUP2, target_copy, 3),
                   (os.POSIX_SPAWN_DUP2, output_copy, 1),
                   (os.POSIX_SPAWN_DUP2, output_copy, 2)]
        if secret_copy is not None: actions.append((os.POSIX_SPAWN_DUP2, secret_copy, 4))
        elif 4 in opened: actions.append((os.POSIX_SPAWN_CLOSE, 4))
        for descriptor in opened:
            if descriptor not in (3, 4): actions.append((os.POSIX_SPAWN_CLOSE, descriptor))
        pid = os.posix_spawn(str(probe), [str(probe)],
                            {'PATH': '/usr/bin:/bin', 'LC_ALL': 'C'}, file_actions=actions)
        for descriptor in list(opened):
            if descriptor != output_read:
                os.close(descriptor); opened.remove(descriptor)
        os.set_blocking(output_read, False)
        output = bytearray()
        deadline = time.monotonic() + 40
        status = None
        while status is None:
            ready, _, _ = select.select([output_read], [], [], 0.05)
            if ready:
                output.extend(os.read(output_read, 4097 - len(output)))
                if len(output) > 4096: raise RuntimeError(f'Probe output exceeded bound; PID {pid} preserved')
            found, observed = os.waitpid(pid, os.WNOHANG)
            if found: status = observed
            elif time.monotonic() >= deadline:
                raise RuntimeError(f'Probe did not exit; PID {pid} preserved, no signal sent')
        while True:
            try: part = os.read(output_read, 4097 - len(output))
            except BlockingIOError: break
            if not part: break
            output.extend(part)
            if len(output) > 4096: raise RuntimeError('Probe output exceeded bound')
        return os.waitstatus_to_exitcode(status), len(output)
    finally:
        for descriptor in opened: os.close(descriptor)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--qualify-owned-regular-refusals', action='store_true', required=True)
    parser.add_argument('--build-record', type=Path, required=True)
    parser.add_argument('--build-record-sha256', required=True)
    args = parser.parse_args()
    if not os.getuid() or os.getuid() != os.geteuid(): raise SystemExit('Ordinary user required')
    record_path = args.build_record.resolve(strict=True)
    if BASE not in record_path.parents or sha(record_path) != args.build_record_sha256:
        raise SystemExit('Pinned private build record required')
    record = json.loads(record_path.read_text())
    probe = Path(record['probe']).resolve(strict=True)
    if probe.parent != record_path.parent or probe.name != 'source-probe' or sha(probe) != record['probeSHA256']:
        raise SystemExit('Exact built probe required')
    root = Path(tempfile.mkdtemp(prefix='source-negative-', dir=BASE))
    image = root / 'owned-zero.img'; small = root / 'owned-short.img'
    for path, length in [(image, 16 * 1024 * 1024), (small, 4096)]:
        with path.open('xb') as stream: stream.truncate(length)
        path.chmod(0o600)
        info = path.lstat()
        assert stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and info.st_nlink == 1
    before = sha(image)
    # Synthetic invalid credentials only. No protector, credential or frame is persisted.
    valid = frame(b'synthetic-invalid-password')
    cases = [
        ('non-bde', image, valid, {}),
        ('writable-source', image, valid, {'writable': True}),
        ('short-source', small, valid, {}),
        ('non-pipe-secret', image, b'', {'secret_kind': 'regular'}),
        ('missing-secret', image, b'', {'secret_kind': 'closed'}),
        ('empty-secret', image, b'', {}),
        ('short-header', image, b'BDE1', {}),
        ('wrong-magic', image, b'BAD!' + valid[4:], {}),
        ('unknown-kind', image, frame(b'invalid', 3), {}),
        ('nonzero-reserved', image, valid[:5] + b'\x01' + valid[6:], {}),
        ('empty-password', image, frame(b''), {}),
        ('oversized-password', image, frame(b'x' * 1025), {}),
        ('nul-password', image, frame(b'a\x00b'), {}),
        ('truncated-payload', image, valid[:-1], {}),
        ('trailing-byte', image, valid + b'x', {}),
        ('short-recovery', image, frame(b'0' * 48, 2), {}),
        ('invalid-recovery', image, frame(b'999999-' * 7 + b'999999', 2), {}),
        ('invalid-utf8', image, frame(b'\xff'), {}),
    ]
    results = []
    for name, source, payload, options in cases:
        code, output_bytes = run(probe, source, payload, **options)
        if code != 65 or output_bytes:
            raise RuntimeError(f'{name}: refusal mismatch: exit={code}, outputBytes={output_bytes}')
        results.append({'case': name, 'exitCode': code, 'outputBytes': output_bytes})
    after = sha(image)
    assert before == after
    result = {'schema': 1, 'status': 'passed-negative-adapter-subset',
              'buildRecordSHA256': sha(record_path), 'probeSHA256': sha(probe),
              'harnessSHA256': sha(Path(__file__).resolve()), 'cases': results,
              'ownedImageSHA256Before': before, 'ownedImageSHA256After': after,
              'mounted': False, 'unlockedEncryptedVolume': False, 'physicalDeviceTouched': False}
    path = root / 'report.json'; path.write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({'report': str(path), 'reportSHA256': sha(path), 'cases': len(results)}))

if __name__ == '__main__': main()
