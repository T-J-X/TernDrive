#!/usr/bin/env python3
"""Opt-in guest-only Windows NTFS qualification. Never attaches images on macOS."""
import argparse, fcntl, hashlib, json, os, pathlib, resource, secrets, shutil, signal, socket, stat, struct, subprocess, time, uuid
import xml.etree.ElementTree as ET
ROOT=pathlib.Path(__file__).resolve().parents[2]
BASE=ROOT/'.local/WindowsQualification'
SOURCE=pathlib.Path(__file__).resolve().parent
ISO=BASE/'SERVER_EVAL_x64FRE_en-us.iso'
ISO_SHA256='3e4fa6d8507b554856fc9ca6079cc402df11a8b79344871669f0251535255325'
GiB=1024**3
MAC_ORIGIN_LEASES={
    'mac256': {
        'lease':'.build/existing-ntfs-fixtures/windows-roundtrip-n6rjwvbg/windows-verification-lease.json',
        'sha256':'02ce3d3063cb4f226b3480254bc8348856153965e5d67bc895e92c94eb961136',
        'nonce':'0c4a16bacb819181fbf2ccc5c6f1cda087207fa6b3bca454',
        'bytes':268435456,
        'receipt':'.build/provider-native-xattrs/fixture-existing-jzc9g1do/result.json'
    },
    'block512': {
        'lease':'.build/existing-ntfs-fixtures/windows-block-roundtrip-qr2peqmr/windows-verification-lease.json',
        'sha256':'879da188fbe77d7a6e9292116fbe3752bfc6ab50259f9ef412c8990a8b6fc377',
        'nonce':'1fde555cd976fdcfc4c6008c276dafcce2823215ec8f43fa',
        'bytes':536870912,
        'receipt':'.build/existing-ntfs-block/source-8gt0odia/result.json',
        'blockReceipt':'.build/existing-ntfs-block/owned-block-3de2fa2b-f7a6-4f53-af7f-936c721a4a54/block-fixture.json'
    }
}

def write_json(path,value):
    path.write_text(json.dumps(value,indent=2)+'\n'); os.chmod(path,0o600)

def sha(path):
    h=hashlib.sha256()
    with path.open('rb') as f:
        while b:=f.read(4*1024**2): h.update(b)
    return h.hexdigest()

def regular(path, expected=None):
    s=path.lstat()
    if not stat.S_ISREG(s.st_mode) or s.st_uid!=os.getuid() or s.st_nlink!=1: raise RuntimeError('Not an owned single-link regular file: '+str(path))
    value={'device':s.st_dev,'inode':s.st_ino,'bytes':s.st_size}
    if expected is not None and value!=expected: raise RuntimeError('Owned file identity changed: '+str(path))
    return value

def space(additional=0):
    free=shutil.disk_usage(BASE).free
    if free<8*GiB+additional: raise RuntimeError('Insufficient space to retain the 8 GiB reserve')
    return free

def case_path(caseid):
    if str(uuid.UUID(caseid))!=caseid: raise ValueError('Only generated case UUIDs accepted')
    path=BASE/'cases'/caseid
    if path.is_symlink() or path.resolve()!=path or path.stat().st_uid!=os.getuid(): raise RuntimeError('Invalid case directory')
    return path

