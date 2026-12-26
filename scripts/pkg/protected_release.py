"""Prepare local personal candidates with the reviewed installer. Never install or register."""

import argparse
from dataclasses import asdict
from pathlib import Path
import os
import plistlib
import re
import shutil
import stat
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


def require_alias_target():
    """Alias creation uses the existing protected app, never a guessed or staged target."""
    target = Path(installer.DESTINATION)
    message = (f"Personal package preparation requires an existing protected app at {target} for its Finder alias. "
               "A first protected installation needs separate review. Ad-hoc setup supports discovery only.")
    for directory in (*reversed(tuple(target.parents)[:-1]), target):
        try:
            item = directory.lstat()
        except OSError as error:
            raise installer.PackagingError(message) from error
        installer.require(stat.S_ISDIR(item.st_mode) and item.st_uid == 0 and not item.st_mode & 0o022, message)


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
    created = candidate.lstat()
    try:
        run(sys.executable, "-IB", ROOT / "LocalSetup/prepare_protected_install.py",
            "--app", app, "--output-dir", candidate, "--with-ntfs", "--ntfs-revision", "local8",
            "--with-existing-mounts", "--with-boot-media")
    except BaseException:
        # Only discard our empty directory. Never remove partial evidence or a replacement.
        try:
            if os.path.samestat(created, candidate.lstat()):
                candidate.rmdir()
        except OSError:
            pass
        raise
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
    candidate = release_dir / f"build-{build}"
    original_files = check_release(app, evidence, version, build)
    release_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    installer.require(not release_dir.is_symlink(), "Release directory must not be a symbolic link.")
    package, wrapper, digest, wrapper_files = prepare(app, candidate, version, build)

    stage_artifacts(app, release_dir, version, package, wrapper, digest, original_files, wrapper_files,
                    include_image=include_image, reuse_package=False)


def stage_artifacts(app, release_dir, version, package, wrapper, digest, original_files, wrapper_files, *,
                    include_image, reuse_package):
    stem = f"TernDrive-{version}"
    # Keep the versioned original and receipt intact, even on a later image-generation error.
    with tempfile.TemporaryDirectory(prefix="release-", dir=release_dir) as staging:
        stage = Path(staging)
        pkg = stage / (stem + ".pkg")
        shutil.copyfile(package, pkg)
        installer.validate_package(pkg, digest)
        artifacts = [] if reuse_package else [pkg]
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
        installer.validate_package(package, digest)
        if reuse_package:
            installer.validate_package(release_dir / pkg.name, digest)
        # Same-directory exclusive links never replace an earlier release. Publish checksums last.
        for artifact in artifacts:
            os.link(artifact, release_dir / artifact.name)
    print(f"Prepared personal candidate in {release_dir}. For protected setup use {wrapper}.")
    print(f"Candidate PKG SHA-256: {digest}")


def verified_setup(app, evidence, release_dir, version, build):
    """Check the built app, helper, wrapper and package again, including on an installer retry."""
    candidate = release_dir / f"build-{build}"
    output = candidate / "installer"
    wrapper = output / installer.APP_NAME
    for directory in (release_dir, candidate, output, wrapper):
        installer.require(not directory.is_symlink() and directory.is_dir(),
                          f"Expected a real protected setup directory: {directory}")
    files = check_release(app, evidence, version, build)
    package = candidate / f"TernDrive-{version}-build-{build}.pkg"
    receipt = candidate / f"package-build-{build}.json"
    proof = installer.read_json(output / "installer-evidence.json")
    binding = installer.candidate_binding(app, installer.sha256(package))
    installer.validate_receipt(installer.read_json(receipt), binding)
    installer.require((binding.version, binding.build) == (version, build)
                      and proof.get("status") == "signed-personal-candidate"
                      and proof.get("certificateSHA1") == installer.CERTIFICATE
                      and proof.get("signatureVerified") is True and proof.get("binding") == asdict(binding)
                      and proof.get("packageReceiptSHA256") == installer.sha256(receipt)
                      and proof.get("candidateApplicationFiles") == files
                      and proof.get("installerFiles") == installer.tree_inventory(wrapper),
                      "This installer does not match the reviewed Release app, helper, package and receipt.")
    info = plistlib.loads((wrapper / "Contents/Info.plist").read_bytes())
    installer.require(isinstance(info, dict) and info.get("CFBundleIdentifier") == installer.BUNDLE_ID
                      and info.get("CFBundleExecutable") == "InstallTernDrive"
                      and info.get("CFBundleShortVersionString") == version
                      and info.get("CFBundleVersion") == build,
                      "The installer identity, version or build differs from the project.")
    installer.validate_package(wrapper / "Contents/Resources/TernDrive.pkg", binding.packageSHA256)
    installer.verify_candidate_signatures(app)
    installer.verify_signature(wrapper, installer.BUNDLE_ID, deep=True)
    return wrapper, files, proof["installerFiles"]


