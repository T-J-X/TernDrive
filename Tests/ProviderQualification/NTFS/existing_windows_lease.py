#!/usr/bin/env python3
"""Inspect only the explicitly handed-off Windows fixture; no filesystem mount."""
import argparse
import json
import os
from pathlib import Path
import stat
import tempfile
from existing_admission import ROOT, SCRATCH, candidate, probe, sha
CASE='8163318f-a0ea-4444-b439-414d0bdc664c'
NONCE='b11175956768898742caa61a43c7f8b1349fa536ebd8ffe2'
IMAGE_SHA='fe4196fb466cac9f42dce22b017742ba808129e2d716c5cb2c515e3556089706'
CASE_ROOT=ROOT/'.local/WindowsQualification/cases'/CASE

def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--inspect-leased-windows-fixture',action='store_true',required=True);parser.parse_args()
    if not os.getuid() or os.getuid()!=os.geteuid(): raise SystemExit('Ordinary user required')
    lease=json.loads((CASE_ROOT/'lease.json').read_text());image=CASE_ROOT/'partition.raw'
    if (lease.get('case')!=CASE or lease.get('nonce')!=NONCE or lease.get('holder')!='existing_mount_next' or lease.get('state')!='available-for-inspection' or lease.get('path')!=str(image) or lease.get('sha256')!=IMAGE_SHA or image.resolve()!=image): raise RuntimeError('Exact exclusive lease required')
    identity=lease['identity']
    def valid(fd):
        for s in (image.stat(follow_symlinks=False),os.fstat(fd)):
            if not stat.S_ISREG(s.st_mode) or s.st_uid!=os.getuid() or s.st_nlink!=1 or (s.st_dev,s.st_ino,s.st_size)!=(identity['device'],identity['inode'],identity['bytes']): raise RuntimeError('Leased identity changed')
    build=candidate();directory=Path(tempfile.mkdtemp(prefix='windows-inspection-',dir=SCRATCH))
    # fd3 is only the capability-binding counterpart: the probe opens its
    # immutable custom I/O on fd4 O_RDONLY and contains no writable I/O function.
    rw=os.open(image,os.O_RDWR|os.O_NOFOLLOW);ro=os.open(image,os.O_RDONLY|os.O_NOFOLLOW)
    try:
        valid(rw);valid(ro);before=sha(image)
        if before!=IMAGE_SHA: raise RuntimeError('Leased pristine bytes differ')
        code,report,error=probe(Path(build['probe']),directory,rw,ro)
        valid(rw);valid(ro);after=sha(image)
        if before!=after or report['writeAttempts']!=0: raise RuntimeError('Immutable inspection invariant')
        result={'case':CASE,'nonce':NONCE,'partitionIdentity':identity,'beforeSHA256':before,'afterSHA256':after,'imageUnchanged':True,'candidateBuild':build,'exit':code,'report':report,'stderr':error,'mounted':False,'sourceSHA256':sha(Path(__file__))}
        output=directory/'result.json';output.write_text(json.dumps(result,indent=2)+'\n')
        (CASE_ROOT/'macos-inspection.json').write_text(json.dumps(result,indent=2)+'\n')
        print(json.dumps({'result':str(output),'report':report,'imageUnchanged':True}))
    finally: os.close(ro);os.close(rw)
if __name__=='__main__':main()
