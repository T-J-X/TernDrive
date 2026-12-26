#!/usr/bin/env python3
"""Exercise real isolated volume flag writes on two newly owned regular images."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
from existing_admission import ROOT, SCRATCH, candidate, sha, shortname_policy_flags
from qualify_readonly_health import SOURCE, ENV, construct
from existing_admission import fixture_volume_records

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run-owned-flag-writes',action='store_true',required=True)
    parser.parse_args()
    if not os.getuid() or os.getuid()!=os.geteuid(): raise SystemExit('Ordinary user required')
    build=candidate(); source=Path(build['candidate'])/'ntfs-3g-2026.9.18'
    directory=Path(tempfile.mkdtemp(prefix='flag-writes-',dir=SCRATCH)); binary=directory/'flag-writer'
    subprocess.run(['/usr/bin/xcrun','clang','-std=c17','-Wall','-Wextra','-Werror','-DHAVE_CONFIG_H',
                    '-I'+str(source),'-I'+str(source/'include/ntfs-3g'),'-I'+str(source/'src'),
                    str(Path(__file__).with_suffix('.c')),str(source/'libntfs-3g/.libs/libntfs-3g.a'),
                    '-framework','CoreFoundation','-o',str(binary)],env=ENV,check=True)
    rows=[]
    for flags in [0,128]:
        case=directory/str(flags);case.mkdir(mode=0o700);image=case/'owned.raw'
        fd=os.open(image,os.O_RDWR|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
        try:
            if fd!=3: raise RuntimeError('Fixed owned descriptor3')
            os.ftruncate(fd,64*1024*1024)
            construct([str(SOURCE/'ntfsprogs/mkntfs'),'-F','-Q','-s','512','-c','4096',str(image)],case,'format')
            shortname_policy_flags(fd,flags)
            before=sha(image)
            completed=subprocess.run([str(binary)],pass_fds=(3,),env=ENV,capture_output=True,text=True)
            observed=[int.from_bytes(r[2][r[3]:r[3]+2],'little') for r in fixture_volume_records(fd)]
            report=json.loads(completed.stdout)
            passed=completed.returncode==0 and report['policyFlag']==flags and report['preservedWhenCallerOmitsPolicy'] and report['normalClose'] and observed==[flags,flags]
            rows.append(dict(policy=flags,passed=passed,observedFlags=observed,report=report,
                             beforeSHA256=before,afterSHA256=sha(image),stderr=completed.stderr))
        finally:os.close(fd)
    result=dict(status='passed-shortnames-policy-preservation' if all(r['passed'] for r in rows) else 'failed',
                candidateBuild=build,cases=rows,sourceSHA256=sha(Path(__file__)),
                cSourceSHA256=sha(Path(__file__).with_suffix('.c')),binarySHA256=sha(binary),
                candidateStaticLibrarySHA256=sha(source/'libntfs-3g/.libs/libntfs-3g.a'),
                physicalDeviceTouched=False,filesystemMounted=False)
    path=directory/'result.json';path.write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps(dict(status=result['status'],result=str(path))))
    if result['status']=='failed':raise SystemExit(1)
if __name__=='__main__':main()
