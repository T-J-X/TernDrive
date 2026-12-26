#!/usr/bin/env python3
"""Build pinned libbde and bundled dependencies privately; never install or open media."""
import argparse
import hashlib
import json
import os
import shutil
from pathlib import Path
import subprocess
import tarfile
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
BASE = ROOT/'.local/BitLocker'
VERSION = '20260916'
ARCHIVE_SHA256 = '22a27c81f7e8a513235c18d642889b690fefd34aa5ee687929103be62246da68'
ENV = {'PATH':'/usr/bin:/bin:/usr/sbin:/sbin', 'LC_ALL':'C', 'TMPDIR':'/tmp'}

def sha(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build', action='store_true', required=True)
    parser.parse_args()
    if not os.getuid() or os.getuid()!=os.geteuid(): raise SystemExit('Ordinary user required')
    BASE.mkdir(mode=0o700, exist_ok=True)
    archive=BASE/f'libbde-alpha-{VERSION}.tar.gz'
    if not archive.exists():
        content=urllib.request.urlopen(f'https://github.com/libyal/libbde/releases/download/{VERSION}/{archive.name}',timeout=30).read(4*1024*1024)
        if hashlib.sha256(content).hexdigest()!=ARCHIVE_SHA256: raise SystemExit('Source download digest mismatch')
        with archive.open('xb') as output: output.write(content)
    if sha(archive)!=ARCHIVE_SHA256: raise SystemExit('Pinned source archive differs')
    candidate=Path(tempfile.mkdtemp(prefix='library-',dir=BASE))
    build_root=Path(tempfile.mkdtemp(prefix='terndrive-bde-source-',dir='/tmp'))
    with tarfile.open(archive) as tar:
        for member in tar.getmembers():
            name=Path(member.name)
            if name.is_absolute() or '..' in name.parts or name.parts[0]!=f'libbde-{VERSION}' or not(member.isfile() or member.isdir()):
                raise SystemExit('Unexpected archive member')
        tar.extractall(build_root,filter='data')
    source=build_root/f'libbde-{VERSION}'
    pkgconfig=ROOT/'LocalSetup/NTFS/.work/pkgconf-3.0.7/pkgconf'
    alias=Path(tempfile.mkdtemp(prefix='terndrive-bde-build-',dir='/tmp'))/'pkg-config'
    alias.symlink_to(pkgconfig)
    environment=dict(ENV,PKG_CONFIG=str(alias))
    arguments=['./configure','--disable-shared','--enable-static','--disable-nls',
               '--disable-debug-output','--disable-verbose-output','--disable-python',
               '--disable-multi-threading-support','--without-openssl','--without-libfuse']
    arguments += ['--without-'+name for name in ['libcerror','libcthreads','libcdata','libclocale','libcnotify',
        'libcsplit','libuna','libcfile','libcpath','libbfio','libfcache','libfdatetime','libfguid','libfvalue','libhmac','libcaes']]
    for name, command in [('configure',arguments),('make',['/usr/bin/make','-j4','MAKE=/usr/bin/make'])]:
        with (candidate/(name+'.log')).open('xb') as output:
            subprocess.run(command,cwd=source,env=environment,stdout=output,stderr=subprocess.STDOUT,check=True)
    shutil.copytree(source,candidate/f'libbde-{VERSION}')
    source=candidate/f'libbde-{VERSION}'
    library=source/'libbde/.libs/libbde.a'
    record={'schema':1,'version':VERSION,'upstreamStatus':'alpha','archiveSHA256':ARCHIVE_SHA256,
        'source':str(source),'library':str(library),'librarySHA256':sha(library),
        'configureArguments':arguments,'installed':False,'physicalDeviceTouched':False,
        'builderSHA256':sha(Path(__file__)),
        'pkgConfigSHA256':sha(pkgconfig),
        'compilationDirectory':str(build_root),
        'staticLibraries':{str(p.relative_to(source)):sha(p) for p in source.glob('*/.libs/*.a')},
        'sourceHashes':{str(p.relative_to(source)):sha(p) for p in source.rglob('*')
                        if p.is_file() and p.suffix in ('.c','.h')}}
    result=candidate/'build-record.json'
    result.write_text(json.dumps(record,indent=2)+'\n')
    print(json.dumps({'record':str(result),'source':str(source),'librarySHA256':sha(library)}))

if __name__=='__main__':main()
