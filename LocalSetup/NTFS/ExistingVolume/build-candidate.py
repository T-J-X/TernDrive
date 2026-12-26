#!/usr/bin/env python3
"""Build isolated existing-NTFS admission candidate; no installation or mounting."""
import argparse
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import tarfile

HERE=Path(__file__).resolve().parent
spec=importlib.util.spec_from_file_location('iconbuild', HERE.parent/'build-volume-icon-candidate.py')
base=importlib.util.module_from_spec(spec); spec.loader.exec_module(base)

def replace_once(text, before, after):
    if text.count(before)!=1: raise RuntimeError('Upstream patch anchor changed')
    return text.replace(before,after)

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-existing-candidate',action='store_true',required=True)
    parser.parse_args()
    if not base.os.getuid() or base.os.getuid()!=base.os.geteuid(): raise SystemExit('Ordinary user required')
    if base.sha(base.ARCHIVE)!=base.ARCHIVE_SHA: raise SystemExit('Source archive differs')
    for name,sha in base.FROZEN_HASHES.items():
        if base.sha(base.FROZEN/name)!=sha: raise SystemExit('Frozen predecessor differs')
    scratch=base.ROOT/'.build/existing-ntfs-candidate'; scratch.mkdir(parents=True,exist_ok=True)
    if scratch.resolve()!=scratch or scratch.stat().st_uid!=base.os.getuid(): raise SystemExit('Scratch ancestry differs')
    candidate=Path(tempfile.mkdtemp(prefix='candidate-',dir=scratch))
    with tarfile.open(base.ARCHIVE) as archive:
        for member in archive.getmembers():
            p=Path(member.name)
            if p.is_absolute() or '..' in p.parts or p.parts[0]!='ntfs-3g-2026.9.18' or not(member.isfile() or member.isdir()): raise SystemExit('Archive member differs')
        archive.extractall(candidate,filter='data')
    source=candidate/'ntfs-3g-2026.9.18'
    def run(args,name,env=base.ENV):
        with (candidate/(name+'.log')).open('xb') as log:
            subprocess.run([str(x) for x in args],cwd=source,env=env,stdout=log,stderr=subprocess.STDOUT,check=True)
    patches={name:base.sha(base.SETUP/(name+'.patch')) for name in ['descriptor-operand','volume-icon-option']}
    for name in patches: run(['/usr/bin/patch','--batch','--forward','--fuzz=0','-p1','-i',base.SETUP/(name+'.patch')],name)
    header=HERE/'ntfs-existing-admission.h'; header_sha=base.sha(header)
    shutil.copy2(header,source/'src'/header.name)
    worker_source=source/'src/ntfs-3g.c'; text=worker_source.read_text()
    text=replace_once(text,'static int ntfs_open(const char *device)', '#include "ntfs-existing-admission.h"\n\nstatic int ntfs_open(const char *device)')
    text=replace_once(text,'\tctx->vol = ntfs_mount(device, flags);','''\t/* Mandatory admission before the first upstream writable open. */
\tif (strcmp(device, "/dev/fd/3")) {
\t\tfprintf(stderr, "TERNDRIVE_EXISTING_REFUSED_V1 reason=device-operand writes=0\\n");
\t\texit(78);
\t}
\tif (!ctx->ro) {
\t\tconst char *reason = "unsafe-options";
\t\tunsigned writes = 0;
\t\tif (ctx->recover || ctx->hiberfile ||
\t\t    !terndrive_existing_admission(&reason, &writes)) {
\t\t\tfprintf(stderr, "TERNDRIVE_EXISTING_REFUSED_V1 reason=%s writes=%u\\n", reason, writes);
\t\t\texit(writes ? 79 : 78);
\t\t}
\t\tfprintf(stderr, "TERNDRIVE_EXISTING_ADMITTED_V1 reason=%s writes=0\\n", reason);
\t}
\tctx->vol = ntfs_mount(device, flags);''')
    text=replace_once(text,'(inherited_flags & O_ACCMODE) == O_RDWR &&','((inherited_flags & O_ACCMODE) == O_RDWR ||\n\t\t     (inherited_flags & O_ACCMODE) == O_RDONLY) &&')
    worker_source.write_text(text)
    io=source/'libntfs-3g/unix_io.c'; text=io.read_text()
    text=replace_once(text,'!strcmp(dev->d_name, "/dev/fd/3") && flags == O_RDWR &&\n\t    S_ISBLK(sbuf.st_mode)', '!strcmp(dev->d_name, "/dev/fd/3")')
    text=replace_once(text,'(inherited_flags & O_ACCMODE) == O_RDWR &&\n\t\t    !fstat(3, &inherited) && S_ISBLK(inherited.st_mode) &&','(flags & ~(O_ACCMODE | O_EXCL)) == 0 &&\n\t\t    ((flags & O_ACCMODE) == O_RDONLY || (flags & O_ACCMODE) == O_RDWR) &&\n\t\t    (inherited_flags & O_ACCMODE) == (flags & O_ACCMODE) &&\n\t\t    !fstat(3, &inherited) &&\n\t\t    (S_ISBLK(inherited.st_mode) || S_ISREG(inherited.st_mode)) &&\n\t\t    (inherited.st_mode & S_IFMT) == (sbuf.st_mode & S_IFMT) &&')
    text=replace_once(text,'if (stat(dev->d_name, &sbuf)) {', 'if ((!strcmp(dev->d_name, "/dev/fd/3") ? fstat(3, &sbuf) : stat(dev->d_name, &sbuf))) {')
    io.write_text(text)
    layout=source/'include/ntfs-3g/layout.h'; text=layout.read_text()
    text=replace_once(text,'\tVOLUME_FLAGS_MASK\t\t= const_cpu_to_le16(0xc03f),',
        '\t/* Qualified Windows per-volume 8dot3name policy; preserve on dirty-bit updates. */\n'
        '\tVOLUME_SHORT_NAMES_DISABLED\t= const_cpu_to_le16(0x0080),\n'
        '\tVOLUME_FLAGS_MASK\t\t= const_cpu_to_le16(0xc0bf),')
    layout.write_text(text)
    volume_source=source/'libntfs-3g/volume.c'; text=volume_source.read_text()
    text=replace_once(text,'vol->flags = c->flags = flags & VOLUME_FLAGS_MASK;',
        '/* This mount provider never changes the Windows short-name policy. */\n'
        '\tvol->flags = c->flags = ((flags & ~VOLUME_SHORT_NAMES_DISABLED) |\n'
        '\t\t(vol->flags & VOLUME_SHORT_NAMES_DISABLED)) & VOLUME_FLAGS_MASK;')
    volume_source.write_text(text)
    alias=Path(tempfile.mkdtemp(prefix='terndrive-existing-sdk-',dir='/tmp'))/'sdk'
    alias.symlink_to(base.WORK/'macfuse-package/Core.pkg/Payload',target_is_directory=True)
    pkg=alias.parent/'pkgconf'; pkg.symlink_to(base.WORK/'pkgconf-3.0.7/pkgconf')
    env=dict(base.ENV,PKG_CONFIG=str(pkg),FUSE_MODULE_CFLAGS=f'-I{alias}/usr/local/include/fuse -D_FILE_OFFSET_BITS=64',FUSE_MODULE_LIBS=f'-L{alias}/usr/local/lib -lfuse -pthread')
    configuration=['./configure','--with-fuse=external','--disable-shared','--disable-plugins','--disable-ldconfig','--without-uuid','--without-hd']
    run(configuration,'configure',env); run(['/usr/bin/make','-j4','MAKE=/usr/bin/make'],'make',env)
    payload=candidate/'payload'; (payload/'bin').mkdir(parents=True); (payload/'lib').mkdir()
    worker=payload/'bin/ntfs-3g'; library=payload/'lib/libfuse.2.dylib'
    shutil.copy2(source/'src/ntfs-3g',worker); shutil.copy2(base.FROZEN/'lib/libfuse.2.dylib',library)
    run(['/usr/bin/install_name_tool','-change','/usr/local/lib/libfuse.2.dylib','@loader_path/../lib/libfuse.2.dylib',worker],'relocate')
    run(['/usr/bin/codesign','--force','--sign','-','--timestamp=none',worker],'adhoc-sign')
    probe=candidate/'existing-admission-probe'
    run(['/usr/bin/xcrun','clang','-std=c17','-Wall','-Wextra','-Werror','-DHAVE_CONFIG_H','-I'+str(source),'-I'+str(source/'include/ntfs-3g'),'-I'+str(source/'src'),base.ROOT/'Tests/ProviderQualification/NTFS/existing_admission_probe.c',source/'libntfs-3g/.libs/libntfs-3g.a','-framework','CoreFoundation','-o',probe],'compile-probe')
    launcher_sources=candidate/'launcher-source'
    (launcher_sources/'ExistingVolume').mkdir(parents=True)
    (launcher_sources/'Launcher').mkdir()
    launcher_inputs=[HERE/'launcher.c',HERE.parent/'Launcher/ntfs-mount-label.h']
    launcher_hashes={str(p.relative_to(base.ROOT)):base.sha(p) for p in launcher_inputs}
    for p in launcher_inputs:
        shutil.copy2(p,launcher_sources/p.parent.name/p.name)
    launcher=payload/'bin/ntfs-existing-launcher'
    run(['/usr/bin/xcrun','clang','-std=c17','-Wall','-Wextra','-Werror',launcher_sources/'ExistingVolume/launcher.c','-o',launcher],'compile-launcher')
    run([launcher,'--self-check'],'launcher-self-check')
    for p in launcher_inputs:
        if base.sha(p)!=launcher_hashes[str(p.relative_to(base.ROOT))]: raise SystemExit('Launcher source changed during build')
    if base.sha(header)!=header_sha: raise SystemExit('Admission source changed during build')
    record={'status':'built-not-mount-qualified','candidate':str(candidate),'worker':str(worker),'workerSHA256':base.sha(worker),'probe':str(probe),'probeSHA256':base.sha(probe),'sourceArchiveSHA256':base.ARCHIVE_SHA,'patchSHA256':patches,'admissionSHA256':header_sha,'builderSHA256':base.sha(Path(__file__)),'libfuseSHA256':base.sha(library),'configureArguments':configuration,'sourceSHA256':{str(p.relative_to(source)):base.sha(p) for p in [worker_source,io,layout,volume_source,source/'src'/header.name]},'launcher':str(launcher),'launcherSHA256':base.sha(launcher),'launcherSourceSHA256':launcher_hashes,'installedArtifactsChanged':False,'physicalDeviceTouched':False}
    (candidate/'build-result.json').write_text(json.dumps(record,indent=2)+'\n'); (scratch/'latest.json').write_text(json.dumps(record,indent=2)+'\n')
    print(json.dumps(record))
if __name__=='__main__': main()
