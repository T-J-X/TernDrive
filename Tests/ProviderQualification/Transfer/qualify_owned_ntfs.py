#!/usr/bin/env python3
"""Opt-in TransferKit qualification on a newly created regular-file NTFS image.

No device/path arguments, sudo, daemon change, device-node chmod, force unmount,
or worker termination. Existing-local1 attaches only its newly owned GPT image.
Failures preserve owned artifacts.
"""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import stat
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[3]
SCRATCH = ROOT / ".build/provider-transfer-qualification"
PAYLOAD = ROOT / ".local/NTFS/protected-payload-local2"
SOURCE = ROOT / "Packages/MacNTFSCore/Sources"
PINNED = {
    "worker": (PAYLOAD / "bin/ntfs-3g", "a6c181a5ac1ed01127d86438d87bc2ccbd1c84ed9d082818a95b477fdcfaf631"),
    "formatter": (PAYLOAD / "sbin/mkntfs", "cc0c9430be4116a62d460bbc7bbc21f85089cfe3534b7a1b5decda947858cb93"),
    "inspector": (PAYLOAD / "bin/ntfsinfo", "5a4475866fcd9c6d3f6893271aff69e6595934069c12e2e80362f887c092d847"),
    "libfuse": (PAYLOAD / "lib/libfuse.2.dylib", "e0e61dce1d1dc345f9c7104022df648db87c532d7edae595770691d58c448655"),
}
READER = ROOT / "LocalSetup/NTFS/.work/ntfs-3g-2026.9.18/ntfsprogs/ntfscat"
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}
IMAGE_BYTES = 268_435_456
PERSONAL_CERTIFICATE = "7294EFC385DC50FEABBD01A0253D99339B167F76"
# Root fills these only after preparing the single reviewed signed candidates.
FRESH_LOCAL8_MANIFEST_SHA256 = "58dc74c18fd98a7f42126dc6726cb6b9d74459a4fdf0d367e52248d12770facb"
EXISTING_LOCAL1_MANIFEST_SHA256 = "aa0a6e55219522116484a4ac631291bbbb6f6591dfc9789173a3e2fb31d4397c"
FRESH_PAYLOAD = ROOT / ".local/NTFS/protected-payload-local8"
FRESH_MANIFEST = ROOT / ".local/NTFS/protected-payload-local8-manifest.json"
EXISTING_PAYLOAD = ROOT / ".local/MountProviders/protected-existing-local1/ntfs"
EXISTING_MANIFEST = ROOT / ".local/MountProviders/protected-existing-local1-manifest.json"
ICON = ROOT / "App/Resources/FilesystemIcons/NTFS.icns"
ICON_SHA256 = "104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd"


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def normalize_darwin_dev_t(value):
    if type(value) is not int:
        raise ValueError("Darwin dev_t requires an exact integer representation")
    if -(1 << 31) <= value < (1 << 31):
        return value
    if (1 << 31) <= value < (1 << 32):
        return value - (1 << 32)
    if (1 << 64) - (1 << 31) <= value < (1 << 64):
        return value - (1 << 64)
    raise ValueError("Unsupported Darwin dev_t representation")


def owned_block_control_inputs(device, inode, raw_device):
    if type(inode) is not int or not 0 <= inode < (1 << 64):
        raise ValueError("Owned block inode requires an unsigned 64-bit integer")
    identity = {"device": normalize_darwin_dev_t(device), "inode": inode,
                "rdev": normalize_darwin_dev_t(raw_device)}
    device_bits = identity["device"] if identity["device"] >= 0 else identity["device"] + (1 << 32)
    raw_device_bits = identity["rdev"] if identity["rdev"] >= 0 else identity["rdev"] + (1 << 32)
    flags = [f"-DOWNED_BLOCK_DEV=UINT32_C({device_bits})",
             f"-DOWNED_BLOCK_INO=UINT64_C({inode})",
             f"-DOWNED_BLOCK_RDEV=UINT32_C({raw_device_bits})"]
    return identity, flags


def observed(argv):
    return subprocess.check_output(argv, env=ENV, text=True).strip()


