"""Build and sign the local update metadata. This command never uploads a release."""
import argparse
from datetime import datetime, timezone
from email.utils import format_datetime
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from xml.parsers.expat import ExpatError

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import release_preflight as checks
sys.path.pop(0)


def unique_sub(pattern, value, text):
    result, count = re.subn(pattern, lambda _: value, text, flags=re.M)
    if count != 1:
        raise ValueError(f"Expected one matching project setting for {value}")
    return result


def replace_checked(path, previous, data):
    """Reject a concurrent edit. Each individual replacement uses a same-directory rename."""
    mode = path.lstat().st_mode
    if metadata_bytes(path) != previous:
        raise ValueError(f"Preserving unexpected changes to {path}")
    stream = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    staging = Path(stream.name)
    try:
        with stream:
            stream.write(data)
        staging.chmod(stat.S_IMODE(mode))
        if metadata_bytes(staging) != data or metadata_bytes(path) != previous:
            raise ValueError(f"Preserving unexpected changes to {path}")
        os.replace(staging, path)
    finally:
        staging.unlink(missing_ok=True)


def metadata_bytes(path):
    return checks.inspect_file(path, capture_limit=4 * 1024 * 1024)[2]


def unchanged(expected):
    for path, data in expected.items():
        if metadata_bytes(path) != data:
            raise ValueError(f"Preserving unexpected changes to {path}. Update configuration changed during signing.")


def signer_result(output, length):
    """Accept one canonical Sparkle attribute pair bound to this exact byte length."""
    result = re.fullmatch(
        r'\s*sparkle:edSignature="([A-Za-z0-9+/]{86}==)"\s+length="([1-9][0-9]{0,19})"\s*',
        output, flags=re.ASCII,
    )
    if (not result or not checks.encoded(result[1], 64)
            or not 0 < length <= 2**64 - 1 or result[2] != str(length)):
        raise ValueError("Expected one Ed25519 signature and the exact image length from sign_update.")
    return result[1]


def feed_bytes(feed_url, version, build, minimum, length, signature):
    ET.register_namespace("sparkle", checks.SPARKLE[1:-1])
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "TernDrive Changelog"
    ET.SubElement(channel, "link").text = feed_url
    ET.SubElement(channel, "description").text = "TernDrive release announcements."
    ET.SubElement(channel, "language").text = "en"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"TernDrive {version} (Build {build})"
    ET.SubElement(item, "pubDate").text = format_datetime(datetime.now(timezone.utc))
    fields = {checks.SPARKLE + "version": build, checks.SPARKLE + "shortVersionString": version}
    for key, value in fields.items():
        ET.SubElement(item, key).text = value
    ET.SubElement(item, checks.SPARKLE + "minimumSystemVersion").text = minimum
    ET.SubElement(item, "enclosure", {
        "url": f"{checks.release_base(feed_url)}/download/v{version}/TernDrive-{version}.dmg",
        "length": str(length), "type": "application/octet-stream", **fields,
        checks.SPARKLE + "edSignature": signature,
    })
    ET.indent(rss)
    return ET.tostring(rss, encoding="utf-8", xml_declaration=True) + b"\n"


def release_numbers(version, build):
    if (not isinstance(version, str) or not re.fullmatch(r"[0-9]{1,10}(?:[.][0-9]{1,10}){0,2}", version)
            or not isinstance(build, str) or not re.fullmatch(r"[0-9]{1,10}", build)):
        raise ValueError("Expected a numeric version and build.")
    parts = tuple(map(int, version.split(".")))
    return parts + (0,) * (3 - len(parts)), int(build)


