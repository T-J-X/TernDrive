#!/usr/bin/env python3
"""Qualify only a newly generated Btrfs GPT image through retained block fd 3."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import errno
import importlib.util
from btrfs_mount_qualify import REPO, BASE, ENV, sha, set_xattr, verify_icon
from ext_mount_block_fixture import OwnedBlockFixture

def signed_local1_provider(expected_manifest_sha256):
    """Closed personally signed candidate selection; never accepts a payload path."""
    if not expected_manifest_sha256 or len(expected_manifest_sha256) != 64 or any(
            c not in '0123456789abcdef' for c in expected_manifest_sha256):
        raise SystemExit('signed local1 requires its exact manifest SHA-256')
    manifest = REPO/'.local/MountProviders/protected-existing-local1-manifest.json'
    if manifest.resolve(strict=True) != manifest or sha(manifest) != expected_manifest_sha256:
        raise SystemExit('signed local1 manifest identity mismatch')
    spec = importlib.util.spec_from_file_location('terndrive_mount_prepare', REPO/'LocalSetup/MountProviders/prepare.py')
    prepare = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(prepare)
    validated = prepare.validate_payload()
    if sha(manifest) != expected_manifest_sha256:
        raise SystemExit('signed local1 manifest changed during validation')
    provider = REPO/'.local/MountProviders/protected-existing-local1/linux/btrfs/bin/terndrive-btrfs-ro'
    if provider.resolve(strict=True) != provider or not validated['artifacts'][
            'linux/btrfs/bin/terndrive-btrfs-ro']['personalSignature']:
        raise SystemExit('signed local1 Btrfs worker is not the personally signed fixed artifact')
    return provider, {'path': str(manifest), 'sha256': expected_manifest_sha256}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--qualify-owned-block-image', action='store_true', required=True)
    parser.add_argument('--provider', type=Path)
    parser.add_argument('--provider-sha256')
    parser.add_argument('--signed-local1', action='store_true')
    parser.add_argument('--manifest-sha256')
    args = parser.parse_args()
    if os.getuid() == 0 or os.getuid() != os.geteuid():
        raise SystemExit('ordinary user required')
    if bool(args.provider) != bool(args.provider_sha256):
        raise SystemExit('explicit provider requires its expected SHA-256')
    if args.signed_local1 != bool(args.manifest_sha256) or (args.signed_local1 and args.provider):
        raise SystemExit('signed local1 requires only its manifest identity, not a provider path')
    signed_manifest = None
    if args.signed_local1:
        provider, signed_manifest = signed_local1_provider(args.manifest_sha256)
    elif args.provider:
        provider = args.provider.resolve(strict=True)
        if BASE not in provider.parents or sha(provider) != args.provider_sha256:
            raise SystemExit('candidate provider identity mismatch')
    else:
        build = json.loads(subprocess.check_output([sys.executable, str(REPO/'LocalSetup/Linux/BtrfsMount/build.py'), '--build'], text=True))
        provider = Path(build['provider'])
    output = subprocess.check_output([sys.executable, str(Path(__file__).with_name('btrfs_mount_fixture.py')),
                                      '--create-owned-fixture'], text=True)
    fixture_report = Path(next(line[7:] for line in output.splitlines() if line.startswith('REPORT=')))
    fixture = json.loads(fixture_report.read_text())
    assert fixture['passed'] and Path(fixture['image']).parent == fixture_report.parent
    block = OwnedBlockFixture.create(Path(fixture['image']), 'btrfs', fixture['image_sha256'])
    print('RUN_DIRECTORY=' + str(block.root), flush=True)
    block.report.update(provider=str(provider), providerSHA256=sha(provider),
                        signedManifest=signed_manifest,
                        fixtureReport=str(fixture_report), passed=False,
                        checks=[], normalUnmount=False, workerExit=None)
    block.save()
    block.attach()
    worker = None
    try:
        block.revalidate()
        with (block.root/'worker.log').open('wb') as log:
            worker = subprocess.Popen([str(provider), '--source-fd=3', str(block.mount)],
                pass_fds=(block.partition_fd,), stdout=log, stderr=log, env=ENV)
            for _ in range(300):
                if os.path.ismount(block.mount): break
                if worker.poll() is not None: raise RuntimeError('worker exited before mount')
                time.sleep(.05)
            else: raise RuntimeError('mount not observed')
            line = next(line for line in subprocess.check_output(['/sbin/mount'], text=True).splitlines()
                        if f' on {block.mount} (' in line)
            assert all(token in line for token in ['/dev/fd/3 on ', 'macfuse', 'read-only', 'nodev', 'nosuid', 'noexec'])
            block.report['mountObservation'] = line
            block.report['checks'].append('observed source, provider, read-only and containment flags')
            assert {entry.name for entry in block.mount.iterdir()} == {'payload.bin','inline.txt','empty','nested','.VolumeIcon.icns'}
            block.report['checks'].append('root enumeration')
            block.report['volumeIcon'] = verify_icon(block.mount, provider)
            block.report['checks'].append('virtual icon bytes and root FinderInfo custom-icon bit')
            for name, expected in fixture['payloads'].items():
                if name == '.VolumeIcon.icns': continue  # complete-image hash proves source preservation
                assert sha(block.mount/name) == expected['sha256']
                assert (block.mount/name).stat().st_size == expected['size']
                block.report['checks'].append('exact bytes '+name)
            assert os.readlink(block.mount/'nested/payload-link') == '../payload.bin'
            assert sha(block.mount/'nested/payload-link') == fixture['payloads']['payload.bin']['sha256']
            block.report['checks'].append('symlink target and bytes')
            expected=Path(fixture['payloads']['payload.bin']['expected_path']).read_bytes()
            fd=os.open(block.mount/'payload.bin',os.O_RDONLY)
            try:
                for offset,count in [(1,1),(4093,17),(65531,7777),(len(expected)-7,100),(len(expected),512)]:
                    assert os.pread(fd,count,offset)==expected[offset:offset+count]
            finally:os.close(fd)
            block.report['checks'].append('five odd/cross-sector/EOF reads')
            for name,operation in {
                'create':lambda:os.open(block.mount/'denied',os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600),
                'truncate':lambda:os.open(block.mount/'payload.bin',os.O_TRUNC|os.O_WRONLY),
                'unlink':lambda:os.unlink(block.mount/'inline.txt'),
                'rename':lambda:os.rename(block.mount/'inline.txt',block.mount/'changed'),
                'mkdir':lambda:os.mkdir(block.mount/'denied-dir'),
                'chmod':lambda:os.chmod(block.mount/'inline.txt',0o600),
                'xattr':lambda:set_xattr(block.mount/'inline.txt'),
            }.items():
                try:
                    value=operation()
                    if isinstance(value,int):os.close(value)
                    raise AssertionError(name+' unexpectedly succeeded')
                except OSError as error:
                    assert error.errno==errno.EROFS,(name,error)
                    block.report['checks'].append(name+': EROFS')
            block.revalidate()
    finally:
        if os.path.ismount(block.mount):
            block.revalidate()
            unmount=subprocess.run(['/usr/sbin/diskutil','unmount',str(block.mount)],capture_output=True,text=True)
            block.report['unmountOutput']=unmount.stdout+unmount.stderr
            block.report['normalUnmount']=unmount.returncode==0 and not os.path.ismount(block.mount)
        if worker is not None:
            try:block.report['workerExit']=worker.wait(timeout=10)
            except subprocess.TimeoutExpired:block.report['retainedWorkerPID']=worker.pid
        block.save()
        if (worker is None or block.report['workerExit']==0) and not os.path.ismount(block.mount):
            block.detach()
    assert block.report['normalUnmount'] and block.report['workerExit']==0 and block.report['imageHashUnchanged']
    block.report['passed']=True
    block.save()
    print(json.dumps({'passed':True,'report':str(block.root/'block-fixture.json')}),flush=True)

if __name__=='__main__':main()
