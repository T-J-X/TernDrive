#!/usr/bin/env python3
"""Opt-in inherited-descriptor proof on a fresh regular inode, never a device.

The selected pathname is replaced before any formatter or mount worker starts.
Every NTFS tool receives only /dev/fd/N backed by the retained original inode.
This does not establish physical-device exclusion, helper privilege delegation,
hot-plug identity, or Windows interoperability.
"""
import argparse
import ctypes
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import stat
import subprocess
import tempfile
import time

from unsafe_state_probe import ENV, IMAGE_BYTES, SOURCE, WORK, file_hash, image_hash, mount_row


def check_identity(path, descriptor, expected):
    for value in (path.stat(follow_symlinks=False), os.fstat(descriptor)):
        if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
                or value.st_nlink != 1 or value.st_size != IMAGE_BYTES
                or (value.st_dev, value.st_ino) != expected):
            raise RuntimeError("Owned regular-image identity changed")


def darwin_realpath(path):
    # nm -u identifies this exact ABI entry in the configured arm64 worker.
    libc = ctypes.CDLL(None, use_errno=True)
    realpath = getattr(libc, "realpath$DARWIN_EXTSN")
    realpath.argtypes = [ctypes.c_char_p, ctypes.c_void_p]
    realpath.restype = ctypes.c_void_p
    output = ctypes.create_string_buffer(1024)
    if not realpath(os.fsencode(path), output):
        raise OSError(ctypes.get_errno(), "realpath failed")
    return os.fsdecode(output.value)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-descriptor-kernel", action="store_true", required=True)
    parser.add_argument("--use-protected-payload", action="store_true",
                        help="Use only the fixed signed staged payload for formatter and worker")
    parser.add_argument("--qualify-fsid-unmount", action="store_true",
                        help="Probe public VFS_CTL_UMOUNT only against this fresh owned fixture")
    arguments = parser.parse_args()
    if os.getuid() == 0 or os.getuid() != os.geteuid() or os.getgid() != os.getegid():
        raise SystemExit("Refusing root or mismatched process credentials")
    version = Path("/Library/Filesystems/macfuse.fs/Contents/version.plist")
    if plistlib.loads(version.read_bytes()).get("CFBundleVersion") != "5.4.0":
        raise SystemExit("BLOCKED: exact installed macFUSE 5.4.0 required")
    tools = {"worker": SOURCE / "src/ntfs-3g", "formatter": SOURCE / "ntfsprogs/mkntfs",
             "read": SOURCE / "ntfsprogs/ntfscat"}
    staged = Path(__file__).resolve().parents[3] / ".local/NTFS/protected-payload"
    if arguments.use_protected_payload:
        tools.update(worker=staged / "bin/ntfs-3g", formatter=staged / "sbin/mkntfs")
    for role, binary in tools.items():
        info = binary.stat(follow_symlinks=False)
        root = staged if arguments.use_protected_payload and role != "read" else WORK
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & (stat.S_ISUID | stat.S_ISGID)
                or not binary.resolve().is_relative_to(root.resolve())):
            raise SystemExit("Invalid ordinary-user candidate artifact")
    fixture = Path(tempfile.mkdtemp(prefix="descriptor-image-", dir=WORK))
    selected, held = fixture / "selected.raw", fixture / "held.raw"
    mountpoint = fixture / "mount"
    mountpoint.mkdir(mode=0o700)
    image_fd = os.open(selected, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    replacement_fd = None
    mount_fd = None
    worker = None
    tool_process = None
    record = {"status": "started", "engine": "2026.9.18", "bridge": "5.4.0", "backend": "kernel",
              "startedAtUTC": datetime.now(timezone.utc).isoformat(), "architecture": platform.machine(),
              "operatingSystemBuild": subprocess.check_output(["/usr/bin/sw_vers", "-buildVersion"],
                                                               env=ENV, text=True).strip(),
              "userID": os.getuid(), "groupID": os.getgid(), "resultsDirectory": str(fixture),
              "usesSignedStagedPayload": arguments.use_protected_payload,
              "selectedPath": str(selected), "heldPath": str(held), "mountpoint": str(mountpoint),
              "physicalDeviceTouched": False, "physicalExclusionQualified": False,
              "privilegedDelegationQualified": False, "finderUIVerified": False, "windowsVerified": False,
              "artifactSHA256": {role: file_hash(path) for role, path in tools.items()}}

    def run_tool(role, arguments):
        nonlocal tool_process
        output_path, error_path = fixture / (role + ".stdout"), fixture / (role + ".stderr")
        with output_path.open("xb") as output, error_path.open("xb") as errors:
            tool_process = subprocess.Popen([str(tools[role]), *arguments], env=ENV,
                                            pass_fds=(image_fd,), start_new_session=True,
                                            stdin=subprocess.DEVNULL, stdout=output, stderr=errors)
        record[role + "PID"] = tool_process.pid
        exit_code = tool_process.wait()
        record[role + "Exit"] = exit_code
        record[role + "Stderr"] = error_path.read_text(errors="replace")[:32768]
        if exit_code != 0:
            raise RuntimeError(f"{role} exited {exit_code}; see its retained stderr")
        return output_path

    try:
        fsid_probe = None
        if arguments.qualify_fsid_unmount:
            fsid_probe = fixture / "fsid-unmount-probe"
            compiled = subprocess.run(["/usr/bin/xcrun", "clang", "-Wall", "-Wextra", "-Werror",
                "-DOWNED_MOUNT=" + json.dumps(str(mountpoint)),
                "-DOWNED_IMAGE=" + json.dumps(str(held)),
                str(Path(__file__).with_name("fsid_unmount_probe.c")), "-o", str(fsid_probe)],
                env=ENV, capture_output=True, text=True, start_new_session=True)
            record["fsidProbeCompileExit"] = compiled.returncode
            record["fsidProbeCompileDiagnostic"] = (compiled.stdout + compiled.stderr)[:32768]
            if compiled.returncode != 0:
                raise RuntimeError("Contained fsid probe did not compile")
            record["fsidProbeSHA256"] = file_hash(fsid_probe)
        os.ftruncate(image_fd, IMAGE_BYTES)
        original = os.fstat(image_fd)
        identity = (original.st_dev, original.st_ino)
        check_identity(selected, image_fd, identity)
        os.rename(selected, held)
        replacement_fd = os.open(selected, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        os.ftruncate(replacement_fd, IMAGE_BYTES)
        sentinel = b"Mac NTFS replacement pathname must remain untouched.\n" * 32
        if (os.pwrite(replacement_fd, sentinel, 0) != len(sentinel)
                or os.pwrite(replacement_fd, sentinel, IMAGE_BYTES - len(sentinel)) != len(sentinel)):
            raise RuntimeError("Short replacement sentinel write")
        os.fsync(replacement_fd)
        replacement = os.fstat(replacement_fd)
        replacement_identity = (replacement.st_dev, replacement.st_ino)
        if replacement_identity == identity:
            raise RuntimeError("Replacement unexpectedly aliases the retained image")
        check_identity(held, image_fd, identity)
        check_identity(selected, replacement_fd, replacement_identity)
        record.update(originalInode=original.st_ino, replacementInode=replacement.st_ino,
                      originalBeforeSHA256=image_hash(image_fd),
                      replacementBeforeSHA256=image_hash(replacement_fd),
                      renamedAndReplacedBeforeAnyNTFSTool=True)
        fd_path = f"/dev/fd/{image_fd}"
        if image_fd != 3:
            raise RuntimeError("The contained source-patch proof requires owned descriptor 3")
        record["inheritedDescriptorPath"] = fd_path
        record["libcRealpath"] = darwin_realpath(fd_path)
        record["libcRealpathPreservesDescriptor"] = record["libcRealpath"] == fd_path
        record["requiresExactDescriptorSourcePatch"] = True
        format_arguments = ["--force", "--quick", "--sector-size", "512", "--partition-start", "0",
                            "--heads", "0", "--sectors-per-track", "0", "--label", "FD_FIXTURE", fd_path]
        record["formatterArguments"] = format_arguments
        run_tool("formatter", format_arguments)
        check_identity(held, image_fd, identity)
        check_identity(selected, replacement_fd, replacement_identity)
        if os.pread(image_fd, 8, 3) != b"NTFS    ":
            raise RuntimeError("Formatter did not format the held inode")
        record["replacementAfterFormatSHA256"] = image_hash(replacement_fd)
        if record["replacementAfterFormatSHA256"] != record["replacementBeforeSHA256"]:
            raise RuntimeError("Formatter changed the replacement pathname")
        options = ",".join(["rw", "norecover", "no_def_opts", "no_detach", "windows_names",
                            "nosuid", "nodev", "noexec", f"uid={os.getuid()}", f"gid={os.getgid()}",
                            "fmask=0177", "dmask=0077", "usermapping=/dev/null",
                            "local", "auto_xattr", "streams_interface=openxattr"])
        record["workerArguments"] = ["-o", options, fd_path, str(mountpoint)]
        with (fixture / "worker.log").open("xb") as output:
            worker = subprocess.Popen([str(tools["worker"]), *record["workerArguments"]], env=ENV,
                                      pass_fds=(image_fd,), start_new_session=True,
                                      stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT)
        record["workerPID"] = worker.pid
        deadline = time.monotonic() + 30
        row = None
        while time.monotonic() < deadline:
            row = mount_row(mountpoint)
            exited = worker.poll() is not None
            if exited:
                row = mount_row(mountpoint)
            if row is not None or exited:
                break
            time.sleep(0.1)
        record["observedMount"] = row
        if (row is None or not row.startswith(f"{fd_path} on {mountpoint} (")
                or "(macfuse," not in row or "read-only" in row or worker.poll() is not None):
            raise RuntimeError("Exact inherited-fd kernel writable mount was not established")
        root = mountpoint.stat(follow_symlinks=False)
        if not stat.S_ISDIR(root.st_mode) or root.st_dev == mountpoint.parent.stat().st_dev:
            raise RuntimeError("No distinct mounted filesystem")
        mount_fd = os.open(mountpoint, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        if os.fstat(mount_fd).st_dev != root.st_dev:
            raise RuntimeError("Mount changed while opening the directory anchor")

        def validate_mount():
            check_identity(held, image_fd, identity)
            check_identity(selected, replacement_fd, replacement_identity)
            if (mount_row(mountpoint) != row or worker.poll() is not None
                    or mountpoint.stat(follow_symlinks=False).st_dev != root.st_dev):
                raise RuntimeError("Owned mount or worker changed")

        validate_mount()
        payload = bytes(range(256)) * 4096 + b"Retained inode through inherited NTFS descriptor.\n"
        with os.fdopen(os.open("retained.bin", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                               0o600, dir_fd=mount_fd), "wb") as output:
            output.write(payload)
            output.flush()
            os.fsync(output.fileno())
        validate_mount()
        with os.fdopen(os.open("retained.bin", os.O_RDONLY | os.O_NOFOLLOW, dir_fd=mount_fd), "rb") as source:
            if source.read() != payload:
                raise RuntimeError("Mounted byte verification failed")
        owner = os.stat("retained.bin", dir_fd=mount_fd, follow_symlinks=False).st_uid
        if owner != os.getuid():
            raise RuntimeError("Mounted file is not owned by the requesting user")
        record.update(payloadBytes=len(payload), payloadSHA256=hashlib.sha256(payload).hexdigest(),
                      ownerUID=owner, ordinaryUserAPIsVerified=True)
        validate_mount()
        os.close(mount_fd)
        mount_fd = None
        if fsid_probe is not None:
            with (fixture / "fsid-unmount.stdout").open("xb") as output, (fixture / "fsid-unmount.stderr").open("xb") as errors:
                tool_process = subprocess.Popen([str(fsid_probe)], env=ENV, pass_fds=(image_fd,),
                    start_new_session=True, stdin=subprocess.DEVNULL, stdout=output, stderr=errors)
            record["fsidProbePID"] = tool_process.pid
            record["fsidProbeExit"] = tool_process.wait()
            record["fsidProbeStderr"] = (fixture / "fsid-unmount.stderr").read_text(errors="replace")[:32768]
            raw_result = (fixture / "fsid-unmount.stdout").read_text(errors="replace")[:32768]
            record["fsidProbeResult"] = json.loads(raw_result) if raw_result else None
            record["mountAfterFSIDProbe"] = mount_row(mountpoint)
        if mount_row(mountpoint) is not None:
            unmount = subprocess.run(["/usr/sbin/diskutil", "unmount", str(mountpoint)], env=ENV,
                                     capture_output=True, text=True)
            record.update(unmountExit=unmount.returncode, unmountOutput=unmount.stdout + unmount.stderr,
                          usedNormalCleanupFallback=fsid_probe is not None)
        else:
            record.update(unmountExit=0, unmountOutput="Mount absent after fsid probe", usedNormalCleanupFallback=False)
        if record["unmountExit"] != 0 or mount_row(mountpoint) is not None:
            raise RuntimeError("Normal unmount failed; worker preserved")
        record["workerExit"] = worker.wait(timeout=15)
        if record["workerExit"] != 0:
            raise RuntimeError("Worker exited abnormally after unmount")
        os.fsync(image_fd)
        record["readArguments"] = [fd_path, "/retained.bin"]
        persisted = run_tool("read", record["readArguments"]).read_bytes()
        if persisted != payload:
            raise RuntimeError("Offline inherited-fd readback differs after unmount")
        check_identity(held, image_fd, identity)
        check_identity(selected, replacement_fd, replacement_identity)
        record.update(persistedSHA256=hashlib.sha256(persisted).hexdigest(),
                      originalAfterSHA256=image_hash(image_fd),
                      replacementAfterSHA256=image_hash(replacement_fd))
        record["replacementUnchanged"] = record["replacementAfterSHA256"] == record["replacementBeforeSHA256"]
        if not record["replacementUnchanged"]:
            raise RuntimeError("Replacement contents changed during the descriptor experiment")
        record["status"] = "passed-owned-regular-inode-descriptor-subset"
    except BaseException as error:
        record.update(status="blocked-or-failed", error=str(error),
                      interrupted=isinstance(error, (KeyboardInterrupt, SystemExit)))
    finally:
        if tool_process is not None:
            record["toolProcessExit"] = tool_process.poll()
            record["toolProcessPreservedIfAlive"] = tool_process.poll() is None
        if worker is not None:
            record["workerExit"] = worker.poll()
            record["workerPreservedIfAlive"] = worker.poll() is None
            record["workerLog"] = (fixture / "worker.log").read_text(errors="replace")[:32768]
            try:
                record["remainingMount"] = mount_row(mountpoint)
            except Exception as error:
                record["remainingMountUncertain"] = str(error)
        if mount_fd is not None:
            os.close(mount_fd)
        if replacement_fd is not None:
            os.close(replacement_fd)
        os.close(image_fd)
        (fixture / "result.json").write_text(json.dumps(record, indent=2) + "\n")
        print(json.dumps(record, indent=2))
    if record["status"] != "passed-owned-regular-inode-descriptor-subset":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
