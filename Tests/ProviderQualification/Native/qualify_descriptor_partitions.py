#!/usr/bin/env python3
"""Opt-in descriptor-only format proof on newly created two-partition raw images.

No device/path input is accepted. GPT construction writes only an unattached,
nonce-named regular file. Native newfs receives a retained target raw fd as fd 3;
it never receives a BSD device name. Production physical dispatch stays gated.
"""

import argparse
import datetime
import errno
import hashlib
import json
import os
from pathlib import Path
import signal
import stat
import struct
import tempfile
import uuid
import zlib

import qualify_owned_images as base


MIB = 1024 * 1024
SIZE = 512 * MIB
TARGET_START = MIB
TARGET_SIZE = 256 * MIB
SIBLING_START = 258 * MIB
SIBLING_SIZE = 128 * MIB
BASIC = "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"
HFS = "48465300-0000-11AA-AA11-00306543ECAC"
APFS = "7C3457EF-0000-11AA-AA11-00306543ECAC"
CASES = {
    "FAT32": (BASIC, "/sbin/newfs_msdos", ["-F", "32", "-v", "FATPROOF"], "MS-DOS FAT32"),
    "exFAT": (BASIC, "/sbin/newfs_exfat", ["-R", "-v", "EXFATPROOF"], "ExFAT"),
    "HFSPlus": (HFS, "/sbin/newfs_hfs", ["-J", "-v", "HFSPROOF"], "Journaled HFS+"),
    "APFS": (APFS, "/System/Library/Filesystems/apfs.fs/Contents/Resources/newfs_apfs",
             ["-i", "-v", "APFSPROOF"], "APFS"),
}


def write_at(fd, data, offset):
    remaining = memoryview(data)
    while remaining:
        count = os.pwrite(fd, remaining, offset)
        if count <= 0:
            raise base.Refusal("Short fixture write")
        offset += count
        remaining = remaining[count:]


def hash_range(fd, start, length):
    digest = hashlib.sha256()
    for offset in range(start, start + length, MIB):
        count = min(MIB, start + length - offset)
        data = os.pread(fd, count, offset)
        if len(data) != count:
            raise base.Refusal("Short preservation read")
        digest.update(data)
    return digest.hexdigest()


def preservation(fd):
    return {"protectiveMBRAndPrimaryGPT": hash_range(fd, 0, 34 * 512),
            "backupGPT": hash_range(fd, SIZE - 33 * 512, 33 * 512),
            "entireSibling": hash_range(fd, SIBLING_START, SIBLING_SIZE),
            "allBytesBeforeTarget": hash_range(fd, 0, TARGET_START),
            "allBytesAfterTarget": hash_range(fd, TARGET_START + TARGET_SIZE,
                                               SIZE - TARGET_START - TARGET_SIZE)}


