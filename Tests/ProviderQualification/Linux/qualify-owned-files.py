#!/usr/bin/env python3
"""Opt-in ext2/3/4 owned regular-file proof. Never attaches or mounts media."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import struct
import subprocess
import uuid


COMMIT = "7ee1d505ef3b37831215f490411f346fe57e9053"
ARCHIVE_SHA256 = "b29a35af359c2e1122cb298206cb64673e222a2028d1087a9b02fd4df04e4786"
REPOSITORY = Path(__file__).resolve().parents[3]
ROOT = REPOSITORY / ".local/LinuxProviders"
SOURCE = ROOT / ("e2fsprogs-" + COMMIT)


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def run(args, **kwargs):
    return subprocess.run([str(item) for item in args], check=True,
                          capture_output=True, **kwargs)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-files", action="store_true")
    args = parser.parse_args()
    if not args.run_owned_files:
        parser.error("explicit --run-owned-files is required")
    if os.getuid() == 0 or os.getuid() != os.geteuid():
        raise RuntimeError("must run as the ordinary user")
    selector = json.loads((ROOT / "current-owned-file-build.json").read_text())
    if not re.fullmatch(r"e2fsprogs-build-[a-f0-9-]{36}", selector["buildDirectory"]):
        raise RuntimeError("invalid research build selector")
    BUILD = ROOT / selector["buildDirectory"]
    for directory in (ROOT, SOURCE, BUILD):
        metadata = directory.lstat()
        if not stat.S_ISDIR(metadata.st_mode) or metadata.st_uid != os.getuid():
            raise RuntimeError("expected owned non-symlink research directory")
    archive = ROOT / ("e2fsprogs-" + COMMIT + ".tar.gz")
    if digest(archive) != ARCHIVE_SHA256:
        raise RuntimeError("pinned source archive hash mismatch")
    if digest(BUILD / "build-record.json") != selector["buildRecordSHA256"]:
        raise RuntimeError("research build record changed")
    build_record = json.loads((BUILD / "build-record.json").read_text())
    if build_record["archiveSHA256"] != ARCHIVE_SHA256:
        raise RuntimeError("build record source mismatch")
    for name, expected_hash in build_record["artifacts"].items():
        if digest(BUILD / name) != expected_hash:
            raise RuntimeError("research build artifact changed: " + name)
    for base, category in ((SOURCE, "sourceHeaders"), (BUILD, "generatedHeaders")):
        header_root = base if category == "sourceHeaders" else base / "lib"
        actual_headers = {str(item.relative_to(base)) for item in header_root.rglob("*.h")}
        if actual_headers != set(build_record[category]):
            raise RuntimeError("research header set changed: " + category)
        for name, expected_hash in build_record[category].items():
            if digest(base / name) != expected_hash:
                raise RuntimeError("research header changed: " + name)

    case_root = ROOT / ("owned-files-" + str(uuid.uuid4()))
    case_root.mkdir(mode=0o700)
    (case_root / "seed").mkdir(mode=0o700)
    payload = bytes(range(256)) * 8193
    (case_root / "seed/payload.bin").write_bytes(payload)
    probe = case_root / "readonly-ext-probe"
    environment = {"PATH": "/usr/bin:/bin", "LC_ALL": "C",
                   "MKE2FS_CONFIG": str(BUILD / "misc/mke2fs.conf")}
    command = ["/usr/bin/clang", "-O2", "-Wall", "-Wextra", "-Werror",
               "-I" + str(BUILD / "lib"), "-I" + str(SOURCE / "lib"),
               Path(__file__).with_name("readonly-ext-probe.c"),
               BUILD / "lib/libext2fs.a", BUILD / "lib/libcom_err.a", "-lpthread",
               "-o", probe]
    run(command, env=environment)
    images = {}
    cases = []

    def check(name, image, expected_reason=None, writable=False):
        before = digest(image)
        descriptor = os.open(image, (os.O_RDWR if writable else os.O_RDONLY) |
                             os.O_NOFOLLOW)
        try:
            metadata = os.fstat(descriptor)
            if not stat.S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid():
                raise RuntimeError("fixture identity changed")
            result = subprocess.run([str(probe), str(descriptor)],
                                    pass_fds=(descriptor,), capture_output=True,
                                    timeout=30, env=environment)
        finally:
            os.close(descriptor)
        after = digest(image)
        observation = json.loads(result.stderr)
        accepted = expected_reason is None
        passed = (before == after and observation["accepted"] == accepted and
                  result.returncode == (0 if accepted else 2))
        if accepted:
            passed = passed and result.stdout == payload
        else:
            passed = passed and observation["reason"] == expected_reason
        case = {"name": name, "passed": passed, "observation": observation,
                "imageSHA256Before": before, "imageSHA256After": after,
                "payloadSHA256": hashlib.sha256(result.stdout).hexdigest()
                if accepted else None}
        cases.append(case)
        (case_root / "results.json").write_text(json.dumps(cases, indent=2) + "\n")
        if not passed:
            raise RuntimeError("case failed: " + name)

    for filesystem in ("ext2", "ext3", "ext4"):
        image = case_root / (filesystem + ".img")
        with image.open("xb") as stream:
            stream.truncate(128 * 1024 * 1024)
        result = run([BUILD / "misc/mke2fs", "-t", filesystem, "-b", "4096",
                      "-E", "lazy_itable_init=0,lazy_journal_init=0,nodiscard",
                      "-d", case_root / "seed", image], env=environment)
        (case_root / (filesystem + "-format.log")).write_bytes(result.stdout + result.stderr)
        result = run([BUILD / "misc/dumpe2fs", "-h", image], env=environment)
        (case_root / (filesystem + "-superblock.log")).write_bytes(result.stdout + result.stderr)
        images[filesystem] = image
        check(filesystem + "-clean", image)

    # Controlled mutations of independently copied, disposable regular files.
    # ext2 has no metadata checksums, allowing the admission gates to be isolated.
    mutations = [
        ("unclean", 58, "H", 0, "unclean-recovery-or-orphan-state"),
        ("error-state", 58, "H", 3, "unclean-recovery-or-orphan-state"),
        ("needs-recovery", 96, "I", 6, "unclean-recovery-or-orphan-state"),
        ("last-orphan", 232, "I", 12, "unclean-recovery-or-orphan-state"),
        ("external-journal", 228, "I", 1, "external-journal"),
        ("encryption", 96, "I", 0x10002, "feature-outside-fixture-allowlist"),
        ("mmp", 96, "I", 0x102, "feature-outside-fixture-allowlist"),
        ("unknown-incompat", 96, "I", 0x80000002, "library-open-refused"),
        ("unknown-ro-compat", 100, "I", 0x80000003, "feature-outside-fixture-allowlist"),
    ]
    for name, offset, kind, value, reason in mutations:
        image = case_root / (name + ".img")
        shutil.copyfile(images["ext2"], image)
        with image.open("r+b") as stream:
            stream.seek(1024 + offset)
            stream.write(struct.pack("<" + kind, value))
        check(name, image, reason)

    corrupt = case_root / "ext4-bad-superblock-checksum.img"
    shutil.copyfile(images["ext4"], corrupt)
    with corrupt.open("r+b") as stream:
        stream.seek(1024 + 120)  # Label byte, leaving geometry/features unchanged.
        original = stream.read(1)
        stream.seek(-1, os.SEEK_CUR)
        stream.write(bytes([original[0] ^ 1]))
    check("ext4-bad-superblock-checksum", corrupt, "library-open-refused")
    check("reject-writable-inherited-fd", images["ext4"],
          "owned-readonly-regular-file-required", writable=True)
    report = {"status": "PASS", "scope": "owned-file-format-and-readonly-library-subset",
              "sourceCommit": COMMIT, "archiveSHA256": ARCHIVE_SHA256,
              "buildDirectory": BUILD.name,
              "buildRecordSHA256": digest(BUILD / "build-record.json"),
              "probeSourceSHA256": digest(Path(__file__).with_name("readonly-ext-probe.c")),
              "harnessSHA256": digest(Path(__file__)),
              "probeSHA256": digest(probe), "mke2fsSHA256": digest(BUILD / "misc/mke2fs"),
              "host": run(["/usr/bin/sw_vers"]).stdout.decode(),
              "uid": os.getuid(), "physicalDeviceTouched": False,
              "attachedImage": False, "mountedFilesystem": False,
              "payloadSHA256": hashlib.sha256(payload).hexdigest(), "cases": cases}
    (case_root / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({"report": str(case_root / "report.json"), "passed": len(cases)}))


if __name__ == "__main__":
    main()
