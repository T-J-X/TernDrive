"""Offline update metadata checks. Use public test vectors and in-memory files only."""
import base64
from contextlib import ExitStack, nullcontext, redirect_stderr, redirect_stdout
from hashlib import sha256
import importlib.util
from io import BytesIO, StringIO
from pathlib import Path, PurePosixPath
import plistlib
import stat
import subprocess
from types import SimpleNamespace
import unittest
from unittest import mock

from test_release import FEED_URL, PAYLOAD, PUBLIC, SIGNATURE

ROOT = Path(__file__).resolve().parents[2]


def module(name, relative):
    spec = importlib.util.spec_from_file_location(name, ROOT / relative)
    loaded = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(loaded)
    return loaded


prepare = module("prepare_update", "scripts/pkg/prepare_update.py")
checks = prepare.checks
protected = module("prepare_protected", "LocalSetup/prepare_protected_install.py")


class MemoryPath(PurePosixPath):
    """The parser reads exactly these bytes. No path maps to a real file."""

    def read_bytes(self):
        return self.files[self]

    def read_text(self, encoding="utf-8"):
        return self.read_bytes().decode(encoding)

    def write_bytes(self, data):
        self.files[self] = data
        return len(data)

    def write_text(self, text, encoding="utf-8"):
        self.write_bytes(text.encode(encoding))
        return len(text)

    def is_file(self):
        return self in self.files

    def lstat(self):
        if not self.is_file():
            raise FileNotFoundError(str(self))
        return SimpleNamespace(st_mode=stat.S_IFREG | 0o600, st_size=len(self.files[self]), st_nlink=1,
                               st_dev=1, st_ino=hash(self), st_ctime_ns=1, st_mtime_ns=1)

    stat = lstat

    def mkdir(self):
        pass

    def chmod(self, mode):
        if mode != 0o600:
            raise AssertionError("A private metadata file changed mode")

    def unlink(self, missing_ok):
        if not missing_ok:
            raise AssertionError("Unexpected unlink")
        self.files.pop(self, None)

    def open(self, mode, **kwargs):
        if mode != "rb":
            raise AssertionError(mode)
        stream = BytesIO(self.read_bytes())
        stream.fileno = lambda: self
        return stream


class StagingBuffer(BytesIO):
    """The production replacement helper uses a same-directory staging file."""

    def __init__(self, *, dir, delete):
        super().__init__()
        self.name = dir / ".temporary"
        if delete:
            raise AssertionError("Unexpected automatic replacement")

    def close(self):
        if not self.closed:
            self.name.write_bytes(self.getvalue())
        super().close()


class MetadataFixture(unittest.TestCase):
    def setUp(self):
        memory = type("FixturePath", (MemoryPath,), {"files": {}})
        self.root = memory("/fixture-only")
        config = self.root / "Configuration"
        self.base = config / "Base.xcconfig"
        self.base.write_text("ARCHS = arm64\nMACOSX_DEPLOYMENT_TARGET = 27.0\n"
                             "MARKETING_VERSION = 1.2.3\nCURRENT_PROJECT_VERSION = 88\n")
        version = {"CFBundleShortVersionString": "$(MARKETING_VERSION)",
                   "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)"}
        (config / "Helper-Info.plist").write_bytes(plistlib.dumps(version))
        (config / "personal.macntfs.helper.plist").write_bytes(plistlib.dumps({
            "BundleProgram": "Contents/Library/HelperTools/MacNTFSHelper", "Label": "personal.macntfs.helper",
            "MachServices": {"personal.macntfs.helper": True},
        }))
        self.app = config / "App-Info.plist"
        self.info = dict(version, SUFeedURL=FEED_URL, SUPublicEDKey=PUBLIC, SUEnableAutomaticChecks=False,
                         SUAllowsAutomaticUpdates=False, LSMinimumSystemVersion="$(MACOSX_DEPLOYMENT_TARGET)")
        self.app.write_bytes(plistlib.dumps(self.info))
        self.cask = self.root / "Casks/terndrive.rb"
        self.cask.write_text(
            '  version "1.2.3,88"\n'
            f'  sha256 "{sha256(PAYLOAD).hexdigest()}"\n'
            '  homepage "https://github.com/fixture/TernDrive"\n'
            '  url "https://github.com/fixture/TernDrive/releases/download/v#{version.csv.first}/TernDrive-#{version.csv.first}.dmg"\n'
            f'    url "{FEED_URL}"\n'
            '  depends_on arch: :arm64\n  depends_on macos: :golden_gate\n'
        )
        self.feed = self.root / "appcast.xml"
        self.xml = prepare.feed_bytes(FEED_URL, "1.2.3", "88", "27.0", len(PAYLOAD), SIGNATURE)
        self.feed.write_bytes(self.xml)