def create_gpt(fixture, target_type):
    """Fixed fixture-only map; no attached-device writer or caller offsets."""
    if fixture.whole is not None or fixture.size != SIZE or target_type not in {BASIC, HFS, APFS}:
        raise base.Refusal("Offline fixture construction precondition failed")
    fixture.check_file()
    entries = bytearray(128 * 128)
    for index, (kind, start, length, name) in enumerate([
            (target_type, TARGET_START, TARGET_SIZE, "Target"),
            (BASIC, SIBLING_START, SIBLING_SIZE, "Preserve")]):
        entry = struct.pack("<16s16sQQQ72s", uuid.UUID(kind).bytes_le, uuid.uuid4().bytes_le,
                            start // 512, (start + length) // 512 - 1, 0, name.encode("utf-16-le"))
        entries[index * 128:(index + 1) * 128] = entry
    total = SIZE // 512
    disk_guid = uuid.uuid4().bytes_le

    def header(current, other, table):
        value = bytearray(struct.pack("<8sIIIIQQQQ16sQIII", b"EFI PART", 0x10000, 92, 0, 0,
                                      current, other, 34, total - 34, disk_guid, table,
                                      128, 128, zlib.crc32(entries)))
        struct.pack_into("<I", value, 16, zlib.crc32(value))
        return value + bytes(512 - len(value))

    mbr = bytearray(512)
    mbr[446:462] = struct.pack("<B3sB3sII", 0, b"\x00\x02\x00", 0xEE, b"\xff\xff\xff", 1, total - 1)
    mbr[510:512] = b"\x55\xaa"
    for offset, data in [(0, mbr), (512, header(1, total - 1, 2)), (1024, entries),
                         ((total - 33) * 512, entries), ((total - 1) * 512, header(total - 1, 1, total - 33))]:
        write_at(fixture.fd, data, offset)
    # Every sibling byte is nontrivial, and bound to this run's nonce.
    pattern = hashlib.sha256(fixture.nonce.encode()).digest() * (MIB // 32)
    for offset in range(SIBLING_START, SIBLING_START + SIBLING_SIZE, MIB):
        write_at(fixture.fd, pattern, offset)
    os.fsync(fixture.fd)


class PartitionLease:
    """Whole raw read pin plus raw target storage-exclusive open, held through waitpid."""

    def __init__(self, fixture):
        self.fixture = fixture
        self.whole_fd = None
        self.target_fd = None
        self.target = fixture.whole + "s1"
        self.registry_id = None
        try:
            fixture.revalidate(fixture.whole)
            self.whole_fd = os.open(fixture.whole.replace("/dev/", "/dev/r"),
                                    os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
            fixture.revalidate(fixture.whole)
            self.registry_id = base.media_records().get(self.target.removeprefix("/dev/"), {}).get("IORegistryEntryID")
            if self.registry_id is None:
                raise base.Refusal("No exact target registry identity")
            self.target_fd = os.open(self.target.replace("/dev/", "/dev/r"),
                                     os.O_RDWR | os.O_EXLOCK | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC)
            self.revalidate()
        except BaseException:
            self.close()
            raise

    def revalidate(self):
        fixture = self.fixture
        fixture.revalidate(self.target)
        records = base.media_records()
        target = records.get(self.target.removeprefix("/dev/"), {})
        if (target.get("IORegistryEntryID") != self.registry_id or target.get("Whole") is not False
                or target.get("Base") != TARGET_START or target.get("Size") != TARGET_SIZE
                or target.get("Writable") is not True):
            raise base.Refusal("Target attachment or exact extent changed")
        info = base.disk_info(self.target)
        if (info.get("ParentWholeDisk") != fixture.whole.removeprefix("/dev/")
                or info.get("DeviceBlockSize") != 512 or info.get("MountPoint")):
            raise base.Refusal("Target parent, sector size, or unmounted state differs")
        for fd, path in [(self.whole_fd, fixture.whole), (self.target_fd, self.target)]:
            held = os.fstat(fd)
            current = os.stat(path.replace("/dev/", "/dev/r"), follow_symlinks=False)
            if (not stat.S_ISCHR(held.st_mode) or not stat.S_ISCHR(current.st_mode)
                    or (held.st_dev, held.st_ino, held.st_rdev) != (current.st_dev, current.st_ino, current.st_rdev)):
                raise base.Refusal("Retained raw descriptor identity differs")

    def exclusion(self):
        observations = []
        for path in [self.target, self.fixture.whole]:
            for flags in [os.O_RDONLY, os.O_RDWR]:
                try:
                    fd = os.open(path.replace("/dev/", "/dev/r"), flags | os.O_NONBLOCK)
                except OSError as error:
                    observations.append({"device": path, "flags": flags, "errno": error.errno})
                    if error.errno != errno.EBUSY:
                        raise base.Refusal("Competing raw open did not return EBUSY") from error
                else:
                    os.close(fd)
                    observations.append({"device": path, "flags": flags, "opened": True})
                    # The parent pin is intentionally read-only. Other parent readers
                    # cannot mutate bytes; target readers and all writers must fail.
                    if path != self.fixture.whole or flags != os.O_RDONLY:
                        raise base.Refusal(f"Competing raw open unexpectedly succeeded: {path}, flags={flags}")
        return observations

    def format(self, name):
        self.revalidate()
        _, executable, arguments, _ = CASES[name]
        argv = [executable, *arguments, "/dev/fd/3"]
        attempt = self.fixture.nonce + "-" + uuid.uuid4().hex
        diagnostic = self.fixture.directory / (attempt + ".formatter.log")
        log_fd = os.open(diagnostic, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
        null_fd = os.open("/dev/null", os.O_RDONLY | os.O_CLOEXEC)
        try:
            # Durable marker precedes every formatter; cancellation never kills a formatter.
            if base.STOP_REQUESTED:
                raise base.Refusal("Stop requested before format commitment")
            marker = self.fixture.directory / (attempt + ".committed.json")
            marker_fd = os.open(marker, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
            try:
                os.write(marker_fd, json.dumps({"argv": argv, "registryID": self.registry_id,
                                              "fixtureNonce": self.fixture.nonce}).encode())
                os.fsync(marker_fd)
            finally:
                os.close(marker_fd)
            directory_fd = os.open(self.fixture.directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            try:
                os.fsync(directory_fd)
            finally:
                os.close(directory_fd)
            self.revalidate()
            actions = [(os.POSIX_SPAWN_DUP2, null_fd, 0), (os.POSIX_SPAWN_DUP2, log_fd, 1),
                       (os.POSIX_SPAWN_DUP2, log_fd, 2), (os.POSIX_SPAWN_DUP2, self.target_fd, 3)]
            pid = os.posix_spawn(executable, argv, base.ENV, file_actions=actions, setsid=True)
            _, status = os.waitpid(pid, 0)
            result = {"argv": argv, "exit": os.waitstatus_to_exitcode(status),
                      "output": diagnostic.read_text(errors="replace")[:65536],
                      "executableSHA256": hashlib.sha256(Path(executable).read_bytes()).hexdigest()}
            self.revalidate()
            os.fsync(self.target_fd)
            return result
        finally:
            os.close(null_fd)
            os.close(log_fd)

    def close(self):
        for field in ["target_fd", "whole_fd"]:
            fd = getattr(self, field)
            if fd is not None:
                os.close(fd)
                setattr(self, field, None)


def qualify(directory, name):
    fixture = base.OwnedImage(directory, SIZE)
    lease = None
    result = {"format": name, "status": "FAILED", "fixtureNonce": fixture.nonce,
              "scope": "owned-image-same-type-partition", "imageBytes": SIZE,
              "target": {"start": TARGET_START, "bytes": TARGET_SIZE},
              "sibling": {"start": SIBLING_START, "bytes": SIBLING_SIZE}}
    try:
        create_gpt(fixture, CASES[name][0])
        result["before"] = preservation(fixture.fd)
        fixture.attach()
        result["wholeRegistryID"] = fixture.registry_id
        result["layoutBefore"] = fixture.layout()
        lease = PartitionLease(fixture)
        result["targetRegistryID"] = lease.registry_id
        result["exclusionBefore"] = lease.exclusion()
        result["formatter"] = lease.format(name)
        result["exclusionAfter"] = lease.exclusion()
        result["afterFormat"] = preservation(lease.whole_fd)
        if result["afterFormat"] != result["before"]:
            raise base.Refusal("Sibling or GPT bytes changed during formatting")
        if result["formatter"]["exit"] != 0:
            raise base.Refusal("Formatter refused inherited descriptor; no pathname fallback")
        target = lease.target
        lease.close()
        lease = None
        if name == "APFS":
            target = fixture.volume("APFSPROOF")
        fixture.command("mount", [], target)
        info = base.disk_info(target)
        result["observed"] = {k: info.get(k) for k in ["FilesystemName", "FilesystemType", "VolumeName", "WritableVolume", "VolumeUUID"]}
        if info.get("FilesystemName") != CASES[name][3] or info.get("VolumeName") != CASES[name][2][-1]:
            raise base.Refusal("Mounted filesystem or label differs from request")
        fixture.check_bytes(target, write=True)
        fixture.command("unmount", [], target)
        fixture.command("mount", ["readOnly"], target)
        if base.disk_info(target).get("WritableVolume") is not False:
            raise base.Refusal("Read-only remount was not observed")
        fixture.check_bytes(target, write=False)
        fixture.command("unmount", [], target)
        result["layoutAfter"] = fixture.layout()
        if result["layoutAfter"] != result["layoutBefore"]:
            raise base.Refusal("Partition map extent or type changed")
        result["afterRemount"] = preservation(fixture.fd)
        if result["afterRemount"] != result["before"]:
            raise base.Refusal("Sibling or GPT bytes changed during mount cycle")
        result["corpus"] = {"bytes": len(base.CORPUS), "sha256": base.CORPUS_HASH,
                            "verifiedAfterReadOnlyRemount": True}
        if name in {"FAT32", "exFAT"}:
            # Prove replacement of an existing filesystem, not only initial
            # creation in a blank partition. O_EXCL corpus creation below also
            # proves the old file is absent after the second format.
            lease = PartitionLease(fixture)
            result["reformatExisting"] = {"exclusionBefore": lease.exclusion(),
                                          "formatter": lease.format(name),
                                          "exclusionAfter": lease.exclusion(),
                                          "afterFormat": preservation(lease.whole_fd)}
            if (result["reformatExisting"]["formatter"]["exit"] != 0
                    or result["reformatExisting"]["afterFormat"] != result["before"]):
                raise base.Refusal("Existing-filesystem reformat failed or changed bytes outside target")
            lease.close()
            lease = None
            fixture.command("mount", [], target)
            fixture.check_bytes(target, write=True)
            fixture.command("unmount", [], target)
            fixture.command("mount", ["readOnly"], target)
            if base.disk_info(target).get("WritableVolume") is not False:
                raise base.Refusal("Second read-only remount was not observed")
            fixture.check_bytes(target, write=False)
            fixture.command("unmount", [], target)
            result["reformatExisting"]["afterRemount"] = preservation(fixture.fd)
            result["reformatExisting"]["layoutAfter"] = fixture.layout()
            if (result["reformatExisting"]["afterRemount"] != result["before"]
                    or result["reformatExisting"]["layoutAfter"] != result["layoutBefore"]):
                raise base.Refusal("Reformat mount cycle changed sibling or map")
            result["reformatExisting"]["oldCorpusRemovedAndNewCorpusVerified"] = True
        result["status"] = "PASSED_OWNED_IMAGE_DESCRIPTOR_PARTITION_SUBSET"
    except Exception as error:
        result["error"] = str(error)
    finally:
        if lease is not None:
            lease.close()
        result["commands"] = fixture.commands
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
    parser.add_argument("--run-owned-images", action="store_true")
    parser.add_argument("--apfs-descriptor-probe", action="store_true",
                        help="Run only the separate APFS descriptor feasibility case")
    options = parser.parse_args()
    if not options.run_owned_images or os.geteuid() == 0:
        parser.error("Run as the signed-in user with --run-owned-images; no target argument is accepted")

    def stop(_signum, _frame):
        base.STOP_REQUESTED = True
    signal.signal(signal.SIGINT, stop)
    signal.signal(signal.SIGTERM, stop)
    directory = Path(tempfile.mkdtemp(prefix="macntfs-native-partitions-"))
    os.chmod(directory, 0o700)
    names = ["APFS"] if options.apfs_descriptor_probe else ["FAT32", "exFAT", "HFSPlus"]
    report = {"schema": 1, "time": datetime.datetime.now(datetime.timezone.utc).isoformat(),
              "host": base.invoke(["/usr/bin/sw_vers"]),
              "architecture": base.invoke(["/usr/bin/uname", "-m"]).strip(),
              "physicalTargetsEnabled": False, "harnessSHA256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
              "sharedHarnessSHA256": hashlib.sha256(Path(base.__file__).read_bytes()).hexdigest(),
              "cases": []}
    for name in names:
        if base.STOP_REQUESTED:
            break
        print("Qualifying retained-descriptor partition: " + name, flush=True)
        result = qualify(directory, name)
        report["cases"].append(result)
        (directory / "report.json").write_text(json.dumps(report, indent=2) + "\n")
        print(result["status"] + (": " + result["error"] if "error" in result else ""), flush=True)
        if "cleanupError" in result:
            break
    print("Evidence: " + str(directory / "report.json"), flush=True)
    return 0 if len(report["cases"]) == len(names) and all(c["status"].startswith("PASSED_") for c in report["cases"]) else 1


if __name__ == "__main__":
    raise SystemExit(main())
