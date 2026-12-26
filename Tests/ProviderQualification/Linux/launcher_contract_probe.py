#!/usr/bin/env python3
"""Ordinary-user pure launcher checks. No mounts, installs, root or disk devices."""
import hashlib
import json
import os
from pathlib import Path
import random
import socket
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[3]
SOURCE = ROOT / "LocalSetup/Linux/Launcher/linux-worker-launcher.c"
HEADER = SOURCE.with_name("linux-launch-contract.h")
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}
TOKEN = "0123456789abcdef0123456789abcdef"


def expected(args):
    if len(args) != 5 or args[0] != "mount-readonly" or args[1] not in ("ext", "btrfs"):
        return None
    if any(not value or len(value) > 10 or not value.isascii() or not value.isdecimal()
           for value in args[2:4]):
        return None
    uid, gid = map(int, args[2:4])
    if not 0 < uid < 4294967295 or not 0 <= gid < 4294967295:
        return None
    if len(args[4]) != 32 or any(c not in "0123456789abcdef" for c in args[4]):
        return None
    return f"{args[1]} {uid} {gid} {args[4]}\n"


def main():
    if os.getuid() == 0 or os.geteuid() == 0:
        raise SystemExit("Use ordinary-user pure fixtures only")
    base = ROOT / ".build/linux-launcher"
    base.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix="pure-", dir=base))
    launcher, probe, cleanup = (output / name for name in ("linux-worker-launcher", "contract-probe", "cleanup-probe"))
    flags = ["-std=c17", "-Wall", "-Wextra", "-Werror", "-Wconversion", "-Wformat=2",
             "-Wshadow", "-Wstrict-prototypes", "-fstack-protector-strong", "-mmacosx-version-min=27.0"]
    for source, target in [(SOURCE, launcher), (Path(__file__).with_suffix(".c"), probe),
                           (Path(__file__).with_name("launcher_cleanup_probe.c"), cleanup)]:
        subprocess.run(["/usr/bin/clang", *flags, str(source), "-o", str(target)], env=ENV, check=True)
    cases = []
    baseline = ["mount-readonly", "ext", "501", "20", TOKEN]
    fields = [
        ["mount-readonly", "mount-kernel", "mount-write", "", "--self-check", "mount-readonly --rw"],
        ["ext", "btrfs", "ext4", "ntfs", "../ext", "EXT", "ext,--rw", ""],
        ["501", "1", "0", "0000", "0000000501", "4294967294", "4294967295", "4294967296",
         "9999999999", "00000000501", "-1", "+1", " 501", "501\n", "0x1", "１", ""],
        ["20", "0", "0000000020", "4294967294", "4294967295", "-1", "20,allow_other", "", "２０"],
        [TOKEN, "a" * 32, "0" * 32, "f" * 32, "A" * 32, "g" * 32, "a" * 31, "a" * 33,
         "../" + "a" * 29, "/" + "a" * 31, "a" * 31 + "\n", "á" * 32, ""],
    ]
    for index, values in enumerate(fields):
        for value in values:
            item = baseline.copy()
            item[index] = value
            cases.append(item)
    cases.extend([[], baseline[:-1], baseline + ["ro"], baseline + ["/tmp/mount"]])
    generator = random.Random(20260927)
    alphabet = "0123456789abcdefABCDEF/.,+-_ \t\n"
    for _ in range(512):
        item = baseline.copy()
        index = generator.randrange(5)
        item[index] = "".join(generator.choice(alphabet) for _ in range(generator.randrange(45)))
        cases.append(item)
    for args in cases:
        result = subprocess.run([str(probe), *args], env=ENV, capture_output=True, text=True, check=False)
        wanted = expected(args)
        if result.returncode != (0 if wanted is not None else 2) or result.stdout != (wanted or ""):
            raise RuntimeError(f"Contract mismatch: {args!r}, {result.returncode}, {result.stdout!r}")
    synthetic = subprocess.run([str(probe), "--synthetic-descriptors"], env=ENV, capture_output=True, text=True, check=True)
    cleanup_result = subprocess.run([str(cleanup)], env=ENV, capture_output=True, text=True, check=True)

    # File/socket/pipe objects belong entirely to this ordinary-user fixture.
    # The probe inspects an explicitly inherited test FD; no /dev path is opened.
    descriptor_checks = 0
    def rejected_descriptor(fd):
        nonlocal descriptor_checks
        result = subprocess.run([str(probe), "--inspect-fd", str(fd)], env=ENV, pass_fds=(fd,),
                                capture_output=True, check=False)
        if result.returncode != 2:
            raise RuntimeError(f"Non-device descriptor admitted: {result.returncode}")
        descriptor_checks += 1

    with tempfile.TemporaryFile(dir=output) as owned:
        rejected_descriptor(owned.fileno())
    regular = output / "owned-ordinary-file"
    regular.write_bytes(b"pure launcher fixture\n")
    with regular.open("rb") as owned:
        rejected_descriptor(owned.fileno())
    regular.unlink()
    pipe = os.pipe()
    try:
        for fd in pipe:
            rejected_descriptor(fd)
    finally:
        for fd in pipe:
            os.close(fd)
    left, right = socket.socketpair()
    try:
        rejected_descriptor(left.fileno())
    finally:
        left.close()
        right.close()
    directory = os.open(output, os.O_RDONLY | os.O_DIRECTORY)
    try:
        rejected_descriptor(directory)
    finally:
        os.close(directory)
    # A valid request in the production binary still requires real+effective root.
    refused = subprocess.run([str(launcher), *baseline], env=ENV, capture_output=True, text=True, check=False)
    if refused.returncode != 1 or "requires authenticated root-helper launch" not in refused.stderr:
        raise RuntimeError("Ordinary-user production launch was not refused")
    selfcheck = subprocess.run([str(launcher), "--self-check"], env=ENV, capture_output=True, text=True, check=True)
    dependencies = subprocess.run(["/usr/bin/otool", "-L", str(launcher)], env=ENV, capture_output=True, text=True, check=True).stdout
    record = {
        "status": "passed-pure-launcher-contract",
        "argumentCases": len(cases), "syntheticDescriptorCases": int(synthetic.stdout),
        "actualNonDeviceDescriptorRefusals": descriptor_checks,
        "cleanupCases": int(cleanup_result.stdout), "ordinaryUserRootLaunchRefused": True,
        "selfCheck": selfcheck.stdout.strip(), "rootExecuted": False, "mediaAccess": False,
        "mountAttempted": False, "installed": False,
        "launcherUnsignedSHA256": hashlib.sha256(launcher.read_bytes()).hexdigest(),
        "launcherSourceSHA256": hashlib.sha256(SOURCE.read_bytes()).hexdigest(),
        "contractHeaderSHA256": hashlib.sha256(HEADER.read_bytes()).hexdigest(),
        "dependencies": dependencies, "compileFlags": flags,
    }
    result_path = output / "result.json"
    result_path.write_text(json.dumps(record, indent=2) + "\n")
    print(json.dumps({**record, "resultPath": str(result_path)}, indent=2))


if __name__ == "__main__":
    main()
