"""Prepare local personal candidates with the reviewed installer. Never install or register."""

import argparse
from dataclasses import asdict
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
# Reuse the native installer's exact identities, bundle layout and receipt validators.
sys.path.insert(0, str(ROOT))
from LocalSetup.Installer import build as installer
sys.path.pop(0)


def run(*args):
    subprocess.run(args, check=True)


def project_version():
    settings = (ROOT / "Configuration/Base.xcconfig").read_text(encoding="utf-8")

    def value(name):
        matches = re.findall(rf"^[ \t]*{name}[ \t]*=[ \t]*([^/\n]+?)[ \t]*(?://.*)?$", settings, re.M)
        installer.require(len(matches) == 1, f"Expected exactly one {name}.")
        return matches[0]

    version, build = value("MARKETING_VERSION"), value("CURRENT_PROJECT_VERSION")
    installer.validate_version(version, build)
    return version, build


def fresh(path):
    installer.require(not path.is_symlink() and not path.exists(), f"Preserve the existing candidate: {path}")


def check_release(app, evidence, version, build):
    installer.require(not app.is_symlink() and app.resolve().parts[-4:] ==
                      ("Build", "Products", "Release", "TernDrive.app"),
                      "A Release app from its own DerivedData directory is required.")
    files = installer.tree_inventory(app)
    record = installer.read_json(evidence)
    installer.require(record.get("configuration") == "Release; dedicated personal certificate"
                      and record.get("version") == version and record.get("build") == build
                      and record.get("buildPath") == str(app.resolve())
                      and installer.APP_EXECUTABLE in files and installer.HELPER_EXECUTABLE in files
                      and record.get("appExecutableSHA256") == files[installer.APP_EXECUTABLE]
                      and record.get("helperSHA256") == files[installer.HELPER_EXECUTABLE],
                      "Release app and embedded helper must match the personal build identity evidence.")
    installer.validate_icon(app / "Contents/Resources/AppIcon.icns")
    return files


def prepare(app, candidate, version, build):
    # This generator supplies the protected Finder alias, preinstall refusals and reviewed providers.
    candidate.mkdir(mode=0o700)
    run(sys.executable, "-IB", ROOT / "LocalSetup/prepare_protected_install.py",
        "--app", app, "--output-dir", candidate, "--with-ntfs", "--ntfs-revision", "local8",
        "--with-existing-mounts", "--with-boot-media")
    package = candidate / f"TernDrive-{version}-build-{build}.pkg"
    receipt = candidate / f"package-build-{build}.json"
    digest = installer.sha256(package)
    binding = installer.candidate_binding(app, digest)
    installer.require((binding.version, binding.build) == (version, build), "Unexpected app version or build.")
    installer.validate_receipt(installer.read_json(receipt), binding)
    # The native builder verifies both signatures, expands and checks the entire package,
    # and signs a wrapper bound to these exact app, helper and package bytes.
    output = candidate / "installer"
    run(sys.executable, "-IB", ROOT / "LocalSetup/Installer/build.py",
        "--package", package, "--package-sha256", digest, "--package-receipt", receipt,
        "--app", app, "--icon", app / "Contents/Resources/AppIcon.icns", "--output", output, "--sign")
    wrapper = output / installer.APP_NAME
    proof = installer.read_json(output / "installer-evidence.json")
    installer.require(proof.get("signatureVerified") is True and proof.get("binding") == asdict(binding)
                      and proof.get("packageReceiptSHA256") == installer.sha256(receipt)
                      and proof.get("installerFiles") == installer.tree_inventory(wrapper),
                      "Signed native installer does not match this package and receipt.")
    installer.validate_package(wrapper / "Contents/Resources/TernDrive.pkg", digest)
    return package, wrapper, digest, proof["installerFiles"]