def seed(case, request, first=False):
    tree=case/'seed'
    data=tree/'TernDriveOwnedSeed'; data.mkdir(parents=True,exist_ok=True)
    write_json(data/'request.json',request)
    if first:
        write_json(data/'identity.json',{'nonce':request['nonce']})
        (data/'qualification.ps1').write_text((SOURCE/'qualification.ps1').read_text(),encoding='utf-8-sig')
        (data/'setupcomplete.cmd').write_bytes((SOURCE/'setupcomplete.cmd').read_bytes().replace(b'\n',b'\r\n'))
        (data/'payload.bin').write_bytes(bytes(range(256))*32768)
        password='GuestOnly!'+secrets.token_hex(16)
        unattend='''<unattend xmlns="urn:schemas-microsoft-com:unattend"><settings pass="windowsPE"><component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"><SetupUILanguage><UILanguage>en-US</UILanguage></SetupUILanguage><InputLocale>en-US</InputLocale><SystemLocale>en-US</SystemLocale><UILanguage>en-US</UILanguage><UserLocale>en-US</UserLocale></component><component name="Microsoft-Windows-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"><DiskConfiguration><Disk><DiskID>0</DiskID><WillWipeDisk>true</WillWipeDisk><CreatePartitions><CreatePartition><Order>1</Order><Type>Primary</Type><Size>500</Size></CreatePartition><CreatePartition><Order>2</Order><Type>Primary</Type><Extend>true</Extend></CreatePartition></CreatePartitions><ModifyPartitions><ModifyPartition><Order>1</Order><PartitionID>1</PartitionID><Active>true</Active><Format>NTFS</Format><Label>System</Label></ModifyPartition><ModifyPartition><Order>2</Order><PartitionID>2</PartitionID><Format>NTFS</Format><Label>Windows</Label><Letter>C</Letter></ModifyPartition></ModifyPartitions></Disk></DiskConfiguration><ImageInstall><OSImage><InstallFrom><MetaData><Key>/IMAGE/INDEX</Key><Value>1</Value></MetaData></InstallFrom><InstallTo><DiskID>0</DiskID><PartitionID>2</PartitionID></InstallTo><WillShowUI>OnError</WillShowUI></OSImage></ImageInstall><UserData><AcceptEula>true</AcceptEula><FullName>Owned Qualification</FullName><Organization>Local Evaluation</Organization></UserData></component></settings><settings pass="specialize"><component name="Microsoft-Windows-Deployment" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"><RunSynchronous><RunSynchronousCommand><Order>1</Order><Description>Copy owned offline qualification script</Description><Path>cmd.exe /c for %D in (D E F G H I J) do @if exist %D:\\TernDriveOwnedSeed\\setupcomplete.cmd xcopy %D:\\TernDriveOwnedSeed C:\\Windows\\Setup\\Scripts\\ /E /I /Y</Path></RunSynchronousCommand></RunSynchronous></component></settings><settings pass="oobeSystem"><component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"><TimeZone>UTC</TimeZone><UserAccounts><AdministratorPassword><Value>PASSWORD</Value><PlainText>true</PlainText></AdministratorPassword></UserAccounts><OOBE><HideEULAPage>true</HideEULAPage><HideOnlineAccountScreens>true</HideOnlineAccountScreens><HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE><ProtectYourPC>3</ProtectYourPC></OOBE></component></settings></unattend>'''
        doc=ET.fromstring(unattend.replace('PASSWORD',password)); ns={'u':'urn:schemas-microsoft-com:unattend'}
        # Windows Setup list entries require the public WCM action annotation.
        ET.register_namespace('', 'urn:schemas-microsoft-com:unattend')
        ET.register_namespace('wcm','http://schemas.microsoft.com/WMIConfig/2002/State')
        for name in ('Disk','CreatePartition','ModifyPartition','MetaData','RunSynchronousCommand'):
            for el in doc.findall('.//u:'+name,ns): el.set('{http://schemas.microsoft.com/WMIConfig/2002/State}action','add')
        ET.ElementTree(doc).write(tree/'Autounattend.xml',encoding='utf-8',xml_declaration=True)
    out=case/('seed-initialize.iso' if request['phase']=='initialize' else 'seed-verify.iso')
    if out.exists(): raise RuntimeError('Seed ISO already exists; no implicit overwrite')
    subprocess.run(['/opt/homebrew/bin/xorriso','-as','mkisofs','-quiet','-J','-r','-V','TDWINSEED','-o',str(out),str(tree)],check=True)
    return out

