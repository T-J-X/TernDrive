"""Offline release fixtures. No compiler, signer, image tool, package script or installer runs."""

import contextlib
from dataclasses import asdict
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


release = load("protected_release", "scripts/pkg/protected_release.py")
app_build = load("local_app_build", "LocalSetup/build.py")
installer = release.installer


class PackageTests(unittest.TestCase):
    def setUp(self):
        context = contextlib.ExitStack()
        self.addCleanup(context.close)
        self.root = Path(context.enter_context(tempfile.TemporaryDirectory(prefix="package fixtures ")))
        for module in (release, app_build):
            context.enter_context(mock.patch.object(module, "ROOT", self.root))
        for name in ("getuid", "geteuid"):
            context.enter_context(mock.patch.object(os, name, return_value=501))
        context.enter_context(contextlib.redirect_stdout(io.StringIO()))
        self.check_alias = release.require_alias_target
        self.alias = context.enter_context(mock.patch.object(release, "require_alias_target"))
        self.command = context.enter_context(mock.patch.object(subprocess, "run", side_effect=self.simulate))
        self.derived = self.root / "Xcode output"
        self.app = self.derived / "Build/Products/Release/TernDrive.app"
        self.output = self.root / ".local/releases/v1.2.3"
        self.candidate = self.output / "build-42"
        self.evidence = self.root / ".local/build-identity-build-42.json"
        self.stem = "TernDrive-1.2.3"
        self.write("Configuration/Base.xcconfig", b"MARKETING_VERSION = 1.2.3\nCURRENT_PROJECT_VERSION = 42\n")
        self.fail_at = self.change = None

    def write(self, path, data):
        path = self.root / path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data if isinstance(data, bytes) else json.dumps(data).encode())
        return path

    def make_app(self, app):
        info = {"CFBundleIdentifier": "personal.macntfs.app", "CFBundleExecutable": "TernDrive",
                "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "42",
                "LSMinimumSystemVersion": "27.0",
                "MacNTFSHelperRequirement": 'identifier "personal.macntfs.helper" and certificate leaf = H"'
                                           + installer.CERTIFICATE + '"'}
        self.write(app / "Contents/Info.plist", plistlib.dumps(info))
        self.write(app / "Contents/Resources/AppIcon.icns", b"icns\x00\x00\x00\x08")
        self.write(app / installer.APP_EXECUTABLE, b"application")
        self.write(app / installer.HELPER_EXECUTABLE, b"helper")

    def make_candidate(self):
        self.make_app(self.app)
        self.write(self.evidence, {"version": "1.2.3", "build": "42", "buildPath": str(self.app.resolve()),
                                   "configuration": "Release; dedicated personal certificate",
                                   "appExecutableSHA256": installer.sha256(self.app / installer.APP_EXECUTABLE),
                                   "helperSHA256": installer.sha256(self.app / installer.HELPER_EXECUTABLE)})

    def simulate(self, args, *, check, **kwargs):
        self.assertIs(check, True)
        if args[0] == sys.executable:
            self.assertEqual(args[1], "-IB")
            tool = str(Path(args[2]).relative_to(self.root))
        else:
            tool = args[0] if args[0] != "/usr/bin/hdiutil" else "hdiutil " + args[1]
        if self.fail_at == tool:
            raise subprocess.CalledProcessError(3, args)

        def option(flag):
            return args[args.index(flag) + 1]

        if tool == "LocalSetup/build.py":
            self.assertEqual(option("--configuration"), "Release")
            self.assertEqual(option("--derived-data-path"), self.derived)
            self.assertEqual(option("--evidence-path"), self.evidence)
            self.make_candidate()
        elif tool == "LocalSetup/prepare_protected_install.py":
            self.assertEqual(option("--app"), self.app)
            self.assertEqual(option("--output-dir"), self.candidate)
            self.assertEqual(option("--ntfs-revision"), "local8")
            for flag in ("--with-ntfs", "--with-existing-mounts", "--with-boot-media"):
                self.assertIn(flag, args)
            package = self.write(self.candidate / (self.stem + "-build-42.pkg"), b"opaque package")
            receipt = {"version": "1.2.3", "build": "42", "sha256": installer.sha256(package),
                       "destination": installer.DESTINATION, "certificate_sha1": installer.CERTIFICATE,
                       "ntfs_manifest_sha256": "a" * 64, "existing_mount_manifest_sha256": "b" * 64,
                       "boot_media_manifest_sha256": "c" * 64}
            if self.change == "missing provider":
                del receipt["boot_media_manifest_sha256"]
            self.write(self.candidate / "package-build-42.json", receipt)
        elif tool == "LocalSetup/Installer/build.py":
            self.assertIn("--sign", args)
            self.assertEqual(option("--package-receipt"), self.candidate / "package-build-42.json")
            self.assertEqual(option("--icon"), self.app / "Contents/Resources/AppIcon.icns")
            binding = installer.candidate_binding(option("--app"), option("--package-sha256"))
            package = option("--package")
            installer.validate_package(package, binding.packageSHA256)
            target = option("--output")
            wrapper = target / installer.APP_NAME
            content = b"mismatch" if self.change == "wrong payload" else package.read_bytes()
            self.write(wrapper / "Contents/Resources/TernDrive.pkg", content)
            self.write(wrapper / "Contents/Info.plist", plistlib.dumps({
                "CFBundleIdentifier": installer.BUNDLE_ID, "CFBundleExecutable": "InstallTernDrive",
                "CFBundleShortVersionString": binding.version, "CFBundleVersion": binding.build,
                "LSMinimumSystemVersion": "27.0",
            }))
            self.write(target / "installer-evidence.json", {
                "status": "signed-personal-candidate", "certificateSHA1": installer.CERTIFICATE,
                "candidateApplicationFiles": installer.tree_inventory(option("--app")),
                "signatureVerified": self.change != "unsigned", "binding": asdict(binding),
                "packageReceiptSHA256": installer.sha256(option("--package-receipt")),
                "installerFiles": installer.tree_inventory(wrapper)})
        elif tool == "/usr/bin/codesign":
            self.assertEqual(args[1:3], ["--verify", "--strict"])
            self.assertTrue(any(item.startswith("-R=identifier") and installer.CERTIFICATE in item for item in args))
            return subprocess.CompletedProcess(args, 0, stdout="")
        elif tool == "/usr/bin/open":
            self.assertEqual(args, ("/usr/bin/open", "-n", self.candidate / "installer" / installer.APP_NAME))
        elif tool == "/usr/bin/ditto":
            shutil.copytree(args[1], args[2])
        elif tool == "hdiutil create":
            folder = option("-srcfolder")
            self.assertTrue((folder / installer.APP_NAME / "Contents/Resources/TernDrive.pkg").is_file())
            self.assertTrue((folder / self.app.name / installer.HELPER_EXECUTABLE).is_file())
            self.write(args[-1], b"opaque image")
        elif tool == "hdiutil verify":
            self.assertEqual(args[-1].read_bytes(), b"opaque image")
        else:
            self.fail(f"Unexpected external command: {tool}")

    def package(self):
        release.main(["package", str(self.app)])

    def full_release(self):
        self.write(".local/helper-signing/LocalSigning.xcconfig", b"// fixture only")
        release.main(["release", "--derived-data", str(self.derived)])

    def launch(self, *flags):
        with mock.patch.object(sys, "platform", "darwin"):
            release.main(["setup", "--derived-data", str(self.derived), *flags])

    def test_double_click_builds_and_rechecks_every_signature_before_open(self):
        self.write(".local/helper-signing/LocalSigning.xcconfig", b"// simulated personal setup")
        self.launch()
        commands = [call.args[0] for call in self.command.call_args_list]
        self.assertEqual([args[0] for args in commands], [sys.executable] * 3 + ["/usr/bin/codesign"] * 3 + ["/usr/bin/open"])
        self.assertEqual([args[-1] for args in commands[3:6]], [
            str(self.app), str(self.app / installer.HELPER_EXECUTABLE),
            str(self.candidate / "installer" / installer.APP_NAME)])
        self.assertFalse((self.output / (self.stem + ".dmg")).exists())
        self.command.reset_mock()
        self.launch()
        self.assertEqual([c.args[0][0] for c in self.command.call_args_list],
                         ["/usr/bin/codesign"] * 3 + ["/usr/bin/open"])

    def test_relaunch_refuses_changed_wrapper_or_package(self):
        self.make_candidate()
        self.package()
        self.command.reset_mock()
        for path in [self.candidate / "installer" / installer.APP_NAME / "Contents/Resources/TernDrive.pkg",
                     self.candidate / (self.stem + "-build-42.pkg"),
                     self.app / installer.HELPER_EXECUTABLE]:
            original = path.read_bytes()
            path.write_bytes(b"changed")
            with self.assertRaises(installer.PackagingError):
                self.launch("--skip-build")
            path.write_bytes(original)
        self.command.assert_not_called()

    def test_signature_failure_cannot_open_installer(self):
        self.make_candidate()
        self.package()
        self.command.reset_mock()
        self.fail_at = "/usr/bin/codesign"
        with self.assertRaises(subprocess.CalledProcessError):
            self.launch("--skip-build")
        self.assertEqual(self.command.call_count, 1)

    def test_setup_refuses_root_and_missing_personal_configuration(self):
        with mock.patch.object(os, "geteuid", return_value=0):
            with self.assertRaisesRegex(installer.PackagingError, "ordinary signed-in user"):
                self.launch()
        with self.assertRaisesRegex(installer.PackagingError, "personal signing"):
            self.launch()
        self.command.assert_not_called()

    def test_alias_guard_checks_the_protected_path_without_following_links(self):
        expected = [Path("/Library"), Path("/Library/Application Support"),
                    Path("/Library/Application Support/TernDrive"), Path(installer.DESTINATION)]
        valid = mock.Mock(st_mode=stat.S_IFDIR | 0o755, st_uid=0)
        with mock.patch.object(Path, "lstat", autospec=True, return_value=valid) as lookup:
            self.check_alias()
            self.assertEqual([call.args[0] for call in lookup.call_args_list], expected)
        for bad in (FileNotFoundError(), PermissionError(), mock.Mock(st_mode=stat.S_IFLNK | 0o755, st_uid=0),
                    mock.Mock(st_mode=stat.S_IFDIR | 0o775, st_uid=0), mock.Mock(st_mode=stat.S_IFDIR | 0o755, st_uid=501)):
            for index in range(len(expected)):
                with mock.patch.object(Path, "lstat", side_effect=[valid] * index + [bad]):
                    with self.assertRaisesRegex(installer.PackagingError, "existing protected app"):
                        self.check_alias()
        self.command.assert_not_called()

    def test_missing_alias_target_blocks_before_build_and_evidence_but_never_probes_on_dry_run(self):
        self.alias.side_effect = installer.PackagingError("missing alias target")
        self.launch("--dry-run")
        self.launch("--ad-hoc", "--dry-run")
        self.alias.assert_not_called()
        for command in (self.launch, self.full_release, self.package):
            with self.assertRaisesRegex(installer.PackagingError, "missing alias target"):
                command()
        self.command.assert_not_called()
        self.assertFalse(self.evidence.exists())
        self.assertFalse(self.candidate.exists())

    def test_empty_package_attempt_can_retry_from_its_retained_release_evidence(self):
        self.fail_at = "LocalSetup/prepare_protected_install.py"
        with self.assertRaises(subprocess.CalledProcessError):
            self.full_release()
        self.assertTrue(self.evidence.is_file())
        self.assertFalse(self.candidate.exists())
        self.fail_at = None
        self.command.reset_mock()
        self.launch("--skip-build")
        self.assertTrue((self.candidate / "package-build-42.json").is_file())
        self.assertEqual(self.command.call_args_list[0].args[0][2], self.root / "LocalSetup/prepare_protected_install.py")

    def test_complete_release_calls_protected_flow_and_binds_both_checksums(self):
        self.full_release()
        pkg = self.output / (self.stem + ".pkg")
        image = self.output / (self.stem + ".dmg")
        self.assertEqual(pkg.read_bytes(), b"opaque package")
        self.assertEqual((self.output / (self.stem + ".sha256")).read_text(),
                         "".join(f"{installer.sha256(p)}  {p.name}\n" for p in (image, pkg)))
        self.assertTrue((self.candidate / "installer/Install TernDrive.app").is_dir())
        self.assertEqual(self.command.call_count, 7)

    def test_reviewed_image_retry_revalidates_without_rebuilding_or_launching(self):
        self.full_release()
        image = self.output / (self.stem + ".dmg")
        package = self.output / (self.stem + ".pkg")
        args = ["release", "--derived-data", str(self.derived), "--reviewed-dmg-sha256", installer.sha256(image)]
        self.command.reset_mock()
        with self.assertRaisesRegex(installer.PackagingError, "reviewed digest"):
            release.main(args[:-1] + ["a" * 64])
        self.command.assert_not_called()
        release.main(args)
        self.assertEqual([call.args[0][0] for call in self.command.call_args_list],
                         ["/usr/bin/codesign"] * 3 + ["/usr/bin/hdiutil"])
        package.write_bytes(b"unreviewed package")
        with self.assertRaises(installer.PackagingError):
            release.main(args)
        self.assertEqual(package.read_bytes(), b"unreviewed package")

    def complete_image(self, digest):
        release.main(["release", "--derived-data", str(self.derived), "--reviewed-pkg-sha256", digest])

    def test_reviewed_setup_can_create_a_disk_image_without_rebuilding_or_replacing_the_pkg(self):
        self.make_candidate()
        self.launch("--skip-build")
        package = self.output / (self.stem + ".pkg")
        before = package.stat()
        digest = installer.sha256(package)
        self.command.reset_mock()
        self.complete_image(digest)
        self.assertEqual([call.args[0][0] for call in self.command.call_args_list],
                         ["/usr/bin/codesign"] * 3 + ["/usr/bin/ditto"] * 2 + ["/usr/bin/hdiutil"] * 2)
        self.assertTrue(os.path.samestat(before, package.stat()))
        image = self.output / (self.stem + ".dmg")
        self.assertEqual((self.output / (self.stem + ".sha256")).read_text(),
                         "".join(f"{installer.sha256(p)}  {p.name}\n" for p in (image, package)))
        self.command.reset_mock()
        with self.assertRaisesRegex(installer.PackagingError, "Preserve"):
            self.complete_image(digest)
        self.command.assert_not_called()

    def test_failed_image_can_resume_from_the_exact_signed_package(self):
        self.fail_at = "hdiutil verify"
        with self.assertRaises(subprocess.CalledProcessError):
            self.full_release()
        retained = self.candidate / (self.stem + "-build-42.pkg")
        expected = installer.sha256(retained)
        self.fail_at = None
        self.command.reset_mock()
        self.complete_image(expected)
        self.assertEqual(installer.sha256(self.output / (self.stem + ".pkg")), expected)
        self.assertTrue((self.output / (self.stem + ".dmg")).is_file())
        self.assertTrue((self.output / (self.stem + ".sha256")).is_file())
        self.assertTrue(all(call.args[0][0] != sys.executable for call in self.command.call_args_list))

    def test_reviewed_package_retry_preserves_unexpected_files_and_rejects_changed_evidence(self):
        self.make_candidate()
        self.package()
        package = self.output / (self.stem + ".pkg")
        digest = installer.sha256(package)
        self.command.reset_mock()
        for value in ("0" * 64, "bad"):
            with self.assertRaises(installer.PackagingError):
                self.complete_image(value)
        for path in [package, self.candidate / (self.stem + "-build-42.pkg"), self.app / installer.HELPER_EXECUTABLE,
                     self.candidate / "installer" / installer.APP_NAME / "Contents/Resources/TernDrive.pkg"]:
            original = path.read_bytes()
            path.write_bytes(b"edited")
            with self.assertRaises(installer.PackagingError):
                self.complete_image(digest)
            self.assertEqual(path.read_bytes(), b"edited")
            path.write_bytes(original)
        package.unlink()
        package.symlink_to(self.candidate / (self.stem + "-build-42.pkg"))
        with self.assertRaises(installer.PackagingError):
            self.complete_image(digest)
        self.assertTrue(package.is_symlink())
        self.assertFalse((self.output / (self.stem + ".dmg")).exists())
        self.command.assert_not_called()

    def test_standalone_reuses_signed_release_and_never_replaces_existing_output(self):
        self.make_candidate()
        self.package()
        self.assertEqual(self.command.call_count, 2)
        self.assertFalse((self.output / (self.stem + ".dmg")).exists())
        with self.assertRaisesRegex(installer.PackagingError, "Preserve"):
            self.package()
        self.assertEqual(self.command.call_count, 2)

    def test_old_release_and_dangling_output_links_are_preserved(self):
        self.make_candidate()
        previous = self.write(self.output / (self.stem + ".pkg"), b"keep")
        with self.assertRaisesRegex(installer.PackagingError, "Preserve"):
            self.package()
        self.assertEqual(previous.read_bytes(), b"keep")
        previous.rename(previous.with_suffix(".previous"))
        previous.symlink_to(self.root / "absent")
        with self.assertRaisesRegex(installer.PackagingError, "Preserve"):
            self.package()
        self.assertTrue(previous.is_symlink())
        self.command.assert_not_called()

    def test_debug_stale_ad_hoc_and_mislocated_helpers_are_refused_before_packaging(self):
        self.make_candidate()
        with self.assertRaisesRegex(installer.PackagingError, "Release app"):
            release.main(["package", str(self.derived / "Build/Products/Debug/TernDrive.app")])
        record = installer.read_json(self.evidence)
        for key, value in (("configuration", "Debug; dedicated personal certificate"),
                           ("configuration", "Release; local ad-hoc code signing; privileged execution unavailable"),
                           ("build", "41"), ("appExecutableSHA256", "d" * 64), ("helperSHA256", "e" * 64)):
            with self.subTest(key=key, value=value):
                self.write(self.evidence, {**record, key: value})
                with self.assertRaisesRegex(installer.PackagingError, "identity evidence"):
                    self.package()
        self.write(self.evidence, record)
        helper = self.app / installer.HELPER_EXECUTABLE
        wrong = self.app / "Contents/Library/LaunchServices/personal.macntfs.helper"
        wrong.parent.mkdir()
        helper.rename(wrong)
        with self.assertRaisesRegex(installer.PackagingError, "identity evidence"):
            self.package()
        helper.symlink_to(wrong)
        with self.assertRaises(installer.PackagingError):
            self.package()
        self.command.assert_not_called()

    def test_absent_signing_configuration_fails_before_build(self):
        with self.assertRaisesRegex(installer.PackagingError, "personal signing"):
            release.main(["release"])
        self.command.assert_not_called()

    def test_existing_release_refused_before_rebuilding_or_writing_evidence(self):
        previous = self.write(self.output / (self.stem + ".dmg"), b"previous image")
        with self.assertRaisesRegex(installer.PackagingError, "Preserve"):
            self.full_release()
        self.assertEqual(previous.read_bytes(), b"previous image")
        self.assertFalse(self.evidence.exists())
        self.command.assert_not_called()

    def test_invalid_app_icon_refused_before_staging_a_package(self):
        self.make_candidate()
        self.write(self.app / "Contents/Resources/AppIcon.icns", b"not an icon")
        with self.assertRaisesRegex(installer.PackagingError, "icon"):
            self.package()
        self.command.assert_not_called()

    def test_manifest_required_before_invoking_native_builder(self):
        self.change = "missing provider"
        with self.assertRaises(installer.PackagingError):
            self.full_release()
        self.assertEqual(self.command.call_count, 2)
        self.assertFalse((self.output / (self.stem + ".pkg")).exists())

    def test_unsigned_wrapper_stops_release(self):
        self.change = "unsigned"
        with self.assertRaisesRegex(installer.PackagingError, "Signed native installer"):
            self.full_release()
        self.assertEqual(self.command.call_count, 3)

    def test_embedded_package_must_match_standalone_package(self):
        self.change = "wrong payload"
        with self.assertRaisesRegex(installer.PackagingError, "SHA-256"):
            self.full_release()
        self.assertEqual(self.command.call_count, 3)

    def test_failed_native_verification_cannot_fall_back_to_bare_package(self):
        self.fail_at = "LocalSetup/Installer/build.py"
        with self.assertRaises(subprocess.CalledProcessError):
            self.full_release()
        self.assertFalse((self.output / (self.stem + ".pkg")).exists())

    def test_image_verification_failure_keeps_candidate_without_publishing_outputs(self):
        self.fail_at = "hdiutil verify"
        with self.assertRaises(subprocess.CalledProcessError):
            self.full_release()
        self.assertTrue((self.candidate / "package-build-42.json").exists())
        self.assertEqual(list(self.output.glob("TernDrive-*")), [])

    def test_ordinary_builder_defaults_to_debug_and_uses_selected_release_path(self):
        for configuration in ("Debug", "Release"):
            with self.subTest(configuration=configuration):
                app = self.derived / "Build/Products" / configuration / "TernDrive.app"
                self.make_app(app)
                evidence = self.root / ".local" / configuration / "identity.json"
                argv = ["build.py", "--ad-hoc", "--derived-data-path", str(self.derived),
                        "--evidence-path", str(evidence)]
                if configuration == "Release":
                    argv.extend(["--configuration", "Release"])
                with mock.patch.object(sys, "argv", argv), mock.patch.object(app_build, "run") as run:
                    app_build.main()
                commands = [call.args[0] for call in run.call_args_list]
                self.assertEqual(commands[0][commands[0].index("-configuration") + 1], configuration)
                self.assertEqual(commands[1][-1], str(app.resolve()))
                self.assertEqual(commands[2][-1], str(app.resolve() / installer.HELPER_EXECUTABLE))
                record = installer.read_json(evidence)
                self.assertTrue(record["configuration"].startswith(configuration + "; local ad-hoc"))
                self.assertEqual(record["buildPath"], str(app.resolve()))
        self.command.assert_not_called()


