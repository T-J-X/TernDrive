#!/usr/bin/env python3
"""Pure launcher-label fixtures; compiles a test-only validator and touches no media."""
import hashlib
import json
import os
from pathlib import Path
import random
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[3]
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}
PREFIX = ("rw,norecover,no_def_opts,no_detach,windows_names,nosuid,nodev,noexec,uid=501,gid=20,"
          "fmask=0177,dmask=0077,usermapping=/dev/null,local,native_xattr,"
          "streams_interface=openxattr,"
          "volicon=/Library/Application Support/TernDrive/TernDrive.app/Contents/Resources/NTFS.icns,volname=")


def valid(raw):
    try:
        value = raw.decode("utf-8", errors="strict")
    except UnicodeError:
        return False
    return (bool(value) and len(raw) <= 128 and len(value.encode("utf-16-le")) <= 64
            and all(ord(c) >= 32 and not 127 <= ord(c) <= 159 and c not in '\\/:*?"<>|,' for c in value))


def main():
    if os.geteuid() == 0:
        raise SystemExit("Run ordinary-user pure fixtures only")
    scratch = ROOT / ".build/provider-transfer"
    scratch.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix="launcher-label-", dir=scratch))
    probe = output / "label-probe"
    launcher = output / "ntfs-worker-launcher"
    flags = ["-std=c17", "-Wall", "-Wextra", "-Werror", "-Wconversion", "-Wformat=2",
             "-mmacosx-version-min=27.0"]
    for source, target in [(Path(__file__).with_suffix(".c"), probe),
                           (ROOT / "LocalSetup/NTFS/Launcher/ntfs-worker-launcher.c", launcher)]:
        subprocess.run(["/usr/bin/clang", *flags, str(source), "-o", str(target)], env=ENV, check=True)
    accepted = ["TernDrive", "MEDIA BACKUP", "Café", "資料", "Photos 🦆", "--allow_other",
                "name=value", "$(whoami)", "`whoami`", "a" * 32, "🦆" * 16, "e\u0301" * 16, "資料" * 16]
    refused = ["", "Data,allow_other", "Data,volname=Other", "../Data", "a" * 33, "🦆" * 17,
               "e\u0301" * 17, *[f"A{c}B" for c in '\\/:*?"<>|,\n\r\t\x7f\x85\x9f']]
    cases = [v.encode() for v in accepted + refused]
    cases += [b"\xc0\xaf", b"\xc1\x9c", b"\xed\xa0\x80", b"\xf4\x90\x80\x80",
              b"\xf5\x80\x80\x80", b"\xe0\x80\xaf", b"\xf0\x80\x80\xaf", b"\xe2\x82", b"\x80"]
    generator = random.Random(20260926)
    cases += [bytes(generator.randint(1, 255) for _ in range(generator.randint(0, 140))) for _ in range(512)]
    for raw in cases:
        result = subprocess.run([os.fsencode(probe), raw], env=ENV, capture_output=True)
        expected = valid(raw)
        if result.returncode != (0 if expected else 2):
            raise RuntimeError(f"Validator mismatch for {raw!r}: exit {result.returncode}")
        if expected and result.stdout != PREFIX.encode() + raw + b"\n":
            raise RuntimeError(f"Option string altered or injected for {raw!r}")
    record = {"status": "passed-pure-label-boundary", "caseCount": len(cases),
              "mediaAccess": False, "launcherUnsignedSHA256": hashlib.sha256(launcher.read_bytes()).hexdigest(),
              "launcherSourceSHA256": hashlib.sha256((ROOT / "LocalSetup/NTFS/Launcher/ntfs-worker-launcher.c").read_bytes()).hexdigest(),
              "labelHeaderSHA256": hashlib.sha256((ROOT / "LocalSetup/NTFS/Launcher/ntfs-mount-label.h").read_bytes()).hexdigest()}
    (output / "result.json").write_text(json.dumps(record, indent=2) + "\n")
    print(json.dumps({**record, "resultPath": str(output / "result.json")}, indent=2))


if __name__ == "__main__":
    main()
