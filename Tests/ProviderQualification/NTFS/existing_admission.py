#!/usr/bin/env python3
"""Opt-in immutable preflight tests on newly owned regular NTFS images only."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import stat
import struct
import subprocess
import tempfile
import time
from qualify_readonly_health import ENV, SOURCE, construct, patch_volume, corrupt_logfile, establish_txf_fixture
from qualify_readonly_feature_inventory import patch_marker, locate_user_record, attributes, decode_record
from unsafe_state_probe import IMAGE_BYTES, checked_fixture, image_hash
ROOT=Path(__file__).resolve().parents[3]
SCRATCH=ROOT/'.build/existing-ntfs-fixtures'
SIGNED_MANIFEST=ROOT/'.local/MountProviders/protected-existing-local1-manifest.json'
SIGNED_PAYLOAD=ROOT/'.local/MountProviders/protected-existing-local1'
# Root supplies the reviewed manifest identity after the single signing batch.
SIGNED_MANIFEST_SHA256=''
PERSONAL_CERTIFICATE='7294EFC385DC50FEABBD01A0253D99339B167F76'
REVIEWED_BUILD=ROOT/'.build/existing-ntfs-candidate/candidate-0j40bglt/build-result.json'
REVIEWED_BUILD_SHA256='befddb3224b1b7b591172223830a82fe91b6ed06564b64a4ca52017c82912224'

def sha(path):
    with path.open('rb') as f: return hashlib.file_digest(f,'sha256').hexdigest()

def candidate(signed_local1=False):
    data=json.loads((ROOT/'.build/existing-ntfs-candidate/latest.json').read_text())
    directory=Path(data['candidate'])
    if directory.parent!=ROOT/'.build/existing-ntfs-candidate' or directory.resolve()!=directory: raise RuntimeError('Candidate ancestry')
    for key in ['worker','probe']:
        path=Path(data[key]); s=path.stat(follow_symlinks=False)
        if not path.is_relative_to(directory) or path.resolve()!=path or not stat.S_ISREG(s.st_mode) or s.st_uid!=os.getuid() or s.st_mode&0o6000 or sha(path)!=data[key+'SHA256']: raise RuntimeError('Candidate artifact')
    if sha(ROOT/'LocalSetup/NTFS/ExistingVolume/ntfs-existing-admission.h')!=data['admissionSHA256']: raise RuntimeError('Candidate source changed')
    if signed_local1:
        if not SIGNED_MANIFEST_SHA256 or SIGNED_MANIFEST.resolve()!=SIGNED_MANIFEST or sha(SIGNED_MANIFEST)!=SIGNED_MANIFEST_SHA256:
            raise RuntimeError('Reviewed signed-local1 manifest identity required')
        if sha(REVIEWED_BUILD)!=REVIEWED_BUILD_SHA256 or json.loads(REVIEWED_BUILD.read_text())!=data:
            raise RuntimeError('Signed qualification must retain the reviewed unsigned candidate')
        manifest=json.loads(SIGNED_MANIFEST.read_text())
        if manifest.get('schema')!=1 or manifest.get('certificate')!=PERSONAL_CERTIFICATE: raise RuntimeError('Signed manifest schema or identity')
        artifacts=manifest.get('artifacts',{})
        for relative,personally_signed in [('ntfs/bin/ntfs-3g',True),('ntfs/libexec/ntfs-existing-launcher',True),('ntfs/lib/libfuse.2.dylib',False)]:
            item=artifacts.get(relative,{}); path=SIGNED_PAYLOAD/relative
            mode=path.stat(follow_symlinks=False)
            destination='/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/'+relative.removeprefix('ntfs/')
            if (path.resolve()!=path or not stat.S_ISREG(mode.st_mode) or stat.S_IMODE(mode.st_mode)!=0o755 or
                item.get('kind')!='executable' or item.get('destination')!=destination or
                item.get('personalSignature') is not personally_signed or sha(path)!=item.get('sha256')):
                raise RuntimeError('Signed staged artifact contract')
            if relative.endswith('libfuse.2.dylib') and item['sha256']!=data['libfuseSHA256']:
                raise RuntimeError('Frozen library changed')
            subprocess.run(['/usr/bin/codesign','--verify','--strict',*(['-R=certificate leaf = H"'+PERSONAL_CERTIFICATE+'"'] if personally_signed else []),str(path)],check=True,capture_output=True,env=ENV)
        data=dict(data,worker=str(SIGNED_PAYLOAD/'ntfs/bin/ntfs-3g'),workerSHA256=artifacts['ntfs/bin/ntfs-3g']['sha256'],
                  launcher=str(SIGNED_PAYLOAD/'ntfs/libexec/ntfs-existing-launcher'),launcherSHA256=artifacts['ntfs/libexec/ntfs-existing-launcher']['sha256'],
                  qualificationSigning='personal-local1',signedManifestSHA256=SIGNED_MANIFEST_SHA256,unsignedPredecessorBuildSHA256=REVIEWED_BUILD_SHA256)
    return data

def probe(binary, directory, rw, ro, args=()):
    # Copy above stdio/admission slots before posix_spawn; preserve no unrelated fd.
    a=fcntl.fcntl(rw,fcntl.F_DUPFD_CLOEXEC,10) if rw is not None else None
    b=fcntl.fcntl(ro,fcntl.F_DUPFD_CLOEXEC,10) if ro is not None else None
    with (directory/'probe.stdout').open('xb') as out, (directory/'probe.stderr').open('xb') as err:
        actions=[(os.POSIX_SPAWN_DUP2,out.fileno(),1),(os.POSIX_SPAWN_DUP2,err.fileno(),2)]
        actions += [(os.POSIX_SPAWN_DUP2,a,3)] if a is not None else [(os.POSIX_SPAWN_CLOSE,3)]
        actions += [(os.POSIX_SPAWN_DUP2,b,4)] if b is not None else [(os.POSIX_SPAWN_CLOSE,4)]
        try: pid=os.posix_spawn(str(binary),[str(binary),*args],ENV,file_actions=actions)
        finally:
            if a is not None: os.close(a)
            if b is not None: os.close(b)
        _,status=os.waitpid(pid,0)
    return os.waitstatus_to_exitcode(status),json.loads((directory/'probe.stdout').read_text()),(directory/'probe.stderr').read_text()[:8192]

def patch_allocation(fd,kind):
    number,position,raw,record=locate_user_record(fd)
    selected=[(o,n) for o,t,n in attributes(record) if t==0x80 and record[o+9]==0]
    if len(selected)!=1: raise RuntimeError('Owned data attribute ambiguous')
    offset,length=selected[0]
    if record[offset+8]!=1: raise RuntimeError('Expected owned nonresident user data')
    mapping=offset+struct.unpack_from('<H',record,offset+32)[0]
    n,d=record[mapping]&15,record[mapping]>>4
    if not 1<=n<=8 or not 1<=d<=8 or mapping+1+n+d>=offset+length: raise RuntimeError('Owned run bounds')
    if kind=='crosslinked-data':
        lcn=struct.unpack_from('<Q',os.pread(fd,512,0),48)[0]
        record[mapping+1+n:mapping+1+n+d]=lcn.to_bytes(d,'little',signed=True)
    elif kind=='unallocated-data':
        # Last ordinary cluster is deliberately free in this newly-created image.
        lcn=IMAGE_BYTES//4096-3
        record[mapping+1+n:mapping+1+n+d]=lcn.to_bytes(d,'little',signed=True)
    elif kind=='run-overflow':
        record[mapping]=0x88
    elif kind=='invalid-data-size':
        struct.pack_into('<Q',record,offset+48,1<<63)
    else: raise RuntimeError('Unknown allocation corruption')
    usa,count=struct.unpack_from('<HH',raw,4); encoded=bytearray(record)
    for i in range(1,count):
        end=i*512-2; encoded[usa+2*i:usa+2*i+2]=record[end:end+2]; encoded[end:end+2]=raw[usa:usa+2]
    if os.pwrite(fd,encoded,position)!=len(encoded): raise RuntimeError('Short owned patch')


def orphan_last_cluster(fd):
    boot=os.pread(fd,512,0); mft=struct.unpack_from('<Q',boot,48)[0]*4096
    record=decode_record(os.pread(fd,1024,mft+6*1024))
    candidates=[(o,n) for o,t,n in attributes(record) if t==0x80 and record[o+9]==0]
    if len(candidates)!=1: raise RuntimeError('Owned bitmap ambiguous')
    o,length=candidates[0]; mapping=o+struct.unpack_from('<H',record,o+32)[0]
    n,d=record[mapping]&15,record[mapping]>>4
    if record[o+8]!=1 or not 1<=n<=8 or not 1<=d<=8 or mapping+1+n+d>=o+length: raise RuntimeError('Owned bitmap run')
    count=int.from_bytes(record[mapping+1:mapping+1+n],'little')
    lcn=int.from_bytes(record[mapping+1+n:mapping+1+n+d],'little',signed=True)
    cluster=struct.unpack_from('<Q',boot,40)[0]//8-1
    if not 0<lcn<IMAGE_BYTES//4096 or cluster//8>=count*4096: raise RuntimeError('Owned bitmap extent')
    offset=lcn*4096+cluster//8; value=os.pread(fd,1,offset)
    if len(value)!=1 or value[0]&(1<<(cluster%8)): raise RuntimeError('Expected last ordinary cluster free')
    os.pwrite(fd,bytes([value[0]|(1<<(cluster%8))]),offset)

def fixture_volume_records(fd):
    """Bounded record3 oracle for this harness's owned regular image sizes."""
    value=os.fstat(fd)
    if (not stat.S_ISREG(value.st_mode) or value.st_uid!=os.getuid() or value.st_nlink!=1 or
        value.st_size not in (64*1024*1024,256*1024*1024,512*1024*1024)):
        raise RuntimeError('Owned volume flag fixture identity')
    boot=os.pread(fd,512,0)
    if (len(boot)!=512 or boot[3:11]!=b'NTFS    ' or boot[510:]!=b'\x55\xaa' or
        struct.unpack_from('<H',boot,11)[0]!=512 or boot[13]!=8 or boot[64]!=0xf6 or
        struct.unpack_from('<Q',boot,40)[0]!=value.st_size//512-1):
        raise RuntimeError('Owned volume flag fixture geometry')
    result=[]
    for field in (48,56):
        position=struct.unpack_from('<Q',boot,field)[0]*4096+3*1024
        if position<512 or position+1024>value.st_size: raise RuntimeError('Owned volume record bound')
        raw=os.pread(fd,1024,position);decoded=decode_record(raw)
        matches=[(o,n) for o,t,n in attributes(decoded) if t==0x70]
        if len(matches)!=1: raise RuntimeError('Owned volume information count')
        offset,length=matches[0]; size=struct.unpack_from('<I',decoded,offset+16)[0]
        start=struct.unpack_from('<H',decoded,offset+20)[0]
        if decoded[offset+8] or decoded[offset+9] or start<24 or size<12 or start+size>length:
            raise RuntimeError('Owned volume information bounds')
        usa,count=struct.unpack_from('<HH',raw,4)
        result.append((position,raw,decoded,offset+start+10,usa,count,512))
    if result[0][0]==result[1][0]: raise RuntimeError('Owned volume records overlap')
    return result

def shortname_policy_flags(fd,flags):
    """Owned-fixture construction only; preserve update-sequence protection."""
    for position,original,decoded,offset,usa,count,sector in fixture_volume_records(fd):
        struct.pack_into('<H',decoded,offset,flags)
        encoded=bytearray(decoded)
        for index in range(1,count):
            end=index*sector-2
            encoded[usa+2*index:usa+2*index+2]=decoded[end:end+2]
            encoded[end:end+2]=original[usa:usa+2]
        if os.pwrite(fd,encoded,position)!=len(encoded): raise RuntimeError('Owned shortnames fixture write')


def main():
    parser=argparse.ArgumentParser(description=__doc__); parser.add_argument('--run-owned-admission',action='store_true',required=True); parser.add_argument('--signed-local1',action='store_true'); arguments=parser.parse_args()
    if not os.getuid() or os.getuid()!=os.geteuid(): raise SystemExit('Ordinary user required')
    build=candidate(arguments.signed_local1); SCRATCH.mkdir(parents=True,exist_ok=True)
    root=Path(tempfile.mkdtemp(prefix='admission-',dir=SCRATCH)); cases=[]
    kinds=['clean','populated','fallback-populated','shortnames-disabled','shortnames-disabled-dirty','shortnames-disabled-unknown','dirty-flag','unsupported-flags','unsupported-version','hibernated','hiber-unknown','log-corrupt','boot-backup-corrupt','boot-geometry-corrupt','crosslinked-data','unallocated-data','run-overflow','invalid-data-size','orphan-last-cluster','wof-tag','txf-nonresident','efs-file','efs-data','compressed-data','attribute-list','extension-record','reparse-file','unknown-attribute','corrupt-user-record','corrupt-user-attribute','readonly-fd3','readwrite-fd4','mismatched-fd4']
    for kind in kinds:
        d=root/kind; d.mkdir(mode=0o700); image=d/'owned.raw'
        fd=os.open(image,os.O_RDWR|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
        try:
            os.ftruncate(fd,IMAGE_BYTES); st=os.fstat(fd); identity=(st.st_dev,st.st_ino)
            construct([str(SOURCE/'ntfsprogs/mkntfs'),'--force','--quick','--sector-size','512','--cluster-size','4096','--partition-start','0','--heads','0','--sectors-per-track','0','--label','EXISTING_GUARD',str(image)],d,'format')
            payload=d/'payload'; payload.write_bytes(bytes(i%251 for i in range(4096)))
            if kind!='clean': construct([str(SOURCE/'ntfsprogs/ntfscp'),str(image),str(payload),'/inventory.bin'],d,'populate')
            if kind in ['dirty-flag','unsupported-flags','unsupported-version']: patch_volume(fd,kind)
            elif kind.startswith('shortnames-disabled'):
                shortname_policy_flags(fd,{'shortnames-disabled':0x80,'shortnames-disabled-dirty':0x81,'shortnames-disabled-unknown':0xc0}[kind])
            elif kind in ['hibernated','hiber-unknown']:
                payload.write_bytes((b'hibr' if kind=='hibernated' else b'????')+bytes(4092))
                construct([str(SOURCE/'ntfsprogs/ntfscp'),str(image),str(payload),'/hiberfil.sys'],d,'hiber')
            elif kind=='log-corrupt': corrupt_logfile(fd)
            elif kind=='boot-backup-corrupt': os.pwrite(fd,b'BAD!',IMAGE_BYTES-512)
            elif kind=='boot-geometry-corrupt': os.pwrite(fd,b'\x7f',13)
            elif kind in ['crosslinked-data','unallocated-data','run-overflow','invalid-data-size']: patch_allocation(fd,kind)
            elif kind=='orphan-last-cluster': orphan_last_cluster(fd)
            elif kind=='wof-tag':
                number,*_=locate_user_record(fd); payload.write_bytes(struct.pack('<IHH',0x80000017,4,0)+bytes(4))
                construct([str(SOURCE/'ntfsprogs/ntfscp'),'-i','-a','0xc0',str(image),str(payload),str(number)],d,'wof-marker')
            elif kind=='txf-nonresident':
                data=bytes(4096); payload.write_bytes(data)
                construct([str(SOURCE/'ntfsprogs/ntfscp'),'-i','-a','0x100','-N','$TXF_DATX',str(image),str(payload),'5'],d,'txf')
                establish_txf_fixture(fd,kind,data)
            elif kind in ['efs-file','efs-data','compressed-data','attribute-list','extension-record','reparse-file','unknown-attribute','corrupt-user-record','corrupt-user-attribute']: patch_marker(fd,kind)
            checked_fixture(image,fd,identity); os.fsync(fd); before=image_hash(fd)
            read=os.open(image,os.O_RDONLY|os.O_NOFOLLOW)
            other=None
            try:
                if kind=='mismatched-fd4':
                    other=os.open(d/'other',os.O_CREAT|os.O_EXCL|os.O_RDWR,0o600); os.ftruncate(other,IMAGE_BYTES)
                    os.close(other); other=os.open(d/'other',os.O_RDONLY)
                code,report,error=probe(Path(build['probe']),d,read if kind=='readonly-fd3' else fd,None if kind=='fallback-populated' else fd if kind=='readwrite-fd4' else other if other is not None else read)
            finally:
                os.close(read)
                if other is not None: os.close(other)
            checked_fixture(image,fd,identity); after=image_hash(fd)
            expected=kind in ['clean','populated','fallback-populated','shortnames-disabled']
            passed=report['accepted']==expected and report['writeAttempts']==0 and before==after and code==(0 if expected else 78)
            row={'case':kind,'passed':passed,'expectedAccepted':expected,'exit':code,'report':report,'imageUnchanged':before==after,'beforeSHA256':before,'afterSHA256':after,'stderr':error}; cases.append(row)
            print(json.dumps({'case':kind,'passed':passed,'report':report}),flush=True)
        finally: os.close(fd)
    result={'status':'passed-admission-subset' if all(c['passed'] for c in cases) else 'failed','candidateBuild':build,'cases':cases,'physicalDeviceTouched':False,'mounted':False,'sourceSHA256':sha(Path(__file__))}
    (root/'result.json').write_text(json.dumps(result,indent=2)+'\n'); print(str(root/'result.json'))
    if result['status']=='failed': raise SystemExit(1)
if __name__=='__main__': main()