class UpdateContractTests(MetadataFixture):
    def test_public_vector_metadata_and_output_agree(self):
        self.assertEqual(checks.check(self.root), [])
        self.assertEqual(checks.check(self.root, signing_inputs=True), [])
        pair = f'sparkle:edSignature="{SIGNATURE}" length="1"'
        self.assertEqual(prepare.signer_result(pair + "\n", len(PAYLOAD)), SIGNATURE)

    def test_keys_and_signatures_must_be_canonical_nonzero_base64(self):
        for expected, size in [(PUBLIC, 32), (SIGNATURE, 64)]:
            self.assertTrue(checks.encoded(expected, size))
            unpadded = expected.rstrip("=")
            alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
            index = alphabet.index(unpadded[-1])
            alias = unpadded[:-1] + alphabet[index + 1] + expected[len(unpadded):]
            self.assertEqual(base64.b64decode(expected), base64.b64decode(alias))
            for invalid in [None, "", expected.encode(), expected + "\n", unpadded, alias,
                            base64.b64encode(bytes(size)).decode(), "eddsa-sha256-" + sha256(PAYLOAD).hexdigest()]:
                with self.subTest(size=size, value=type(invalid).__name__):
                    self.assertFalse(checks.encoded(invalid, size))

    def test_signer_requires_one_complete_pair_and_exact_length(self):
        sig = f'sparkle:edSignature="{SIGNATURE}"'
        valid = sig + ' length="1"'
        for invalid in ["", sig, valid + " " + sig, 'length="1" ' + valid, "notice " + valid,
                        valid + "\nextra", valid + ' length="1"', valid.replace("==", ""),
                        valid.replace(SIGNATURE, base64.b64encode(bytes(64)).decode()),
                        *(sig + f' length="{length}"' for length in ("0", "01", "2", "+1", "１", "18446744073709551616"))]:
            with self.assertRaisesRegex(ValueError, "signature"):
                prepare.signer_result(invalid, 1)
        with self.assertRaisesRegex(ValueError, "length"):
            prepare.signer_result(valid, 2)

    def test_automatic_update_settings_must_be_explicit_booleans(self):
        for field in ["SUEnableAutomaticChecks", "SUAllowsAutomaticUpdates"]:
            for value in [None, True, 0, "false"]:
                info = self.info.copy()
                if value is None:
                    del info[field]
                else:
                    info[field] = value
                self.app.write_bytes(plistlib.dumps(info))
                self.assertFalse(checks.manual_checks_only(info))
                self.assertIn(field, " ".join(checks.check(self.root, signing_inputs=True)))

    def test_missing_public_key_blocks_signing_inputs(self):
        for invalid in [None, SIGNATURE, base64.b64encode(bytes(32)).decode()]:
            info = self.info.copy()
            if invalid is None:
                del info["SUPublicEDKey"]
            else:
                info["SUPublicEDKey"] = invalid
            self.app.write_bytes(plistlib.dumps(info))
            self.assertIn("SUPublicEDKey", " ".join(checks.check(self.root, signing_inputs=True)))

    def test_wrong_cask_publisher_or_template_blocks_before_packaging(self):
        original = self.cask.read_text()
        for before, after in [
            ('homepage "https://github.com/fixture/', 'homepage "https://github.com/other/'),
            ('url "https://github.com/fixture/', 'url "https://github.com/other/'),
            ("raw.githubusercontent.com/fixture/", "raw.githubusercontent.com/other/"),
            ("#{version.csv.first}", "1.2.3"), ("TernDrive-#", "different-#"),
        ]:
            with self.subTest(before=before):
                self.cask.write_text(original.replace(before, after))
                self.assertTrue(checks.check(self.root, signing_inputs=True))

    def test_historical_enclosure_cannot_pass_without_signature_or_with_digest(self):
        for invalid in ["", "eddsa-sha256-" + sha256(PAYLOAD).hexdigest(), base64.b64encode(bytes(64)).decode()]:
            self.feed.write_bytes(self.xml.replace(SIGNATURE.encode(), invalid.encode()))
            self.assertIn("Ed25519", " ".join(checks.check(self.root)))
        self.feed.write_bytes(self.xml.replace(f'sparkle:edSignature="{SIGNATURE}"'.encode(), b""))
        self.assertIn("Ed25519", " ".join(checks.check(self.root)))

    def test_minimum_system_is_consistent_in_source_project_cask_and_feed(self):
        for path, before, after in [(self.app, "$(MACOSX_DEPLOYMENT_TARGET)", "27.0"),
                                    (self.base, "27.0", "26.0"), (self.cask, ":golden_gate", ":tahoe"),
                                    (self.feed, "27.0", "26.0")]:
            original = path.read_text()
            path.write_text(original.replace(before, after))
            self.assertTrue(checks.check(self.root))
            path.write_text(original)

    def test_component_preparation_requires_the_minimum_and_existing_helper_binding(self):
        info = {"LSMinimumSystemVersion": "27.0", "MacNTFSHelperRequirement": "expected fixture",
                "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "88"}
        self.assertEqual(protected.validate_candidate_info(info, "expected fixture"), ("1.2.3", "88"))
        for version, build in [("1.2.3.4", "88"), ("11111111111", "11"), (1, "88"), ("1.2.3", 88),
                               ("2.1", "10000000000"), ("2.1", "４"), ("2.1", "88\n")]:
            with self.assertRaisesRegex(SystemExit, "version"):
                protected.validate_candidate_info(dict(info, CFBundleShortVersionString=version,
                                                       CFBundleVersion=build), "expected fixture")
        for minimum in [None, "", 27, ["27.0"], "27", "26.0", "27.1", "$(MACOSX_DEPLOYMENT_TARGET)"]:
            with self.assertRaisesRegex(SystemExit, "LSMinimumSystemVersion"):
                protected.validate_candidate_info(dict(info, LSMinimumSystemVersion=minimum), "expected fixture")
        with self.assertRaisesRegex(SystemExit, "helper requirement"):
            protected.validate_candidate_info(info, "different fixture")


class PreparationContractTests(MetadataFixture):
    """Run the real coordinator against modelled metadata, commands and atomic renames."""

    def setUp(self):
        super().setUp()
        self.artifacts = self.root / ".local/releases/v3.2.1"
        self.image = self.artifacts / "TernDrive-3.2.1.dmg"
        self.pkg = self.artifacts / "TernDrive-3.2.1.pkg"
        self.manifest = self.artifacts / "TernDrive-3.2.1.sha256"
        self.image.write_bytes(PAYLOAD)
        self.pkg.write_bytes(b"original package fixture")
        self.refresh_manifest()
        self.built = self.root / ".local/DerivedData-Release/Build/Products/Release/TernDrive.app/Contents/Info.plist"
        self.built.write_bytes(plistlib.dumps(dict(
            self.info, CFBundleShortVersionString="3.2.1", CFBundleVersion="89", LSMinimumSystemVersion="27.0"
        )))
        self.signer = self.root / "sign_update"
        self.signer.write_bytes(b"command token only")
        self.options = SimpleNamespace(sign_update=self.signer, version="3.2.1", build="89", reviewed_dmg_sha256=None)
        self.original = {p: p.read_bytes() for p in (self.base, self.cask, self.feed)}
        self.events = []
        self.on_event = lambda event: None
        self.stderr = StringIO()

    def refresh_manifest(self):
        self.manifest.write_text("".join(f"{sha256(p.read_bytes()).hexdigest()}  {p.name}\n"
                                         for p in (self.image, self.pkg)))

    def command(self, args, *, check, **kwargs):
        self.assertTrue(check)
        if args[0] == "/bin/bash":
            self.assertEqual(args[1], str(self.root / "scripts/package-release.sh"))
            self.assertEqual(args[2:], [] if not self.options.reviewed_dmg_sha256 else
                             ["--reviewed-dmg-sha256", self.options.reviewed_dmg_sha256])
            event = "package"
        elif args[0] == str(self.signer):
            self.assertEqual(args[1:], [str(self.image)])
            event = "sign"
        else:
            self.assertEqual(args, ["/usr/bin/xcrun", "swift", str(self.root / "scripts/verify-update.swift"),
                                    str(self.app), str(self.built), str(self.image), SIGNATURE])
            event = "verify"
        self.events.append(event)
        self.on_event(event)
        return subprocess.CompletedProcess(args, 0, stdout=f'sparkle:edSignature="{SIGNATURE}" length="1"')

    def replace(self, temporary, target):
        self.assertEqual(temporary.parent, target.parent)
        target.write_bytes(temporary.read_bytes())
        temporary.unlink(missing_ok=True)
        self.on_event("replaced " + target.name)

    def run_preparation(self):
        # No native command, network client, keychain or filesystem writer is reachable.
        with ExitStack() as stack:
            host = SimpleNamespace(access=lambda path, mode: path == self.signer, X_OK=1, getuid=lambda: 501,
                                   geteuid=lambda: 501, replace=self.replace)
            scratch = SimpleNamespace(NamedTemporaryFile=StagingBuffer,
                                      TemporaryDirectory=lambda **kw: nullcontext(self.root / "metadata"))
            for name, value in [
                ("ROOT", self.root), ("Path", type(self.root)), ("os", host), ("tempfile", scratch),
                ("sys", SimpleNamespace(platform="darwin", stderr=self.stderr)),
                ("subprocess", SimpleNamespace(run=self.command, PIPE=subprocess.PIPE)),
            ]:
                stack.enter_context(mock.patch.object(prepare, name, value))
            stack.enter_context(mock.patch.object(checks, "open", side_effect=lambda p, mode, **kw: p.open(mode), create=True))
            stack.enter_context(mock.patch.object(checks, "os", SimpleNamespace(fstat=lambda p: p.lstat()), create=True))
            stack.enter_context(redirect_stdout(StringIO()))
            stack.enter_context(redirect_stderr(self.stderr))
            prepare.prepare(self.options)

    def unchanged(self, except_path=None):
        for path, original in self.original.items():
            if path != except_path:
                self.assertEqual(path.read_bytes(), original, path.name)

    def test_success_uses_one_verification_and_binds_the_result(self):
        self.run_preparation()
        self.assertEqual(self.events, ["package", "sign", "verify"])
        self.assertIn('version "3.2.1,89"', self.cask.read_text())
        self.assertIn(f'sparkle:edSignature="{SIGNATURE}"', self.feed.read_text())
        self.assertEqual(checks.check(self.root), [])

    def test_signer_cannot_replace_the_package_and_its_manifest_together(self):
        def swap(event):
            if event == "sign":
                self.pkg.write_bytes(b"replaced package fixture")
                self.refresh_manifest()

        self.on_event = swap
        with self.assertRaisesRegex(ValueError, "changed during signing"):
            self.run_preparation()
        self.unchanged()

    def test_verifier_cannot_replace_both_artifacts_and_manifest(self):
        def swap(event):
            if event == "verify":
                self.image.write_bytes(b"s")
                self.pkg.write_bytes(b"substituted package")
                self.refresh_manifest()

        self.on_event = swap
        with self.assertRaisesRegex(ValueError, "changed during signing"):
            self.run_preparation()
        self.unchanged()

    def test_manifest_bytes_cannot_change_even_if_both_digests_still_match(self):
        def swap(event):
            if event == "verify":
                self.manifest.write_bytes(self.manifest.read_bytes().replace(b"\n", b"\r\n"))

        self.on_event = swap
        with self.assertRaisesRegex(ValueError, "changed during signing"):
            self.run_preparation()
        self.unchanged()

    def test_signer_cannot_change_plist_bytes_while_leaving_parsed_values_intact(self):
        def change(event):
            if event == "sign":
                self.built.write_bytes(self.built.read_bytes() + b"\n")

        self.on_event = change
        with self.assertRaisesRegex(ValueError, "changed during signing"):
            self.run_preparation()
        self.unchanged()

    def test_config_edit_during_packaging_prevents_signer_invocation(self):
        def edit(event):
            if event == "package":
                self.base.write_text(self.base.read_text() + "// owner edit\n")

        self.on_event = edit
        with self.assertRaises(ValueError):
            self.run_preparation()
        self.assertEqual(self.events, ["package"])
        self.assertTrue(self.base.read_text().endswith("// owner edit\n"))
        self.unchanged(except_path=self.base)

    def test_metadata_replacement_with_another_well_formed_signature_is_preserved_and_refused(self):
        # RFC 8032 section 7.1 test 1, unrelated signature with valid encoding.
        other = base64.b64encode(bytes.fromhex(
            "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
            "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
        )).decode()

        def edit(event):
            if event == "replaced appcast.xml":
                self.feed.write_text(self.feed.read_text().replace(SIGNATURE, other))

        self.on_event = edit
        with self.assertRaises(ValueError):
            self.run_preparation()
        self.assertIn(other, self.feed.read_text())
        self.unchanged(except_path=self.feed)
        self.assertIn("rollback", self.stderr.getvalue())

    def test_final_package_swap_rolls_back_the_whole_metadata_set(self):
        def swap(event):
            if event == "replaced appcast.xml":
                self.pkg.write_bytes(b"changed again")
                self.refresh_manifest()

        self.on_event = swap
        with self.assertRaises(ValueError):
            self.run_preparation()
        self.unchanged()

    def test_conflicting_or_reused_versioned_urls_stop_before_packaging(self):
        for version, build in [("1.2.3", "89"), ("1.2.3", "88"), ("01.2.3", "99"), ("1", "90"),
                               ("2.0", "87"), ("2.0", "88"), ("1.2.2", "89")]:
            with self.subTest(version=version, build=build):
                self.options.version, self.options.build = version, build
                with self.assertRaises(ValueError):
                    self.run_preparation()
                self.assertEqual(self.events, [])
                self.unchanged()
        self.options.version, self.options.build = "3.2.1", "89"
        self.cask.write_text(self.cask.read_text().replace("1.2.3,88", "1.2.3,87"))
        with self.assertRaisesRegex(ValueError, "conflicting"):
            self.run_preparation()
        self.assertEqual(self.events, [])

    def test_version_order_is_numeric_and_respects_already_bumped_source(self):
        def check(project, version, build, reviewed=None):
            prepare.check_progression(project, self.cask.read_text(), self.feed.read_bytes(), FEED_URL, version, build, reviewed)

        check(self.base.read_text(), "1.10", "89")
        bumped = self.base.read_text().replace("1.2.3", "2.0").replace("88", "90")
        check(bumped, "2.0", "90")
        for version, build in [("1.10", "95"), ("2.1", "89")]:
            with self.assertRaisesRegex(ValueError, "regress"):
                check(bumped, version, build)
        check(self.base.read_text(), "1.2.3", "88", sha256(PAYLOAD).hexdigest())
        for invalid in ["a" * 64, None]:
            with self.assertRaisesRegex(ValueError, "reviewed digest"):
                check(self.base.read_text(), "1.2.3", "88", invalid)

    def test_failed_verification_rolls_back_and_reviewed_retry_checks_saved_bytes(self):
        def fail(event):
            if event == "verify":
                raise subprocess.CalledProcessError(1, "verification fixture")

        self.on_event = fail
        with self.assertRaises(subprocess.CalledProcessError):
            self.run_preparation()
        self.unchanged()
        self.on_event = lambda event: None
        self.options.reviewed_dmg_sha256 = "a" * 64
        with self.assertRaisesRegex(ValueError, "reviewed digest"):
            self.run_preparation()
        self.assertEqual(self.events, ["package", "sign", "verify", "package"])
        self.unchanged()
        self.options.reviewed_dmg_sha256 = sha256(PAYLOAD).hexdigest()
        self.run_preparation()
        self.assertEqual(self.events[-3:], ["package", "sign", "verify"])
        self.assertEqual(checks.check(self.root), [])

    def test_owner_edit_to_feed_survives_verifier_race(self):
        def edit(event):
            if event == "verify":
                self.feed.write_bytes(b"owner edit")

        self.on_event = edit
        with self.assertRaisesRegex(ValueError, "unexpected changes"):
            self.run_preparation()
        self.assertEqual(self.feed.read_bytes(), b"owner edit")
        self.unchanged(except_path=self.feed)

    def test_mixed_prior_publishers_versions_and_assets_never_reach_packaging(self):
        original = self.xml.decode()
        for before, after in [
            (FEED_URL, FEED_URL.replace("/fixture/", "/other/")),
            ("https://github.com/fixture/", "https://github.com/other/"),
            ("/v1.2.3/TernDrive-1.2.3.dmg", "/v3.2.1/TernDrive-3.2.1.dmg"),
            ('sparkle:version="88"', 'sparkle:version="89"'),
            ('sparkle:shortVersionString="1.2.3"', 'sparkle:shortVersionString="3.2.1"'),
            ("</link>", "</link><link>" + FEED_URL + "</link>"),
        ]:
            changed = original.replace(before, after)
            self.assertNotEqual(original, changed)
            self.feed.write_text(changed)
            for pin in [None, sha256(PAYLOAD).hexdigest()]:
                self.options.reviewed_dmg_sha256 = pin
                with self.subTest(before=before, pin=pin), self.assertRaises(ValueError):
                    self.run_preparation()
                self.assertEqual(self.events, [])
                self.assertEqual(self.feed.read_text(), changed)
                self.unchanged(except_path=self.feed)
        self.feed.write_text(original.replace(f'sparkle:edSignature="{SIGNATURE}"', ""))
        self.assertEqual(checks.check(self.root, signing_inputs=True), [])

    def test_unusable_release_configuration_preserves_the_project_before_signing(self):
        original = plistlib.loads(self.built.read_bytes())
        for key, value in [("LSMinimumSystemVersion", "26.0"), ("SUEnableAutomaticChecks", 0),
                           ("SUAllowsAutomaticUpdates", True), ("SUPublicEDKey", "different"),
                           ("SUFeedURL", FEED_URL.replace("/fixture/", "/other/")), ("CFBundleVersion", "90")]:
            self.built.write_bytes(plistlib.dumps({**original, key: value}))
            self.events.clear()
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, "Release app"):
                self.run_preparation()
            self.assertEqual(self.events, ["package"])
            self.unchanged()

    def test_linked_or_oversized_artifacts_stop_before_signing(self):
        path_type = type(self.root)
        observe = path_type.lstat
        for target, field, value in [(self.image, "st_nlink", 2), (self.pkg, "st_mode", stat.S_IFLNK | 0o600),
                                     (self.pkg, "st_size", 0), (self.manifest, "st_size", 4097)]:
            def changed(path):
                info = observe(path)
                if path == target:
                    setattr(info, field, value)
                return info

            self.events.clear()
            with self.subTest(target=target.name, field=field), mock.patch.object(path_type, "lstat", changed):
                with self.assertRaises(ValueError):
                    self.run_preparation()
                self.assertEqual(self.events, ["package"])
                self.unchanged()

    def test_identity_change_or_truncation_during_read_blocks_the_candidate(self):
        path_type = type(self.root)
        observe = path_type.lstat
        for field in ["st_ino", "st_size", "st_mtime_ns"]:
            count = 0

            def changed(path):
                nonlocal count
                info = observe(path)
                if path == self.image:
                    count += 1
                    if count == 4 or field == "st_size":
                        setattr(info, field, getattr(info, field) + 1)
                return info

            self.events.clear()
            with self.subTest(field=field), mock.patch.object(path_type, "lstat", changed):
                with self.assertRaisesRegex(ValueError, "during hashing"):
                    self.run_preparation()
                self.assertEqual(self.events, ["package"])
                self.unchanged()

    def test_interruption_immediately_after_rename_rolls_back_that_file_too(self):
        for target in [self.base, self.cask, self.feed]:
            interrupted = False

            def interrupt(event):
                nonlocal interrupted
                if event == "replaced " + target.name and not interrupted:
                    interrupted = True
                    raise KeyboardInterrupt()

            self.on_event = interrupt
            with self.subTest(path=target.name):
                with self.assertRaises(KeyboardInterrupt):
                    self.run_preparation()
                self.assertTrue(interrupted)
                self.unchanged()
            for path, data in self.original.items():
                path.write_bytes(data)

    def test_ambiguous_cask_version_is_refused_before_packaging(self):
        saved = self.cask.read_text()
        line = next(line for line in saved.splitlines() if line.startswith("  version "))
        for field in ["", line + "\n" + line, line + '\n  version "bad"', line + "\n  version :latest",
                      line + '\n    version "2,1"', '  version "1.2.3"', '  version "2,not-a-build"']:
            changed = saved.replace(line, field)
            self.cask.write_text(changed)
            with self.subTest(field=field):
                with self.assertRaisesRegex(ValueError, "Cask version"):
                    self.run_preparation()
                self.assertEqual(self.events, [])
                self.assertEqual(self.cask.read_text(), changed)
                self.unchanged(except_path=self.cask)
            self.events.clear()
            for path, data in self.original.items():
                path.write_bytes(data)

    def test_invalid_or_duplicate_cask_digest_is_refused_before_signing(self):
        original = self.cask.read_text()
        line = next(line for line in original.splitlines() if "sha256 " in line)
        for field in ["", line + "\n" + line, '  sha256 "unknown"', line + "\n  sha256 :no_check"]:
            changed = original.replace(line, field)
            self.cask.write_text(changed)
            with self.assertRaisesRegex(ValueError, "Cask SHA-256"):
                self.run_preparation()
            self.assertEqual(self.events, [])
            self.assertEqual(self.cask.read_text(), changed)
            self.unchanged(except_path=self.cask)

    def test_image_change_while_reading_package_breaks_the_pair(self):
        path_type = type(self.root)
        original_open = path_type.open
        observe = path_type.lstat
        swapped = False

        def open_file(path, mode):
            nonlocal swapped
            if path == self.pkg and not swapped:
                self.image.write_bytes(b"s")
                swapped = True
            return original_open(path, mode)

        def observed(path):
            info = observe(path)
            if path == self.image and swapped:
                info.st_ctime_ns += 1
            return info

        with mock.patch.object(path_type, "open", open_file), mock.patch.object(path_type, "lstat", observed):
            with self.assertRaisesRegex(ValueError, "changed"):
                self.run_preparation()
            self.assertTrue(swapped)
            self.assertEqual(self.events, ["package"])
            self.unchanged()
