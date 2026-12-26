#!/usr/bin/env python3
"""Compile ad-hoc-signed no-op peers; prove exact cdhash checks in a user agent.

Never run as root. Creates one temporary launchd user service, then boots it out.
This proves NSXPC message checks only, not SMAppService or root installation.
"""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[2]


def run(args, *, check=True):
    return subprocess.run(args, check=check, capture_output=True, text=True, timeout=45)


def identity(binary, identifier):
    run(["/usr/bin/codesign", "--force", "--sign", "-", "--identifier", identifier, str(binary)])
    result = run(["/usr/bin/codesign", "-d", "--verbose=4", str(binary)])
    digest = re.search(r"^CDHash=(\w+)$", result.stderr, re.MULTILINE).group(1)
    return f'identifier "{identifier}" and cdhash H"{digest}"'


def main():
    if os.getuid() == 0:
        raise SystemExit("This test must run as an ordinary user.")
    base = ROOT / ".local" / "signing-probe"
    base.mkdir(parents=True, exist_ok=True, mode=0o700)
    evidence = {"scope": "unprivileged launchd XPC signing requirement probe", "cases": []}
    # launchd does not inherit the GUI's Documents-folder privacy grant.
    with tempfile.TemporaryDirectory(prefix="macntfs-signing-probe-") as tmp:
        directory = Path(tmp)
        original = directory / "probe"
        run(["/usr/bin/xcrun", "clang", "-fobjc-arc", "-framework", "Foundation", "-Wall", "-Wextra",
             str(Path(__file__).with_name("PeerProbe.m")), "-o", str(original)])
        peers = {}
        for name in ("server", "client", "wrong-client", "wrong-server", "altered-client", "altered-server"):
            path = directory / name
            shutil.copy2(original, path)
            identifier_name = name
            if name.startswith("altered-"):
                path.write_bytes(path.read_bytes().replace(b"authenticated reply", b"authenticated other"))
                identifier_name = name.removeprefix("altered-")
            peers[name] = (path, identity(path, "local.macntfs.signing-probe." + identifier_name))
        service = "local.macntfs.signing-probe." + uuid.uuid4().hex
        plist = directory / "service.plist"
        plist.write_bytes(plistlib.dumps({
            "Label": service,
            "ProgramArguments": [str(peers["server"][0]), "server", service, peers["client"][1]],
            "MachServices": {service: True},
            "RunAtLoad": True,
            "StandardErrorPath": str(directory / "server-error.log"),
        }))
        domain = f"gui/{os.getuid()}"
        run(["/bin/launchctl", "bootstrap", domain, str(plist)])
        try:
            for name, client, requirement, expected in (
                ("expected peers", "client", peers["server"][1], 0),
                ("wrong client identity", "wrong-client", peers["server"][1], 2),
                ("same client identifier with changed code", "altered-client", peers["server"][1], 2),
                ("wrong helper requirement", "client", peers["wrong-server"][1], 2),
                ("same helper identifier with changed code requirement", "client", peers["altered-server"][1], 2),
            ):
                result = run([str(peers[client][0]), "client", service, requirement], check=False)
                evidence["cases"].append({"case": name, "exit": result.returncode,
                    "expectedExit": expected, "passed": result.returncode == expected,
                    "stdout": result.stdout.strip(), "stderr": result.stderr[-2048:]})
            status = run(["/bin/launchctl", "print", f"{domain}/{service}"], check=False).stdout
            evidence["listenerRunning"] = "state = running" in status
            error_log = directory / "server-error.log"
            evidence["serverStderr"] = error_log.read_text()[-4096:] if error_log.exists() else ""
        finally:
            run(["/bin/launchctl", "bootout", f"{domain}/{service}"], check=False)
        evidence["sourceSHA256"] = hashlib.sha256(Path(__file__).with_name("PeerProbe.m").read_bytes()).hexdigest()
    evidence["passed"] = all(case["passed"] for case in evidence["cases"])
    (base / "latest.json").write_text(json.dumps(evidence, indent=2) + "\n")
    print(json.dumps(evidence, indent=2))
    raise SystemExit(0 if evidence["passed"] else 1)


if __name__ == "__main__":
    main()
