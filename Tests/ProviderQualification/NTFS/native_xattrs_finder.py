#!/usr/bin/env python3
"""Opt-in native-xattr/Finder proof on a fresh ordinary-user regular NTFS image.

No target arguments, image attachment, root, force unmount or worker termination.
The fixed preset uses native_xattr and openxattr; it never uses auto_xattr.
"""
import argparse
import ctypes
from datetime import datetime, timezone
import errno
import hashlib
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[3]
SCRATCH = ROOT / ".build/provider-native-xattrs"
PAYLOAD = ROOT / ".local/NTFS/protected-payload-local2"
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}
SIZE = 268435456
PINNED = {
    "worker": (PAYLOAD / "bin/ntfs-3g", "a6c181a5ac1ed01127d86438d87bc2ccbd1c84ed9d082818a95b477fdcfaf631"),
    "formatter": (PAYLOAD / "sbin/mkntfs", "cc0c9430be4116a62d460bbc7bbc21f85089cfe3534b7a1b5decda947858cb93"),
    "inspector": (PAYLOAD / "bin/ntfsinfo", "5a4475866fcd9c6d3f6893271aff69e6595934069c12e2e80362f887c092d847"),
    "libfuse": (PAYLOAD / "lib/libfuse.2.dylib", "e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655"),
}
FILE_BYTES = bytes(range(251)) * 4097
ATTRIBUTES = {
    "user.terndrive.fixture": b"native named stream\x00\xff" * 13,
    "com.apple.FinderInfo": b"TEXTttxt" + bytes(24),
    "com.apple.ResourceFork": b"owned-resource-fork\x00" * 113,
}
OLD_NS = 946684800000000000


class DarwinXattrs:
    """Public Darwin ABI; Python's os xattr wrappers are Linux-only here."""
    def __init__(self):
        self.libc = ctypes.CDLL(None, use_errno=True)
        self.libc.getxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p,
                                      ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
        self.libc.getxattr.restype = ctypes.c_ssize_t
        self.libc.setxattr.argtypes = self.libc.getxattr.argtypes
        self.libc.setxattr.restype = ctypes.c_int
        self.libc.listxattr.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int]
        self.libc.listxattr.restype = ctypes.c_ssize_t
        self.libc.removexattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]
        self.libc.removexattr.restype = ctypes.c_int

    def check(self, result, path):
        if result < 0:
            code = ctypes.get_errno()
            raise OSError(code, os.strerror(code), str(path))
        return result

    def setxattr(self, path, name, value, *, follow_symlinks=False):
        if follow_symlinks:
            raise RuntimeError("Qualification never follows xattr symlinks")
        buffer = ctypes.create_string_buffer(value)
        self.check(self.libc.setxattr(os.fsencode(path), name.encode(), buffer, len(value), 0, 1), path)

    def getxattr(self, path, name, *, follow_symlinks=False):
        if follow_symlinks:
            raise RuntimeError("Qualification never follows xattr symlinks")
        size = self.check(self.libc.getxattr(os.fsencode(path), name.encode(), None, 0, 0, 1), path)
        if size > 1048576:
            raise RuntimeError("Fixture attribute exceeds read bound")
        buffer = ctypes.create_string_buffer(max(size, 1))
        actual = self.check(self.libc.getxattr(os.fsencode(path), name.encode(), buffer, size, 0, 1), path)
        if actual != size:
            raise RuntimeError("Fixture attribute changed while reading")
        return buffer.raw[:actual]

    def listxattr(self, path, *, follow_symlinks=False):
        if follow_symlinks:
            raise RuntimeError("Qualification never follows xattr symlinks")
        size = self.check(self.libc.listxattr(os.fsencode(path), None, 0, 1), path)
        if size > 65536:
            raise RuntimeError("Fixture attribute list exceeds read bound")
        buffer = ctypes.create_string_buffer(max(size, 1))
        actual = self.check(self.libc.listxattr(os.fsencode(path), buffer, size, 1), path)
        if actual != size or (actual and buffer.raw[actual - 1] != 0):
            raise RuntimeError("Fixture attribute list changed or is malformed")
        return [name.decode() for name in buffer.raw[:actual].split(b"\0") if name]

    def removexattr(self, path, name, *, follow_symlinks=False):
        if follow_symlinks:
            raise RuntimeError("Qualification never follows xattr symlinks")
        self.check(self.libc.removexattr(os.fsencode(path), name.encode(), 1), path)


