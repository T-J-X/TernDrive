#!/usr/bin/env python3
"""Opt-in native DA mount handoff on new owned FAT32/exFAT images only.

There are no path/device arguments, root mode, force flags, or pathname cleanup.
Raw whole and block partition read descriptors remain open through every DA callback.
This is ordinary-user image feasibility, not production or physical qualification.
"""

import argparse
import ctypes as C
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import signal
import stat
import tempfile
import time

import qualify_owned_images as base
import qualify_descriptor_partitions as format_fixture


def raw_path(device):
    return device.replace("/dev/", "/dev/r", 1)


def descriptor_identity(fd):
    info = os.fstat(fd)
    if not (stat.S_ISCHR(info.st_mode) or stat.S_ISBLK(info.st_mode)):
        raise base.Refusal("Expected retained device descriptor")
    return [info.st_dev, info.st_ino, info.st_rdev]


class DarwinStatFS(C.Structure):
    # Selected public macOS SDK sys/mount.h __DARWIN_STRUCT_STATFS64.
    _fields_ = [("blockSize", C.c_uint32), ("ioSize", C.c_int32),
                *[(name, C.c_uint64) for name in ["blocks", "freeBlocks", "availableBlocks", "files", "freeFiles"]],
                ("filesystemID", C.c_int32 * 2), ("owner", C.c_uint32),
                ("type", C.c_uint32), ("flags", C.c_uint32), ("subtype", C.c_uint32),
                ("filesystem", C.c_char * 16), ("mountPath", C.c_char * 1024),
                ("source", C.c_char * 1024), ("extendedFlags", C.c_uint32),
                ("reserved", C.c_uint32 * 7)]


