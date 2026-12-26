#!/usr/bin/env python3
"""Export only a clean, closed owned Windows BitLocker partition and metadata."""
import argparse
import hashlib
import importlib.util
import json
import os
import pathlib
import stat
import struct
import uuid
import zlib

spec=importlib.util.spec_from_file_location('owned_windows',pathlib.Path(__file__).with_name('owned_windows.py'))
w=importlib.util.module_from_spec(spec);spec.loader.exec_module(w)
p=argparse.ArgumentParser();p.add_argument('--run-owned-bitlocker-fixture',action='store_true',required=True);p.add_argument('--case',required=True);a=p.parse_args()
if os.getuid()==0:raise RuntimeError('Ordinary user only')
os.umask(0o077)
case=w.case_path(a.case);m=json.loads((case/'case.json').read_text())
if m['state']!='clean-exit' or m['phase']!='bitlocker-initialize' or m['exitCode']!=0:raise RuntimeError('Encrypted guest fixture did not close cleanly')
fixture_id=uuid.UUID(m['bitLockerFixtureID'])
events_path=case/'bitlocker-initialize-events.json'
if w.regular(events_path)['bytes']>1024*1024:raise RuntimeError('Oversized guest evidence')
events=json.loads(events_path.read_text())
for kind in ('begin','cleanOffline','success'):
    matches=[e['value'] for e in events if e.get('kind')==kind and e.get('value',{}).get('nonce')==m['nonce'] and e['value'].get('phase')==m['phase']]
    if len(matches)!=1:raise RuntimeError('Missing unique encrypted guest completion record')
    if kind=='success' and (matches[0]['fixtureID']!=str(fixture_id) or matches[0]['encryptionMethod']!='XtsAes128' or matches[0]['protection']!='On'):raise RuntimeError('Guest encryption state mismatch')
if any(e.get('kind')=='failure' and e.get('value',{}).get('message')!='Seed identity/phase mismatch' for e in events):raise RuntimeError('Encrypted fixture has a recorded failure')
checks=[e['value'] for e in events if e.get('kind')=='command' and e['value'].get('tool')=='chkdsk.exe']
if len(checks)!=2 or any(e['arguments']!=['T:'] or e['exitCode']!=0 or 'found no problems' not in e['output'].lower() for e in checks):raise RuntimeError('Both Windows filesystem checks must pass without repair')
dirty=[e['value'] for e in events if e.get('kind')=='command' and e['value'].get('arguments')==['dirty','query','T:']]
if len(dirty)!=1 or dirty[0]['exitCode']!=0 or 'is not dirty' not in dirty[0]['output'].lower():raise RuntimeError('Dirty bit is not proven clear')
partitions=[e['value'] for e in events if e.get('kind')=='partition']
offset,length=33554432,268435456
if len(partitions)!=1 or partitions[0]['offset']!=offset or partitions[0]['bytes']!=length:raise RuntimeError('Unexpected guest encrypted extent')
manifests=[e['value'] for e in events if e.get('kind')=='manifest']
if len(manifests)!=1 or len(manifests[0])!=2:raise RuntimeError('Unexpected encrypted corpus')
text_data=('Owned Windows BitLocker fixture\r\n'+str(fixture_id)+'\r\n').encode()
expected=[{'relativePath':'hello.txt','bytes':len(text_data),'sha256':hashlib.sha256(text_data).hexdigest()},
          {'relativePath':'payload.bin','bytes':1048576,'sha256':hashlib.sha256(bytes(range(256))*4096).hexdigest()}]
