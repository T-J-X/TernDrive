#!/usr/bin/env python3
"""Immutable inspection of the exact clean 512 MiB Windows return lease; no mount."""
import argparse
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
from existing_admission import ROOT, SCRATCH, ENV, candidate, probe, sha

CASE = '57c2ab33-4ab9-42a0-9783-a128541d5b00'
NONCE = '1fde555cd976fdcfc4c6008c276dafcce2823215ec8f43fa'
IMAGE_SHA = 'd7c686935fd88b9a813b6c07dc0591e8caaf76d39f224b2aa1d86c5ed14b6ddb'
LEASE_SHA = '38d3a01a2f1ce20e7c5af2b4dba76d91fb0f2df9b45d971e27f8c7cba33d300c'
CASE_ROOT = ROOT/'.local/WindowsQualification/cases'/CASE


def load_lease():
    lease_path = CASE_ROOT/'windows-return-lease.json'
    if sha(lease_path) != LEASE_SHA:
        raise RuntimeError('Exact clean Windows return lease required')
    lease = json.loads(lease_path.read_text()); image = CASE_ROOT/'partition-after-windows.raw'
    if (lease['case'] != CASE or lease['nonce'] != NONCE or lease['holder'] != 'existing_mount_next' or
            lease['state'] != 'available-for-immutable-admission-and-readonly-verification' or
            lease['path'] != str(image) or lease['sha256'] != IMAGE_SHA or image.resolve() != image or
            not lease['windowsNormalOffline'] or not lease['windowsNormalShutdown'] or lease['qemuExitCode'] != 0 or
            sha(Path(lease['guestEvidence'])) != lease['guestEvidenceSHA256']):
        raise RuntimeError('Clean return handoff differs')
    return lease, image


def valid_image(fd, image, identity):
    for value in (os.fstat(fd), image.stat(follow_symlinks=False)):
        if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid() or value.st_nlink != 1 or
                (value.st_dev, value.st_ino, value.st_size) !=
                (identity['device'], identity['inode'], identity['bytes'])):
            raise RuntimeError('Exclusive return identity changed')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--inspect-clean-windows-return', action='store_true', required=True)
    parser.parse_args()
    if not os.getuid() or os.getuid() != os.geteuid() or os.getgid() != os.getegid():
        raise RuntimeError('Ordinary matching credentials required')
    lease, image = load_lease(); build = candidate()
    directory = Path(tempfile.mkdtemp(prefix='windows-clean-return-', dir=SCRATCH))
    source = Path(build['candidate'])/'ntfs-3g-2026.9.18'
    diagnostic = directory/'metadata'
    diagnostic_source = Path(__file__).with_name('existing_windows_metadata.c')
    subprocess.run(['/usr/bin/xcrun', 'clang', '-std=c17', '-Wall', '-Wextra', '-Werror',
        '-DHAVE_CONFIG_H', '-I'+str(source), '-I'+str(source/'include/ntfs-3g'), '-I'+str(source/'src'),
        str(diagnostic_source), str(source/'libntfs-3g/.libs/libntfs-3g.a'), '-framework', 'CoreFoundation',
        '-o', str(diagnostic)], check=True, env=ENV)
    ro = os.open(image, os.O_RDONLY | os.O_NOFOLLOW)
    rw = None
    try:
        valid_image(ro, image, lease['identity']); before = sha(image)
        if before != IMAGE_SHA: raise RuntimeError('Return bytes differ')
        # This standalone program only exposes pread callbacks and requests
        # READONLY|FORENSIC. fd3 remains genuinely O_RDONLY for diagnostics.
        code, metadata, error = probe(diagnostic, directory, ro, None)
        if code or metadata['writeAttempts']: raise RuntimeError('Read-only diagnostic failed')
        admission_dir = directory/'admission'; admission_dir.mkdir()
        # Admission's capability-binding fd3 must be O_RDWR; only its independent
        # fd4 is passed to custom read-only callbacks. Never invoke the worker.
        rw = os.open(image, os.O_RDWR | os.O_NOFOLLOW)
        valid_image(rw, image, lease['identity'])
        admission_code, admission, admission_error = probe(Path(build['probe']), admission_dir, rw, ro)
        valid_image(ro, image, lease['identity']); valid_image(rw, image, lease['identity'])
        after = sha(image)
        if after != before or admission['writeAttempts']:
            raise RuntimeError('Immutable admission changed the image')
        result = dict(status='inspected-clean-windows-return-without-mutation', case=CASE, nonce=NONCE,
            leaseSHA256=LEASE_SHA, beforeSHA256=before, afterSHA256=after, imageUnchanged=True,
            diagnosticExit=code, metadata=metadata, diagnosticStderr=error,
            admissionExit=admission_code, admission=admission, admissionStderr=admission_error,
            candidateBuild=build, diagnosticSourceSHA256=sha(diagnostic_source), diagnosticSHA256=sha(diagnostic),
            sourceSHA256=sha(Path(__file__)), physicalDeviceTouched=False, mounted=False)
        output = directory/'result.json'; output.write_text(json.dumps(result, indent=2)+'\n')
        print(json.dumps(dict(result=str(output), metadata=metadata, admission=admission, imageUnchanged=True)))
    finally:
        if rw is not None: os.close(rw)
        os.close(ro)


if __name__ == '__main__': main()