def check_progression(project, cask, feed, feed_url, version, build, reviewed):
    """The DMG URL contains the version only. A new build must not reuse it."""
    current = checks.single(r"^MARKETING_VERSION = ([0-9.]+)$", project, "marketing version")
    current_build = checks.single(r"^CURRENT_PROJECT_VERSION = ([0-9]+)$", project, "build")
    source = release_numbers(current, current_build)
    prior = checks.advertised_release(feed, cask, feed_url)
    previous = release_numbers(*prior)
    target = release_numbers(version, build)
    if target[0] < source[0] or target[1] < source[1]:
        raise ValueError("Release version or build would regress the current project.")
    if target[0] > previous[0] and target[1] > previous[1]:
        return
    if (version, build) == prior and reviewed is not None:
        previous_hash = checks.cask_literal(cask, "sha256", "Cask SHA-256")
        if reviewed == previous_hash:
            return
    raise ValueError("Use a new marketing version and build or retry the same version with its reviewed digest.")


def prepare(options):
    config = ROOT / "Configuration/Base.xcconfig"
    cask = ROOT / "Casks/terndrive.rb"
    feed = ROOT / "appcast.xml"
    source_path = ROOT / "Configuration/App-Info.plist"
    helper = ROOT / "Configuration/Helper-Info.plist"
    daemon = ROOT / "Configuration/personal.macntfs.helper.plist"
    original = {path: metadata_bytes(path) for path in (config, cask, feed, source_path, helper, daemon)}
    expected = original.copy()
    issues = checks.check(ROOT, signing_inputs=True)
    unchanged(expected)
    if issues:
        raise ValueError("\n".join(issues))
    signer = options.sign_update
    if not signer or not signer.is_absolute() or not signer.is_file() or not os.access(signer, os.X_OK):
        raise ValueError("Specify a local Sparkle signer with --sign-update /path/to/Sparkle/bin/sign_update")
    if sys.platform != "darwin" or os.geteuid() != os.getuid() or os.geteuid() == 0:
        raise ValueError("Use macOS as the ordinary signed-in user.")
    text = original[config].decode()
    if options.version:
        text = unique_sub(r"^MARKETING_VERSION = .*$", "MARKETING_VERSION = " + options.version, text)
    if options.build:
        text = unique_sub(r"^CURRENT_PROJECT_VERSION = .*$", "CURRENT_PROJECT_VERSION = " + options.build, text)
    version = checks.single(r"^MARKETING_VERSION = ([0-9.]+)$", text, "marketing version")
    build = checks.single(r"^CURRENT_PROJECT_VERSION = ([0-9]+)$", text, "build")
    minimum = checks.single(r"^MACOSX_DEPLOYMENT_TARGET = ([0-9.]+)$", text, "minimum system")
    source = plistlib.loads(original[source_path])
    check_progression(original[config].decode(), original[cask].decode(), original[feed],
                      source["SUFeedURL"], version, build, options.reviewed_dmg_sha256)
    release = ROOT / f".local/releases/v{version}"
    embedded = ROOT / ".local/DerivedData-Release/Build/Products/Release/TernDrive.app/Contents/Info.plist"
    changed = {}

    def put(path, data):
        if data != original[path]:
            # Register the intent first. A rename can land just before an
            # interruption or cleanup error prevents the helper returning.
            changed[path] = data
            replace_checked(path, original[path], data)
            expected[path] = data

    try:
        put(config, text.encode())
        unchanged(expected)
        command = ["/bin/bash", str(ROOT / "scripts/package-release.sh")]
        if options.reviewed_dmg_sha256:
            command += ["--reviewed-dmg-sha256", options.reviewed_dmg_sha256]
        subprocess.run(command, check=True)
        unchanged(expected)
        expected[embedded] = metadata_bytes(embedded)
        info = plistlib.loads(expected[embedded])
        if not isinstance(info, dict) or not checks.manual_checks_only(info):
            raise ValueError("The Release app must allow only manual update checks.")
        if (info.get("CFBundleShortVersionString"), info.get("CFBundleVersion"), info.get("LSMinimumSystemVersion"),
                info.get("SUFeedURL"), info.get("SUPublicEDKey")) != (
                version, build, minimum, source["SUFeedURL"], source["SUPublicEDKey"]):
            raise ValueError("The Release app does not match the project, feed URL and public key.")
        image = release / f"TernDrive-{version}.dmg"
        pinned = checks.check_artifacts(release, version)
        checksum, length = pinned.dmg_sha256, pinned.dmg_length
        if options.reviewed_dmg_sha256 and options.reviewed_dmg_sha256 != checksum:
            raise ValueError("Image differs from the reviewed digest.")

        def verify_inputs():
            unchanged(expected)
            try:
                current = checks.check_artifacts(release, version)
            except (OSError, ValueError) as error:
                raise ValueError("The release artifacts changed during signing.") from error
            if current != pinned:
                raise ValueError("The release artifacts changed during signing.")

        unchanged(expected)
        print(f"Candidate DMG SHA-256: {checksum}", flush=True)
        print(f"Candidate PKG SHA-256: {pinned.pkg_sha256}", flush=True)
        output = subprocess.run([str(signer), str(image)], check=True, text=True, stdout=subprocess.PIPE).stdout
        signature = signer_result(output, length)
        verify_inputs()
        subprocess.run(["/usr/bin/xcrun", "swift", str(ROOT / "scripts/verify-update.swift"),
                        str(source_path), str(embedded), str(image), signature], check=True)
        verify_inputs()
        cask_text = unique_sub(r'^  version "[^"]+"$', f'  version "{version},{build}"', original[cask].decode())
        cask_text = unique_sub(r'^  sha256 "[^"]+"$', f'  sha256 "{checksum}"', cask_text)
        xml = feed_bytes(source["SUFeedURL"], version, build, minimum, length, signature)
        with tempfile.TemporaryDirectory(dir=release, prefix="metadata-") as folder:
            staging = Path(folder)
            (staging / "Casks").mkdir()
            (staging / "Casks/terndrive.rb").write_text(cask_text, encoding="utf-8")
            (staging / "appcast.xml").write_bytes(xml)
            staged = {staging / "Casks/terndrive.rb": cask_text.encode(), staging / "appcast.xml": xml}
            issues = checks.check(ROOT, artifacts=release, metadata_dir=staging, expected_artifacts=pinned)
            if issues:
                raise ValueError("\n".join(issues))
            unchanged(staged)
        unchanged(expected)
        put(cask, cask_text.encode())
        put(feed, xml)
        issues = checks.check(ROOT, artifacts=release, expected_artifacts=pinned)
        if issues:
            raise ValueError("\n".join(issues))
        unchanged(expected)
    except BaseException:
        # Preserve built candidates, receipts and unrelated concurrent edits.
        for path in reversed(changed):
            try:
                if metadata_bytes(path) != original[path]:
                    replace_checked(path, changed[path], original[path])
            except (ValueError, OSError) as error:
                print(f"Review {path} after failed rollback: {error}", file=sys.stderr)
        raise
    print(f"Prepared verified DMG metadata for TernDrive {version} ({build}). No files were uploaded.")
    print("Use the signed installer for protected setup. The component PKG has no separate product signature.")


