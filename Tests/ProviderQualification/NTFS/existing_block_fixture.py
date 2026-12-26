"""Owned writable GPT image lifecycle for existing-NTFS qualification only.

No command-line interface and no arbitrary device input. Only create()'s fresh
regular image can be attached; identifiers must originate in its attach plist.
"""
import errno
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import struct
import subprocess
import uuid
import zlib

ROOT = Path(__file__).resolve().parents[3] / ".build/existing-ntfs-block"
ENV = {"PATH": "/usr/bin:/bin", "LC_ALL": "C"}

def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

def command(args):
    result = subprocess.run([str(a) for a in args], capture_output=True, env=ENV, check=True)
    return result.stdout

def disk_info(path):
    return plistlib.loads(command(["/usr/sbin/diskutil", "info", "-plist", path]))

class OwnedBlockFixture:
    @classmethod
    def create(cls, source, filesystem, expected_sha256):
        source = Path(source)
        if not os.getuid() or os.getuid() != os.geteuid() or filesystem != "ntfs":
            raise RuntimeError("ordinary-user known filesystem required")
        if source.resolve() != source or ROOT not in source.parents:
            raise RuntimeError("source must be an absolute owned research fixture")
        meta = source.lstat()
        if (not stat.S_ISREG(meta.st_mode) or meta.st_uid != os.getuid() or meta.st_nlink != 1 or
                meta.st_size % 512 or not meta.st_size == 536870912 or digest(source) != expected_sha256):
            raise RuntimeError("source image identity/hash/size refused")
        self = cls()
        self.root = ROOT / ("owned-block-" + str(uuid.uuid4()))
        self.root.mkdir(mode=0o700)
        self.image = self.root / "gpt.raw"
        self.mount = self.root / "mount"
        self.mount.mkdir(mode=0o700)
        self.partition_fd = self.whole_pin = None
        self.whole_device = self.partition_device = None
        self.media_identity = None
        self.report = {"filesystem": filesystem, "source": str(source), "sourceSHA256": expected_sha256,
                       "image": str(self.image), "physicalDeviceTouched": False,
                       "status": "creating", "partitionOffset": 1048576, "partitionBytes": meta.st_size}
        sectors = meta.st_size // 512 + 4096
        first, last = 2048, 2048 + meta.st_size // 512 - 1
        partition_uuid = uuid.uuid4()
        entry = struct.pack("<16s16sQQQ72s", uuid.UUID("ebd0a0a2-b9e5-4433-87c0-68b6b72699c7").bytes_le,
                            partition_uuid.bytes_le, first, last, 0,
                            ("TernDrive " + filesystem).encode("utf-16le").ljust(72, b"\0"))
        entries = entry.ljust(128 * 128, b"\0")
        entries_crc = zlib.crc32(entries)
        disk_uuid = uuid.uuid4()
        def header(current, backup, array_lba):
            result = bytearray(struct.pack("<8sIIIIQQQQ16sQIII", b"EFI PART", 0x10000, 92, 0, 0,
                current, backup, 34, sectors - 34, disk_uuid.bytes_le, array_lba, 128, 128, entries_crc))
            struct.pack_into("<I", result, 16, zlib.crc32(result))
            return bytes(result).ljust(512, b"\0")
        mbr = bytearray(512)
        mbr[446:462] = struct.pack("<B3sB3sII", 0, b"\0\2\0", 0xEE, b"\xff\xff\xff", 1, sectors - 1)
        mbr[510:512] = b"\x55\xaa"
        with self.image.open("xb") as target:
            target.truncate(sectors * 512)
            target.seek(0); target.write(mbr)
            target.seek(512); target.write(header(1, sectors - 1, 2))
            target.seek(1024); target.write(entries)
            target.seek((sectors - 33) * 512); target.write(entries)
            target.seek((sectors - 1) * 512); target.write(header(sectors - 1, 1, sectors - 33))
            target.seek(first * 512)
            with source.open("rb") as original:
                while data := original.read(1048576): target.write(data)
            target.flush(); os.fsync(target.fileno())
        self.image_identity = self.image.stat()
        self.report.update(status="prepared", imageIdentity={"dev":self.image_identity.st_dev,"ino":self.image_identity.st_ino,"size":self.image_identity.st_size}, imageSHA256Before=digest(self.image),
                           partitionUUID=str(partition_uuid).upper(), imageBytes=sectors * 512)
        self.save()
        return self

    def save(self):
        (self.root / "block-fixture.json").write_text(json.dumps(self.report, indent=2) + "\n")

    def check_image(self):
        st = self.image.lstat()
        if (not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_nlink != 1 or
            (st.st_dev, st.st_ino, st.st_size) !=
            (self.image_identity.st_dev, self.image_identity.st_ino, self.image_identity.st_size)):
            raise RuntimeError("owned GPT image changed")

    def attach(self):
        self.check_image()
        if self.whole_device is not None: raise RuntimeError("already attached")
        raw = command(["/usr/bin/hdiutil", "attach", "-nomount", "-plist",
                       "-imagekey", "diskimage-class=CRawDiskImage", self.image])
        (self.root / "attach.plist").write_bytes(raw)
        attached = plistlib.loads(raw)
        nodes = [x["dev-entry"] for x in attached["system-entities"] if "dev-entry" in x]
        if not nodes or any(not re.fullmatch(r"/dev/disk[0-9]+(?:s[0-9]+)?", n) for n in nodes):
            raise RuntimeError("unexpected attach identifiers; preserve image")
        # Persist the returned owned attachment before any adaptive OS parsing.
        whole_nodes=[n for n in nodes if re.fullmatch(r"/dev/disk[0-9]+",n)]
        part_nodes=[n for n in nodes if re.fullmatch(r"/dev/disk[0-9]+s[0-9]+",n)]
        self.report.update(status="attached-awaiting-validation", attachedNodes=nodes)
        if len(whole_nodes)==1 and len(part_nodes)==1:
            self.whole_device,self.partition_device=whole_nodes[0],part_nodes[0]
            self.report.update(wholeDevice=self.whole_device,partitionDevice=self.partition_device)
        self.save()
        infos = {n: disk_info(n) for n in nodes}
        wholes = [n for n, i in infos.items() if i.get("WholeDisk", i.get("Whole")) is True]
        parts = [n for n, i in infos.items() if i.get("WholeDisk", i.get("Whole")) is False and i.get("Content") == "Microsoft Basic Data"]
        if len(wholes) != 1 or len(parts) != 1:
            raise RuntimeError("unexpected owned GPT topology; preserve attachment")
        self.whole_device, self.partition_device = wholes[0], parts[0]
        self.report.update(wholeDevice=self.whole_device, partitionDevice=self.partition_device,
                           attachInfo={n: self._summary(i) for n, i in infos.items()})
        self.save()
        self.revalidate()
        # Retain a parent RO pin high above the worker ABI slots, then acquire
        # the partition's exclusive IOMedia open. No second partition open.
        whole = os.open(self.whole_device, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        self.whole_pin = fcntl.fcntl(whole, fcntl.F_DUPFD_CLOEXEC, 20)
        os.close(whole)
        self.whole_stat = os.fstat(self.whole_pin)
        self.open_partition(False)

    def open_partition(self, readonly):
        if self.partition_fd is not None:
            os.close(self.partition_fd)
            self.partition_fd = None
        self.revalidate()
        flags = os.O_RDONLY if readonly else os.O_RDWR | os.O_EXLOCK
        self.partition_fd = os.open(self.partition_device, flags | os.O_NOFOLLOW | os.O_NONBLOCK)
        if self.partition_fd != 3: raise RuntimeError("descriptor 3 already occupied")
        self.partition_stat = os.fstat(self.partition_fd)
        if not readonly:
            # Release the advisory flock only; independently prove retained
            # IOMedia exclusion still rejects raw read/write and whole writes.
            fcntl.flock(self.partition_fd, fcntl.LOCK_UN)
            for path, access in [("/dev/r"+self.partition_device[5:],os.O_RDONLY),
                                 ("/dev/r"+self.partition_device[5:],os.O_RDWR),
                                 ("/dev/r"+self.whole_device[5:],os.O_RDWR)]:
                try: rival=os.open(path,access|os.O_NONBLOCK|os.O_NOFOLLOW)
                except OSError as error:
                    if error.errno!=errno.EBUSY: raise
                else:
                    os.close(rival)
                    raise RuntimeError("exclusive IOMedia open not established")
        self.report.update(status="attached-pinned", partitionFD=3, readonlyDescriptor=readonly,
                           wholePinFD=self.whole_pin, exclusiveOpenProven=not readonly)
        self.save(); self.revalidate()

    @staticmethod
    def _summary(info):
        return {k: info.get(k) for k in ("DeviceIdentifier", "DeviceNode", "WholeDisk", "Whole", "PartOfWhole",
            "ParentWholeDisk", "Content", "DiskUUID", "TotalSize", "DiskSize", "DeviceBlockSize",
            "MediaReadOnly", "Writable", "MountPoint", "BusProtocol")}

    def revalidate(self):
        self.check_image()
        raw = command(["/usr/bin/hdiutil", "info", "-plist"])
        images = plistlib.loads(raw).get("images", [])
        matching = [i for i in images if i.get("image-path") == str(self.image)]
        if len(matching) != 1:
            raise RuntimeError("owned backing-image association missing")
        devices = {e.get("dev-entry") for e in matching[0].get("system-entities", [])}
        if self.whole_device not in devices or self.partition_device not in devices:
            raise RuntimeError("owned image device association changed")
        tree = plistlib.loads(command(["/usr/sbin/ioreg", "-a", "-r", "-c", "IOMedia"]))
        wanted = {self.whole_device.removeprefix("/dev/"), self.partition_device.removeprefix("/dev/")}
        media = {}
        def walk(nodes):
            for node in nodes:
                name = node.get("BSD Name")
                if name in wanted:
                    if name in media: raise RuntimeError("ambiguous IOMedia identity")
                    media[name] = {k: node.get(k) for k in ("IORegistryEntryID", "BSD Name", "Whole", "Size", "Content")}
                walk(node.get("IORegistryEntryChildren", []))
        walk(tree)
        if set(media) != wanted or any(not value["IORegistryEntryID"] for value in media.values()):
            raise RuntimeError("owned IOMedia identity missing")
        if self.media_identity is None:
            self.media_identity = media; self.report["ioMediaIdentity"] = media; self.save()
        elif self.media_identity != media:
            raise RuntimeError("owned IOMedia generation changed")
        whole, part = disk_info(self.whole_device), disk_info(self.partition_device)
        parent = part.get("ParentWholeDisk", part.get("PartOfWhole"))
        if (whole.get("WholeDisk", whole.get("Whole")) is not True or part.get("WholeDisk", part.get("Whole")) is not False or
            parent != whole.get("DeviceIdentifier") or
            part.get("DiskUUID", "").upper() != self.report["partitionUUID"] or
            part.get("TotalSize", part.get("DiskSize")) != self.report["partitionBytes"] or
            whole.get("TotalSize",whole.get("DiskSize")) != self.report["imageBytes"] or
            part.get("PartitionMapPartitionOffset") != self.report["partitionOffset"] or
            part.get("BusProtocol") != "Disk Image" or
            part.get("MountPoint") not in (None, "", str(self.mount)) or whole.get("MountPoint") or
            (part.get("MediaReadOnly") is True or part.get("Writable") is False)):
            raise RuntimeError("owned NTFS partition topology changed")
        if self.partition_fd is not None:
            for fd, path, expected in ((self.partition_fd, self.partition_device, self.partition_stat),
                                      (self.whole_pin, self.whole_device, self.whole_stat)):
                for observed in (os.fstat(fd), os.stat(path, follow_symlinks=False)):
                    if (not stat.S_ISBLK(observed.st_mode) or
                        (observed.st_rdev,observed.st_dev,observed.st_ino) !=
                        (expected.st_rdev,expected.st_dev,expected.st_ino)):
                        raise RuntimeError("retained block descriptor changed")
        return self._summary(part)

    def detach(self):
        self.revalidate()
        # Call only after verified normal FUSE unmount and worker exit.
        # Release held pins, rebind the same owned image association, then detach.
        for fd in (self.partition_fd, self.whole_pin):
            if fd is not None: os.close(fd)
        self.partition_fd = self.whole_pin = None
        self.revalidate()
        self.report["detachOutput"] = command(["/usr/bin/hdiutil", "detach", self.whole_device]).decode()
        after = digest(self.image)
        self.report.update(status="detached", imageSHA256After=after,
                           imageHashUnchanged=after == self.report["imageSHA256Before"])
        self.save()
        # RW qualification expects changed payload bytes; callers separately bind
        # the readonly phase to an unchanged hash.
