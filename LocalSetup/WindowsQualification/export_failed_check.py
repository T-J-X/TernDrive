#!/usr/bin/env python3
"""Quarantine the one failed Windows check; never convert it to a clean pass."""
import argparse
import importlib.util
import json
import os
import pathlib
import struct

spec = importlib.util.spec_from_file_location('owned_windows', pathlib.Path(__file__).with_name('owned_windows.py'))
w = importlib.util.module_from_spec(spec)
spec.loader.exec_module(w)
p = argparse.ArgumentParser()
p.add_argument('--quarantine-owned-failed-check', action='store_true', required=True)
p.parse_args()
if os.getuid() == 0:
    raise RuntimeError('Ordinary user only')
os.umask(0o077)
case = w.case_path('664b027b-e912-4e23-9678-f473a1d943d9')
m = json.loads((case / 'case.json').read_text())
if m['state'] != 'uncertain-exit' or m['exitCode'] != 0 or m['phase'] != 'mac-origin-verify':
    raise RuntimeError('The failed guest must already have exited normally')
events_path = case / 'mac-origin-verify-events.json'
events = json.loads(events_path.read_text())
if any(e.get('kind') in ('success', 'cleanOffline') for e in events):
    raise RuntimeError('Unexpected success record for failed case')
checks = [e['value'] for e in events if e.get('kind') == 'command' and e['value'].get('tool') == 'chkdsk.exe']
if len(checks) != 1 or checks[0]['exitCode'] != 3 or checks[0]['arguments'] != ['T:'] or 'adjusting the size of the log file' not in checks[0]['output']:
    raise RuntimeError('Not the pinned failed log-size check')
source_lease = json.loads((case / 'source-lease.json').read_text())
source = w.ROOT / '.build/existing-ntfs-fixtures/windows-roundtrip-n6rjwvbg/partition.raw'
if source_lease['path'] != str(source) or source_lease['nonce'] != m['nonce']:
    raise RuntimeError('Incoming lease mismatch')
w.regular(source, source_lease['identity'])
if w.sha(source) != source_lease['sha256'] or source_lease['sha256'] != m['beforePartitionSHA256']:
    raise RuntimeError('Incoming partition changed')
raw = case / 'fixture.raw'
w.regular(raw, m['fixture'])
if w.sha(raw) != m['fixtureSHA256']:
    raise RuntimeError('Closed failed image changed')
out = case / 'quarantined-partition.raw'
offset, length = 1048576, 268435456
w.space(length)
with raw.open('rb') as data:
    mbr = data.read(512)
    used = [mbr[446 + i * 16:462 + i * 16] for i in range(4) if mbr[450 + i * 16]]
    if mbr[510:] != b'\x55\xaa' or len(used) != 1 or used[0][4] != 7 or struct.unpack_from('<II', used[0], 8) != (offset // 512, length // 512):
        raise RuntimeError('Changed partition geometry')
    data.seek(offset)
    with out.open('xb') as target:
        remaining = length
        while remaining:
            block = data.read(min(4 * 1024 ** 2, remaining))
            if not block:
                raise RuntimeError('Truncated extent')
            if block == bytes(len(block)):
                target.seek(len(block), 1)
            else:
                target.write(block)
            remaining -= len(block)
        target.truncate(length)
        target.flush()
        os.fsync(target.fileno())
if w.sha(raw) != m['fixtureSHA256'] or w.sha(source) != source_lease['sha256']:
    raise RuntimeError('Image changed during read-only extraction')
new_entries = [e['value'] for e in events if e.get('kind') == 'windowsFinalWrite']
lease = {
    'schema': 1, 'holder': 'existing_mount_next',
    'state': 'quarantined-for-immutable-diagnostics-only', 'qualified': False,
    'nonce': m['nonce'], 'path': str(out), 'identity': w.regular(out), 'sha256': w.sha(out),
    'partitionOffset': offset, 'partitionBytes': length,
    'expected': source_lease['expected'] + new_entries,
    'qemuExitCode': 0, 'shutdown': 'Explicit ordinary guest shutdown.exe /s /t 0 after script failure; no cleanOffline or success event',
    'guestEvidence': str(events_path), 'guestEvidenceSHA256': w.sha(events_path),
    'chkdsk': checks[0], 'incomingSourceUnchanged': True,
    'incomingSourceSHA256': source_lease['sha256'],
    'wholeImageSHA256': m['fixtureSHA256'],
    'afterFSInfo': None, 'afterFSInfoUnavailableReason': 'Guest shut down after failed check; no diagnostic reopen performed',
    'scope': 'No writable mount, repair or qualification authorized by this receipt. Immutable diagnostics only.'
}
w.write_json(case / 'quarantined-return-lease.json', lease)
w.write_json(case / 'incoming-lease-release.json', {
    'schema': 1, 'nonce': m['nonce'], 'path': str(source), 'identity': source_lease['identity'],
    'sha256': source_lease['sha256'], 'allDescriptorsClosed': True, 'unchanged': True,
    'guestUsedSeparateCopy': True, 'result': 'Windows check failed on separate copy; original lease returned unchanged'
})
print(json.dumps({'lease': str(case / 'quarantined-return-lease.json'), 'sha256': lease['sha256']}))
