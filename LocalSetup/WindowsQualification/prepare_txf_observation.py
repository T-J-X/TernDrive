#!/usr/bin/env python3
"""Create an independent owned Windows clone for fixed read-only TxF queries."""
import argparse,importlib.util,json,os,pathlib,secrets,subprocess,time,uuid
spec=importlib.util.spec_from_file_location('owned_windows',pathlib.Path(__file__).with_name('owned_windows.py'))
w=importlib.util.module_from_spec(spec);spec.loader.exec_module(w)
p=argparse.ArgumentParser();p.add_argument('--prepare-owned-txf-observation',action='store_true',required=True);p.parse_args()
if os.getuid()==0:raise RuntimeError('Ordinary user only')
os.umask(0o077);w.space(2*w.GiB)
original=w.case_path('8163318f-a0ea-4444-b439-414d0bdc664c')
system_case=w.case_path('b21b0a39-03e8-439b-a25a-2513350b082d')
system_state=json.loads((system_case/'case.json').read_text())
if system_state['state']!='clean-exit' or system_state['phase']!='flag-experiment' or system_state['exitCode']!=0:raise RuntimeError('Known system clone is not closed')
w.regular(system_case/'system.qcow2',system_state['system'])
pristine=original/'pristine-whole.raw';w.regular(pristine)
pin='3c187129b5fc7f5a0510f6e73c8031f34d47e9dafbfff894f7601dde5b72806a'
if w.sha(pristine)!=pin:raise RuntimeError('Pristine Windows whole image changed')
events=json.loads((original/'initialize-events.json').read_text())
manifests=[e['value'] for e in events if e.get('kind')=='manifest']
if len(manifests)!=1 or len(manifests[0])!=66:raise RuntimeError('Original corpus evidence unavailable')
module=w.SOURCE/'txf_queries.ps1'
if w.sha(module)!='e90587731a0d8d80bd028136c9b58c03d02ab3a1ba27276d6e22d5f7f48978f2':raise RuntimeError('Reviewed TxF query module changed; review before repinning')
case=w.BASE/'cases'/str(uuid.uuid4());case.mkdir(mode=0o700)
for source,target in ((pristine,case/'fixture.raw'),(system_case/'system.qcow2',case/'system.qcow2')):
    subprocess.run(['/bin/cp','-c',str(source),str(target)],check=True);w.regular(target)
if w.sha(case/'fixture.raw')!=pin or w.sha(pristine)!=pin:raise RuntimeError('Independent clone bytes mismatch')
folder=case/'seed'/'TernDriveOwnedSeed';folder.mkdir(parents=True)
request={'schema':1,'phase':'txf-observe','nonce':secrets.token_hex(24),'expected':manifests[0]}
w.write_json(folder/'request.json',request)
for name in ('txf_queries.ps1','txf_observe.ps1'):(folder/name).write_text((w.SOURCE/name).read_text(),encoding='utf-8-sig')
w.write_json(case/'guest-account.json',json.loads((system_case/'guest-account.json').read_text()))
cd=case/'seed-txf-observe.iso';subprocess.run(['/opt/homebrew/bin/xorriso','-as','mkisofs','-quiet','-J','-r','-V','TDWINSEED','-o',str(cd),str(folder.parent)],check=True)
w.write_json(case/'case.json',{'schema':1,'case':case.name,'nonce':request['nonce'],'phase':request['phase'],'createdAt':time.time(),'isoSHA256':w.ISO_SHA256,'fixture':w.regular(case/'fixture.raw'),'system':w.regular(case/'system.qcow2'),'seed':cd.name,'state':'ready','systemClonedFrom':system_case.name,'independentDataCloneOf':original.name,'beforeFixtureSHA256':pin})
print(case.name)
