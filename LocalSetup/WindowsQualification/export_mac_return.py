#!/usr/bin/env python3
"""Extract only a clean, closed, harness-owned Mac-origin Windows return.

No host mount, no arbitrary path/device argument, and no mutation of the
incoming leased partition. The new artifact is leased separately for inspection.
"""
import argparse
import hashlib
import importlib.util
import json
import os
import pathlib
import struct

spec = importlib.util.spec_from_file_location('owned_windows', pathlib.Path(__file__).with_name('owned_windows.py'))
w = importlib.util.module_from_spec(spec)
spec.loader.exec_module(w)

p = argparse.ArgumentParser()
p.add_argument('--run-owned-windows-fixture', action='store_true', required=True)
p.add_argument('--case', required=True)
a = p.parse_args()
if os.getuid() == 0:
    raise RuntimeError('Ordinary user only')
os.umask(0o077)
case = w.case_path(a.case)
m = json.loads((case / 'case.json').read_text())
if m['state'] != 'clean-exit' or m['phase'] != 'mac-origin-verify' or m['exitCode'] != 0:
    raise RuntimeError('Need a clean completed Mac-origin verification')
source_lease = json.loads((case / 'source-lease.json').read_text())
contract = w.MAC_ORIGIN_LEASES[m['fixtureLeaseKey']]
source = (w.ROOT / contract['lease']).parent / 'partition.raw'
if source_lease['path'] != str(source) or source_lease['nonce'] != m['nonce']:
    raise RuntimeError('Unexpected incoming lease')
w.regular(source, source_lease['identity'])
if w.sha(source) != m['beforePartitionSHA256'] or source_lease['sha256'] != m['beforePartitionSHA256']:
    raise RuntimeError('Incoming leased source changed')
events_path = case / 'mac-origin-verify-events.json'
if w.regular(events_path)['bytes'] > 1024 * 1024:
    raise RuntimeError('Oversized guest evidence')
events = json.loads(events_path.read_text())
for kind in ('begin', 'cleanOffline', 'success'):
    matches = [e for e in events if e.get('kind') == kind and e.get('value', {}).get('nonce') == m['nonce'] and e['value'].get('phase') == m['phase']]
    if len(matches) != 1:
        raise RuntimeError('Missing or ambiguous guest lifecycle evidence: ' + kind)
if [e['value']['count'] for e in events if e.get('kind') == 'verifiedBytes'] != [len(source_lease['expected'])]:
    raise RuntimeError('Expected corpus was not verified')
checks = [e['value'] for e in events if e.get('kind') == 'command' and e['value'].get('tool') == 'chkdsk.exe']
if len(checks) != 1 or checks[0]['arguments'] != ['T:'] or checks[0]['exitCode'] != 0 or 'found no problems' not in checks[0]['output'].lower():
    raise RuntimeError('Clean read-only Windows check was not proven')
dirty = [e['value'] for e in events if e.get('kind') == 'command' and e['value'].get('arguments') == ['dirty', 'query', 'T:']]
if len(dirty) != 1 or dirty[0]['exitCode'] != 0 or 'is not dirty' not in dirty[0]['output'].lower():
    raise RuntimeError('Windows dirty bit is not proven clear')
new_entries = [e['value'] for e in events if e.get('kind') == 'windowsFinalWrite']
expected_data = ('Written by the genuine Windows NTFS driver after verifying Mac-origin files\r\n' + m['nonce'] + '\r\n').encode()
expected_new = {'path': 'WindowsRoundTrip.txt', 'bytes': len(expected_data), 'sha256': hashlib.sha256(expected_data).hexdigest()}
if new_entries != [expected_new]:
    raise RuntimeError('Unexpected Windows return-file evidence')
raw = case / 'fixture.raw'
w.regular(raw, m['fixture'])
if w.sha(raw) != m['fixtureSHA256']:
    raise RuntimeError('Closed whole-image bytes changed')
offset, length = m['partitionOffset'], m['partitionBytes']
if offset != 1048576 or length != contract['bytes'] or m['beforePartitionSHA256'] != contract['sha256'] or m['nonce'] != contract['nonce']:
    raise RuntimeError('Unexpected owned return extent')
w.space(length)
out = case / 'partition-after-windows.raw'
with raw.open('rb') as data:
    mbr = data.read(512)
    entries = [mbr[446 + i * 16:462 + i * 16] for i in range(4)]
    used = [e for e in entries if e[4]]
    if mbr[510:] != b'\x55\xaa' or len(used) != 1 or used[0][4] != 7 or struct.unpack_from('<II', used[0], 8) != (offset // 512, length // 512):
        raise RuntimeError('Windows changed the reviewed partition geometry')
    data.seek(offset)
    with out.open('xb') as target:
        remaining = length
        while remaining:
            block = data.read(min(4 * 1024 ** 2, remaining))
            if not block:
                raise RuntimeError('Truncated return extent')
            if block == bytes(len(block)):
                target.seek(len(block), 1)
            else:
                target.write(block)
            remaining -= len(block)
        target.truncate(length)
        target.flush()
        os.fsync(target.fileno())
if w.sha(raw) != m['fixtureSHA256'] or w.sha(source) != source_lease['sha256']:
    raise RuntimeError('Source bytes changed during immutable extraction')
lease = {
    'schema': 1, 'holder': 'existing_mount_next',
    'state': 'available-for-immutable-admission-and-readonly-verification',
    'nonce': m['nonce'], 'case': m['case'], 'path': str(out),
    'identity': w.regular(out), 'sha256': w.sha(out),
    'label': source_lease['label'], 'expected': source_lease['expected'] + [expected_new],
    'windowsNormalOffline': True, 'windowsNormalShutdown': True, 'qemuExitCode': 0,
    'guestEvidence': str(events_path), 'guestEvidenceSHA256': w.sha(events_path),
    'wholeImageSHA256': m['fixtureSHA256'],
    'incomingSourceUnchanged': True, 'incomingSourceSHA256': source_lease['sha256'],
    'scope': 'Five Mac-origin default streams verified; Windows wrote one new default stream; no format or repair. Metadata preservation and renewed writable admission are separate checks.'
}
w.write_json(case / 'windows-return-lease.json', lease)
w.write_json(case / 'incoming-lease-release.json', {
    'schema': 1, 'nonce': m['nonce'], 'path': str(source), 'identity': source_lease['identity'],
    'sha256': source_lease['sha256'], 'allDescriptorsClosed': True, 'unchanged': True,
    'guestUsedSeparateCopy': True, 'result': 'Windows clean check passed on separate copy; original lease returned unchanged'
})
m['state'] = 'leased-windows-return'
w.write_json(case / 'case.json', m)
print(json.dumps({'lease': str(case / 'windows-return-lease.json'), 'sha256': lease['sha256']}))
