#!/usr/bin/env python3
"""Check TernDrive's local release metadata without building, signing or fetching it."""

import argparse
import base64
import binascii
from hashlib import sha256
from io import StringIO
from pathlib import Path
import plistlib
import re
import stat
import sys
import xml.etree.ElementTree as ET
from xml.parsers.expat import ExpatError


SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def encoded(value, length):
    """Check canonical base64 and length only. This cannot authenticate a download."""
    try:
        data = base64.b64decode(value, validate=True)
    except (TypeError, ValueError, binascii.Error):
        return False
    return len(data) == length and base64.b64encode(data).decode("ascii") == value


def read_plist(path):
    data = plistlib.loads(path.read_bytes())
    if not isinstance(data, dict):
        raise ValueError(f"{path.name} must contain a dictionary")
    return data


def single(pattern, text, name):
    values = re.findall(pattern, text, re.MULTILINE)
    if len(values) != 1:
        raise ValueError(f"Expected exactly one {name}")
    return values[0]


def check_artifacts(directory, version, cask_hash, length):
    """Compare the two local files with the generated shasum manifest and both channels."""
    stem = f"TernDrive-{version}"
    expected = set()
    for extension in ("dmg", "pkg"):
        path = directory / f"{stem}.{extension}"
        if not stat.S_ISREG(path.lstat().st_mode) or not path.stat().st_size:
            raise ValueError(f"{path.name} must be a nonempty regular file")
        digest = sha256()
        with path.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
        if extension == "dmg":
            if cask_hash != digest.hexdigest():
                raise ValueError("Cask SHA-256 differs from the DMG")
            if length != str(path.stat().st_size):
                raise ValueError("Appcast length differs from the DMG")
        expected.add(f"{digest.hexdigest()}  {path.name}")
    manifest = directory / f"{stem}.sha256"
    if not stat.S_ISREG(manifest.lstat().st_mode):
        raise ValueError("Expected a regular checksum manifest")
    lines = manifest.read_text(encoding="utf-8").splitlines()
    if len(lines) != 2 or set(lines) != expected:
        raise ValueError("Checksum manifest must match both the DMG and PKG")


def release_base(feed_url):
    # Match the swift checker. Matching configuration is not proof of repository ownership.
    owner = re.fullmatch(r"https://raw[.]githubusercontent[.]com/([A-Za-z0-9-]+)/TernDrive/main/appcast[.]xml",
                         feed_url if isinstance(feed_url, str) else "")
    if not owner:
        raise ValueError("SUFeedURL must match the configured TernDrive feed format")
    return f"https://github.com/{owner[1]}/TernDrive/releases"


def parse_feed(raw):
    """Match the qualified names and flat RSS fields accepted by the app's SparkleAppcastParser."""
    if not 0 < len(raw) <= 512 * 1024 or b"<!DOCTYPE" in raw or b"<!ENTITY" in raw or b"\x00" in raw:
        raise ValueError("Invalid or oversized appcast XML")
    # ElementTree normally erases prefixes. The app requires the literal sparkle prefix on rss.
    events = ET.iterparse(StringIO(raw.decode("utf-8")), events=("start-ns", "start"))
    started = False
    sparkle = False
    for event, value in events:
        if event == "start":
            started = True
        else:
            prefix, uri = value
            if started or not prefix or (prefix == "sparkle") != (uri == SPARKLE[1:-1]):
                raise ValueError("Unexpected appcast namespace or namespace rebinding")
            sparkle |= prefix == "sparkle"
    if not sparkle:
        raise ValueError("Appcast needs xmlns:sparkle on rss")

    feed = events.root
    allowed_children = {
        "rss": {"channel"},
        "channel": {"item", "title", "link", "description", "language"},
        "item": {"title", "pubDate", "description", "enclosure", SPARKLE + "version",
                 SPARKLE + "shortVersionString", SPARKLE + "minimumSystemVersion", SPARKLE + "releaseNotesLink"},
    }
    enclosure_fields = {"url", "length", "type", SPARKLE + "version", SPARKLE + "shortVersionString",
                        SPARKLE + "edSignature"}
    for element in feed.iter():
        children = allowed_children.get(element.tag, set())
        if any(child.tag not in children or (child.tail or "").strip() for child in element):
            raise ValueError("Appcast has an unexpected element or text")
        if (children or element.tag == "enclosure") and (element.text or "").strip():
            raise ValueError("Appcast has unexpected text in a container")
        if element.tag == "item" and len({field.tag for field in element}) != len(element):
            raise ValueError("Duplicate appcast item field")
        attributes = enclosure_fields if element.tag == "enclosure" else set()
        if element is not feed and set(element.attrib) - attributes:
            raise ValueError("Unexpected appcast attribute")
    return feed


