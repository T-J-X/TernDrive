#!/usr/bin/env python3
"""Create one private Btrfs fixture using signed, pinned Alpine packages.

Requires the already installed /opt/homebrew/bin/qemu-system-aarch64. Runs as
the ordinary macOS user, installs nothing, attaches no host disk, and accepts no
input disk/image path. The network-disabled Linux guest sees exactly one new
256 MiB regular file. Its root privileges exist only inside the isolated guest.
The image is formatted once, checked read-only, and left unmounted on macOS.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import platform
import stat
import struct
import subprocess
import tempfile
import time
import urllib.request
import zlib
import tarfile


REPO = Path(__file__).resolve().parents[3]
BASE = REPO / ".local/LinuxProviders"
CACHE = BASE / "btrfs-fixture-downloads"
QEMU = Path("/opt/homebrew/bin/qemu-system-aarch64")
MIRROR = "https://dl-cdn.alpinelinux.org/alpine/v3.22/main/aarch64/"
KEY = "alpine-devel@lists.alpinelinux.org-616ae350.rsa.pub"
KEY_SHA256 = "d11f6b21c61b4274e182eb888883a8ba8acdbf820dcc7a6d82a7d9fc2fd2836d"
PACKAGES = (
    ("btrfs-progs-6.14-r0.apk", "1cac864fe5d3585f4d0905d143464e2febf386216302d6a2fb0a900cb11eeced"),
    ("busybox-1.37.0-r20.apk", "9d25af67564c92a4a4c603462efdbcd23019e90b8785f1ebcad640cbb1551c93"),
    ("eudev-libs-3.2.14-r5.apk", "395c832a65081563b82cd52776afe16ac3de483c776753bae376280caf8bb0cd"),
    ("libblkid-2.41.6-r1.apk", "76a8fbfae2ab5ff50c7f30e22812c403a2d9375de85a0a0f2c288ab906d24fb4"),
    ("libeconf-0.6.3-r0.apk", "cdd4311aff72d53056134468b68a68f22829f995627b434d2f88960884319de9"),
    ("libuuid-2.41.6-r1.apk", "24e944e8270c0626a0c2083bcdd4f3ee636923ca1f86fc32caa22c5462ce26b9"),
    ("linux-virt-6.12.111-r0.apk", "8fa9b34fa4f55fb8f2066cb4838d43c847eef2160e9b8894b255db69deb4baa7"),
    ("lzo-2.10-r5.apk", "4a031a091b2c2756df771678fc20469ff1ace0512124117cc7c2cc6d4d92f0f2"),
    ("musl-1.2.5-r12.apk", "ac281d1e7f9e9c447c51e309317b975f48be6edaf3ab91ae73b959cf86703782"),
    ("zlib-1.3.2-r0.apk", "7a39a917e4dab3c7a45537210ee5b5f17bf75f5e7777809a20cddd0afe074187"),
    ("zstd-libs-1.5.7-r0.apk", "a0e92d2225941a514eb0b2325b137fe6444ef9171627aae8129b74a6ad934ac4"),
)
IMAGE_SIZE = 256 * 1024 * 1024
MKFS_ARGS = [
    "/sbin/mkfs.btrfs", "-f", "-d", "single", "-m", "single",
    "-s", "4096", "-n", "16384", "--csum", "crc32c",
    "-O", "extref,skinny-metadata,no-holes", "-R", "free-space-tree",
    "-L", "TERN_BTRFS_FIXTURE", "-r", "/payload", "/dev/vda",
]


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def file_sha(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def owned_directory(path: Path) -> None:
    """Refuse symlinked or foreign-owned writable storage ancestors."""
    for item in reversed((path, *path.parents)):
        if not item.exists():
            item.mkdir(mode=0o700)
        info = item.lstat()
        if not stat.S_ISDIR(info.st_mode):
            raise RuntimeError(f"not a real directory: {item}")
        if info.st_uid not in (0, os.getuid()) or info.st_mode & 0o022:
            raise RuntimeError(f"unsafe directory owner or permissions: {item}")


def pinned_download(name: str, expected: str, url: str) -> Path:
    path = CACHE / name
    if path.exists() or path.is_symlink():
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
            raise RuntimeError(f"unsafe cached artifact: {path}")
    else:
        with urllib.request.urlopen(url, timeout=60) as response:
            data = response.read(128 * 1024 * 1024 + 1)
        if sha(data) != expected:
            raise RuntimeError(f"download hash mismatch: {name}")
        with path.open("xb") as output:
            output.write(data)
        path.chmod(0o600)
    if file_sha(path) != expected:
        raise RuntimeError(f"cached hash mismatch: {name}")
    return path


def split_gzip(data: bytes) -> list[tuple[bytes, bytes]]:
    streams = []
    while data:
        decoder = zlib.decompressobj(31)
        plain = decoder.decompress(data)
        if not decoder.eof:
            raise RuntimeError("truncated APK gzip stream")
        count = len(data) - len(decoder.unused_data)
        streams.append((data[:count], plain))
        data = decoder.unused_data
    return streams


def verified_apk(path: Path, key: Path, run: Path) -> tuple[tarfile.TarFile, str]:
    signature, control, payload = split_gzip(path.read_bytes())
    with tarfile.open(fileobj=io.BytesIO(signature[1])) as archive:
        entry = archive.getmembers()
        if len(entry) != 1 or entry[0].name != ".SIGN.RSA." + KEY:
            raise RuntimeError("unexpected APK signing key")
        signature_bytes = archive.extractfile(entry[0]).read()
    signature_file = run / (path.name + ".signature")
    control_file = run / (path.name + ".control.gz")
    signature_file.write_bytes(signature_bytes)
    control_file.write_bytes(control[0])
    subprocess.run([
        "/usr/bin/openssl", "dgst", "-sha1", "-verify", str(key),
        "-signature", str(signature_file), str(control_file),
    ], check=True, capture_output=True)
    with tarfile.open(fileobj=io.BytesIO(control[1])) as archive:
        metadata = archive.extractfile(".PKGINFO").read().decode()
    expected = [line.split(" = ", 1)[1] for line in metadata.splitlines()
                if line.startswith("datahash = ")]
    if expected != [sha(payload[0])]:
        raise RuntimeError("APK signed payload hash mismatch")
    return tarfile.open(fileobj=io.BytesIO(payload[1])), metadata


def cpio(entries: dict[str, tuple[int, bytes]]) -> bytes:
    """Emit Linux newc directly; never extract package paths onto the host."""
    output = bytearray()
    for inode, (name, (mode, data)) in enumerate(
        [*sorted(entries.items()), ("TRAILER!!!", (0, b""))], start=1
    ):
        encoded = name.encode() + b"\0"
        fields = [inode, mode, 0, 0, 1, 1_700_000_000, len(data), 0, 0, 0, 0, len(encoded), 0]
        output.extend(b"070701" + "".join(f"{n:08x}" for n in fields).encode())
        output.extend(encoded)
        output.extend(b"\0" * (-len(output) % 4))
        output.extend(data)
        output.extend(b"\0" * (-len(output) % 4))
    return bytes(output)


def add_entry(entries: dict, name: str, mode: int, data: bytes) -> None:
    parsed = PurePosixPath(name)
    if parsed.is_absolute() or ".." in parsed.parts:
        raise RuntimeError("unsafe guest path")
    for parent in parsed.parents:
        if str(parent) != ".":
            entries.setdefault(str(parent), (stat.S_IFDIR | 0o755, b""))
    entries[name] = (mode, data)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--create-owned-fixture", action="store_true", required=True)
    parser.add_argument("--metadata-profile", choices=("single", "dup"), default="single")
    arguments = parser.parse_args()
    mkfs_args = list(MKFS_ARGS)
    mkfs_args[mkfs_args.index("-m") + 1] = arguments.metadata_profile
    if os.getuid() == 0 or os.geteuid() != os.getuid():
        raise SystemExit("refusing root or changed effective UID")
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise SystemExit("this fixture harness is pinned to the arm64 macOS host")
    if not QEMU.is_file():
        raise SystemExit(f"required existing QEMU is absent: {QEMU}")
    os.umask(0o077)
    owned_directory(CACHE)
    run = Path(tempfile.mkdtemp(prefix="btrfs-fixture-run-", dir=BASE))
    print(f"RUN_DIRECTORY={run}", flush=True)
    key = pinned_download(KEY, KEY_SHA256, "https://alpinelinux.org/keys/" + KEY)
    entries: dict[str, tuple[int, bytes]] = {}
    package_records = []
    kernel = run / "vmlinuz-virt"
    module_paths = {
        "lib/modules/6.12.111-0-virt/kernel/drivers/virtio/virtio_mmio.ko.gz": "virtio_mmio.ko",
        "lib/modules/6.12.111-0-virt/kernel/drivers/block/virtio_blk.ko.gz": "virtio_blk.ko",
    }
    for name, expected in PACKAGES:
        path = pinned_download(name, expected, MIRROR + name)
        archive, metadata = verified_apk(path, key, run)
        package_records.append({"file": name, "url": MIRROR + name, "sha256": expected,
                                "RSA_signature_verified": True, "metadata": metadata})
        with archive:
            for member in archive.getmembers():
                if member.name == "boot/vmlinuz-virt":
                    kernel.write_bytes(archive.extractfile(member).read())
                elif member.name in module_paths:
                    add_entry(entries, module_paths[member.name], stat.S_IFREG | 0o644,
                              gzip.decompress(archive.extractfile(member).read()))
                elif (member.name == "bin/busybox" or member.name in ("sbin/mkfs.btrfs", "sbin/btrfs")
                      or ((member.name.startswith("lib/") or member.name.startswith("usr/lib/"))
                          and ".so" in PurePosixPath(member.name).name)):
                    if member.isfile() or member.islnk():
                        add_entry(entries, member.name, stat.S_IFREG | member.mode,
                                  archive.extractfile(member).read())
                    elif member.issym():
                        add_entry(entries, member.name, stat.S_IFLNK | 0o777, member.linkname.encode())
    for directory in ("dev", "proc", "sys", "tmp", "payload/nested"):
        add_entry(entries, directory, stat.S_IFDIR | 0o755, b"")
    add_entry(entries, "bin/sh", stat.S_IFLNK | 0o777, b"busybox")
    payload = bytes(range(256)) * 8192 + b"TernDrive Btrfs odd tail\n"
    files = {
        "payload.bin": payload,
        ".VolumeIcon.icns": b"Original Btrfs user icon marker\n",
        "inline.txt": b"TernDrive Btrfs inline bytes\n",
        "empty": b"",
        "nested/note.txt": b"Nested Btrfs fixture\n",
    }
    expected_directory = run / "expected"
    expected_directory.mkdir()
    payload_records = {}
    for name, data in files.items():
        add_entry(entries, "payload/" + name, stat.S_IFREG | 0o644, data)
        target = expected_directory / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        payload_records[name] = {"size": len(data), "sha256": sha(data), "expected_path": str(target)}
    add_entry(entries, "payload/nested/payload-link", stat.S_IFLNK | 0o777, b"../payload.bin")
    guest_init = """#!/bin/sh
