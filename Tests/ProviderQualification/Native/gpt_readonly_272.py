#!/usr/bin/env python3
"""Opt-in macOS 27.2 gpt readback on a newly created, unattached regular file.

No target argument is accepted. No root, device, attach, mount, or service action
is performed. GPT construction reuses the existing offline owned-image writer.
"""

import argparse
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import stat
import subprocess
import tempfile

import qualify_descriptor_partitions as fixture_writer


GPT = "/usr/sbin/gpt"
GPT_SHA256 = "df85677a87d144d7b1797603c75a193c98352ff7599ca5fb16c240b86021108a"
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"}
HERE = Path(__file__).resolve().parent
EVIDENCE = HERE / "Evidence" / "2026-09-27-gpt-readonly-272.json"


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def observe(argv):
    completed = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True,
                               env=ENV, check=True)
    return (completed.stdout + completed.stderr).decode(errors="replace").strip()


def validate_binary():
    info = os.stat(GPT, follow_symlinks=False)
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != 0
            or info.st_mode & (stat.S_ISUID | stat.S_ISGID | 0o022)
            or sha256(GPT) != GPT_SHA256):
        raise RuntimeError("Exact protected, non-setuid GPT binary differs")
    return {"path": GPT, "sha256": GPT_SHA256, "uid": info.st_uid,
            "mode": oct(stat.S_IMODE(info.st_mode)), "setuidOrSetgid": False}


def high_descriptor(fd):
    """Keep all spawn sources above stdio/fd 3 to prevent DUP2 collisions."""
    try:
        return fcntl.fcntl(fd, fcntl.F_DUPFD_CLOEXEC, 10)
    finally:
        os.close(fd)


def identity(info):
    return {"device": info.st_dev, "inode": info.st_ino, "size": info.st_size,
            "uid": info.st_uid, "mode": oct(stat.S_IMODE(info.st_mode)),
            "links": info.st_nlink}


def readback(fixture, target_fd):
    fixture.check_file()
    held = os.fstat(target_fd)
    if (identity(held) != identity(fixture.file_identity)
            or not stat.S_ISREG(held.st_mode)
            or fcntl.fcntl(target_fd, fcntl.F_GETFL) & os.O_ACCMODE != os.O_RDONLY):
        raise RuntimeError("Read-only descriptor no longer identifies owned regular file")
    validate_binary()
    output_path = fixture.directory / "gpt-output.txt"
    output_fd = high_descriptor(os.open(output_path, os.O_RDWR | os.O_CREAT | os.O_EXCL
                                        | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600))
    null_fd = high_descriptor(os.open("/dev/null", os.O_RDONLY | os.O_CLOEXEC))
    argv = [GPT, "-r", "show", "/dev/fd/3"]
    try:
        actions = [(os.POSIX_SPAWN_DUP2, null_fd, 0),
                   (os.POSIX_SPAWN_DUP2, output_fd, 1),
                   (os.POSIX_SPAWN_DUP2, output_fd, 2),
                   (os.POSIX_SPAWN_DUP2, target_fd, 3)]
        pid = os.posix_spawn(GPT, argv, ENV, file_actions=actions, setsid=True)
        _, status = os.waitpid(pid, 0)
        if os.fstat(output_fd).st_size > 65536:
            raise RuntimeError("Unexpectedly large GPT output")
        output = os.pread(output_fd, 65536, 0).decode(errors="replace")
        fixture.check_file()
        validate_binary()
        return {"argv": argv, "environment": ENV, "exit": os.waitstatus_to_exitcode(status),
                "combinedOutput": output, "sourceDescriptor": target_fd,
                "childDescriptor": 3, "accessMode": "O_RDONLY",
                "duplication": "posix_spawn DUP2 from descriptor >= 10 to 3"}
    finally:
        os.close(null_fd)
        os.close(output_fd)


