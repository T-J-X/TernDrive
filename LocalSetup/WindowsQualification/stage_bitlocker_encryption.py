#!/usr/bin/env python3
"""Stage one new encrypted fixture only after the guest feature phase closes."""
import argparse,importlib.util,json,os,pathlib,secrets,subprocess
spec=importlib.util.spec_from_file_location('owned_windows',pathlib.Path(__file__).with_name('owned_windows.py'))
w=importlib.util.module_from_spec(spec);spec.loader.exec_module(w)
p=argparse.ArgumentParser();p.add_argument('--run-owned-bitlocker-fixture',action='store_true',required=True);p.add_argument('--case',required=True);a=p.parse_args()
if os.getuid()==0:raise RuntimeError('Ordinary user only')
os.umask(0o077);case=w.case_path(a.case);m=json.loads((case/'case.json').read_text())
if m['state']!='clean-exit' or m['phase']!='bitlocker-feature-enable' or m['exitCode']!=0:raise RuntimeError('Guest feature phase did not complete cleanly')
events=json.loads((case/'bitlocker-feature-enable-events.json').read_text())
after=[e['value'] for e in events if e.get('kind')=='featureAfter']
if len(after)!=1 or len(after[0])!=1 or after[0][0]['Name']!='BitLocker' or after[0][0]['Installed'] is not True:raise RuntimeError('Installed BitLocker feature is not proven')
w.regular(case/'fixture.raw',m['fixture']);w.regular(case/'system.qcow2',m['system'])
if w.sha(case/'fixture.raw')!=m['fixtureSHA256']:raise RuntimeError('Owned RAW data image changed')
folder=case/'seed-encryption'/'TernDriveOwnedSeed';folder.mkdir(parents=True)
request={'schema':1,'phase':'bitlocker-initialize','nonce':secrets.token_hex(24),'fixtureID':m['bitLockerFixtureID'],'partitionOffset':33554432,'partitionBytes':268435456}
w.write_json(folder/'request.json',request)
(folder/'bitlocker_initialize.ps1').write_text((w.SOURCE/'bitlocker_initialize.ps1').read_text(),encoding='utf-8-sig')
cd=case/'seed-bitlocker-encryption.iso';subprocess.run(['/opt/homebrew/bin/xorriso','-as','mkisofs','-quiet','-J','-r','-V','TDWINSEED','-o',str(cd),str(folder.parent)],check=True)
w.write_json(case/'feature-completed-case.json',m)
m.update(state='ready',phase=request['phase'],nonce=request['nonce'],seed=cd.name,partitionOffset=request['partitionOffset'],partitionBytes=request['partitionBytes'])
w.write_json(case/'case.json',m);print(case.name)
