#!/usr/bin/env python3
"""Import one explicitly leased test artifact into a new owned MBR container.
There is no arbitrary image/device-path argument and no mutation of the source.
"""
import argparse,importlib.util,json,os,pathlib,secrets,struct,subprocess,time,uuid,xml.etree.ElementTree as ET
spec=importlib.util.spec_from_file_location('owned_windows',pathlib.Path(__file__).with_name('owned_windows.py'));w=importlib.util.module_from_spec(spec);spec.loader.exec_module(w)
p=argparse.ArgumentParser();p.add_argument('--run-owned-windows-fixture',action='store_true',required=True);p.add_argument('--system-case',required=True);p.add_argument('--fixture',choices=sorted(w.MAC_ORIGIN_LEASES),required=True);a=p.parse_args()
contract=w.MAC_ORIGIN_LEASES[a.fixture];PIN=contract['sha256'];NONCE=contract['nonce'];partition_bytes=contract['bytes']
if os.getuid()==0:raise RuntimeError('Ordinary user only')
os.umask(0o077);w.space(2*w.GiB)
lease_path=w.ROOT/contract['lease']
if w.regular(lease_path)['bytes']>512*1024:raise RuntimeError('Oversized explicit lease')
lease=json.loads(lease_path.read_text());source=lease_path.parent/'partition.raw'
if lease['schema']!=1 or lease['holder']!='finder_integration' or lease['state']!='available-for-windows-no-format-verification' or lease['nonce']!=NONCE or lease['path']!=str(source) or lease['sha256']!=PIN or lease['normalUnmount'] is not True or lease['workerExited'] is not True:raise RuntimeError('Concrete lease mismatch')
w.regular(source,lease['identity'])
if lease['identity']['bytes']!=partition_bytes or w.sha(source)!=PIN:raise RuntimeError('Leased bytes changed')
receipt=w.ROOT/contract['receipt']
if str(receipt)!=lease['sourceResult'] or w.regular(receipt)['bytes']>1024**2 or w.sha(receipt)!=lease['sourceResultSHA256']:raise RuntimeError('Source lifecycle receipt mismatch')
if 'blockReceipt' in contract:
    block_receipt=w.ROOT/contract['blockReceipt']
    if lease['normalFixtureDetach'] is not True or lease['blockReceipt']!=str(block_receipt) or w.regular(block_receipt)['bytes']>1024**2 or w.sha(block_receipt)!=lease['blockReceiptSHA256']:raise RuntimeError('Block fixture did not detach with matching evidence')
expected=lease['expected'];seen=set()
if len(expected)!=5:raise RuntimeError('Unexpected concrete corpus')
for e in expected:
    name=e['path'];digest=e['sha256']
    if not isinstance(name,str) or name.startswith('/') or '\\' in name or ':' in name or '\0' in name or any(c in ('','.','..') for c in name.split('/')) or name in seen or len(name)>1000 or len(digest)!=64 or any(c not in '0123456789abcdef' for c in digest) or not isinstance(e['bytes'],int) or not 0<=e['bytes']<=268435456:raise RuntimeError('Invalid expected file')
    seen.add(name)
with source.open('rb') as f:
    boot=f.read(512)
    if boot[3:11]!=b'NTFS    ' or struct.unpack_from('<H',boot,11)[0]!=512 or boot[13]!=8 or struct.unpack_from('<b',boot,64)[0]!=-10:raise RuntimeError('Unexpected leased NTFS geometry')
system_case=w.case_path(a.system_case);system_state=json.loads((system_case/'case.json').read_text())
if system_state['state']!='clean-exit' or system_state['phase']!='flag-experiment' or system_state['exitCode']!=0:raise RuntimeError('System image is not a closed harness-owned Windows guest')
w.regular(system_case/'system.qcow2',system_state['system'])
case=w.BASE/'cases'/str(uuid.uuid4());case.mkdir(mode=0o700)
subprocess.run(['/bin/cp','-c',str(system_case/'system.qcow2'),str(case/'system.qcow2')],check=True)
with (case/'fixture.raw').open('xb') as target,source.open('rb') as data:
    target.truncate(w.GiB)
    mbr=bytearray(512);mbr[440:444]=secrets.token_bytes(4);mbr[446:462]=struct.pack('<B3sB3sII',0,b'\xfe\xff\xff',7,b'\xfe\xff\xff',2048,partition_bytes//512);mbr[510:512]=b'\x55\xaa';target.write(mbr);target.seek(1048576)
    while block:=data.read(4*1024**2):
        if block==bytes(len(block)):target.seek(len(block),1)
        else:target.write(block)
    target.flush();os.fsync(target.fileno())
if w.sha(source)!=PIN:raise RuntimeError('Source changed during immutable import')
tree=case/'seed';folder=tree/'TernDriveOwnedSeed';folder.mkdir(parents=True)
request={'schema':1,'nonce':NONCE,'phase':'mac-origin-verify','partitionBytes':partition_bytes,'label':lease['label'],'expected':expected}
w.write_json(folder/'request.json',request)
(folder/'mac_origin_verify.ps1').write_text((w.SOURCE/'mac_origin_verify.ps1').read_text(),encoding='utf-8-sig')
w.write_json(case/'guest-account.json',json.loads((system_case/'guest-account.json').read_text()))
cd=case/'seed-mac-origin.iso';subprocess.run(['/opt/homebrew/bin/xorriso','-as','mkisofs','-quiet','-J','-r','-V','TDWINSEED','-o',str(cd),str(tree)],check=True)
w.write_json(case/'source-lease.json',lease)
m={'schema':1,'case':case.name,'nonce':NONCE,'phase':'mac-origin-verify','createdAt':time.time(),'isoSHA256':w.ISO_SHA256,'fixture':w.regular(case/'fixture.raw'),'system':w.regular(case/'system.qcow2'),'seed':cd.name,'state':'ready','systemClonedFrom':system_case.name,'fixtureLeaseKey':a.fixture,'partitionOffset':1048576,'partitionBytes':partition_bytes,'beforePartitionSHA256':PIN,'beforeFixtureSHA256':w.sha(case/'fixture.raw')}
w.write_json(case/'case.json',m);print(case.name)
