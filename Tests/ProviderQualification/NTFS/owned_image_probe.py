#!/usr/bin/env python3
"""Opt-in regular-file NTFS engine test; accepts no disk, device, or image argument."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import stat
import struct
import subprocess
import tempfile

REPOSITORY = Path(__file__).resolve().parents[3]
WORK = REPOSITORY / "LocalSetup" / "NTFS" / ".work"
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-image", action="store_true", required=True)
    parser.add_argument("--engine-version", choices=["2026.7.7", "2026.9.18"], default="2026.9.18")
    arguments = parser.parse_args()
    tools = WORK / ("ntfs-3g-" + arguments.engine_version) / "ntfsprogs"
    if os.geteuid() == 0:
        raise SystemExit("Refusing root; this harness is only for a user-owned regular file.")
    if WORK.is_symlink() or not WORK.is_dir():
        raise SystemExit("Missing private build tree; run build-source-candidate.py first.")
    binaries = {}
    for name in ("mkntfs", "ntfslabel", "ntfscp", "ntfscat"):
        path = tools / name
        if not path.resolve().is_relative_to(WORK.resolve()) or not path.is_file() or path.is_symlink():
            raise SystemExit(f"Missing user-owned source-build tool: {name}")
        binaries[name] = hashlib.sha256(path.read_bytes()).hexdigest()
    # mkdtemp creates a fresh 0700 directory; no existing file can be selected.
    fixture = Path(tempfile.mkdtemp(prefix="owned-image-", dir=WORK))
    image = fixture / "fixture.raw"
    size = 64 * 1024 * 1024
    fd = os.open(image, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        os.ftruncate(fd, size)
        identity = os.fstat(fd)
        if not stat.S_ISREG(identity.st_mode) or identity.st_uid != os.getuid():
            raise SystemExit("Fixture is not a new user-owned regular file.")
        log = []
        def run(name, arguments):
            current = os.stat(image, follow_symlinks=False)
            if (current.st_dev, current.st_ino, current.st_size) != (identity.st_dev, identity.st_ino, size):
                raise SystemExit("Fixture identity changed.")
            stdout_path, stderr_path = fixture / (name + ".stdout"), fixture / (name + ".stderr")
            with stdout_path.open("wb") as output, stderr_path.open("wb") as errors:
                process = subprocess.Popen([str(tools / name), *arguments], env=ENV,
                                           stdin=subprocess.DEVNULL, stdout=output, stderr=errors,
                                           start_new_session=True)
            code = process.wait()
            log.append({"tool": name, "exit": code, "pid": process.pid,
                        "stderr": stderr_path.read_text(errors="replace")})
            if code != 0:
                raise RuntimeError(f"Owned-image {name} failed with {code}")
            return stdout_path.read_bytes()
        # --force here solely permits this fresh regular file. Production policy
        # never emits this option and this harness cannot accept a physical target.
        run("mkntfs", ["--force", "--quick", "--sector-size", "512", "--partition-start", "0",
                        "--heads", "0", "--sectors-per-track", "0", "--label", "MACNTFS_FIXTURE", str(image)])
        boot = os.pread(fd, 512, 0)
        assert boot[3:11] == b"NTFS    " and boot[510:512] == b"\x55\xaa", "NTFS boot signature missing"
        assert struct.unpack_from("<H", boot, 11)[0] == 512, "Unexpected logical sector size"
        sectors = struct.unpack_from("<Q", boot, 40)[0]
        assert sectors == size // 512 - 1, "Unexpected NTFS volume extent"
        label = run("ntfslabel", [str(image)]).decode().strip()
        assert label == "MACNTFS_FIXTURE", "Label mismatch"
        payload = bytes(range(256)) * 4096 + b"Mac NTFS owned image probe\n"
        corpus = fixture / "corpus.bin"
        with corpus.open("xb") as output:
            output.write(payload)
        run("ntfscp", [str(image), str(corpus), "/corpus.bin"])
        observed = run("ntfscat", [str(image), "/corpus.bin"])
        assert observed == payload, "Offline engine byte comparison failed"
        os.fsync(fd)
        record = {
            "status": "passed-offline-engine-image-only", "fixture": str(image),
            "sourceVersion": arguments.engine_version, "binarySHA256": binaries,
            "logicalSectorSize": 512, "fixtureBytes": size, "label": label,
            "payloadBytes": len(payload), "payloadSHA256": hashlib.sha256(payload).hexdigest(),
            "observedSHA256": hashlib.sha256(observed).hexdigest(),
            "mounted": False, "physicalDeviceTouched": False, "windowsVerified": False,
            "finderWritesVerified": False, "log": log,
        }
        (fixture / "result.json").write_text(json.dumps(record, indent=2) + "\n")
        print(json.dumps(record, indent=2))
    finally:
        os.close(fd)


if __name__ == "__main__":
    main()
