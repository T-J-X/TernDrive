#!/usr/bin/env python3
"""Actual Finder ten-media-file regression on a newly owned regular NTFS image."""
import argparse
from datetime import datetime, timezone
import hashlib
import io
import wave
import unicodedata
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import time
import native_xattrs_finder as base
from native_volume_icon import ICON, ICON_SHA, OFFLINE_TOOLS, SOURCE_TOOLS
from existing_admission import candidate, sha, shortname_policy_flags
from existing_admission import fixture_volume_records


def main():
    parser=argparse.ArgumentParser(description=__doc__); parser.add_argument('--run-owned-finder-media',action='store_true',required=True); parser.add_argument('--signed-local1',action='store_true'); arguments=parser.parse_args()
    if not os.getuid() or os.getuid()!=os.geteuid() or os.getgid()!=os.getegid(): raise SystemExit('Ordinary matching credentials required')
    build=candidate(arguments.signed_local1); base.artifacts()
    for name,wanted in OFFLINE_TOOLS.items():
        if sha(SOURCE_TOOLS/name)!=wanted: raise SystemExit('Offline artifact differs')
    if sha(ICON)!=ICON_SHA: raise SystemExit('Icon differs')
    base.SCRATCH.mkdir(parents=True,exist_ok=True)
    fixture=Path(tempfile.mkdtemp(prefix='fixture-existing-media-',dir=base.SCRATCH))
    image=fixture/'owned.raw'; mountpoint=fixture/'mount'; control=fixture/'snapshot'; mountpoint.mkdir(mode=0o700)
    fd=ro_fd=root_fd=None; worker=None; captured=row=None; stage='setup'; access='read-write'; active=None
    result={'status':'started','fixture':str(fixture),'candidateBuild':build,'startedAtUTC':datetime.now(timezone.utc).isoformat(),'host':subprocess.check_output(['/usr/bin/sw_vers'],text=True).strip(),'userID':os.getuid(),'physicalDeviceTouched':False,'installedArtifactsChanged':False,'helperExercised':False,'launcherExercised':False,'windowsVerified':False,'mounts':[],'cases':[],'offlineToolSHA256':OFFLINE_TOOLS,'sourceSHA256':sha(Path(__file__))}
    originals={'preserved.bin':bytes(i%251 for i in range(65539)),'._preserved.bin':b'LITERAL COMPANION\x00'*91,}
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
        os.close(fd); fd=os.open(image,(os.O_RDONLY if readonly else os.O_RDWR)|os.O_NOFOLLOW)
        if fd!=3: raise RuntimeError('Fixed fd3 required')
        if separate and not readonly:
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
        return run([SOURCE_TOOLS/'ntfscat',image,'/'+filename],name)
    expected=[]
    def verify_media(label):
        valid_mount()
        folder=os.open('Media',os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW,dir_fd=root_fd)
        try:
            if os.fstat(folder).st_dev!=captured['mountDevice']: raise RuntimeError('Media directory left mount')
            observed=sorted(os.listdir(folder))
            result.setdefault('observedMediaNames',[]).append({'stage':label,'names':observed})
            check(label+' exactly ten payload names',observed==sorted(media))
            check(label+' no AppleDouble companions',not any(n.startswith('._') for n in observed))
        finally: os.close(folder)
        for name,data in media.items():
            check(label+' bytes '+name,read('Media/'+name)==data)
            for attr,value in attributes.items():
                valid_mount()
                check(label+' attribute '+name+' '+attr,base.xattrs.getxattr(mountpoint/'Media'/name,attr)==value)
        for name,data in originals.items(): check(label+' literal preserved '+name,read(name)==data)
    try:
        run(['/usr/bin/xcrun','clang','-Wall','-Wextra','-Werror','-DOWNED_MOUNT='+json.dumps(str(mountpoint)),'-DOWNED_IMAGE='+json.dumps(str(image)),Path(base.__file__).parent/'native_xattr_mount_snapshot.c','-o',control],'compile-control')
        source=fixture/'Media'; source.mkdir(mode=0o700)
        media={}
        attributes={'com.apple.FinderInfo':b'WAVE'+bytes(28),'com.apple.ResourceFork':b'Owned synthetic media resource fork\x00'*13,'user.terndrive.media':b'Native attribute, no AppleDouble file'}
        for index in range(10):
            # Finder emits decomposed Unicode on this host; begin with that
            # explicit spelling so byte-for-byte name checks remain meaningful.
            name=f'Track {index+1:02d}.wav' if index<9 else unicodedata.normalize('NFD','Track 10 café 日本.wav')
            output=io.BytesIO()
            with wave.open(output,'wb') as audio:
                audio.setnchannels(1); audio.setsampwidth(2); audio.setframerate(8000)
                audio.writeframes(bytes([index,0])*16000)
            data=output.getvalue(); media[name]=data; (source/name).write_bytes(data)
            for attr,value in attributes.items(): base.xattrs.setxattr(source/name,attr,value)
            expected.append({'path':'Media/'+name,'bytes':len(data),'sha256':hashlib.sha256(data).hexdigest()})
        check('source exactly ten payloads',sorted(p.name for p in source.iterdir())==sorted(media))
        fd=os.open(image,os.O_RDWR|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
        if fd!=3: raise RuntimeError('Fresh fixture fd3 required')
        os.ftruncate(fd,base.SIZE); s=os.fstat(fd); identity=(s.st_dev,s.st_ino); valid_image()
        run([base.PINNED['formatter'][0],'--force','--quick','--sector-size','512','--cluster-size','4096','--partition-start','0','--heads','0','--sectors-per-track','0','--label','MEDIA_FIXTURE','/dev/fd/3'],'format',(3,))
        for n,(name,data) in enumerate(originals.items()):
            seed=fixture/f'seed-{n}'; seed.write_bytes(data)
            run([SOURCE_TOOLS/'ntfscp',image,seed,'/'+name],f'seed-{n}')
            check('baseline '+name,offline(f'baseline-{n}',name)==data)
            expected.append({'path':name,'bytes':len(data),'sha256':hashlib.sha256(data).hexdigest()})
        result['populatedImageSHA256']=sha(image)
        shortname_policy_flags(fd,0x80)
        result['shortNamesDisabled']=True
        mount('finder-media-rw',separate=False)
        valid_mount()
        script='''on run argv
with timeout of 30 seconds
tell application "Finder"
set sourceFolder to POSIX file (item 1 of argv) as alias
set destinationFolder to POSIX file (item 2 of argv) as alias
duplicate sourceFolder to destinationFolder
end tell
end timeout
return "owned ten-media-file Finder duplicate completed"
end run
'''
        with (fixture/'finder.applescript').open('x') as script_file: script_file.write(script)
        run(['/usr/bin/osascript',fixture/'finder.applescript',source,mountpoint],'finder-duplicate')
        result['actualFinderDuplicate']=True
        verify_media('Finder copy')
        unmount(); result['afterFinderImageSHA256']=sha(image)
        check('volume policy preserved after Finder copy',all(int.from_bytes(r[2][r[3]:r[3]+2],'little')==0x80 for r in fixture_volume_records(fd)))
        for index,entry in enumerate(expected):
            data=offline(f'offline-{index}',entry['path'])
            check('offline bytes '+entry['path'],len(data)==entry['bytes'] and hashlib.sha256(data).hexdigest()==entry['sha256'])
        mount('finder-media-rw-remount',separate=False); verify_media('writable remount'); unmount()
        check('volume policy preserved after writable remount',all(int.from_bytes(r[2][r[3]:r[3]+2],'little')==0x80 for r in fixture_volume_records(fd)))
        before=sha(image)
        mount('finder-media-readonly',readonly=True); verify_media('read-only remount'); unmount()
        after=sha(image)
        check('read-only whole image unchanged',before==after)
        result['readonlyBeforeSHA256']=before; result['readonlyAfterSHA256']=after
        for name,data in media.items():
            check('source preserved '+name,(source/name).read_bytes()==data)
            for attr,value in attributes.items(): check('source attribute '+name+' '+attr,base.xattrs.getxattr(source/name,attr)==value)
        valid_image()
        result['expected']=expected
        result['status']='passed-ten-media-finder-native-attributes-subset'
    except BaseException as error:
        result.update(status='failed',error=repr(error),failedStage=stage)
    finally:
        if worker is not None and worker.poll() is None and captured is not None and base.mount_row(mountpoint):
            try: unmount()
            except Exception as error: result['cleanupError']=repr(error)
        for x in [root_fd,ro_fd,fd]:
            if x is not None: os.close(x)
        result['remainingMount']=base.mount_row(mountpoint); result['workerPreservedIfAlive']=worker is not None and worker.poll() is None
        (fixture/'result.json').write_text(json.dumps(result,indent=2)+'\n')
        print(json.dumps({'status':result['status'],'result':str(fixture/'result.json'),'remainingMount':result['remainingMount'],'workerPreservedIfAlive':result['workerPreservedIfAlive']}))
    if result['status']!='passed-ten-media-finder-native-attributes-subset' or result['remainingMount'] or result['workerPreservedIfAlive']: raise SystemExit(1)
if __name__=='__main__': main()
