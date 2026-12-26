#!/usr/bin/env python3
"""Explicit owned-file mount proof. No devices, helper, force unmount or kill."""
import argparse
import ctypes
import errno
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import struct
import subprocess
import time
import uuid

REPO = Path(__file__).resolve().parents[3]
ROOT = REPO / ".local/LinuxProviders"
ENV = {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}

def sha(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()

def run(argv, **kwargs):
    return subprocess.run([str(x) for x in argv], capture_output=True, env=ENV, **kwargs)

def row(path):
    rows = [r for r in run(["/sbin/mount"], check=True).stdout.decode().splitlines()
            if " on " + str(path) + " (" in r]
    if len(rows) > 1:
        raise RuntimeError("ambiguous mount")
    return rows[0] if rows else None

def set_attribute(path):
    libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
    libc.setxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p,
                             ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
    libc.setxattr.restype = ctypes.c_int
    if libc.setxattr(os.fsencode(path), b"com.terndrive.test", b"denied", 6, 0, 0):
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))

def main():
    p = argparse.ArgumentParser(description=__doc__)
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument("--prepare-only", action="store_true")
    mode.add_argument("--run-owned-mounts", action="store_true")
    args = p.parse_args()
    if not os.getuid() or os.getuid() != os.geteuid():
        raise RuntimeError("ordinary user only")
    selector = json.loads((ROOT / "current-ext-mount-build.json").read_text())
    if not re.fullmatch(r"ext-mount-build-[a-f0-9-]{36}", selector["buildDirectory"]):
        raise RuntimeError("invalid build selector")
    build = ROOT / selector["buildDirectory"]
    if sha(build / "build-record.json") != selector["buildRecordSHA256"]:
        raise RuntimeError("build record changed")
    record = json.loads((build / "build-record.json").read_text())
    artifacts = {"bin/terndrive-ext-ro": record["workerSHA256"],
                 "lib/libfuse.2.dylib": record["libfuseSHA256"], **record["artifacts"]}
    for path, expected in artifacts.items():
        if sha(build / path) != expected:
            raise RuntimeError("artifact changed: " + path)
    fuse_info = Path("/Library/Filesystems/macfuse.fs/Contents/Info.plist")
    fuse_version = plistlib.loads(fuse_info.read_bytes())["CFBundleShortVersionString"]
    if fuse_version != "5.4.0":
        raise RuntimeError("macFUSE requalification needed")
    fixture = ROOT / ("ext-mount-fixture-" + str(uuid.uuid4()))
    fixture.mkdir(mode=0o700)
    print(str(fixture), flush=True)
    seed = fixture / "seed"; seed.mkdir()
    (seed / "nested").mkdir()
    payload = bytes(range(256)) * 8193
    (seed / "payload.bin").write_bytes(payload)
    (seed / "nested/Café.txt").write_text("Read-only ext mount proof.\n", encoding="utf-8")
    (seed / "link-to-payload").symlink_to("payload.bin")
    (seed / "nested/link-up").symlink_to("../payload.bin")
    ENV["MKE2FS_CONFIG"] = str(build / "objects/misc/mke2fs.conf")
    report = {"status": "preparing", "buildDirectory": build.name,
              "workerSHA256": record["workerSHA256"], "libfuseSHA256": record["libfuseSHA256"],
              "harnessSHA256": sha(Path(__file__)), "uid": os.getuid(),
              "host": run(["/usr/bin/sw_vers"], check=True).stdout.decode(),
              "macFUSEVersion": fuse_version, "physicalDeviceTouched": False,
              "helperExercised": False, "cases": []}
    def save():
        (fixture / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    def inspect(image, expected, writable=False):
        before = sha(image)
        fd = os.open(image, (os.O_RDWR if writable else os.O_RDONLY) | os.O_NOFOLLOW)
        try:
            if fd != 3:
                raise RuntimeError("fd3 unexpectedly occupied")
            r = run([build / "bin/terndrive-ext-ro", "--inspect-fd"], pass_fds=(3,))
        finally:
            os.close(fd)
        observation = json.loads(r.stderr)
        after = sha(image)
        passed = (r.returncode == (0 if expected is None else 2) and before == after and
                  observation["sourceWriteAttempts"] == 0 and
                  observation["reason"] == (expected or ""))
        report["cases"].append({"name": image.stem + "-admission", "passed": passed,
            "observation": observation, "imageSHA256Before": before, "imageSHA256After": after})
        save()
        if not passed:
            raise RuntimeError("admission failed: " + image.name)
    images = {}
    for fs in ("ext2", "ext3", "ext4"):
        image = fixture / (fs + ".img")
        with image.open("xb") as f:
            f.truncate(128 * 1024 * 1024)
        r = run([build / "objects/misc/mke2fs", "-t", fs, "-b", "4096", "-E",
                 "lazy_itable_init=0,lazy_journal_init=0,nodiscard,root_owner=" + str(os.getuid()) + ":" + str(os.getgid()),
                 "-d", seed, image], check=True)
        (fixture / (fs + "-format.log")).write_bytes(r.stdout + r.stderr)
        images[fs] = image
        inspect(image, None)
    for name, offset, fmt, value, expected in [
        ("unclean", 58, "H", 0, "unclean-recovery-or-orphan-state"),
        ("needs-recovery", 96, "I", 6, "unclean-recovery-or-orphan-state"),
        ("external-journal", 228, "I", 1, "external-journal"),
        ("encryption", 96, "I", 0x10002, "unsupported-feature"),
        ("mmp", 96, "I", 0x102, "unsupported-feature"),
        ("unknown-feature", 96, "I", 0x80000002, "unsupported-feature"),
    ]:
        image = fixture / (name + ".img")
        shutil.copyfile(images["ext2"], image)
        with image.open("r+b") as f:
            f.seek(1024 + offset); f.write(struct.pack("<" + fmt, value))
        inspect(image, expected)
    bad = fixture / "bad-checksum.img"
    shutil.copyfile(images["ext4"], bad)
    with bad.open("r+b") as f:
        f.seek(1024 + 120); byte = f.read(1); f.seek(-1, 1); f.write(bytes([byte[0] ^ 1]))
    inspect(bad, "library-open")
    inspect(images["ext4"], "readonly-owned-file-or-block-descriptor-required", writable=True)
    if args.prepare_only:
        report["status"] = "PASS-ADMISSION-ONLY"; save()
        print(json.dumps({"report": str(fixture / "report.json"), "mounted": False}))
        return
    for fs, image in images.items():
        mount = fixture / (fs + "-mount"); mount.mkdir(mode=0o700)
        observer = fixture / (fs + "-observe")
        run(["/usr/bin/clang", "-Wall", "-Wextra", "-Werror", "-DOWNED_MOUNT=" + json.dumps(str(mount)),
             Path(__file__).with_name("ext_mount_observe.c"), "-o", observer], check=True)
        before = sha(image); fd = os.open(image, os.O_RDONLY | os.O_NOFOLLOW)
        worker = None; captured = None; identity = os.fstat(fd)
        case = {"name": fs + "-mounted", "imageSHA256Before": before, "passed": False}
        report["cases"].append(case); save()
        def snapshot():
            value = os.fstat(fd); named = image.lstat()
            if any((x.st_dev, x.st_ino, x.st_size, x.st_uid, x.st_nlink) !=
                   (identity.st_dev, identity.st_ino, identity.st_size, os.getuid(), 1)
                   or not stat.S_ISREG(x.st_mode) for x in (value, named)):
                raise RuntimeError("owned image identity changed")
            if worker.poll() is not None:
                raise RuntimeError("worker exited while mounted")
            return json.loads(run([observer], check=True).stdout)
        try:
            if fd != 3:
                raise RuntimeError("fd3 unexpectedly occupied")
            with (fixture / (fs + "-worker.log")).open("xb") as log:
                worker = subprocess.Popen([str(build / "bin/terndrive-ext-ro"), "--mount", str(mount)],
                    env=ENV, pass_fds=(3,), stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
            case["workerPID"] = worker.pid; save()
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline and row(mount) is None and worker.poll() is None:
                time.sleep(0.1)
            case["mountRow"] = row(mount)
            captured = snapshot(); case["mountIdentity"] = captured; save()
            case["workerCredentials"] = run(["/bin/ps", "-p", str(worker.pid), "-o", "uid=,gid="], check=True).stdout.decode().split()
            assert case["workerCredentials"] == [str(os.getuid()), str(os.getgid())]
            assert (mount / "payload.bin").read_bytes() == payload
            assert (mount / "nested/Café.txt").read_text() == "Read-only ext mount proof.\n"
            assert os.readlink(mount / "link-to-payload") == "payload.bin"
            assert os.readlink(mount / "nested/link-up") == "../payload.bin"
            assert (mount / "nested/link-up").read_bytes() == payload
            assert {"payload.bin", "nested", "link-to-payload"} <= set(os.listdir(mount))
            case["reads"] = ["file-exact-bytes", "unicode-nested-file", "readdir", "readlink", "relative-symlink-resolution"]
            attempts = []
            actions = [("create", lambda: os.open(mount / "new", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)),
                       ("overwrite", lambda: os.open(mount / "payload.bin", os.O_WRONLY | os.O_TRUNC)),
                       ("unlink", lambda: os.unlink(mount / "payload.bin")),
                       ("mkdir", lambda: os.mkdir(mount / "newdir")),
                       ("rename", lambda: os.rename(mount / "payload.bin", mount / "renamed")),
                       ("chmod", lambda: os.chmod(mount / "payload.bin", 0o600)),
                       ("symlink", lambda: os.symlink("payload.bin", mount / "newlink")),
                       ("setxattr", lambda: set_attribute(mount / "payload.bin"))]
            for name, action in actions:
                try:
                    result = action()
                    if isinstance(result, int): os.close(result)
                except OSError as e:
                    attempts.append({"operation": name, "errno": e.errno})
                    case["writeAttempts"] = attempts; save()
                    if e.errno != errno.EROFS: raise
                else:
                    raise RuntimeError("write unexpectedly succeeded: " + name)
            case["writeAttempts"] = attempts
            assert snapshot() == captured
            r = run(["/usr/sbin/diskutil", "unmount", mount], check=True)
            case["normalUnmount"] = r.stdout.decode()
            case["workerExit"] = worker.wait(timeout=15)  # wait does not kill
            assert case["workerExit"] == 0 and row(mount) is None
            final = json.loads((fixture / (fs + "-worker.log")).read_text().splitlines()[-1])
            case["workerObservation"] = final
            case["imageSHA256After"] = sha(image)
            assert final["sourceWriteAttempts"] == 0 and case["imageSHA256After"] == before
            case["passed"] = True; save()
        finally:
            # Cleanup only the exact captured instance, never a replacement or force operation.
            if worker is not None and row(mount) is not None and captured is not None:
                if snapshot() == captured:
                    run(["/usr/sbin/diskutil", "unmount", mount], check=True)
                    worker.wait(timeout=15)
            os.close(fd)
            save()
    report["status"] = "PASS-READONLY-MOUNTS"; save()
    print(json.dumps({"report": str(fixture / "report.json"), "mountedFilesystems": 3}))

if __name__ == "__main__":
    main()
