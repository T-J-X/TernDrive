#!/usr/bin/env python3
"""Opt-in Apple filesystem qualification. Creates its own targets; accepts no paths/devices.

This user-context harness is not a privileged backend or physical-device executor.
Only a newly generated, private raw image with a retained inode is admitted. Every
device action rechecks hdiutil's image association and the whole IOMedia registry ID.
"""

import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import signal
import stat
import subprocess
import tempfile
import uuid


DISKUTIL = "/usr/sbin/diskutil"
HDIUTIL = "/usr/bin/hdiutil"
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C", "LC_ALL": "C"}
CORPUS = bytes(range(256)) * 4097
CORPUS_HASH = hashlib.sha256(CORPUS).hexdigest()
FORMATS = [("FAT32", "MS-DOS FAT32", "MS-DOS FAT32"),
           ("exFAT", "ExFAT", "ExFAT"),
           ("APFS", "APFS", "APFS"),
           ("HFSPlus", "JHFS+", "Journaled HFS+")]
STOP_REQUESTED = False


class Refusal(RuntimeError):
    pass


def invoke(argv, *, plist=False):
    # No shell, stdin, inherited injection environment, forced flags, or kill timeout.
    result = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True,
                            env=ENV, check=False, start_new_session=True)
    if len(result.stdout) + len(result.stderr) > 16 * 1024 * 1024:
        raise Refusal("Diagnostic output exceeds harness bound")
    if result.returncode:
        raise Refusal(f"{argv[0]} {argv[1]} exited {result.returncode}: "
                      + result.stderr.decode(errors="replace")[-4096:]
                      + result.stdout.decode(errors="replace")[-4096:])
    return plistlib.loads(result.stdout) if plist else result.stdout.decode(errors="replace")


def disk_info(device):
    return invoke([DISKUTIL, "info", "-plist", device], plist=True)


def media_records():
    roots = invoke(["/usr/sbin/ioreg", "-r", "-c", "IOMedia", "-a"], plist=True)
    by_name = {}

    def visit(node):
        if "BSD Name" in node and "IORegistryEntryID" in node:
            by_name[node["BSD Name"]] = node
        for child in node.get("IORegistryEntryChildren", []):
            visit(child)

    for root in roots:
        visit(root)
    return by_name