def mount_row(path):
    matches = [row for row in observed(["/sbin/mount"]).splitlines() if f" on {path} (" in row]
    if len(matches) > 1:
        raise RuntimeError("Ambiguous owned mount")
    return matches[0] if matches else None


def artifact_check(pinned=PINNED):
    for role, (path, expected) in pinned.items():
        value = path.stat(follow_symlinks=False)
        if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
                or value.st_mode & (stat.S_ISUID | stat.S_ISGID)
                or path.resolve() != path or digest(path) != expected):
            raise RuntimeError(f"Exact ordinary-user staged {role} required")


def signed_artifact(path, expected, personal=True):
    artifact_check({"signed artifact": (path, expected)})
    if stat.S_IMODE(path.stat().st_mode) != 0o755:
        raise RuntimeError("Signed artifact mode differs")
    arguments = ["/usr/bin/codesign", "--verify", "--strict"]
    if personal:
        arguments.append('-R=certificate leaf = H"' + PERSONAL_CERTIFICATE + '"')
    subprocess.run([*arguments, str(path)], check=True, capture_output=True, env=ENV)


def pinned_manifest(path, expected):
    if not re.fullmatch(r"[0-9a-f]{64}", expected):
        raise RuntimeError("Exact signed manifest SHA256 has not been reviewed and pinned")
    artifact_check({"signed manifest": (path, expected)})
    if path.stat().st_size > 2_097_152:
        raise RuntimeError("Manifest exceeds bound")
    return json.loads(path.read_bytes())


