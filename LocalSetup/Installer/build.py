#!/usr/bin/env python3
"""Build the native personal installer without installing or registering anything.

With no arguments (or --check-only), compile an isolated source copy with its nil
payload binding; no app or zip is produced. To assemble a real candidate, supply
--package, --package-sha256, --package-receipt, --app, --icon, and --output.
--sign explicitly opts into the existing personal keychain and creates a zip.
An unsigned candidate is for source review only, not ready for installation.
"""

import argparse
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CERTIFICATE = "7294EFC385DC50FEABBD01A0253D99339B167F76"
DESTINATION = "/Library/Application Support/TernDrive/TernDrive.app"
PROVIDERS = "/Library/Application Support/TernDrive/Providers"
APP_EXECUTABLE = "Contents/MacOS/TernDrive"
HELPER_EXECUTABLE = "Contents/Library/HelperTools/MacNTFSHelper"
APP_NAME = "Install TernDrive.app"
INSTALLER_EXECUTABLE = "Contents/MacOS/InstallTernDrive"
INSTALLER_MODE = 0o755
BUNDLE_ID = "personal.macntfs.installer"
MINIMUM_SYSTEM_VERSION = "27.0"
MAXIMUM_PACKAGE_BYTES = 512 * 1024 * 1024
BINDING_SOURCE = Path("Sources/InstallerCore/EmbeddedPayload.swift")
NTFS_FILES = {"bin/ntfs-3g", "sbin/mkntfs", "bin/ntfsinfo",
              "lib/libfuse.2.dylib", "libexec/ntfs-worker-launcher"}
BOOT_MEDIA_DESTINATIONS = {
    "tools/boot/bin/7zz": "boot-media-local1/bin/7zz",
    "tools/boot/bin/wimlib-imagex": "boot-media-local1/bin/wimlib-imagex",
    "tools/boot/lib/libwim.15.dylib": "boot-media-local1/lib/libwim.15.dylib",
    "tools/boot/licenses/7zip.txt": "boot-media-local1/licenses/7zip.txt",
    "tools/boot/licenses/wimlib-COPYING": "boot-media-local1/licenses/wimlib-COPYING",
    "tools/boot/licenses/wimlib-COPYING.GPLv3": "boot-media-local1/licenses/wimlib-COPYING.GPLv3",
    "tools/boot/licenses/wimlib-COPYING.LGPL": "boot-media-local1/licenses/wimlib-COPYING.LGPL",
}


class PackagingError(Exception):
    """A candidate failed a packaging precondition."""


def require(condition, message):
    if not condition:
        raise PackagingError(message)


def regular_file(path):
    info = path.lstat()
    require(stat.S_ISREG(info.st_mode), f"Expected a regular file: {path}")
    require(not info.st_mode & (stat.S_ISUID | stat.S_ISGID),
            f"Special permissions are not permitted: {path}")
    return info


def sha256(path):
    regular_file(path)
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def digest_value(value):
    require(isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value),
            "A lowercase 64-character SHA-256 is required.")
    return value