def assemble(app, release_dir, version, build, evidence, include_image):
    stem = f"TernDrive-{version}"
    candidate = release_dir / f"build-{build}"
    original_files = check_release(app, evidence, version, build)
    release_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    installer.require(not release_dir.is_symlink(), "Release directory must not be a symbolic link.")
    package, wrapper, digest, wrapper_files = prepare(app, candidate, version, build)

    # Keep the versioned original and receipt intact, even on a later image-generation error.
    with tempfile.TemporaryDirectory(prefix="release-", dir=release_dir) as staging:
        stage = Path(staging)
        pkg = stage / (stem + ".pkg")
        shutil.copyfile(package, pkg)
        installer.validate_package(pkg, digest)
        artifacts = [pkg]
        if include_image:
            folder = stage / "image"
            folder.mkdir()
            run("/usr/bin/ditto", app, folder / app.name)
            run("/usr/bin/ditto", wrapper, folder / wrapper.name)
            installer.require(installer.tree_inventory(folder / app.name) == original_files
                              and installer.tree_inventory(folder / wrapper.name) == wrapper_files,
                              "Staged disk image contents changed.")
            (folder / "Applications").symlink_to("/Applications")
            image = stage / (stem + ".dmg")
            run("/usr/bin/hdiutil", "create", "-volname", "TernDrive " + version, "-srcfolder",
                folder, "-format", "UDZO", image)
            installer.require(installer.regular_file(image).st_size > 0, "Empty disk image.")
            run("/usr/bin/hdiutil", "verify", image)
            manifest = stage / (stem + ".sha256")
            manifest.write_text(f"{installer.sha256(image)}  {image.name}\n{digest}  {pkg.name}\n")
            artifacts.extend((image, manifest))
        installer.require(installer.tree_inventory(app) == original_files
                          and installer.tree_inventory(wrapper) == wrapper_files,
                          "Release app or signed installer changed during packaging.")
        installer.validate_package(pkg, digest)
        # Same-directory exclusive links never replace an earlier release. Publish checksums last.
        for artifact in artifacts:
            os.link(artifact, release_dir / artifact.name)
    print(f"Prepared personal candidate in {release_dir}. For protected setup use {wrapper}.")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    default_derived = ROOT / ".local/DerivedData-Release"
    default_output = ROOT / ".local/releases"
    package = modes.add_parser("package", prog="build-pkg.sh", allow_abbrev=False)
    package.add_argument("app", type=Path, nargs="?", default=default_derived / "Build/Products/Release/TernDrive.app")
    package.add_argument("output", type=Path, nargs="?", default=default_output)
    package.add_argument("evidence", type=Path, nargs="?", help="Personal Release build identity JSON")
    release = modes.add_parser("release", prog="package-release.sh", allow_abbrev=False)
    release.add_argument("--derived-data", type=Path, default=default_derived)
    release.add_argument("--ad-hoc", action="store_true", help="Refused for protected releases")
    options = parser.parse_args(argv)
    if getattr(options, "ad_hoc", False):
        parser.error("Protected releases require personal signing. Use LocalSetup/build.py --ad-hoc for discovery only.")
    installer.require(os.getuid() == os.geteuid() != 0, "Build as the ordinary signed-in user.")
    version, build = project_version()
    include_image = options.mode == "release"
    release_dir = (default_output if include_image else options.output) / f"v{version}"
    # Refuse occupied destinations before Xcode or keychain work. Creation remains exclusive.
    installer.require(not release_dir.is_symlink(), "Release directory must not be a symbolic link.")
    fresh(release_dir / f"build-{build}")
    for suffix in (".pkg", ".dmg", ".sha256"):
        fresh(release_dir / f"TernDrive-{version}{suffix}")
    evidence = ROOT / f".local/build-identity-build-{build}.json"
    if include_image:
        fresh(evidence)
        installer.require((ROOT / ".local/helper-signing/LocalSigning.xcconfig").is_file(),
                          "Prepare the personal signing configuration before building a protected release.")
        app = options.derived_data.resolve() / "Build/Products/Release/TernDrive.app"
        run(sys.executable, "-IB", ROOT / "LocalSetup/build.py", "--configuration", "Release",
            "--derived-data-path", options.derived_data, "--evidence-path", evidence)
    else:
        app, evidence = options.app, options.evidence or evidence
    assemble(app, release_dir, version, build, evidence, include_image)


if __name__ == "__main__":
    try:
        main()
    except (installer.PackagingError, OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Packaging blocked: {error}")
