#!/usr/bin/env python3
"""Create a new private Windows clone for guest-only BitLocker qualification."""
import argparse
import importlib.util
import json
import os
import pathlib
import secrets
import subprocess
import time
import uuid

spec=importlib.util.spec_from_file_location('owned_windows',pathlib.Path(__file__).with_name('owned_windows.py'))
w=importlib.util.module_from_spec(spec)
spec.loader.exec_module(w)
p=argparse.ArgumentParser()
p.add_argument('--run-owned-bitlocker-fixture',action='store_true',required=True)
p.add_argument('--system-case',required=True)
a=p.parse_args()
if os.getuid()==0:
    raise RuntimeError('Ordinary user only')
os.umask(0o077)
w.space(3*w.GiB)
source=w.case_path(a.system_case)
state=json.loads((source/'case.json').read_text())
if state['state']!='clean-exit' or state['phase']!='flag-experiment' or state['exitCode']!=0:
    raise RuntimeError('Need a clean closed harness-owned Windows system clone')
w.regular(source/'system.qcow2',state['system'])
case=w.BASE/'cases'/str(uuid.uuid4())
case.mkdir(mode=0o700)
subprocess.run(['/bin/cp','-c',str(source/'system.qcow2'),str(case/'system.qcow2')],check=True)
with (case/'fixture.raw').open('xb') as data:
    data.truncate(w.GiB)
fixture_id=str(uuid.uuid4())
request={'schema':1,'nonce':secrets.token_hex(24),'phase':'bitlocker-feature-enable','fixtureID':fixture_id}
folder=case/'seed'/'TernDriveOwnedSeed'
folder.mkdir(parents=True)
w.write_json(folder/'request.json',request)
(folder/'bitlocker_feature.ps1').write_text((w.SOURCE/'bitlocker_feature.ps1').read_text(),encoding='utf-8-sig')
w.write_json(case/'guest-account.json',json.loads((source/'guest-account.json').read_text()))
cd=case/'seed-bitlocker-feature.iso'
subprocess.run(['/opt/homebrew/bin/xorriso','-as','mkisofs','-quiet','-J','-r','-V','TDWINSEED','-o',str(cd),str(case/'seed')],check=True)
m={'schema':1,'case':case.name,'nonce':request['nonce'],'phase':request['phase'],'createdAt':time.time(),
   'isoSHA256':w.ISO_SHA256,'fixture':w.regular(case/'fixture.raw'),'system':w.regular(case/'system.qcow2'),
   'seed':cd.name,'state':'ready','systemClonedFrom':source.name,'bitLockerFixtureID':fixture_id,
   'beforeFixtureSHA256':w.sha(case/'fixture.raw')}
w.write_json(case/'case.json',m)
print(json.dumps({'case':case.name,'fixtureID':fixture_id}))