def main():
    parser = argparse.ArgumentParser(prog="publish-update.sh", description=__doc__, allow_abbrev=False)
    parser.add_argument("--sign-update", type=Path, help="Local Sparkle sign_update executable")
    parser.add_argument("--version")
    parser.add_argument("--build")
    parser.add_argument("--reviewed-dmg-sha256", metavar="SHA256",
                        help="Retry metadata signing with the exact reviewed candidate. Use a previously saved digest.")
    parser.add_argument("--ad-hoc", action="store_true", help="Unsupported for protected releases")
    options = parser.parse_args()
    if options.ad_hoc:
        parser.error("Release candidates require personal signing.")
    if options.reviewed_dmg_sha256 is not None and not re.fullmatch("[0-9a-f]{64}", options.reviewed_dmg_sha256):
        parser.error("Expected a lowercase SHA-256 digest of the reviewed image.")
    for value, pattern in [(options.version, r"[0-9]{1,10}(?:[.][0-9]{1,10}){0,2}"), (options.build, r"[0-9]{1,10}")]:
        if value is not None and not re.fullmatch(pattern, value):
            parser.error("Expected a numeric version or build.")
    prepare(options)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, plistlib.InvalidFileException, ET.ParseError, ExpatError, subprocess.CalledProcessError) as error:
        sys.exit(f"Update preparation blocked: {error}")