def boot_media_manifest_digest(existing_manifest):
    artifacts = existing_manifest.get("artifacts")
    require(isinstance(artifacts, dict), "Existing-provider manifest has no boot-media closure.")
    selected = {name: artifacts[name] for name in BOOT_MEDIA_DESTINATIONS if name in artifacts}
    require(set(selected) == set(BOOT_MEDIA_DESTINATIONS),
            "Complete boot-media-local1 provider closure is required.")
    unsigned_resources = {
        "tools/boot/licenses/7zip.txt",
        "tools/boot/licenses/wimlib-COPYING",
        "tools/boot/licenses/wimlib-COPYING.GPLv3",
        "tools/boot/licenses/wimlib-COPYING.LGPL",
    }
    for name, destination in BOOT_MEDIA_DESTINATIONS.items():
        entry = selected[name]
        require(isinstance(entry, dict)
                and entry.get("destination") == PROVIDERS + "/" + destination
                and entry.get("personalSignature") is (name not in unsigned_resources),
                "Boot-media destination or signing policy changed: " + name)
        digest_value(entry.get("sha256"))
    encoded = json.dumps(selected, sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(encoded).hexdigest()


def validate_version(version, build):
    require(isinstance(version, str) and re.fullmatch(r"[0-9]{1,10}(?:\.[0-9]{1,10}){0,2}", version),
            "Unexpected application version.")
    require(isinstance(build, str) and re.fullmatch(r"[0-9]{1,10}", build),
            "Unexpected application build number.")


@dataclass(frozen=True)
class Binding:
    version: str
    build: str
    packageSHA256: str
    applicationSHA256: str
    helperSHA256: str

    def __post_init__(self):
        validate_version(self.version, self.build)
        for value in (self.packageSHA256, self.applicationSHA256, self.helperSHA256):
            digest_value(value)


def swift_binding(binding):
    # All values are restricted to numeric version strings or lowercase hex.
    arguments = ",\n        ".join(f'{key}: "{value}"' for key, value in asdict(binding).items())
    return ("// Generated in isolated build staging. Do not edit the repository placeholder.\n"
            "public enum EmbeddedPayload {\n"
            "    public static let binding: InstallerPayloadBinding? = .init(\n"
            f"        {arguments}\n    )\n}}\n")


def tree_inventory(root):
    require(root.is_dir() and not root.is_symlink(), f"Expected a real directory: {root}")
    files = {}
    for path in sorted(root.rglob("*")):
        info = path.lstat()
        require(stat.S_ISREG(info.st_mode) or stat.S_ISDIR(info.st_mode),
                f"Symbolic links and special files are not accepted: {path}")
        if stat.S_ISREG(info.st_mode):
            files[path.relative_to(root).as_posix()] = sha256(path)
    return files


def read_json(path):
    regular_file(path)
    value = json.loads(path.read_bytes())
    require(isinstance(value, dict), f"Expected a JSON object: {path}")
    return value


def checked_bundle_info(app):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(isinstance(info, dict) and info.get("LSMinimumSystemVersion") == MINIMUM_SYSTEM_VERSION,
            f"Expected LSMinimumSystemVersion {MINIMUM_SYSTEM_VERSION} in {app.name}.")
    return info


def candidate_binding(app, package_hash):
    tree_inventory(app)
    info = checked_bundle_info(app)
    require(info.get("CFBundleIdentifier") == "personal.macntfs.app"
            and info.get("CFBundleExecutable") == "TernDrive", "Unexpected application identity.")
    helper_requirement = f'identifier "personal.macntfs.helper" and certificate leaf = H"{CERTIFICATE}"'
    require(info.get("MacNTFSHelperRequirement") == helper_requirement,
            "Application must embed the exact personal helper requirement.")
    return Binding(info.get("CFBundleShortVersionString"), info.get("CFBundleVersion"),
                   package_hash, sha256(app / APP_EXECUTABLE), sha256(app / HELPER_EXECUTABLE))


def validate_package(path, expected):
    digest_value(expected)
    require(0 < regular_file(path).st_size <= MAXIMUM_PACKAGE_BYTES,
            "Package must be nonempty and no larger than 512 MiB.")
    require(sha256(path) == expected, "Package SHA-256 differs from the explicit expected value.")


def validate_receipt(receipt, binding):
    require(receipt.get("sha256") == binding.packageSHA256
            and receipt.get("version") == binding.version
            and receipt.get("build") == binding.build
            and receipt.get("destination") == DESTINATION
            and receipt.get("certificate_sha1") == CERTIFICATE,
            "Package receipt does not match the exact signed candidate and package.")
    for key in ("ntfs_manifest_sha256", "existing_mount_manifest_sha256", "boot_media_manifest_sha256"):
        digest_value(receipt.get(key))
    for key, expected in (("applicationSHA256", binding.applicationSHA256),
                          ("helperSHA256", binding.helperSHA256)):
        require(key not in receipt or receipt[key] == expected,
                f"Package receipt {key} does not match the signed candidate.")


def payload_path(payload, destination):
    require(isinstance(destination, str) and destination.startswith(PROVIDERS + "/"),
            "Provider destination must be beneath the fixed protected provider directory.")
    path = PurePosixPath(destination)
    require(".." not in path.parts and str(path) == destination,
            "Provider destination must be a canonical absolute path.")
    return payload / destination.lstrip("/")


def validate_expanded_package(expanded, app, binding, receipt):
    """Inspect pkgutil output; never execute package scripts or provider code."""
    tree_inventory(expanded)
    package_info = ET.fromstring((expanded / "PackageInfo").read_bytes())
    require(package_info.tag == "pkg-info"
            and package_info.get("identifier") == "personal.macntfs.local-installation"
            and package_info.get("version") == binding.build
            # pkgbuild omits install-location for its default root destination.
            and package_info.get("install-location", "/") == "/",
            "Expected the complete fixed-location TernDrive component package.")
    regular_file(expanded / "Scripts/preinstall")
    payload = expanded / "Payload"
    packaged_app = payload / DESTINATION.lstrip("/")
    require(tree_inventory(packaged_app) == tree_inventory(app),
            "Packaged application contents differ from the signed candidate.")
    require(candidate_binding(packaged_app, binding.packageSHA256) == binding,
            "Packaged application/helper bytes do not match the compiled binding.")
    regular_file(payload / "Applications/TernDrive.app")

    provider_root = payload / PROVIDERS.lstrip("/")
    manifests = list(provider_root.glob("ntfs-3g-*/manifest.json"))
    require(len(manifests) == 1, "Expected exactly one complete NTFS formatter provider manifest.")
    ntfs_path = manifests[0]
    require(sha256(ntfs_path) == receipt["ntfs_manifest_sha256"], "NTFS manifest differs from receipt.")
    ntfs = read_json(ntfs_path)
    require(ntfs.get("signingIdentitySHA1") == CERTIFICATE, "Unexpected NTFS provider certificate.")
    destination = payload_path(payload, ntfs.get("destination"))
    require(destination == ntfs_path.parent, "NTFS manifest destination differs from package layout.")
    entries = ntfs.get("artifacts")
    require(isinstance(entries, list) and len(entries) == len(NTFS_FILES)
            and all(isinstance(entry, dict) for entry in entries)
            and {entry.get("relativePath") for entry in entries} == NTFS_FILES,
            "NTFS provider is missing a formatter, inspector, worker, launcher or library.")
    expected_provider_files = {ntfs_path.relative_to(provider_root).as_posix(): sha256(ntfs_path)}
    for entry in entries:
        path = destination / entry["relativePath"]
        expected = digest_value(entry.get("sha256"))
        require(sha256(path) == expected, f"NTFS provider bytes differ from manifest: {path.name}")
        expected_provider_files[path.relative_to(provider_root).as_posix()] = expected

    existing_path = provider_root / "existing-local1-manifest.json"
    require(sha256(existing_path) == receipt["existing_mount_manifest_sha256"],
            "Existing-volume provider manifest differs from receipt.")
    existing = read_json(existing_path)
    require(existing.get("schema") == 1 and existing.get("certificate") == CERTIFICATE,
            "Unexpected existing-volume provider manifest identity.")
    entries = existing.get("artifacts")
    require(isinstance(entries, dict) and entries, "Existing-volume provider payload is empty.")
    require(boot_media_manifest_digest(existing) == receipt["boot_media_manifest_sha256"],
            "Boot-media provider closure differs from receipt.")
    expected_provider_files[existing_path.relative_to(provider_root).as_posix()] = sha256(existing_path)
    for entry in entries.values():
        require(isinstance(entry, dict), "Invalid existing-volume provider manifest entry.")
        path = payload_path(payload, entry.get("destination"))
        relative = path.relative_to(provider_root).as_posix()
        require(relative not in expected_provider_files, "Duplicate provider destination.")
        expected = digest_value(entry.get("sha256"))
        require(sha256(path) == expected, f"Existing-volume provider bytes differ: {path.name}")
        expected_provider_files[relative] = expected
    require(tree_inventory(provider_root) == expected_provider_files,
            "Complete provider payload has missing or unlisted files.")
    allowed = {"Applications/TernDrive.app", *(
        DESTINATION.lstrip("/") + "/" + name for name in tree_inventory(app)), *(
        PROVIDERS.lstrip("/") + "/" + name for name in expected_provider_files)}
    require(set(tree_inventory(payload)) == allowed, "Package contains unexpected installation files.")
    return packaged_app


def validate_icon(path):
    info = regular_file(path)
    require(8 <= info.st_size <= 4 * 1024 * 1024, "Expected a bounded ICNS application icon.")
    data = path.read_bytes()
    require(data[:4] == b"icns" and int.from_bytes(data[4:8], "big") == len(data),
            "Application icon is not a valid ICNS container.")
    return hashlib.sha256(data).hexdigest()


def stage_source(source, destination, binding=None):
    require(not destination.exists() and not destination.is_symlink(), "Source staging already exists.")
    # Only the Swift package inputs are copied; source-local build caches never enter staging.
    destination.mkdir()
    for name in ("Package.swift", "Package.resolved", "Sources", "Tests"):
        path = source / name
        if not path.exists():
            require(name not in ("Package.swift", "Sources"), f"Missing installer source: {name}")
            continue
        require(not path.is_symlink(), "Installer sources cannot be symbolic links.")
        if path.is_dir():
            tree_inventory(path)
            shutil.copytree(path, destination / name, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        else:
            regular_file(path)
            shutil.copyfile(path, destination / name)
    placeholder = destination / BINDING_SOURCE
    regular_file(placeholder)
    source_text = re.sub(r"//[^\n]*", "", placeholder.read_text())
    require(re.sub(r"\s+", "", source_text) ==
            "publicenumEmbeddedPayload{publicstaticletbinding:InstallerPayloadBinding?=nil}",
            "Repository payload binding must remain the nil placeholder.")
    if binding is not None:
        placeholder.write_text(swift_binding(binding))


def create_output(path):
    require(not path.exists() and not path.is_symlink(),
            "Output already exists. Preserve prior artifacts and choose a new output directory.")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.mkdir(mode=0o700)


def run(arguments):
    print("Running " + arguments[0] + " " + arguments[1], flush=True)
    environment = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C",
                   "HOME": str(Path.home()), "TMPDIR": tempfile.gettempdir()}
    if os.environ.get("DEVELOPER_DIR"):
        environment["DEVELOPER_DIR"] = os.environ["DEVELOPER_DIR"]
    result = subprocess.run(arguments, check=True, text=True, capture_output=True, env=environment)
    return result.stdout.strip()


def verify_signature(path, identifier, deep=False):
    if identifier == BUNDLE_ID:
        checked_bundle_info(path)
    requirement = f'identifier "{identifier}" and certificate leaf = H"{CERTIFICATE}"'
    run(["/usr/bin/codesign", "--verify", "--strict", *(["--deep"] if deep else []),
         "-R=" + requirement, str(path)])


def verify_candidate_signatures(app):
    verify_signature(app, "personal.macntfs.app", deep=True)
    verify_signature(app / HELPER_EXECUTABLE, "personal.macntfs.helper")


def compile_source(source, scratch):
    command = ["/usr/bin/xcrun", "swift", "build", "--package-path", str(source),
               "--scratch-path", str(scratch), "--configuration", "release"]
    run(command + ["--product", "InstallTernDrive"])
    binary_directory = Path(run(command + ["--show-bin-path"]))
    binary = binary_directory / "InstallTernDrive"
    regular_file(binary)
    return binary


def assemble_app(output, binary, package, icon, binding):
    app = output / APP_NAME
    resources = app / "Contents/Resources"
    executable = app / INSTALLER_EXECUTABLE
    resources.mkdir(parents=True)
    executable.parent.mkdir()
    shutil.copyfile(binary, executable)
    executable.chmod(INSTALLER_MODE)
    shutil.copyfile(package, resources / "TernDrive.pkg")
    shutil.copyfile(icon, resources / "AppIcon.icns")
    info = {"CFBundleName": "Install TernDrive", "CFBundleDisplayName": "Install TernDrive",
            "CFBundleIdentifier": BUNDLE_ID, "CFBundleExecutable": "InstallTernDrive",
            "CFBundlePackageType": "APPL", "CFBundleShortVersionString": binding.version,
            "CFBundleVersion": binding.build, "CFBundleIconFile": "AppIcon.icns",
            "LSMinimumSystemVersion": MINIMUM_SYSTEM_VERSION, "LSUIElement": False,
            "NSHighResolutionCapable": True}
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    validate_package(resources / "TernDrive.pkg", binding.packageSHA256)
    return app


def verify_zip(path, binding, installer_files):
    """Bind the archived launch metadata, executable and package to the signed wrapper."""
    package = "Contents/Resources/TernDrive.pkg"
    require(installer_files.get(package) == binding.packageSHA256,
            "Installer inventory differs from the bound package.")
    require({"Contents/Info.plist", INSTALLER_EXECUTABLE, package} <= set(installer_files),
            "Installer inventory is missing launch or package files.")
    with zipfile.ZipFile(path) as archive:
        require(archive.testzip() is None, "Installer zip failed its CRC check.")
        # ditto --sequesterRsrc may add a separate __MACOSX metadata tree.
        # Account for every file inside the actual app exactly once.
        prefix = APP_NAME + "/"
        files = {PurePosixPath(APP_NAME) / relative for relative in installer_files}
        parents = {parent for path in files for parent in path.parents if parent.parts}
        directories = {str(path) + "/" for path in parents}
        directories |= {"__MACOSX/" + path for path in directories} | {"__MACOSX/"}
        metadata = {str(PurePosixPath("__MACOSX") / path.with_name("._" + path.name))
                    for path in files | parents}
        require(len(archive.namelist()) == len(set(archive.namelist())), "Duplicate installer zip entry.")
        remaining = set(installer_files)
        for entry in archive.infolist():
            kind = stat.S_IFMT(entry.external_attr >> 16)
            if entry.is_dir():
                require(kind in (0, stat.S_IFDIR) and entry.file_size == 0 and entry.filename in directories,
                        "Unexpected directory in installer zip.")
                continue
            require(kind in (0, stat.S_IFREG), f"Expected an ordinary installer zip file: {entry.filename}")
            if entry.filename in metadata:
                continue
            relative = entry.filename[len(prefix):]
            require(entry.filename.startswith(prefix) and relative in remaining,
                    "Installer zip contents differ from the reviewed wrapper inventory.")
            remaining.remove(relative)
            if relative == INSTALLER_EXECUTABLE:
                require(stat.S_IMODE(entry.external_attr >> 16) == INSTALLER_MODE,
                        "Installer zip did not preserve the launcher's executable permissions.")
            digest = hashlib.sha256()
            with archive.open(entry) as stream:
                for block in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(block)
            label = "package" if relative == package else relative
            require(digest.hexdigest() == installer_files.get(relative),
                    f"Installer zip contains different {label} bytes.")
        require(not remaining, "Installer zip is missing files from the reviewed wrapper inventory.")


def parser():
    result = argparse.ArgumentParser(description=__doc__)
    result.add_argument("--check-only", action="store_true", help="Compile source only; also the default with no release inputs")
    result.add_argument("--package", type=Path, help="Complete final .pkg; never a patch package")
    result.add_argument("--package-sha256", help="Mandatory explicit SHA-256 for the complete package")
    result.add_argument("--package-receipt", type=Path, help="Versioned package-build-N.json from prepare_protected_install.py")
    result.add_argument("--app", type=Path, help="Complete personally signed application matching the package")
    result.add_argument("--icon", type=Path, help="Final ICNS application icon")
    result.add_argument("--output", type=Path, help="New artifact directory; existing paths are refused")
    result.add_argument("--sign", action="store_true", help="Sign with the existing personal identity, verify, and create the zip")
    result.add_argument("--keychain", type=Path, help="Signing keychain (default: ~/Library/Keychains/MacNTFS-Personal.keychain-db)")
    return result


def main(argv=None):
    arguments = parser()
    options = arguments.parse_args(argv)
    require(os.getuid() != 0 and os.getuid() == os.geteuid(), "Build the installer as the ordinary signed-in user.")
    release_inputs = (options.package, options.package_sha256, options.package_receipt,
                      options.app, options.icon, options.output)
    release = any(value is not None for value in release_inputs) or options.sign or options.keychain is not None
    require(not (options.check_only and release), "--check-only cannot be mixed with release/signing inputs.")
    require(not release or all(value is not None for value in release_inputs),
            "A candidate requires --package, --package-sha256, --package-receipt, --app, --icon, and --output.")
    require(options.keychain is None or options.sign, "--keychain requires --sign.")
    workspace = ROOT / ".build/installer-ui"
    workspace.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix="candidate-" if release else "check-", dir=workspace))
    print("Isolated build staging: " + str(stage), flush=True)
    if not release:
        stage_source(HERE, stage / "source")
        binary = compile_source(stage / "source", stage / "swift-build")
        print(json.dumps({"checkOnly": True, "binary": str(binary), "payloadBound": False,
                          "installed": False, "signed": False}, indent=2))
        return

    # Resolve only after rejecting symbolic-link leaf inputs. All bundle/package
    # tree traversal subsequently rejects symbolic links and special files.
    for path in (options.package, options.package_receipt, options.icon):
        regular_file(path)
    require(not options.app.is_symlink(), "Candidate application cannot be a symbolic link.")
    package = options.package.resolve()
    app = options.app.resolve()
    icon = options.icon.resolve()
    output = options.output.expanduser().absolute()
    require(not output.exists() and not output.is_symlink(), "Preserve the existing output directory.")
    validate_package(package, options.package_sha256)
    verify_candidate_signatures(app)
    binding = candidate_binding(app, options.package_sha256)
    candidate_files = tree_inventory(app)
    receipt = read_json(options.package_receipt)
    receipt_hash = sha256(options.package_receipt)
    validate_receipt(receipt, binding)
    icon_hash = validate_icon(icon)

    # Freeze the exact archive before expansion; later assembly uses this copy.
    frozen_package = stage / "TernDrive.pkg"
    shutil.copyfile(package, frozen_package)
    validate_package(frozen_package, binding.packageSHA256)
    expanded = stage / "expanded-package"
    run(["/usr/sbin/pkgutil", "--expand-full", str(frozen_package), str(expanded)])
    packaged_app = validate_expanded_package(expanded, app, binding, receipt)
    verify_candidate_signatures(packaged_app)
    stage_source(HERE, stage / "source", binding)
    source_files = tree_inventory(stage / "source")
    binary = compile_source(stage / "source", stage / "swift-build")
    require(tree_inventory(stage / "source") == source_files, "Staged source changed during compilation.")
    require(tree_inventory(app) == candidate_files, "Signed input application changed during compilation.")
    require(sha256(options.package_receipt) == receipt_hash, "Package receipt changed during compilation.")
    require(validate_icon(icon) == icon_hash, "Final application icon changed during compilation.")

    create_output(output)
    installer = assemble_app(output, binary, frozen_package, icon, binding)
    require(sha256(installer / "Contents/Resources/AppIcon.icns") == icon_hash, "Icon changed during assembly.")
    archive = None
    if options.sign:
        keychain = options.keychain or Path.home() / "Library/Keychains/MacNTFS-Personal.keychain-db"
        run(["/usr/bin/codesign", "--force", "--sign", CERTIFICATE, "--keychain", str(keychain),
             "--options", "runtime", "--timestamp=none", str(installer)])
    installer_files = tree_inventory(installer)
    if options.sign:
        verify_signature(installer, BUNDLE_ID, deep=True)
        validate_package(installer / "Contents/Resources/TernDrive.pkg", binding.packageSHA256)
        archive = output / f"Install-TernDrive-{binding.version}-build-{binding.build}.zip"
        run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(installer), str(archive)])
        verify_zip(archive, binding, installer_files)
        require(tree_inventory(installer) == installer_files, "Installer changed during archiving.")

    evidence = {"schema": 1, "createdAt": datetime.now(timezone.utc).isoformat(),
                "status": "signed-personal-candidate" if options.sign else "unsigned-source-review-only",
                "binding": asdict(binding), "certificateSHA1": CERTIFICATE,
                "signatureVerified": options.sign, "installed": False, "serviceRegistered": False,
                "packageSource": str(package), "packageReceiptSHA256": receipt_hash,
                "providerManifests": {key: receipt[key] for key in
                    ("ntfs_manifest_sha256", "existing_mount_manifest_sha256", "boot_media_manifest_sha256")},
                "applicationSource": str(app), "candidateApplicationFiles": candidate_files,
                "iconSHA256": icon_hash, "stagedSource": str(stage / "source"), "sourceFiles": source_files,
                "installer": str(installer), "installerFiles": installer_files,
                "zip": str(archive) if archive else None, "zipSHA256": sha256(archive) if archive else None}
    evidence_path = output / "installer-evidence.json"
    with evidence_path.open("x") as stream:
        json.dump(evidence, stream, indent=2)
        stream.write("\n")
    print(json.dumps({"installer": str(installer), "zip": evidence["zip"],
                      "evidence": str(evidence_path), "status": evidence["status"]}, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (PackagingError, OSError, ValueError, ET.ParseError, zipfile.BadZipFile) as error:
        sys.exit("Installer packaging refused: " + str(error))
    except subprocess.CalledProcessError as error:
        sys.exit("Installer packaging command failed: " + (error.stderr or str(error)).strip())