def check(root, signing_inputs=False, metadata_dir=None, artifacts=None):
    errors = []
    metadata_dir = metadata_dir or root
    app = read_plist(root / "Configuration/App-Info.plist")
    if not encoded(app.get("SUPublicEDKey"), 32):
        errors.append("Configuration/App-Info.plist needs a base64 32-byte SUPublicEDKey")

    config = (root / "Configuration/Base.xcconfig").read_text(encoding="utf-8")

    def setting(name):
        return single(rf"^[ \t]*{name}[ \t]*=[ \t]*([^/\n]+?)[ \t]*(?://.*)?$", config, name)

    minimum = setting("MACOSX_DEPLOYMENT_TARGET")
    cask = (metadata_dir / "Casks/terndrive.rb").read_text(encoding="utf-8")
    # Homebrew's MacOSVersion::RELEASES maps golden_gate to macOS 27.
    if setting("ARCHS") != "arm64" or re.findall(r"^  depends_on arch: (.+)$", cask, re.M) != [":arm64"]:
        errors.append("Project and Cask must both target arm64")
    if minimum != "27.0" or re.findall(r"^  depends_on macos: (.+)$", cask, re.M) != [":golden_gate"]:
        errors.append("Project and Cask must both target macOS 27 (:golden_gate)")
    version = setting("MARKETING_VERSION")
    build = setting("CURRENT_PROJECT_VERSION")
    if not re.fullmatch(r"[0-9]{1,10}(?:[.][0-9]{1,10}){0,2}", version) or not re.fullmatch("[0-9]{1,10}", build):
        raise ValueError("Expected numeric project version and build")
    daemon = read_plist(root / "Configuration/personal.macntfs.helper.plist")
    if (daemon.get("BundleProgram") != "Contents/Library/HelperTools/MacNTFSHelper"
            or daemon.get("Label") != "personal.macntfs.helper"
            or daemon.get("MachServices") != {"personal.macntfs.helper": True}
            or any(name in daemon for name in ("Program", "ProgramArguments"))):
        errors.append("Bundled daemon must have a single BundleProgram for MacNTFSHelper")
    feed_url = app.get("SUFeedURL")
    base = release_base(feed_url)
    livecheck = single(r'^    url "([^"]+)"$', cask, "Cask livecheck URL")
    if feed_url != livecheck:
        errors.append("SUFeedURL and Cask livecheck must match")
    if any(name in cask for name in ("uninstall launchctl", "/Library/PrivilegedHelperTools/",
                                     '"/Library/Application Support/TernDrive')):
        errors.append("Cask removal cannot manage the protected installation")

    expected = f"{version},{build}"
    helper = read_plist(root / "Configuration/Helper-Info.plist")
    for name, info in (("App", app), ("Helper", helper)):
        if (info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")) != (
            "$(MARKETING_VERSION)", "$(CURRENT_PROJECT_VERSION)"
        ):
            errors.append(f"{name}-Info.plist must use the project's version and build")
    if app.get("LSMinimumSystemVersion") != "$(MACOSX_DEPLOYMENT_TARGET)":
        errors.append("App-Info.plist must use MACOSX_DEPLOYMENT_TARGET")

    if signing_inputs:
        return errors
    if single(r'^  version "([^"]+)"$', cask, "Cask version") != expected:
        errors.append(f"Cask version must be {expected}")
    cask_hash = single(r'^  sha256 "([^"]+)"$', cask, "Cask SHA-256")
    if not re.fullmatch(r"[0-9a-f]{64}", cask_hash):
        errors.append("Cask needs the DMG SHA-256")

    feed = parse_feed((metadata_dir / "appcast.xml").read_bytes())
    if (feed.tag != "rss" or feed.get("version") != "2.0" or len(feed.findall("channel")) != 1
            or len(feed.findall("./channel/link")) != 1 or feed.findtext("./channel/link") != feed_url):
        errors.append("SUFeedURL, appcast channel and Cask livecheck need the same HTTPS URL and RSS 2.0 schema")
    items = feed.findall("./channel/item")
    if len(items) != 1 or len(items[0].findall("enclosure")) != 1:
        raise ValueError("Generated appcast needs exactly one item and enclosure")
    item = items[0]
    enclosure = item.find("enclosure")
    notes = item.findtext(SPARKLE + "releaseNotesLink")
    if notes is not None and notes.strip() != f"{base}/tag/v{version}":
        errors.append("Appcast release notes must use the configured version tag URL")
    if any(len(item.findall(field)) != 1 for field in (
            "title", SPARKLE + "version", SPARKLE + "shortVersionString", SPARKLE + "minimumSystemVersion")):
        errors.append("Appcast items must have unique title, version, build and minimum system version fields")
    if not (item.findtext("title") or "").strip() or enclosure.get("type") != "application/octet-stream":
        errors.append("Expected a release title and binary enclosure")
    for name, value in (("version", build), ("shortVersionString", version)):
        if item.findtext(SPARKLE + name) != value or enclosure.get(SPARKLE + name) != value:
            errors.append(f"Appcast item and enclosure need sparkle:{name} {value}")
    if item.findtext(SPARKLE + "minimumSystemVersion") != minimum:
        errors.append(f"Appcast minimum system version must be {minimum}")
    if not encoded(enclosure.get(SPARKLE + "edSignature"), 64):
        errors.append("Appcast needs a base64 64-byte Ed25519 signature")
    if (not re.fullmatch("[1-9][0-9]{0,19}", enclosure.get("length", ""))
            or int(enclosure.get("length")) > 2**64 - 1):
        errors.append("Appcast enclosure needs a positive byte length")
    cask_url = single(r'^  url "([^"]+)"$', cask, "Cask download URL").replace(
        "#{version.csv.first}", version
    )
    if (cask_url != f"{base}/download/v{version}/TernDrive-{version}.dmg"
            or enclosure.get("url") != cask_url):
        errors.append("Appcast and Cask need the same versioned HTTPS DMG URL")
    if artifacts:
        check_artifacts(artifacts, version, cask_hash, enclosure.get("length"))
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--signing-inputs", action="store_true",
                      help="Check public key format and Cask target before building an update")
    mode.add_argument("--artifacts", type=Path,
                      help="Also compare the local DMG, PKG and SHA-256 manifest in this directory")
    parser.add_argument("--metadata-dir", type=Path,
                        help="Check staged appcast.xml and Casks/ instead of the committed copies")
    args = parser.parse_args()
    try:
        errors = check(args.root, args.signing_inputs, args.metadata_dir, args.artifacts)
    except (OSError, ValueError, plistlib.InvalidFileException, ET.ParseError, ExpatError) as exc:
        errors = [str(exc)]
    for message in errors:
        print(f"Blocked: {message}", file=sys.stderr)
    if not errors:
        label = "Public key format and Cask target" if args.signing_inputs else "Release metadata format"
        if args.artifacts:
            label += " and artifact checksums"
        print(f"{label} OK. This check does not verify signatures.")
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