class OwnedImage:
    def __init__(self, directory, size):
        self.directory = directory
        self.nonce = uuid.uuid4().hex
        self.path = directory / (self.nonce + ".img")
        self.fd = os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        os.ftruncate(self.fd, size)
        os.fsync(self.fd)
        self.file_identity = os.fstat(self.fd)
        self.whole = None
        self.registry_id = None
        self.size = size
        self.commands = []
        self.commits = []
        self.raw = True

    @classmethod
    def create_formatted(cls, directory, personality):
        # Formatting addresses a newly generated backing FILE only. Never reopen
        # a /dev/diskN name for destructive work: preflight cannot seal that race.
        fixture = cls.__new__(cls)
        fixture.directory = directory
        fixture.nonce = uuid.uuid4().hex
        fixture.path = directory / (fixture.nonce + ".dmg")
        fixture.whole = None
        fixture.registry_id = None
        fixture.size = 512 * 1024 * 1024
        fixture.commands = []
        fixture.commits = []
        fixture.raw = False
        personality = "Journaled HFS+" if personality == "JHFS+" else personality
        argv = [HDIUTIL, "create", "-size", "512m", "-layout", "GPTSPUD", "-fs", personality,
                "-volname", "QUALIFY", "-type", "UDIF", str(fixture.path)]
        invoke(argv)
        fixture.commands.append(argv)
        fixture.fd = os.open(fixture.path, os.O_RDWR | os.O_NOFOLLOW)
        os.fchmod(fixture.fd, 0o600)
        fixture.file_identity = os.fstat(fixture.fd)
        fixture.check_file()
        return fixture

    def check_file(self):
        current = os.stat(self.path, follow_symlinks=False)
        original = self.file_identity
        if (not stat.S_ISREG(current.st_mode) or current.st_nlink != 1
                or (current.st_dev, current.st_ino) != (original.st_dev, original.st_ino)
                or current.st_size != original.st_size or current.st_uid != os.getuid()
                or stat.S_IMODE(current.st_mode) != 0o600):
            raise Refusal("Owned image inode, owner, size, or permissions changed")
        parent = os.stat(self.directory, follow_symlinks=False)
        if not stat.S_ISDIR(parent.st_mode) or parent.st_uid != os.getuid() or stat.S_IMODE(parent.st_mode) != 0o700:
            raise Refusal("Private fixture directory changed")

    def association(self):
        self.check_file()
        images = invoke([HDIUTIL, "info", "-plist"], plist=True).get("images", [])
        matches = [entry for entry in images if entry.get("image-path") == str(self.path)]
        if len(matches) != 1 or matches[0].get("writeable") is not True:
            raise Refusal("Exact generated writable image is not uniquely attached")
        entry = matches[0]
        if entry.get("owner-uid") != os.getuid():
            raise Refusal("Attached image owner differs")
        return entry

    def attach(self):
        self.check_file()
        raw_options = ["-imagekey", "diskimage-class=CRawDiskImage"] if self.raw else []
        result = invoke([HDIUTIL, "attach", "-nomount", "-noverify", "-noautofsck",
                         *raw_options, "-plist", str(self.path)], plist=True)
        whole = [e["dev-entry"] for e in result["system-entities"]
                 if re.fullmatch(r"/dev/disk[0-9]+", e.get("dev-entry", ""))
                 and (self.raw or e.get("content-hint") == "GUID_partition_scheme")]
        if len(whole) != 1:
            raise Refusal("Generated blank image has ambiguous whole-device mapping")
        self.whole = whole[0]
        record = media_records().get(self.whole.removeprefix("/dev/"), {})
        self.registry_id = record.get("IORegistryEntryID")
        if self.registry_id is None:
            raise Refusal("No current IOMedia registry identity for fixture")
        self.revalidate(self.whole)

    def revalidate(self, device):
        entry = self.association()
        devices = {e.get("dev-entry") for e in entry.get("system-entities", [])}
        if self.whole not in devices:
            raise Refusal("Owned whole device no longer belongs to image")
        records = media_records()
        record = records.get(self.whole.removeprefix("/dev/"), {})
        if (record.get("IORegistryEntryID") != self.registry_id
                or record.get("Whole") is not True or record.get("Size") != self.size):
            raise Refusal("Image attachment generation or geometry changed")
        whole_info = disk_info(self.whole)
        if (whole_info.get("VirtualOrPhysical") != "Virtual"
                or whole_info.get("BusProtocol") != "Disk Image"
                or whole_info.get("TotalSize") != self.size):
            raise Refusal("Target is not the expected virtual Disk Image media")
        if device not in devices:
            # After partitioning, DiskImages may report only the backing media.
            # A current ordinary partition must have the same whole parent; APFS
            # volumes are admitted only through their exact physical-store array.
            info = disk_info(device)
            stores = info.get("APFSPhysicalStores", [])
            if info.get("ParentWholeDisk") != self.whole.removeprefix("/dev/"):
                expected = self.whole.removeprefix("/dev/") + "s"
                if not stores or not all(re.fullmatch(re.escape(expected) + r"[0-9]+", s.get("APFSPhysicalStore", "")) for s in stores):
                    raise Refusal("Requested device is not a current descendant of owned image")
            if not re.fullmatch(r"/dev/disk[0-9]+(?:s[0-9]+)+", device):
                raise Refusal("Unexpected descendant locator")

    def command(self, verb, arguments, device, *, destructive=False):
        if destructive or verb not in {"mount", "unmount", "unmountDisk", "eject"}:
            raise Refusal("Destructive device commands are disabled: pathname-open exclusion is unqualified")
        self.revalidate(device)
        argv = ([DISKUTIL, verb, device, *arguments] if verb == "partitionDisk"
                else [DISKUTIL, verb, *arguments, device])
        self.commands.append(argv)
        return invoke(argv)

    def volumes(self):
        self.revalidate(self.whole)
        listing = invoke([DISKUTIL, "list", "-plist", self.whole], plist=True)
        devices = []

        def visit(node):
            for key in ["Partitions", "APFSVolumes"]:
                for item in node.get(key, []):
                    if "DeviceIdentifier" in item:
                        devices.append("/dev/" + item["DeviceIdentifier"])
                    visit(item)
        for disk in listing.get("AllDisksAndPartitions", []):
            visit(disk)
        # diskutil list may refer to a synthesized container separately.
        apfs = invoke([DISKUTIL, "apfs", "list", "-plist"], plist=True)
        for container in apfs.get("Containers", []):
            stores = container.get("PhysicalStores", [])
            if len(stores) == 1 and stores[0].get("DeviceIdentifier", "").startswith(self.whole.removeprefix("/dev/") + "s"):
                devices.extend("/dev/" + volume["DeviceIdentifier"] for volume in container.get("Volumes", []))
        return list(dict.fromkeys(devices))

    def volume(self, label):
        matches = [d for d in self.volumes() if disk_info(d).get("VolumeName") == label]
        if len(matches) != 1:
            raise Refusal("Expected exact fixture volume label is not unique")
        self.revalidate(matches[0])
        return matches[0]

    def layout(self):
        self.revalidate(self.whole)
        listing = invoke([DISKUTIL, "list", "-plist", self.whole], plist=True)
        records = media_records()
        output = []
        for disk in listing.get("AllDisksAndPartitions", []):
            for partition in disk.get("Partitions", []):
                info = disk_info("/dev/" + partition["DeviceIdentifier"])
                media = records[info["DeviceIdentifier"]]
                output.append({"device": info["DeviceIdentifier"], "offset": media["Base"],
                               "size": media["Size"], "type": info["Content"]})
        return output

    def check_bytes(self, device, *, write):
        self.revalidate(device)
        info = disk_info(device)
        mount = info.get("MountPoint")
        if not mount or (write and info.get("WritableVolume") is not True):
            raise Refusal("Expected mounted access mode was not independently observed")
        directory_fd = os.open(mount, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            # Bind writes to an already-open directory on the mounted filesystem.
            if os.fstat(directory_fd).st_dev != os.stat(mount, follow_symlinks=False).st_dev:
                raise Refusal("Mount changed while opening fixture directory")
            self.revalidate(device)
            mounted_info = disk_info(mount)
            if (mounted_info.get("DeviceIdentifier") != device.removeprefix("/dev/")
                    or mounted_info.get("VolumeUUID") != info.get("VolumeUUID")
                    or mounted_info.get("MountPoint") != mount
                    or os.fstat(directory_fd).st_dev != os.stat(mount, follow_symlinks=False).st_dev):
                raise Refusal("Open directory is not on the expected mounted fixture volume")
            if write and os.fstatvfs(directory_fd).f_flag & os.ST_RDONLY:
                raise Refusal("Open fixture directory is read-only")
            flags = os.O_NOFOLLOW | (os.O_WRONLY | os.O_CREAT | os.O_EXCL if write else os.O_RDONLY)
            fd = os.open("fixture-corpus.bin", flags, 0o600, dir_fd=directory_fd)
            try:
                if write:
                    remaining = memoryview(CORPUS)
                    while remaining:
                        count = os.write(fd, remaining)
                        remaining = remaining[count:]
                    os.fsync(fd)
                else:
                    digest = hashlib.sha256()
                    while data := os.read(fd, 65536):
                        digest.update(data)
                    if digest.hexdigest() != CORPUS_HASH:
                        raise Refusal("Corpus hash differs after normal unmount/remount")
            finally:
                os.close(fd)
        finally:
            os.close(directory_fd)

    def finish(self):
        if self.whole:
            self.revalidate(self.whole)
            self.command("unmountDisk", [], self.whole)
            self.command("eject", [], self.whole)
            images = invoke([HDIUTIL, "info", "-plist"], plist=True).get("images", [])
            if any(entry.get("image-path") == str(self.path) for entry in images):
                raise Refusal("OS still reports image attached after normal eject")
            self.whole = None
        self.check_file()
        os.close(self.fd)
        self.fd = None
        self.path.unlink()


def qualify(directory, name, personality, expected, partition):
    if partition:
        return {"format": name, "scope": "partition", "status": "BLOCKED",
                "error": "Pathname-addressed destructive partition formatting has no qualified exclusion contract"}
    fixture = OwnedImage.create_formatted(directory, personality)
    result = {"format": name, "scope": "partition" if partition else "wholeDisk",
              "fixtureNonce": fixture.nonce, "bytes": fixture.size, "status": "FAILED"}
    try:
        fixture.attach()
        result["registryID"] = fixture.registry_id
        volume = fixture.volume("QUALIFY")
        fixture.command("mount", [], volume)
        info = disk_info(volume)
        result["observed"] = {k: info.get(k) for k in ["FilesystemName", "FilesystemType", "FilesystemUserVisibleName", "VolumeName", "WritableVolume", "DeviceBlockSize", "TotalSize"]}
        if info.get("FilesystemName") != expected:
            raise Refusal("Observed filesystem personality differs from explicit request")
        fixture.check_bytes(volume, write=True)
        fixture.command("unmount", [], volume)
        fixture.command("mount", ["readOnly"], volume)
        if disk_info(volume).get("WritableVolume") is not False:
            raise Refusal("Read-only remount was not observed")
        fixture.check_bytes(volume, write=False)
        result["corpus"] = {"bytes": len(CORPUS), "sha256": CORPUS_HASH, "verifiedAfterReadOnlyRemount": True}
        result["layout"] = fixture.layout()
        result["status"] = "PASSED_IMAGE_SUBSET"
    except Exception as error:
        result["error"] = str(error)
    finally:
        result["commands"] = fixture.commands
        result["commitMarkers"] = fixture.commits
        try:
            fixture.finish()
            result["normalEjectAndOwnedFileCleanup"] = True
        except Exception as error:
            result["status"] = "FAILED"
            result["cleanupError"] = str(error)
            result["retainedFixture"] = str(fixture.path)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-images", action="store_true", help="Create and destroy only this run's private disposable images")
    options = parser.parse_args()
    if not options.run_owned_images:
        parser.error("Opt in with --run-owned-images; no target argument is accepted")
    if os.geteuid() == 0:
        parser.error("Run as the signed-in user, never root")
    def request_stop(_signum, _frame):
        global STOP_REQUESTED
        STOP_REQUESTED = True
    signal.signal(signal.SIGINT, request_stop)
    signal.signal(signal.SIGTERM, request_stop)
    directory = Path(tempfile.mkdtemp(prefix="macntfs-native-"))
    os.chmod(directory, 0o700)
    report = {"schema": 1, "time": datetime.datetime.now(datetime.timezone.utc).isoformat(),
              "host": invoke(["/usr/bin/sw_vers"]), "architecture": invoke(["/usr/bin/uname", "-m"]).strip(),
              "diskutilSHA256": hashlib.sha256(Path(DISKUTIL).read_bytes()).hexdigest(),
              "harnessSHA256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
              "physicalTargetsEnabled": False, "privateDirectory": str(directory), "cases": []}
    for name, personality, expected in FORMATS:
        for partition in [False]:
            if STOP_REQUESTED:
                break
            print(f"Qualifying {name} {'partition' if partition else 'whole disk'} on owned image", flush=True)
            result = qualify(directory, name, personality, expected, partition)
            report["cases"].append(result)
            (directory / "report.json").write_text(json.dumps(report, indent=2) + "\n")
            print(result["status"] + (": " + result["error"] if "error" in result else ""), flush=True)
            if "cleanupError" in result:
                break
        if STOP_REQUESTED or (report["cases"] and "cleanupError" in report["cases"][-1]):
            break
    report["stopRequested"] = STOP_REQUESTED
    (directory / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print("Evidence: " + str(directory / "report.json"), flush=True)
    return 0 if len(report["cases"]) == 4 and all(c["status"] == "PASSED_IMAGE_SUBSET" for c in report["cases"]) else 1


if __name__ == "__main__":
    raise SystemExit(main())