def create():
    space(11*GiB)
    source=json.loads((BASE/'server2022-download.json').read_text())
    if regular(ISO)['bytes']!=5044094976 or source['sha256']!=ISO_SHA256 or sha(ISO)!=ISO_SHA256: raise RuntimeError('Official ISO bytes changed')
    ident=str(uuid.uuid4()); case=BASE/'cases'/ident; case.mkdir(parents=True,mode=0o700)
    with (case/'fixture.raw').open('xb') as f: f.truncate(GiB)
    subprocess.run(['/opt/homebrew/bin/qemu-img','create','-f','qcow2',str(case/'system.qcow2'),'32G'],check=True)
    request={'schema':1,'nonce':secrets.token_hex(24),'phase':'initialize'}
    cd=seed(case,request,True)
    m={'schema':1,'case':ident,'nonce':request['nonce'],'phase':'initialize','createdAt':time.time(),'isoSHA256':source['sha256'],'fixture':regular(case/'fixture.raw'),'system':regular(case/'system.qcow2'),'seed':cd.name,'state':'ready'}
    write_json(case/'case.json',m); print(ident)

def clone_flag_experiment(source, setting=0):
    space(2*GiB)
    original=json.loads((source/'case.json').read_text())
    if original['exitCode']!=0 or setting not in (0,1): raise RuntimeError('Need completed Windows fixture and bounded setting')
    if original['state']=='leased-partition' and original['phase']=='initialize':
        pristine=source/'pristine-whole.raw';origin=source
    elif original['state']=='clean-exit' and original['phase']=='flag-experiment':
        pristine=source/'fixture.raw';origin=case_path(original.get('originalCase',original['independentCloneOf']))
    else: raise RuntimeError('Source is not a completed independent fixture')
    regular(pristine)
    if sha(pristine)!=original['fixtureSHA256']: raise RuntimeError('Pristine whole image changed')
    regular(source/'system.qcow2',original['system'])
    events=json.loads((origin/'initialize-events.json').read_text())
    manifests=[e['value'] for e in events if e.get('kind')=='manifest']
    if len(manifests)!=1 or len(manifests[0])!=66: raise RuntimeError('Missing original Windows corpus')
    ident=str(uuid.uuid4());case=BASE/'cases'/ident;case.mkdir(mode=0o700)
    for src,dst in ((pristine,case/'fixture.raw'),(source/'system.qcow2',case/'system.qcow2')):
        subprocess.run(['/bin/cp','-c',str(src),str(dst)],check=True);regular(dst)
    tree=case/'seed';data=tree/'TernDriveOwnedSeed';data.mkdir(parents=True)
    nonce=secrets.token_hex(24)
    request={'schema':1,'nonce':nonce,'phase':'flag-experiment','setting':setting,'expected':manifests[0]}
    write_json(data/'request.json',request)
    (data/'flag_experiment.ps1').write_text((SOURCE/'flag_experiment.ps1').read_text(),encoding='utf-8-sig')
    account=ET.parse(origin/'seed'/'Autounattend.xml').find('.//{urn:schemas-microsoft-com:unattend}AdministratorPassword/{urn:schemas-microsoft-com:unattend}Value').text
    write_json(case/'guest-account.json',{'user':'Administrator','password':account})
    cd=case/'seed-experiment.iso'
    subprocess.run(['/opt/homebrew/bin/xorriso','-as','mkisofs','-quiet','-J','-r','-V','TDWINSEED','-o',str(cd),str(tree)],check=True)
    m={'schema':1,'case':ident,'nonce':nonce,'phase':'flag-experiment','createdAt':time.time(),'isoSHA256':ISO_SHA256,'fixture':regular(case/'fixture.raw'),'system':regular(case/'system.qcow2'),'seed':cd.name,'state':'ready','independentCloneOf':original['case'],'originalCase':origin.name,'beforeFixtureSHA256':sha(case/'fixture.raw')}
    if m['beforeFixtureSHA256']!=original['fixtureSHA256']: raise RuntimeError('Cloned bytes mismatch')
    write_json(case/'case.json',m);print(ident)

