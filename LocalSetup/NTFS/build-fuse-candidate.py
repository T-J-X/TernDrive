#!/usr/bin/env python3
"""Build a user-only external-FUSE candidate against an extracted official SDK."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parent
REPOSITORY = ROOT.parents[1]
WORK = ROOT / ".work"
PACKAGE = REPOSITORY / ".local/NTFS/Install-macFUSE-5.4.0.pkg"
PACKAGE_SHA256 = "aff74591d86b2852ee98fb485a6fdc817459425d5efb00f3460fb771524c384b"
SOURCE_SHA256 = "bcf3cf301a79e42d330128ffb52d4cf615bd1d30c10a92d9d8d14f2bb4fcd9bf"
SOURCE_URL = "https://tuxera.com/opensource/ntfs-3g_ntfsprogs-2026.9.18.tgz"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-external-fuse-candidate", action="store_true", required=True)
    parser.parse_args()
    if os.geteuid() == 0:
        raise SystemExit("Refusing root: SDK extraction/build is user-only.")
    if not PACKAGE.is_file() or hashlib.sha256(PACKAGE.read_bytes()).hexdigest() != PACKAGE_SHA256:
        raise SystemExit("Missing exact verified official macFUSE installer; see LocalSetup/NTFS/README.md.")
    if not (WORK / "pkgconf-3.0.7/pkgconf").is_file():
        raise SystemExit("Run build-source-candidate.py first to create the local build tool.")
    if WORK.is_symlink():
        raise SystemExit("Refusing a symlink workspace.")
    subprocess.run(["/usr/sbin/pkgutil", "--check-signature", str(PACKAGE)], check=True)
    sdk_root = WORK / "macfuse-package"
    if not sdk_root.exists():
        subprocess.run(["/usr/sbin/pkgutil", "--expand-full", str(PACKAGE), str(sdk_root)], check=True)
    archive = WORK / "ntfs-3g_ntfsprogs-2026.9.18.tgz"
    if not archive.exists():
        with urllib.request.urlopen(SOURCE_URL, timeout=60) as response:
            data = response.read(20 * 1024 * 1024)
        if hashlib.sha256(data).hexdigest() != SOURCE_SHA256:
            raise SystemExit("Source archive hash mismatch.")
        with archive.open("xb") as output:
            output.write(data)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != SOURCE_SHA256:
        raise SystemExit("Cached source archive hash mismatch.")
    source = WORK / "ntfs-3g-2026.9.18"
    if not source.exists():
        with tarfile.open(archive) as tar:
            for member in tar.getmembers():
                path = Path(member.name)
                if path.is_absolute() or ".." in path.parts or path.parts[0] != source.name or not (member.isfile() or member.isdir()):
                    raise SystemExit("Unexpected source archive entry.")
            tar.extractall(WORK, filter="data")
    # Autotools cannot reliably carry a checkout containing spaces through all
    # compiler/linker variables. The private alias is a build convenience only.
    patch = ROOT / "descriptor-operand.patch"
    patch_command = ["/usr/bin/patch", "--batch", "--force", "--fuzz=0", "-p1", "-i", str(patch)]
    # Both files must be wholly patched or wholly pristine. A previous build with
    # only canonical FD preservation must not silently omit the Darwin block fix.
    installed = subprocess.run([*patch_command, "--dry-run", "--reverse"], cwd=source,
                               capture_output=True, text=True)
    if installed.returncode != 0:
        applicable = subprocess.run([*patch_command, "--dry-run", "--forward"], cwd=source,
                                    capture_output=True, text=True)
        if applicable.returncode != 0:
            raise SystemExit("Source has a partial or conflicting descriptor patch; use a fresh verified source extraction.")
        subprocess.run([*patch_command, "--forward"], cwd=source, check=True)
        subprocess.run([*patch_command, "--dry-run", "--reverse"], cwd=source, check=True)
    alias = Path(tempfile.mkdtemp(prefix="macntfs-fuse-sdk-", dir="/tmp")) / "sdk"
    alias.symlink_to(sdk_root / "Core.pkg/Payload", target_is_directory=True)
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp",
           "PKG_CONFIG": "../pkgconf-3.0.7/pkgconf",
           "FUSE_MODULE_CFLAGS": f"-I{alias}/usr/local/include/fuse -D_FILE_OFFSET_BITS=64",
           "FUSE_MODULE_LIBS": f"-L{alias}/usr/local/lib -lfuse -pthread"}
    args = ["./configure", "--with-fuse=external", "--disable-shared", "--disable-plugins",
            "--disable-ldconfig", "--without-uuid", "--without-hd"]
    for command, name in [(args, "fuse-configure.log"),
                          (["/usr/bin/make", "-j4", "MAKE=/usr/bin/make"], "fuse-make.log")]:
        with (WORK / name).open("wb") as log:
            subprocess.run(command, cwd=source, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    worker = source / "src/ntfs-3g"
    # This launch prints version only as the signed-in user. It neither registers
    # extracted components nor grants these paths privileged execution trust.
    version_env = dict(env, DYLD_LIBRARY_PATH=str(alias / "usr/local/lib"),
                       DYLD_FRAMEWORK_PATH=str(alias / "Library/Filesystems/macfuse.fs/Contents/Frameworks"))
    version = subprocess.run([str(worker), "--version"], env=version_env, capture_output=True, text=True, check=True)
    result = {"status": "built-not-mount-qualified", "sourceVersion": "2026.9.18",
              "sourceSHA256": SOURCE_SHA256, "bridgeVersion": "5.4.0", "backendToQualify": "fskit",
              "packageSHA256": PACKAGE_SHA256, "configureArguments": args[1:],
              "descriptorOperandPatchSHA256": hashlib.sha256(patch.read_bytes()).hexdigest(),
              "workerSHA256": hashlib.sha256(worker.read_bytes()).hexdigest(),
              "versionOutput": version.stdout + version.stderr,
              "dependencies": subprocess.check_output(["/usr/bin/otool", "-L", str(worker)], text=True)}
    (WORK / "fuse-build-result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
