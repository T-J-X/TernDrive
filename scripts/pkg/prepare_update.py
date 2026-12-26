"""Build and sign the local update metadata. This command never uploads a release."""
import argparse
from datetime import datetime, timezone
from email.utils import format_datetime
from hashlib import sha256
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
    if not stat.S_ISREG(mode) or path.read_bytes() != previous:
        raise ValueError(f"Preserving unexpected changes to {path}")
    stream = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    staging = Path(stream.name)
    try:
        with stream:
            stream.write(data)
        staging.chmod(stat.S_IMODE(mode))
        if not stat.S_ISREG(path.lstat().st_mode) or path.read_bytes() != previous:
            raise ValueError(f"Preserving unexpected changes to {path}")
        os.replace(staging, path)
    finally:
        staging.unlink(missing_ok=True)


def digest(path):
    state = sha256()
    if not stat.S_ISREG(path.lstat().st_mode) or path.stat().st_size <= 0:
        raise ValueError("A nonempty, regular DMG is required")
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            state.update(block)
    return state.hexdigest()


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


def prepare(options):
    issues = checks.check(ROOT, signing_inputs=True)
    if issues:
        raise ValueError("\n".join(issues))
    signer = options.sign_update
    if not signer or not signer.is_absolute() or not signer.is_file() or not os.access(signer, os.X_OK):
        raise ValueError("Specify a local Sparkle signer with --sign-update /path/to/Sparkle/bin/sign_update")
    if sys.platform != "darwin" or os.geteuid() != os.getuid() or os.geteuid() == 0:
        raise ValueError("Use macOS as the ordinary signed-in user.")
    config = ROOT / "Configuration/Base.xcconfig"
    cask = ROOT / "Casks/terndrive.rb"
    feed = ROOT / "appcast.xml"
    if not all(stat.S_ISREG(path.lstat().st_mode) for path in (config, cask, feed)):
        raise ValueError("Expected ordinary project, Cask and feed files.")
    original = {path: path.read_bytes() for path in (config, cask, feed)}
    text = original[config].decode()
    if options.version:
        text = unique_sub(r"^MARKETING_VERSION = .*$", "MARKETING_VERSION = " + options.version, text)
    if options.build:
        text = unique_sub(r"^CURRENT_PROJECT_VERSION = .*$", "CURRENT_PROJECT_VERSION = " + options.build, text)
    version = checks.single(r"^MARKETING_VERSION = ([0-9.]+)$", text, "marketing version")
    build = checks.single(r"^CURRENT_PROJECT_VERSION = ([0-9]+)$", text, "build")
    minimum = checks.single(r"^MACOSX_DEPLOYMENT_TARGET = ([0-9.]+)$", text, "minimum system")
    release = ROOT / f".local/releases/v{version}"
    source_path = ROOT / "Configuration/App-Info.plist"
    source = checks.read_plist(source_path)
    embedded = ROOT / ".local/DerivedData-Release/Build/Products/Release/TernDrive.app/Contents/Info.plist"
    changed = {}

    def put(path, data):
        if data != original[path]:
            replace_checked(path, original[path], data)
            changed[path] = data

    try:
        put(config, text.encode())
        command = ["/bin/bash", str(ROOT / "scripts/package-release.sh")]
        if options.reviewed_dmg_sha256:
            command += ["--reviewed-dmg-sha256", options.reviewed_dmg_sha256]
        subprocess.run(command, check=True)
        info = checks.read_plist(embedded)
        if (info.get("CFBundleShortVersionString"), info.get("CFBundleVersion"), info.get("LSMinimumSystemVersion"),
                info.get("SUFeedURL"), info.get("SUPublicEDKey")) != (
                version, build, minimum, source["SUFeedURL"], source["SUPublicEDKey"]):
            raise ValueError("The Release app does not match the project, feed URL and public key.")
        image = release / f"TernDrive-{version}.dmg"
        checksum, length = digest(image), image.stat().st_size
        if options.reviewed_dmg_sha256 and options.reviewed_dmg_sha256 != checksum:
            raise ValueError("Image differs from the reviewed digest.")
        checks.check_artifacts(release, version, checksum, str(length))
        print(f"Candidate DMG SHA-256: {checksum}", flush=True)
        output = subprocess.run([str(signer), str(image)], check=True, text=True, stdout=subprocess.PIPE).stdout
        signatures = re.findall(r'(?:^|\s)sparkle:edSignature="([A-Za-z0-9+/]{86}==)"(?=\s|$)', output)
        if len(signatures) != 1 or not checks.encoded(signatures[0], 64):
            raise ValueError("Expected one Ed25519 signature from sign_update.")
        signature = signatures[0]
        subprocess.run(["/usr/bin/xcrun", "swift", str(ROOT / "scripts/verify-update.swift"),
                        str(source_path), str(embedded), str(image), signature], check=True)
        if (checksum != digest(image) or checks.read_plist(source_path) != source
                or checks.read_plist(embedded) != info or config.read_bytes() != text.encode()):
            raise ValueError("The disk image or update configuration changed during signing.")
        cask_text = unique_sub(r'^  version "[^"]+"$', f'  version "{version},{build}"', original[cask].decode())
        cask_text = unique_sub(r'^  sha256 "[^"]+"$', f'  sha256 "{checksum}"', cask_text)
        xml = feed_bytes(source["SUFeedURL"], version, build, minimum, length, signature)
        with tempfile.TemporaryDirectory(dir=release, prefix="metadata-") as folder:
            staging = Path(folder)
            (staging / "Casks").mkdir()
            (staging / "Casks/terndrive.rb").write_text(cask_text, encoding="utf-8")
            (staging / "appcast.xml").write_bytes(xml)
            issues = checks.check(ROOT, artifacts=release, metadata_dir=staging)
            if issues:
                raise ValueError("\n".join(issues))
        put(cask, cask_text.encode())
        put(feed, xml)
        if checks.check(ROOT, artifacts=release):
            raise ValueError("The project changed during final metadata checks.")
    except BaseException:
        # Preserve built candidates, receipts and unrelated concurrent edits.
        for path in reversed(changed):
            try:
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