def observe_mount(pins, *, read_only):
    pins.revalidate()
    info = base.disk_info(pins.target)
    mount = info.get("MountPoint")
    if not mount:
        raise base.Refusal("Expected a live mount")
    descriptor = os.open(mount, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    try:
        libc = C.CDLL(None, use_errno=True)
        libc.fstatfs.argtypes = [C.c_int, C.POINTER(DarwinStatFS)]
        libc.fstatfs.restype = C.c_int
        observed = DarwinStatFS()
        if libc.fstatfs(descriptor, C.byref(observed)) != 0:
            raise OSError(C.get_errno(), "fstatfs")
        result = {"filesystemID": list(observed.filesystemID), "ownerUserID": observed.owner,
                  "flags": observed.flags, "filesystem": observed.filesystem.decode(),
                  "mountPath": observed.mountPath.decode(), "source": observed.source.decode()}
        if (result["source"] != pins.target or result["mountPath"] != mount
                or bool(observed.flags & 1) != read_only or observed.owner != os.getuid()):
            raise base.Refusal("Mounted source, owner, path or access differs: " + str(result))
        pins.revalidate()
        return result
    finally:
        os.close(descriptor)


def wait_for_callback(event, pump, started):
    """Logging/pump failures cannot relinquish an accepted callback's ownership."""
    next_notice = 30
    while not event["callbackReceived"]:
        try:
            pump()
        except Exception as error:
            event["runLoopError"] = str(error)
            time.sleep(0.1)
        if time.monotonic() - started >= next_notice:
            event["deadlineExceeded"] = True
            try:
                print("DA callback pending; retaining both media pins: " + event["operation"], flush=True)
            except Exception as error:
                event["noticeError"] = str(error)
            next_notice += 30


class ReadPins:
    """Take over the whole pin, then acquire and revalidate a read-only target pin."""

    def __init__(self, exclusive):
        exclusive.revalidate()
        self.fixture = exclusive.fixture
        self.target = exclusive.target
        self.registry_id = exclusive.registry_id
        self.whole_fd = exclusive.whole_fd
        exclusive.whole_fd = None
        self.target_fd = None
        try:
            os.close(exclusive.target_fd)
            exclusive.target_fd = None
            self.target_fd = os.open(self.target, os.O_RDONLY | os.O_NONBLOCK
                                     | os.O_NOFOLLOW | os.O_CLOEXEC)
            self.identities = {"whole": descriptor_identity(self.whole_fd),
                               "target": descriptor_identity(self.target_fd)}
            self.revalidate()
        except BaseException:
            self.close()
            raise

    def revalidate(self):
        self.fixture.revalidate(self.target)
        record = base.media_records().get(self.target.removeprefix("/dev/"), {})
        if (record.get("IORegistryEntryID") != self.registry_id
                or record.get("Whole") is not False
                or record.get("Base") != format_fixture.TARGET_START
                or record.get("Size") != format_fixture.TARGET_SIZE):
            raise base.Refusal("Read-pin target registry or extent changed")
        info = base.disk_info(self.target)
        if (info.get("ParentWholeDisk") != self.fixture.whole.removeprefix("/dev/")
                or info.get("DeviceBlockSize") != 512):
            raise base.Refusal("Read-pin target parent or sector geometry changed")
        for name, fd, path in [("whole", self.whole_fd, raw_path(self.fixture.whole)),
                               ("target", self.target_fd, self.target)]:
            current = os.stat(path, follow_symlinks=False)
            mode_ok = stat.S_ISCHR(current.st_mode) if name == "whole" else stat.S_ISBLK(current.st_mode)
            if (not mode_ok
                    or descriptor_identity(fd) != self.identities[name]
                    or [current.st_dev, current.st_ino, current.st_rdev] != self.identities[name]
                    or fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE != os.O_RDONLY):
                raise base.Refusal("Retained read-only descriptor binding changed")

    def close(self):
        for name in ["target_fd", "whole_fd"]:
            fd = getattr(self, name)
            if fd is not None:
                os.close(fd)
                setattr(self, name, None)


class OwnedDiskArbitration:
    """Public DA callbacks, called only with admitted pins from the owned fixture."""

    def __init__(self, pins):
        self.pins = pins
        self.pending = False
        self.request_owner = None
        self.events = []
        self.cf = C.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
        self.da = C.CDLL("/System/Library/Frameworks/DiskArbitration.framework/DiskArbitration")
        self.io = C.CDLL("/System/Library/Frameworks/IOKit.framework/IOKit")
        self.callback_type = C.CFUNCTYPE(None, C.c_void_p, C.c_void_p, C.c_void_p)
        signatures = [
            (self.cf, "CFRunLoopGetCurrent", [], C.c_void_p),
            (self.cf, "CFRunLoopRunInMode", [C.c_void_p, C.c_double, C.c_bool], C.c_int32),
            (self.cf, "CFStringCreateWithCString", [C.c_void_p, C.c_char_p, C.c_uint32], C.c_void_p),
            (self.cf, "CFRelease", [C.c_void_p], None),
            (self.da, "DASessionCreate", [C.c_void_p], C.c_void_p),
            (self.da, "DASessionScheduleWithRunLoop", [C.c_void_p] * 3, None),
            (self.da, "DASessionUnscheduleFromRunLoop", [C.c_void_p] * 3, None),
            (self.da, "DADiskCreateFromBSDName", [C.c_void_p, C.c_void_p, C.c_char_p], C.c_void_p),
            (self.da, "DADiskCopyIOMedia", [C.c_void_p], C.c_uint32),
            (self.da, "DADissenterGetStatus", [C.c_void_p], C.c_int32),
            (self.da, "DADiskUnmount", [C.c_void_p, C.c_uint32, self.callback_type, C.c_void_p], None),
            (self.da, "DADiskMountWithArguments", [C.c_void_p, C.c_void_p, C.c_uint32,
                                                  self.callback_type, C.c_void_p,
                                                  C.POINTER(C.c_void_p)], None),
            (self.io, "IORegistryEntryGetRegistryEntryID", [C.c_uint32, C.POINTER(C.c_uint64)], C.c_int32),
            (self.io, "IOObjectRelease", [C.c_uint32], C.c_int32),
        ]
        for library, name, arguments, result in signatures:
            function = getattr(library, name)
            function.argtypes, function.restype = arguments, result
        self.mode = C.c_void_p.in_dll(self.cf, "kCFRunLoopDefaultMode").value

    def request(self, operation):
        if operation not in {"mount_rw", "mount_ro", "unmount_target", "unmount_whole"}:
            raise base.Refusal("Unknown DA operation")
        if self.pending:
            raise base.Refusal("A prior DA callback still owns its pins")
        self.pins.revalidate()
        whole = operation == "unmount_whole"
        target = self.pins.fixture.whole if whole else self.pins.target
        expected_id = self.pins.fixture.registry_id if whole else self.pins.registry_id
        session = self.da.DASessionCreate(None)
        if not session:
            raise base.Refusal("DA session unavailable")
        disk = self.da.DADiskCreateFromBSDName(None, session, target.encode())
        mode_string = None
        run_loop = self.cf.CFRunLoopGetCurrent()
        try:
            if not disk:
                raise base.Refusal("DA disk unavailable")
            media = self.da.DADiskCopyIOMedia(disk)
            registry_id = C.c_uint64()
            try:
                if (not media or self.io.IORegistryEntryGetRegistryEntryID(media, C.byref(registry_id))
                        or registry_id.value != expected_id):
                    raise base.Refusal("DA object does not match retained attachment")
            finally:
                if media:
                    self.io.IOObjectRelease(media)
            event = {"operation": operation, "registryID": expected_id,
                     "pinsBefore": self.pins.identities, "callbackReceived": False,
                     "wholeNodeKind": "raw", "targetNodeKind": "block"}
            self.events.append(event)

            @self.callback_type
            def completed(_disk, dissenter, _context):
                try:
                    event["status"] = self.da.DADissenterGetStatus(dissenter) if dissenter else 0
                    event["pinsAtCallback"] = {
                        "whole": descriptor_identity(self.pins.whole_fd),
                        "target": descriptor_identity(self.pins.target_fd)}
                except Exception as error:
                    event["callbackError"] = str(error)
                finally:
                    event["callbackReceived"] = True

            self.da.DASessionScheduleWithRunLoop(session, run_loop, self.mode)
            self.pins.revalidate()
            self.pending = True
            started = time.monotonic()
            if operation.startswith("mount_"):
                mode_string = self.cf.CFStringCreateWithCString(None,
                    b"rdonly" if operation == "mount_ro" else b"rw", 0x08000100)
                if not mode_string:
                    self.pending = False
                    raise base.Refusal("Mount option allocation failed")
                arguments = (C.c_void_p * 2)(mode_string, None)
                self.request_owner = (session, disk, mode_string, arguments, completed)
                self.da.DADiskMountWithArguments(disk, None, 0, completed, None, arguments)
            else:
                self.request_owner = (session, disk, completed)
                self.da.DADiskUnmount(disk, 1 if whole else 0, completed, None)
            # DA cannot cancel an accepted request. Never drop callbacks, pins or
            # fixture ownership because a UI deadline or stop request elapsed.
            wait_for_callback(event, lambda: self.cf.CFRunLoopRunInMode(self.mode, 0.1, True), started)
            self.pending = False
            event["elapsedSeconds"] = round(time.monotonic() - started, 4)
            self.pins.revalidate()
            if event.get("pinsAtCallback") != self.pins.identities:
                raise base.Refusal("Descriptor ownership changed during callback")
            if event["status"] != 0:
                raise base.Refusal("DA refused " + operation + ": " + str(event["status"]))
            return event
        finally:
            # The wait above returns only after the callback. Exceptions before
            # dispatch likewise own no outstanding OS request.
            if not self.pending:
                self.da.DASessionUnscheduleFromRunLoop(session, run_loop, self.mode)
                if mode_string:
                    self.cf.CFRelease(mode_string)
                if disk:
                    self.cf.CFRelease(disk)
                self.cf.CFRelease(session)
                self.request_owner = None


def terminal_eject(pins, arbitration):
    fixture = pins.fixture
    arbitration.request("unmount_whole")
    pins.revalidate()
    for device in [fixture.whole, pins.target, fixture.whole + "s2"]:
        fixture.revalidate(device)
        if base.disk_info(device).get("MountPoint"):
            raise base.Refusal("Owned descendant remains mounted")
    pins.close()
    fixture.revalidate(fixture.whole)
    descriptor = os.open(raw_path(fixture.whole), os.O_RDWR | os.O_EXLOCK
                         | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC)
    try:
        fixture.revalidate(fixture.whole)
        held = descriptor_identity(descriptor)
        current = os.stat(raw_path(fixture.whole), follow_symlinks=False)
        if held != [current.st_dev, current.st_ino, current.st_rdev]:
            raise base.Refusal("Terminal whole descriptor changed")
        # Public Darwin SDK sys/disk.h: DKIOCEJECT = _IO('d', 21).
        # This terminal ioctl consumes the lease on failure as well as success.
        fcntl.ioctl(descriptor, 0x20006415)
    finally:
        os.close(descriptor)
    for _ in range(50):
        images = base.invoke([base.HDIUTIL, "info", "-plist"], plist=True).get("images", [])
        if not any(entry.get("image-path") == str(fixture.path) for entry in images):
            fixture.whole = None
            fixture.check_file()
            os.close(fixture.fd)
            fixture.fd = None
            fixture.path.unlink()
            return {"ioctl": "DKIOCEJECT", "consumedDescriptor": held,
                    "associationAbsent": True, "ownedFileRemoved": True}
        time.sleep(0.1)
    raise base.Refusal("Owned image association persists after descriptor eject")


def qualify(directory, name):
    fixture = base.OwnedImage(directory, format_fixture.SIZE)
    exclusive = pins = arbitration = None
    result = {"format": name, "status": "FAILED", "fixtureNonce": fixture.nonce,
              "userID": os.getuid(), "stages": []}
    try:
        format_fixture.create_gpt(fixture, format_fixture.BASIC)
        result["preservationBefore"] = format_fixture.preservation(fixture.fd)
        fixture.attach()
        result["wholeRegistryID"] = fixture.registry_id
        result["layoutBefore"] = fixture.layout()
        exclusive = format_fixture.PartitionLease(fixture)
        result["formatter"] = exclusive.format(name)
        result["targetRegistryID"] = exclusive.registry_id
        result["preservationAfterFormat"] = format_fixture.preservation(exclusive.whole_fd)
        pins = ReadPins(exclusive)
        exclusive = None
        arbitration = OwnedDiskArbitration(pins)
        result["stages"].append("exclusiveToReadOnlyHandoff")
        if result["formatter"]["exit"] != 0:
            raise base.Refusal("Descriptor formatter refused")
        if result["preservationAfterFormat"] != result["preservationBefore"]:
            raise base.Refusal("Formatting changed non-target bytes")
        arbitration.request("mount_rw")
        info = base.disk_info(pins.target)
        result["mounted"] = {key: info.get(key) for key in [
            "FilesystemName", "VolumeName", "VolumeUUID", "WritableVolume", "MountPoint"]}
        if (info.get("FilesystemName") != format_fixture.CASES[name][3]
                or info.get("VolumeName") != format_fixture.CASES[name][2][-1]
                or info.get("WritableVolume") is not True):
            raise base.Refusal("Native mount did not match format, label and writable request")
        pins.revalidate()
        result["writableMountIdentity"] = observe_mount(pins, read_only=False)
        fixture.check_bytes(pins.target, write=True)
        result["stages"].append("ordinaryUserWriteAndFsync")
        arbitration.request("unmount_target")
        arbitration.request("mount_ro")
        if base.disk_info(pins.target).get("WritableVolume") is not False:
            raise base.Refusal("Native read-only request was not honored")
        result["readOnlyMountIdentity"] = observe_mount(pins, read_only=True)
        fixture.check_bytes(pins.target, write=False)
        result["corpus"] = {"bytes": len(base.CORPUS), "sha256": base.CORPUS_HASH,
                            "verifiedAfterReadOnlyRemount": True}
        arbitration.request("unmount_target")
        pins.revalidate()
        result["layoutAfter"] = fixture.layout()
        result["preservationAfterMountCycle"] = format_fixture.preservation(pins.whole_fd)
        if (result["layoutAfter"] != result["layoutBefore"]
                or result["preservationAfterMountCycle"] != result["preservationBefore"]):
            raise base.Refusal("Native mount cycle changed layout or non-target bytes")
        result["status"] = "PASSED_OWNED_IMAGE_NATIVE_PIN_HANDOFF_SUBSET"
    except Exception as error:
        result["error"] = str(error)
    finally:
        if exclusive is not None:
            exclusive.close()
        if pins is not None and arbitration is not None and not arbitration.pending:
            try:
                result["cleanup"] = terminal_eject(pins, arbitration)
            except Exception as error:
                result["cleanupError"] = str(error)
                result["status"] = "FAILED"
            result["diskArbitration"] = arbitration.events
        if fixture.whole is not None or fixture.fd is not None:
            result["retainedFixture"] = str(fixture.path)
            result["status"] = "FAILED"
        if pins is not None and (arbitration is None or not arbitration.pending):
            pins.close()
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-images", action="store_true")
    options = parser.parse_args()
    if not options.run_owned_images or os.geteuid() == 0:
        parser.error("Run as the signed-in user with --run-owned-images; no target argument exists")
    signal.signal(signal.SIGINT, lambda *_: setattr(base, "STOP_REQUESTED", True))
    signal.signal(signal.SIGTERM, lambda *_: setattr(base, "STOP_REQUESTED", True))
    directory = Path(tempfile.mkdtemp(prefix="macntfs-native-pin-handoff-"))
    os.chmod(directory, 0o700)
    report = {"schema": 1, "time": datetime.datetime.now(datetime.timezone.utc).isoformat(),
              "host": base.invoke(["/usr/bin/sw_vers"]), "physicalTargetsEnabled": False,
              "rootActionsEnabled": False,
              "harnessSHA256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
              "formatterHarnessSHA256": hashlib.sha256(Path(format_fixture.__file__).read_bytes()).hexdigest(),
              "sharedHarnessSHA256": hashlib.sha256(Path(base.__file__).read_bytes()).hexdigest(),
              "cases": []}
    for name in ["FAT32", "exFAT"]:
        if base.STOP_REQUESTED:
            break
        print("Qualifying native pin handoff: " + name, flush=True)
        result = qualify(directory, name)
        report["cases"].append(result)
        (directory / "report.json").write_text(json.dumps(report, indent=2) + "\n")
        print(result["status"] + (": " + result["error"] if "error" in result else ""), flush=True)
        if "retainedFixture" in result:
            break
    print("Evidence: " + str(directory / "report.json"), flush=True)
    return 0 if len(report["cases"]) == 2 and all(case["status"].startswith("PASSED_")
                                               for case in report["cases"]) else 1


if __name__ == "__main__":
    raise SystemExit(main())
