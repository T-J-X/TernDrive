#!/usr/bin/env python3
"""Opt-in existing NTFS BLOCK descriptor proof on a new self-owned GPT image."""
import argparse
from datetime import datetime, timezone
import errno
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import time
import native_xattrs_finder as base
from native_volume_icon import ICON, ICON_SHA, OFFLINE_TOOLS, SOURCE_TOOLS
from existing_admission import candidate, sha
from existing_block_fixture import OwnedBlockFixture, ROOT as BLOCK_ROOT
base.SIZE=512*1024*1024
base.SCRATCH=BLOCK_ROOT


def main():
    parser=argparse.ArgumentParser(description=__doc__); parser.add_argument('--run-owned-existing-block-mount',action='store_true',required=True); parser.add_argument('--signed-local1',action='store_true'); arguments=parser.parse_args()
    if not os.getuid() or os.getuid()!=os.geteuid() or os.getgid()!=os.getegid(): raise SystemExit('Ordinary matching credentials required')
    build=candidate(arguments.signed_local1); base.artifacts()
    for name,wanted in OFFLINE_TOOLS.items():
        if sha(SOURCE_TOOLS/name)!=wanted: raise SystemExit('Offline artifact differs')
    if sha(ICON)!=ICON_SHA: raise SystemExit('Icon differs')
    base.SCRATCH.mkdir(parents=True,exist_ok=True)
    fixture=Path(tempfile.mkdtemp(prefix='source-',dir=base.SCRATCH))
    image=fixture/'owned.raw'; mountpoint=fixture/'mount'; control=fixture/'snapshot'; mountpoint.mkdir(mode=0o700)
    block=None
    fd=ro_fd=root_fd=None; worker=None; captured=row=None; stage='setup'; access='read-write'; active=None
    result={'status':'started','fixture':str(fixture),'candidateBuild':build,'startedAtUTC':datetime.now(timezone.utc).isoformat(),'host':subprocess.check_output(['/usr/bin/sw_vers'],text=True).strip(),'userID':os.getuid(),'physicalDeviceTouched':False,'installedArtifactsChanged':False,'helperExercised':False,'launcherExercised':False,'windowsVerified':False,'mounts':[],'cases':[],'offlineToolSHA256':OFFLINE_TOOLS,'sourceSHA256':sha(Path(__file__))}
    originals={'preserved.bin':bytes(i%251 for i in range(65539)),'._preserved.bin':b'LITERAL COMPANION\x00'*91,'Unicode café 東京.txt':'Existing Unicode content\n'.encode(),'small.txt':b'existing small file\n'}
    created=bytes(i%239 for i in range(131101))
    def check(name,value):
        result['cases'].append({'name':name,'passed':bool(value)})
        if not value: raise RuntimeError(name)
    def run(args,name,inherited=()):
        with (fixture/(name+'.stdout')).open('xb') as out,(fixture/(name+'.stderr')).open('xb') as err:
            child=subprocess.Popen([str(x) for x in args],env=base.ENV,pass_fds=inherited,stdin=subprocess.DEVNULL,stdout=out,stderr=err,start_new_session=True)
            code=child.wait()
        if code: raise RuntimeError(name+' exited '+str(code))
        return (fixture/(name+'.stdout')).read_bytes()
    def valid_image():
        if block is not None:
            block.revalidate()
            if fd!=block.partition_fd: raise RuntimeError('Block descriptor changed')
            return
        for s in (os.fstat(fd),image.stat(follow_symlinks=False)):
            if not stat.S_ISREG(s.st_mode) or s.st_uid!=os.getuid() or s.st_nlink!=1 or s.st_size!=base.SIZE or (s.st_dev,s.st_ino)!=identity: raise RuntimeError('Image identity differs')
    def snapshot():
        valid_image(); return json.loads(subprocess.check_output([str(control),access],pass_fds=(3,),env=base.ENV))
    def valid_mount():
        if worker.poll() is not None or base.mount_row(mountpoint)!=row or snapshot()!=captured: raise RuntimeError('Mounted identity differs')
    def read(name):
        valid_mount(); f=os.open(name,os.O_RDONLY|os.O_NOFOLLOW,dir_fd=root_fd)
        with os.fdopen(f,'rb') as stream:
            if os.fstat(stream.fileno()).st_dev!=captured['mountDevice']: raise RuntimeError('File left mount')
            return stream.read(2*1024*1024)
    def mount(label,readonly=False,separate=True):
        nonlocal fd,ro_fd,root_fd,worker,captured,row,stage,access,active
        valid_image()
        if base.mount_row(mountpoint): raise RuntimeError('Mountpoint occupied')
        if not mountpoint.exists(): mountpoint.mkdir(mode=0o700)
        block.open_partition(readonly); fd=block.partition_fd
        if fd!=3: raise RuntimeError('Fixed fd3 required')
        if False:
            ro_fd=os.open(image,os.O_RDONLY|os.O_NOFOLLOW)
            if ro_fd!=4: raise RuntimeError('Fixed fd4 required')
        stage=label; access='read-only' if readonly else 'read-write'
        options=f"{'ro' if readonly else 'rw'},norecover,no_def_opts,no_detach,windows_names,nosuid,nodev,noexec,uid={os.getuid()},gid={os.getgid()},fmask=0177,dmask=0077,usermapping=/dev/null,local,native_xattr,streams_interface=openxattr,volname=Existing NTFS Fixture,volicon={ICON}"
        if sha(Path(build['worker']))!=build['workerSHA256']: raise RuntimeError('Worker changed')
        with (fixture/(stage+'-worker.log')).open('xb') as out:
            worker=subprocess.Popen([build['worker'],'-o',options,'/dev/fd/3',str(mountpoint)],env=base.ENV,pass_fds=(3,4) if ro_fd is not None else (3,),stdin=subprocess.DEVNULL,stdout=out,stderr=out,start_new_session=True)
        active={'stage':stage,'pid':worker.pid,'readOnly':readonly,'separateReadonlyDescriptor':ro_fd is not None,'options':options}; result['mounts'].append(active)
        deadline=time.monotonic()+30
        while time.monotonic()<deadline:
            row=base.mount_row(mountpoint)
            if row or worker.poll() is not None: break
            time.sleep(.1)
        if not row or worker.poll() is not None: raise RuntimeError('Mount did not become live')
        captured=snapshot(); active['snapshot']=captured
        check(stage+' native xattrs',captured['nativeXattrCapabilityValid'] and captured['nativeXattrCapability'])
        root_fd=os.open(mountpoint,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW); valid_mount()
    def unmount():
        nonlocal root_fd,ro_fd
        valid_mount(); os.close(root_fd); root_fd=None
        run(['/usr/sbin/diskutil','unmount',mountpoint],stage+'-unmount')
        if base.mount_row(mountpoint): raise RuntimeError('Mount remains; preserve worker')
        code=worker.wait(timeout=15); active['normalUnmount']=code==0; active['workerExit']=code
        if ro_fd is not None: os.close(ro_fd); ro_fd=None
        if code: raise RuntimeError('Worker abnormal exit')
    def offline(name,filename):
        valid_image()
        if base.mount_row(mountpoint) or worker is not None and worker.poll() is None: raise RuntimeError('Offline access while live')
        return run([SOURCE_TOOLS/'ntfscat',image if block is None else '/dev/fd/3','/'+filename],name,(3,) if block is not None else ())
    try:
        fd=os.open(image,os.O_RDWR|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
        if fd!=3: raise RuntimeError('Fresh fixture fd3 required')
        os.ftruncate(fd,base.SIZE); s=os.fstat(fd); identity=(s.st_dev,s.st_ino); valid_image()
        run([base.PINNED['formatter'][0],'--force','--quick','--sector-size','512','--cluster-size','4096','--partition-start','0','--heads','0','--sectors-per-track','0','--label','EXISTING_FIXTURE','/dev/fd/3'],'format',(3,))
        for n,(name,data) in enumerate(originals.items()):
            source=fixture/f'seed-{n}'; source.write_bytes(data)
            run([SOURCE_TOOLS/'ntfscp',image,source,'/'+name],f'seed-{n}')
            check('baseline '+name,offline(f'baseline-{n}',name)==data)
        result['populatedImageSHA256']=sha(image)
        os.close(fd); fd=None
        block=OwnedBlockFixture.create(image,'ntfs',result['populatedImageSHA256'])
        block.attach(); fd=block.partition_fd; mountpoint=block.mount
        run(['/usr/bin/xcrun','clang','-Wall','-Wextra','-Werror','-DOWNED_MOUNT='+json.dumps(str(mountpoint)),'-DOWNED_RDEV='+str(os.fstat(fd).st_rdev),Path(__file__).parent/'existing_block_snapshot.c','-o',control],'compile-control')
        result['ownedBlockFixture']=str(block.root/'block-fixture.json')
        mount('existing-rw',separate=True)
        for name,data in originals.items(): check('first mount '+name,read(name)==data)
        valid_mount(); out=os.open('new.bin',os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600,dir_fd=root_fd)
        with os.fdopen(out,'wb') as stream: stream.write(created); stream.flush(); os.fsync(stream.fileno())
        for name,data in base.ATTRIBUTES.items(): base.xattrs.setxattr(mountpoint/'new.bin',name,data)
        os.rename('new.bin','renamed.bin',src_dir_fd=root_fd,dst_dir_fd=root_fd)
        check('created renamed bytes',read('renamed.bin')==created)
        unmount(); result['afterWriteImageSHA256']=sha(block.image)
        for n,(name,data) in enumerate(originals.items()): check('offline preserved '+name,offline(f'offline-{n}',name)==data)
        check('offline created bytes',offline('offline-created','renamed.bin')==created)
        mount('existing-rw-remount',separate=False)
        for name,data in originals.items(): check('remount '+name,read(name)==data)
        check('remount created',read('renamed.bin')==created)
        for name,data in base.ATTRIBUTES.items(): check('remount attribute '+name,base.xattrs.getxattr(mountpoint/'renamed.bin',name)==data)
        unmount(); before=sha(block.image)
        mount('existing-readonly',readonly=True)
        check('readonly preserved',read('preserved.bin')==originals['preserved.bin'])
        check('readonly new data',read('renamed.bin')==created)
        valid_mount()
        try:
            bad=os.open('must-not-create',os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600,dir_fd=root_fd); os.close(bad); check('readonly denies creation',False)
        except OSError as error: check('readonly denies creation',error.errno==errno.EROFS)
        unmount(); after=sha(block.image); result['readonlyBeforeSHA256']=before; result['readonlyAfterSHA256']=after
        check('readonly whole image unchanged',before==after)
        result['status']='passed-existing-block-write-remount-subset'
    except BaseException as error:
        result.update(status='failed',error=repr(error),failedStage=stage)
    finally:
        if worker is not None and worker.poll() is None and captured is not None and base.mount_row(mountpoint):
            try: unmount()
            except Exception as error: result['cleanupError']=repr(error)
        if block is not None and not base.mount_row(mountpoint) and (worker is None or worker.poll() is not None):
            try:
                block.detach(); fd=None
                result['normalFixtureDetach']=True
            except Exception as error: result['detachError']=repr(error)
            finally: fd=block.partition_fd
        for name,x in [('root',root_fd),('inspection',ro_fd),('partition',fd)]:
            if x is not None:
                try: os.close(x)
                except OSError as error: result[name+'CloseError']=repr(error)
        result['remainingMount']=base.mount_row(mountpoint); result['workerPreservedIfAlive']=worker is not None and worker.poll() is None
        (fixture/'result.json').write_text(json.dumps(result,indent=2)+'\n'); print(json.dumps({'status':result['status'],'result':str(fixture/'result.json'),'remainingMount':result['remainingMount'],'workerPreservedIfAlive':result['workerPreservedIfAlive']}))
    if result['status']!='passed-existing-block-write-remount-subset' or not result.get('normalFixtureDetach') or result['remainingMount'] or result['workerPreservedIfAlive']: raise SystemExit(1)
if __name__=='__main__': main()
