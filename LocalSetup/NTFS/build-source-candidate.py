#!/usr/bin/env python3
"""Build an unprivileged ntfsprogs experiment; never install or enable a provider."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tarfile
import urllib.request

ROOT = Path(__file__).resolve().parent
WORK = ROOT / ".work"
SOURCES = (
    ("ntfs-3g_ntfsprogs-2026.7.7.tgz", "https://tuxera.com/opensource/ntfs-3g_ntfsprogs-2026.7.7.tgz",
     "d67b769025d32860549d35c2147e45024d172f81c540d750390ce3602c059dab", "ntfs-3g-2026.7.7"),
    ("pkgconf-3.0.7.tar.xz", "https://distfiles.ariadne.space/pkgconf/pkgconf-3.0.7.tar.xz",
     "c926ff491cbd9a331a589160811bd97ab1749b4d5198a519338f2cdfabe6940a", "pkgconf-3.0.7"),
)
CONFIGURE = ["--disable-ntfs-3g", "--disable-shared", "--disable-nfconv", "--disable-plugins",
             "--disable-ldconfig", "--without-uuid", "--without-hd"]


def run(argv, cwd, log, env):
    with (WORK / log).open("wb") as output:
        subprocess.run(argv, cwd=cwd, env=env, stdout=output, stderr=subprocess.STDOUT, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-source-candidate", action="store_true", required=True)
    parser.parse_args()
    if os.geteuid() == 0:
        raise SystemExit("Refusing root: this experiment builds only as the signed-in user.")
    if WORK.is_symlink():
        raise SystemExit("Refusing a symlink workspace.")
    WORK.mkdir(mode=0o700, exist_ok=True)
    for name, url, digest, directory in SOURCES:
        archive = WORK / name
        if archive.is_symlink():
            raise SystemExit("Refusing a symlink archive.")
        if not archive.exists():
            with urllib.request.urlopen(url, timeout=60) as response:
                data = response.read(20 * 1024 * 1024)
            if hashlib.sha256(data).hexdigest() != digest:
                raise SystemExit("Source archive hash mismatch.")
            with archive.open("xb") as output:
                output.write(data)
        if hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
            raise SystemExit("Cached source archive hash mismatch.")
        destination = WORK / directory
        if destination.is_symlink():
            raise SystemExit("Refusing a symlink source directory.")
        if not destination.exists():
            with tarfile.open(archive) as source:
                # Source archives contain only regular files/directories; do not
                # permit archive names or links to escape the private build tree.
                for member in source.getmembers():
                    path = Path(member.name)
                    if path.is_absolute() or ".." in path.parts or path.parts[0] != directory:
                        raise SystemExit("Unsafe source archive path.")
                    if not (member.isfile() or member.isdir()):
                        raise SystemExit("Source archive contains an unexpected link or device.")
                source.extractall(WORK, filter="data")
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}
    run(["./configure", "--disable-shared"], WORK / "pkgconf-3.0.7", "pkgconf-configure.log", env)
    run(["/usr/bin/make", "-j4", "MAKE=/usr/bin/make"], WORK / "pkgconf-3.0.7", "pkgconf-make.log", env)
    # Autoconf word-splits PKG_CONFIG, so use a relative path for this checkout's spaces.
    env["PKG_CONFIG"] = "../pkgconf-3.0.7/pkgconf"
    run(["./configure", *CONFIGURE], WORK / "ntfs-3g-2026.7.7", "configure.log", env)
    run(["/usr/bin/make", "-j4", "MAKE=/usr/bin/make"], WORK / "ntfs-3g-2026.7.7", "make.log", env)
    tools = WORK / "ntfs-3g-2026.7.7" / "ntfsprogs"
    record = {"status": "unprivileged-formatter-experiment-only", "configureArguments": CONFIGURE,
              "sourceSHA256": SOURCES[0][2], "binaries": {}}
    for tool in ("mkntfs", "ntfslabel", "ntfscp", "ntfscat"):
        path = tools / tool
        record["binaries"][tool] = {"sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
                                    "dependencies": subprocess.check_output(["/usr/bin/otool", "-L", str(path)], text=True)}
    (WORK / "build-result.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f"Built user-owned tools. No installation or writable-mount qualification: {WORK / 'build-result.json'}")


if __name__ == "__main__":
    main()
