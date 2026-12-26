#!/usr/bin/env python3
"""Mount only ext fixtures generated and hash-qualified by the regular-file run."""
import argparse
import ctypes
import errno
import json
import os
from pathlib import Path
import re
import subprocess
import shutil
import stat
import time
import uuid
from ext_mount_block_fixture import OwnedBlockFixture, ROOT, digest, command
from ext_mount_qualify import row, set_attribute

SIGNED_LOCAL1_MANIFEST_SHA256 = "aa0a6e55219522116484a4ac631291bbbb6f6591dfc9789173a3e2fb31d4397c"
SIGNED_REVIEWED_INPUTS_SHA256 = "9e6c1007cea6559ce60c9fb57688fdbb35cba0a17edd192cebf0cf4eb9b4e313"
SIGNED_ROOT = ROOT.parents[1] / ".local/MountProviders/protected-existing-local1"
SIGNED_REVIEWED_INPUTS = ROOT.parents[1] / "LocalSetup/MountProviders/reviewed-inputs.json"
SIGNING_CERTIFICATE = "7294EFC385DC50FEABBD01A0253D99339B167F76"
SIGNED_EXT_ARTIFACTS = {
    "bin/terndrive-ext-ro": True,
    "lib/libfuse.2.dylib": False,
    "resources/EXT2.icns": False,
    "resources/EXT3.icns": False,
    "resources/EXT4.icns": False,
}

def require_signed_file(path, expected_sha256, expected_mode=None):
    if path.resolve(strict=True) != path or not stat.S_ISREG(path.lstat().st_mode):
        raise RuntimeError("signed-local1 path is not an exact regular file")
    metadata = path.lstat()
    if metadata.st_uid != os.getuid() or (expected_mode is not None and stat.S_IMODE(metadata.st_mode) != expected_mode):
        raise RuntimeError("signed-local1 file ownership or mode changed")
    if digest(path) != expected_sha256:
        raise RuntimeError("signed-local1 frozen bytes changed")

def verify_signed_code(path, personal_signature):
    invocation = ["/usr/bin/codesign", "--verify", "--strict"]
    if personal_signature:
        invocation.append('-R=certificate leaf = H"' + SIGNING_CERTIFICATE + '"')
    environment = {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}
    subprocess.run([*invocation, str(path)], check=True, capture_output=True, timeout=30, env=environment)
    result = subprocess.run(["/usr/bin/codesign", "--display", "--verbose=4", str(path)],
                            check=True, capture_output=True, timeout=30, env=environment)
    details = result.stdout + result.stderr
    flags = re.findall(rb"\bflags=0x([0-9a-fA-F]+)\(", details)
    if len(details) > 16_384 or len(flags) != 1 or int(flags[0], 16) != 0:
        raise RuntimeError("signed-local1 code signing flags differ from the reviewed preset")