def qmp(case,execute):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(3); sock.connect(str(BASE/('q-'+case.name[:12]+'.sock'))); f=sock.makefile('rwb'); f.readline()
        for cmd in ('qmp_capabilities',execute):
            f.write((json.dumps({'execute':cmd})+'\n').encode()); f.flush()
            while True:
                response=json.loads(f.readline())
                if 'return' in response or 'error' in response: break
        return response

def run(case):
    m=json.loads((case/'case.json').read_text())
    if m['state']!='ready': raise RuntimeError('Case is not ready; no implicit restart')
    regular(case/'fixture.raw',m['fixture']); regular(case/'system.qcow2',m['system'])
    regular(ISO); regular(case/m['seed']); space(2*GiB)
    phase=m['phase']; serial=case/(phase+'-serial.jsonl')
    if serial.exists(): raise RuntimeError('Existing run output refuses replay')
    args=['/opt/homebrew/bin/qemu-system-x86_64','-machine','pc,accel=tcg','-cpu','max','-m','3072','-smp','4','-nic','none','-display','none','-vga','std','-serial','file:'+str(serial),'-qmp','unix:'+str(BASE/('q-'+case.name[:12]+'.sock'))+',server=on,wait=off','-boot','once=d' if phase=='initialize' else 'c','-drive','file='+str(case/'system.qcow2')+',format=qcow2,if=none,id=system','-device','ide-hd,drive=system,bus=ide.0,unit=0,serial=TDWINSYSTEM0001,werror=stop,rerror=stop','-drive','file='+str(case/'fixture.raw')+',format=raw,if=none,id=fixture','-device','ide-hd,drive=fixture,bus=ide.0,unit=1,serial=TDWINFIXTURE0001,werror=stop,rerror=stop','-drive','file='+str(ISO)+',format=raw,media=cdrom,if=ide,index=2,readonly=on','-drive','file='+str(case/m['seed'])+',format=raw,media=cdrom,if=ide,index=3,readonly=on']
    if phase=='bitlocker-initialize':
        uuid.UUID(m['bitLockerFixtureID'])
        private_socket=BASE/('k-'+uuid.UUID(case.name).hex[:12]+'.sock')
        if private_socket.exists(): raise RuntimeError('Refusing existing private credential ingress')
        args.extend(['-chardev','socket,id=secret,path='+str(private_socket)+',server=on,wait=off','-serial','chardev:secret'])
    write_json(case/(phase+'-argv.json'),args)
    write_json(case/(phase+'-harness-identity.json'), {
        'schema': 1, 'phase': phase, 'nonce': m['nonce'], 'recordedAt': time.time(),
        'seedSHA256': sha(case/m['seed']), 'isoSHA256': m['isoSHA256'],
        'sourceFiles': {str(path.relative_to(ROOT)): sha(path)
                        for path in sorted(SOURCE.iterdir())
                        if path.is_file() and path.suffix in ('.py', '.ps1', '.cmd')}
    })
    def limits():
        # Return EFBIG to QEMU's stop-on-error block policy instead of killing it.
        signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
        resource.setrlimit(resource.RLIMIT_FSIZE,(12*GiB,12*GiB))
        resource.setrlimit(resource.RLIMIT_CORE,(0,0))
    with (case/(phase+'-qemu.log')).open('xb') as log:
        process=subprocess.Popen(args,stdin=subprocess.DEVNULL,stdout=log,stderr=subprocess.STDOUT,preexec_fn=limits)
        m.update(state='running',pid=process.pid,startedAt=time.time());write_json(case/'case.json',m)
        print(json.dumps({'case':m['case'],'pid':process.pid,'phase':phase}),flush=True)
        last=0
        while process.poll() is None:
            if shutil.disk_usage(BASE).free<9*GiB or time.time()-m['startedAt']>3600 or (case/'system.qcow2').stat().st_size>11*GiB:
                response=qmp(case,'stop');m.update(state='paused-resource-limit',qmpStop=response);write_json(case/'case.json',m)
                print('Guest paused at its space, growth or one-hour boundary; inspect and resume explicitly',flush=True)
                return
            if time.monotonic()-last>30:
                print(json.dumps({'runningSeconds':round(time.time()-m['startedAt']),'freeGiB':round(shutil.disk_usage(BASE).free/GiB,2),'systemAllocatedGiB':round((case/'system.qcow2').stat().st_blocks*512/GiB,2),'serialBytes':serial.stat().st_size if serial.exists() else 0}),flush=True);last=time.monotonic()
            time.sleep(2)
    entries=[]
    for line in (serial.read_text(errors='replace') if serial.exists() else '').splitlines():
        try: entries.append(json.loads(line))
        except ValueError: pass
    ok=any(e.get('kind')=='success' and e.get('value',{}).get('nonce')==m['nonce'] and e.get('value',{}).get('phase')==phase for e in entries)
    m.update(state='clean-exit' if process.returncode==0 and ok else 'uncertain-exit',exitCode=process.returncode,finishedAt=time.time(),fixture=regular(case/'fixture.raw'),fixtureSHA256=sha(case/'fixture.raw'),system=regular(case/'system.qcow2'))
    write_json(case/'case.json',m);write_json(case/(phase+'-events.json'),entries)
    print(json.dumps({'state':m['state'],'fixtureSHA256':m['fixtureSHA256']}))
    if m['state']!='clean-exit': raise RuntimeError('Guest clean completion was not proven')