def provider_inputs(revision):
    """Closed fixture selection. No path, digest, executable or flags from callers."""
    if revision == "historical":
        artifact_check()
        return PINNED, {"revision": revision}
    if revision not in ("fresh-local8", "existing-local1"):
        raise RuntimeError("Unknown provider revision")
    fresh = pinned_manifest(FRESH_MANIFEST, FRESH_LOCAL8_MANIFEST_SHA256)
    expected = {"bin/ntfs-3g", "sbin/mkntfs", "bin/ntfsinfo", "lib/libfuse.2.dylib", "libexec/ntfs-worker-launcher"}
    entries = fresh.get("artifacts", [])
    if (fresh.get("schemaVersion") != 1 or fresh.get("localRevision") != 8 or
            fresh.get("kind") != "reviewed-local-installer-input-not-client-assertion" or
            fresh.get("signingIdentitySHA1") != PERSONAL_CERTIFICATE or
            fresh.get("destination") != "/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18-local8" or
            fresh.get("predecessorManifestSHA256") != "d19ef959b1a02eac231e1856dd2022e87af717b66d5087d42da4a0d4c50d7bba" or
            len(entries) != len(expected) or {x.get("relativePath") for x in entries} != expected):
        raise RuntimeError("Fresh local8 manifest contract differs")
    artifacts = {x["relativePath"]: x for x in entries}
    for relative, entry in artifacts.items():
        if entry.get("mode") != "0755": raise RuntimeError("Fresh artifact mode differs")
        signed_artifact(FRESH_PAYLOAD / relative, entry["sha256"], relative != "lib/libfuse.2.dylib")
    pinned = {role: (FRESH_PAYLOAD / relative, artifacts[relative]["sha256"]) for role, relative in
              {"worker": "bin/ntfs-3g", "formatter": "sbin/mkntfs", "inspector": "bin/ntfsinfo",
               "libfuse": "lib/libfuse.2.dylib", "launcher": "libexec/ntfs-worker-launcher"}.items()}
    for role in ("formatter", "inspector", "libfuse"):
        if pinned[role][1] != PINNED[role][1]: raise RuntimeError("Preserved fresh dependency differs")
    icon = fresh.get("fixedVolumeIcon", {})
    if (icon.get("path") != "/Library/Application Support/TernDrive/TernDrive.app/Contents/Resources/NTFS.icns" or
            icon.get("sha256") != ICON_SHA256 or icon.get("maximumBytes") != 2_097_152):
        raise RuntimeError("Reviewed volume icon differs")
    artifact_check({"fixture icon": (ICON, ICON_SHA256)})
    if ICON.stat().st_mode & 0o7111 or not 0 < ICON.stat().st_size <= 2_097_152:
        raise RuntimeError("Unexpected icon file type or size")
    binding = {"revision": revision, "freshManifestSHA256": FRESH_LOCAL8_MANIFEST_SHA256,
               "freshManifest": str(FRESH_MANIFEST), "fixtureIconSHA256": ICON_SHA256,
               "fixtureIconPath": str(ICON), "productionIconPathExercised": False}
    if revision == "existing-local1":
        existing = pinned_manifest(EXISTING_MANIFEST, EXISTING_LOCAL1_MANIFEST_SHA256)
        if existing.get("schema") != 1 or existing.get("certificate") != PERSONAL_CERTIFICATE:
            raise RuntimeError("Existing local1 manifest contract differs")
        for role, relative, personal in [("worker", "bin/ntfs-3g", True),
                ("libfuse", "lib/libfuse.2.dylib", False), ("launcher", "libexec/ntfs-existing-launcher", True)]:
            entry = existing.get("artifacts", {}).get("ntfs/" + relative, {})
            if (entry.get("destination") != "/Library/Application Support/TernDrive/Providers/NTFS/2026.9.18-existing1/" + relative or
                    entry.get("kind") != "executable" or entry.get("personalSignature") is not personal):
                raise RuntimeError("Existing artifact contract differs")
            signed_artifact(EXISTING_PAYLOAD / relative, entry["sha256"], personal)
            pinned[role] = (EXISTING_PAYLOAD / relative, entry["sha256"])
        if pinned["libfuse"][1] != PINNED["libfuse"][1]: raise RuntimeError("Existing library differs")
        binding.update(existingManifestSHA256=EXISTING_LOCAL1_MANIFEST_SHA256, existingManifest=str(EXISTING_MANIFEST))
    artifact_check(pinned)
    return pinned, binding


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-ntfs-transfer", action="store_true", required=True)
    parser.add_argument("--large-corpus", action="store_true", help="Also copy a fixed 4 GiB-plus file and 256 small files on an 8 GiB owned image")
    parser.add_argument("--native-xattrs", action="store_true", help="Qualify native NTFS named-stream attributes without AppleDouble emulation on the owned image")
    parser.add_argument("--provider-revision", choices=("historical", "fresh-local8", "existing-local1"), default="historical")
    args = parser.parse_args()
    if args.provider_revision != "historical" and not args.native_xattrs:
        parser.error("Signed provider revisions require --native-xattrs")
    if args.provider_revision == "existing-local1" and not args.large_corpus:
        parser.error("Existing local1 uses only the fixed 8 GiB owned-block corpus")
    image_bytes = 8_589_934_592 if args.large_corpus else IMAGE_BYTES
    if not os.getuid() or os.getuid() != os.geteuid() or os.getgid() != os.getegid():
        raise SystemExit("Ordinary user with matching credentials required")
    pinned, provider_binding = provider_inputs(args.provider_revision)
    version = plistlib.loads(Path("/Library/Filesystems/macfuse.fs/Contents/version.plist").read_bytes())
    if version.get("CFBundleVersion") != "5.4.0":
        raise SystemExit("Exact macFUSE 5.4.0 required")
    SCRATCH.mkdir(parents=True, exist_ok=True)
    if SCRATCH.resolve() != SCRATCH or SCRATCH.stat().st_uid != os.getuid():
        raise SystemExit("Unexpected scratch identity")
    space = os.statvfs(SCRATCH)
    minimum_free = 12_884_901_888 if args.provider_revision == "historical" else 22 * 1_073_741_824
    if args.large_corpus and space.f_bavail * space.f_frsize < minimum_free:
        raise SystemExit(f"Large owned corpus requires at least {minimum_free // 1_073_741_824} GiB host free space")
    fixture = Path(tempfile.mkdtemp(prefix="fixture-", dir=SCRATCH))
    fixture.chmod(0o700)
    build = fixture / "build"
    build.mkdir(mode=0o700)
    mountpoint = fixture / "mount"
    mountpoint.mkdir(mode=0o700)
    image = fixture / "owned.raw"
    image_fd = None
    block = None
    source_fd = None
    worker = child = None
    row = None
    mount_device = None
    mount_ids = None
    identity = None
    record = {"status": "started", "startedAtUTC": datetime.now(timezone.utc).isoformat(),
              "fixture": str(fixture), "userID": os.getuid(), "groupID": os.getgid(),
              "architecture": platform.machine(), "operatingSystem": observed(["/usr/bin/sw_vers"]),
              "xcode": observed(["/usr/bin/xcodebuild", "-version"]),
              "swift": observed(["/usr/bin/xcrun", "swift", "--version"]),
              "macFUSEVersion": version, "backend": "kernel", "physicalDeviceTouched": False,
              "requestedLabel": "Transfer Café",
              "productionTransferGateChanged": True, "genericFUSECaptureRemainsDenied": True,
              "freshProtectedNTFSCaptureExercised": False, "existingProtectedNTFSCaptureExercised": False,
              "launcherExercised": False,
              "helperExercised": False, "windowsVerified": False, "commands": [],
              "unmountMethod": "normal diskutil path unmount preceded by captured FSID and owned-inode checks; not atomic FSID unmount",
              "artifactSHA256": {role: expected for role, (_, expected) in pinned.items()},
              "providerBinding": provider_binding}
    record.update(imageBytes=image_bytes, largeCorpus=args.large_corpus,
                  extendedAttributePreset="native-xattr-openxattr" if args.native_xattrs else "auto-xattr-openxattr")

    def run(argv, name, inherited=(), allow_failure=False):
        nonlocal child
        stdout_path, stderr_path = fixture / (name + ".stdout"), fixture / (name + ".stderr")
        with stdout_path.open("xb") as stdout, stderr_path.open("xb") as stderr:
            child = subprocess.Popen([str(value) for value in argv], env=ENV, pass_fds=inherited,
                                     stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr,
                                     start_new_session=True)
        # No timeout/kill around a formatter, mounted worker or transfer.
        code = child.wait()
        record["commands"].append({"name": name, "arguments": [str(value) for value in argv],
                                   "exit": code, "stderr": stderr_path.read_text(errors="replace")[:16384]})
        if code and not allow_failure:
            raise RuntimeError(f"{name} exited {code}; retained diagnostic: {stderr_path}")
        return stdout_path, code

    def validate_image():
        if block is not None:
            block.revalidate()
            if image_fd != block.partition_fd:
                raise RuntimeError("Owned block capability changed")
            for value in (os.fstat(source_fd), image.stat(follow_symlinks=False)):
                if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid() or value.st_nlink != 1 or
                        (value.st_dev, value.st_ino, value.st_size) != (*identity, image_bytes)):
                    raise RuntimeError("Retained regular source identity changed")
            return
        for value in (os.fstat(image_fd), image.stat(follow_symlinks=False)):
            if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
                    or value.st_nlink != 1 or value.st_size != image_bytes
                    or (value.st_dev, value.st_ino) != identity):
                raise RuntimeError("Owned regular image identity changed")

    def validate_mount():
        validate_image()
        if (worker.poll() is not None or mount_row(mountpoint) != row
                or mountpoint.stat(follow_symlinks=False).st_dev != mount_device):
            raise RuntimeError("Owned mounted instance changed; refusing cleanup")

    def normal_unmount(name):
        validate_mount()
        snapshot, _ = run([control, "--snapshot"], name + "-identity", (3, 5) if block is not None else (3,))
        if json.loads(snapshot.read_text())["filesystemID"] != mount_ids:
            raise RuntimeError("Captured filesystem ID changed; refusing normal unmount")
        validate_mount()
        # User-context VFS_CTL_UMOUNT returned EPERM on this host. This normal
        # Disk Arbitration path call is preceded by FSID checks; it is not atomic
        # FSID-addressed unmount. The private fixture namespace is harness-owned.
        run(["/usr/sbin/diskutil", "unmount", mountpoint], name)

    try:
        all_sources = sorted((SOURCE / "DiskDomain").glob("*.swift")) + sorted((SOURCE / "TransferKit").glob("*.swift"))
        probe_source = Path(__file__).with_name("OwnedTransferProbe.swift")
        control_source = Path(__file__).with_name("owned_mount_control.c")
        extra_sources = []
        if args.provider_revision == "existing-local1":
            from owned_transfer_block import TransferOwnedBlock, BASE
            extra_sources = [Path(__file__).with_name("owned_transfer_block.py"), BASE]
        record["sourceSHA256"] = {str(path.relative_to(ROOT)): digest(path) for path in [*all_sources, probe_source, control_source, Path(__file__), *extra_sources]}
        control = build / "owned-mount-control"
        flags = ["/usr/bin/xcrun", "swiftc", "-swift-version", "6", "-strict-concurrency=complete", "-g", "-Onone"]
        for module in ["DiskDomain", "TransferKit"]:
            run([*flags, "-enable-testing", "-emit-library", "-emit-module", "-module-name", module,
                 "-emit-module-path", build / (module + ".swiftmodule"), "-I", build, "-L", build,
                 *(["-lDiskDomain"] if module == "TransferKit" else []),
                 *sorted((SOURCE / module).glob("*.swift")), "-o", build / ("lib" + module + ".dylib")], "build-" + module)
        probe = build / "OwnedTransferProbe"
        run([*flags, "-parse-as-library", "-I", build, "-L", build, "-lTransferKit", "-lDiskDomain",
             "-Xlinker", "-rpath", "-Xlinker", build, probe_source, "-o", probe], "build-probe")
        record["probeSHA256"] = digest(probe)
        record["linkedWorkerLibraries"] = observed(["/usr/bin/otool", "-L", str(pinned["worker"][0])])
        # All earlier process pipes have closed; descriptor 3 is reserved for this new inode only.
        image_fd = os.open(image, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        if image_fd != 3:
            raise RuntimeError("Expected exclusive inherited image descriptor 3")
        os.ftruncate(image_fd, image_bytes)
        original = os.fstat(image_fd)
        identity = (original.st_dev, original.st_ino)
        record["ownedImageIdentity"] = {"device": original.st_dev, "inode": original.st_ino, "bytes": original.st_size, "owner": original.st_uid}
        validate_image()
        run([pinned["formatter"][0], "--force", "--quick", "--sector-size", "512", "--partition-start", "0",
             "--heads", "0", "--sectors-per-track", "0", "--label", "Transfer Café", "/dev/fd/3"], "format", (3,))
        validate_image()
        inspected, _ = run([pinned["inspector"][0], "--mft", "/dev/fd/3"], "inspect", (3,))
        if re.findall(r"^\s*Volume Flags:\s*(\S+)\s*$", inspected.read_text(), re.M) != ["0x0000"]:
            raise RuntimeError("Fresh clean NTFS state not observed")
        control_flags = []
        if args.provider_revision == "existing-local1":
            import fcntl
            os.fsync(image_fd); os.close(image_fd); image_fd = None
            original_fd = os.open(image, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
            try: source_fd = fcntl.fcntl(original_fd, fcntl.F_DUPFD_CLOEXEC, 5)
            finally: os.close(original_fd)
            if source_fd != 5: raise RuntimeError("Fixed read-only source descriptor5 unavailable")
            source_hash = digest(image)
            block = TransferOwnedBlock.create(image, source_hash)
            record["ownedBlockFixture"] = str(block.root / "block-fixture.json")
            block.attach(); image_fd = block.partition_fd
            block.verify_partition_copy()
            record["completePartitionBeforeWriteSHA256"] = source_hash
            observed_block = os.fstat(image_fd)
            record["blockDescriptorIdentity"], control_flags = owned_block_control_inputs(
                observed_block.st_dev, observed_block.st_ino, observed_block.st_rdev)
        run(["/usr/bin/xcrun", "clang", "-Wall", "-Wextra", "-Werror",
             "-DOWNED_MOUNT=" + json.dumps(str(mountpoint)), "-DOWNED_IMAGE=" + json.dumps(str(image)),
             "-DOWNED_IMAGE_BYTES=" + str(image_bytes), *control_flags,
             control_source, "-o", control], "build-mount-control")
        rechecked, rebound = provider_inputs(args.provider_revision)
        if rechecked != pinned or rebound != provider_binding: raise RuntimeError("Signed provider binding changed")
        options = (f"rw,norecover,no_def_opts,no_detach,windows_names,nosuid,nodev,noexec,uid={os.getuid()},"
                   f"gid={os.getgid()},fmask=0177,dmask=0077,usermapping=/dev/null,local,auto_xattr,"
                   "streams_interface=openxattr,volname=Transfer Café")
        if args.native_xattrs:
            options = options.replace(",auto_xattr,", ",native_xattr,")
        if args.provider_revision != "historical": options += ",volicon=" + str(ICON)
        record["workerArguments"] = ["-o", options, "/dev/fd/3", str(mountpoint)]
        with (fixture / "worker.log").open("xb") as output:
            worker = subprocess.Popen([str(pinned["worker"][0]), *record["workerArguments"]], env=ENV,
                                      pass_fds=(3,), stdin=subprocess.DEVNULL, stdout=output, stderr=output,
                                      start_new_session=True)
        record["workerPID"] = worker.pid
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            row = mount_row(mountpoint)
            if row is not None or worker.poll() is not None:
                break
            time.sleep(0.1)
        if (row is None or not row.startswith(f"/dev/fd/3 on {mountpoint} (macfuse,")
                or "read-only" in row or worker.poll() is not None):
            raise RuntimeError("Owned NTFS fixture did not mount writable")
        mount_device = mountpoint.stat(follow_symlinks=False).st_dev
        if mount_device == original.st_dev:
            raise RuntimeError("No distinct mounted filesystem")
        record["observedMount"] = row
        snapshot, _ = run([control, "--snapshot"], "mount-snapshot", (3, 5) if block is not None else (3,))
        mount_ids = json.loads(snapshot.read_text())["filesystemID"]
        record["capturedFilesystemID"] = mount_ids
        record["observedWorkerCredentials"] = observed(["/bin/ps", "-p", str(worker.pid), "-o", "uid=,gid="]).split()
        if record["observedWorkerCredentials"] != [str(os.getuid()), str(os.getgid())]:
            raise RuntimeError("Worker credentials differ from ordinary caller")
        admission = {"nonce": str(uuid.uuid4()), "imageDevice": original.st_dev, "imageInode": original.st_ino,
                     "mountDevice": mount_device, "fixtureRoot": str(fixture), "largeCorpus": args.large_corpus}
        if block is not None:
            marker = "TERNDRIVE_EXISTING_ADMITTED_V1 reason=clean-supported-subset writes=0"
            log = (fixture / "worker.log").read_text()
            if log.splitlines().count(marker) != 1 or "TERNDRIVE_EXISTING_REFUSED_V1" in log:
                raise RuntimeError("Existing guard admission was not observed")
            record["existingGuardAdmittedBeforeTransfer"] = True
            admission["blockDescriptorIdentity"] = record["blockDescriptorIdentity"]
        admission_path = fixture / "admission.json"
        admission_path.write_text(json.dumps(admission))
        validate_mount()
        _, probe_exit = run([probe, admission_path], "transfer-probe", (3, 5) if block is not None else (3,), allow_failure=True)
        record["transferProbeExit"] = probe_exit
        result_path = fixture / "transfer-result.json"
        if result_path.exists():
            record["transfer"] = json.loads(result_path.read_text())
        else:
            raise RuntimeError("Probe did not record a result")
        if args.provider_revision != "historical" and args.large_corpus:
            if len(record["transfer"].get("cases", [])) != 24 or len(record["transfer"].get("readback", {})) != 285:
                raise RuntimeError("Signed large-corpus coverage differs from 24 cases / 285 offline hashes")
        validate_mount()
        normal_unmount("normal-unmount")
        if mount_row(mountpoint) is not None:
            raise RuntimeError("Owned mount remains after normal unmount")
        record["workerExit"] = worker.wait(timeout=15)
        if record["workerExit"] != 0:
            raise RuntimeError("Worker exited abnormally")
        validate_image()
        os.fsync(image_fd)
        reader_info = READER.stat(follow_symlinks=False)
        if not stat.S_ISREG(reader_info.st_mode) or reader_info.st_uid != os.getuid() or READER.resolve() != READER:
            raise RuntimeError("Unexpected ordinary-user offline reader")
        record["offlineReaderSHA256"] = digest(READER)
        record["offlineReadback"] = []
        for index, (ntfs_path, expected) in enumerate(record["transfer"]["readback"].items()):
            validate_image()
            output, _ = run([READER, "/dev/fd/3", ntfs_path], "offline-read-" + str(index), (3,))
            actual = digest(output)
            record["offlineReadback"].append({"path": ntfs_path, "sha256": actual, "matches": actual == expected})
            if actual != expected:
                raise RuntimeError("Offline persisted bytes differ")
        if any(digest(ROOT / path) != expected for path, expected in record["sourceSHA256"].items()):
            raise RuntimeError("Source changed during qualification")
        if provider_inputs(args.provider_revision) != (pinned, provider_binding):
            raise RuntimeError("Signed artifact binding changed during qualification")
        record["status"] = "passed-owned-transfer-subset" if probe_exit == 0 else "blocked-transfer-semantics"
    except BaseException as error:
        record.update(status="blocked-or-failed", error=str(error))
    finally:
        record["childPreservedIfAlive"] = child is not None and child.poll() is None
        if worker is not None:
            # Even on a failed assertion, normal unmount is allowed only for the exact owned instance.
            try:
                if worker.poll() is None and row is not None and mount_ids is not None and not record["childPreservedIfAlive"]:
                    validate_mount()
                    normal_unmount("failure-normal-unmount")
                    if mount_row(mountpoint) is not None:
                        raise RuntimeError("Owned mount remains")
                    worker.wait(timeout=15)
            except BaseException as error:
                record["cleanupError"] = str(error)
            record["workerExit"] = worker.poll()
            record["workerPreservedIfAlive"] = worker.poll() is None
            record["workerLog"] = (fixture / "worker.log").read_text(errors="replace")[:16384]
        record["remainingMount"] = mount_row(mountpoint)
        record["normalUnmountAndWorkerExit"] = worker is not None and worker.poll() == 0 and record["remainingMount"] is None
        # Failure cleanup can itself launch a snapshot or unmount child. Its
        # current lifetime, not the earlier snapshot, controls block detachment.
        record["childPreservedIfAlive"] = child is not None and child.poll() is None
        if block is not None:
            if record["remainingMount"] is None and (worker is None or worker.poll() is not None) and not record["childPreservedIfAlive"]:
                try:
                    block.detach(); record["normalOwnedBlockDetach"] = True
                except BaseException as error:
                    record["blockDetachError"] = str(error)
            record["ownedBlockLifecycle"] = block.report
            if record.get("normalOwnedBlockDetach") is not True and record["status"] == "passed-owned-transfer-subset":
                record.update(status="blocked-or-failed", error="Normal owned block detach was not confirmed")
            # No process may inherit the parent pin; a still-live worker owns
            # its own partition capability and is deliberately not terminated.
            for descriptor in (block.partition_fd, block.whole_pin):
                if descriptor is not None: os.close(descriptor)
            block.partition_fd = block.whole_pin = None
            image_fd = None
        if image_fd is not None:
            os.close(image_fd)
        if source_fd is not None: os.close(source_fd)
        record["childPreservedIfAlive"] = child is not None and child.poll() is None
        record["finishedAtUTC"] = datetime.now(timezone.utc).isoformat()
        (fixture / "result.json").write_text(json.dumps(record, indent=2) + "\n")
        print(json.dumps({"status": record["status"], "result": str(fixture / "result.json"),
                          "error": record.get("error"), "normalUnmountAndWorkerExit": record["normalUnmountAndWorkerExit"]}, indent=2))
    if (record["status"] != "passed-owned-transfer-subset" or
            (block is not None and record.get("normalOwnedBlockDetach") is not True)):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