def signed_local1_provider():
    """Admit only the frozen staged ext payload, without image or mount operations."""
    if not os.getuid() or os.getuid() != os.geteuid():
        raise RuntimeError("ordinary user only")
    manifest_path = SIGNED_ROOT.with_name(SIGNED_ROOT.name + "-manifest.json")
    require_signed_file(manifest_path, SIGNED_LOCAL1_MANIFEST_SHA256)
    require_signed_file(SIGNED_REVIEWED_INPUTS, SIGNED_REVIEWED_INPUTS_SHA256)
    manifest = json.loads(manifest_path.read_bytes())
    inputs = json.loads(SIGNED_REVIEWED_INPUTS.read_bytes())
    if (not isinstance(manifest, dict) or type(manifest.get("schema")) is not int or manifest["schema"] != 1
            or manifest.get("certificate") != SIGNING_CERTIFICATE
            or manifest.get("reviewedInputsSHA256") != SIGNED_REVIEWED_INPUTS_SHA256):
        raise RuntimeError("signed-local1 manifest identity changed")
    if (not isinstance(inputs, dict) or type(inputs.get("schema")) is not int or inputs["schema"] != 1
            or inputs.get("readyForSigning") is not True or inputs.get("blockers") != []):
        raise RuntimeError("signed-local1 reviewed inputs are not ready")
    artifacts = manifest.get("artifacts")
    reviewed_artifacts = inputs.get("artifacts")
    expected_artifacts = {"linux/ext/" + relative for relative in SIGNED_EXT_ARTIFACTS}
    if (not isinstance(artifacts, dict) or not isinstance(reviewed_artifacts, dict)
            or {name for name in artifacts if name.startswith("linux/ext/")} != expected_artifacts
            or {name for name in reviewed_artifacts if name.startswith("linux/ext/")} != expected_artifacts):
        raise RuntimeError("signed-local1 ext artifact set changed")
    provider_payload = SIGNED_ROOT / "linux/ext"
    checked = []
    for relative, personal_signature in SIGNED_EXT_ARTIFACTS.items():
        entry = artifacts["linux/ext/" + relative]
        reviewed = reviewed_artifacts["linux/ext/" + relative]
        icon = relative.startswith("resources/")
        if (not isinstance(entry, dict) or not isinstance(reviewed, dict)
                or entry.get("destination") != "/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/" + relative
                or entry.get("kind") != ("volumeIcon" if icon else "executable")
                or type(entry.get("personalSignature")) is not bool or entry["personalSignature"] != personal_signature
                or type(reviewed.get("sign")) is not bool or reviewed["sign"] != personal_signature
                or not isinstance(entry.get("sha256"), str) or not re.fullmatch(r"[0-9a-f]{64}", entry["sha256"])
                or (not personal_signature and entry["sha256"] != reviewed.get("sha256"))
                or (icon and entry.get("codeDirectoryFlags") is not None)
                or (not icon and (type(entry.get("codeDirectoryFlags")) is not int or entry["codeDirectoryFlags"] != 0))):
            raise RuntimeError("signed-local1 artifact identity or signing policy changed")
        path = provider_payload / relative
        mode = 0o644 if icon else 0o755
        require_signed_file(path, entry["sha256"], mode)
        if icon:
            data = path.read_bytes()
            if not 8 <= len(data) <= 2_097_152 or data[:4] != b"icns" or int.from_bytes(data[4:8], "big") != len(data):
                raise RuntimeError("signed-local1 filesystem icon is invalid")
        else:
            verify_signed_code(path, personal_signature)
        checked.append((path, entry["sha256"], mode))
    require_signed_file(manifest_path, SIGNED_LOCAL1_MANIFEST_SHA256)
    require_signed_file(SIGNED_REVIEWED_INPUTS, SIGNED_REVIEWED_INPUTS_SHA256)
    for path, expected_sha256, mode in checked:
        require_signed_file(path, expected_sha256, mode)
    return provider_payload, manifest

def finder_info(path):
    libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
    libc.getxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p,
                             ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
    libc.getxattr.restype = ctypes.c_ssize_t
    value = ctypes.create_string_buffer(32)
    count = libc.getxattr(os.fsencode(path), b"com.apple.FinderInfo", value, 32, 0, 0)
    if count != 32:
        raise RuntimeError("mounted root FinderInfo unavailable: " + str(ctypes.get_errno()))
    return value.raw

