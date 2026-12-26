#!/usr/bin/env python3
"""Opt-in dirty/hibernation observations on fresh owned regular images only.

This is an engine experiment, not production admission. It deliberately submits
synthetic unsafe fixtures that the app must reject before launching a worker.
No physical target, caller-selected path, repair tool, writable probe, mounted
file write, forced unmount, or active-worker termination is supported.
"""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import stat
import struct
import subprocess
import tempfile
import time


REPOSITORY = Path(__file__).resolve().parents[3]
WORK = REPOSITORY / "LocalSetup/NTFS/.work"
SOURCE = WORK / "ntfs-3g-2026.9.18"
IMAGE_BYTES = 64 * 1024 * 1024
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}


def file_hash(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def checked_fixture(path, descriptor, identity):
    observed = path.stat(follow_symlinks=False)
    opened = os.fstat(descriptor)
    for value in (observed, opened):
        if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
                or value.st_nlink != 1 or value.st_size != IMAGE_BYTES
                or (value.st_dev, value.st_ino) != identity):
            raise RuntimeError("Owned regular-image identity changed")


def image_hash(descriptor):
    digest = hashlib.sha256()
    for offset in range(0, IMAGE_BYTES, 1024 * 1024):
        data = os.pread(descriptor, min(1024 * 1024, IMAGE_BYTES - offset), offset)
        if len(data) != min(1024 * 1024, IMAGE_BYTES - offset):
            raise RuntimeError("Short owned-image read")
        digest.update(data)
    return digest.hexdigest()


def mount_row(mountpoint):
    listing = subprocess.check_output(["/sbin/mount"], env=ENV, text=True)
    rows = [row for row in listing.splitlines() if f" on {mountpoint} (" in row]
    if len(rows) > 1:
        raise RuntimeError("Ambiguous mount observation")
    return rows[0] if rows else None


def verify_owned_mount(row, image, mountpoint):
    if (not row.startswith(f"{image} on {mountpoint} (")
            or "(macfuse," not in row):
        raise RuntimeError("Mount source/backend does not match the owned fixture")


def volume_records(descriptor):
    """Decode only record 3 of this freshly formatted, bounded NTFS fixture."""
    boot = os.pread(descriptor, 512, 0)
    if len(boot) != 512 or boot[3:11] != b"NTFS    " or boot[510:] != b"\x55\xaa":
        raise RuntimeError("Fixture boot sector is not the expected NTFS format")
    sector = struct.unpack_from("<H", boot, 11)[0]
    cluster_sectors = boot[13]
    exponent = struct.unpack_from("<b", boot, 64)[0]
    if sector != 512 or cluster_sectors not in (1, 2, 4, 8, 16, 32, 64, 128):
        raise RuntimeError("Unexpected fixture geometry")
    cluster = sector * cluster_sectors
    if exponent < 0:
        if not -16 <= exponent <= -9:
            raise RuntimeError("Unexpected MFT record exponent")
        record_bytes = 1 << -exponent
    else:
        record_bytes = exponent * cluster
    if not 512 <= record_bytes <= 65536 or record_bytes % sector:
        raise RuntimeError("Unexpected MFT record size")
    positions = [struct.unpack_from("<Q", boot, offset)[0] * cluster + 3 * record_bytes
                 for offset in (48, 56)]
    if len(set(positions)) != 2:
        raise RuntimeError("MFT and mirror positions overlap")
    records = []
    for position in positions:
        if position < sector or position + record_bytes > IMAGE_BYTES:
            raise RuntimeError("MFT record escapes the owned image")
        raw = os.pread(descriptor, record_bytes, position)
        if len(raw) != record_bytes or raw[:4] != b"FILE":
            raise RuntimeError("Unexpected MFT signature")
        usa_offset, usa_count = struct.unpack_from("<HH", raw, 4)
        if (usa_count != record_bytes // sector + 1 or usa_offset < 8
                or usa_offset + 2 * usa_count > sector - 2):
            raise RuntimeError("Invalid update-sequence array")
        decoded = bytearray(raw)
        marker = raw[usa_offset:usa_offset + 2]
        for index in range(1, usa_count):
            end = index * sector - 2
            if raw[end:end + 2] != marker:
                raise RuntimeError("MFT update-sequence mismatch")
            decoded[end:end + 2] = raw[usa_offset + 2 * index:usa_offset + 2 * index + 2]
        attribute_offset = struct.unpack_from("<H", decoded, 20)[0]
        used_bytes = struct.unpack_from("<I", decoded, 24)[0]
        if not 48 <= attribute_offset < used_bytes <= record_bytes:
            raise RuntimeError("Invalid MFT attribute bounds")
        flag_offset = None
        cursor = attribute_offset
        while cursor + 8 <= used_bytes:
            kind, length = struct.unpack_from("<II", decoded, cursor)
            if kind == 0xFFFFFFFF:
                break
            if length < 24 or length % 8 or cursor + length > used_bytes:
                raise RuntimeError("Invalid resident attribute length")
            if kind == 0x70:
                value_bytes = struct.unpack_from("<I", decoded, cursor + 16)[0]
                value_offset = struct.unpack_from("<H", decoded, cursor + 20)[0]
                if (flag_offset is not None or decoded[cursor + 8] != 0
                        or decoded[cursor + 9] != 0 or value_bytes != 12
                        or value_offset < 24 or value_offset + value_bytes > length):
                    raise RuntimeError("Unexpected volume-information attribute")
                start = cursor + value_offset
                if decoded[start + 8:start + 10] != b"\x03\x01":
                    raise RuntimeError("Unexpected NTFS version")
                flag_offset = start + 10
            cursor += length
        if flag_offset is None:
            raise RuntimeError("Missing volume-information flags")
        records.append((position, raw, decoded, flag_offset, usa_offset, usa_count, sector))
    return records


