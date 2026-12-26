#!/usr/bin/env python3
"""Prepare the exact signed NTFS payload for the reviewed local Installer; never install it."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
REPOSITORY = ROOT.parents[1]
WORK = ROOT / ".work"
PAYLOAD = REPOSITORY / ".local/NTFS/protected-payload"
DESTINATION = "/Library/Application Support/TernDrive/Providers/ntfs-3g-2026.9.18"
IDENTITY = "7294EFC385DC50FEABBD01A0253D99339B167F76"
KEYCHAIN = "/Users/terry/Library/Keychains/MacNTFS-Personal.keychain-db"
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": "/tmp"}
VOLUME_ICON = {
    "path": "/Library/Application Support/TernDrive/TernDrive.app/Contents/Resources/NTFS.icns",
    "sha256": "104ec6094ef3cddc0c3f1faa4c33d0514e37ce50c9e9875e4da316eb008b2cfd",
    "maximumBytes": 2_097_152,
}
LOCAL7_MANIFEST_SHA = "d19ef959b1a02eac231e1856dd2022e87af717b66d5087d42da4a0d4c50d7bba"
ICON_CANDIDATE = REPOSITORY / ".build/volume-icon-candidate/candidate-t5hmtux_"
ICON_CANDIDATE_RECORD_SHA = "07ed317901937e4c30769f9a1dd02914b79585189b933fe5312269bfbf3ac9e8"
ICON_CANDIDATE_WORKER_SHA = "b342114f37c3b99734a6bc12644bfb4dc5730697eceb22fe8b930b70abe6e413"
ICON_PATCH_SHA = "9949aefe6577a3325b45ba983d068092e53847012671f07461669b61476adf71"
ICON_QUALIFICATION_SHA = "92137fd7a12f6f19a234a0f8d6cc406b2e188c37e52a5b2094f12415c30ba6e0"
ICON_RAW_QUALIFICATION_SHA = "26ea01d953534c5998f195904ec9218e99b53af0378b6661dce22a9bec59c0f9"
LOCAL8_LAUNCHER_SOURCE_SHA = "6fd7e11bfa112f25be5ceb10c94a0d00914ace1ae14681f06cd77f36522b975f"
LOCAL8_LABEL_HEADER_SHA = "cd029138296f2887d539191e0f3f8d9a30c0b5dacdccc875c8375caf50a03cf1"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(arguments):
    return subprocess.run(arguments, env=ENV, text=True, capture_output=True, check=True)


def prepare_local2():
    """Preserve the frozen engine bytes; stage only the reviewed launcher change."""
    original = PAYLOAD.parent / "protected-payload-manifest.json"
    if sha(original) != "636fd1404c0325a47a082b68b5dbc45c09c14e60f9fa85ae7c4597d768e030ef":
        raise SystemExit("Frozen initial manifest changed")
    manifest = json.loads(original.read_text())
    for artifact in manifest["artifacts"]:
        if sha(PAYLOAD / artifact["relativePath"]) != artifact["sha256"]:
            raise SystemExit("Frozen initial artifact changed")
    destination = PAYLOAD.parent / "protected-payload-local2"
    shutil.copytree(PAYLOAD, destination)  # Existing destination must not be replaced.
    launcher = destination / "libexec/ntfs-worker-launcher"
    run(["/usr/bin/clang", "-std=c17", "-Wall", "-Wextra", "-Werror", "-Wconversion", "-Wformat=2",
         "-Wl,-dead_strip", "-mmacosx-version-min=27.0", str(ROOT / "Launcher/ntfs-worker-launcher.c"),
         "-o", str(launcher)])
    run(["/usr/bin/codesign", "--force", "--sign", IDENTITY, "--keychain", KEYCHAIN,
         "--timestamp=none", str(launcher)])
    run(["/usr/bin/codesign", "--verify", "--strict", str(launcher)])
    self_check = run([str(launcher), "--self-check"])
    requirement = run(["/usr/bin/codesign", "-d", "-r-", str(launcher)])
    for artifact in manifest["artifacts"]:
        if artifact["relativePath"] == "libexec/ntfs-worker-launcher":
            artifact.update(sha256=sha(launcher),
                            designatedRequirement=(requirement.stdout + requirement.stderr).strip(),
                            linkedLibraries=run(["/usr/bin/otool", "-L", str(launcher)]).stdout)
    manifest.update(destination=DESTINATION + "-local2", localRevision=2,
                    predecessorManifestSHA256=sha(original),
                    launcherSourceSHA256=sha(ROOT / "Launcher/ntfs-worker-launcher.c"),
                    launcherReadOnlySelfCheck=self_check.stdout,
                    change="Launcher inspects explicit ACL presence with fstatx_np; engine/formatter/library unchanged.")
    manifest["launcherContract"] = manifest["launcherContract"].replace("raw FD3", "block FD3")
    output = PAYLOAD.parent / "protected-payload-local2-manifest.json"
    output.write_text(json.dumps(manifest, indent=2) + "\n")
    print(output)


def prepare_block_descriptor_revision():
    """Explicit quiescent upgrade authorized in this session; preserve its predecessor."""
    manifest_path = PAYLOAD.parent / "protected-payload-local2-manifest.json"
    predecessor = "2bdd99d0c7b1a0418d1a4633fb5644ebc3386095cd00e8f629b30a35801afc6f"
    archive = PAYLOAD.parent / "provider-history/local2-initial"
    if sha(manifest_path) != predecessor or sha(archive / "manifest.json") != predecessor:
        raise SystemExit("Expected frozen predecessor/history differs")
    manifest = json.loads(manifest_path.read_text())
    destination = PAYLOAD.parent / "protected-payload-local2"
    for artifact in manifest["artifacts"]:
        if sha(destination / artifact["relativePath"]) != artifact["sha256"]:
            raise SystemExit("Staged predecessor bytes differ")
    build = json.loads((WORK / "fuse-build-result.json").read_text())
    source = WORK / "ntfs-3g-2026.9.18/src/ntfs-3g"
    if sha(source) != build["workerSHA256"] or build["descriptorOperandPatchSHA256"] != sha(ROOT / "descriptor-operand.patch"):
        raise SystemExit("Updated build/patch evidence differs")
    worker = destination / "bin/ntfs-3g"
    shutil.copyfile(source, worker)
    worker.chmod(0o755)
    run(["/usr/bin/install_name_tool", "-change", "/usr/local/lib/libfuse.2.dylib",
         "@loader_path/../lib/libfuse.2.dylib", str(worker)])
    run(["/usr/bin/codesign", "--force", "--sign", IDENTITY, "--keychain", KEYCHAIN,
         "--timestamp=none", str(worker)])
    run(["/usr/bin/codesign", "--verify", "--strict", str(worker)])
    requirement = run(["/usr/bin/codesign", "-d", "-r-", str(worker)])
    for artifact in manifest["artifacts"]:
        if artifact["relativePath"] == "bin/ntfs-3g":
            artifact.update(sha256=sha(worker),
                            designatedRequirement=(requirement.stdout + requirement.stderr).strip(),
                            linkedLibraries=run(["/usr/bin/otool", "-L", str(worker)]).stdout)
    version = run([str(worker), "--version"])
    manifest.update(localRevision=3, source=build, predecessorManifestSHA256=predecessor,
                    descriptorOperandPatchSHA256=sha(ROOT / "descriptor-operand.patch"),
                    versionOutput=version.stdout + version.stderr,
                    change="Darwin exact inherited writable block FD3 uses ordinary macFUSE; other block operands retain upstream policy.")
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
    print(manifest_path)


def prepare_named_lexar_launcher():
    """Keep the tested engine fixed; package the user-requested Finder volume name."""
    manifest_path = PAYLOAD.parent / "protected-payload-local2-manifest.json"
    predecessor = "50a9fdbaf8010e84b430cbb3735f2c9c1e8b669d690645d444db805ed9c65c39"
    if sha(manifest_path) != predecessor:
        raise SystemExit("Expected block-descriptor candidate changed")
    manifest = json.loads(manifest_path.read_text())
    destination = PAYLOAD.parent / "protected-payload-local2"
    archive = PAYLOAD.parent / "provider-history/local2-block-candidate"
    archive.mkdir(parents=True, exist_ok=False)
    shutil.copyfile(manifest_path, archive / "manifest.json")
    shutil.copytree(destination, archive / "payload")
    for artifact in manifest["artifacts"]:
        if sha(destination / artifact["relativePath"]) != artifact["sha256"]:
            raise SystemExit("Staged candidate bytes differ")
    launcher = destination / "libexec/ntfs-worker-launcher"
    run(["/usr/bin/clang", "-std=c17", "-Wall", "-Wextra", "-Werror", "-Wconversion", "-Wformat=2",
         "-Wl,-dead_strip", "-mmacosx-version-min=27.0", str(ROOT / "Launcher/ntfs-worker-launcher.c"),
         "-o", str(launcher)])
    run(["/usr/bin/codesign", "--force", "--sign", IDENTITY, "--keychain", KEYCHAIN,
         "--timestamp=none", str(launcher)])
    run(["/usr/bin/codesign", "--verify", "--strict", str(launcher)])
    check = run([str(launcher), "--self-check"])
    requirement = run(["/usr/bin/codesign", "-d", "-r-", str(launcher)])
    for artifact in manifest["artifacts"]:
        if artifact["relativePath"] == "libexec/ntfs-worker-launcher":
            artifact.update(sha256=sha(launcher),
                            designatedRequirement=(requirement.stdout + requirement.stderr).strip(),
                            linkedLibraries=run(["/usr/bin/otool", "-L", str(launcher)]).stdout)
    manifest.update(localRevision=4, predecessorManifestSHA256=predecessor,
                    launcherSourceSHA256=sha(ROOT / "Launcher/ntfs-worker-launcher.c"),
                    launcherReadOnlySelfCheck=check.stdout, fixedFinderVolumeName="LEXAR MEDIA",
                    change="Darwin inherited block FD3 adaptation plus fixed LEXAR MEDIA Finder name for the authorized narrow workflow.")
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
    print(manifest_path)


def prepare_descriptor_capability_revision():
    """Preserve revision 4 and replace only the descriptor-adapted worker."""
    manifest_path = PAYLOAD.parent / "protected-payload-local2-manifest.json"
    predecessor = "61a9aedac8547f469f0b3bb38c544f7f432f0510bff85e38b358939809dac606"
    if sha(manifest_path) != predecessor:
        raise SystemExit("Expected named block candidate changed")
    manifest = json.loads(manifest_path.read_text())
    destination = PAYLOAD.parent / "protected-payload-local2"
    for artifact in manifest["artifacts"]:
        if sha(destination / artifact["relativePath"]) != artifact["sha256"]:
            raise SystemExit("Staged predecessor bytes differ")
    build = json.loads((WORK / "fuse-build-result.json").read_text())
    source = WORK / "ntfs-3g-2026.9.18/src/ntfs-3g"
    if sha(source) != build["workerSHA256"] or build["descriptorOperandPatchSHA256"] != sha(ROOT / "descriptor-operand.patch"):
        raise SystemExit("Updated build/patch evidence differs")
    archive = PAYLOAD.parent / "provider-history/local2-named-block-candidate"
    archive.mkdir(parents=True, exist_ok=False)
    shutil.copyfile(manifest_path, archive / "manifest.json")
    shutil.copytree(destination, archive / "payload")
    worker = destination / "bin/ntfs-3g"
    shutil.copyfile(source, worker)
    worker.chmod(0o755)
    run(["/usr/bin/install_name_tool", "-change", "/usr/local/lib/libfuse.2.dylib",
         "@loader_path/../lib/libfuse.2.dylib", str(worker)])
    run(["/usr/bin/codesign", "--force", "--sign", IDENTITY, "--keychain", KEYCHAIN,
         "--timestamp=none", str(worker)])
    run(["/usr/bin/codesign", "--verify", "--strict", str(worker)])
    requirement = run(["/usr/bin/codesign", "-d", "-r-", str(worker)])
    for artifact in manifest["artifacts"]:
        if artifact["relativePath"] == "bin/ntfs-3g":
            artifact.update(sha256=sha(worker),
                            designatedRequirement=(requirement.stdout + requirement.stderr).strip(),
                            linkedLibraries=run(["/usr/bin/otool", "-L", str(worker)]).stdout)
    version = run([str(worker), "--version"])
    manifest.update(localRevision=5, source=build, predecessorManifestSHA256=predecessor,
                    descriptorOperandPatchSHA256=sha(ROOT / "descriptor-operand.patch"),
                    versionOutput=version.stdout + version.stderr,
                    change="Darwin exact inherited writable block FD3 is duplicated directly after validation; no device pathname reopen or permission changes. Fixed LEXAR MEDIA launcher unchanged.")
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
    print(manifest_path)


def prepare_bounded_label_revision(sign):
    """Create revision 6 separately; revision 5 and all installed bytes are immutable inputs."""
    if (sha(ROOT / "Launcher/ntfs-worker-launcher.c") !=
            "2b799f81770751c361091d95cbfd64fe2464e1fc2cec498c93b639a587977a4c" or
            sha(ROOT / "Launcher/ntfs-mount-label.h") !=
            "124ba704fbd1624ae539e8e3bf39a685d6989aa424eded356bc8c11788a7ecca"):
        raise SystemExit("Revision-6 sources are frozen; use the explicit newer revision mode")
    original = PAYLOAD.parent / "protected-payload-local2-manifest.json"
    predecessor = "f3aac5d5e1af86ac7fa0d0801a22206c86f58c9f94d996580cca3ceddb4acefe"
    if sha(original) != predecessor:
        raise SystemExit("Frozen revision-5 manifest changed")
    manifest = json.loads(original.read_text())
    source = PAYLOAD.parent / "protected-payload-local2"
    for artifact in manifest["artifacts"]:
        path = source / artifact["relativePath"]
        if path.is_symlink() or sha(path) != artifact["sha256"]:
            raise SystemExit("Frozen revision-5 artifact changed")
    name = "protected-payload-local6" if sign else "unsigned-payload-local6"
    destination = PAYLOAD.parent / name
    output = PAYLOAD.parent / (name + "-manifest.json")
    if destination.exists() or output.exists():
        raise SystemExit("Revision-6 output already exists; refusing to replace frozen bytes")
    # Failed compilation/signing preserves a distinct staging directory for diagnosis.
    staging = Path(tempfile.mkdtemp(prefix="provider-staging-local6-", dir=PAYLOAD.parent))
    payload = staging / "payload"
    shutil.copytree(source, payload)
    launcher = payload / "libexec/ntfs-worker-launcher"
    run(["/usr/bin/clang", "-std=c17", "-Wall", "-Wextra", "-Werror", "-Wconversion", "-Wformat=2",
         "-Wl,-dead_strip", "-mmacosx-version-min=27.0", str(ROOT / "Launcher/ntfs-worker-launcher.c"),
         "-o", str(launcher)])
    if sign:
        run(["/usr/bin/codesign", "--force", "--sign", IDENTITY, "--keychain", KEYCHAIN,
             "--timestamp=none", str(launcher)])
        run(["/usr/bin/codesign", "--verify", "--strict", str(launcher)])
    requirement = run(["/usr/bin/codesign", "-d", "-r-", str(launcher)])
    check = run([str(launcher), "--self-check"])
    for artifact in manifest["artifacts"]:
        if artifact["relativePath"] == "libexec/ntfs-worker-launcher":
            artifact.update(sha256=sha(launcher),
                            designatedRequirement=(requirement.stdout + requirement.stderr).strip(),
                            linkedLibraries=run(["/usr/bin/otool", "-L", str(launcher)]).stdout)
    manifest.pop("fixedFinderVolumeName", None)
    manifest.update(localRevision=6, predecessorManifestSHA256=predecessor,
                    destination=DESTINATION + "-local6",
                    kind=("reviewed-local-installer-input-not-client-assertion" if sign
                          else "unsigned-fixture-candidate-not-installer-input"),
                    launcherSourceSHA256=sha(ROOT / "Launcher/ntfs-worker-launcher.c"),
                    launcherLabelHeaderSHA256=sha(ROOT / "Launcher/ntfs-mount-label.h"),
                    launcherReadOnlySelfCheck=check.stdout,
                    launcherContract="Authenticated root helper journals and admits a current exclusive writable block FD3; mount-kernel UID GID 32-lowercase-hex-token LABEL. Label is strict UTF-8, at most 32 UTF-16 units and 128 bytes, no NTFS-reserved characters, comma, or C0/C1 controls. Worker runs as that UID. No device path, executable or flags supplied.",
                    physicalWritingQualified=False, existingVolumeWritingQualified=False,
                    change="Validated per-plan Finder volume label; new local6 destination. Exact revision-5 worker, formatter, inspector and library bytes preserved. Launcher deployment and root lifecycle qualification remain separate.")
    if not sign:
        manifest.pop("signingIdentitySHA1", None)
    # No installer input exists until all requested checks complete.
    payload.rename(destination)
    with output.open("x") as stream:
        stream.write(json.dumps(manifest, indent=2) + "\n")
    print(output)


def prepare_native_xattr_revision(sign):
    """Clone frozen signed local6; change only the launcher into a new local7 payload."""
    if (sha(ROOT / "Launcher/ntfs-worker-launcher.c") !=
            "6b4ed6b948490e9f73bcaa175320af19ad1c14c8fe4310b14d5e7a6a54d8db4c" or
            sha(ROOT / "Launcher/ntfs-mount-label.h") !=
            "54e720e904e13f62cfc29de2ed162b016b521113a88be5f3840669aaab9dbdad"):
        raise SystemExit("Revision-7 sources are frozen; use the explicit newer revision mode")
    original = PAYLOAD.parent / "protected-payload-local6-manifest.json"
    predecessor = "4a84dce6bf21d84bb24ce91d6ce1e3c3dbae546648fa539c0dfd9f1a5c6c4cd1"
    if original.is_symlink():
        raise SystemExit("Frozen revision-6 manifest changed")
    manifest_bytes = original.read_bytes()
    if hashlib.sha256(manifest_bytes).hexdigest() != predecessor:
        raise SystemExit("Frozen revision-6 manifest changed")
    manifest = json.loads(manifest_bytes)
    expected = {"bin/ntfs-3g", "sbin/mkntfs", "bin/ntfsinfo",
                "lib/libfuse.2.dylib", "libexec/ntfs-worker-launcher"}
    if (manifest.get("localRevision") != 6 or
            manifest.get("destination") != DESTINATION + "-local6" or
            manifest.get("kind") != "reviewed-local-installer-input-not-client-assertion" or
            manifest.get("signingIdentitySHA1") != IDENTITY or
            len(manifest["artifacts"]) != len(expected) or
            {item["relativePath"] for item in manifest["artifacts"]} != expected):
        raise SystemExit("Unexpected revision-6 manifest contract")
    source = PAYLOAD.parent / "protected-payload-local6"
    items = [source, *source.rglob("*")]
    if any(item.is_symlink() or not (item.is_file() or item.is_dir()) for item in items):
        raise SystemExit("Unsupported revision-6 payload entry")
    if {str(item.relative_to(source)) for item in items if item.is_file()} != expected:
        raise SystemExit("Unexpected revision-6 artifact set")
    for artifact in manifest["artifacts"]:
        path = source / artifact["relativePath"]
        if sha(path) != artifact["sha256"] or stat.S_IMODE(path.stat().st_mode) != int(artifact["mode"], 8):
            raise SystemExit("Frozen revision-6 artifact changed")
    name = "protected-payload-local7" if sign else "unsigned-payload-local7"
    destination = PAYLOAD.parent / name
    output = PAYLOAD.parent / (name + "-manifest.json")
    if any(path.exists() or path.is_symlink() for path in (destination, output)):
        raise SystemExit("Revision-7 output already exists; refusing to replace frozen bytes")
    # copytree reserves the new directory exclusively. Failure leaves diagnostic
    # bytes but no manifest, so an incomplete candidate is never installer input.
    shutil.copytree(source, destination)
    for artifact in manifest["artifacts"]:
        if sha(destination / artifact["relativePath"]) != artifact["sha256"]:
            raise SystemExit("Revision-6 bytes changed while copying")
    build = Path(tempfile.mkdtemp(prefix="provider-build-local7-", dir=PAYLOAD.parent))
    for name in ("ntfs-worker-launcher.c", "ntfs-mount-label.h"):
        (build / name).write_bytes((ROOT / "Launcher" / name).read_bytes())
    launcher = destination / "libexec/ntfs-worker-launcher"
    run(["/usr/bin/clang", "-std=c17", "-Wall", "-Wextra", "-Werror", "-Wconversion", "-Wformat=2",
         "-Wl,-dead_strip", "-mmacosx-version-min=27.0", str(build / "ntfs-worker-launcher.c"),
         "-o", str(launcher)])
    if sign:
        run(["/usr/bin/codesign", "--force", "--sign", IDENTITY, "--keychain", KEYCHAIN,
             "--timestamp=none", str(launcher)])
        run(["/usr/bin/codesign", "--verify", "--strict", str(launcher)])
    requirement = run(["/usr/bin/codesign", "-d", "-r-", str(launcher)])
    check = run([str(launcher), "--self-check"])
    for artifact in manifest["artifacts"]:
        path = destination / artifact["relativePath"]
        if path.is_symlink() or stat.S_IMODE(path.stat().st_mode) != int(artifact["mode"], 8):
            raise SystemExit("Revision-7 artifact type or mode changed")
        if artifact["relativePath"] == "libexec/ntfs-worker-launcher":
            artifact.update(sha256=sha(path),
                            designatedRequirement=(requirement.stdout + requirement.stderr).strip(),
                            linkedLibraries=run(["/usr/bin/otool", "-L", str(path)]).stdout)
        elif sha(path) != artifact["sha256"]:
            raise SystemExit("Unchanged revision-7 artifact differs from frozen predecessor")
    if sha(original) != predecessor:
        raise SystemExit("Revision-6 manifest changed during preparation")
    manifest.update(localRevision=7, predecessorManifestSHA256=predecessor,
                    destination=DESTINATION + "-local7",
                    kind=("reviewed-local-installer-input-not-client-assertion" if sign
                          else "unsigned-fixture-candidate-not-installer-input"),
                    launcherSourceSHA256=sha(build / "ntfs-worker-launcher.c"),
                    launcherLabelHeaderSHA256=sha(build / "ntfs-mount-label.h"),
                    launcherReadOnlySelfCheck=check.stdout,
                    physicalWritingQualified=False, existingVolumeWritingQualified=False,
                    change="Replace auto_xattr with native_xattr, retaining openxattr and all other security/label options; new local7 destination. Exact signed local6 worker, formatter, inspector and library bytes preserved. Current-host mount compatibility and installed lifecycle qualification remain separate.")
    if not sign:
        manifest.pop("signingIdentitySHA1", None)
    with output.open("x") as stream:
        stream.write(json.dumps(manifest, indent=2) + "\n")
    print(output)


def reviewed_volume_icon_inputs():
    """Check the exact ordinary-user candidate and completed icon-only qualification."""
    candidate_record = ICON_CANDIDATE / "build-result.json"
    worker = ICON_CANDIDATE / "payload/bin/ntfs-3g"
    for path in (candidate_record, worker):
        info = path.stat(follow_symlinks=False)
        if (path.resolve() != path or not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & (stat.S_ISUID | stat.S_ISGID)):
            raise SystemExit("Unexpected volume-icon candidate identity")
    if sha(candidate_record) != ICON_CANDIDATE_RECORD_SHA or sha(worker) != ICON_CANDIDATE_WORKER_SHA:
        raise SystemExit("Reviewed volume-icon candidate changed")
    build = json.loads(candidate_record.read_bytes())
    if (build["worker"] != str(worker) or build["workerSHA256"] != ICON_CANDIDATE_WORKER_SHA or
            build["signing"] != "ad-hoc ordinary-user fixture only" or
            build["patchSHA256"]["volume-icon-option"] != ICON_PATCH_SHA or
            sha(ROOT / "volume-icon-option.patch") != ICON_PATCH_SHA or
            sha(ROOT / "descriptor-operand.patch") != build["patchSHA256"]["descriptor-operand"]):
        raise SystemExit("Reviewed volume-icon source provenance changed")
    proof_path = REPOSITORY / "Tests/ProviderQualification/NTFS/Evidence/2026-09-27-volume-icon.json"
    if proof_path.is_symlink():
        raise SystemExit("Unexpected volume-icon evidence path")
    proof_bytes = proof_path.read_bytes()
    if hashlib.sha256(proof_bytes).hexdigest() != ICON_QUALIFICATION_SHA:
        raise SystemExit("Reviewed volume-icon qualification changed")
    proof = json.loads(proof_bytes)
    passed = []
    for attempt in proof.get("attempts", []):
        result = attempt.get("result", {})
        if (attempt.get("rawResult") != proof.get("latestQualifiedAttempt") or
                result.get("status") != "passed-default-custom-volicon-equivalence-subset" or
                result.get("candidateBuild") != build):
            continue
        if (result.get("artifactSHA256", {}).get("worker") != ICON_CANDIDATE_WORKER_SHA or
                result.get("hostIconSHA256") != VOLUME_ICON["sha256"] or
                result.get("remainingMount") is not None or result.get("workerPreservedIfAlive") is not False or
                result.get("childPreservedIfAlive") is not False or len(result.get("cases", [])) != 48 or
                not all(item.get("passed") is True for item in result["cases"]) or
                len(result.get("mounts", [])) != 5 or
                not all(item.get("normalUnmount") is True and item.get("workerExit") == 0 for item in result["mounts"])):
            raise SystemExit("Incomplete volume-icon candidate qualification")
        raw_path = REPOSITORY / attempt["rawResult"]
        if (raw_path.resolve() != raw_path or
                not raw_path.is_relative_to(REPOSITORY / ".build/provider-native-xattrs") or
                sha(raw_path) != ICON_RAW_QUALIFICATION_SHA or attempt["rawResultSHA256"] != ICON_RAW_QUALIFICATION_SHA or
                json.loads(raw_path.read_bytes()) != result):
            raise SystemExit("Volume-icon qualification raw result changed")
        passed.append(attempt["rawResultSHA256"])
    if len(passed) != 1:
        raise SystemExit("Exactly one completed qualification of the reviewed icon candidate is required")
    icon = REPOSITORY / "App/Resources/FilesystemIcons/NTFS.icns"
    info = icon.stat(follow_symlinks=False)
    if (icon.resolve() != icon or not stat.S_ISREG(info.st_mode) or info.st_mode & 0o7111 or
            not 0 < info.st_size <= VOLUME_ICON["maximumBytes"] or sha(icon) != VOLUME_ICON["sha256"]):
        raise SystemExit("Reviewed volume icon changed")
    return worker, build, hashlib.sha256(proof_bytes).hexdigest(), passed[0]


def prepare_volume_icon_revision(sign):
    """Create local8; preserve local7 and the three unchanged signed artifacts."""
    if (sha(ROOT / "Launcher/ntfs-worker-launcher.c") != LOCAL8_LAUNCHER_SOURCE_SHA or
            sha(ROOT / "Launcher/ntfs-mount-label.h") != LOCAL8_LABEL_HEADER_SHA):
        raise SystemExit("Reviewed revision-8 launcher sources changed")
    worker_source, build, proof_sha, raw_proof_sha = reviewed_volume_icon_inputs()
    original = PAYLOAD.parent / "protected-payload-local7-manifest.json"
    if original.is_symlink() or sha(original) != LOCAL7_MANIFEST_SHA:
        raise SystemExit("Frozen revision-7 manifest changed")
    manifest = json.loads(original.read_bytes())
    expected = {"bin/ntfs-3g", "sbin/mkntfs", "bin/ntfsinfo", "lib/libfuse.2.dylib", "libexec/ntfs-worker-launcher"}
    if (manifest.get("localRevision") != 7 or manifest.get("destination") != DESTINATION + "-local7" or
            manifest.get("kind") != "reviewed-local-installer-input-not-client-assertion" or
            manifest.get("signingIdentitySHA1") != IDENTITY or len(manifest["artifacts"]) != len(expected) or
            {item["relativePath"] for item in manifest["artifacts"]} != expected):
        raise SystemExit("Unexpected revision-7 manifest contract")
    source = PAYLOAD.parent / "protected-payload-local7"
    entries = [source, *source.rglob("*")]
    if (any(item.is_symlink() or not (item.is_file() or item.is_dir()) for item in entries) or
            {str(item.relative_to(source)) for item in entries if item.is_file()} != expected):
        raise SystemExit("Unexpected revision-7 payload entries")
    for artifact in manifest["artifacts"]:
        path = source / artifact["relativePath"]
        if sha(path) != artifact["sha256"] or stat.S_IMODE(path.stat().st_mode) != int(artifact["mode"], 8):
            raise SystemExit("Frozen revision-7 artifact changed")
    name = "protected-payload-local8" if sign else "unsigned-payload-local8"
    destination, output = PAYLOAD.parent / name, PAYLOAD.parent / (name + "-manifest.json")
    if any(path.exists() or path.is_symlink() for path in (destination, output)):
        raise SystemExit("Revision-8 output already exists; refusing replacement")
    shutil.copytree(source, destination)
    for artifact in manifest["artifacts"]:
        if sha(destination / artifact["relativePath"]) != artifact["sha256"]:
            raise SystemExit("Revision-7 bytes changed while copying")
    build_directory = Path(tempfile.mkdtemp(prefix="provider-build-local8-", dir=PAYLOAD.parent))
    for name in ("ntfs-worker-launcher.c", "ntfs-mount-label.h"):
        (build_directory / name).write_bytes((ROOT / "Launcher" / name).read_bytes())
    if (sha(build_directory / "ntfs-worker-launcher.c") != LOCAL8_LAUNCHER_SOURCE_SHA or
            sha(build_directory / "ntfs-mount-label.h") != LOCAL8_LABEL_HEADER_SHA):
        raise SystemExit("Reviewed launcher sources changed while copying")
    worker = destination / "bin/ntfs-3g"
    shutil.copyfile(worker_source, worker)
    worker.chmod(0o755)
    if sha(worker) != ICON_CANDIDATE_WORKER_SHA:
        raise SystemExit("Reviewed candidate worker changed while copying")
    launcher = destination / "libexec/ntfs-worker-launcher"
    run(["/usr/bin/clang", "-std=c17", "-Wall", "-Wextra", "-Werror", "-Wconversion", "-Wformat=2",
         "-Wl,-dead_strip", "-mmacosx-version-min=27.0", str(build_directory / "ntfs-worker-launcher.c"), "-o", str(launcher)])
    changed = {"bin/ntfs-3g", "libexec/ntfs-worker-launcher"}
    for relative in sorted(changed):
        path = destination / relative
        if sign:
            run(["/usr/bin/codesign", "--force", "--sign", IDENTITY, "--keychain", KEYCHAIN,
                 "--timestamp=none", str(path)])
            run(["/usr/bin/codesign", "--verify", "--strict", str(path)])
    check = run([str(launcher), "--self-check"])
    for artifact in manifest["artifacts"]:
        path = destination / artifact["relativePath"]
        if path.is_symlink() or stat.S_IMODE(path.stat().st_mode) != int(artifact["mode"], 8):
            raise SystemExit("Revision-8 artifact type or mode changed")
        if artifact["relativePath"] in changed:
            requirement = run(["/usr/bin/codesign", "-d", "-r-", str(path)])
            artifact.update(sha256=sha(path), designatedRequirement=(requirement.stdout + requirement.stderr).strip(),
                            linkedLibraries=run(["/usr/bin/otool", "-L", str(path)]).stdout)
        elif sha(path) != artifact["sha256"]:
            raise SystemExit("Unchanged revision-8 artifact differs from frozen predecessor")
    if sha(original) != LOCAL7_MANIFEST_SHA or sha(worker_source) != ICON_CANDIDATE_WORKER_SHA:
        raise SystemExit("Reviewed input changed during preparation")
    predecessor_source = manifest["source"]
    manifest.update(localRevision=8, predecessorManifestSHA256=LOCAL7_MANIFEST_SHA,
                    source=build, predecessorSource=predecessor_source,
                    destination=DESTINATION + "-local8", fixedVolumeIcon=VOLUME_ICON,
                    kind=("reviewed-local-installer-input-not-client-assertion" if sign
                          else "unsigned-fixture-candidate-not-installer-input"),
                    launcherSourceSHA256=sha(build_directory / "ntfs-worker-launcher.c"),
                    launcherLabelHeaderSHA256=sha(build_directory / "ntfs-mount-label.h"),
                    launcherReadOnlySelfCheck=check.stdout, volumeIconOptionPatchSHA256=ICON_PATCH_SHA,
                    workerCandidateEvidenceSHA256=ICON_CANDIDATE_RECORD_SHA,
                    workerCandidateSHA256=ICON_CANDIDATE_WORKER_SHA,
                    workerCandidateSource=build, volumeIconQualificationSHA256=proof_sha,
                    volumeIconRawQualificationSHA256=raw_proof_sha,
                    physicalWritingQualified=False, existingVolumeWritingQualified=False,
                    change="Darwin worker forwards only the fixed launcher's volume icon to fuse_new. New local8 worker and launcher; exact signed local7 formatter, inspector and libfuse preserved. Installed qualification remains separate.")
    if not sign:
        manifest.pop("signingIdentitySHA1", None)
    with output.open("x") as stream:
        stream.write(json.dumps(manifest, indent=2) + "\n")
    print(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument("--prepare-signed-payload", action="store_true")
    modes.add_argument("--prepare-local2-launcher", action="store_true")
    modes.add_argument("--prepare-block-descriptor-revision", action="store_true")
    modes.add_argument("--prepare-named-lexar-launcher", action="store_true")
    modes.add_argument("--prepare-descriptor-capability-revision", action="store_true")
    modes.add_argument("--prepare-bounded-label-revision", action="store_true")
    modes.add_argument("--stage-unsigned-bounded-label-revision", action="store_true")
    modes.add_argument("--prepare-native-xattr-revision", action="store_true")
    modes.add_argument("--stage-unsigned-native-xattr-revision", action="store_true")
    modes.add_argument("--prepare-volume-icon-revision", action="store_true")
    modes.add_argument("--stage-unsigned-volume-icon-revision", action="store_true")
    arguments = parser.parse_args()
    if os.geteuid() == 0:
        raise SystemExit("Payload preparation is ordinary-user work; do not run as root.")
    if arguments.prepare_local2_launcher:
        prepare_local2()
        return
    if arguments.prepare_block_descriptor_revision:
        prepare_block_descriptor_revision()
        return
    if arguments.prepare_named_lexar_launcher:
        prepare_named_lexar_launcher()
        return
    if arguments.prepare_descriptor_capability_revision:
        prepare_descriptor_capability_revision()
        return
    if arguments.prepare_bounded_label_revision or arguments.stage_unsigned_bounded_label_revision:
        prepare_bounded_label_revision(sign=arguments.prepare_bounded_label_revision)
        return
    if arguments.prepare_native_xattr_revision or arguments.stage_unsigned_native_xattr_revision:
        prepare_native_xattr_revision(sign=arguments.prepare_native_xattr_revision)
        return
    if arguments.prepare_volume_icon_revision or arguments.stage_unsigned_volume_icon_revision:
        prepare_volume_icon_revision(sign=arguments.prepare_volume_icon_revision)
        return
    if PAYLOAD.exists():
        raise SystemExit("Initial payload is frozen; create a reviewed new revision instead of overwriting it.")
    build = json.loads((WORK / "fuse-build-result.json").read_text())
    engine = WORK / "ntfs-3g-2026.9.18"
    if sha(engine / "src/ntfs-3g") != build["workerSHA256"]:
        raise SystemExit("Worker differs from recorded source build.")
    sdk_lib = WORK / "macfuse-package/Core.pkg/Payload/usr/local/lib/libfuse.2.dylib"
    if sha(sdk_lib) != "7f8284463379f48034e38913804920719fb2c13a42e04027533fd1d19ff8bb42":
        raise SystemExit("Official SDK library identity mismatch.")
    inputs = {
        "bin/ntfs-3g": engine / "src/ntfs-3g",
        "sbin/mkntfs": engine / "ntfsprogs/mkntfs",
        "bin/ntfsinfo": engine / "ntfsprogs/ntfsinfo",
        "lib/libfuse.2.dylib": sdk_lib,
        "libexec/ntfs-worker-launcher": WORK / "ntfs-worker-launcher",
    }
    for name, source in inputs.items():
        target = PAYLOAD / name
        if target.is_symlink() or target.parent.is_symlink():
            raise SystemExit("Refusing symlink payload destination.")
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
        target.chmod(0o755)
    run(["/usr/bin/install_name_tool", "-change", "/usr/local/lib/libfuse.2.dylib",
         "@loader_path/../lib/libfuse.2.dylib", str(PAYLOAD / "bin/ntfs-3g")])
    run(["/usr/bin/install_name_tool", "-id", "@rpath/libfuse.2.dylib", str(PAYLOAD / "lib/libfuse.2.dylib")])
    artifacts = []
    for name in inputs:
        path = PAYLOAD / name
        run(["/usr/bin/codesign", "--force", "--sign", IDENTITY, "--keychain", KEYCHAIN,
             "--timestamp=none", str(path)])
        run(["/usr/bin/codesign", "--verify", "--strict", str(path)])
        requirement = run(["/usr/bin/codesign", "-d", "-r-", str(path)])
        artifacts.append({"relativePath": name, "sha256": sha(path), "mode": "0755",
                          "designatedRequirement": (requirement.stdout + requirement.stderr).strip(),
                          "linkedLibraries": run(["/usr/bin/otool", "-L", str(path)]).stdout})
    version = run([str(PAYLOAD / "bin/ntfs-3g"), "--version"])
    manifest = {
        "schemaVersion": 1, "kind": "reviewed-local-installer-input-not-client-assertion",
        "destination": DESTINATION, "source": build, "signingIdentitySHA1": IDENTITY,
        "descriptorOperandPatchSHA256": sha(ROOT / "descriptor-operand.patch"),
        "launcherSourceSHA256": sha(ROOT / "Launcher/ntfs-worker-launcher.c"),
        "versionOutput": version.stdout + version.stderr, "artifacts": artifacts,
        "requiredInstalledBridge": {
            "version": "5.4.0", "vendorTeamIdentifier": "3T5GSNBU6W",
            "framework": "/Library/Filesystems/macfuse.fs/Contents/Frameworks/MFMount.framework",
            "mountHelper": "/Library/Filesystems/macfuse.fs/Contents/Resources/mount_macfuse",
            "dependencyPolicy": "Validate all parent ownership, permissions, signatures and transitive system/framework/runtime dependencies before root execution."
        },
        "runtimeEnvironment": ENV,
        "physicalWritingQualified": False, "existingVolumeWritingQualified": False,
        "freshFormatOnly": True,
        "launcherContract": "Authenticated root helper journals and admits a current exclusive writable raw FD3; mount-kernel UID GID 32-lowercase-hex-token; worker runs as that UID. No device path or executable/flags supplied."
    }
    path = PAYLOAD.parent / "protected-payload-manifest.json"
    path.write_text(json.dumps(manifest, indent=2) + "\n")
    print(path)


if __name__ == "__main__":
    main()
