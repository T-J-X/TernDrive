#!/usr/bin/env python3
"""Owned-image-only descriptor exclusion proof; no formatter or writable mount."""
import argparse
import errno
import fcntl
import importlib.util
import json
import os
from pathlib import Path
import stat
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run-owned-dual-pin', action='store_true', required=True)
    parser.parse_args()
    if os.getuid() == 0 or os.getuid() != os.geteuid():
        raise SystemExit('Ordinary-user owned-image proof only')
    root = Path(__file__).resolve().parents[3]
    spec = importlib.util.spec_from_file_location('owned_fixture', root / 'Tests/ProviderQualification/Native/qualify_owned_images.py')
    native = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(native)
    directory = Path(tempfile.mkdtemp(prefix='existing-dual-pin-', dir=root / '.local/NTFS'))
    directory.chmod(0o700)
    fixture = None
    held = []
    report = {'physicalDeviceTouched': False, 'cases': []}
    try:
        fixture = native.OwnedImage.create_formatted(directory, 'ExFAT')
        fixture.attach()
        partition = fixture.volume('QUALIFY')
        fixture.revalidate(partition)
        whole = os.open('/dev/r' + fixture.whole[5:], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        held.append(whole)
        write = os.open(partition, os.O_RDWR | os.O_EXLOCK | os.O_NOFOLLOW | os.O_NONBLOCK)
        held.append(write)
        fcntl.flock(write, fcntl.LOCK_UN)
        assert stat.S_ISBLK(os.fstat(write).st_mode)
        for node in (partition, '/dev/r' + partition[5:]):
            fixture.revalidate(partition)
            try:
                read = os.open(node, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            except OSError as error:
                report['cases'].append({'nodeKind': 'block' if node == partition else 'raw', 'opened': False, 'errno': error.errno})
                if error.errno != errno.EBUSY:
                    raise
            else:
                try:
                    assert os.fstat(read).st_rdev == os.fstat(write).st_rdev or node != partition
                    report['cases'].append({'nodeKind': 'block' if node == partition else 'raw', 'opened': True})
                finally:
                    os.close(read)
        report['status'] = 'passed'
    finally:
        for descriptor in reversed(held):
            os.close(descriptor)
        (directory / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        if fixture is not None:
            fixture.finish()
            report['cleanup'] = True
        (directory / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
        print(json.dumps({'report': str(directory / 'report.json'), **report}))


if __name__ == '__main__':
    main()