export PATH=/bin:/sbin
/bin/busybox --install -s /bin
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev
fail() { echo TERN_FIXTURE_FAILED; sync; poweroff -f; }
insmod /virtio_mmio.ko || fail
insmod /virtio_blk.ko || fail
test -b /dev/vda || fail
test ! -e /dev/vdb || fail
test "$(cat /sys/class/block/vda/size)" = 524288 || fail
echo TERN_FORMATTER_VERSION
/sbin/mkfs.btrfs --version || fail
echo TERN_FORMATTER_BEGIN
""" + " ".join(mkfs_args) + """ || fail
sync
echo TERN_CHECK_BEGIN
/sbin/btrfs check --readonly --check-data-csum /dev/vda || fail
sync
echo TERN_FIXTURE_SUCCESS
poweroff -f
"""
    add_entry(entries, "init", stat.S_IFREG | 0o755, guest_init.encode())
    initrd = run / "initramfs.cpio.gz"
    initrd.write_bytes(gzip.compress(cpio(entries), mtime=0))
    (run / "guest-init.sh").write_text(guest_init)
    image = run / f"clean-{arguments.metadata_profile}.btrfs"
    fd = os.open(image, os.O_CREAT | os.O_EXCL | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    os.ftruncate(fd, IMAGE_SIZE)
    identity = os.fstat(fd)
    os.close(fd)
    command = [
        str(QEMU), "-machine", "virt", "-accel", "tcg", "-cpu", "cortex-a72",
        "-smp", "1", "-m", "512M", "-nodefaults", "-display", "none",
        "-serial", "stdio", "-monitor", "none", "-nic", "none", "-no-reboot",
        "-kernel", str(kernel), "-initrd", str(initrd),
        "-append", "console=ttyAMA0 rdinit=/init panic=-1",
        "-blockdev", json.dumps({"driver": "file", "filename": str(image), "node-name": "fixture-file"}),
        "-blockdev", "driver=raw,file=fixture-file,node-name=fixture-disk",
        "-device", "virtio-blk-device,drive=fixture-disk",
    ]
    report = {
        "scope": "owned regular-file Btrfs formatting/checking in isolated QEMU; no macOS mount",
        "started_at_unix": time.time(), "uid": os.getuid(), "host": platform.platform(),
        "macos_version": subprocess.check_output(["/usr/bin/sw_vers"], text=True),
        "harness_sha256": file_sha(Path(__file__)),
        "physical_device_touched": False, "guest_network_enabled": False,
        "packages": package_records, "key_sha256": KEY_SHA256,
        "qemu": str(QEMU), "qemu_sha256": file_sha(QEMU), "qemu_command": command,
        "qemu_version": subprocess.check_output([str(QEMU), "--version"], text=True).splitlines()[0],
        "formatter_sha256": sha(entries["sbin/mkfs.btrfs"][1]),
        "kernel_sha256": file_sha(kernel), "initramfs_sha256": file_sha(initrd),
        "mkfs_arguments": mkfs_args, "metadata_profile": arguments.metadata_profile,
        "image": str(image), "payloads": payload_records,
        "symlinks": {"nested/payload-link": "../payload.bin"},
        "passed": False,
    }
    (run / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    # No generic formatter timeout or cancellation: QEMU shuts down after the
    # bounded guest commands, preserving a partial image/log on any failure.
    with (run / "qemu.log").open("wb") as log:
        result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    current = image.lstat()
    if (current.st_dev, current.st_ino, current.st_size, current.st_uid, current.st_nlink) != (
        identity.st_dev, identity.st_ino, IMAGE_SIZE, os.getuid(), 1
    ) or not stat.S_ISREG(current.st_mode):
        raise RuntimeError("fixture identity changed")
    log = (run / "qemu.log").read_text(errors="replace")
    if result.returncode != 0 or "TERN_FIXTURE_SUCCESS" not in log or "TERN_FIXTURE_FAILED" in log:
        raise RuntimeError(f"guest fixture creation failed; inspect {run / 'qemu.log'}")
    with image.open("rb") as stream:
        stream.seek(65536)
        superblock = stream.read(4096)
    actual = {
        "magic": superblock[64:72].decode("ascii"),
        "num_devices": struct.unpack_from("<Q", superblock, 136)[0],
        "sectorsize": struct.unpack_from("<I", superblock, 144)[0],
        "nodesize": struct.unpack_from("<I", superblock, 148)[0],
        "log_root": struct.unpack_from("<Q", superblock, 96)[0],
        "compat_flags": struct.unpack_from("<Q", superblock, 172)[0],
        "compat_ro_flags": struct.unpack_from("<Q", superblock, 180)[0],
        "incompat_flags": struct.unpack_from("<Q", superblock, 188)[0],
        "checksum_type": struct.unpack_from("<H", superblock, 196)[0],
    }
    if not (actual["magic"] == "_BHRfS_M" and actual["num_devices"] == 1
            and actual["sectorsize"] == 4096 and actual["nodesize"] == 16384
            and actual["log_root"] == 0 and actual["compat_flags"] == 0
            and actual["compat_ro_flags"] & ~3 == 0
            and actual["incompat_flags"] & ~0x361 == 0 and actual["checksum_type"] == 0):
        raise RuntimeError(f"unexpected Btrfs feature/geometry subset: {actual}")
    report.update({"passed": True, "finished_at_unix": time.time(), "superblock": actual,
                   "image_sha256": file_sha(image), "qemu_exit_status": result.returncode,
                   "guest_readonly_btrfs_check_passed": True})
    (run / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(f"FIXTURE={image}\nREPORT={run / 'report.json'}", flush=True)


if __name__ == "__main__":
    main()
