#!/usr/bin/env python3
"""Build and optionally install the ordinary-user personal application.

Does not register the helper, install a filesystem bridge, or modify any disk.
Existing local app versions are preserved during an explicit --install update.
"""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shlex
import shutil
import subprocess
import uuid

ROOT = Path(__file__).resolve().parents[1]


def run(arguments):
    subprocess.run(arguments, cwd=ROOT, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--install", action="store_true", help="Install in ~/Applications after a successful build")
    parser.add_argument("--ad-hoc", action="store_true", help="Ignore the prepared local identity; privileged operation stays unavailable")
    parser.add_argument("--configuration", choices=("Debug", "Release"), default="Debug",
                        help="Xcode configuration for the app and its embedded helper (default: Debug)")
    parser.add_argument("--derived-data-path", type=Path, default=ROOT / ".build" / "xcode",
                        help="Use a separate build directory to preserve earlier signed candidates")
    parser.add_argument("--evidence-path", type=Path, default=ROOT / ".local" / "build-identity.json",
                        help="Write unique build identity evidence beneath the internal .local tree")
    options = parser.parse_args()
    if os.getuid() == 0:
        raise SystemExit("Build and install this discovery-mode application as your ordinary user.")
    output = options.derived_data_path.resolve()
    signing = ROOT / ".local" / "helper-signing" / "LocalSigning.xcconfig"
    signed = signing.is_file() and not options.ad_hoc
    arguments = ["/usr/bin/xcodebuild", "-project", "MacNTFS.xcodeproj", "-scheme", "Mac NTFS",
                 "-configuration", options.configuration, "-derivedDataPath", str(output)]
    if signed:
        arguments += ["-xcconfig", str(signing)]
        identity = json.loads((signing.parent / "identity.json").read_text())
        original = shlex.split(subprocess.check_output(
            ["/usr/bin/security", "list-keychains", "-d", "user"], text=True))
        try:
            # Xcode discovers identities through this list; codesign's --keychain flag alone is insufficient.
            run(["/usr/bin/security", "list-keychains", "-d", "user", "-s", *original, identity["keychain"]])
            run(arguments + ["ENABLE_DEBUG_DYLIB=NO", "CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO", "build"])
        finally:
            run(["/usr/bin/security", "list-keychains", "-d", "user", "-s", *original])
    else:
        run(arguments + ["build"])
    application = output / "Build" / "Products" / options.configuration / "TernDrive.app"
    executable = application / "Contents" / "MacOS" / "TernDrive"
    helper = application / "Contents" / "Library" / "HelperTools" / "MacNTFSHelper"
    run(["/usr/bin/codesign", "--verify", "--strict", "--deep", str(application)])
    run(["/usr/bin/codesign", "--verify", "--strict", str(helper)])
    with (application / "Contents" / "Info.plist").open("rb") as file:
        info = plistlib.load(file)
    if info.get("CFBundleIdentifier") != "personal.macntfs.app":
        raise SystemExit("Unexpected application identity; installation refused.")
    result = {
        "version": str(info["CFBundleShortVersionString"]),
        "build": str(info["CFBundleVersion"]),
        "configuration": options.configuration + ("; dedicated personal certificate" if signed
                                                  else "; local ad-hoc code signing; privileged execution unavailable"),
        "appExecutableSHA256": hashlib.sha256(executable.read_bytes()).hexdigest(),
        "helperSHA256": hashlib.sha256(helper.read_bytes()).hexdigest(),
        "buildPath": str(application),
        "installedPath": None,
    }
    if options.install:
        destination = Path.home() / "Applications" / "TernDrive.app"
        if destination.is_symlink() or destination.parent.is_symlink():
            raise SystemExit("Application install destination must not be a symlink.")
        processes = subprocess.check_output(["/bin/ps", "-axo", "comm="], text=True)
        if any(line.strip() == str(destination / "Contents" / "MacOS" / "TernDrive") for line in processes.splitlines()):
            raise SystemExit("Quit the installed TernDrive after transfers finish, then run --install again.")
        if destination.exists():
            try:
                with (destination / "Contents" / "Info.plist").open("rb") as file:
                    old = plistlib.load(file)
                if old.get("CFBundleIdentifier") != "personal.macntfs.app":
                    raise ValueError("Different application identity")
            except Exception as error:
                raise SystemExit(f"Existing destination was not recognized: {error}") from error
        destination.parent.mkdir(parents=True, exist_ok=True)
        staging = destination.parent / f".TernDrive.staging-{uuid.uuid4().hex}.app"
        try:
            run(["/usr/bin/ditto", str(application), str(staging)])
            run(["/usr/bin/codesign", "--verify", "--strict", "--deep", str(staging)])
            if destination.exists():
                suffix = datetime.datetime.now().strftime("%Y%m%d-%H%M%S") + "-" + uuid.uuid4().hex[:8]
                previous = destination.parent / f"TernDrive Previous {suffix}.app"
                destination.rename(previous)
                result["preservedPreviousPath"] = str(previous)
            staging.rename(destination)
        finally:
            if staging.exists():
                shutil.rmtree(staging)
        result["installedPath"] = str(destination)
    evidence = options.evidence_path.expanduser().absolute()
    evidence_root = (ROOT / ".local").resolve()
    if (evidence.is_symlink() or not evidence.parent.resolve().is_relative_to(evidence_root)):
        raise SystemExit("Build identity evidence must be a regular new path beneath the internal .local tree.")
    versioned_evidence = evidence.with_name("build-identity-build-" + result["build"] + ".json")
    if evidence.exists() or (evidence != versioned_evidence and versioned_evidence.exists()) or evidence.is_symlink() or versioned_evidence.is_symlink():
        raise SystemExit("Preserve existing build identity evidence and choose a fresh evidence path.")
    evidence.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    result["buildIdentityEvidence"] = str(evidence)
    encoded = json.dumps(result, indent=2) + "\n"
    with evidence.open("x") as stream:
        stream.write(encoded)
    if evidence != versioned_evidence:
        with versioned_evidence.open("x") as stream:
            stream.write(encoded)
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