def dirty_flags(descriptor):
    return [struct.unpack_from("<H", record[2], record[3])[0]
            for record in volume_records(descriptor)]


def set_synthetic_dirty_flag(descriptor):
    records = volume_records(descriptor)
    if any(struct.unpack_from("<H", item[2], item[3])[0] != 0 for item in records):
        raise RuntimeError("Fresh fixture was already flagged unsafe")
    positions = []
    for position, original, decoded, flag_offset, usa_offset, usa_count, sector in records:
        struct.pack_into("<H", decoded, flag_offset, 1)
        encoded = bytearray(decoded)
        marker = original[usa_offset:usa_offset + 2]
        for index in range(1, usa_count):
            end = index * sector - 2
            encoded[usa_offset + 2 * index:usa_offset + 2 * index + 2] = decoded[end:end + 2]
            encoded[end:end + 2] = marker
        if sum(left != right for left, right in zip(original, encoded)) != 1:
            raise RuntimeError("Dirty fixture patch would change more than one flag byte")
        if os.pwrite(descriptor, encoded, position) != len(encoded):
            raise RuntimeError("Short dirty-fixture write")
        positions.append(position)
    os.fsync(descriptor)
    if dirty_flags(descriptor) != [1, 1]:
        raise RuntimeError("Dirty flag was not established in both MFT records")
    return {"volumeRecordOffsets": positions, "volumeFlags": [1, 1],
            "construction": "VOLUME_IS_DIRTY only; no dirty-logfile or real Windows shutdown simulation"}