def complete_image(app, evidence, release_dir, version, build, expected):
    """Finish a retained package only when explicitly selected by its independent digest."""
    stem = f"TernDrive-{version}"
    for suffix in (".dmg", ".sha256"):
        fresh(release_dir / (stem + suffix))
    candidate = release_dir / f"build-{build}"
    installer.require(not candidate.is_symlink() and candidate.is_dir(), "Expected a retained package directory.")
    package = candidate / f"{stem}-build-{build}.pkg"
    installer.validate_package(package, expected)
    existing = release_dir / (stem + ".pkg")
    reuse_package = existing.exists() or existing.is_symlink()
    if reuse_package:
        installer.validate_package(existing, expected)
    wrapper, files, wrapper_files = verified_setup(app, evidence, release_dir, version, build)
    installer.validate_package(wrapper / "Contents/Resources/TernDrive.pkg", expected)
    stage_artifacts(app, release_dir, version, package, wrapper, expected, files, wrapper_files,
                    include_image=True, reuse_package=reuse_package)


def setup(options, default_output):
    """The Finder launcher delegates approval and replacement to the signed installer."""
    installer.require(options.cert == installer.CERTIFICATE, "Only the configured personal signing identity is supported.")
    installer.require(not (options.ad_hoc and options.skip_build), "Discovery-only builds cannot use --skip-build.")
    derived = options.derived_data or ROOT / ".local" / (
        "DerivedData-Discovery" if options.ad_hoc else "DerivedData-Release"
    )
    app = derived / "Build/Products/Release/TernDrive.app"
    if options.skip_build:
        installer.require(not app.is_symlink() and app.is_dir(), f"Release app not found at {app}")
        helper = app / installer.HELPER_EXECUTABLE
        installer.require(not helper.is_symlink() and helper.is_file(), f"Embedded helper executable not found at {helper}")
    if options.dry_run:
        if options.ad_hoc:
            print(f"[Dry-Run] Would build an ad-hoc discovery-only app at {app}. No protected setup.")
        else:
            print("[Dry-Run] Creating a personal package requires an existing protected app for the Finder alias.")
            print(f"[Dry-Run] Would use the existing Release app at {app}" if options.skip_build else
                  f"[Dry-Run] Would build a personally signed Release app at {app} or verify a retained candidate.")
            print(f"[Dry-Run] Would verify the app and its embedded helper at {app / installer.HELPER_EXECUTABLE}.")
            print("[Dry-Run] Would verify and open Install TernDrive.app for explicit review and authorization.")
        print("[Dry-Run] Plan only. Signing, installer readiness and installation have not been verified.")
        return

    installer.require(sys.platform == "darwin", "Local setup requires macOS and Xcode. Use --dry-run for the plan.")
    installer.require(os.getuid() == os.geteuid() != 0, "Run setup as the ordinary signed-in user without sudo.")
    version, build = project_version()
    if options.ad_hoc:
        evidence = ROOT / f".local/discovery/build-identity-build-{build}.json"
        fresh(evidence)
        run(sys.executable, "-IB", ROOT / "LocalSetup/build.py", "--ad-hoc", "--configuration", "Release",
            "--derived-data-path", derived, "--evidence-path", evidence)
        print(f"Discovery-only app built at {app}. Protected installation and helper registration remain disabled.")
        return

    evidence = ROOT / f".local/build-identity-build-{build}.json"
    release_dir = default_output / f"v{version}"
    candidate = release_dir / f"build-{build}"
    installer.require(not candidate.is_symlink() and not release_dir.is_symlink(),
                      "A candidate directory must not be a symbolic link.")
    if not candidate.exists():
        require_alias_target()
        for suffix in (".pkg", ".dmg", ".sha256"):
            fresh(release_dir / f"TernDrive-{version}{suffix}")
        if not options.skip_build:
            fresh(evidence)
            installer.require((ROOT / ".local/helper-signing/LocalSigning.xcconfig").is_file(),
                              "Prepare the personal signing configuration for protected setup.")
            run(sys.executable, "-IB", ROOT / "LocalSetup/build.py", "--configuration", "Release",
                "--derived-data-path", derived, "--evidence-path", evidence)
        assemble(app, release_dir, version, build, evidence, include_image=False)
    wrapper, _, _ = verified_setup(app, evidence, release_dir, version, build)
    run("/usr/bin/open", "-n", wrapper)
    print("Requested the signed installer. Review the candidate and installation result in its window.")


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
    selection = release.add_mutually_exclusive_group()
    selection.add_argument("--reviewed-pkg-sha256", metavar="SHA256",
                           help="Create the missing DMG and checksums from a reviewed package and signed wrapper")
    selection.add_argument("--reviewed-dmg-sha256", metavar="SHA256",
                         help="Recheck an existing signed candidate against an independently retained image digest")
    owner = modes.add_parser("setup", prog="Install-TernDrive.command", allow_abbrev=False,
                             description="Open the personally signed native installer as the signed-in user.")
    owner.add_argument("--dry-run", action="store_true", help="Print a plan without signing, building or installing")
    owner.add_argument("--derived-data", type=Path, help="Release DerivedData directory")
    owner.add_argument("--skip-build", action="store_true", help="Require an existing Release build with matching evidence")
    owner.add_argument("--cert", default=installer.CERTIFICATE, help="Assert the configured personal certificate fingerprint")
    owner.add_argument("--ad-hoc", action="store_true", help="Build a discovery-only app without protected installation")
    options = parser.parse_args(argv)
    if options.mode == "setup":
        return setup(options, default_output)
    if getattr(options, "ad_hoc", False):
        parser.error("Protected releases require personal signing. Use LocalSetup/build.py --ad-hoc for discovery only.")
    installer.require(os.getuid() == os.geteuid() != 0, "Build as the ordinary signed-in user.")
    version, build = project_version()
    include_image = options.mode == "release"
    release_dir = (default_output if include_image else options.output) / f"v{version}"
    # Refuse occupied destinations before Xcode or keychain work. Creation remains exclusive.
    installer.require(not release_dir.is_symlink(), "Release directory must not be a symbolic link.")
    evidence = ROOT / f".local/build-identity-build-{build}.json"
    if include_image and options.reviewed_pkg_sha256 is not None:
        app = options.derived_data.resolve() / "Build/Products/Release/TernDrive.app"
        return complete_image(app, evidence, release_dir, version, build,
                              installer.digest_value(options.reviewed_pkg_sha256))
    if include_image and options.reviewed_dmg_sha256 is not None:
        # A failed signing run leaves its exact build intact. Never silently re-sign a file
        # selected just by its name, or infer approval from a neighbouring editable manifest.
        expected = installer.digest_value(options.reviewed_dmg_sha256)
        image = release_dir / f"TernDrive-{version}.dmg"
        installer.require(installer.sha256(image) == expected, "Image differs from the reviewed digest.")
        app = options.derived_data.resolve() / "Build/Products/Release/TernDrive.app"
        wrapper, _, _ = verified_setup(app, evidence, release_dir, version, build)
        installer.validate_package(release_dir / f"TernDrive-{version}.pkg",
                                   installer.sha256(wrapper / "Contents/Resources/TernDrive.pkg"))
        run("/usr/bin/hdiutil", "verify", image)
        installer.require(installer.sha256(image) == expected, "Image changed during verification.")
        return
    fresh(release_dir / f"build-{build}")
    for suffix in (".pkg", ".dmg", ".sha256"):
        fresh(release_dir / f"TernDrive-{version}{suffix}")
    require_alias_target()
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
    except (installer.PackagingError, OSError, ValueError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        sys.exit(f"Packaging blocked: {error}")
