#!/usr/bin/env python3
"""Compose pinned NTFS-3G and libbde into a fixed ordinary-user read-only worker."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

HERE=Path(__file__).resolve().parent
spec=importlib.util.spec_from_file_location('ntfsbase',HERE.parent/'NTFS/build-volume-icon-candidate.py')
base=importlib.util.module_from_spec(spec);spec.loader.exec_module(base)
ROOT=base.ROOT
BASE=ROOT/'.local/BitLocker'
ICON=ROOT/'App/Resources/FilesystemIcons/NTFS.icns'
ICON_SHA='104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd'

def replace_once(text,before,after):
    if text.count(before)!=1:raise SystemExit('Pinned NTFS source anchor differs')
    return text.replace(before,after)

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build',action='store_true',required=True)
    parser.add_argument('--library-record',type=Path,required=True)
    parser.add_argument('--library-record-sha256',required=True)
    args=parser.parse_args()
    record_path=args.library_record.resolve(strict=True)
    if not os.getuid() or os.getuid()!=os.geteuid() or BASE not in record_path.parents or base.sha(record_path)!=args.library_record_sha256:
        raise SystemExit('Ordinary-user pinned library record required')
    record=json.loads(record_path.read_text());bde=Path(record['source'])
    if bde.parent!=record_path.parent or record['archiveSHA256']!='22a27c81f7e8a513235c18d642889b690fefd34aa5ee687929103be62246da68':
        raise SystemExit('BDE source identity mismatch')
    bde_library=Path(record['library'])
    if base.sha(bde_library)!=record['librarySHA256']:raise SystemExit('BDE library changed')
    for relative,digest in record['sourceHashes'].items():
        if base.sha(bde/relative)!=digest:raise SystemExit('Recorded BDE source changed')
    if base.sha(base.ARCHIVE)!=base.ARCHIVE_SHA:raise SystemExit('NTFS archive changed')
    library=base.FROZEN/'lib/libfuse.2.dylib'
    if base.sha(library)!=base.FROZEN_HASHES['lib/libfuse.2.dylib']:raise SystemExit('FUSE dependency changed')
    if base.sha(ICON)!=ICON_SHA:raise SystemExit('Reviewed NTFS icon changed')
    inputs=[*HERE.glob('*.c'),*HERE.glob('*.h'),Path(__file__).resolve(),
            base.SETUP/'descriptor-operand.patch',base.SETUP/'volume-icon-option.patch',ICON,HERE.parent/'NTFS/build-volume-icon-candidate.py',
            ROOT/'Tests/ProviderQualification/BitLocker/source_probe.c']
    input_hashes={str(p.relative_to(ROOT)):base.sha(p) for p in inputs}
    candidate=Path(tempfile.mkdtemp(prefix='worker-',dir=BASE))
    adapter=candidate/'adapter';adapter.mkdir()
    for p in HERE.glob('*'):
        if p.suffix in ('.h','.c'):shutil.copyfile(p,adapter/p.name)
    with tarfile.open(base.ARCHIVE) as archive:
        for member in archive.getmembers():
            p=Path(member.name)
            if p.is_absolute() or '..' in p.parts or p.parts[0]!='ntfs-3g-2026.9.18' or not(member.isfile() or member.isdir()):
                raise SystemExit('Unexpected NTFS archive member')
        archive.extractall(candidate,filter='data')
    source=candidate/'ntfs-3g-2026.9.18'
    def run(arguments,name,env=base.ENV,cwd=source):
        with (candidate/(name+'.log')).open('xb') as output:
            subprocess.run([str(x) for x in arguments],cwd=cwd,env=env,stdout=output,stderr=subprocess.STDOUT,check=True)
    run(['/usr/bin/patch','--batch','--forward','--fuzz=0','-p1','-i',base.SETUP/'descriptor-operand.patch'],'descriptor-patch')
    run(['/usr/bin/patch','--batch','--forward','--fuzz=0','-p1','-i',base.SETUP/'volume-icon-option.patch'],'volume-icon-patch')
    alias=Path(tempfile.mkdtemp(prefix='terndrive-bde-ntfs-',dir='/tmp'))
    (alias/'sdk').symlink_to(base.WORK/'macfuse-package/Core.pkg/Payload',target_is_directory=True)
    (alias/'pkg-config').symlink_to(base.WORK/'pkgconf-3.0.7/pkgconf')
    env=dict(base.ENV,PKG_CONFIG=str(alias/'pkg-config'),
        FUSE_MODULE_CFLAGS=f'-I{alias}/sdk/usr/local/include/fuse -D_FILE_OFFSET_BITS=64',
        FUSE_MODULE_LIBS=f'-L{alias}/sdk/usr/local/lib -lfuse -pthread')
    run(['./configure','--with-fuse=external','--disable-shared','--disable-plugins','--disable-ldconfig','--without-uuid','--without-hd'],'configure',env)
    run(['/usr/bin/make','-j4','MAKE=/usr/bin/make'],'make',env)
    path=source/'src/ntfs-3g.c';text=path.read_text()
    text=replace_once(text,'static int ntfs_open(const char *device)', '#include "ntfs-readonly.h"\n\nstatic int ntfs_open(const char *device)')
    text=replace_once(text,'\tctx->vol = ntfs_mount(device, flags);','''\tif (strcmp(device, "/dev/fd/3") || !ctx->ro || ctx->recover || ctx->hiberfile) {
\t\terrno = EROFS;
\t\treturn -1;
\t}
\tctx->vol = td_bde_ntfs_mount();''')
    text=replace_once(text,'int main(int argc, char *argv[])','int terndrive_upstream_ntfs_main(int argc, char *argv[])')
    text=replace_once(text,'(inherited_flags & O_ACCMODE) == O_RDWR &&','(inherited_flags & O_ACCMODE) == O_RDONLY &&')
    path.write_text(text)
    include_bde=[bde,bde/'common',bde/'include',bde/'bdetools']+[p for p in bde.iterdir() if p.is_dir() and p.name.startswith('lib')]
    command=['/usr/bin/xcrun','clang','-O2','-g','-std=c17','-Wall','-Wextra','-Werror','-DHAVE_CONFIG_H']
    for p in include_bde:command+=['-I',p]
    run(command+['-c',adapter/'bde-source.c','-o',candidate/'bde-source.o'],'compile-bde-adapter')
    (candidate/'bin').mkdir();(candidate/'lib').mkdir();(candidate/'libexec').mkdir()
    (candidate/'resources').mkdir();shutil.copyfile(ICON,candidate/'resources/NTFS.icns')
    (candidate/'resources/NTFS.icns').chmod(0o644)
    shutil.copyfile(library,candidate/'lib/libfuse.2.dylib')
    worker=candidate/'bin/terndrive-bitlocker-ro'
    run(['/usr/bin/xcrun','clang','-O2','-g','-DHAVE_CONFIG_H','-DFUSE_USE_VERSION=26','-D_FILE_OFFSET_BITS=64',
        '-I',source,'-I',source/'include','-I',source/'include/ntfs-3g','-I',adapter,
        '-I',alias/'sdk/usr/local/include/fuse',path,source/'src/ntfs-3g_common.c',adapter/'worker-main.c',
        candidate/'bde-source.o',source/'libntfs-3g/.libs/libntfs-3g.a',bde_library,
        candidate/'lib/libfuse.2.dylib','-framework','CoreFoundation','-o',worker],'link-worker')
    run(['/usr/bin/install_name_tool','-change','@rpath/libfuse.2.dylib','@executable_path/../lib/libfuse.2.dylib',worker],'relocate')
    run(['/usr/bin/codesign','--force','--sign','-','--timestamp=none',worker],'adhoc-sign')
    dependencies=subprocess.check_output(['/usr/bin/otool','-L',worker],text=True)
    dependency_paths=[line.strip().split(' (',1)[0] for line in dependencies.splitlines()[1:]]
    if dependency_paths.count('@executable_path/../lib/libfuse.2.dylib')!=1 or any(
        p!='@executable_path/../lib/libfuse.2.dylib' and not p.startswith(('/usr/lib/','/System/Library/'))
        for p in dependency_paths):raise SystemExit('Unqualified worker dependency')
    invocation=subprocess.run([str(worker)],env=base.ENV,capture_output=True)
    if invocation.returncode!=64 or invocation.stdout or invocation.stderr:
        raise SystemExit('Worker dependency loading or closed argument check failed')
    launcher=candidate/'libexec/bitlocker-worker-launcher'
    run(['/usr/bin/xcrun','clang','-O2','-std=c17','-Wall','-Wextra','-Werror',
         adapter/'launcher.c','-o',launcher],'compile-launcher')
    run(['/usr/bin/codesign','--force','--sign','-','--timestamp=none',launcher],'adhoc-sign-launcher')
    probe=candidate/'source-probe'
    run(['/usr/bin/xcrun','clang','-std=c17','-Wall','-Wextra','-Werror','-I',adapter,
        ROOT/'Tests/ProviderQualification/BitLocker/source_probe.c',candidate/'bde-source.o',bde_library,
        '-o',probe],'compile-source-probe')
    result={'schema':1,'status':'compiled-not-unlock-qualified','worker':str(worker),'workerSHA256':base.sha(worker),
        'launcher':str(launcher),'launcherSHA256':base.sha(launcher),
        'volumeIcon':'resources/NTFS.icns','volumeIconSHA256':base.sha(candidate/'resources/NTFS.icns'),
        'libraryRecord':str(record_path),'libraryRecordSHA256':base.sha(record_path),'libbdeSHA256':base.sha(bde_library),
        'ntfsArchiveSHA256':base.ARCHIVE_SHA,'libfuseSHA256':base.sha(candidate/'lib/libfuse.2.dylib'),
        'sourceHashes':{str(p.relative_to(candidate)):base.sha(p) for p in [path,*adapter.iterdir()]},
        'dependencies':dependencies,'argumentRefusalExitCode':invocation.returncode,'installed':False,'physicalDeviceTouched':False}
    if any(base.sha(ROOT/p)!=digest for p,digest in input_hashes.items()):raise SystemExit('Build inputs changed during compilation')
    if base.sha(bde_library)!=record['librarySHA256'] or base.sha(library)!=base.FROZEN_HASHES['lib/libfuse.2.dylib']:
        raise SystemExit('Library input changed during compilation')
    result['inputHashes']=input_hashes
    result['fuseHeaderHashes']={str(p.relative_to(alias/'sdk')):base.sha(p)
        for p in (alias/'sdk/usr/local/include/fuse').rglob('*.h')}
    result['probe']=str(probe);result['probeSHA256']=base.sha(probe)
    output=candidate/'build-record.json';output.write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({'record':str(output),'worker':str(worker),'workerSHA256':result['workerSHA256']}))

if __name__=='__main__':main()