class PackagingEntryPoints(unittest.TestCase):
    def test_shell_entrypoints_help_and_bad_options_need_no_signing_or_build_tools(self):
        with tempfile.TemporaryDirectory(prefix="packaging CLI ") as directory:
            base = Path(directory)
            for relative in ("scripts/build-pkg.sh", "scripts/package-release.sh",
                             "scripts/pkg/protected_release.py", "LocalSetup/Installer/build.py"):
                (base / relative).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy(ROOT / relative, base / relative)
            (base / "python3").symlink_to(sys.executable)
            (base / "dirname").symlink_to(shutil.which("dirname"))
            for script, arg, code in (("build-pkg.sh", "--help", 0), ("package-release.sh", "--help", 0),
                                      ("package-release.sh", "--ad-hoc", 2), ("package-release.sh", "--unknown", 2),
                                      ("package-release.sh", "--derived-data", 2)):
                with self.subTest(script=script, arg=arg):
                    result = subprocess.run([shutil.which("bash"), "scripts/" + script, arg], cwd=base,
                                            env={"PATH": directory, "HOME": directory}, capture_output=True,
                                            text=True, timeout=10, stdin=subprocess.DEVNULL)
                    self.assertEqual(result.returncode, code, result.stderr)
                    if arg == "--ad-hoc":
                        self.assertIn("personal signing", result.stderr)
            self.assertFalse((base / ".local").exists())
