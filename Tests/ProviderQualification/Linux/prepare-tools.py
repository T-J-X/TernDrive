#!/usr/bin/env python3
"""Build pinned e2fsprogs research tools locally; never installs or mounts."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import tarfile
import urllib.request
import uuid


COMMIT = "7ee1d505ef3b37831215f490411f346fe57e9053"
SHA256 = "b29a35af359c2e1122cb298206cb64673e222a2028d1087a9b02fd4df04e4786"
ROOT = Path(__file__).resolve().parents[3] / ".local/LinuxProviders"


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def owned_directory(path):
    if not path.exists():
        path.mkdir(mode=0o700)
    metadata = path.lstat()
    if not stat.S_ISDIR(metadata.st_mode) or metadata.st_uid != os.getuid():
        raise RuntimeError("expected an owned non-symlink research directory")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-owned-tools", action="store_true")
    if not parser.parse_args().build_owned_tools:
        parser.error("explicit --build-owned-tools is required")
    if os.getuid() == 0 or os.getuid() != os.geteuid():
        raise RuntimeError("must run as the ordinary user")
    owned_directory(ROOT.parent)
    owned_directory(ROOT)
    source = ROOT / ("e2fsprogs-" + COMMIT)
    archive = ROOT / (source.name + ".tar.gz")
    url = "https://codeload.github.com/tytso/e2fsprogs/tar.gz/" + COMMIT
    if not archive.exists():
        with urllib.request.urlopen(url, timeout=60) as response:
            data = response.read(32 * 1024 * 1024)
        if hashlib.sha256(data).hexdigest() != SHA256:
            raise RuntimeError("downloaded archive hash mismatch")
        with archive.open("xb") as stream:
            stream.write(data)
    if digest(archive) != SHA256:
        raise RuntimeError("pinned archive hash mismatch")
    checked = 0
    source_headers = {}
    with tarfile.open(archive) as contents:
        if not source.exists():
            contents.extractall(ROOT, filter="data")
        owned_directory(source)
        for member in contents.getmembers():
            if member.isfile():
                candidate = ROOT / member.name
                if not stat.S_ISREG(candidate.lstat().st_mode):
                    raise RuntimeError("source file was replaced")
                expected = hashlib.sha256(contents.extractfile(member).read()).hexdigest()
                if digest(candidate) != expected:
                    raise RuntimeError("pinned source differs: " + member.name)
                if candidate.suffix == ".h":
                    source_headers[str(candidate.relative_to(source))] = expected
                checked += 1
    # Never reuse objects from another experiment, even after source restoration.
    build = ROOT / ("e2fsprogs-build-" + str(uuid.uuid4()))
    build.mkdir(mode=0o700)
    environment = {"PATH": "/usr/bin:/bin", "CC": "/usr/bin/clang", "CFLAGS": "-O2",
                   "LC_ALL": "C"}
    commands = [["../" + source.name + "/configure", "--disable-nls",
                 "--disable-elf-shlibs", "--disable-fsck", "--disable-fuse2fs",
                 "--prefix=/unused-terndrive-research-prefix"],
                ["/usr/bin/make", "MAKE=/usr/bin/make", "-j8"]]
    for name, command in zip(("configure-qualified.log", "build-qualified.log"), commands):
        with (build / name).open("w") as log:
            subprocess.run(command, cwd=build, env=environment, stdout=log,
                           stderr=subprocess.STDOUT, check=True)
    artifacts = ["misc/mke2fs", "misc/dumpe2fs", "debugfs/debugfs",
                 "lib/libext2fs.a", "lib/libcom_err.a", "misc/mke2fs.conf"]
    record = {"sourceURL": url, "commit": COMMIT, "archiveSHA256": SHA256,
              "verifiedSourceFiles": checked, "commands": commands,
              "environment": environment, "installed": False,
              "artifacts": {item: digest(build / item) for item in artifacts},
              "sourceHeaders": source_headers,
              "generatedHeaders": {str(item.relative_to(build)): digest(item)
                                   for item in sorted((build / "lib").rglob("*.h"))}}
    (build / "build-record.json").write_text(json.dumps(record, indent=2) + "\n")
    selector = {"buildDirectory": build.name,
                "buildRecordSHA256": digest(build / "build-record.json")}
    (ROOT / "current-owned-file-build.json").write_text(json.dumps(selector, indent=2) + "\n")
    print(json.dumps({"buildRecord": str(build / "build-record.json"),
                      "verifiedSourceFiles": checked, "installed": False}))


if __name__ == "__main__":
    main()
