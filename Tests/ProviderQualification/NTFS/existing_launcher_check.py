#!/usr/bin/env python3
"""Compile-only and ordinary-user refusal checks for the fixed existing launcher."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
from existing_admission import ROOT, sha
from qualify_readonly_health import ENV


def main():
    if not os.getuid() or os.getuid()!=os.geteuid(): raise SystemExit('Ordinary user required')
    directory=Path(tempfile.mkdtemp(prefix='launcher-',dir=ROOT/'.build/existing-ntfs-candidate'))
    source=ROOT/'LocalSetup/NTFS/ExistingVolume/launcher.c'; binary=directory/'launcher'
    subprocess.run(['/usr/bin/xcrun','clang','-std=c17','-Wall','-Wextra','-Werror','-Wconversion','-Wformat=2',str(source),'-o',str(binary)],env=ENV,check=True)
    ids=[str(os.getuid()),str(os.getgid()),'0'*32,'Owned Fixture']
    cases=[]
    for args in [[],['unknown'],['mount-kernel',*ids],['mount-existing-kernel',*ids],['mount-existing-readonly',*ids],['mount-existing-kernel',*ids,'extra']]:
        result=subprocess.run([str(binary),*args],capture_output=True,env=ENV)
        passed=result.returncode==1 and b'requires authenticated root-helper existing-volume launch' in result.stderr
        cases.append({'arguments':args,'passed':passed})
    result=subprocess.run([str(binary),'--self-check'],capture_output=True,env=ENV)
    cases.append({'arguments':['--self-check'],'passed':result.returncode==0 and b'no mutation performed' in result.stdout})
    record={'status':'passed' if all(c['passed'] for c in cases) else 'failed','cases':cases,'sourceSHA256':sha(source),'headerSHA256':sha(ROOT/'LocalSetup/NTFS/Launcher/ntfs-mount-label.h'),'mediaAccess':False,'privilegedExecutionTested':False}
    output=directory/'result.json'; output.write_text(json.dumps(record,indent=2)+'\n');print(str(output))
    if record['status']!='passed': raise SystemExit(1)
if __name__=='__main__': main()
