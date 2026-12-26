#!/usr/bin/env python3
"""No-media fixed-icon refusal checks against a private exact BitLocker candidate."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import resource
import shutil
import subprocess
import tempfile
ROOT=Path(__file__).resolve().parents[3]
BASE=ROOT/'.local/BitLocker'
def sha(path):
    with path.open('rb') as stream:return hashlib.file_digest(stream,'sha256').hexdigest()
def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--qualify-no-media-refusals',action='store_true',required=True)
    parser.add_argument('--build-record',type=Path,required=True)
    parser.add_argument('--build-record-sha256',required=True)
    args=parser.parse_args()
    assert os.getuid() and os.getuid()==os.geteuid()
    resource.setrlimit(resource.RLIMIT_CORE,(0,0))
    record_path=args.build_record.resolve(strict=True)
    assert BASE in record_path.parents and sha(record_path)==args.build_record_sha256
    record=json.loads(record_path.read_text());source=record_path.parent
    assert Path(record['worker'])==source/'bin/terndrive-bitlocker-ro'
    assert sha(Path(record['worker']))==record['workerSHA256']
    assert sha(source/'lib/libfuse.2.dylib')==record['libfuseSHA256']
    base=Path(tempfile.mkdtemp(prefix='icon-negative-',dir=BASE)).resolve()
    for name in ['bin','lib','resources','mount']:(base/name).mkdir(mode=0o700)
    worker=base/'bin/terndrive-bitlocker-ro';shutil.copy2(source/'bin/terndrive-bitlocker-ro',worker)
    shutil.copy2(source/'lib/libfuse.2.dylib',base/'lib/libfuse.2.dylib')
    icon=base/'resources/NTFS.icns';cases=[]
    for case in ['missing','malformed','symlink']:
        if case=='malformed':icon.write_bytes(b'bad!\x00\x00\x00\x08')
        elif case=='symlink':icon.unlink();icon.symlink_to(source/'resources/NTFS.icns')
        result=subprocess.run([str(worker),'--source-fd=3','--secret-fd=4',str(base/'mount')],
            env={'PATH':'/usr/bin:/bin','LC_ALL':'C'},capture_output=True)
        assert result.returncode==78 and not result.stdout and not result.stderr,(case,result.returncode)
        assert not os.path.ismount(base/'mount')
        cases.append({'case':case,'exitCode':78,'outputBytes':0})
    report={'schema':1,'status':'passed-required-fixed-icon-refusal','workerSHA256':sha(worker),
            'buildRecordSHA256':sha(record_path),'harnessSHA256':sha(Path(__file__).resolve()),'cases':cases,
            'sourceDescriptorProvided':False,'mounted':False,'physicalDeviceTouched':False}
    path=base/'report.json';path.write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps({'report':str(path),'reportSHA256':sha(path)}))
if __name__=='__main__':main()