def run_case(directory, kind, tools):
    case = directory / kind
    case.mkdir(mode=0o700)
    image = case / "fixture.raw"
    mountpoint = case / "mount"
    mountpoint.mkdir(mode=0o700)
    descriptor = os.open(image, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    worker = None
    fixture_process = None
    construction_count = 0
    record = {"case": kind, "image": str(image), "mountpoint": str(mountpoint),
              "status": "started", "requestedAccess": "read-write", "mountedFileWrites": False}

    def construct_fixture(arguments):
        # subprocess.run() kills its child when interrupted. A formatter or copier
        # owns its completion even if this observer receives Ctrl-C instead.
        nonlocal fixture_process, construction_count
        construction_count += 1
        output_path = case / f"construction-{construction_count}.stdout"
        error_path = case / f"construction-{construction_count}.stderr"
        # Regular log files also avoid a broken pipe if the observer exits.
        with output_path.open("xb") as output, error_path.open("xb") as errors:
            fixture_process = subprocess.Popen(arguments, env=ENV, stdin=subprocess.DEVNULL,
                                               stdout=output, stderr=errors, start_new_session=True)
        result = subprocess.CompletedProcess(arguments, fixture_process.wait(),
                                             output_path.read_text(errors="replace"),
                                             error_path.read_text(errors="replace"))
        result.check_returncode()
        return result

    try:
        os.ftruncate(descriptor, IMAGE_BYTES)
        opened = os.fstat(descriptor)
        identity = (opened.st_dev, opened.st_ino)
        checked_fixture(image, descriptor, identity)
        formatter = construct_fixture([str(tools["formatter"]), "--force", "--quick",
                                       "--sector-size", "512", "--partition-start", "0",
                                       "--heads", "0", "--sectors-per-track", "0", "--label",
                                       "UNSAFE_FIXTURE", str(image)])
        record["formatStderr"] = formatter.stderr
        checked_fixture(image, descriptor, identity)
        if dirty_flags(descriptor) != [0, 0]:
            raise RuntimeError("New fixture has unexpected volume flags")
        if kind == "dirty_flag":
            record["fixtureState"] = set_synthetic_dirty_flag(descriptor)
        else:
            payload = b"hibr" + bytes(4092)
            hiber_source = case / "synthetic-hiberfil.bin"
            with hiber_source.open("xb") as output:
                output.write(payload)
                output.flush()
                os.fsync(output.fileno())
            copied = construct_fixture([str(tools["copy"]), str(image), str(hiber_source),
                                        "/hiberfil.sys"])
            record["fixtureCopyOutput"] = copied.stdout + copied.stderr
            checked_fixture(image, descriptor, identity)
            contents = subprocess.run([str(tools["read"]), str(image), "/hiberfil.sys"],
                                      env=ENV, capture_output=True, check=True).stdout
            if contents != payload or dirty_flags(descriptor) != [0, 0]:
                raise RuntimeError("Synthetic hibernation fixture verification failed")
            record["fixtureState"] = {"hiberfilBytes": len(payload),
                                      "hiberfilSHA256": hashlib.sha256(payload).hexdigest(),
                                      "volumeFlags": [0, 0],
                                      "construction": "Synthetic hibr signature; not a real Windows hibernation image"}
        checked_fixture(image, descriptor, identity)
        os.fsync(descriptor)
        record["beforeSHA256"] = image_hash(descriptor)
        options = ",".join(["rw", "norecover", "no_def_opts", "no_detach", "windows_names",
                            "nosuid", "nodev", "noexec", f"uid={os.getuid()}", f"gid={os.getgid()}",
                            "fmask=0177", "dmask=0077", "usermapping=/dev/null", "backend=kernel"])
        record["arguments"] = ["-o", options, str(image), str(mountpoint)]
        with (case / "worker.log").open("xb") as output:
            worker = subprocess.Popen([str(tools["worker"]), *record["arguments"]], env=ENV,
                                      stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT,
                                      start_new_session=True)
        record["workerPID"] = worker.pid
        deadline = time.monotonic() + 30
        row = None
        while time.monotonic() < deadline:
            row = mount_row(mountpoint)
            exited = worker.poll() is not None
            if exited:
                row = mount_row(mountpoint)
            if row is not None or exited:
                break
            time.sleep(0.1)
        record["observedMount"] = row
        if row is not None:
            verify_owned_mount(row, image, mountpoint)
            record["observedAccess"] = "read-only" if "read-only" in row else "read-write"
            if worker.poll() is not None:
                raise RuntimeError("Foreground worker exited with a surviving mount")
            # Observe only. Even the deliberately admitted dirty fixture receives no file writes.
            current = mount_row(mountpoint)
            if current != row:
                raise RuntimeError("Mount changed before normal unmount")
            unmount = subprocess.run(["/usr/sbin/diskutil", "unmount", str(mountpoint)],
                                     env=ENV, capture_output=True, text=True)
            record.update(unmountExit=unmount.returncode,
                          unmountOutput=unmount.stdout + unmount.stderr)
            if unmount.returncode != 0 or mount_row(mountpoint) is not None:
                raise RuntimeError("Normal unmount failed; active worker preserved")
            record["workerExit"] = worker.wait(timeout=15)
            if record["workerExit"] != 0:
                raise RuntimeError("Worker exited abnormally after unmount")
        else:
            record["observedAccess"] = "not-mounted"
            record["workerExit"] = worker.poll()
            if record["workerExit"] is None:
                raise RuntimeError("No mount result within 30 seconds; live worker preserved")
        checked_fixture(image, descriptor, identity)
        os.fsync(descriptor)
        record["afterSHA256"] = image_hash(descriptor)
        record["imageUnchanged"] = record["beforeSHA256"] == record["afterSHA256"]
        record["afterVolumeFlags"] = dirty_flags(descriptor)
        record["workerLog"] = (case / "worker.log").read_text(errors="replace")
        if kind == "dirty_flag":
            if record["observedAccess"] == "read-write":
                record["status"] = "observed-engine-dirty-flag-refusal-gap"
            else:
                record["status"] = "observed-dirty-flag-nonwritable-result"
        else:
            if (record["observedAccess"] in ("read-only", "not-mounted")
                    and "Windows is hibernated" in record["workerLog"]
                    and record["imageUnchanged"]):
                record["status"] = "passed-synthetic-hibernation-no-write-subset"
            else:
                record["status"] = "failed-synthetic-hibernation-no-write-assertion"
    except BaseException as error:
        record.update(status="blocked-or-failed", error=str(error))
        record["interrupted"] = isinstance(error, (KeyboardInterrupt, SystemExit))
        if isinstance(error, subprocess.CalledProcessError):
            record["failedProcessExit"] = error.returncode
            for key, value in (("failedProcessStdout", error.stdout), ("failedProcessStderr", error.stderr)):
                record[key] = (value.decode(errors="replace") if isinstance(value, bytes) else value or "")[:8192]
    finally:
        if fixture_process is not None:
            record["fixtureProcessPID"] = fixture_process.pid
            record["fixtureProcessExit"] = fixture_process.poll()
            record["fixtureProcessPreservedIfAlive"] = fixture_process.poll() is None
        if worker is not None:
            record["workerExit"] = worker.poll()
            record["workerPreservedIfAlive"] = worker.poll() is None
            record["workerLog"] = (case / "worker.log").read_text(errors="replace")[:32768]
            try:
                record["remainingMount"] = mount_row(mountpoint)
                record["mountPreservedIfPresent"] = record["remainingMount"] is not None
            except Exception as error:
                record["remainingMountUncertain"] = str(error)
        os.close(descriptor)
        (case / "result.json").write_text(json.dumps(record, indent=2) + "\n")
    return record


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-unsafe-state-kernel", action="store_true", required=True)
    parser.parse_args()
    if os.getuid() == 0 or os.geteuid() != os.getuid() or os.getegid() != os.getgid():
        raise SystemExit("Refusing root or mismatched process credentials")
    version_path = Path("/Library/Filesystems/macfuse.fs/Contents/version.plist")
    if plistlib.loads(version_path.read_bytes()).get("CFBundleVersion") != "5.4.0":
        raise SystemExit("BLOCKED: exact installed macFUSE 5.4.0 required")
    tools = {"worker": SOURCE / "src/ntfs-3g", "formatter": SOURCE / "ntfsprogs/mkntfs",
             "copy": SOURCE / "ntfsprogs/ntfscp", "read": SOURCE / "ntfsprogs/ntfscat"}
    for path in tools.values():
        info = path.stat(follow_symlinks=False)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & (stat.S_ISUID | stat.S_ISGID)
                or not path.resolve().is_relative_to(WORK.resolve())):
            raise SystemExit("Invalid ordinary-user candidate artifact")
    directory = Path(tempfile.mkdtemp(prefix="unsafe-state-", dir=WORK))
    record = {"status": "started", "engine": "2026.9.18", "bridge": "5.4.0",
              "startedAtUTC": datetime.now(timezone.utc).isoformat(),
              "backend": "kernel", "userID": os.getuid(), "groupID": os.getgid(),
              "operatingSystemBuild": subprocess.check_output(["/usr/bin/sw_vers", "-buildVersion"],
                                                               env=ENV, text=True).strip(),
              "architecture": platform.machine(), "physicalDeviceTouched": False,
              "realWindowsUnsafeStateQualified": False, "productionWritingEnabled": False,
              "artifactSHA256": {role: file_hash(path) for role, path in tools.items()},
              "resultsDirectory": str(directory), "cases": []}
    for kind in ("dirty_flag", "hibernation_signature"):
        result = run_case(directory, kind, tools)
        record["cases"].append(result)
        print(json.dumps({"case": kind, "status": result["status"],
                          "observedAccess": result.get("observedAccess"),
                          "imageUnchanged": result.get("imageUnchanged")}), flush=True)
        if (result.get("workerPreservedIfAlive") or result.get("fixtureProcessPreservedIfAlive")
                or result.get("mountPreservedIfPresent") or result.get("remainingMountUncertain")
                or result.get("interrupted")):
            break
    expected = ["observed-engine-dirty-flag-refusal-gap", "passed-synthetic-hibernation-no-write-subset"]
    actual = [item["status"] for item in record["cases"]]
    record["status"] = "completed-owned-unsafe-state-observations" if actual == expected else "blocked-or-unexpected-observations"
    (directory / "result.json").write_text(json.dumps(record, indent=2) + "\n")
    print(json.dumps(record, indent=2))
    if actual != expected:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