def extract(case):
    m=json.loads((case/'case.json').read_text())
    if m['state']!='clean-exit' or m['phase']!='initialize': raise RuntimeError('Need initial clean Windows exit')
    raw=case/'fixture.raw';regular(raw,m['fixture'])
    if sha(raw)!=m['fixtureSHA256']: raise RuntimeError('Whole fixture changed')
    with raw.open('rb') as f:
        mbr=f.read(512)
        if mbr[510:]!=b'\x55\xaa': raise RuntimeError('Invalid MBR')
        entries=[mbr[446+i*16:462+i*16] for i in range(4)]
        used=[e for e in entries if e[4]]
        if len(used)!=1 or used[0][4]!=7: raise RuntimeError('Expected one NTFS MBR partition')
        start,count=struct.unpack_from('<II',used[0],8);offset=start*512;length=count*512
        if offset!=1048576 or length>GiB-offset or length<512*1024**2: raise RuntimeError('Unexpected extent')
        space(2*GiB)
        pristine=case/'pristine-whole.raw'
        if pristine.exists(): raise RuntimeError('Pristine artifact already exists')
        # APFS copy-on-write retains an independent inode without duplicating
        # the whole logical sparse disk before any Mac-side writes.
        subprocess.run(['/bin/cp','-c',str(raw),str(pristine)],check=True)
        regular(pristine)
        if sha(pristine)!=m['fixtureSHA256']: raise RuntimeError('Pristine clone mismatch')
        f.seek(offset)
        with (case/'partition.raw').open('xb') as out:
            remaining=length
            while remaining:
                block=f.read(min(4*1024**2,remaining))
                if not block: raise RuntimeError('Truncated extent')
                if block==bytes(len(block)): out.seek(len(block),1)
                else: out.write(block)
                remaining-=len(block)
            out.truncate(length)
            out.flush();os.fsync(out.fileno())
    lease={'schema':1,'case':m['case'],'nonce':m['nonce'],'holder':'existing_mount_next','state':'available-for-inspection','path':str(case/'partition.raw'),'identity':regular(case/'partition.raw'),'sha256':sha(case/'partition.raw'),'offset':offset,'length':length,'wholeIdentity':m['fixture'],'wholeSHA256':m['fixtureSHA256']}
    write_json(case/'lease.json',lease);m['state']='leased-partition';write_json(case/'case.json',m);print(json.dumps(lease,indent=2))

