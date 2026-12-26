#!/usr/bin/env python3
"""Opt-in worker guard refusals, using images created by this process's child suite.

No arbitrary target input. Unexpected admission preserves any live worker/mount.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import time
from existing_admission import ROOT, SCRATCH, candidate, sha
from native_xattrs_finder import mount_row
from qualify_readonly_health import ENV


def main():
    parser=argparse.ArgumentParser(description=__doc__); parser.add_argument('--run-owned-worker-refusals',action='store_true',required=True); parser.add_argument('--signed-local1',action='store_true'); arguments=parser.parse_args()
    if not os.getuid() or os.getuid()!=os.geteuid(): raise SystemExit('Ordinary user required')
    build=candidate(arguments.signed_local1)
    output=subprocess.check_output([os.sys.executable,str(Path(__file__).with_name('existing_admission.py')),'--run-owned-admission',*(['--signed-local1'] if arguments.signed_local1 else [])],text=True)
    report_path=Path(output.splitlines()[-1]); directory=report_path.parent
    if directory.parent!=SCRATCH or directory.resolve()!=directory: raise RuntimeError('Child fixture containment')
    admission=json.loads(report_path.read_text())
    if admission['status']!='passed-admission-subset' or admission['candidateBuild']!=build: raise RuntimeError('Candidate binding')
    rows=[]; result={'status':'started','admissionResult':str(report_path),'admissionSHA256':sha(report_path),'candidateBuild':build,'cases':rows,'physicalDeviceTouched':False,'installedArtifactsChanged':False,'sourceSHA256':sha(Path(__file__))}
    tests=[(row['case'],row['case'],'norecover') for row in admission['cases'] if not row['expectedAccepted']]
    tests += [('recover-option','populated','recover'),('remove-hiberfile-option','populated','norecover,remove_hiberfile')]
    for label,source,policy in tests:
        case=directory/source; image=case/'owned.raw'; mountpoint=case/('mount-'+label); mountpoint.mkdir(mode=0o700)
        before=sha(image); flags=os.O_RDONLY if label=='readonly-fd3' else os.O_RDWR
        fd=os.open(image,flags|os.O_NOFOLLOW)
        ro=os.open(case/'other' if label=='mismatched-fd4' else image,(os.O_RDWR if label=='readwrite-fd4' else os.O_RDONLY)|os.O_NOFOLLOW)
        if fd!=3 or ro!=4: raise RuntimeError('Fixed ABI slots unavailable')
        options=f'rw,{policy},no_def_opts,no_detach,windows_names,nosuid,nodev,noexec,uid={os.getuid()},gid={os.getgid()},fmask=0177,dmask=0077,usermapping=/dev/null,local,native_xattr,streams_interface=openxattr,volname=Refusal Fixture'
        log=case/(label+'-worker.log')
        try:
            with log.open('xb') as out:
                worker=subprocess.Popen([build['worker'],'-o',options,'/dev/fd/3',str(mountpoint)],env=ENV,pass_fds=(3,4),stdin=subprocess.DEVNULL,stdout=out,stderr=out,start_new_session=True)
            deadline=time.monotonic()+20
            while worker.poll() is None and time.monotonic()<deadline: time.sleep(.05)
            live=worker.poll() is None; mounted=mount_row(mountpoint)
            error=log.read_text(errors='replace')[:32768]; after=sha(image)
            passed=worker.poll()==78 and not live and not mounted and before==after and 'TERNDRIVE_EXISTING_REFUSED_V1 reason=' in error and ' writes=0\n' in error and 'TERNDRIVE_EXISTING_ADMITTED_V1' not in error
            rows.append({'case':label,'passed':passed,'exit':worker.poll(),'workerPID':worker.pid,'workerPreservedIfAlive':live,'remainingMount':mounted,'beforeSHA256':before,'afterSHA256':after,'imageUnchanged':before==after,'log':error})
            if live or mounted:
                result['status']='unexpected-live-worker-preserved'; break
        finally: os.close(ro); os.close(fd)
    if result['status']=='started': result['status']='passed-worker-refusal-subset' if all(row['passed'] for row in rows) else 'failed'
    path=directory/'worker-refusals.json'; path.write_text(json.dumps(result,indent=2)+'\n'); print(json.dumps({'status':result['status'],'result':str(path),'cases':len(rows)}))
    if result['status']!='passed-worker-refusal-subset': raise SystemExit(1)
if __name__=='__main__': main()
