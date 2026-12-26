#!/usr/bin/env python3
"""Opt-in volicon semantics on a new ordinary-user regular NTFS image.

Accepts no target paths/devices. No image attachment, Finder scripting, privilege,
forced unmount or process termination. Retains its fixture and exact evidence.
"""
import argparse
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

import native_xattrs_finder as base

ROOT = base.ROOT
ICON = ROOT / "App/Resources/FilesystemIcons/NTFS.icns"
ICON_SHA = "104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd"
DEFAULT_ICON = Path("/Library/Filesystems/macfuse.fs/Contents/Resources/Volume.icns")
SOURCE_TOOLS = ROOT / "LocalSetup/NTFS/.work/ntfs-3g-2026.9.18/ntfsprogs"
OFFLINE_TOOLS = {
    "ntfscp": "ed466d38575b913adacca05acaf72a6f9f8b7ef7bcb0e6c31fb5562f9bf32af9",
    "ntfscat": "1d64686aa0d6799d03fa13dcee9cb6d7ffe34372871c3166f149c70176d4753f",
}
FINDER_INFO = "com.apple.FinderInfo"
ORIGINAL_INFO = bytes(16) + b"TD" + bytes(14)
REQUESTED_INFO = bytes(16) + b"UI" + bytes(14)
ORIGINAL_FILES = {
    ".VolumeIcon.icns": b"OWNED EXISTING ICON DATA, NOT THE HOST ICON\x00" * 107,
    "._.VolumeIcon.icns": b"LITERAL ICON COMPANION\xff" * 31,
    "._volume": b"LITERAL VOLUME COMPANION\x00" * 37,
    "volume": b"ORDINARY USER DATA\xff" * 109,
    "._ordinary-created": b"LITERAL CREATED COMPANION\x00" * 43,
    "._ordinary-renamed": b"LITERAL RENAMED COMPANION\xff" * 41,
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-volume-icon", action="store_true", required=True)
    parser.add_argument("--use-volume-icon-candidate", action="store_true")
    arguments = parser.parse_args()
    if not os.getuid() or os.getuid() != os.geteuid() or os.getgid() != os.getegid():
        raise SystemExit("Ordinary-user matching credentials required")
    candidate_record = None
    if arguments.use_volume_icon_candidate:
        candidate_record = json.loads((ROOT / ".build/volume-icon-candidate/latest.json").read_text())
        candidate = Path(candidate_record["candidate"])
        worker = candidate / "payload/bin/ntfs-3g"
        library = candidate / "payload/lib/libfuse.2.dylib"
        if (candidate.parent != ROOT / ".build/volume-icon-candidate" or not candidate.name.startswith("candidate-")
                or candidate.resolve() != candidate or candidate_record["worker"] != str(worker)
                or candidate_record["status"] != "built-option-tests-passed-not-mount-qualified"
                or candidate_record["libfuseSHA256"] != base.PINNED["libfuse"][1]
                or any(base.sha(ROOT / "LocalSetup/NTFS" / (name + ".patch")) != expected
                       for name, expected in candidate_record["patchSHA256"].items())):
            raise SystemExit("Expected contained, current volume-icon candidate required")
        base.PINNED["worker"] = (worker, candidate_record["workerSHA256"])
        base.PINNED["libfuse"] = (library, candidate_record["libfuseSHA256"])
    base.artifacts()
    for name, expected in OFFLINE_TOOLS.items():
        path = SOURCE_TOOLS / name
        value = path.stat(follow_symlinks=False)
        if (path.resolve() != path or not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
                or value.st_mode & (stat.S_ISUID | stat.S_ISGID) or base.sha(path) != expected):
            raise SystemExit("Exact ordinary-user offline fixture tools required")
    if (ICON.resolve() != ICON or not stat.S_ISREG(ICON.stat(follow_symlinks=False).st_mode)
            or base.sha(ICON) != ICON_SHA):
        raise SystemExit("Exact locally generated regular NTFS icon required")
    version = plistlib.loads(Path("/Library/Filesystems/macfuse.fs/Contents/version.plist").read_bytes())
    if version.get("CFBundleVersion") != "5.4.0":
        raise SystemExit("Exact installed macFUSE 5.4.0 required")
    base.SCRATCH.mkdir(parents=True, exist_ok=True)
    if base.SCRATCH.resolve() != base.SCRATCH or base.SCRATCH.stat().st_uid != os.getuid():
        raise SystemExit("Unexpected scratch ancestry")
    fixture = Path(tempfile.mkdtemp(prefix="fixture-volicon-", dir=base.SCRATCH))
    image, mountpoint, control = fixture / "owned.raw", fixture / "mount", fixture / "mount-snapshot"
    mountpoint.mkdir(mode=0o700)
    image_fd = root_fd = None
    identity = captured = row = None
    worker = child = None
    current_mount_record = None
    stage, access = "setup", "read-write"
    record = {
        "startedAtUTC": datetime.now(timezone.utc).isoformat(), "status": "started",
        "fixture": str(fixture), "host": subprocess.check_output(["/usr/bin/sw_vers"], text=True).strip(),
        "architecture": os.uname().machine, "userID": os.getuid(), "macFUSEVersion": version,
        "physicalDeviceTouched": False, "installedArtifactsChanged": False,
        "helperExercised": False, "launcherExercised": False, "finderUIExercised": False,
        "sourceSHA256": {str(Path(__file__).relative_to(ROOT)): base.sha(Path(__file__))},
        "artifactSHA256": {name: item[1] for name, item in base.PINNED.items()},
        "hostIconSHA256": ICON_SHA, "cases": [], "commands": [], "mounts": [],
        "defaultIconSHA256": base.sha(DEFAULT_ICON), "offlineToolSHA256": OFFLINE_TOOLS,
        "candidateBuild": candidate_record,
        "unmountMethod": "Normal diskutil path unmount after regular-image, mount and FSID checks; not atomic FSID unmount",
    }

    def run(arguments, name, inherited=()):
        nonlocal child
        with (fixture / (name + ".stdout")).open("xb") as output, (fixture / (name + ".stderr")).open("xb") as errors:
            child = subprocess.Popen([str(value) for value in arguments], env=base.ENV, pass_fds=inherited,
                                     stdin=subprocess.DEVNULL, stdout=output, stderr=errors, start_new_session=True)
            code = child.wait()
        record["commands"].append({"name": name, "exit": code})
        if code:
            raise RuntimeError(f"{name} failed; retained diagnostics")
        return (fixture / (name + ".stdout")).read_bytes()

    def validate_image():
        for value in (os.fstat(image_fd), image.stat(follow_symlinks=False)):
            if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid() or value.st_nlink != 1
                    or value.st_size != base.SIZE or (value.st_dev, value.st_ino) != identity):
                raise RuntimeError("Owned image identity changed")

    def snapshot():
        validate_image()
        result = subprocess.run([str(control), access], env=base.ENV, pass_fds=(3,), capture_output=True, check=True)
        return json.loads(result.stdout)

    def validate_mount():
        validate_image()
        if worker.poll() is not None or base.mount_row(mountpoint) != row or snapshot() != captured:
            raise RuntimeError("Mounted instance changed; stopping")

    def read(name):
        validate_mount()
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=root_fd)
        with os.fdopen(fd, "rb") as value:
            if os.fstat(value.fileno()).st_dev != captured["mountDevice"]:
                raise RuntimeError("File escaped fixture mount")
            return value.read(4 * 1024 * 1024 + 1)

    def check(name, condition, detail=None):
        record["cases"].append({"name": name, "passed": bool(condition), "detail": detail})

    def ordinary_file_operations():
        validate_mount()
        fd = os.open("ordinary-created", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=root_fd)
        with os.fdopen(fd, "wb") as value:
            if os.fstat(value.fileno()).st_dev != captured["mountDevice"]:
                raise RuntimeError("File escaped fixture mount")
            value.write(base.FILE_BYTES)
            value.flush()
            os.fsync(value.fileno())
        for name, data in base.ATTRIBUTES.items():
            base.xattrs.setxattr(mountpoint / "ordinary-created", name, data)
        validate_mount()
        os.link("ordinary-created", "ordinary-linked", src_dir_fd=root_fd, dst_dir_fd=root_fd, follow_symlinks=False)
        os.unlink("ordinary-created", dir_fd=root_fd)
        os.rename("ordinary-linked", "ordinary-renamed", src_dir_fd=root_fd, dst_dir_fd=root_fd)
        check("ordinary-create-link-unlink-rename-bytes", read("ordinary-renamed") == base.FILE_BYTES)
        for name, data in base.ATTRIBUTES.items():
            validate_mount()
            check("ordinary-native-attribute-" + name, base.xattrs.getxattr(mountpoint / "ordinary-renamed", name) == data)

    def mount(name, read_only, icon):
        nonlocal stage, access, image_fd, worker, root_fd, captured, row, current_mount_record
        validate_image()
        if base.mount_row(mountpoint):
            raise RuntimeError("Fixture mountpoint already occupied")
        if not mountpoint.exists():
            mountpoint.mkdir(mode=0o700)
        os.close(image_fd)
        image_fd = None
        image_fd = os.open(image, (os.O_RDONLY if read_only else os.O_RDWR) | os.O_NOFOLLOW)
        if image_fd != 3:
            raise RuntimeError("Image must occupy fixed inherited fd 3")
        validate_image()
        stage, access = name, "read-only" if read_only else "read-write"
        options = (f"{'ro' if read_only else 'rw'},norecover,no_def_opts,no_detach,windows_names,nosuid,nodev,noexec,"
                   f"uid={os.getuid()},gid={os.getgid()},fmask=0177,dmask=0077,usermapping=/dev/null,"
                   "local,native_xattr,streams_interface=openxattr,volname=Volume Icon Fixture")
        if icon:
            if base.sha(ICON) != ICON_SHA:
                raise RuntimeError("Host icon changed")
            options += ",volicon=" + str(ICON)
        base.artifacts()
        captured = row = None
        with (fixture / (stage + "-worker.log")).open("xb") as output:
            worker = subprocess.Popen([str(base.PINNED["worker"][0]), "-o", options, "/dev/fd/3", str(mountpoint)],
                                      env=base.ENV, pass_fds=(3,), stdin=subprocess.DEVNULL,
                                      stdout=output, stderr=output, start_new_session=True)
        current_mount_record = {"stage": stage, "pid": worker.pid, "options": options}
        record["mounts"].append(current_mount_record)
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            row = base.mount_row(mountpoint)
            if row or worker.poll() is not None:
                break
            time.sleep(0.1)
        if row is None or worker.poll() is not None:
            raise RuntimeError("Owned mount did not become live")
        captured = snapshot()
        current_mount_record["snapshot"] = captured
        if not captured["nativeXattrCapabilityValid"] or not captured["nativeXattrCapability"]:
            raise RuntimeError("Native attribute volume capability absent")
        root_fd = os.open(mountpoint, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        validate_mount()

    def unmount():
        nonlocal root_fd
        validate_mount()
        if root_fd is not None:
            os.close(root_fd)
            root_fd = None
        run(["/usr/sbin/diskutil", "unmount", mountpoint], stage + "-unmount")
        if base.mount_row(mountpoint):
            raise RuntimeError("Mount remains; worker preserved")
        code = worker.wait(timeout=15)
        current_mount_record["normalUnmount"] = code == 0
        current_mount_record["workerExit"] = code
        if code:
            raise RuntimeError("Worker exited abnormally")

    def root_info():
        validate_mount()
        return base.xattrs.getxattr(mountpoint, FINDER_INFO)

    def blocked(name, action):
        validate_mount()
        try:
            action()
            check(name, False, "Mutation unexpectedly succeeded on owned fixture")
        except OSError as error:
            check(name, error.errno in (errno.EACCES, errno.EPERM, errno.EEXIST), {"errno": error.errno})
        validate_mount()

    def open_for_write():
        fd = os.open(".VolumeIcon.icns", os.O_WRONLY | os.O_TRUNC | os.O_NOFOLLOW, dir_fd=root_fd)
        os.close(fd)

    def offline(name, tool, arguments):
        validate_image()
        if base.mount_row(mountpoint) or (worker is not None and worker.poll() is None):
            raise RuntimeError("Offline access requires normal unmount and worker exit")
        if base.sha(SOURCE_TOOLS / tool) != OFFLINE_TOOLS[tool]:
            raise RuntimeError("Offline tool changed")
        output = run([SOURCE_TOOLS / tool, *arguments], name)
        validate_image()
        return output

    def seed_root_info(name, data):
        source = fixture / (name + ".bytes")
        source.write_bytes(data)
        offline(name, "ntfscp", ["-i", "-N", FINDER_INFO, image, source, "5"])

    def offline_root_info(name):
        return offline(name, "ntfscat", ["-i", "5", "-n", FINDER_INFO, image])

    def verify_originals(prefix):
        for name, expected in ORIGINAL_FILES.items():
            actual = offline(prefix + name, "ntfscat", [image, "/" + name])
            check(prefix + name, actual == expected)

    try:
        source = Path(__file__).with_name("native_xattr_mount_snapshot.c")
        icon_source = Path(__file__).with_name("volume_icon_snapshot.swift")
        icon_resolver = fixture / "volume-icon-snapshot"
        record["sourceSHA256"][str(source.relative_to(ROOT))] = base.sha(source)
        record["sourceSHA256"][str(icon_source.relative_to(ROOT))] = base.sha(icon_source)
        record["sourceSHA256"][str(Path(base.__file__).relative_to(ROOT))] = base.sha(Path(base.__file__))
        run(["/usr/bin/xcrun", "clang", "-Wall", "-Wextra", "-Werror",
             "-DOWNED_MOUNT=" + json.dumps(str(mountpoint)), "-DOWNED_IMAGE=" + json.dumps(str(image)),
             source, "-o", control], "compile-control")
        run(["/usr/bin/xcrun", "swiftc", "-swift-version", "6", "-strict-concurrency=complete",
             "-parse-as-library", icon_source, "-o", icon_resolver], "compile-icon-resolver")
        image_fd = os.open(image, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        if image_fd != 3:
            raise RuntimeError("Fresh image must occupy fd 3")
        os.ftruncate(image_fd, base.SIZE)
        value = os.fstat(image_fd)
        identity = value.st_dev, value.st_ino
        validate_image()
        run([base.PINNED["formatter"][0], "--force", "--quick", "--sector-size", "512", "--partition-start", "0",
             "--heads", "0", "--sectors-per-track", "0", "--label", "ICON_FIXTURE", "/dev/fd/3"], "format", (3,))
        if os.pread(image_fd, 8, 3) != b"NTFS    ":
            raise RuntimeError("Fresh NTFS signature absent")
        for index, (name, data) in enumerate(ORIGINAL_FILES.items()):
            source_file = fixture / f"seed-{index}.bytes"
            source_file.write_bytes(data)
            offline(f"seed-file-{index}", "ntfscp", [image, source_file, "/" + name])
        seed_root_info("seed-root-info", ORIGINAL_INFO)
        check("baseline-root-finderinfo", offline_root_info("baseline-root-read") == ORIGINAL_INFO)
        verify_originals("baseline-")

        before_ro = base.sha(image)
        with_icon_info = bytearray(ORIGINAL_INFO)
        with_icon_info[8] |= 4
        mount("default-icon-read-only", True, False)
        default_bytes = read(".VolumeIcon.icns")
        check("default-preset-already-masks-existing-icon", hashlib.sha256(default_bytes).hexdigest() == record["defaultIconSHA256"])
        check("default-root-finderinfo-simulates-custom-icon", root_info() == bytes(with_icon_info))
        unmount()
        after_default_ro = base.sha(image)
        check("default-read-only-full-image-unchanged", before_ro == after_default_ro)
        mount("icon-read-only", True, True)
        observed_icon_sha = hashlib.sha256(read(".VolumeIcon.icns")).hexdigest()
        check("synthetic-icon-masks-existing-icon", observed_icon_sha == ICON_SHA,
              {"observedSHA256": observed_icon_sha, "expectedSHA256": ICON_SHA})
        check("root-finderinfo-simulates-custom-icon", root_info() == bytes(with_icon_info))
        for name in ("._.VolumeIcon.icns", "._volume", "volume"):
            check("icon-ro-preserves-" + name, read(name) == ORIGINAL_FILES[name])
        unmount()
        after_ro = base.sha(image)
        check("read-only-full-image-unchanged", before_ro == after_ro)
        record["readOnlyImageHashes"] = {"before": before_ro, "afterDefault": after_default_ro, "afterCustom": after_ro}

        mount("icon-denied-writes", False, True)
        blocked("icon-truncate-denied", open_for_write)
        blocked("icon-unlink-denied", lambda: os.unlink(".VolumeIcon.icns", dir_fd=root_fd))
        blocked("icon-rename-out-denied", lambda: os.rename(".VolumeIcon.icns", "icon-moved", src_dir_fd=root_fd, dst_dir_fd=root_fd))
        blocked("icon-rename-in-denied", lambda: os.rename("volume", ".VolumeIcon.icns", src_dir_fd=root_fd, dst_dir_fd=root_fd))
        blocked("icon-link-in-denied", lambda: os.link("volume", ".VolumeIcon.icns", src_dir_fd=root_fd, dst_dir_fd=root_fd))
        blocked("root-finderinfo-removal-denied", lambda: base.xattrs.removexattr(mountpoint, FINDER_INFO))
        observed_icon_sha = hashlib.sha256(read(".VolumeIcon.icns")).hexdigest()
        check("synthetic-icon-after-refusals", observed_icon_sha == ICON_SHA,
              {"observedSHA256": observed_icon_sha, "expectedSHA256": ICON_SHA})
        ordinary_file_operations()
        validate_mount()
        run([icon_resolver, mountpoint], "resolve-host-volume-icon")
        validate_mount()
        record["workspaceIconSnapshot"] = {"path": str(fixture / "workspace-volume-icon.png"),
                                            "sha256": base.sha(fixture / "workspace-volume-icon.png"),
                                            "finderDesktopVisuallyObserved": False}
        unmount()

        verify_originals("original-after-refusals-")
        check("ordinary-file-offline-bytes", offline("ordinary-offline", "ntfscat", [image, "/ordinary-renamed"]) == base.FILE_BYTES)
        for name, data in base.ATTRIBUTES.items():
            actual = offline("ordinary-offline-" + name, "ntfscat", ["-n", name, image, "/ordinary-renamed"])
            check("ordinary-offline-attribute-" + name, actual == data)
        unchanged_info = offline_root_info("root-after-refusals") == ORIGINAL_INFO
        check("root-finderinfo-unchanged-without-set", unchanged_info)
        record["rootFinderInfoUnchangedWithoutSet"] = unchanged_info

        mutated = bytearray(REQUESTED_INFO)
        mutated[8] |= 4
        mount("default-icon-root-metadata-set", False, False)
        base.xattrs.setxattr(mountpoint, FINDER_INFO, REQUESTED_INFO)
        unmount()
        default_persisted = offline_root_info("default-persisted-root-info")
        check("default-forced-custom-icon-flag-persists", default_persisted == bytes(mutated))
        seed_root_info("reset-root-info", ORIGINAL_INFO)
        mount("icon-root-metadata-set", False, True)
        base.xattrs.setxattr(mountpoint, FINDER_INFO, REQUESTED_INFO)
        check("root-finderinfo-set-forces-custom-icon", root_info() == bytes(mutated))
        unmount()
        verify_originals("original-after-root-set-")
        persisted = offline_root_info("custom-persisted-root-info")
        record["rootFinderInfoRequestedHex"] = REQUESTED_INFO.hex()
        record["rootFinderInfoPersistedHex"] = persisted.hex()
        record["rootFinderInfoSetChangedRequestedBytes"] = persisted != REQUESTED_INFO
        check("forced-custom-icon-flag-persists-offline", persisted == bytes(mutated))
        check("custom-and-default-root-metadata-semantics-match", persisted == default_persisted)
        record["defaultPresetAlreadyUsesIconShim"] = True
        record["candidatePresetAdmitted"] = False
        record["reason"] = "Default and custom icons share the existing shim's root-file/metadata interception; this result qualifies icon-byte replacement only, not transparent access to the hidden root icon or production deployment."
        record["status"] = "passed-default-custom-volicon-equivalence-subset" if all(case["passed"] for case in record["cases"]) else "failed-checks"
    except BaseException as error:
        record.update(status="failed", error=repr(error), failedStage=stage)
    finally:
        if worker is not None and worker.poll() is None and captured is not None and base.mount_row(mountpoint):
            try:
                unmount()
            except Exception as error:
                record["cleanupError"] = repr(error)
        for descriptor, name in ((root_fd, "root"), (image_fd, "image")):
            if descriptor is not None:
                try:
                    os.close(descriptor)
                except OSError as error:
                    record[name + "CloseError"] = repr(error)
        record["remainingMount"] = base.mount_row(mountpoint)
        record["workerPreservedIfAlive"] = worker is not None and worker.poll() is None
        record["childPreservedIfAlive"] = child is not None and child.poll() is None
        record["finishedAtUTC"] = datetime.now(timezone.utc).isoformat()
        (fixture / "result.json").write_text(json.dumps(record, indent=2) + "\n")
        print(json.dumps({"status": record["status"], "result": str(fixture / "result.json"),
                          "remainingMount": record["remainingMount"], "workerPreservedIfAlive": record["workerPreservedIfAlive"]}))
    if record["status"] != "passed-default-custom-volicon-equivalence-subset" or record["workerPreservedIfAlive"] or record["remainingMount"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
