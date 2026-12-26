#!/usr/bin/env python3
"""Opt-in read-only Finder Service fixture. No arbitrary path/device inputs or GUI actions.

Creates one private HFS+ image, captures identity/evidence, and normally detaches
only that association. Finder menu invocation and app lifecycle are separate
operator-controlled steps described in README.md. Never sends a format request.
"""

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import uuid


ROOT = Path(__file__).resolve().parents[3]
SCRATCH = ROOT / ".build/finder-service-qualification"
APP = Path("/Library/Application Support/TernDrive/TernDrive.app")
EXECUTABLE = APP / "Contents/MacOS/TernDrive"
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"}
SIZE = 64 * 1024 * 1024
MAX_OUTPUT = 16 * 1024 * 1024


class Refusal(RuntimeError):
    pass


def now():
    return datetime.now(timezone.utc).isoformat()


def run(arguments, *, plist=False):
    result = subprocess.run([str(value) for value in arguments], stdin=subprocess.DEVNULL,
                            capture_output=True, env=ENV, check=False, start_new_session=True)
    if len(result.stdout) + len(result.stderr) > MAX_OUTPUT:
        raise Refusal("System diagnostic exceeds the output bound")
    if result.returncode:
        raise Refusal(f"{arguments[0]} {arguments[1]} failed: {result.stderr.decode(errors='replace')[-2000:]}")
    return plistlib.loads(result.stdout) if plist else result.stdout.decode()


