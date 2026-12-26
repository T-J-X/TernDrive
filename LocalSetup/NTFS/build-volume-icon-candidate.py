#!/usr/bin/env python3
"""Build a new user-only Darwin volicon candidate; never replace or install a payload."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SETUP = ROOT / "LocalSetup/NTFS"
WORK = SETUP / ".work"
ARCHIVE = WORK / "ntfs-3g_ntfsprogs-2026.9.18.tgz"
ARCHIVE_SHA = "bcf3cf301a79e42d330128ffb52d4cf615bd1d30c10a92d9d8d14f2bb4fcd9bf"
FROZEN = ROOT / ".local/NTFS/protected-payload-local7"
FROZEN_HASHES = {
    "bin/ntfs-3g": "a6c181a5ac1ed01127d86438d87bc2ccbd1c84ed9d082818a95b477fdcfaf631",
    "sbin/mkntfs": "cc0c9430be4116a62d460bbc7bbc21f85089cfe3534b7a1b5decda947858cb93",
    "bin/ntfsinfo": "5a4475866fcd9c6d3f6893271aff69e6595934069c12e2e80362f887c092d847",
    "lib/libfuse.2.dylib": "e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655",
}
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-volume-icon-candidate", action="store_true", required=True)
    parser.parse_args()
    if not os.getuid() or os.getuid() != os.geteuid():
        raise SystemExit("Ordinary-user build required")
    if sha(ARCHIVE) != ARCHIVE_SHA:
        raise SystemExit("Pinned upstream source archive differs")
    for name, expected in FROZEN_HASHES.items():
        path = FROZEN / name
        mode = path.stat(follow_symlinks=False)
        if path.resolve() != path or not stat.S_ISREG(mode.st_mode) or sha(path) != expected:
            raise SystemExit("Frozen predecessor differs")
    scratch = ROOT / ".build/volume-icon-candidate"
    scratch.mkdir(parents=True, exist_ok=True)
    if scratch.resolve() != scratch or scratch.stat().st_uid != os.getuid():
        raise SystemExit("Unexpected candidate scratch ancestry")
    candidate = Path(tempfile.mkdtemp(prefix="candidate-", dir=scratch))
    patch_hashes = {name: sha(SETUP / (name + ".patch")) for name in ["descriptor-operand", "volume-icon-option"]}
    with tarfile.open(ARCHIVE) as archive:
        for member in archive.getmembers():
            path = Path(member.name)
            if (path.is_absolute() or ".." in path.parts or path.parts[0] != "ntfs-3g-2026.9.18"
                    or not (member.isfile() or member.isdir())):
                raise SystemExit("Unexpected source archive entry")
        archive.extractall(candidate, filter="data")
    source = candidate / "ntfs-3g-2026.9.18"
    log_names = []

    def run(arguments, name, cwd=source, env=ENV):
        log_names.append(name)
        with (candidate / (name + ".log")).open("xb") as output:
            subprocess.run([str(value) for value in arguments], cwd=cwd, env=env,
                           stdout=output, stderr=subprocess.STDOUT, check=True)

    for name in ("descriptor-operand", "volume-icon-option"):
        run(["/usr/bin/patch", "--batch", "--forward", "--fuzz=0", "-p1", "-i", SETUP / (name + ".patch")], name)
    sdk = WORK / "macfuse-package/Core.pkg/Payload"
    alias = Path(tempfile.mkdtemp(prefix="terndrive-icon-sdk-", dir="/tmp")) / "sdk"
    alias.symlink_to(sdk, target_is_directory=True)
    pkgconf = alias.parent / "pkgconf"
    pkgconf.symlink_to(WORK / "pkgconf-3.0.7/pkgconf")
    env = dict(ENV, PKG_CONFIG=str(pkgconf),
               FUSE_MODULE_CFLAGS=f"-I{alias}/usr/local/include/fuse -D_FILE_OFFSET_BITS=64",
               FUSE_MODULE_LIBS=f"-L{alias}/usr/local/lib -lfuse -pthread")
    configuration = ["./configure", "--with-fuse=external", "--disable-shared", "--disable-plugins",
                     "--disable-ldconfig", "--without-uuid", "--without-hd"]
    run(configuration, "configure", env=env)
    run(["/usr/bin/make", "-j4", "MAKE=/usr/bin/make"], "make", env=env)
    payload = candidate / "payload"
    (payload / "bin").mkdir(parents=True)
    (payload / "lib").mkdir()
    worker = payload / "bin/ntfs-3g"
    shutil.copy2(source / "src/ntfs-3g", worker)
    library = payload / "lib/libfuse.2.dylib"
    shutil.copy2(FROZEN / "lib/libfuse.2.dylib", library)
    run(["/usr/bin/install_name_tool", "-change", "/usr/local/lib/libfuse.2.dylib",
         "@loader_path/../lib/libfuse.2.dylib", worker], "relocate-worker")
    run(["/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", worker], "adhoc-sign-fixture-worker")
    run(["/usr/bin/codesign", "--verify", "--strict", worker], "verify-fixture-worker")
    run([worker, "--version"], "worker-version")
    test = candidate / "volume-icon-option-test"
    run(["/usr/bin/xcrun", "clang", "-std=c17", "-Wall", "-Wextra", "-Werror",
         "-I" + str(source / "src"), "-I" + str(alias / "usr/local/include/fuse"),
         ROOT / "Tests/ProviderQualification/NTFS/volume_icon_option_test.c", library,
         "-Wl,-rpath," + str(payload / "lib"), "-o", test], "compile-option-test")
    run([test], "option-test")
    record = {
        "builtAtUTC": datetime.now(timezone.utc).isoformat(), "status": "built-option-tests-passed-not-mount-qualified",
        "candidate": str(candidate), "sourceArchiveSHA256": ARCHIVE_SHA,
        "patchSHA256": patch_hashes,
        "worker": str(worker), "workerSHA256": sha(worker), "signing": "ad-hoc ordinary-user fixture only",
        "libfuseSHA256": sha(library), "predecessorArtifacts": FROZEN_HASHES, "configureArguments": configuration[1:],
        "workerDependencies": subprocess.check_output(["/usr/bin/otool", "-L", worker], env=ENV, text=True),
        "optionTest": (candidate / "option-test.log").read_text(),
        "installedArtifactsChanged": False, "physicalDeviceTouched": False,
    }
    for name, expected in FROZEN_HASHES.items():
        if sha(FROZEN / name) != expected:
            raise SystemExit("Frozen predecessor changed during candidate build")
    for name, expected in patch_hashes.items():
        if sha(SETUP / (name + ".patch")) != expected:
            raise SystemExit("Candidate source patch changed during build")
    (candidate / "build-result.json").write_text(json.dumps(record, indent=2) + "\n")
    (scratch / "latest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(json.dumps({"result": str(candidate / "build-result.json"), "workerSHA256": record["workerSHA256"]}))


if __name__ == "__main__":
    main()
