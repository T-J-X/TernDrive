#!/usr/bin/env python3
"""Opt-in bounded MFT feature-header inventory on newly owned regular files only.

No target argument, mounts, root execution, installed changes or production write
admission. Marker fixtures are deliberately synthetic, not valid EFS/WOF files.
"""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import platform
import struct
import subprocess
import tempfile

from qualify_readonly_health import (
    ARCHIVE_SHA256, ENV, HERE, SOURCE, WORK, checked_tool, construct, file_hash, run_probe,
)
from unsafe_state_probe import IMAGE_BYTES, checked_fixture, image_hash


def decode_record(raw):
    if len(raw) != 1024 or raw[:4] != b"FILE":
        raise RuntimeError("Unexpected owned MFT record")
    decoded = bytearray(raw)
    usa, count = struct.unpack_from("<HH", raw, 4)
    if count != 3 or not 8 <= usa <= 504:
        raise RuntimeError("Invalid owned update sequence")
    marker = raw[usa:usa + 2]
    for index in range(1, count):
        end = index * 512 - 2
        if raw[end:end + 2] != marker:
            raise RuntimeError("Owned update-sequence mismatch")
        decoded[end:end + 2] = raw[usa + 2 * index:usa + 2 * index + 2]
    return decoded


def attributes(record):
    cursor = struct.unpack_from("<H", record, 20)[0]
    used = struct.unpack_from("<I", record, 24)[0]
    if not 48 <= cursor < used <= len(record) or cursor % 8:
        raise RuntimeError("Invalid owned attribute bounds")
    while cursor + 4 <= used:
        kind = struct.unpack_from("<I", record, cursor)[0]
        if kind == 0xFFFFFFFF:
            return
        if cursor + 24 > used:
            raise RuntimeError("Short owned attribute")
        length = struct.unpack_from("<I", record, cursor + 4)[0]
        if length < 24 or length % 8 or cursor + length > used:
            raise RuntimeError("Invalid owned attribute length")
        yield cursor, kind, length
        cursor += length
    raise RuntimeError("Missing owned end attribute")


def resident_value(record, cursor, length):
    size, offset = struct.unpack_from("<IH", record, cursor + 16)
    if record[cursor + 8] or offset < 24 or offset + size > length:
        raise RuntimeError("Expected bounded owned resident attribute")
    return cursor + offset, size


