#!/usr/bin/env python3
"""Explicit-backend experiment on a newly created regular file; no physical targets."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import tempfile
import time
import uuid

REPOSITORY = Path(__file__).resolve().parents[3]
WORK = REPOSITORY / "LocalSetup/NTFS/.work"
SOURCE = WORK / "ntfs-3g-2026.9.18"
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}


def mount_row(mountpoint):
    listing = subprocess.check_output(["/sbin/mount"], env=ENV, text=True)
    rows = [line for line in listing.splitlines() if f" on {mountpoint} (" in line]
    if len(rows) > 1:
        raise RuntimeError("Ambiguous mount observation")
    return rows[0] if rows else None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    selection = parser.add_mutually_exclusive_group(required=True)
    selection.add_argument("--run-owned-image-fskit", action="store_true")
    selection.add_argument("--run-owned-image-kernel", action="store_true")
    parser.add_argument("--finder-probe", action="store_true", help="Exercise Finder on this owned image; macOS may request Automation approval")
    parser.add_argument("--verify-remount", action="store_true", help="After a clean unmount, remount this same owned image and verify retained bytes")
    parser.add_argument("--finder-metadata-options", action="store_true", help="Test fixed macOS local/auto_xattr/openxattr options")
    arguments = parser.parse_args()
    backend = "fskit" if arguments.run_owned_image_fskit else "kernel"
    if os.geteuid() == 0:
        raise SystemExit("Refusing root: this experiment serves a new regular file as its owner.")
    version_path = Path("/Library/Filesystems/macfuse.fs/Contents/version.plist")
    if not version_path.is_file():
        raise SystemExit("BLOCKED: install the verified official macFUSE 5.4.0 package first; no mount attempted.")
    version = plistlib.loads(version_path.read_bytes())
    if version.get("CFBundleVersion") != "5.4.0":
        raise SystemExit("BLOCKED: installed macFUSE identity differs from the selected 5.4.0 candidate.")
    worker = SOURCE / "src/ntfs-3g"
    formatter = SOURCE / "ntfsprogs/mkntfs"
    for binary in (worker, formatter):
        if not binary.is_file() or binary.is_symlink() or not binary.resolve().is_relative_to(WORK.resolve()):
            raise SystemExit("Missing user-owned source candidate; run build-fuse-candidate.py first.")
    # No caller-selected path, block device, pre-existing volume, or reusable BSD name.
    fixture = Path(tempfile.mkdtemp(prefix=backend + "-image-", dir=WORK))
    image = fixture / "fixture.raw"
    mountpoint = (Path("/Volumes") / ("MacNTFS-Fixture-" + uuid.uuid4().hex)
                  if backend == "fskit" else fixture / "mount")
    if mountpoint.exists() or mountpoint.is_symlink():
        raise SystemExit("Mountpoint collision")
    if backend == "kernel":
        mountpoint.mkdir(mode=0o700)
    descriptor = os.open(image, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    worker_process = None
    mount_descriptor = None
    record = {"status": "started", "image": str(image), "mountpoint": str(mountpoint),
              "engine": "2026.9.18", "bridge": "5.4.0", "backend": backend,
              "physicalDeviceTouched": False, "finderUIVerified": False, "windowsVerified": False}
    try:
        os.ftruncate(descriptor, 64 * 1024 * 1024)
        identity = os.fstat(descriptor)
        if not stat.S_ISREG(identity.st_mode) or identity.st_uid != os.getuid():
            raise RuntimeError("Fixture ownership/type mismatch")
        with (fixture / "format.log").open("wb") as output:
            formatting = subprocess.Popen([str(formatter), "--force", "--quick", "--sector-size", "512",
                                     "--partition-start", "0", "--heads", "0", "--sectors-per-track", "0",
                                     "--label", "FSKIT_FIXTURE", str(image)],
                                    env=ENV, stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT,
                                    start_new_session=True)
        record["formatterPID"] = formatting.pid
        record["formatExit"] = formatting.wait()
        record["formatOutput"] = (fixture / "format.log").read_text(errors="replace")
        if record["formatExit"] != 0:
            raise RuntimeError("Owned-image formatter failed")
        current = image.stat(follow_symlinks=False)
        if (current.st_dev, current.st_ino) != (identity.st_dev, identity.st_ino):
            raise RuntimeError("Fixture identity changed")
        option_values = ["rw", "norecover", "no_def_opts", "no_detach", "windows_names",
                            "nosuid", "nodev", "noexec", f"uid={os.getuid()}", f"gid={os.getgid()}",
                            "fmask=0177", "dmask=0077", "usermapping=/dev/null"]
        if backend == "fskit":
            option_values.append("backend=fskit")
        if arguments.finder_metadata_options:
            option_values.extend(["local", "auto_xattr", "streams_interface=openxattr"])
        options = ",".join(option_values)
        record["workerSHA256"] = hashlib.sha256(worker.read_bytes()).hexdigest()
        record["arguments"] = ["-o", options, str(image), str(mountpoint)]
        with (fixture / "worker.log").open("wb") as output:
            worker_process = subprocess.Popen([str(worker), *record["arguments"]], env=ENV,
                                               stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT,
                                               start_new_session=True)
        record["workerPID"] = worker_process.pid
        deadline = time.monotonic() + 30
        row = None
        while time.monotonic() < deadline:
            row = mount_row(mountpoint)
            if row or worker_process.poll() is not None:
                break
            time.sleep(0.1)
        record["observedMount"] = row
        if row is None:
            raise RuntimeError(f"{backend} mount did not appear; inspect worker.log and backend approval")
        if worker_process.poll() is not None:
            raise RuntimeError("Foreground worker exited while mount remains; lifetime contract failed")
        if "read-only" in row:
            raise RuntimeError("Requested writable but observed read-only")
        if not row.startswith(str(image) + " on " + str(mountpoint) + " ("):
            raise RuntimeError("Observed source is not the exact owned image")
        if backend == "kernel" and "(macfuse," not in row:
            raise RuntimeError("Observed filesystem is not the selected macFUSE kernel backend")
        if backend == "fskit" and "fskit" not in row.lower():
            raise RuntimeError("FSKit backend cannot be independently established from the mount record")
        root = mountpoint.stat(follow_symlinks=False)
        if not stat.S_ISDIR(root.st_mode) or root.st_dev == mountpoint.parent.stat().st_dev:
            raise RuntimeError("No separate mounted filesystem at the owned mountpoint")
        mount_descriptor = os.open(mountpoint, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        if os.fstat(mount_descriptor).st_dev != root.st_dev:
            raise RuntimeError("Mount changed while anchoring its directory")
        # Pin this mount for the experiment; never write into its abandoned host directory.
        def validate_mount():
            current_root = mountpoint.stat(follow_symlinks=False)
            if current_root.st_dev != root.st_dev or mount_row(mountpoint) != row or worker_process.poll() is not None:
                raise RuntimeError("Mount identity or worker changed; no further writes")
        validate_mount()
        def read_file(name):
            with os.fdopen(os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=mount_descriptor), "rb") as source:
                return source.read()
        payload = bytes(range(256)) * 4096 + b"Mac NTFS FSKit user-context probe\n"
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
        with os.fdopen(os.open("corpus.bin", flags, 0o600, dir_fd=mount_descriptor), "wb") as output:
            output.write(payload)
            output.flush()
            os.fsync(output.fileno())
        validate_mount()
        if read_file("corpus.bin") != payload or os.stat("corpus.bin", dir_fd=mount_descriptor, follow_symlinks=False).st_uid != os.getuid():
            raise RuntimeError("Byte verification or requesting-user ownership failed")
        os.rename("corpus.bin", "renamed.bin", src_dir_fd=mount_descriptor, dst_dir_fd=mount_descriptor)
        validate_mount()
        if read_file("renamed.bin") != payload:
            raise RuntimeError("Renamed byte verification failed")
        with os.fdopen(os.open("delete-me", flags, 0o600, dir_fd=mount_descriptor), "wb") as temporary:
            temporary.write(b"temporary")
        os.unlink("delete-me", dir_fd=mount_descriptor)
        validate_mount()
        record.update(payloadBytes=len(payload), payloadSHA256=hashlib.sha256(payload).hexdigest(),
                      ownerUID=os.stat("renamed.bin", dir_fd=mount_descriptor, follow_symlinks=False).st_uid,
                      ordinaryUserAPIsVerified=True)
        finder_error = None
        if arguments.finder_probe:
            validate_mount()
            finder_source = fixture / "finder-source.bin"
            with finder_source.open("xb") as output:
                output.write(payload)
            readback = fixture / "finder-readback"
            readback.mkdir(mode=0o700)
            script = '''on run argv
tell application "Finder"
set sourceFile to POSIX file (item 1 of argv) as alias
set destinationFolder to POSIX file (item 2 of argv) as alias
set readbackFolder to POSIX file (item 3 of argv) as alias
set copiedFile to duplicate sourceFile to destinationFolder
set name of copiedFile to "finder-renamed.bin"
set renamedFile to file "finder-renamed.bin" of destinationFolder
duplicate renamedFile to readbackFolder
delete renamedFile
end tell
return "Finder copied, renamed, read back, and deleted the owned fixture"
end run
'''
            try:
                finder = subprocess.run(["/usr/bin/osascript", "-", str(finder_source), str(mountpoint), str(readback)],
                                        input=script, env=ENV, capture_output=True, text=True, timeout=30, check=True)
                validate_mount()
                observed = (readback / "finder-renamed.bin").read_bytes()
                if observed != payload:
                    raise RuntimeError("Finder readback differs")
                try:
                    os.stat("finder-renamed.bin", dir_fd=mount_descriptor, follow_symlinks=False)
                    raise RuntimeError("Finder did not remove its original fixture file")
                except FileNotFoundError:
                    pass
                record.update(finderUIVerified=True, finderOutput=finder.stdout.strip(),
                              finderReadbackSHA256=hashlib.sha256(observed).hexdigest())
            except Exception as error:
                finder_error = str(error)
                if isinstance(error, subprocess.CalledProcessError):
                    finder_error += "\n" + (error.stderr or "")
                record["finderError"] = finder_error
        os.close(mount_descriptor)
        mount_descriptor = None
        # Normal unmount only. No force, signal, kill, fallback, or automatic replay.
        unmount = subprocess.run(["/usr/sbin/diskutil", "unmount", str(mountpoint)], env=ENV,
                                 capture_output=True, text=True)
        record.update(unmountExit=unmount.returncode, unmountOutput=unmount.stdout + unmount.stderr)
        if unmount.returncode != 0 or mount_row(mountpoint) is not None:
            raise RuntimeError("Clean unmount failed; worker deliberately remains alive")
        worker_exit = worker_process.wait(timeout=15)
        record["workerExit"] = worker_exit
        if worker_exit != 0:
            raise RuntimeError("Worker exited abnormally after clean unmount")
        os.fsync(descriptor)
        persisted = subprocess.run([str(SOURCE / "ntfsprogs/ntfscat"), str(image), "/renamed.bin"],
                                   env=ENV, capture_output=True, check=True).stdout
        if persisted != payload:
            raise RuntimeError("Independent offline readback differs after unmount")
        record["persistedSHA256"] = hashlib.sha256(persisted).hexdigest()
        if arguments.verify_remount:
            # An explicitly planned clean-remount test, never recovery after an
            # uncertain result. Reuse only this still-owned ordinary image file.
            current = image.stat(follow_symlinks=False)
            if (current.st_dev, current.st_ino) != (identity.st_dev, identity.st_ino):
                raise RuntimeError("Image identity changed before planned remount")
            if mount_row(mountpoint) is not None:
                raise RuntimeError("Mountpoint occupied before planned remount")
            if backend == "kernel" and not mountpoint.exists():
                mountpoint.mkdir(mode=0o700)
            with (fixture / "remount-worker.log").open("wb") as output:
                worker_process = subprocess.Popen([str(worker), *record["arguments"]], env=ENV,
                                                   stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT,
                                                   start_new_session=True)
            record["remountWorkerPID"] = worker_process.pid
            deadline = time.monotonic() + 30
            remount = None
            while time.monotonic() < deadline:
                remount = mount_row(mountpoint)
                if remount or worker_process.poll() is not None:
                    break
                time.sleep(0.1)
            if remount != row or worker_process.poll() is not None:
                raise RuntimeError("Remount provider, source, access, or worker observation differs")
            mount_descriptor = os.open(mountpoint, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            if os.fstat(mount_descriptor).st_dev == mountpoint.parent.stat().st_dev:
                raise RuntimeError("Remount did not establish a separate mounted filesystem")
            remounted_bytes = read_file("renamed.bin")
            if remounted_bytes != payload:
                raise RuntimeError("Remounted bytes differ")
            os.close(mount_descriptor)
            mount_descriptor = None
            unmount = subprocess.run(["/usr/sbin/diskutil", "unmount", str(mountpoint)], env=ENV,
                                     capture_output=True, text=True)
            record.update(remountUnmountExit=unmount.returncode,
                          remountUnmountOutput=unmount.stdout + unmount.stderr)
            if unmount.returncode != 0 or mount_row(mountpoint) is not None:
                raise RuntimeError("Remount clean unmount failed; worker preserved")
            worker_exit = worker_process.wait(timeout=15)
            record["remountWorkerExit"] = worker_exit
            if worker_exit != 0:
                raise RuntimeError("Remount worker exited abnormally")
            record.update(remountVerified=True, remountedSHA256=hashlib.sha256(remounted_bytes).hexdigest())
        if finder_error is not None:
            raise RuntimeError("Finder experiment did not pass; ordinary-API mount and any planned remount were cleanly unmounted")
        record["status"] = "passed-owned-image-" + backend + "-subset"
    except (Exception, KeyboardInterrupt) as error:
        record.update(status="blocked-or-failed", error=type(error).__name__ + ": " + str(error))
        if worker_process is not None:
            record["workerExit"] = worker_process.poll()
            record["workerPreservedIfAlive"] = worker_process.poll() is None
        # Preserve any live mount worker. A fixture failure is not permission to
        # kill an active filesystem or to retry writable mounting automatically.
    finally:
        if mount_descriptor is not None:
            os.close(mount_descriptor)
        os.close(descriptor)
        (fixture / "result.json").write_text(json.dumps(record, indent=2) + "\n")
        print(json.dumps(record, indent=2))
    if record["status"] != "passed-owned-image-" + backend + "-subset":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
