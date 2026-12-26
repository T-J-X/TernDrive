#!/usr/bin/env python3
"""Opt-in mkntfs block-descriptor proof; creates its own image and accepts no targets."""
import argparse
import errno
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import stat
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[3]
WORK = ROOT / "LocalSetup/NTFS/.work"
PAYLOAD = ROOT / ".local/NTFS/protected-payload"
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-block-descriptor", action="store_true", required=True)
    parser.parse_args()
    if os.getuid() == 0 or os.getuid() != os.geteuid():
        raise SystemExit("Ordinary-user owned-image proof only")
    module_spec = importlib.util.spec_from_file_location(
        "native_owned_fixture", ROOT / "Tests/ProviderQualification/Native/qualify_owned_images.py")
    native = importlib.util.module_from_spec(module_spec)
    module_spec.loader.exec_module(native)
    directory = Path(tempfile.mkdtemp(prefix="block-descriptor-", dir=WORK))
    directory.chmod(0o700)
    record = {"status": "started", "physicalDeviceTouched": False,
              "helperDelegationQualified": False, "directory": str(directory), "commands": []}
    fixture = None
    whole_fd = partition_fd = None
    child = None
    try:
        fixture = native.OwnedImage.create_formatted(directory, "ExFAT")
        fixture.attach()
        partition = fixture.volume("QUALIFY")
        fixture.revalidate(partition)
        initial = native.media_records()[partition.removeprefix("/dev/")]
        if initial["Size"] <= 0 or initial["Base"] % 512 or initial["Size"] % 512:
            raise RuntimeError("Unexpected fixture geometry")
        whole_fd = os.open("/dev/r" + fixture.whole[5:], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        fixture.revalidate(partition)
        partition_fd = os.open(partition, os.O_RDWR | os.O_EXLOCK | os.O_NOFOLLOW | os.O_NONBLOCK)
        fixture.revalidate(partition)
        current = native.media_records()[partition.removeprefix("/dev/")]
        if current["IORegistryEntryID"] != initial["IORegistryEntryID"] or not stat.S_ISBLK(os.fstat(partition_fd).st_mode):
            raise RuntimeError("Partition generation/type changed")
        # O_EXLOCK also acquires a process advisory flock. Release only that
        # advisory lock; verify the independent IOMedia exclusive-open state
        # still rejects every competing raw open before any formatter starts.
        fcntl.flock(partition_fd, fcntl.LOCK_UN)
        for access in [os.O_RDONLY, os.O_RDWR]:
            try:
                rival = os.open("/dev/r" + partition[5:], access | os.O_NONBLOCK | os.O_NOFOLLOW)
            except OSError as error:
                if error.errno != errno.EBUSY:
                    raise
            else:
                os.close(rival)
                raise RuntimeError("Competing raw open unexpectedly succeeded")
        try:
            rival = os.open("/dev/r" + fixture.whole[5:], os.O_RDWR | os.O_NONBLOCK | os.O_NOFOLLOW)
        except OSError as error:
            if error.errno != errno.EBUSY:
                raise
        else:
            os.close(rival)
            raise RuntimeError("Competing whole-disk raw writer unexpectedly succeeded")
        record.update(partition=partition, registryID=initial["IORegistryEntryID"],
                      partitionStart=initial["Base"] // 512, partitionSectors=initial["Size"] // 512,
                      competingRawReadWriteRefused=True, competingWholeRawWriterRefused=True)
        device = f"/dev/fd/{partition_fd}"
        commands = [
            [str(PAYLOAD / "sbin/mkntfs"), "--quick", "--sector-size", "512", "--partition-start",
             str(initial["Base"] // 512), "--heads", "0", "--sectors-per-track", "0", "--label",
             "TERN_FD_FIXTURE", device, str(initial["Size"] // 512)],
            [str(PAYLOAD / "bin/ntfsinfo"), "--mft", device],
        ]
        for index, argv in enumerate(commands):
            log = directory / f"tool-{index}.log"
            with log.open("wb") as output:
                child = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=output, stderr=output,
                                         env=ENV, pass_fds=(partition_fd,), start_new_session=True)
                status = child.wait()
            result = {"argv": argv[1:], "artifactSHA256": hashlib.sha256(Path(argv[0]).read_bytes()).hexdigest(),
                      "exit": status, "output": log.read_text()}
            record["commands"].append(result)
            if status != 0:
                raise RuntimeError(f"Fixed tool exited {status}")
        if re.findall(r"^\s*Volume Flags:\s*(\S+)\s*$", record["commands"][1]["output"], re.M) != ["0x0000"]:
            raise RuntimeError("Fresh NTFS clean flags not independently observed")
        boot = os.pread(partition_fd, 512, 0)
        backup = os.pread(partition_fd, 512, initial["Size"] - 512)
        if (len(boot) != 512 or boot[3:11] != b"NTFS    " or boot[510:] != b"\x55\xaa"
                or struct.unpack_from("<H", boot, 11)[0] != 512
                or struct.unpack_from("<I", boot, 28)[0] != initial["Base"] // 512
                or struct.unpack_from("<Q", boot, 40)[0] != initial["Size"] // 512 - 1
                or backup != boot):
            raise RuntimeError("Fresh NTFS boot geometry/backup did not match held partition")
        record.update(bootGeometryMatches=True, backupBootMatches=True,
                      bootSectorSHA256=hashlib.sha256(boot).hexdigest())
        os.fsync(partition_fd)
        record["status"] = "passed-owned-block-descriptor-format-subset"
    except BaseException as error:
        record.update(status="failed", error=str(error))
        raise
    finally:
        live = child is not None and child.poll() is None
        record["liveToolPID"] = child.pid if live else None
        if not live:
            if partition_fd is not None:
                os.close(partition_fd)
            if whole_fd is not None:
                os.close(whole_fd)
            if fixture is not None:
                try:
                    fixture.finish()
                    record["normalFixtureCleanup"] = True
                except BaseException as error:
                    record["normalFixtureCleanup"] = False
                    record["cleanupError"] = str(error)
        (directory / "result.json").write_text(json.dumps(record, indent=2) + "\n")
        print(directory / "result.json")


if __name__ == "__main__":
    main()
