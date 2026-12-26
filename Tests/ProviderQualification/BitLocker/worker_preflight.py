#!/usr/bin/env python3
"""Exercise the complete fixed worker argv against newly owned non-BDE data, without mounting."""
import argparse
import json
import os
from pathlib import Path
import resource
import tempfile
from mount_qualify import BASE, Child, sha

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--qualify-owned-worker-refusal', action='store_true', required=True)
    parser.add_argument('--build-record', type=Path, required=True)
    parser.add_argument('--build-record-sha256', required=True)
    args = parser.parse_args()
    assert os.getuid() and os.getuid() == os.geteuid()
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    record = args.build_record.resolve(strict=True)
    assert BASE in record.parents and sha(record) == args.build_record_sha256
    build = json.loads(record.read_text())
    worker = Path(build['worker'])
    assert worker == record.parent/'bin/terndrive-bitlocker-ro' and sha(worker) == build['workerSHA256']
    assert sha(record.parent/'lib/libfuse.2.dylib') == build['libfuseSHA256']
    assert sha(record.parent/'resources/NTFS.icns') == build['volumeIconSHA256']
    run = Path(tempfile.mkdtemp(prefix='worker-preflight-', dir=BASE)).resolve()
    mount = run/'mount'; mount.mkdir(mode=0o700)
    image = run/'invalid-bde.img'
    with image.open('xb') as stream: stream.truncate(16 * 1024 * 1024)
    before = sha(image)
    source = os.open(image, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    child = None
    try:
        payload = b'synthetic-invalid-image-test'
        frame = b'BDE1\x01\x00' + len(payload).to_bytes(2, 'big') + payload
        with (run/'worker.log').open('xb') as log:
            child = Child(worker, ['--source-fd=3', '--secret-fd=4', str(mount)], source, frame, log.fileno())
        status = child.wait(40)
    finally: os.close(source)
    output = (run/'worker.log').read_text()
    # Upstream returns 11 for syntax failures. Reaching the source adapter with
    # this invalid BDE fixture instead returns its access-refusal classification.
    assert status == 19 and 'Failed to mount' in output and 'Permission denied' in output
    assert not os.path.ismount(mount) and sha(image) == before
    report = {'schema': 1, 'passed': True, 'workerSHA256': sha(worker),
              'buildRecordSHA256': sha(record), 'sourceSHA256': before, 'workerExit': status,
              'sourceHashUnchanged': True, 'mounted': False, 'physicalDeviceTouched': False,
              'realCredentialUsed': False, 'workerLogSHA256': sha(run/'worker.log')}
    path = run/'report.json'; path.write_text(json.dumps(report, indent=2)+'\n')
    print(json.dumps({'report': str(path), 'reportSHA256': sha(path)}))

if __name__ == '__main__': main()
