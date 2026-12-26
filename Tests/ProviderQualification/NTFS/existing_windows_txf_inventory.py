#!/usr/bin/env python3
"""Bounded read-only TxF namespace inventory of the exact original Windows lease."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
from existing_admission import ROOT, SCRATCH, ENV, candidate, probe, sha
from existing_windows_lease import CASE, NONCE, CASE_ROOT, IMAGE_SHA
from existing_windows_return import valid_image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--inventory-leased-windows-txf', action='store_true', required=True)
    parser.parse_args()
    if not os.getuid() or os.getuid() != os.geteuid() or os.getgid() != os.getegid():
        raise RuntimeError('Ordinary matching credentials required')
    lease_path = CASE_ROOT/'lease.json'; lease = json.loads(lease_path.read_text()); image = CASE_ROOT/'partition.raw'
    if (lease.get('case') != CASE or lease.get('nonce') != NONCE or lease.get('holder') != 'existing_mount_next' or
            lease.get('state') != 'available-for-inspection' or lease.get('path') != str(image) or
            lease.get('sha256') != IMAGE_SHA or image.resolve() != image):
        raise RuntimeError('Exact original Windows lease required')
    build = candidate(); directory = Path(tempfile.mkdtemp(prefix='windows-txf-inventory-', dir=SCRATCH))
    source = Path(build['candidate'])/'ntfs-3g-2026.9.18'; binary = directory/'inventory'
    code_source = Path(__file__).with_suffix('.c')
    subprocess.run(['/usr/bin/xcrun', 'clang', '-std=c17', '-Wall', '-Wextra', '-Werror',
        '-DHAVE_CONFIG_H', '-I'+str(source), '-I'+str(source/'include/ntfs-3g'), '-I'+str(source/'src'),
        str(code_source), str(source/'libntfs-3g/.libs/libntfs-3g.a'), '-framework', 'CoreFoundation',
        '-o', str(binary)], check=True, env=ENV)
    fd = os.open(image, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        valid_image(fd, image, lease['identity']); before = sha(image)
        if before != IMAGE_SHA: raise RuntimeError('Pristine image differs')
        code, inventory, error = probe(binary, directory, fd, None)
        valid_image(fd, image, lease['identity']); after = sha(image)
        if code or before != after or inventory['writeAttempts']:
            raise RuntimeError('Read-only metadata inventory failed')
        for record in inventory['records']:
            for attribute in record['attributes']:
                for key in ['name', 'filename']:
                    if key+'UTF16Hex' in attribute:
                        attribute[key] = bytes.fromhex(attribute[key+'UTF16Hex']).decode('utf-16le', errors='strict')
        for entry in inventory['directoryEntries']:
            entry['name'] = bytes.fromhex(entry['nameUTF16Hex']).decode('utf-16le', errors='strict')
        result = dict(status='read-only-metadata-observed-not-write-admission', case=CASE, nonce=NONCE,
            leaseSHA256=sha(lease_path), imageUnchanged=True, beforeSHA256=before, afterSHA256=after,
            candidateBuild=build, sourceSHA256=sha(Path(__file__)), inventorySourceSHA256=sha(code_source),
            binarySHA256=sha(binary), inventory=inventory, stderr=error, mounted=False, physicalDeviceTouched=False)
        output = directory/'result.json'; output.write_text(json.dumps(result, indent=2)+'\n')
        print(json.dumps(dict(result=str(output), allocatedRecords=len(inventory['records']),
            txfDirectoryEntries=[x for x in inventory['directoryEntries'] if x['parentRecord'] in (27,30,31)], imageUnchanged=True)))
    finally: os.close(fd)


if __name__ == '__main__': main()