xattrs = DarwinXattrs()


def sha(path):
    with path.open("rb") as value:
        return hashlib.file_digest(value, "sha256").hexdigest()


def mount_row(path):
    rows = subprocess.check_output(["/sbin/mount"], env=ENV, text=True).splitlines()
    found = [row for row in rows if f" on {path} (" in row]
    if len(found) > 1:
        raise RuntimeError("Ambiguous fixture mount")
    return found[0] if found else None


def artifacts():
    for name, (path, expected) in PINNED.items():
        value = path.stat(follow_symlinks=False)
        if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid() or path.resolve() != path
                or value.st_mode & (stat.S_ISUID | stat.S_ISGID) or sha(path) != expected):
            raise RuntimeError(f"Unexpected staged artifact: {name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-native-xattrs-finder", action="store_true", required=True)
    parser.parse_args()
    if not os.getuid() or os.getuid() != os.geteuid() or os.getgid() != os.getegid():
        raise SystemExit("Ordinary-user matching credentials required")
    artifacts()
    version = plistlib.loads(Path("/Library/Filesystems/macfuse.fs/Contents/version.plist").read_bytes())
    if version.get("CFBundleVersion") != "5.4.0":
        raise SystemExit("Exact installed macFUSE 5.4.0 required")
    SCRATCH.mkdir(parents=True, exist_ok=True)
    if SCRATCH.resolve() != SCRATCH or SCRATCH.stat().st_uid != os.getuid():
        raise SystemExit("Unexpected scratch ancestry")
    fixture = Path(tempfile.mkdtemp(prefix="fixture-", dir=SCRATCH))
    mountpoint, image = fixture / "mount", fixture / "owned.raw"
    mountpoint.mkdir(mode=0o700)
    image_fd = root_fd = None
    worker = child = None
    identity = captured = row = None
    stage = "setup"
    record = {"status": "started", "startedAtUTC": datetime.now(timezone.utc).isoformat(),
              "fixture": str(fixture), "userID": os.getuid(), "groupID": os.getgid(),
              "host": subprocess.check_output(["/usr/bin/sw_vers"], env=ENV, text=True).strip(),
              "architecture": os.uname().machine, "macFUSEVersion": version, "backend": "kernel",
              "physicalDeviceTouched": False, "installedArtifactsChanged": False,
              "launcherExercised": False, "helperExercised": False, "windowsVerified": False,
              "preset": "native_xattr,streams_interface=openxattr", "cases": [], "commands": [],
              "artifactSHA256": {key: value[1] for key, value in PINNED.items()},
              "unmountMethod": "Normal diskutil path unmount after owned-image, mount and FSID checks; not atomic FSID unmount"}
    expected = {}

    def run(argv, name, inherited=(), text_input=None):
        nonlocal child
        with (fixture / (name + ".stdout")).open("xb") as output, (fixture / (name + ".stderr")).open("xb") as errors:
            child = subprocess.Popen([str(x) for x in argv], env=ENV, pass_fds=inherited,
                                     stdin=subprocess.PIPE if text_input else subprocess.DEVNULL,
                                     stdout=output, stderr=errors, start_new_session=True)
            child.communicate(text_input.encode() if text_input else None)
        record["commands"].append({"name": name, "exit": child.returncode,
                                   "stderr": (fixture / (name + ".stderr")).read_text(errors="replace")[:4096]})
        if child.returncode:
            raise RuntimeError(f"{name} exited {child.returncode}; retained fixture diagnostics")
        return (fixture / (name + ".stdout")).read_bytes()

    def validate_image():
        for value in (os.fstat(image_fd), image.stat(follow_symlinks=False)):
            if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid() or value.st_nlink != 1
                    or value.st_size != SIZE or (value.st_dev, value.st_ino) != identity):
                raise RuntimeError("Owned image identity changed")

    def snapshot():
        validate_image()
        result = subprocess.run([str(control), stage], env=ENV, pass_fds=(3,), capture_output=True, check=True)
        return json.loads(result.stdout)

    def validate_mount():
        validate_image()
        if worker.poll() is not None or mount_row(mountpoint) != row or snapshot() != captured:
            raise RuntimeError("Mounted instance changed; stopping fixture operations")

    def read(name):
        validate_mount()
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=root_fd)
        with os.fdopen(fd, "rb") as value:
            if os.fstat(value.fileno()).st_dev != captured["mountDevice"]:
                raise RuntimeError("File escaped fixture mount")
            return value.read()

    def write(name, data):
        validate_mount()
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=root_fd)
        with os.fdopen(fd, "wb") as value:
            if os.fstat(value.fileno()).st_dev != captured["mountDevice"]:
                raise RuntimeError("New file escaped fixture mount")
            value.write(data)
            value.flush()
            os.fsync(value.fileno())

    def assert_attributes(path, attributes):
        validate_mount()
        for name, data in attributes.items():
            if xattrs.getxattr(path, name, follow_symlinks=False) != data:
                raise RuntimeError(f"Attribute differs: {name}")

    def remembered(name, data=None, attrs=None, modified=None):
        expected[name] = {"data": data, "attributes": attrs or {}, "modified": modified}

    def case(name, action):
        validate_mount()
        try:
            detail = action()
            record["cases"].append({"name": name, "passed": True, "detail": detail})
        except Exception as error:
            record["cases"].append({"name": name, "passed": False, "error": repr(error)})
        validate_mount()

    def api_metadata():
        write("api-file", FILE_BYTES)
        for name, data in ATTRIBUTES.items():
            xattrs.setxattr(mountpoint / "api-file", name, data, follow_symlinks=False)
        assert_attributes(mountpoint / "api-file", ATTRIBUTES)
        os.link("api-file", "api-hardlink", src_dir_fd=root_fd, dst_dir_fd=root_fd, follow_symlinks=False)
        first = os.stat("api-file", dir_fd=root_fd, follow_symlinks=False)
        linked = os.stat("api-hardlink", dir_fd=root_fd, follow_symlinks=False)
        if first.st_ino != linked.st_ino or first.st_nlink != 2:
            raise RuntimeError("Hard-link identity not shared")
        assert_attributes(mountpoint / "api-hardlink", ATTRIBUTES)
        os.unlink("api-file", dir_fd=root_fd)
        if read("api-hardlink") != FILE_BYTES:
            raise RuntimeError("Hard-link bytes changed after original deletion")
        assert_attributes(mountpoint / "api-hardlink", ATTRIBUTES)
        os.utime("api-hardlink", ns=(OLD_NS, OLD_NS), dir_fd=root_fd, follow_symlinks=False)
        remembered("api-hardlink", FILE_BYTES, ATTRIBUTES, OLD_NS)
        os.mkdir("api-directory", 0o700, dir_fd=root_fd)
        directory_attrs = {"user.terndrive.directory": b"directory ADS\x00\xff", "com.apple.FinderInfo": b"\x00\x01" + bytes(30)}
        for name, data in directory_attrs.items():
            xattrs.setxattr(mountpoint / "api-directory", name, data, follow_symlinks=False)
        assert_attributes(mountpoint / "api-directory", directory_attrs)
        os.rename("api-directory", "api-directory-renamed", src_dir_fd=root_fd, dst_dir_fd=root_fd)
        assert_attributes(mountpoint / "api-directory-renamed", directory_attrs)
        remembered("api-directory-renamed", attrs=directory_attrs)
        # ResourceFork has special nontruncating overwrite semantics upstream.
        # Explicit removal/recreation must support an exact smaller fork.
        xattrs.removexattr(mountpoint / "api-hardlink", "com.apple.ResourceFork", follow_symlinks=False)
        small = b"small fork"
        xattrs.setxattr(mountpoint / "api-hardlink", "com.apple.ResourceFork", small, follow_symlinks=False)
        stored = dict(ATTRIBUTES, **{"com.apple.ResourceFork": small})
        assert_attributes(mountpoint / "api-hardlink", stored)
        os.utime("api-hardlink", ns=(OLD_NS, OLD_NS), dir_fd=root_fd, follow_symlinks=False)
        remembered("api-hardlink", FILE_BYTES, stored, OLD_NS)
        return {"hardlinkInode": first.st_ino, "fileAndDirectoryNamedStreams": True}

    def foreign_companion(kind, aged, before):
        stem = f"literal-{kind}-{'aged' if aged else 'fresh'}-{'before' if before else 'after'}"
        companion, renamed = "._" + stem, stem + "-renamed"
        target_companion = "._" + renamed
        foreign = b"LITERAL FOREIGN DATA, NOT APPLEDOUBLE\x00" * 71
        target_foreign = b"LITERAL RENAME DESTINATION COMPANION\xff" * 47

        def make_main():
            if kind == "directory":
                os.mkdir(stem, 0o700, dir_fd=root_fd)
            else:
                write(stem, b"main-file")

        if not before:
            make_main()
        write(companion, foreign)
        if aged:
            os.utime(companion, ns=(OLD_NS, OLD_NS), dir_fd=root_fd, follow_symlinks=False)
        saved_time = os.stat(companion, dir_fd=root_fd, follow_symlinks=False).st_mtime_ns
        if before:
            make_main()

        def check_foreign():
            if read(companion) != foreign or os.stat(companion, dir_fd=root_fd, follow_symlinks=False).st_mtime_ns != saved_time:
                raise RuntimeError("Literal companion bytes or modification time changed")

        check_foreign()
        attrs = xattrs.listxattr(mountpoint / stem, follow_symlinks=False)
        provenance = xattrs.getxattr(mountpoint / stem, "com.apple.provenance", follow_symlinks=False) if "com.apple.provenance" in attrs else None
        xattrs.setxattr(mountpoint / stem, "user.terndrive.collision", b"native", follow_symlinks=False)
        check_foreign()
        write(target_companion, target_foreign)
        os.rename(stem, renamed, src_dir_fd=root_fd, dst_dir_fd=root_fd)
        assert_attributes(mountpoint / renamed, {"user.terndrive.collision": b"native"})
        check_foreign()
        if read(target_companion) != target_foreign:
            raise RuntimeError("Rename modified literal destination companion")
        if kind == "directory":
            os.rmdir(renamed, dir_fd=root_fd)
        else:
            os.unlink(renamed, dir_fd=root_fd)
        check_foreign()
        if read(target_companion) != target_foreign:
            raise RuntimeError("Deletion modified literal destination companion")
        remembered(companion, foreign, modified=saved_time)
        remembered(target_companion, target_foreign)
        return {"createdBeforeMain": before, "oldTimestamp": aged,
                "observedMainAttributes": attrs, "provenanceSHA256": hashlib.sha256(provenance).hexdigest() if provenance else None}

    def invalid_names():
        refused = []
        for name in ["trailing-space ", "trailing-period.", "reserved:colon", "CON"]:
            try:
                write(name, b"must be refused")
            except OSError as error:
                if error.errno not in (errno.EINVAL, errno.EACCES, errno.EPERM):
                    raise
                refused.append({"filename": name, "errno": error.errno})
            else:
                raise RuntimeError("Invalid Windows filename accepted")
        for name in ["user.", "com.apple.", "bad:stream", "bad/stream", "trailing-space "]:
            try:
                xattrs.setxattr(mountpoint / "api-hardlink", name, b"must be refused", follow_symlinks=False)
            except OSError as error:
                if error.errno not in (errno.EINVAL, errno.EACCES, errno.EPERM, errno.ENOTSUP):
                    raise
                refused.append({"attribute": name, "errno": error.errno})
            else:
                raise RuntimeError("Invalid Windows stream name accepted")
        return refused

    def finder():
        source = fixture / "finder-source"
        back = fixture / "finder-readback"
        source.mkdir(mode=0o700)
        back.mkdir(mode=0o700)
        sample = source / "finder-file.bin"
        sample.write_bytes(FILE_BYTES)
        for name, data in ATTRIBUTES.items():
            xattrs.setxattr(sample, name, data, follow_symlinks=False)
        xattrs.setxattr(source, "user.terndrive.directory", b"Finder directory ADS", follow_symlinks=False)
        original = {name: xattrs.getxattr(sample, name) for name in ATTRIBUTES}
        script = '''on run argv
with timeout of 30 seconds
tell application "Finder"
set sourceFolder to POSIX file (item 1 of argv) as alias
set destinationFolder to POSIX file (item 2 of argv) as alias
set readbackFolder to POSIX file (item 3 of argv) as alias
set copiedFolder to duplicate sourceFolder to destinationFolder
set name of copiedFolder to "finder-renamed"
set renamedFolder to folder "finder-renamed" of destinationFolder
duplicate renamedFolder to readbackFolder
delete renamedFolder
end tell
end timeout
return "owned Finder duplicate, rename, readback, delete completed"
end run
'''
        output = run(["/usr/bin/osascript", "-", source, mountpoint, back], "finder", text_input=script)
        returned = back / "finder-renamed" / "finder-file.bin"
        if sample.read_bytes() != FILE_BYTES or returned.read_bytes() != FILE_BYTES:
            raise RuntimeError("Finder source or readback bytes differ")
        for name, data in original.items():
            if xattrs.getxattr(sample, name) != data or xattrs.getxattr(returned, name) != data:
                raise RuntimeError(f"Finder metadata differs: {name}")
        if xattrs.getxattr(back / "finder-renamed", "user.terndrive.directory") != b"Finder directory ADS":
            raise RuntimeError("Finder directory metadata differs")
        if (mountpoint / "finder-renamed").exists():
            raise RuntimeError("Finder did not delete its copied fixture folder")
        return {"output": output.decode().strip(), "byteSHA256": hashlib.sha256(FILE_BYTES).hexdigest()}

    def mount(read_only):
        nonlocal worker, captured, row, root_fd, stage
        validate_image()
        if mount_row(mountpoint) is not None:
            raise RuntimeError("Fixture mountpoint already occupied")
        if not mountpoint.exists():
            mountpoint.mkdir(mode=0o700)
        stage = "read-only" if read_only else "read-write"
        options = (f"{'ro' if read_only else 'rw'},norecover,no_def_opts,no_detach,windows_names,nosuid,nodev,noexec,"
                   f"uid={os.getuid()},gid={os.getgid()},fmask=0177,dmask=0077,usermapping=/dev/null,"
                   "local,native_xattr,streams_interface=openxattr,volname=Native Xattr Fixture")
        artifacts()
        with (fixture / (stage + "-worker.log")).open("xb") as output:
            worker = subprocess.Popen([str(PINNED["worker"][0]), "-o", options, "/dev/fd/3", str(mountpoint)],
                                      env=ENV, pass_fds=(3,), stdin=subprocess.DEVNULL,
                                      stdout=output, stderr=output, start_new_session=True)
        record[stage + "Worker"] = {"pid": worker.pid, "options": options}
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            row = mount_row(mountpoint)
            if row or worker.poll() is not None:
                break
            time.sleep(0.1)
        if row is None or worker.poll() is not None:
            raise RuntimeError("Owned mount did not become live")
        captured = snapshot()
        if not captured["nativeXattrCapabilityValid"] or not captured["nativeXattrCapability"]:
            raise RuntimeError("Native extended-attribute volume capability absent")
        root_fd = os.open(mountpoint, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        validate_mount()
        record[stage + "Mount"] = {"row": row, "snapshot": captured}

    def unmount():
        nonlocal root_fd
        validate_mount()
        if root_fd is not None:
            os.close(root_fd)
            root_fd = None
        run(["/usr/sbin/diskutil", "unmount", mountpoint], stage + "-unmount")
        if mount_row(mountpoint) is not None:
            raise RuntimeError("Owned mount remains; worker preserved")
        code = worker.wait(timeout=15)
        record[stage + "WorkerExit"] = code
        if code:
            raise RuntimeError("Worker exited abnormally")

    try:
        control_source = Path(__file__).with_name("native_xattr_mount_snapshot.c")
        control = fixture / "mount-snapshot"
        record["sourceSHA256"] = {str(p.relative_to(ROOT)): sha(p) for p in [Path(__file__), control_source]}
        run(["/usr/bin/xcrun", "clang", "-Wall", "-Wextra", "-Werror",
             "-DOWNED_MOUNT=" + json.dumps(str(mountpoint)), "-DOWNED_IMAGE=" + json.dumps(str(image)),
             control_source, "-o", control], "compile-control")
        image_fd = os.open(image, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        if image_fd != 3:
            raise RuntimeError("Fresh image must exclusively occupy inherited fd 3")
        os.ftruncate(image_fd, SIZE)
        original = os.fstat(image_fd)
        identity = original.st_dev, original.st_ino
        validate_image()
        run([PINNED["formatter"][0], "--force", "--quick", "--sector-size", "512", "--partition-start", "0",
             "--heads", "0", "--sectors-per-track", "0", "--label", "NATIVE_XATTR", "/dev/fd/3"], "format", (3,))
        validate_image()
        if os.pread(image_fd, 8, 3) != b"NTFS    ":
            raise RuntimeError("Fresh NTFS signature absent")
        mount(False)
        case("native-api-file-directory-ads-hardlink", api_metadata)
        for kind in ("file", "directory"):
            for aged in (False, True):
                for before in (False, True):
                    case(f"foreign-companion-{kind}-{aged}-{before}", lambda k=kind, a=aged, b=before: foreign_companion(k, a, b))
        case("windows-name-restrictions", invalid_names)
        case("finder-copy-rename-delete-metadata", finder)
        unmount()
        os.fsync(image_fd)
        validate_image()
        before_ro = sha(image)
        os.close(image_fd)
        image_fd = os.open(image, os.O_RDONLY | os.O_NOFOLLOW)
        if image_fd != 3:
            raise RuntimeError("Read-only image must retain fixed descriptor slot")
        validate_image()
        mount(True)
        for name, wanted in expected.items():
            def verify(n=name, want=wanted):
                if want["data"] is not None and read(n) != want["data"]:
                    raise RuntimeError("Persisted data differs")
                assert_attributes(mountpoint / n, want["attributes"])
                if want["modified"] is not None and os.stat(n, dir_fd=root_fd, follow_symlinks=False).st_mtime_ns != want["modified"]:
                    raise RuntimeError("Persisted modification time differs")
                return "Exact bytes/attributes/time persisted"
            case("readonly-remount-" + name, verify)
        def refuse_readonly_write():
            try:
                write("readonly-write-must-not-exist", b"denied")
            except OSError as error:
                if error.errno != errno.EROFS:
                    raise
                return {"errno": error.errno}
            raise RuntimeError("Read-only mount accepted new file")
        case("readonly-write-refusal", refuse_readonly_write)
        unmount()
        after_ro = sha(image)
        record.update(readOnlyImageBeforeSHA256=before_ro, readOnlyImageAfterSHA256=after_ro,
                      readOnlyImageUnchanged=before_ro == after_ro)
        if before_ro != after_ro:
            raise RuntimeError("Read-only mount changed image bytes")
        record["status"] = "passed-native-xattr-finder-subset" if all(c["passed"] for c in record["cases"]) else "blocked-native-xattr-semantics"
    except BaseException as error:
        record.update(status="failed", error=repr(error), failedStage=stage)
    finally:
        if root_fd is not None:
            os.close(root_fd)
        record["remainingMount"] = mount_row(mountpoint)
        record["workerPreservedIfAlive"] = worker is not None and worker.poll() is None
        record["childPreservedIfAlive"] = child is not None and child.poll() is None
        if image_fd is not None:
            os.close(image_fd)
        record["finishedAtUTC"] = datetime.now(timezone.utc).isoformat()
        (fixture / "result.json").write_text(json.dumps(record, indent=2) + "\n")
        print(json.dumps({"status": record["status"], "result": str(fixture / "result.json"),
                          "workerPreservedIfAlive": record["workerPreservedIfAlive"]}))
    if record["status"] != "passed-native-xattr-finder-subset":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