def locate_user_record(descriptor):
    """Independent narrow oracle: follow this fixture's $MFT runs, find one name."""
    boot = os.pread(descriptor, 512, 0)
    if (boot[3:11] != b"NTFS    " or struct.unpack_from("<H", boot, 11)[0] != 512
            or boot[13] != 8 or struct.unpack_from("<b", boot, 64)[0] != -10):
        raise RuntimeError("Unexpected owned inventory geometry")
    first = struct.unpack_from("<Q", boot, 48)[0] * 4096
    record = decode_record(os.pread(descriptor, 1024, first))
    data = [(offset, length) for offset, kind, length in attributes(record)
            if kind == 0x80 and record[offset + 9] == 0]
    if len(data) != 1:
        raise RuntimeError("Expected one owned MFT data runlist")
    cursor, length = data[0]
    if record[cursor + 8] != 1 or length < 64:
        raise RuntimeError("Expected owned nonresident MFT")
    size, initialized = struct.unpack_from("<QQ", record, cursor + 48)
    if size != initialized or not 1024 <= size <= 131072 * 1024 or size % 1024:
        raise RuntimeError("Unexpected owned MFT size")
    mapping = cursor + struct.unpack_from("<H", record, cursor + 32)[0]
    if not cursor + 64 <= mapping < cursor + length:
        raise RuntimeError("Invalid owned MFT mapping offset")
    runs, logical, previous_lcn = [], 0, 0
    while mapping < cursor + length and record[mapping]:
        count_bytes, delta_bytes = record[mapping] & 15, record[mapping] >> 4
        end = mapping + 1 + count_bytes + delta_bytes
        if not 1 <= count_bytes <= 8 or not 1 <= delta_bytes <= 8 or end >= cursor + length:
            raise RuntimeError("Unsupported owned MFT mapping")
        clusters = int.from_bytes(record[mapping + 1:mapping + 1 + count_bytes], "little")
        previous_lcn += int.from_bytes(record[mapping + 1 + count_bytes:end], "little", signed=True)
        if clusters < 1 or previous_lcn < 1 or (previous_lcn + clusters) * 4096 > IMAGE_BYTES:
            raise RuntimeError("Owned MFT run escapes image")
        runs.append((logical, logical + clusters * 4096, previous_lcn * 4096))
        logical += clusters * 4096
        mapping = end
    if mapping >= cursor + length or record[mapping] != 0 or logical < size:
        raise RuntimeError("Incomplete owned MFT mapping")
    matches = []
    for number in range(16, size // 1024):
        position = number * 1024
        spans = [run for run in runs if run[0] <= position and position + 1024 <= run[1]]
        if len(spans) != 1:
            raise RuntimeError("Unsupported split owned MFT record")
        start, _, offset = spans[0]
        offset += position - start
        raw = os.pread(descriptor, 1024, offset)
        if raw[:4] != b"FILE" or not struct.unpack_from("<H", raw, 22)[0] & 1:
            continue
        decoded = decode_record(raw)
        for attr, kind, attr_size in attributes(decoded):
            if kind != 0x30:
                continue
            value, value_size = resident_value(decoded, attr, attr_size)
            if value_size < 66 or 66 + decoded[value + 64] * 2 > value_size:
                raise RuntimeError("Invalid owned filename bounds")
            name = bytes(decoded[value + 66:value + 66 + decoded[value + 64] * 2]).decode("utf-16-le")
            if name == "inventory.bin":
                matches.append((number, offset, raw, decoded))
    if len(matches) != 1:
        raise RuntimeError("Expected exactly one independently identified owned user file")
    return matches[0]


def patch_marker(descriptor, kind):
    number, position, raw, decoded = locate_user_record(descriptor)
    candidates = list(attributes(decoded))
    wanted = 0x10 if kind in ("efs-file", "reparse-file", "attribute-list") else 0x80
    selected = [(offset, length) for offset, attr, length in candidates if attr == wanted]
    if len(selected) != 1:
        raise RuntimeError("Ambiguous owned attribute to patch")
    cursor, length = selected[0]
    if kind == "efs-file" or kind == "reparse-file":
        value, size = resident_value(decoded, cursor, length)
        if size < 36:
            raise RuntimeError("Short owned standard information")
        original = struct.unpack_from("<I", decoded, value + 32)[0]
        struct.pack_into("<I", decoded, value + 32, original | (0x4000 if kind == "efs-file" else 0x400))
    elif kind == "efs-data":
        struct.pack_into("<H", decoded, cursor + 12, 0x4000)
    elif kind == "compressed-data":
        struct.pack_into("<H", decoded, cursor + 12, 1)
    elif kind == "attribute-list":
        # Preserve sorted header bounds, but deliberately do not invent a valid
        # attribute-list payload. Feature discovery cannot certify contents.
        struct.pack_into("<I", decoded, cursor, 0x20)
    elif kind == "extension-record":
        struct.pack_into("<Q", decoded, 32, 5 | (1 << 48))
    elif kind == "corrupt-user-attribute":
        struct.pack_into("<I", decoded, cursor + 4, 0xFFFFFFF8)
    elif kind == "unknown-attribute":
        struct.pack_into("<I", decoded, cursor, 0x110)
    elif kind == "corrupt-user-record":
        decoded[:4] = b"BAD!"
    else:
        raise RuntimeError("Unexpected marker patch")
    encoded = bytearray(decoded)
    usa, count = struct.unpack_from("<HH", raw, 4)
    for index in range(1, count):
        end = index * 512 - 2
        encoded[usa + 2 * index:usa + 2 * index + 2] = decoded[end:end + 2]
        encoded[end:end + 2] = raw[usa:usa + 2]
    changed = [index for index, pair in enumerate(zip(raw, encoded)) if pair[0] != pair[1]]
    if not changed or os.pwrite(descriptor, encoded, position) != len(encoded):
        raise RuntimeError("Owned marker patch failed")
    return {"mftRecord": number, "recordOffset": position,
            "changedImageByteOffsets": [position + index for index in changed],
            "syntheticMarkerOnly": True, "noWritableToolOpenedAfterPatch": True}


def build_probe(source, output):
    command = ["/usr/bin/clang", "-std=c17", "-Wall", "-Wextra", "-Werror",
               "-mmacosx-version-min=27.0", "-DHAVE_CONFIG_H", "-I", str(SOURCE),
               "-I", str(SOURCE / "include/ntfs-3g"), str(source),
               str(SOURCE / "libntfs-3g/.libs/libntfs-3g.a"), "-liconv", "-licucore",
               "-framework", "CoreFoundation", "-o", str(output)]
    subprocess.run(command, env=ENV, check=True)


def run_case(directory, binary, health_binary, kind, expected, marker):
    case = directory / kind
    case.mkdir(mode=0o700)
    image = case / "fixture.raw"
    fd = os.open(image, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    construction = {"synthetic": True}
    try:
        os.ftruncate(fd, IMAGE_BYTES)
        info = os.fstat(fd)
        identity = (info.st_dev, info.st_ino)
        checked_fixture(image, fd, identity)
        construct([str(SOURCE / "ntfsprogs/mkntfs"), "--force", "--quick", "--sector-size", "512",
                   "--partition-start", "0", "--heads", "0", "--sectors-per-track", "0",
                   "--label", "MFT_INVENTORY", str(image)], case, "format")
        if kind not in ("clean", "reject-readwrite", "reject-argument"):
            payload = case / "payload.bin"
            payload.write_bytes(bytes(index % 251 for index in range(4096)))
            construct([str(SOURCE / "ntfsprogs/ntfscp"), str(image), str(payload), "/inventory.bin"], case, "populate")
            number, *_ = locate_user_record(fd)
            if kind in ("wof-tag", "unknown-reparse", "nonresident-reparse", "logged-stream"):
                tag = 0x80000017 if kind != "unknown-reparse" else 0xDEAD0017
                value = struct.pack("<IHH", tag, 4, 0) + bytes(4)
                if kind == "nonresident-reparse":
                    value += bytes(4096 - len(value))
                extra = case / "feature.bin"
                extra.write_bytes(value)
                args = [str(SOURCE / "ntfsprogs/ntfscp"), "-i", "-a",
                        "0x100" if kind == "logged-stream" else "0xc0"]
                if kind == "logged-stream":
                    args += ["-N", "$UNQUALIFIED"]
                construct([*args, str(image), str(extra), str(number)], case, "add-feature")
                construction.update(mftRecord=number, syntheticTag=tag)
            elif kind != "populated":
                construction.update(patch_marker(fd, kind))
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
        health_case = case / "health"
        health_case.mkdir(mode=0o700)
        health_code, health, health_stderr = run_probe(health_binary, health_case, fd)
        checked_fixture(image, fd, identity)
        after = image_hash(fd)
    finally:
        os.close(fd)
    passed = (report["status"] == expected and report["productionWriteEligible"] is False
              and report["conservativeWritableHealth"] == "unknown" and report["writeAttempts"] == 0
              and report["schemaVersion"] == 1 and before == after
              and health["writeAttempts"] == 0 and health["productionWriteEligible"] is False
              and code == (2 if kind.startswith("reject-") else 0))
    if marker:
        passed = passed and report[marker] > 0
    if expected in ("features-observed", "inspected-synthetic-subset"):
        passed = passed and report["allocatedRecordTraversalComplete"] and report["allocatedRecords"] == report["scannedRecords"]
    else:
        passed = passed and not report["allocatedRecordTraversalComplete"]
    return {"case": kind, "passed": passed, "construction": construction, "imagePath": str(image),
            "beforeSHA256": before, "afterSHA256": after, "imageUnchanged": before == after,
            "exitCode": code, "report": report, "stderr": stderr,
            "schema2HealthProbe": {"exitCode": health_code, "report": health, "stderr": health_stderr}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-owned-readonly-feature-inventory", action="store_true", required=True)
    parser.parse_args()
    if os.getuid() == 0 or os.geteuid() != os.getuid() or os.getegid() != os.getgid():
        raise SystemExit("Refusing root or mismatched credentials")
    if WORK.is_symlink() or SOURCE.is_symlink() or file_hash(WORK / "ntfs-3g_ntfsprogs-2026.9.18.tgz") != ARCHIVE_SHA256:
        raise SystemExit("Unexpected source workspace or upstream archive")
    for path in (SOURCE / "libntfs-3g/.libs/libntfs-3g.a", SOURCE / "ntfsprogs/mkntfs", SOURCE / "ntfsprogs/ntfscp"):
        checked_tool(path)
    directory = Path(tempfile.mkdtemp(prefix="readonly-mft-inventory-", dir=WORK))
    binary, health_binary = directory / "inventory-probe", directory / "health-probe"
    build_probe(HERE / "readonly_feature_inventory.c", binary)
    build_probe(HERE / "readonly_health_probe.c", health_binary)
    cases = [("clean", "inspected-synthetic-subset", None), ("populated", "inspected-synthetic-subset", None),
             ("efs-file", "features-observed", "encryptedFileMarkers"),
             ("efs-data", "features-observed", "encryptedAttributeMarkers"),
             ("compressed-data", "features-observed", "compressedAttributeMarkers"),
             ("attribute-list", "features-observed", "attributeLists"),
             ("reparse-file", "features-observed", "reparseFileMarkers"),
             ("wof-tag", "features-observed", "wofTagMarkers"),
             ("unknown-reparse", "features-observed", "unqualifiedReparseTags"),
             ("nonresident-reparse", "features-observed", "unqualifiedReparseTags"),
             ("logged-stream", "features-observed", "loggedUtilityStreams"),
             ("extension-record", "features-observed", "extensionRecords"),
             ("unknown-attribute", "features-observed", "unknownAttributeTypes"),
             ("corrupt-user-record", "unknown", None), ("corrupt-user-attribute", "unknown", None),
             ("reject-readwrite", "invalid-descriptor", None), ("reject-argument", "invalid-descriptor", None)]
    record = {"schemaVersion": 1, "status": "started", "startedAtUTC": datetime.now(timezone.utc).isoformat(),
              "userID": os.getuid(), "architecture": platform.machine(),
              "operatingSystemBuild": subprocess.check_output(["/usr/bin/sw_vers", "-buildVersion"], env=ENV, text=True).strip(),
              "physicalDeviceTouched": False, "filesystemMounted": False, "installedArtifactsChanged": False,
              "productionWritingEnabled": False, "resultsDirectory": str(directory),
              "artifactSHA256": {name: file_hash(path) for name, path in {
                  "probe": binary, "probeSource": HERE / "readonly_feature_inventory.c",
                  "harness": Path(__file__), "healthProbe": health_binary,
                  "healthProbeSource": HERE / "readonly_health_probe.c",
                  "staticLibrary": SOURCE / "libntfs-3g/.libs/libntfs-3g.a",
                  "formatter": SOURCE / "ntfsprogs/mkntfs", "copier": SOURCE / "ntfsprogs/ntfscp",
                  "reusedHealthHarness": HERE / "qualify_readonly_health.py",
                  "reusedFixtureDecoder": HERE / "unsafe_state_probe.py"}.items()},
              "limits": ["Synthetic feature markers are not valid EFS/WOF/Windows transaction histories.",
                         "Allocated physical attribute headers only; no runlist, index, orphan, payload or allocation consistency proof.",
                         "No production device, installed helper, FUSE mount or Windows qualification.",
                         "No observed marker always retains unknown writable health.",
                         "Input at most 1 GiB; MFT at most 131072 records; each read-only child deadline ten seconds."], "cases": []}
    try:
        for kind, expected, marker in cases:
            item = run_case(directory, binary, health_binary, kind, expected, marker)
            record["cases"].append(item)
            print(json.dumps({"case": kind, "passed": item["passed"], "status": item["report"]["status"],
                              "priorHealthStatus": item["schema2HealthProbe"]["report"]["status"]}), flush=True)
            if not item["passed"]:
                raise RuntimeError(f"Unexpected result for {kind}")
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
                raise RuntimeError(f"Unexpected descriptor result for {kind}")
        record["status"] = "passed-owned-mft-feature-inventory-subset"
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
