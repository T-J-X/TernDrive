#!/usr/bin/env python3
"""Opt-in nonroot BLOCK FD3 mount proof using only a fresh private attached image."""
import argparse
import errno
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile
import time

from unsafe_state_probe import mount_row

ROOT = Path(__file__).resolve().parents[3]
WORK = ROOT / "LocalSetup/NTFS/.work"
PAYLOAD = ROOT / ".local/NTFS/protected-payload-local2"
EXPECTED_WORKER = "a6c181a5ac1ed01127d86438d87bc2ccbd1c84ed9d082818a95b477fdcfaf631"
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-block-mount", action="store_true", required=True)
    parser.parse_args()
    if not os.getuid() or os.getuid() != os.geteuid() or os.getgid() != os.getegid():
        raise SystemExit("Ordinary user only")
    worker_binary = PAYLOAD / "bin/ntfs-3g"
    if digest(worker_binary) != EXPECTED_WORKER:
        raise SystemExit("Exact newly signed Darwin descriptor worker required")
    specification = importlib.util.spec_from_file_location(
        "native_owned_fixture", ROOT / "Tests/ProviderQualification/Native/qualify_owned_images.py")
    native = importlib.util.module_from_spec(specification)
    specification.loader.exec_module(native)
    directory = Path(tempfile.mkdtemp(prefix="block-mount-", dir=WORK))
    directory.chmod(0o700)
    mountpoint = directory / "mount"
    mountpoint.mkdir(mode=0o700)
    record = {"status": "started", "directory": str(directory), "physicalDeviceTouched": False,
              "rootDescriptorDelegationQualified": False, "userID": os.getuid(),
              "workerSHA256": EXPECTED_WORKER, "commands": [], "requestedLabel": "LEXAR MEDIA"}
    fixture = None
    whole_fd = partition_fd = mount_fd = None
    child = worker = None
    partition_original_mode = None

    def restore_node_mode():
        nonlocal partition_original_mode
        if partition_original_mode is not None:
            os.fchmod(partition_fd, partition_original_mode)
            if stat.S_IMODE(os.fstat(partition_fd).st_mode) != partition_original_mode:
                raise RuntimeError("Owned fixture node mode was not restored")
            record["ownedNodeModeRestored"] = True
            partition_original_mode = None

    def run(argv, name, inherited=()):
        nonlocal child
        output, error = directory / (name + ".stdout"), directory / (name + ".stderr")
        with output.open("xb") as stdout, error.open("xb") as stderr:
            child = subprocess.Popen(argv, env=ENV, pass_fds=inherited, start_new_session=True,
                                     stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr)
        code = child.wait()
        record["commands"].append({"name": name, "arguments": argv[1:], "exit": code,
                                   "stderr": error.read_text(errors="replace")[:32768]})
        if code:
            raise RuntimeError(f"{name} exited {code}")
        return output.read_bytes()

    try:
        fixture = native.OwnedImage.create_formatted(directory, "ExFAT")
        # Reserve descriptor 3 exclusively for the admitted partition, never its backing file.
        original = fixture.fd
        fixture.fd = fcntl.fcntl(original, fcntl.F_DUPFD_CLOEXEC, 20)
        os.close(original)
        fixture.attach()
        partition = fixture.volume("QUALIFY")
        fixture.revalidate(partition)
        initial = native.media_records()[partition.removeprefix("/dev/")]
        if initial["Size"] <= 0 or initial["Base"] % 512 or initial["Size"] % 512:
            raise RuntimeError("Unexpected fixture geometry")
        original = os.open("/dev/r" + fixture.whole[5:], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        whole_fd = fcntl.fcntl(original, fcntl.F_DUPFD_CLOEXEC, 20)
        os.close(original)
        fixture.revalidate(partition)
        partition_fd = os.open(partition, os.O_RDWR | os.O_EXLOCK | os.O_NOFOLLOW | os.O_NONBLOCK)
        if partition_fd != 3 or not stat.S_ISBLK(os.fstat(partition_fd).st_mode):
            raise RuntimeError("Exact inherited block descriptor 3 not established")
        fixture.revalidate(partition)
        if native.media_records()[partition.removeprefix("/dev/")]["IORegistryEntryID"] != initial["IORegistryEntryID"]:
            raise RuntimeError("Partition attachment changed")
        fcntl.flock(partition_fd, fcntl.LOCK_UN)
        for path, access in [("/dev/r" + partition[5:], os.O_RDONLY),
                             ("/dev/r" + partition[5:], os.O_RDWR),
                             ("/dev/r" + fixture.whole[5:], os.O_RDWR)]:
            try:
                rival = os.open(path, access | os.O_NONBLOCK | os.O_NOFOLLOW)
            except OSError as error:
                if error.errno != errno.EBUSY:
                    raise
            else:
                os.close(rival)
                raise RuntimeError("Competing raw device open unexpectedly succeeded")
        record.update(partition=partition, registryID=initial["IORegistryEntryID"],
                      inheritedDescriptor=3, descriptorType="block", competingRawOpensRefused=True,
                      partitionStart=initial["Base"] // 512, partitionSectors=initial["Size"] // 512)
        run([str(PAYLOAD / "sbin/mkntfs"), "--quick", "--sector-size", "512", "--partition-start",
             str(initial["Base"] // 512), "--heads", "0", "--sectors-per-track", "0", "--label",
             "LEXAR MEDIA", "/dev/fd/3", str(initial["Size"] // 512)], "format", (3,))
        inspected = run([str(PAYLOAD / "bin/ntfsinfo"), "--mft", "/dev/fd/3"], "inspect", (3,)).decode()
        if re.findall(r"^\s*Volume Flags:\s*(\S+)\s*$", inspected, re.M) != ["0x0000"]:
            raise RuntimeError("Fresh clean NTFS state not observed")
        record["freshVolumeFlags"] = "0x0000"
        fixture.revalidate(partition)
        admitted = os.fstat(partition_fd)
        if admitted.st_uid != os.getuid() or not stat.S_ISBLK(admitted.st_mode):
            raise RuntimeError("Only this user's admitted fresh image node may change mode")
        partition_original_mode = stat.S_IMODE(admitted.st_mode)
        record["ownedNodeOriginalMode"] = oct(partition_original_mode)
        os.fchmod(partition_fd, 0)
        denied = os.stat("/dev/fd/3")
        if ((denied.st_dev, denied.st_ino, denied.st_rdev) !=
                (admitted.st_dev, admitted.st_ino, admitted.st_rdev) or stat.S_IMODE(denied.st_mode) != 0):
            raise RuntimeError("Permission-denied fixture descriptor identity changed")
        try:
            reopened = os.open("/dev/fd/3", os.O_RDWR)
        except OSError as error:
            record["aliasReopenErrnoWithMode000"] = error.errno
            if error.errno != errno.EACCES:
                raise RuntimeError("Alias reopen was not refused for permissions") from error
        else:
            os.close(reopened)
            raise RuntimeError("Mode-000 device alias unexpectedly reopened")
        retained_duplicate = os.dup(partition_fd)
        os.close(retained_duplicate)
        record["inheritedDupWithMode000Succeeded"] = True
        options = (f"rw,norecover,no_def_opts,no_detach,windows_names,nosuid,nodev,noexec,uid={os.getuid()},"
                   f"gid={os.getgid()},fmask=0177,dmask=0077,usermapping=/dev/null,local,auto_xattr,streams_interface=openxattr,volname=LEXAR MEDIA")
        record["workerArguments"] = ["-o", options, "/dev/fd/3", str(mountpoint)]
        with (directory / "worker.log").open("xb") as output:
            worker = subprocess.Popen([str(worker_binary), *record["workerArguments"]], env=ENV,
                pass_fds=(3,), start_new_session=True, stdin=subprocess.DEVNULL, stdout=output, stderr=output)
        record["workerPID"] = worker.pid
        deadline = time.monotonic() + 30
        row = None
        while time.monotonic() < deadline:
            row = mount_row(mountpoint)
            if row is not None or worker.poll() is not None:
                break
            time.sleep(0.1)
        if worker.poll() is not None:
            row = mount_row(mountpoint)
        record["observedMount"] = row
        if (row is None or not row.startswith(f"/dev/fd/3 on {mountpoint} (macfuse,")
                or "read-only" in row or worker.poll() is not None):
            raise RuntimeError("Inherited BLOCK FD3 writable mount not established")
        credentials = subprocess.check_output(["/bin/ps", "-p", str(worker.pid), "-o", "uid=,gid="], env=ENV, text=True).split()
        if credentials != [str(os.getuid()), str(os.getgid())]:
            raise RuntimeError("Worker credentials differ from ordinary caller")
        record["observedWorkerUIDGID"] = credentials
        volume_code = 'import Foundation; let v = try URL(fileURLWithPath: CommandLine.arguments[1]).resourceValues(forKeys: [.volumeNameKey]); print(v.volumeName ?? "<nil>")'
        volume_name = run(["/usr/bin/xcrun", "swift", "-e", volume_code, str(mountpoint)], "volume-name").decode().strip()
        record["observedOSVolumeName"] = volume_name
        record["osVolumeNameMatchesLabel"] = volume_name == "LEXAR MEDIA"
        mount_fd = os.open(mountpoint, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        mount_device = os.fstat(mount_fd).st_dev
        if mount_device == directory.stat().st_dev:
            raise RuntimeError("Mount directory is on backing filesystem")
        payload = bytes(range(256)) * 4096 + b"Owned BLOCK descriptor nonroot proof.\n"
        output = os.open("block-proof.bin", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=mount_fd)
        with os.fdopen(output, "wb") as stream:
            stream.write(payload); stream.flush(); os.fsync(stream.fileno())
        source = os.open("block-proof.bin", os.O_RDONLY | os.O_NOFOLLOW, dir_fd=mount_fd)
        with os.fdopen(source, "rb") as stream:
            if stream.read() != payload:
                raise RuntimeError("Mounted bytes differ")
        if os.stat("block-proof.bin", dir_fd=mount_fd).st_uid != os.getuid():
            raise RuntimeError("Mounted file owner differs")
        if os.stat(mountpoint).st_dev != mount_device or mount_row(mountpoint) != row or worker.poll() is not None:
            raise RuntimeError("Mounted instance changed")
        os.close(mount_fd); mount_fd = None
        run(["/usr/sbin/diskutil", "unmount", str(mountpoint)], "normal-unmount")
        if mount_row(mountpoint) is not None:
            raise RuntimeError("Mount remains after normal unmount")
        record["workerExit"] = worker.wait(timeout=15)
        if record["workerExit"] != 0:
            raise RuntimeError("Worker did not exit cleanly")
        record["workerMountAndWritesWithOwnedNodeMode000"] = True
        restore_node_mode()
        read_tool = WORK / "ntfs-3g-2026.9.18/ntfsprogs/ntfscat"
        persisted = run([str(read_tool), "/dev/fd/3", "/block-proof.bin"], "offline-read", (3,))
        if persisted != payload:
            raise RuntimeError("Offline persisted bytes differ")
        record.update(persistedSHA256=hashlib.sha256(persisted).hexdigest(),
                      payloadBytes=len(payload), mountedAndOfflineBytesMatch=True,
                      status="passed-owned-block-descriptor-mount-subset")
    except BaseException as error:
        record.update(status="blocked-or-failed", error=str(error))
    finally:
        live = ((child is not None and child.poll() is None) or (worker is not None and worker.poll() is None))
        if mount_fd is not None:
            os.close(mount_fd)
        record["liveChildPreserved"] = live
        if worker is not None:
            record["workerExit"] = worker.poll()
            record["workerLog"] = (directory / "worker.log").read_text(errors="replace")[:32768]
        record["remainingMount"] = mount_row(mountpoint)
        try:
            restore_node_mode()
        except BaseException as error:
            record.update(status="blocked-or-failed", nodeModeRestoreError=str(error))
        if not live and record["remainingMount"] is None and partition_original_mode is None:
            if partition_fd is not None:
                os.close(partition_fd)
            if whole_fd is not None:
                os.close(whole_fd)
            if fixture is not None:
                try:
                    fixture.finish()
                    record["normalFixtureCleanup"] = True
                except BaseException as error:
                    record["normalFixtureCleanup"] = False
                    record["cleanupError"] = str(error)
        (directory / "result.json").write_text(json.dumps(record, indent=2) + "\n")
        print(json.dumps(record, indent=2))
    if record["status"] != "passed-owned-block-descriptor-mount-subset":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
