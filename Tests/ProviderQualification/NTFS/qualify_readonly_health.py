#!/usr/bin/env python3
"""Opt-in read-only NTFS inspection on newly created regular-file fixtures.

No caller paths/devices, attachment, filesystem mounts, service changes, or root
execution. The formatter/copy tools create synthetic fixtures; only the health
probe is within the before/after image-hash interval. Existing-volume production
writable admission stays closed regardless of this experiment's result.
"""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import signal
import stat
import struct
import subprocess
import tempfile
import time

from unsafe_state_probe import IMAGE_BYTES, checked_fixture, image_hash, volume_records

ROOT = Path(__file__).resolve().parents[3]
WORK = ROOT / "LocalSetup/NTFS/.work"
SOURCE = WORK / "ntfs-3g-2026.9.18"
HERE = Path(__file__).resolve().parent
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}
ARCHIVE_SHA256 = "bcf3cf301a79e42d330128ffb52d4cf615bd1d30c10a92d9d8d14f2bb4fcd9bf"
PROBE_TIMEOUT_SECONDS = 10


def file_hash(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def checked_tool(path):
    value = path.stat(follow_symlinks=False)
    if (not stat.S_ISREG(value.st_mode) or value.st_uid != os.getuid()
            or value.st_mode & (stat.S_ISUID | stat.S_ISGID)
            or not path.resolve().is_relative_to(WORK.resolve())):
        raise RuntimeError("Candidate must be an ordinary-user regular file in the source workspace")


def construct(argv, directory, name):
    # A fixture constructor owns its completion across observer interruption.
    # These are private regular files; no constructor receives a device path.
    with (directory / f"{name}.stdout").open("xb") as output, \
            (directory / f"{name}.stderr").open("xb") as error:
        process = subprocess.Popen(argv, env=ENV, stdin=subprocess.DEVNULL,
                                   stdout=output, stderr=error, start_new_session=True)
        code = process.wait()
    if code:
        raise RuntimeError(f"Fixture constructor {name} exited {code}; logs retained at {directory}")


def patch_volume(descriptor, kind):
    for position, original, decoded, offset, usa_offset, usa_count, sector in volume_records(descriptor):
        if kind == "dirty-flag":
            struct.pack_into("<H", decoded, offset, 1)
        elif kind == "unsupported-flags":
            struct.pack_into("<H", decoded, offset, 0x0040)
        elif kind == "unsupported-version":
            decoded[offset - 2:offset] = b"\x04\x00"
        else:
            raise RuntimeError("Unexpected volume fixture kind")
        encoded = bytearray(decoded)
        for index in range(1, usa_count):
            end = index * sector - 2
            encoded[usa_offset + 2 * index:usa_offset + 2 * index + 2] = decoded[end:end + 2]
            encoded[end:end + 2] = original[usa_offset:usa_offset + 2]
        if os.pwrite(descriptor, encoded, position) != len(encoded):
            raise RuntimeError("Short private fixture write")


def corrupt_logfile(descriptor):
    """Change only the first sector of the owned fixture's $LogFile data run."""
    boot = os.pread(descriptor, 512, 0)
    cluster = struct.unpack_from("<H", boot, 11)[0] * boot[13]
    exponent = struct.unpack_from("<b", boot, 64)[0]
    record_size = (1 << -exponent) if exponent < 0 else exponent * cluster
    position = struct.unpack_from("<Q", boot, 48)[0] * cluster + 2 * record_size
    record = bytearray(os.pread(descriptor, record_size, position))
    if len(record) != record_size or record[:4] != b"FILE":
        raise RuntimeError("Invalid private logfile record")
    usa_offset, usa_count = struct.unpack_from("<HH", record, 4)
    if usa_count != record_size // 512 + 1 or not 8 <= usa_offset < 480:
        raise RuntimeError("Unexpected private logfile update sequence")
    marker = record[usa_offset:usa_offset + 2]
    for index in range(1, usa_count):
        end = index * 512 - 2
        if record[end:end + 2] != marker:
            raise RuntimeError("Private logfile update sequence mismatch")
        record[end:end + 2] = record[usa_offset + 2 * index:usa_offset + 2 * index + 2]
    cursor = struct.unpack_from("<H", record, 20)[0]
    used = struct.unpack_from("<I", record, 24)[0]
    if not 48 <= cursor < used <= record_size:
        raise RuntimeError("Invalid private logfile attribute bounds")
    while cursor + 8 <= used:
        kind, length = struct.unpack_from("<II", record, cursor)
        if kind == 0xFFFFFFFF:
            break
        if length < 24 or length % 8 or cursor + length > used:
            raise RuntimeError("Invalid private logfile attribute length")
        if kind == 0x80 and record[cursor + 9] == 0:
            if record[cursor + 8] != 1 or length < 64:
                raise RuntimeError("Expected nonresident private logfile")
            relative = struct.unpack_from("<H", record, cursor + 32)[0]
            if relative < 64 or relative + 1 >= length:
                raise RuntimeError("Invalid private logfile runlist offset")
            mapping = cursor + relative
            length_bytes = record[mapping] & 15
            offset_bytes = record[mapping] >> 4
            if (not 1 <= length_bytes <= 8 or not 1 <= offset_bytes <= 8
                    or relative + 1 + length_bytes + offset_bytes > length):
                raise RuntimeError("Invalid private logfile mapping pair")
            run_length = int.from_bytes(record[mapping + 1:mapping + 1 + length_bytes], "little")
            lcn = int.from_bytes(record[mapping + 1 + length_bytes:
                                        mapping + 1 + length_bytes + offset_bytes], "little", signed=True)
            offset = lcn * cluster
            if run_length < 1 or not 512 <= offset <= IMAGE_BYTES - 512:
                raise RuntimeError("Private logfile mapping escapes fixture")
            if os.pread(descriptor, 512, offset) != bytes([255]) * 512:
                raise RuntimeError("Expected fresh empty private logfile")
            if os.pwrite(descriptor, b"BAD!" + bytes(508), offset) != 512:
                raise RuntimeError("Short private logfile patch")
            return offset
        cursor += length
    raise RuntimeError("Missing private logfile data")


def root_logged_stream(descriptor, name):
    """Decode only this fresh fixture's direct root record and one simple stream.

    This independent fixture oracle refuses alternate geometry, attribute lists,
    sparse/multiple runs, or layout drift instead of pretending to be an NTFS
    implementation. The health probe itself still uses the pinned library.
    """
    boot = os.pread(descriptor, 512, 0)
    if (len(boot) != 512 or boot[3:11] != b"NTFS    "
            or boot[510:] != b"\x55\xaa" or struct.unpack_from("<H", boot, 11)[0] != 512
            or boot[13] != 8 or struct.unpack_from("<b", boot, 64)[0] != -10):
        raise RuntimeError("Unexpected owned TXF fixture geometry")
    record_size, sector, cluster = 1024, 512, 4096
    # In this freshly made layout the first $MFT records are contiguous. At
    # 4096-byte clusters $MFTMirr covers records 0..3, not root record 5.
    position = struct.unpack_from("<Q", boot, 48)[0] * cluster + 5 * record_size
    if not sector <= position <= IMAGE_BYTES - record_size:
        raise RuntimeError("Owned root record escapes fixture")
    raw = os.pread(descriptor, record_size, position)
    if (len(raw) != record_size or raw[:4] != b"FILE"
            or struct.unpack_from("<I", raw, 44)[0] != 5
            or struct.unpack_from("<Q", raw, 32)[0] != 0
            or struct.unpack_from("<H", raw, 22)[0] != 3
            or struct.unpack_from("<I", raw, 28)[0] != record_size):
        raise RuntimeError("Unexpected owned root record identity")
    usa_offset, usa_count = struct.unpack_from("<HH", raw, 4)
    if usa_count != 3 or not 8 <= usa_offset <= sector - 2 - usa_count * 2:
        raise RuntimeError("Invalid owned root update sequence bounds")
    decoded = bytearray(raw)
    marker = raw[usa_offset:usa_offset + 2]
    for index in range(1, usa_count):
        end = index * sector - 2
        if raw[end:end + 2] != marker:
            raise RuntimeError("Owned root update sequence mismatch")
        decoded[end:end + 2] = raw[usa_offset + 2 * index:usa_offset + 2 * index + 2]
    cursor = struct.unpack_from("<H", decoded, 20)[0]
    used = struct.unpack_from("<I", decoded, 24)[0]
    if not 48 <= cursor < used <= record_size or cursor % 8:
        raise RuntimeError("Invalid owned root attribute bounds")
    matches = []
    previous = 0
    while cursor + 8 <= used:
        kind, length = struct.unpack_from("<II", decoded, cursor)
        if kind == 0xFFFFFFFF:
            break
        if (kind < previous or kind == 0x20 or length < 24 or length % 8
                or cursor + length > used):
            raise RuntimeError("Unsupported owned root attribute layout")
        previous = kind
        name_length = decoded[cursor + 9]
        name_offset = struct.unpack_from("<H", decoded, cursor + 10)[0]
        if name_length and (name_offset < 24 or name_offset + name_length * 2 > length):
            raise RuntimeError("Owned root stream name out of bounds")
        raw_name = bytes(decoded[cursor + name_offset:cursor + name_offset + name_length * 2])
        if kind == 0x100 and raw_name == name.encode("utf-16-le"):
            matches.append((cursor, length, name_offset))
        cursor += length
    if cursor + 4 > used or struct.unpack_from("<I", decoded, cursor)[0] != 0xFFFFFFFF:
        raise RuntimeError("Owned root attribute end missing")
    if len(matches) != 1:
        raise RuntimeError("Expected exactly one owned root logged stream")
    cursor, length, name_offset = matches[0]
    nonresident = decoded[cursor + 8]
    flags = struct.unpack_from("<H", decoded, cursor + 12)[0]
    details = {"rootRecord": 5, "rootRecordOffset": position, "attributeType": 0x100,
               "attributeOffset": cursor, "attributeBytes": length, "attributeName": name,
               "nonresident": nonresident, "attributeFlags": flags}
    if nonresident == 0:
        size, offset = struct.unpack_from("<IH", decoded, cursor + 16)
        if offset < name_offset + len(raw_name) or offset + size > length:
            raise RuntimeError("Owned resident logged stream escapes attribute")
        payload = bytes(decoded[cursor + offset:cursor + offset + size])
    elif nonresident == 1:
        if length < 64:
            raise RuntimeError("Short owned nonresident logged stream")
        lowest, highest = struct.unpack_from("<QQ", decoded, cursor + 16)
        mapping_offset = struct.unpack_from("<H", decoded, cursor + 32)[0]
        allocated, size, initialized = struct.unpack_from("<QQQ", decoded, cursor + 40)
        if (lowest != 0 or highest != 0 or allocated != cluster or size != cluster
                or initialized != size or mapping_offset < max(64, name_offset + len(raw_name))
                or mapping_offset + 2 > length):
            raise RuntimeError("Unexpected owned nonresident logged stream sizes")
        mapping = cursor + mapping_offset
        run_bytes, offset_bytes = decoded[mapping] & 15, decoded[mapping] >> 4
        end = mapping + 1 + run_bytes + offset_bytes
        if not 1 <= run_bytes <= 8 or not 1 <= offset_bytes <= 8 or end >= cursor + length:
            raise RuntimeError("Invalid owned logged stream mapping bounds")
        run_length = int.from_bytes(decoded[mapping + 1:mapping + 1 + run_bytes], "little")
        lcn = int.from_bytes(decoded[mapping + 1 + run_bytes:end], "little", signed=True)
        if run_length != 1 or decoded[end] != 0 or not 1 <= lcn < IMAGE_BYTES // cluster:
            raise RuntimeError("Unexpected owned logged stream runlist")
        payload = os.pread(descriptor, size, lcn * cluster)
        if len(payload) != size:
            raise RuntimeError("Short owned logged stream payload")
        details.update(dataRunOffset=lcn * cluster, allocatedBytes=allocated,
                       compressionUnit=decoded[cursor + 34])
    else:
        raise RuntimeError("Invalid owned logged stream residency")
    details.update(dataBytes=size, dataSHA256=hashlib.sha256(payload).hexdigest())
    return position, raw, decoded, usa_offset, usa_count, cursor, name_offset, details, payload


def establish_txf_fixture(descriptor, kind, expected_payload):
    original = root_logged_stream(descriptor, "$TXF_DATX")
    position, raw, decoded, usa_offset, usa_count, cursor, name_offset, before, payload = original
    nonresident = kind != "txf-resident"
    if before["nonresident"] != int(nonresident) or before["attributeFlags"] != 0 or payload != expected_payload:
        raise RuntimeError("Constructor did not establish intended logged stream")
    name_start = cursor + name_offset
    decoded[name_start:name_start + 18] = "$TXF_DATA".encode("utf-16-le")
    if kind == "txf-malformed":
        # This preserves valid MFT bounds and runlist but makes attr_open fail
        # EIO: ATTR_IS_COMPRESSED requires a nonzero compression unit.
        if before["compressionUnit"] != 0:
            raise RuntimeError("Expected uncompressed fixture stream")
        struct.pack_into("<H", decoded, cursor + 12, 1)
    encoded = bytearray(decoded)
    for index in range(1, usa_count):
        end = index * 512 - 2
        encoded[usa_offset + 2 * index:usa_offset + 2 * index + 2] = decoded[end:end + 2]
        encoded[end:end + 2] = raw[usa_offset:usa_offset + 2]
    changed = [i for i, (a, b) in enumerate(zip(raw, encoded)) if a != b]
    expected_changed = [name_start + 16]
    if kind == "txf-malformed":
        expected_changed += [cursor + 12]
    if sorted(changed) != sorted(expected_changed):
        raise RuntimeError("TXF fixture patch would alter unexpected metadata bytes")
    if os.pwrite(descriptor, encoded, position) != len(encoded):
        raise RuntimeError("Short owned TXF fixture write")
    *_, after, payload_after = root_logged_stream(descriptor, "$TXF_DATA")
    if (payload_after != expected_payload or after["nonresident"] != int(nonresident)
            or after["attributeFlags"] != (1 if kind == "txf-malformed" else 0)):
        raise RuntimeError("Final owned TXF fixture verification failed")
    return {"beforeRename": before, "afterRename": after,
            "changedImageByteOffsets": [position + i for i in changed],
            "payloadPreserved": True, "noWritableToolOpenedAfterRename": True}


def run_probe(binary, directory, descriptor, *, arguments=()):
    output_path, error_path = directory / "probe.stdout", directory / "probe.stderr"
    with output_path.open("xb") as output, error_path.open("xb") as errors:
        actions = []
        passed_descriptor = None
        if descriptor is not None:
            # Darwin can retain CLOEXEC for a same-number dup2 spawn action.
            # Always duplicate from a distinct number into the fixed fd 3 slot.
            passed_descriptor = os.dup(descriptor)
            actions.append((os.POSIX_SPAWN_DUP2, passed_descriptor, 3))
        actions += [(os.POSIX_SPAWN_DUP2, output.fileno(), 1),
                    (os.POSIX_SPAWN_DUP2, errors.fileno(), 2)]
        if descriptor is None:
            actions.append((os.POSIX_SPAWN_CLOSE, 3))
        try:
            pid = os.posix_spawn(str(binary), [str(binary), *arguments], ENV, file_actions=actions)
        finally:
            if passed_descriptor is not None:
                os.close(passed_descriptor)
        deadline = time.monotonic() + PROBE_TIMEOUT_SECONDS
        while True:
            completed, wait_status = os.waitpid(pid, os.WNOHANG)
            if completed:
                break
            if time.monotonic() >= deadline:
                # Only this read-only inspector may be terminated. Fixture
                # formatter/copier constructors retain their completion policy.
                os.kill(pid, signal.SIGKILL)
                os.waitpid(pid, 0)
                raise TimeoutError("Read-only health inspector exceeded its bounded runtime")
            time.sleep(0.02)
    code = os.waitstatus_to_exitcode(wait_status)
    with output_path.open("rb") as output:
        raw = output.read(16385)
    if len(raw) > 16384:
        raise RuntimeError("Probe output exceeds qualification bound")
    with error_path.open("r", errors="replace") as errors:
        stderr = errors.read(8192)
    return code, json.loads(raw), stderr


def run_case(binary, directory, kind, expected, formatter, copier):
    case = directory / kind
    case.mkdir(mode=0o700)
    image = case / "fixture.raw"
    fd = os.open(image, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    construction = {"kind": kind, "synthetic": True}
    try:
        os.ftruncate(fd, IMAGE_BYTES)
        info = os.fstat(fd)
        identity = (info.st_dev, info.st_ino)
        checked_fixture(image, fd, identity)
        construct([str(formatter), "--force", "--quick", "--sector-size", "512",
                   "--partition-start", "0", "--heads", "0", "--sectors-per-track", "0",
                   "--label", "READONLY_HEALTH", str(image)], case, "format")
        checked_fixture(image, fd, identity)
        if kind in ("dirty-flag", "unsupported-flags", "unsupported-version"):
            patch_volume(fd, kind)
        elif kind.startswith("txf-"):
            payload = bytes(i % 251 for i in range(32 if kind == "txf-resident" else 4096))
            source = case / "txf-payload.bin"
            with source.open("xb") as output:
                output.write(payload)
            construct([str(copier), "-i", "-a", "0x100", "-N", "$TXF_DATX",
                       str(image), str(source), "5"], case, "txf-copy")
            checked_fixture(image, fd, identity)
            construction["txfFixture"] = establish_txf_fixture(fd, kind, payload)
        elif kind.startswith("hiber-"):
            payload = {"hiber-lower": b"hibr" + bytes(4092),
                       "hiber-upper": b"HIBR" + bytes(4092),
                       "hiber-uppercase-name": b"hibr" + bytes(4092),
                       "hiber-short": b"hibr",
                       "hiber-unknown": b"wake" + bytes(4092),
                       "hiber-zero": bytes(4096)}[kind]
            source = case / "hiber-header.bin"
            with source.open("xb") as output:
                output.write(payload)
            target = "/HIBERFIL.SYS" if kind == "hiber-uppercase-name" else "/hiberfil.sys"
            construct([str(copier), str(image), str(source), target], case, "hiber-copy")
            construction.update(hiberBytes=len(payload), hiberSHA256=hashlib.sha256(payload).hexdigest())
        elif kind == "bitlocker-signature":
            os.pwrite(fd, b"-FVE-FS-", 3)
        elif kind == "bad-boot":
            os.pwrite(fd, b"UNKNOWN!", 3)
        elif kind == "corrupt-metadata":
            boot = os.pread(fd, 512, 0)
            cluster = struct.unpack_from("<H", boot, 11)[0] * boot[13]
            mft = struct.unpack_from("<Q", boot, 48)[0] * cluster
            os.pwrite(fd, b"BAD!", mft)
        elif kind == "corrupt-logfile":
            construction["logfilePatchOffset"] = corrupt_logfile(fd)
        checked_fixture(image, fd, identity)
        os.fsync(fd)
    finally:
        os.close(fd)
    fd = os.open(image, os.O_NOFOLLOW | (os.O_RDWR if kind == "reject-readwrite" else os.O_RDONLY))
    try:
        checked_fixture(image, fd, identity)
        before = image_hash(fd)
        code, report, stderr = run_probe(binary, case, fd,
                                        arguments=("/unaccepted/path",) if kind == "reject-argument" else ())
        checked_fixture(image, fd, identity)
        after = image_hash(fd)
    finally:
        os.close(fd)
    passed = (report["status"] == expected and report["productionWriteEligible"] is False
              and report["writeAttempts"] == 0 and before == after
              and report["schemaVersion"] == 2 and report["probeKind"] == "readonly-owned-file-v2"
              and code == (2 if kind.startswith("reject-") else 0))
    if kind.startswith("txf-") or kind == "clean":
        expected_txf = {"clean": "absent", "txf-resident": "resident",
                        "txf-nonresident": "nonresident", "txf-malformed": "unknown"}[kind]
        passed = passed and report["txfData"] == expected_txf
        if kind == "txf-nonresident":
            passed = passed and report["reason"] == "root-txf-data-nonresident"
        elif kind == "txf-malformed":
            passed = passed and report["reason"] == "root-txf-data-unknown"
    if kind == "hiber-unknown":
        passed = passed and report["upstreamHibernationResult"] == 0 and report["hibernation"] == "unknown"
    return {"case": kind, "passed": passed, "construction": construction,
            "imagePath": str(image), "beforeSHA256": before, "afterSHA256": after,
            "imageUnchanged": before == after, "exitCode": code, "report": report, "stderr": stderr}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-readonly-health", action="store_true", required=True)
    parser.parse_args()
    if os.getuid() == 0 or os.geteuid() != os.getuid() or os.getegid() != os.getgid():
        raise SystemExit("Refusing root or mismatched credentials")
    if WORK.is_symlink() or SOURCE.is_symlink():
        raise SystemExit("Refusing symlink source workspace")
    archive = WORK / "ntfs-3g_ntfsprogs-2026.9.18.tgz"
    if file_hash(archive) != ARCHIVE_SHA256:
        raise SystemExit("Unexpected recorded upstream archive")
    library = SOURCE / "libntfs-3g/.libs/libntfs-3g.a"
    formatter = SOURCE / "ntfsprogs/mkntfs"
    copier = SOURCE / "ntfsprogs/ntfscp"
    for path in (library, formatter, copier):
        checked_tool(path)
    directory = Path(tempfile.mkdtemp(prefix="readonly-health-", dir=WORK))
    binary = directory / "readonly-health-probe"
    probe_source = HERE / "readonly_health_probe.c"
    compile_command = ["/usr/bin/clang", "-std=c17", "-Wall", "-Wextra", "-Werror",
                       "-mmacosx-version-min=27.0", "-DHAVE_CONFIG_H",
                       "-I", str(SOURCE), "-I", str(SOURCE / "include/ntfs-3g"),
                       str(probe_source), str(library), "-liconv", "-licucore",
                       "-framework", "CoreFoundation", "-o", str(binary)]
    subprocess.run(compile_command, env=ENV, check=True)
    cases = [("clean", "clean-synthetic-subset"), ("txf-resident", "clean-synthetic-subset"),
             ("txf-nonresident", "refused-unsupported"), ("txf-malformed", "unknown"),
             ("dirty-flag", "refused-dirty"),
             ("hiber-lower", "refused-hibernated"), ("hiber-upper", "refused-hibernated"),
             ("hiber-uppercase-name", "refused-hibernated"),
             ("hiber-short", "refused-hibernated"), ("hiber-unknown", "unknown"),
             ("hiber-zero", "clean-synthetic-subset"),
             ("unsupported-version", "refused-unsupported"),
             ("unsupported-flags", "refused-unsupported"),
             ("bitlocker-signature", "refused-encrypted"), ("bad-boot", "unknown"),
             ("corrupt-metadata", "unknown"), ("corrupt-logfile", "refused-logfile"),
             ("reject-readwrite", "invalid-descriptor"), ("reject-argument", "invalid-descriptor")]
    record = {"schemaVersion": 2, "status": "started", "engineVersion": "2026.9.18",
              "probeKind": "readonly-owned-file-v2", "probeTimeoutSeconds": PROBE_TIMEOUT_SECONDS,
              "recordedUpstreamTagCommit": "a784bbad0f3af595146427f27ed85ce0ea7e4257",
              "sourceArchiveSHA256": ARCHIVE_SHA256, "startedAtUTC": datetime.now(timezone.utc).isoformat(),
              "userID": os.getuid(), "groupID": os.getgid(), "architecture": platform.machine(),
              "operatingSystemBuild": subprocess.check_output(["/usr/bin/sw_vers", "-buildVersion"], env=ENV, text=True).strip(),
              "physicalDeviceTouched": False, "filesystemMounted": False,
              "installedArtifactsChanged": False, "productionWritingEnabled": False,
              "realWindowsUnsafeStateQualified": False, "resultsDirectory": str(directory),
              "artifactSHA256": {"probe": file_hash(binary), "probeSource": file_hash(probe_source),
                                  "harness": file_hash(Path(__file__)), "staticLibrary": file_hash(library),
                                  "formatter": file_hash(formatter), "copier": file_hash(copier),
                                  "volumeSource": file_hash(SOURCE / "libntfs-3g/volume.c"),
                                  "logfileSource": file_hash(SOURCE / "libntfs-3g/logfile.c"),
                                  "fixtureDecoder": file_hash(HERE / "unsafe_state_probe.py")},
              "probeDependencies": subprocess.check_output(["/usr/bin/otool", "-L", str(binary)], env=ENV, text=True),
              "limits": ["Owned synthetic regular images only; no device or kernel/FUSE proof.",
                         "A clean result covers inspected metadata only, never writable admission.",
                         "BitLocker boot marker detection does not establish absence of encryption or EFS.",
                         "No real Windows dirty log, fast-start, hibernation, encryption or round-trip qualification.",
                         "The upstream logfile routine inspects restart pages, not every log record.",
                         "The static archive is identified by hash; no claim that it was rebuilt in this run."],
              "cases": []}
    try:
        for kind, expected in cases:
            item = run_case(binary, directory, kind, expected, formatter, copier)
            record["cases"].append(item)
            print(json.dumps({"case": kind, "passed": item["passed"],
                              "status": item["report"]["status"], "imageUnchanged": item["imageUnchanged"]}), flush=True)
            if not item["passed"]:
                raise RuntimeError(f"Unexpected owned-image probe result for {kind}")
        for kind in ("reject-directory", "reject-missing-descriptor"):
            case = directory / kind
            case.mkdir(mode=0o700)
            fd = os.open(case, os.O_RDONLY) if kind == "reject-directory" else None
            try:
                code, report, stderr = run_probe(binary, case, fd)
            finally:
                if fd is not None:
                    os.close(fd)
            passed = code == 2 and report["status"] == "invalid-descriptor" and report["writeAttempts"] == 0
            record["cases"].append({"case": kind, "passed": passed, "exitCode": code, "report": report, "stderr": stderr})
            if not passed:
                raise RuntimeError(f"Descriptor rejection failed for {kind}")
        record["status"] = "passed-owned-readonly-health-subset"
    except BaseException as error:
        record.update(status="blocked-or-failed", error=str(error))
        raise
    finally:
        record["completedAtUTC"] = datetime.now(timezone.utc).isoformat()
        result = directory / "result.json"
        result.write_text(json.dumps(record, indent=2) + "\n")
        print(json.dumps({"status": record["status"], "caseCount": len(record["cases"]),
                          "resultPath": str(result), "resultSHA256": file_hash(result)}), flush=True)


if __name__ == "__main__":
    main()