def digest(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def write_record(directory, name, value):
    temporary = directory / ("record-" + uuid.uuid4().hex + ".pending")
    with temporary.open("x") as file:
        json.dump(value, file, indent=2, sort_keys=True)
        file.write("\n")
        file.flush()
        os.fsync(file.fileno())
    temporary.replace(directory / name)


def check_directory(path):
    info = path.lstat()
    if path.resolve() != path or not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise Refusal("Fixture directory must be private, owned, and free of symbolic links")


def check_file(path, expected=None):
    info = path.lstat()
    if (path.resolve() != path or not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
            or info.st_nlink != 1 or info.st_mode & 0o077):
        raise Refusal("Fixture file identity or protection changed")
    identity = {"device": info.st_dev, "inode": info.st_ino, "size": info.st_size}
    if expected is not None and identity != expected:
        raise Refusal("Fixture backing file was replaced or resized")
    return identity


def installed_app(expected_build):
    for path in [APP.parent, APP, APP / "Contents", APP / "Contents/MacOS", EXECUTABLE, APP / "Contents/Info.plist"]:
        info = path.lstat()
        if path.resolve() != path or info.st_uid != 0 or info.st_mode & 0o022:
            raise Refusal("Installed app is not the protected root-owned bundle")
    info = plistlib.loads((APP / "Contents/Info.plist").read_bytes())
    services = info.get("NSServices", [])
    if (info.get("CFBundleIdentifier") != "personal.macntfs.app" or str(info.get("CFBundleVersion")) != str(expected_build)
            or len(services) != 1 or services[0].get("NSMessage") != "reviewNTFSFormat"
            or services[0].get("NSMenuItem") != {"default": "Format as NTFS…"}
            or services[0].get("NSPortName") != "TernDrive"
            or services[0].get("NSRequiredContext") != {"NSApplicationIdentifier": "com.apple.finder"}
            or services[0].get("NSSendFileTypes") != ["public.volume"] or "NSSendTypes" in services[0]):
        raise Refusal("Installed version or volume-only Service specification differs")
    run(["/usr/bin/codesign", "--verify", "--strict", APP])
    processes = []
    for row in run(["/bin/ps", "-axo", "pid=,comm="]).splitlines():
        parts = row.strip().split(maxsplit=1)
        if len(parts) == 2 and Path(parts[1]).name == "TernDrive":
            processes.append({"pid": int(parts[0]), "executable": parts[1], "protectedPath": parts[1] == str(EXECUTABLE)})
    return {"bundle": str(APP), "build": str(expected_build), "executableSHA256": digest(EXECUTABLE),
            "infoPlistSHA256": digest(APP / "Contents/Info.plist"), "processes": processes}


def association(image):
    entries = run(["/usr/bin/hdiutil", "info", "-plist"], plist=True).get("images", [])
    matches = [entry for entry in entries if entry.get("image-path") == str(image)]
    if len(matches) > 1:
        raise Refusal("Multiple associations for the fixture image")
    if not matches:
        return None
    value = matches[0]
    if value.get("owner-uid") != os.getuid() or value.get("writeable") is not False:
        raise Refusal("Fixture image must be attached read-only by this user")
    return value


def media_identity(whole):
    records = []

    def visit(node):
        if node.get("BSD Name") == whole.removeprefix("/dev/"):
            records.append(node)
        for child in node.get("IORegistryEntryChildren", []):
            visit(child)

    for root in run(["/usr/sbin/ioreg", "-r", "-c", "IOMedia", "-a"], plist=True):
        visit(root)
    if len(records) != 1 or records[0].get("Whole") is not True or not records[0].get("IORegistryEntryID"):
        raise Refusal("Fixture whole-media registry identity is missing or ambiguous")
    info = run(["/usr/sbin/diskutil", "info", "-plist", whole], plist=True)
    if info.get("VirtualOrPhysical") != "Virtual" or info.get("BusProtocol") != "Disk Image" or info.get("TotalSize") != SIZE:
        raise Refusal("Fixture is not the expected 64 MiB virtual Disk Image")
    return records[0]["IORegistryEntryID"]


def observe(directory, state):
    image = directory / "owned.dmg"
    check_file(image, state["imageIdentity"])
    if run(["/usr/sbin/sysctl", "-n", "kern.boottime"]).strip() != state["boot"]:
        raise Refusal("Host rebooted; recorded attachment locators must not be reused")
    current = association(image)
    if current is None:
        raise Refusal("Owned image is not attached")
    entities = current.get("system-entities", [])
    wholes = [entry["dev-entry"] for entry in entities if re.fullmatch(r"/dev/disk[0-9]+", entry.get("dev-entry", ""))]
    mounted = [entry for entry in entities if entry.get("mount-point")]
    if len(wholes) != 1 or len(mounted) != 1 or mounted[0].get("mount-point") != "/Volumes/" + state["label"]:
        raise Refusal("Owned image topology or exact mount root differs")
    whole = wholes[0]
    volume = mounted[0].get("dev-entry", "")
    if not re.fullmatch(re.escape(whole) + r"s[0-9]+", volume):
        raise Refusal("Mounted volume is not an ordinary partition of the owned image")
    registry = media_identity(whole)
    probe = directory / "mount-snapshot"
    check_file(probe, state["probeIdentity"])
    if digest(probe) != state["probeSHA256"]:
        raise Refusal("Read-only mount observer bytes changed")
    mount = json.loads(run([probe, mounted[0]["mount-point"], volume]))
    result = {"whole": whole, "volume": volume, "registryID": registry, "mountPath": mounted[0]["mount-point"], **mount}
    if "attachment" in state and result != state["attachment"]:
        raise Refusal("Fixture attachment or filesystem identity changed")
    return result


def load_case(identifier):
    if str(uuid.UUID(identifier)) != identifier:
        raise Refusal("Only a canonical harness-generated case UUID is accepted")
    check_directory(SCRATCH)
    directory = SCRATCH / identifier
    check_directory(directory)
    state_path = directory / "state.json"
    check_file(state_path)
    if state_path.stat().st_size > 256 * 1024:
        raise Refusal("Fixture receipt exceeds the size bound")
    state = json.loads(state_path.read_text())
    if state.get("caseID") != identifier or state.get("userID") != os.getuid():
        raise Refusal("Fixture receipt ownership or identifier differs")
    return directory, state


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phase", choices=["create", "snapshot", "cleanup"])
    parser.add_argument("--run-owned-finder-service-fixture", action="store_true", required=True)
    parser.add_argument("--case")
    parser.add_argument("--expected-build", type=int, default=7)
    args = parser.parse_args()
    if os.getuid() == 0 or os.getuid() != os.geteuid() or os.getgid() != os.getegid() or os.uname().sysname != "Darwin":
        raise Refusal("Matching ordinary-user credentials on macOS are required")
    os.umask(0o077)
    if args.phase == "create":
        if args.case is not None:
            raise Refusal("Create accepts no caller-selected case or target")
        app = installed_app(args.expected_build)
        if any(not process["protectedPath"] for process in app["processes"]):
            raise Refusal("A development/fixture TernDrive app is still running")
        SCRATCH.mkdir(parents=True, mode=0o700, exist_ok=True)
        check_directory(SCRATCH)
        identifier = str(uuid.uuid4())
        directory = SCRATCH / identifier
        directory.mkdir(mode=0o700)
        state = {"caseID": identifier, "userID": os.getuid(), "createdAtUTC": now(), "stage": "creating",
                 "boot": run(["/usr/sbin/sysctl", "-n", "kern.boottime"]).strip(),
                 "host": run(["/usr/bin/sw_vers"]).strip(), "architecture": os.uname().machine,
                 "label": "TernDrive Finder " + uuid.UUID(identifier).hex[:8], "installedApp": app,
                 "sourceSHA256": {path.name: digest(path) for path in [Path(__file__), Path(__file__).with_name("mount_snapshot.c")]},
                 "physicalDeviceTouched": False, "formatRequestSent": False,
                 "finderMenuObserved": False, "serviceCallbackObserved": False,
                 "limits": "Image identity evidence only; UI observations must be recorded separately."}
        write_record(directory, "state.json", state)
        image = directory / "owned.dmg"
        run(["/usr/bin/hdiutil", "create", "-size", "64m", "-fs", "HFS+", "-volname", state["label"], "-type", "UDRW", image])
        state["imageIdentity"] = check_file(image)
        state["imageSHA256"] = digest(image)
        probe = directory / "mount-snapshot"
        run(["/usr/bin/xcrun", "clang", "-Wall", "-Wextra", "-Werror", Path(__file__).with_name("mount_snapshot.c"), "-o", probe])
        state["probeIdentity"] = check_file(probe)
        state["probeSHA256"] = digest(probe)
        state["stage"] = "attaching"
        write_record(directory, "state.json", state)
        run(["/usr/bin/hdiutil", "attach", "-readonly", "-noautoopen", "-noautofsck", "-plist", image], plist=True)
        state["attachment"] = observe(directory, state)
        state["stage"] = "attachedReadOnly"
        write_record(directory, "state.json", state)
        print(json.dumps({"case": identifier, "directory": str(directory), "mount": state["attachment"], "next": "Follow README UI steps; never confirm a format."}, indent=2))
        return
    if args.case is None:
        raise Refusal("Existing fixture operations require the exact generated --case UUID")
    directory, state = load_case(args.case)
    if state.get("stage") == "cleaned":
        raise Refusal("Fixture is already cleaned; historical device locators are retired")
    if args.phase == "snapshot":
        attachment = observe(directory, state)
        app = installed_app(args.expected_build)
        if any(app[key] != state["installedApp"][key] for key in ["executableSHA256", "infoPlistSHA256"]):
            raise Refusal("Installed bundle changed during this fixture")
        record = {"observedAtUTC": now(), "attachment": attachment, "installedApp": app,
                  "finderMenuObserved": False, "serviceCallbackObserved": False}
        name = "snapshot-" + uuid.uuid4().hex + ".json"
        write_record(directory, name, record)
        print(json.dumps({"record": str(directory / name), **record}, indent=2))
        return
    image = directory / "owned.dmg"
    check_file(image, state["imageIdentity"])
    if association(image) is not None:
        attachment = observe(directory, state)
        if association(image) is None or media_identity(attachment["whole"]) != attachment["registryID"]:
            raise Refusal("Owned image changed immediately before normal detach")
        run(["/usr/bin/hdiutil", "detach", attachment["whole"]])
    if association(image) is not None:
        raise Refusal("Owned association remains; no force or cleanup attempted")
    check_file(image, state["imageIdentity"])
    if digest(image) != state["imageSHA256"]:
        raise Refusal("Read-only backing image bytes changed; retain evidence")
    image.unlink()
    state.update(stage="cleaned", cleanedAtUTC=now(), imageRemoved=True, unchangedImageBytes=True,
                 cleanupLimit="Ordinary-user pathname detach after exact image/registry checks; no atomic filesystem-ID eject claim.")
    write_record(directory, "state.json", state)
    print(json.dumps({"case": args.case, "stage": "cleaned", "record": str(directory / "state.json")}, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (Refusal, OSError, ValueError, KeyError) as error:
        raise SystemExit(f"REFUSED: {error}. Preserve any created fixture and its state.json for recovery.")