def parsed_rows(output):
    lines = output.splitlines()
    if not lines or lines[0].split() != ["start", "size", "index", "contents"]:
        raise RuntimeError("Unexpected GPT output heading or diagnostics")
    rows = []
    for line in lines[1:]:
        match = re.fullmatch(r"\s*(\d+)\s+(\d+)\s*(.*?)\s*", line)
        if match is None:
            raise RuntimeError("Unexpected GPT map row")
        start, count, rest = match.groups()
        partition = re.fullmatch(r"(\d+)\s+(GPT part - .+)", rest)
        rows.append([int(start), int(count), int(partition[1]) if partition else None,
                     partition[2] if partition else rest])
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-file-probe", required=True, action="store_true")
    parser.parse_args()
    if os.getuid() == 0 or os.geteuid() == 0 or os.getuid() != os.geteuid():
        raise RuntimeError("Run only as the ordinary signed-in user")
    if EVIDENCE.exists():
        raise RuntimeError("Refusing to overwrite historical evidence")
    executable = validate_binary()
    result = {
        "schemaVersion": 1, "startedUTC": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "status": "FAILED", "scope": "ordinary-user-unattached-regular-file-GPT-readback",
        "uid": os.getuid(), "effectiveUID": os.geteuid(), "executable": executable,
        "host": {"swVers": observe(["/usr/bin/sw_vers"]), "architecture": platform.machine(),
                 "hardwareModel": observe(["/usr/sbin/sysctl", "-n", "hw.model"]),
                 "xcode": observe(["/usr/bin/xcodebuild", "-version"]),
                 "swift": observe(["/usr/bin/xcrun", "swift", "--version"]),
                 "sdkBuild": observe(["/usr/bin/xcrun", "--show-sdk-build-version"])},
        "sourceSHA256": {name: sha256(HERE / name) for name in
                         [Path(__file__).name, "qualify_descriptor_partitions.py", "qualify_owned_images.py"]},
        "limitations": ["Regular file only; no raw/block device or physical media qualification.",
                        "No helper, root execution, attachment, mount, writable provider or installation exercised.",
                        "Apple binary source correspondence was not established by this behavior proof.",
                        "Result applies only to this exact binary, host and generated 512-byte-sector GPT map."],
    }
    directory = Path(tempfile.mkdtemp(prefix="terndrive-gpt-readonly-272-"))
    fixture = None
    target_fd = None
    try:
        available = os.statvfs(directory)
        if available.f_bavail * available.f_frsize < fixture_writer.SIZE + 64 * fixture_writer.MIB:
            raise RuntimeError("Insufficient space for bounded owned fixture")
        fixture = fixture_writer.base.OwnedImage(directory, fixture_writer.SIZE)
        fixture_writer.create_gpt(fixture, fixture_writer.BASIC)
        fixture.check_file()
        target_fd = high_descriptor(os.open(fixture.path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC))
        # The only image capability retained for child execution is read-only.
        os.close(fixture.fd)
        fixture.fd = None
        result["fixture"] = {"path": str(fixture.path), "nonce": fixture.nonce,
                             "identity": identity(fixture.file_identity), "attached": False,
                             "sectorBytes": 512, "beforeSHA256": fixture_writer.hash_range(
                                 target_fd, 0, fixture_writer.SIZE)}
        result["invocation"] = readback(fixture, target_fd)
        result["fixture"]["afterSHA256"] = fixture_writer.hash_range(target_fd, 0, fixture_writer.SIZE)
        result["fixture"]["allBytesUnchanged"] = (
            result["fixture"]["beforeSHA256"] == result["fixture"]["afterSHA256"])
        expected = [
            [0, 1, None, "PMBR"], [1, 1, None, "Pri GPT header"], [2, 32, None, "Pri GPT table"],
            [34, 2014, None, ""], [2048, 524288, 1, "GPT part - " + fixture_writer.BASIC],
            [526336, 2048, None, ""], [528384, 262144, 2, "GPT part - " + fixture_writer.BASIC],
            [790528, 258015, None, ""], [1048543, 32, None, "Sec GPT table"],
            [1048575, 1, None, "Sec GPT header"],
        ]
        result["expectedRows"] = expected
        result["observedRows"] = parsed_rows(result["invocation"]["combinedOutput"])
        result["exactMapMatches"] = result["observedRows"] == expected
        if (result["invocation"]["exit"] != 0 or not result["exactMapMatches"]
                or not result["fixture"]["allBytesUnchanged"]):
            raise RuntimeError("GPT readback, exact map, or complete-image preservation failed")
        result["status"] = "PASSED"
    except Exception as error:
        result["error"] = str(error)
    finally:
        if target_fd is not None:
            os.close(target_fd)
        if fixture is not None:
            if fixture.fd is not None:
                os.close(fixture.fd)
            # Check the generated inode again; never remove uncertain artifacts.
            try:
                fixture.check_file()
                fixture.path.unlink()
                result["fixtureImageRemovedAfterIdentityCheck"] = True
            except Exception as error:
                result["cleanupError"] = str(error)
                result["status"] = "FAILED"
        result["finishedUTC"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
        with EVIDENCE.open("x") as stream:
            json.dump(result, stream, indent=2)
            stream.write("\n")
        print(json.dumps({"status": result["status"], "evidence": str(EVIDENCE),
                          "evidenceSHA256": sha256(EVIDENCE), "error": result.get("error")}))
    return 0 if result["status"] == "PASSED" else 1


if __name__ == "__main__":
    raise SystemExit(main())