def prepare_verify(case):
    m=json.loads((case/'case.json').read_text())
    if m['state']!='leased-partition' or m['phase']!='initialize': raise RuntimeError('No initial partition lease to settle')
    lease=json.loads((case/'lease.json').read_text())
    release_path=case/'macos-release.json'
    if regular(release_path)['bytes']>512*1024: raise RuntimeError('Oversized release receipt')
    release=json.loads(release_path.read_text())
    if release.get('case')!=m['case'] or release.get('nonce')!=m['nonce'] or release.get('normalUnmount') is not True or release.get('workerExited') is not True: raise RuntimeError('Missing clean lease release')
    partition=case/'partition.raw';raw=case/'fixture.raw'
    regular(partition,lease['identity']);regular(partition,release['partitionIdentity']);regular(raw,lease['wholeIdentity'])
    if sha(partition)!=release['partitionSHA256'] or sha(raw)!=lease['wholeSHA256'] or sha(case/'pristine-whole.raw')!=lease['wholeSHA256']: raise RuntimeError('Image integrity mismatch')
    expected=release.get('expected',[])
    if not 67<=len(expected)<=1024: raise RuntimeError('Missing or excessive expected corpus')
    lookup={}
    for entry in expected:
        path=entry.get('path','')
        if not isinstance(path,str) or len(path)>1000 or path.startswith('/') or '\\' in path or '\0' in path or ':' in path or any(p in ('','.','..') for p in path.split('/')) or path in lookup: raise RuntimeError('Invalid expected relative path')
        digest=entry.get('sha256','')
        if len(digest)!=64 or any(c not in '0123456789abcdef' for c in digest) or not isinstance(entry.get('bytes'),int) or not 0<=entry['bytes']<=GiB: raise RuntimeError('Invalid expected hash/size')
        lookup[path]=entry
    events=json.loads((case/'initialize-events.json').read_text())
    initial=[e['value'] for e in events if e.get('kind')=='manifest']
    if len(initial)!=1: raise RuntimeError('Missing original Windows manifest')
    for original in initial[0]:
        if lookup.get(original['path'])!=original: raise RuntimeError('Release does not preserve original Windows bytes')
    m['state']='merging-returned-partition';write_json(case/'case.json',m)
    with partition.open('rb') as source,raw.open('r+b') as destination:
        destination.seek(lease['offset']);remaining=lease['length']
        while remaining:
            block=source.read(min(4*1024**2,remaining))
            if not block: raise RuntimeError('Truncated returned extent')
            old=destination.read(len(block))
            if old!=block:
                destination.seek(-len(old),1)
                destination.write(block)
            remaining-=len(block)
        destination.flush();os.fsync(destination.fileno())
    # The original installation answer file must not be rediscovered on recheck.
    (case/'seed'/'Autounattend.xml').unlink()
    cd=seed(case,{'schema':1,'nonce':m['nonce'],'phase':'verify','expected':expected})
    m.update(state='ready',phase='verify',seed=cd.name,fixture=regular(raw),fixtureSHA256=sha(raw))
    write_json(case/'merge-receipt.json',{'case':m['case'],'nonce':m['nonce'],'partitionSHA256':release['partitionSHA256'],'wholeSHA256':m['fixtureSHA256'],'offset':lease['offset'],'length':lease['length']})
    write_json(case/'case.json',m);print(json.dumps({'state':'ready','phase':'verify','case':m['case']}))

def main():
    p=argparse.ArgumentParser();p.add_argument('--run-owned-windows-fixture',action='store_true',required=True);p.add_argument('action',choices=['create','run','extract','prepare-verify','clone-flag','reverse-flag']);p.add_argument('--case');a=p.parse_args()
    if os.getuid()==0: raise RuntimeError('Run as the ordinary signed-in user')
    if a.action=='create': create();return
    case=case_path(a.case)
    with (case/'harness.lock').open('a+') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        {'run':run,'extract':extract,'prepare-verify':prepare_verify,'clone-flag':clone_flag_experiment,'reverse-flag':lambda source:clone_flag_experiment(source,1)}[a.action](case)
if __name__=='__main__':
    os.umask(0o077)
    main()
