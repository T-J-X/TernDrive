#!/usr/bin/env python3
"""Opt-in read-only USB firmware probe. Requires the coordinated QEMU slot."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
CACHE = ROOT / '.local/BootMedia'


def sha(path):
    with path.open('rb') as file:
        digest = hashlib.file_digest(file, 'sha256')
    return digest.hexdigest()


def qmp(path, command, arguments=None):
    with socket.socket(socket.AF_UNIX) as connection:
        connection.settimeout(15)
        connection.connect(str(path))
        stream = connection.makefile('rwb')
        stream.readline()
        for request in [{'execute': 'qmp_capabilities'}, {'execute': command, 'arguments': arguments or {}}]:
            stream.write(json.dumps(request).encode() + b'\n')
            stream.flush()
            while True:
                result = json.loads(stream.readline())
                if 'return' in result or 'error' in result:
                    break
            if 'error' in result:
                raise RuntimeError(result)
        return result['return']


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--coordinated-slot', action='store_true', required=True)
    parser.add_argument('--kind', choices=['windows', 'alpine'], required=True)
    args = parser.parse_args()
    assert os.geteuid() != 0
    if args.kind == 'windows':
        receipt = json.loads((CACHE / 'windows-prepared-qualification.json').read_text())
        image = Path(receipt['preparedURL'])
        assert image.name == 'installer.img' and image.parent.name.startswith('terndrive-boot-')
    else:
        image = CACHE / 'alpine-virt-3.22.2-x86_64.iso'
        assert sha(image) == 'b6c45d69829b1b0416ada798353805099d57b8bef9093b85a8319fe5373595d5'
    assert image.is_file() and not image.is_symlink()
    assert shutil.disk_usage(CACHE).free > 8 * 1024**3
    case = Path(tempfile.mkdtemp(prefix='uefi-' + args.kind + '-', dir=CACHE))
    control = Path(tempfile.mkdtemp(prefix='tdboot-', dir='/tmp'))
    monitor = control / 'qmp.sock'
    firmware = Path('/opt/homebrew/share/qemu/edk2-x86_64-code.fd')
    variables = Path('/opt/homebrew/share/qemu/edk2-i386-vars.fd')
    shutil.copyfile(variables, case / 'vars.fd')
    command = ['/opt/homebrew/bin/qemu-system-x86_64', '-machine', 'q35,accel=tcg', '-cpu', 'max',
               '-m', '3072', '-smp', '4', '-nic', 'none', '-display', 'none', '-vga', 'std',
               '-serial', 'file:' + str(case / 'serial.log'), '-qmp', 'unix:' + str(monitor) + ',server=on,wait=off',
               '-drive', 'if=pflash,format=raw,readonly=on,file=' + str(firmware),
               '-drive', 'if=pflash,format=raw,file=' + str(case / 'vars.fd'),
               '-device', 'qemu-xhci,id=xhci',
               '-drive', 'if=none,id=usb,format=raw,readonly=on,file=' + str(image),
               '-device', 'usb-storage,drive=usb,removable=on,bootindex=1']
    record = {'kind': args.kind, 'command': command, 'firmwareSHA256': sha(firmware),
              'variablesTemplateSHA256': sha(variables), 'image': str(image), 'qmp': str(monitor),
              'network': False, 'sourceReadOnly': True, 'systemDiskAttached': False, 'case': str(case)}
    with (case / 'qemu.log').open('wb') as log:
        child = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT)
        record['pid'] = child.pid
        (case / 'launch.json').write_text(json.dumps(record, indent=2) + '\n')
        print(json.dumps({'case': str(case), 'pid': child.pid, 'qmp': str(monitor)}), flush=True)
        started = time.monotonic()
        try:
            while child.poll() is None and time.monotonic() - started < 900:
                if shutil.disk_usage(CACHE).free < 8 * 1024**3:
                    qmp(monitor, 'stop')
                    raise RuntimeError('Free-space reserve reached; guest stopped')
                time.sleep(2)
        finally:
            if child.poll() is None:
                try:
                    qmp(monitor, 'quit')
                except Exception:
                    child.terminate()
            child.wait(timeout=30)
            record['exitCode'] = child.returncode
            record['elapsedSeconds'] = time.monotonic() - started
            (case / 'settled.json').write_text(json.dumps(record, indent=2) + '\n')


if __name__ == '__main__':
    main()
