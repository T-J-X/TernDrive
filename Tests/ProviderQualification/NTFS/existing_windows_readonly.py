#!/usr/bin/env python3
"""Opt-in read-only proof of either exact, separately leased Windows corpus."""
import argparse
from datetime import datetime, timezone
import errno
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import stat
import subprocess
import tempfile
import time
import native_xattrs_finder as base
from native_volume_icon import ICON, ICON_SHA
from existing_admission import candidate, sha
import existing_windows_lease as original
import existing_windows_return as returned


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    selection = parser.add_mutually_exclusive_group(required=True)
    selection.add_argument('--verify-leased-windows-readonly', action='store_true')
    selection.add_argument('--verify-clean-windows-return-readonly', action='store_true')
    parser.add_argument('--signed-local1', action='store_true')
    arguments = parser.parse_args()
    if not os.getuid() or os.getuid() != os.geteuid() or os.getgid() != os.getegid():
        raise SystemExit('Ordinary matching credentials required')
    if arguments.verify_clean_windows_return_readonly:
        CASE, NONCE, CASE_ROOT, IMAGE_SHA = returned.CASE, returned.NONCE, returned.CASE_ROOT, returned.IMAGE_SHA
        lease, image = returned.load_lease()
        lease_path = CASE_ROOT/'windows-return-lease.json'
        events_path = Path(lease['guestEvidence'])
        manifest = lease['expected']
        if len(manifest) != 6:
            raise RuntimeError('Exact six-file return corpus required')
        pass_status = 'passed-clean-windows-return-readonly-six-file-subset'
    else:
        CASE, NONCE, CASE_ROOT, IMAGE_SHA = original.CASE, original.NONCE, original.CASE_ROOT, original.IMAGE_SHA
        lease_path = CASE_ROOT/'lease.json'
        lease = json.loads(lease_path.read_text())
        image = CASE_ROOT/'partition.raw'
        if (lease.get('case') != CASE or lease.get('nonce') != NONCE or
                lease.get('holder') != 'existing_mount_next' or
                lease.get('state') != 'available-for-inspection' or
                lease.get('path') != str(image) or lease.get('sha256') != IMAGE_SHA or
                image.resolve() != image):
            raise RuntimeError('Exact exclusive lease required')
        events_path = CASE_ROOT/'initialize-events.json'
        events = json.loads(events_path.read_text())
        manifests = [event['value'] for event in events if event.get('kind') == 'manifest']
        if len(manifests) != 1 or len(manifests[0]) != 66:
            raise RuntimeError('Exact Windows corpus required')
        manifest = manifests[0]
        pass_status = 'passed-genuine-windows-readonly-66-file-subset'
    names = set()
    for entry in manifest:
        name = entry['path']; parts = PurePosixPath(name).parts
        if (not parts or (not arguments.verify_clean_windows_return_readonly and parts[0] != 'WindowsOrigin') or name in names or
                any(part in ('', '.', '..', '/') for part in name.split('/')) or
                '\\' in name or '\x00' in name or not 0 < entry['bytes'] <= 8388608 or
                len(entry['sha256']) != 64):
            raise RuntimeError('Invalid bounded corpus entry')
        names.add(name)
    build = candidate(arguments.signed_local1)
    if sha(ICON) != ICON_SHA:
        raise RuntimeError('Reviewed icon differs')
    fixture = Path(tempfile.mkdtemp(prefix='fixture-windows-readonly-', dir=base.SCRATCH))
    mountpoint = fixture/'mount'; mountpoint.mkdir(mode=0o700)
    control = fixture/'snapshot'
    identity = lease['identity']
    fd = root_fd = None
    worker = None
    captured = row = None
    result = dict(status='started', case=CASE, nonce=NONCE, partitionIdentity=identity,
                  startedAtUTC=datetime.now(timezone.utc).isoformat(),
                  candidateBuild=build, sourceSHA256=sha(Path(__file__)),
                  snapshotSourceSHA256=sha(Path(__file__).with_name('existing_windows_snapshot.c')),
                  leaseSHA256=sha(lease_path),
                  windowsEventsSHA256=sha(events_path),
                  returnLeaseValidatorSHA256=sha(Path(returned.__file__)),
                  userID=os.getuid(), host=subprocess.check_output(['/usr/bin/sw_vers'], text=True),
                  requestedReadOnly=True, physicalDeviceTouched=False, files=[])

    def valid_image():
        for value in (os.fstat(fd), image.stat(follow_symlinks=False)):
            if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid() or
                    value.st_nlink != 1 or (value.st_dev, value.st_ino, value.st_size) !=
                    (identity['device'], identity['inode'], identity['bytes'])):
                raise RuntimeError('Leased image identity changed')

    def snapshot():
        valid_image()
        return json.loads(subprocess.check_output([str(control), 'read-only'], env=base.ENV, pass_fds=(3,)))

    def valid_mount():
        if worker.poll() is not None or base.mount_row(mountpoint) != row or snapshot() != captured:
            raise RuntimeError('Read-only mounted identity changed')

    def read_file(entry):
        valid_mount()
        directory = os.dup(root_fd)
        leaf = None
        try:
            parts = entry['path'].split('/')
            for part in parts[:-1]:
                next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
                os.close(directory); directory = next_fd
                if os.fstat(directory).st_dev != captured['mountDevice']:
                    raise RuntimeError('Directory left mounted filesystem')
            leaf = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
            value = os.fstat(leaf)
            if (not stat.S_ISREG(value.st_mode) or value.st_dev != captured['mountDevice'] or
                    value.st_size != entry['bytes']):
                raise RuntimeError('Corpus file type, identity or size differs')
            digest = hashlib.sha256(); count = 0
            while count < value.st_size:
                data = os.read(leaf, min(1048576, value.st_size-count))
                if not data:
                    raise RuntimeError('Unexpected file EOF')
                digest.update(data); count += len(data)
            if os.read(leaf, 1) or digest.hexdigest() != entry['sha256']:
                raise RuntimeError('Windows file bytes differ: '+entry['path'])
            result['files'].append(dict(entry, passed=True))
        finally:
            if leaf is not None:
                os.close(leaf)
            os.close(directory)
        valid_mount()

    def unmount():
        nonlocal root_fd
        valid_mount()
        if root_fd is not None:
            os.close(root_fd); root_fd = None
        completed = subprocess.run(['/usr/sbin/diskutil', 'unmount', str(mountpoint)],
                                   env=base.ENV, capture_output=True, text=True)
        result['unmount'] = dict(exit=completed.returncode, stdout=completed.stdout, stderr=completed.stderr)
        if completed.returncode or base.mount_row(mountpoint):
            raise RuntimeError('Normal unmount failed; preserve owned worker')
        result['workerExit'] = worker.wait(timeout=15)
        result['normalUnmount'] = result['workerExit'] == 0
        if not result['normalUnmount']:
            raise RuntimeError('Worker exit was abnormal')

    try:
        subprocess.run(['/usr/bin/xcrun', 'clang', '-Wall', '-Wextra', '-Werror',
                        '-DOWNED_MOUNT='+json.dumps(str(mountpoint)),
                        '-DOWNED_IMAGE='+json.dumps(str(image)),
                        str(Path(__file__).with_name('existing_windows_snapshot.c')), '-o', str(control)],
                       env=base.ENV, check=True)
        fd = os.open(image, os.O_RDONLY | os.O_NOFOLLOW)
        if fd != 3:
            raise RuntimeError('Exact inherited fd3 required')
        valid_image(); result['beforeSHA256'] = sha(image)
        if result['beforeSHA256'] != IMAGE_SHA:
            raise RuntimeError('Leased pristine bytes differ')
        options = (f'ro,norecover,no_def_opts,no_detach,windows_names,nosuid,nodev,noexec,'
                   f'uid={os.getuid()},gid={os.getgid()},fmask=0177,dmask=0077,'
                   'usermapping=/dev/null,local,native_xattr,streams_interface=openxattr,'
                   f'volname=Windows NTFS Readonly,volicon={ICON}')
        result['options'] = options
        if sha(Path(build['worker'])) != build['workerSHA256'] or base.mount_row(mountpoint):
            raise RuntimeError('Worker or mountpoint changed')
        with (fixture/'worker.log').open('xb') as output:
            worker = subprocess.Popen([build['worker'], '-o', options, '/dev/fd/3', str(mountpoint)],
                                      env=base.ENV, pass_fds=(3,), stdin=subprocess.DEVNULL,
                                      stdout=output, stderr=output, start_new_session=True)
        result['workerPID'] = worker.pid
        deadline = time.monotonic()+30
        while time.monotonic() < deadline:
            row = base.mount_row(mountpoint)
            if row or worker.poll() is not None:
                break
            time.sleep(.1)
        if not row or worker.poll() is not None:
            raise RuntimeError('Read-only mount did not become live')
        captured = snapshot(); result['mountSnapshot'] = captured
        root_fd = os.open(mountpoint, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        valid_mount()
        for entry in manifest:
            read_file(entry)
        try:
            unexpected = os.open('must-not-create', os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW,
                                 0o600, dir_fd=root_fd)
            os.close(unexpected)
            raise RuntimeError('Read-only mount permitted creation')
        except OSError as error:
            if error.errno != errno.EROFS:
                raise
            result['createRefusedEROFS'] = True
        unmount(); valid_image(); result['afterSHA256'] = sha(image)
        if result['afterSHA256'] != result['beforeSHA256']:
            raise RuntimeError('Read-only whole-image hash changed')
        result['imageUnchanged'] = True
        result['status'] = pass_status
    except BaseException as error:
        result.update(status='failed', error=repr(error))
    finally:
        if worker is not None and worker.poll() is None and captured is not None and base.mount_row(mountpoint):
            try:
                unmount()
            except Exception as error:
                result['cleanupError'] = repr(error)
        for descriptor in (root_fd, fd):
            if descriptor is not None:
                os.close(descriptor)
        result['remainingMount'] = base.mount_row(mountpoint)
        result['workerPreservedIfAlive'] = worker is not None and worker.poll() is None
        result['workerExited'] = worker is not None and worker.poll() is not None
        (fixture/'result.json').write_text(json.dumps(result, indent=2)+'\n')
        with (CASE_ROOT/('macos-readonly-'+fixture.name+'.json')).open('x') as output:
            output.write(json.dumps(result, indent=2)+'\n')
        print(json.dumps(dict(status=result['status'], result=str(fixture/'result.json'),
                              files=len(result['files']), remainingMount=result['remainingMount'],
                              workerPreservedIfAlive=result['workerPreservedIfAlive'])))
    if result['status'] != pass_status or result['remainingMount'] or result['workerPreservedIfAlive']:
        raise SystemExit(1)


if __name__ == '__main__':
    main()