if sorted(manifests[0],key=lambda e:e['relativePath'])!=expected:raise RuntimeError('Guest manifest does not match the deterministic corpus')
raw=case/'fixture.raw';w.regular(raw,m['fixture'])
if m['fixture']['bytes']!=w.GiB or w.sha(raw)!=m['fixtureSHA256']:raise RuntimeError('Closed encrypted whole image changed')
with raw.open('rb') as source:
    protective=source.read(512)
    if protective[510:]!=b'\x55\xaa' or protective[450]!=0xee:raise RuntimeError('Missing protective MBR')
    header=bytearray(source.read(512))
    header_size=struct.unpack_from('<I',header,12)[0]
    if header[:8]!=b'EFI PART' or not 92<=header_size<=512:raise RuntimeError('Invalid primary GPT header')
    expected_crc=struct.unpack_from('<I',header,16)[0];struct.pack_into('<I',header,16,0)
    if zlib.crc32(header[:header_size])!=expected_crc:raise RuntimeError('Primary GPT header checksum mismatch')
    current,backup,first,last=struct.unpack_from('<QQQQ',header,24)
    entries_lba,count,entry_size,entries_crc=struct.unpack_from('<QIII',header,72)
    if current!=1 or backup!=w.GiB//512-1 or not 34<=first<last<backup or entries_lba!=2 or not 1<=count<=128 or entry_size!=128:raise RuntimeError('GPT bounds are outside the owned fixture')
    source.seek(entries_lba*512);entries=source.read(count*entry_size)
    if len(entries)!=count*entry_size or zlib.crc32(entries)!=entries_crc:raise RuntimeError('GPT entries checksum mismatch')
    extents=[];data_extents=[]
    for i in range(count):
        entry=entries[i*entry_size:(i+1)*entry_size]
        if entry[:16]==bytes(16):continue
        type_id=str(uuid.UUID(bytes_le=entry[:16]));start,end=struct.unpack_from('<QQ',entry,32)
        if not first<=start<=end<=last:raise RuntimeError('GPT partition is out of bounds')
        extents.append((start,end))
        if type_id=='ebd0a0a2-b9e5-4433-87c0-68b6b72699c7':data_extents.append((start*512,(end-start+1)*512))
        elif type_id!='e3c9e316-0b5c-4db8-817d-f92df00215ae':raise RuntimeError('Unexpected GPT partition type')
    extents.sort()
    if len(extents)>2 or any(a[1]>=b[0] for a,b in zip(extents,extents[1:])) or data_extents!=[(offset,length)]:raise RuntimeError('Unexpected encrypted partition layout')
    source.seek(offset)
    if source.read(512)[3:11]!=b'-FVE-FS-':raise RuntimeError('The return is not a BitLocker partition')
    root=w.ROOT/'.local/BitLocker'
    broker=root/('k-'+fixture_id.hex[:12]);endpoint=broker/'cred.sock'
    if broker.is_symlink() or broker.resolve()!=broker or broker.stat().st_uid!=os.getuid() or broker.stat().st_mode&0o077:raise RuntimeError('Private broker directory mismatch')
    info=endpoint.lstat()
    if not stat.S_ISSOCK(info.st_mode) or info.st_uid!=os.getuid() or info.st_mode&0o077:raise RuntimeError('Credential broker is unavailable')
    directory=root/('encrypted-fixture-'+str(fixture_id));directory.mkdir(mode=0o700)
    image=directory/'partition.img';w.space(length)
    source.seek(offset)
    with image.open('xb') as target:
        remaining=length
        while remaining:
            block=source.read(min(4*1024**2,remaining))
            if not block:raise RuntimeError('Truncated encrypted extent')
            if block==bytes(len(block)):target.seek(len(block),1)
            else:target.write(block)
            remaining-=len(block)
        target.truncate(length);target.flush();os.fsync(target.fileno())
if w.sha(raw)!=m['fixtureSHA256']:raise RuntimeError('Closed image changed during extraction')
w.regular(image)
record={'schema':1,'fixtureID':str(fixture_id),'image':str(image),'imageSHA256':w.sha(image),
        'brokerDirectory':str(broker),'files':[{'relativePath':e['relativePath'],'sha256':e['sha256']} for e in expected],
        'guestCleanShutdown':True}
w.write_json(directory/'fixture.json',record)
w.write_json(case/'bitlocker-export-evidence.json',{'schema':1,'fixtureRecord':str(directory/'fixture.json'),'fixtureRecordSHA256':w.sha(directory/'fixture.json'),'imageIdentity':w.regular(image),'imageSHA256':record['imageSHA256'],'wholeImageSHA256':m['fixtureSHA256'],'partitionOffset':offset,'partitionBytes':length,'guestEvidenceSHA256':w.sha(events_path),'qemuExitCode':0,'scope':'Owned Windows XTS-AES128 password-protected fixture; credential is only in the live private broker'})
m['state']='leased-encrypted-partition';w.write_json(case/'case.json',m)
print(json.dumps({'fixtureRecord':str(directory/'fixture.json'),'fixtureRecordSHA256':w.sha(directory/'fixture.json'),'imageSHA256':record['imageSHA256']}))
