#!/usr/bin/env python3
"""Export a closed owned TxF observation clone for immutable comparison only."""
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
p.add_argument('--prepare-owned-txf-observation', action='store_true', required=True)
p.add_argument('--case', required=True)
a = p.parse_args()
if os.getuid() == 0:
    raise RuntimeError('Ordinary user only')
os.umask(0o077)
case = w.case_path(a.case)
state = json.loads((case / 'case.json').read_text())
if state['state'] != 'clean-exit' or state['phase'] != 'txf-observe' or state['exitCode'] != 0:
    raise RuntimeError('Observation guest did not close cleanly')
if state['beforeFixtureSHA256'] != '3c187129b5fc7f5a0510f6e73c8031f34d47e9dafbfff894f7601dde5b72806a':
    raise RuntimeError('Observation is not the pinned independent Windows clone')
event_path = case / 'txf-observe-events.json'
if w.regular(event_path)['bytes'] > 1024 * 1024:
    raise RuntimeError('Oversized observation evidence')
events = json.loads(event_path.read_text())
for kind in ('begin', 'cleanOffline', 'success'):
    found = [e for e in events if e.get('kind') == kind
             and e.get('value', {}).get('nonce') == state['nonce']
             and e['value'].get('phase') == 'txf-observe']
    if len(found) != 1:
        raise RuntimeError('Missing unique nonce-bound completion evidence')
if any(e.get('kind') == 'failure' and e['value'].get('message') != 'Seed identity/phase mismatch' for e in events):
    raise RuntimeError('Observation contains a guest failure')
verified = [e['value'] for e in events if e.get('kind') == 'verifiedBytes']
if verified != [{'count': 66}]:
    raise RuntimeError('Original Windows corpus was not verified')
commands = [e['value'] for e in events if e.get('kind') == 'command']
if len(commands) != 2:
    raise RuntimeError('Expected exactly the dirty query and read-only check')
if not any(e['tool'] == 'fsutil.exe' and e['arguments'] == ['dirty', 'query', 'T:']
           and e['exitCode'] == 0 and 'is not dirty' in e['output'].lower() for e in commands):
    raise RuntimeError('Clear dirty state is not proven')
if not any(e['tool'] == 'chkdsk.exe' and e['arguments'] == ['T:']
           and e['exitCode'] == 0 and 'found no problems' in e['output'].lower() for e in commands):
    raise RuntimeError('Read-only Windows check did not pass')
observations = [e['value'] for e in events if e.get('kind') == 'windowsTxFObservation']
if len(observations) != 1 or observations[0]['QueryRMStructureBytes'] != 176 or observations[0]['MetadataStructureBytes'] != 48:
    raise RuntimeError('Public SDK structure layout is not proven')
if observations[0]['MutationRequested'] is not False or observations[0]['WritableAdmission'] is not False:
    raise RuntimeError('Observation scope mismatch')
if len(observations[0]['Observations']) != 4:
    raise RuntimeError('Incomplete fixed public query set')
raw = case / 'fixture.raw'
w.regular(raw, state['fixture'])
if state['fixture']['bytes'] != w.GiB or w.sha(raw) != state['fixtureSHA256']:
    raise RuntimeError('Closed whole image changed')
offset, length = 1048576, 1071644672
with raw.open('rb') as source:
    mbr = source.read(512)
    entries = [mbr[446 + i * 16:462 + i * 16] for i in range(4)]
    used = [entry for entry in entries if entry[4]]
    if mbr[510:] != b'\x55\xaa' or len(used) != 1 or used[0][4] != 7:
        raise RuntimeError('Unexpected owned MBR layout')
    start, sectors = struct.unpack_from('<II', used[0], 8)
    if (start * 512, sectors * 512) != (offset, length):
        raise RuntimeError('Owned partition extent changed')
    source.seek(offset)
    if source.read(512)[3:11] != b'NTFS    ':
        raise RuntimeError('Expected an NTFS return extent')
    source.seek(offset)
    output = case / 'txf-observed-partition.raw'
    w.space(length)
    with output.open('xb') as target:
        remaining = length
        while remaining:
            block = source.read(min(4 * 1024**2, remaining))
            if not block:
                raise RuntimeError('Truncated owned return extent')
            if block == bytes(len(block)):
                target.seek(len(block), 1)
            else:
                target.write(block)
            remaining -= len(block)
        target.truncate(length)
        target.flush()
        os.fsync(target.fileno())
if w.sha(raw) != state['fixtureSHA256']:
    raise RuntimeError('Closed whole image changed during export')
lease = {
    'schema': 1, 'case': case.name, 'nonce': state['nonce'],
    'image': str(output), 'identity': w.regular(output), 'imageSHA256': w.sha(output),
    'partitionOffset': offset, 'partitionBytes': length,
    'beforeWholeSHA256': state['beforeFixtureSHA256'], 'afterWholeSHA256': state['fixtureSHA256'],
    'eventsSHA256': w.sha(event_path),
    'scope': 'Exclusive immutable metadata comparison only; no writable mount, repair or admission inference',
    'holder': 'existing_mount_next'
}
w.write_json(case / 'txf-observation-lease.json', lease)
portable = {
    'schema': 1, 'scope': lease['scope'], 'lease': lease, 'events': events,
    'harness': json.loads((case / 'txf-observe-harness-identity.json').read_text()),
    'exporterSHA256': w.sha(pathlib.Path(__file__))
}
evidence_dir = w.SOURCE / 'Evidence'
evidence_dir.mkdir(exist_ok=True)
record = evidence_dir / ('windows-txf-' + case.name + '.json')
w.write_json(record, portable)
state['state'] = 'leased-readonly-observation'
w.write_json(case / 'case.json', state)
print(json.dumps({'lease': str(case / 'txf-observation-lease.json'),
                  'imageSHA256': lease['imageSHA256'],
                  'portableEvidence': str(record), 'portableEvidenceSHA256': w.sha(record)}))
