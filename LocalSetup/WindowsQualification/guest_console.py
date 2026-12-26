#!/usr/bin/env python3
"""Bounded setup diagnostics through the owned guest's virtual keyboard/QMP."""
import argparse, importlib.util, json, pathlib, socket, time
spec=importlib.util.spec_from_file_location('owned_windows',pathlib.Path(__file__).with_name('owned_windows.py'));w=importlib.util.module_from_spec(spec);spec.loader.exec_module(w)
p=argparse.ArgumentParser();p.add_argument('--case',required=True);p.add_argument('action',choices=['screen','setup-errors','setup-log','locate-log','setup-shutdown','unlock-experiment','login-experiment','exit-sconfig','run-experiment','run-mac-origin','shutdown-experiment','run-bitlocker-feature','run-bitlocker-initialize','run-txf-observe']);a=p.parse_args();case=w.case_path(a.case)
with socket.socket(socket.AF_UNIX) as s:
    s.settimeout(10);s.connect(str(w.BASE/('q-'+case.name[:12]+'.sock')));f=s.makefile('rwb');f.readline()
    def cmd(value):
        f.write((json.dumps(value)+'\n').encode());f.flush()
        while True:
            response=json.loads(f.readline())
            if 'error' in response:raise RuntimeError(response)
            if 'return' in response:return response['return']
    cmd({'execute':'qmp_capabilities'})
    def send_text(value):
        chars={' ':'spc','!':'shift-1','$':'shift-4','~':'shift-grave_accent',':':'shift-semicolon','\\':'backslash','.':'dot','>':'shift-dot','-':'minus','_':'shift-minus','/':'slash'}
        for c in value:
            key=chars.get(c,'shift-'+c.lower() if c.isupper() else c)
            cmd({'execute':'human-monitor-command','arguments':{'command-line':'sendkey '+key}});time.sleep(.08)
        cmd({'execute':'human-monitor-command','arguments':{'command-line':'sendkey ret'}})
    if a.action=='screen':
        cmd({'execute':'screendump','arguments':{'filename':str(case/'screen.png'),'format':'png'}})
    elif a.action in ('unlock-experiment','login-experiment','exit-sconfig','run-experiment','run-mac-origin','shutdown-experiment','run-bitlocker-feature','run-bitlocker-initialize','run-txf-observe'):
        state=json.loads((case/'case.json').read_text())
        if state['phase'] not in ('flag-experiment','mac-origin-verify','bitlocker-feature-enable','bitlocker-initialize','txf-observe') or state['state']!='running':raise RuntimeError('Guest console actions require the independent running experiment case')
        if a.action=='unlock-experiment':
            cmd({'execute':'human-monitor-command','arguments':{'command-line':'sendkey ctrl-alt-delete'}})
        elif a.action=='login-experiment':
            # This is the private generated guest credential, never a host/user password.
            w.regular(case/'guest-account.json')
            account=json.loads((case/'guest-account.json').read_text())
            send_text(account['password'])
        elif a.action=='exit-sconfig':send_text('15')
        elif a.action=='shutdown-experiment':send_text('shutdown.exe /s /t 0')
        elif a.action=='run-experiment':
            if state['phase']!='flag-experiment':raise RuntimeError('Not a flag experiment')
            send_text(r'powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File e:\TernDriveOwnedSeed\flag_experiment.ps1')
        elif a.action=='run-bitlocker-feature':
            if state['phase']!='bitlocker-feature-enable':raise RuntimeError('Not the guest feature phase')
            send_text(r'powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File e:\TernDriveOwnedSeed\bitlocker_feature.ps1')
        elif a.action=='run-bitlocker-initialize':
            if state['phase']!='bitlocker-initialize':raise RuntimeError('Not the encrypted fixture phase')
            send_text(r'powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File e:\TernDriveOwnedSeed\bitlocker_initialize.ps1')
        elif a.action=='run-txf-observe':
            if state['phase']!='txf-observe':raise RuntimeError('Not the read-only TxF query phase')
            send_text(r'powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File e:\TernDriveOwnedSeed\txf_observe.ps1')
        else:
            if state['phase']!='mac-origin-verify':raise RuntimeError('Not a Mac-origin verification')
            send_text(r'powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File e:\TernDriveOwnedSeed\mac_origin_verify.ps1')
    else:
        cmd({'execute':'human-monitor-command','arguments':{'command-line':'sendkey shift-f10'}});time.sleep(2)
        value={'setup-errors':r'type x:\$windows.~bt\sources\panther\setuperr.log > com1','setup-log':r'type x:\$windows.~bt\sources\panther\setupact.log > com1','locate-log':r'dir x:\setupact.log /s /b > com1','setup-shutdown':'wpeutil shutdown'}[a.action]
        send_text(value)