SOURCE_ROOT = ROOT / "ext-mount-fixture-859fd496-6382-4089-8fc5-914472147815"
SOURCES = {
    "ext2": "5c49af5ab9f156477a70ed3adaaba4f6286424ec5c6c2fd2798e88086ef28392",
    "ext3": "3a2ab0351ad2739d1276f4ecfc356d5f683158c231f07dabeb14982d3f821dd2",
    "ext4": "486e44e80475acf2df810debeffd78700dc73e75921d36dc2a8db45c18fb169d",
}

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-block-mounts", action="store_true", required=True)
    parser.add_argument("--signed-local1", action="store_true")
    args = parser.parse_args()
    if not os.getuid() or os.getuid() != os.geteuid():
        raise RuntimeError("ordinary user only")
    selected = json.loads((ROOT / "current-ext-mount-build.json").read_text())
    if not re.fullmatch(r"ext-mount-build-[a-f0-9-]{36}", selected["buildDirectory"]):
        raise RuntimeError("candidate build selector is not an owned ext build")
    build = ROOT / selected["buildDirectory"]
    if build.resolve(strict=True) != build:
        raise RuntimeError("candidate build path changed")
    if digest(build / "build-record.json") != selected["buildRecordSHA256"]:
        raise RuntimeError("candidate record changed")
    record = json.loads((build / "build-record.json").read_text())
    worker_path = build / "bin/terndrive-ext-ro"
    if digest(worker_path) != record["workerSHA256"] or digest(build / "lib/libfuse.2.dylib") != record["libfuseSHA256"]:
        raise RuntimeError("candidate bytes changed")
    provider_payload = build
    manifest_digest = None
    if args.signed_local1:
        provider_payload, manifest = signed_local1_provider()
        worker_path = provider_payload / "bin/terndrive-ext-ro"
        record = {**record, "workerSHA256": digest(worker_path), "libfuseSHA256": digest(provider_payload / "lib/libfuse.2.dylib")}
        manifest_digest = SIGNED_LOCAL1_MANIFEST_SHA256
    results = []
    for filesystem, expected in SOURCES.items():
        original = SOURCE_ROOT / (filesystem + ".img")
        if digest(original) != expected: raise RuntimeError("qualified source changed")
        seed_root = ROOT / ("ext-block-seed-" + str(uuid.uuid4())); seed_root.mkdir(mode=0o700)
        source = seed_root / (filesystem + ".img")
        shutil.copyfile(original, source)
        logs = []
        for field, value in (("uid", "1000"), ("gid", "1000"), ("mode", "0100600")):
            logs.append(command([build / "objects/debugfs/debugfs", "-w", "-R",
                                 "set_inode_field /payload.bin " + field + " " + value, source]).decode())
        logs.append(command([build / "objects/debugfs/debugfs", "-R", "stat /payload.bin", source]).decode())
        (seed_root / "owner-fixture.log").write_text("\n".join(logs))
        if "User:  1000" not in logs[-1] or "Group:  1000" not in logs[-1] or "0600" not in logs[-1]:
            raise RuntimeError("Linux UID1000 mode0600 source state not observed")
        fixture = OwnedBlockFixture.create(source, filesystem, digest(source))
        fixture.report.update(workerSHA256=record["workerSHA256"], libfuseSHA256=record["libfuseSHA256"],
                              harnessSHA256=digest(Path(__file__)), signedLocal1=args.signed_local1,
                              signedManifestSHA256=manifest_digest, workerPath=str(worker_path))
        fixture.save()
        print(str(fixture.root), flush=True)
        observer = fixture.root / "observe"
        command(["/usr/bin/clang", "-Wall", "-Wextra", "-Werror", "-DOWNED_MOUNT=" + json.dumps(str(fixture.mount)),
                 Path(__file__).with_name("ext_mount_observe.c"), "-o", observer])
        worker = None; captured = None
        fixture.attach()
        try:
            with (fixture.root / "worker.log").open("xb") as log:
                worker = subprocess.Popen([str(worker_path), "--mount", str(fixture.mount)],
                    env={"PATH": "/usr/bin:/bin", "LC_ALL": "C"}, pass_fds=(3,),
                    stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
            fixture.report["workerPID"] = worker.pid; fixture.save()
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline and row(fixture.mount) is None and worker.poll() is None:
                time.sleep(0.1)
            captured = json.loads(command([observer]))
            fixture.report["mountIdentity"] = captured
            fixture.report["mountRow"] = row(fixture.mount)
            fixture.revalidate()
            payload = bytes(range(256)) * 8193
            assert (fixture.mount / "payload.bin").read_bytes() == payload
            visible = (fixture.mount / "payload.bin").stat()
            assert (visible.st_uid, visible.st_gid, visible.st_mode & 0o7777) == (os.getuid(), os.getgid(), 0o600)
            fixture.report["ownerMapping"] = {"sourceUID": 1000, "sourceGID": 1000, "mode": "0600",
                                              "presentedUID": visible.st_uid, "presentedGID": visible.st_gid,
                                              "sourceEvidence": str(seed_root / "owner-fixture.log")}
            icon = provider_payload / "resources" / (filesystem.upper() + ".icns")
            if digest(fixture.mount / ".VolumeIcon.icns") != digest(icon):
                raise RuntimeError("mounted filesystem icon differs from its fixed payload")
            fixture.report["volumeIconSHA256"] = digest(icon)
            metadata = finder_info(fixture.mount)
            if not int.from_bytes(metadata[8:10], "big") & 0x0400:
                raise RuntimeError("mounted root lacks Finder custom-icon flag")
            fixture.report["rootFinderInfoHex"] = metadata.hex()
            assert (fixture.mount / "nested/Café.txt").read_text() == "Read-only ext mount proof.\n"
            assert os.readlink(fixture.mount / "nested/link-up") == "../payload.bin"
            assert (fixture.mount / "nested/link-up").read_bytes() == payload
            assert {"payload.bin", "nested", "link-to-payload"} <= set(os.listdir(fixture.mount))
            fixture.report["exactFileDirectorySymlinkReads"] = True
            denied = []
            for name, action in [
                ("create", lambda: os.open(fixture.mount / "created", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)),
                ("overwrite", lambda: os.open(fixture.mount / "payload.bin", os.O_WRONLY | os.O_TRUNC)),
                ("unlink", lambda: os.unlink(fixture.mount / "payload.bin")),
                ("mkdir", lambda: os.mkdir(fixture.mount / "created-dir")),
                ("rename", lambda: os.rename(fixture.mount / "payload.bin", fixture.mount / "renamed")),
                ("chmod", lambda: os.chmod(fixture.mount / "payload.bin", 0o600)),
                ("symlink", lambda: os.symlink("payload.bin", fixture.mount / "created-link")),
                ("setxattr", lambda: set_attribute(fixture.mount / "payload.bin")),
            ]:
                try:
                    result = action()
                    if isinstance(result, int): os.close(result)
                except OSError as error:
                    if error.errno != errno.EROFS: raise
                    denied.append(name)
                else: raise RuntimeError("write succeeded: " + name)
            fixture.report["EROFSOperations"] = denied
            fixture.revalidate()
            assert worker.poll() is None and json.loads(command([observer])) == captured
            fixture.report["normalUnmount"] = command(["/usr/sbin/diskutil", "unmount", fixture.mount]).decode()
            fixture.report["workerExit"] = worker.wait(timeout=15)
            assert fixture.report["workerExit"] == 0 and row(fixture.mount) is None
            observed = json.loads((fixture.root / "worker.log").read_text().splitlines()[-1])
            assert observed["sourceWriteAttempts"] == 0
            fixture.report["workerObservation"] = observed
            fixture.detach()
            fixture.report["passed"] = True; fixture.save()
            results.append(str(fixture.root / "block-fixture.json"))
        finally:
            if captured is not None and row(fixture.mount) is not None:
                fixture.revalidate()
                if worker.poll() is None and json.loads(command([observer])) == captured:
                    command(["/usr/sbin/diskutil", "unmount", fixture.mount])
                    worker.wait(timeout=15)
            fixture.save()
    print(json.dumps({"passed": len(results), "reports": results}))

if __name__ == "__main__":
    main()
