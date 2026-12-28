"""Offline release checks. Run python3 -B -m unittest discover -s Tests/Release."""

import base64
import contextlib
import importlib.util
import io
import os
from hashlib import sha256
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
# RFC 8032 §7.1, test 2. Public verification vector only, no signing key.
PAYLOAD = b"r"
PUBLIC = base64.b64encode(bytes.fromhex(
    "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"
)).decode()
SIGNATURE = base64.b64encode(bytes.fromhex(
    "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da"
    "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"
)).decode()
FEED_URL = "https://raw.githubusercontent.com/fixture/TernDrive/main/appcast.xml"


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="release fixtures ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        for name in ("bash", "dirname"):
            (self.bin / name).symlink_to(shutil.which(name))
        (self.bin / "python3").symlink_to(sys.executable)
        self.marker = self.root / "unexpected-command"
        # A regression must neither elevate nor have access to real build tools.
        for name in ("sudo", "security", "launchctl", "id", "xcodebuild", "xcrun", "mkdir"):
            path = self.bin / name
            path.write_text('#!/bin/sh\necho "$0" >> "$MARKER"\nexit 99\n')
            path.chmod(0o700)
        (self.root / "scripts").mkdir()
        for name in ("Install-TernDrive.command", "scripts/install-local.sh",
                     "scripts/publish-update.sh", "scripts/release_preflight.py",
                     "scripts/pkg/protected_release.py", "LocalSetup/Installer/build.py", "scripts/pkg/prepare_update.py"):
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / name, self.root / name)
        shutil.copy(self.bin / "xcodebuild", self.root / "scripts/package-release.sh")

    def invoke(self, *command):
        result = subprocess.run(
            command, cwd=self.root, timeout=10, stdin=subprocess.DEVNULL,
            capture_output=True, text=True,
            env={"PATH": str(self.bin), "HOME": str(self.root), "MARKER": str(self.marker),
                 "SUDO_USER": "fixture"},
        )
        if self.marker.exists():
            self.fail("Unexpected command: " + self.marker.read_text())
        return result

    def test_plan_without_build_or_privileges(self):
        for installer in ("./Install-TernDrive.command", "./scripts/install-local.sh"):
            with self.subTest(installer=installer):
                plan = self.invoke(installer, "--dry-run", "--derived-data", "path with spaces")
                self.assertEqual(plan.returncode, 0, plan.stderr)
                self.assertIn("Would build", plan.stdout)
                self.assertIn("path with spaces/Build/Products/Release/TernDrive.app", plan.stdout)
                self.assertIn("Plan only", plan.stdout)
                self.assertNotIn("Installation completed", plan.stdout)
                self.assertFalse((self.root / "path with spaces").exists())

    def test_help_and_invalid_options_do_not_elevate(self):
        result = self.invoke("./Install-TernDrive.command", "--help")
        self.assertEqual(result.returncode, 0)
        self.assertIn("--dry-run", result.stdout)
        for option in ("--cert", "--derived-data", "--unknown"):
            result = self.invoke("./Install-TernDrive.command", option, "--dry-run")
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("Would stage", result.stdout)

    def test_skip_build_requires_app_and_helper(self):
        command = ("./Install-TernDrive.command", "--skip-build", "--dry-run", "--derived-data", ".")
        self.assertIn("app not found", self.invoke(*command).stderr)
        debug = self.root / "Build/Products/Debug/TernDrive.app/Contents/Library/HelperTools/MacNTFSHelper"
        debug.parent.mkdir(parents=True)
        debug.write_bytes(b"fixture")
        self.assertIn("Release app not found", self.invoke(*command).stderr)
        helper = self.root / "Build/Products/Release/TernDrive.app/Contents/Library/HelperTools/MacNTFSHelper"
        helper.parent.mkdir(parents=True)
        self.assertIn("helper executable not found", self.invoke(*command).stderr)
        helper.write_bytes(b"fixture")
        plan = self.invoke(*command)
        self.assertEqual(plan.returncode, 0, plan.stderr)
        self.assertIn("Would verify the app and its embedded helper", plan.stdout)
        self.assertNotIn("Would build", plan.stdout)
        self.assertEqual(helper.read_bytes(), b"fixture")

    def test_discovery_plan_is_separate_from_protected_release(self):
        plan = self.invoke("./Install-TernDrive.command", "--ad-hoc", "--dry-run")
        self.assertEqual(plan.returncode, 0, plan.stderr)
        self.assertIn("discovery-only", plan.stdout)
        self.assertIn("DerivedData-Discovery", plan.stdout)
        self.assertNotIn("Install TernDrive.app", plan.stdout)
        self.assertFalse((self.root / ".local").exists())
        for args in (("--cert", "another"), ("--skip-build", "--ad-hoc")):
            result = self.invoke("./Install-TernDrive.command", "--dry-run", *args)
            self.assertNotEqual(result.returncode, 0)

    def metadata(self):
        config = self.root / "Configuration"
        config.mkdir()
        (config / "Base.xcconfig").write_text(
            "ARCHS = arm64\nMACOSX_DEPLOYMENT_TARGET = 27.0\n"
            "MARKETING_VERSION = 1.2.3\nCURRENT_PROJECT_VERSION = 88\n"
        )
        versions = {"CFBundleShortVersionString": "$(MARKETING_VERSION)",
                    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)"}
        (config / "Helper-Info.plist").write_bytes(plistlib.dumps(versions))
        self.daemon = config / "personal.macntfs.helper.plist"
        shutil.copy(ROOT / "Configuration/personal.macntfs.helper.plist", self.daemon)
        self.app = config / "App-Info.plist"
        self.app.write_bytes(plistlib.dumps(dict(versions, SUPublicEDKey=PUBLIC, SUFeedURL=FEED_URL,
                                                 SUEnableAutomaticChecks=False, SUAllowsAutomaticUpdates=False,
                                                 LSMinimumSystemVersion="$(MACOSX_DEPLOYMENT_TARGET)")))
        self.cask = self.root / "Casks/terndrive.rb"
        self.cask.parent.mkdir()
        self.cask.write_text(
            '  version "1.2.3,88"\n'
            f'  sha256 "{sha256(PAYLOAD).hexdigest()}"\n'
            '  url "https://github.com/fixture/TernDrive/releases/download/v#{version.csv.first}/TernDrive-#{version.csv.first}.dmg"\n'
            '  homepage "https://github.com/fixture/TernDrive"\n'
            f'    url "{FEED_URL}"\n'
            '  depends_on arch: :arm64\n  depends_on macos: :golden_gate\n'
        )
        self.feed = self.root / "appcast.xml"
        self.feed.write_text(f"""
            <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
              <channel><link>{FEED_URL}</link><item><title>TernDrive</title>
                <sparkle:version>88</sparkle:version>
                <sparkle:shortVersionString>1.2.3</sparkle:shortVersionString>
                <sparkle:minimumSystemVersion>27.0</sparkle:minimumSystemVersion>
                <enclosure url="https://github.com/fixture/TernDrive/releases/download/v1.2.3/TernDrive-1.2.3.dmg"
                    length="1" type="application/octet-stream" sparkle:version="88"
                    sparkle:shortVersionString="1.2.3" sparkle:edSignature="{SIGNATURE}" />
              </item></channel>
            </rss>""")

    def test_preflight_checks_format_not_trust(self):
        self.metadata()
        result = self.invoke("python3", "-IB", "scripts/release_preflight.py",
                             "--metadata-dir", str(self.root))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("does not verify signatures", result.stdout)

    def test_preflight_matches_app_parser_namespace_and_flat_fields(self):
        self.metadata()
        command = ("python3", "-IB", "scripts/release_preflight.py")
        feed = self.feed.read_text()
        canonical = "http://www.andymatuschak.org/xml-namespaces/sparkle"
        notes = ("<sparkle:releaseNotesLink>https://github.com/fixture/TernDrive/releases/tag/v1.2.3"
                 "</sparkle:releaseNotesLink>")
        # The historic channel has an extra root namespace. The app allows it.
        valid = feed.replace("<rss ", '<rss xmlns:dc="http://purl.org/dc/elements/1.1/" ')
        self.feed.write_text(valid.replace("</item>", notes + "</item>"))
        result = self.invoke(*command)
        self.assertEqual(result.returncode, 0, result.stderr)
        for label, changed in (
            ("renamed prefix", feed.replace("xmlns:sparkle=", "xmlns:s=").replace("sparkle:", "s:")),
            ("alias prefix", feed.replace("<rss ", f'<rss xmlns:s="{canonical}" ')
             .replace("sparkle:version", "s:version")),
            ("nested namespace", feed.replace("<item>", f'<item xmlns:sparkle="{canonical}">')),
            ("unexpected field", feed.replace("<item>", "<item><other/>")),
            ("nested markup", feed.replace("TernDrive</title>", "<b>TernDrive</b></title>")),
            ("enclosure attribute", feed.replace("<enclosure ", '<enclosure extra="a" ')),
            ("channel attribute", feed.replace("<channel>", '<channel extra="a">')),
            ("container text", feed.replace("<item>", "<item>unexpected")),
            ("tail text", feed.replace("</link>", "</link>unexpected")),
            ("enclosure text", feed.replace(" />", ">unexpected</enclosure>")),
            ("duplicate notes", feed.replace("</item>", notes * 2 + "</item>")),
            ("wrong tag", feed.replace("</item>", notes.replace("v1.2.3", "v1.2.4") + "</item>")),
            ("unrelated host", feed.replace("</item>", notes.replace("github.com", "example.invalid") + "</item>")),
        ):
            with self.subTest(label=label):
                self.assertNotEqual(changed, feed)
                self.feed.write_text(changed)
                result = self.invoke(*command)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("Blocked", result.stderr)
                self.assertNotIn("Traceback", result.stderr)

    def test_preflight_rejects_metadata_drift_and_digest_as_signature(self):
        self.metadata()
        for path, before, after, expected in (
            (self.cask, ":golden_gate", ":tahoe", "macOS 27"),
            (self.cask, ":arm64", ":intel", "arm64"),
            (self.cask, "1.2.3,88", "1.2.3,87", "Cask version"),
            (self.cask, FEED_URL, "https://example.invalid/other", "livecheck"),
            (self.feed, 'sparkle:version="88"', 'sparkle:version="87"', "enclosure"),
            (self.feed, "27.0", "26.0", "minimum system version"),
            (self.feed, SIGNATURE, "eddsa-sha256-" + sha256(PAYLOAD).hexdigest(), "Ed25519"),
            (self.feed, 'length="1"', 'length="0"', "positive byte length"),
            (self.feed, "TernDrive-1.2.3.dmg", "other.dmg", "HTTPS DMG"),
            (self.feed, "</rss>", "", "Blocked"),
        ):
            with self.subTest(expected=expected):
                saved = path.read_text()
                path.write_text(saved.replace(before, after))
                result = self.invoke("python3", "-IB", "scripts/release_preflight.py")
                self.assertEqual(result.returncode, 1)
                self.assertIn(expected, result.stderr)
                self.assertNotIn("Traceback", result.stderr)
                path.write_text(saved)

    def test_mixed_daemon_paths_block_setup(self):
        self.metadata()
        values = plistlib.loads(self.daemon.read_bytes())
        for name in ("Program", "ProgramArguments"):
            self.daemon.write_bytes(plistlib.dumps({**values, name: "/disabled"}))
            result = self.invoke("python3", "-IB", "scripts/release_preflight.py", "--signing-inputs")
            self.assertEqual(result.returncode, 1)
            self.assertIn("BundleProgram", result.stderr)

    def test_artifact_bytes_and_manifest_must_match_both_channels(self):
        self.metadata()
        dmg = self.root / "TernDrive-1.2.3.dmg"
        pkg = self.root / "TernDrive-1.2.3.pkg"
        sums = self.root / "TernDrive-1.2.3.sha256"
        dmg.write_bytes(PAYLOAD)
        pkg.write_bytes(b"package fixture")
        sums.write_text("".join(f"{sha256(p.read_bytes()).hexdigest()}  {p.name}\n" for p in (dmg, pkg)))
        command = ("python3", "-IB", "scripts/release_preflight.py", "--artifacts", str(self.root))
        result = self.invoke(*command)
        self.assertEqual(result.returncode, 0, result.stderr)
        for path, changed, expected in (
            (pkg, b"changed", "manifest"),
            (dmg, b"x", "Cask SHA-256"),
            (sums, sums.read_bytes() * 2, "manifest"),
            (self.feed, self.feed.read_bytes().replace(b'length="1"', b'length="2"'), "Appcast length"),
        ):
            with self.subTest(path=path.name):
                saved = path.read_bytes()
                path.write_bytes(changed)
                result = self.invoke(*command)
                self.assertEqual(result.returncode, 1)
                self.assertIn(expected, result.stderr)
                path.write_bytes(saved)

    def test_publish_refuses_missing_inputs_before_any_edits_or_builds(self):
        self.metadata()
        config = self.root / "Configuration/Base.xcconfig"
        preserved = {path: path.read_bytes() for path in (config, self.feed, self.cask)}
        refused = self.invoke("./scripts/publish-update.sh", "--ad-hoc")
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("personal signing", refused.stderr)
        command = ("./scripts/publish-update.sh", "--version", "3.2.1", "--build", "89")
        result = self.invoke(*command)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--sign-update", result.stderr)
        info = plistlib.loads(self.app.read_bytes())
        del info["SUPublicEDKey"]
        self.app.write_bytes(plistlib.dumps(info))
        result = self.invoke(*command, "--sign-update", str(self.bin / "xcrun"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SUPublicEDKey", result.stderr)
        for path, before in preserved.items():
            self.assertEqual(before, path.read_bytes())

    def staged_release(self):
        """Real Python coordinator and files, substituting all three Mac-only commands."""
        self.metadata()
        spec = importlib.util.spec_from_file_location("prepare_update", ROOT / "scripts/pkg/prepare_update.py")
        self.prepare = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.prepare)
        self.prepare.ROOT = self.root
        self.config = self.root / "Configuration/Base.xcconfig"
        self.original = {p: p.read_bytes() for p in (self.config, self.feed, self.cask)}
        self.release = self.root / ".local/releases/v3.2.1"
        self.release.mkdir(parents=True)
        self.image = self.release / "TernDrive-3.2.1.dmg"
        self.image.write_bytes(PAYLOAD)
        package = self.release / "TernDrive-3.2.1.pkg"
        package.write_bytes(b"protected package fixture")
        (self.release / "TernDrive-3.2.1.sha256").write_text("".join(
            f"{sha256(p.read_bytes()).hexdigest()}  {p.name}\n" for p in (self.image, package)
        ))
        self.built = self.root / ".local/DerivedData-Release/Build/Products/Release/TernDrive.app/Contents/Info.plist"
        self.built.parent.mkdir(parents=True)
        self.built.write_bytes(plistlib.dumps(dict(
            SUFeedURL=FEED_URL, SUPublicEDKey=PUBLIC, CFBundleShortVersionString="3.2.1",
            SUEnableAutomaticChecks=False, SUAllowsAutomaticUpdates=False,
            CFBundleVersion="89", LSMinimumSystemVersion="27.0"
        )))
        self.signer = self.bin / "xcrun"
        self.signature_output = f'sparkle:edSignature="{SIGNATURE}" length="1"'
        self.failure = None
        self.calls = []
        self.argv = ["publish-update.sh", "--version", "3.2.1", "--build", "89", "--sign-update", str(self.signer)]

    def stage_commands(self, command, *, check, **kwargs):
        self.assertTrue(check)
        self.calls.append(command)
        if command[0] == "/bin/bash":
            self.assertEqual(command[1], str(self.root / "scripts/package-release.sh"))
            self.assertIn("CURRENT_PROJECT_VERSION = 89", self.config.read_text())
            return subprocess.CompletedProcess(command, 0)
        if command[0] == str(self.signer):
            self.assertEqual(command[1:], [str(self.image)])
            if self.failure == "changed image":
                self.image.write_bytes(b"changed")
            if self.failure == "changed key":
                self.built.write_bytes(plistlib.dumps({"SUPublicEDKey": "changed"}))
            return subprocess.CompletedProcess(command, 0, stdout=self.signature_output)
        self.assertEqual(command, ["/usr/bin/xcrun", "swift", str(self.root / "scripts/verify-update.swift"),
                                   str(self.app), str(self.built), str(self.image), SIGNATURE])
        if self.failure == "verification":
            raise subprocess.CalledProcessError(1, command)
        if self.failure == "concurrent edit":
            self.feed.write_bytes(b"operator edit")
        return subprocess.CompletedProcess(command, 0)

    def prepare_metadata(self, *args):
        with contextlib.ExitStack() as stack:
            for name in ("getuid", "geteuid"):
                stack.enter_context(mock.patch.object(os, name, return_value=501))
            stack.enter_context(mock.patch.object(sys, "platform", "darwin"))
            stack.enter_context(mock.patch.object(sys, "argv", self.argv + list(args)))
            stack.enter_context(mock.patch.object(subprocess, "run", side_effect=self.stage_commands))
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            self.prepare.main()

    def test_preparation_syncs_only_after_verification(self):
        self.staged_release()
        self.prepare_metadata()
        self.assertEqual(len(self.calls), 3)
        self.assertIn('version "3.2.1,89"', self.cask.read_text())
        self.assertIn('sparkle:edSignature="' + SIGNATURE + '"', self.feed.read_text())
        self.assertIn("MARKETING_VERSION = 3.2.1", self.config.read_text())
        self.assertEqual(self.prepare.checks.check(self.root, artifacts=self.release), [])

    def test_signer_output_requires_one_canonical_signature(self):
        self.staged_release()
        for output in ("", "eddsa-sha256-" + sha256(PAYLOAD).hexdigest(), (self.signature_output + " ") * 2):
            with self.subTest(output=output):
                self.signature_output = output
                with self.assertRaisesRegex(ValueError, "signature"):
                    self.prepare_metadata()
                for path, original in self.original.items():
                    self.assertEqual(path.read_bytes(), original)

    def test_verifier_failure_rolls_back_and_reviewed_retry_is_pinned(self):
        self.staged_release()
        self.failure = "verification"
        with self.assertRaises(subprocess.CalledProcessError):
            self.prepare_metadata()
        for path, original in self.original.items():
            self.assertEqual(path.read_bytes(), original)
        self.assertEqual(self.image.read_bytes(), PAYLOAD)
        self.failure = None
        with self.assertRaisesRegex(ValueError, "reviewed digest"):
            self.prepare_metadata("--reviewed-dmg-sha256", "a" * 64)
        self.assertEqual(len(self.calls), 4)
        pin = sha256(PAYLOAD).hexdigest()
        self.prepare_metadata("--reviewed-dmg-sha256", pin)
        self.assertEqual(self.calls[-3][-2:], ["--reviewed-dmg-sha256", pin])
        self.assertEqual(self.prepare.checks.check(self.root, artifacts=self.release), [])

    def test_substituted_artifact_or_embedded_key_aborts_signing(self):
        self.staged_release()
        for self.failure in ("changed image", "changed key"):
            with self.subTest(failure=self.failure):
                with self.assertRaisesRegex(ValueError, "changed during signing"):
                    self.prepare_metadata()
                self.image.write_bytes(PAYLOAD)
                for path, original in self.original.items():
                    self.assertEqual(path.read_bytes(), original)
        self.calls.clear()
        with self.assertRaisesRegex(ValueError, "Release app"):
            self.prepare_metadata()
        self.assertEqual(len(self.calls), 1)

    def test_preserve_concurrent_feed_edit_and_roll_back_other_files(self):
        self.staged_release()
        self.failure = "concurrent edit"
        with self.assertRaisesRegex(ValueError, "unexpected changes"):
            self.prepare_metadata()
        self.assertEqual(self.feed.read_bytes(), b"operator edit")
        for path in (self.cask, self.config):
            self.assertEqual(path.read_bytes(), self.original[path])

    @unittest.skipUnless(sys.platform == "darwin", "CryptoKit needs a Mac")
    def test_cryptokit_binds_signature_to_image_and_embedded_key(self):
        self.metadata()
        image = self.root / "payload"
        embedded = self.root / "Info.plist"
        source = plistlib.loads(self.app.read_bytes())
        args = ["/usr/bin/xcrun", "swift", ROOT / "scripts/verify-update.swift", self.app, embedded, image]

        def verify(key, embedded_key, payload, signature):
            self.app.write_bytes(plistlib.dumps(dict(source, SUPublicEDKey=key)))
            info = {} if embedded_key is None else dict(source, SUPublicEDKey=embedded_key)
            embedded.write_bytes(plistlib.dumps(info))
            image.write_bytes(payload)
            return subprocess.run([*args, signature], capture_output=True, text=True, timeout=90)

        valid = verify(PUBLIC, PUBLIC, PAYLOAD, SIGNATURE)
        self.assertEqual(valid.returncode, 0, valid.stderr)

        # RFC 8032 §7.1 test 1 authenticates an empty message under a different public key.
        other_key = base64.b64encode(bytes.fromhex(
            "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
        )).decode()
        other_signature = base64.b64encode(bytes.fromhex(
            "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
            "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
        )).decode()
        # Nonzero padding bits encode the same bytes in permissive decoders.
        alternate_key = PUBLIC[:-2] + "x="
        alternate_signature = SIGNATURE[:-3] + "B=="
        for original, alternate in ((PUBLIC, alternate_key), (SIGNATURE, alternate_signature)):
            self.assertNotEqual(original, alternate)
            self.assertEqual(base64.b64decode(original), base64.b64decode(alternate))
        zero_key = base64.b64encode(bytes(32)).decode()
        zero_signature = base64.b64encode(bytes(64)).decode()
        for label, key, embedded_key, payload, signature in (
            ("same-length payload change", PUBLIC, PUBLIC, b"x", SIGNATURE),
            ("missing embedded key", PUBLIC, None, PAYLOAD, SIGNATURE),
            ("different embedded key", PUBLIC, other_key, PAYLOAD, SIGNATURE),
            ("wrong matching keys", other_key, other_key, PAYLOAD, SIGNATURE),
            ("different signature", PUBLIC, PUBLIC, PAYLOAD, other_signature),
            ("noncanonical key", alternate_key, alternate_key, PAYLOAD, SIGNATURE),
            ("noncanonical embedded key", PUBLIC, alternate_key, PAYLOAD, SIGNATURE),
            ("noncanonical signature", PUBLIC, PUBLIC, PAYLOAD, alternate_signature),
            ("wrong key length", SIGNATURE, SIGNATURE, PAYLOAD, SIGNATURE),
            ("wrong signature length", PUBLIC, PUBLIC, PAYLOAD, PUBLIC),
            ("zero key", zero_key, zero_key, PAYLOAD, SIGNATURE),
            ("zero signature", PUBLIC, PUBLIC, PAYLOAD, zero_signature),
            ("empty image", other_key, other_key, b"", other_signature),
        ):
            with self.subTest(case=label):
                rejected = verify(key, embedded_key, payload, signature)
                self.assertEqual(rejected.returncode, 1, rejected.stderr)
                self.assertIn("Update signature verification failed.", rejected.stderr)


if __name__ == "__main__":
    unittest.main()
