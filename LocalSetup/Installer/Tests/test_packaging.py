"""Pure file fixtures: no signing, compiler, package expansion or installation."""

import importlib.util
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import plistlib
import stat
import sys
import tempfile
import unittest
from unittest import mock
import zipfile


SCRIPT = Path(__file__).resolve().parents[1] / "build.py"
SPEC = importlib.util.spec_from_file_location("installer_packaging", SCRIPT)
packaging = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = packaging
SPEC.loader.exec_module(packaging)


class BundleMetadataTests(unittest.TestCase):
    def test_app_and_installer_require_the_exact_minimum_system_version(self):
        app = Path("Fixture.app")
        valid = {"LSMinimumSystemVersion": "27.0"}
        with mock.patch.object(Path, "read_bytes", return_value=plistlib.dumps(valid)):
            self.assertEqual(packaging.checked_bundle_info(app), valid)

        for minimum in (None, "", 27, ["27.0"], "$(MACOSX_DEPLOYMENT_TARGET)", "26.0", "27", "27.0 ", "27.1"):
            info = {} if minimum is None else {"LSMinimumSystemVersion": minimum}
            with self.subTest(minimum=minimum), mock.patch.object(packaging, "tree_inventory"), \
                    mock.patch.object(Path, "read_bytes", return_value=plistlib.dumps(info)), \
                    mock.patch.object(packaging, "run") as run:
                with self.assertRaisesRegex(packaging.PackagingError, "LSMinimumSystemVersion"):
                    packaging.candidate_binding(app, "0" * 64)
                with self.assertRaisesRegex(packaging.PackagingError, "LSMinimumSystemVersion"):
                    packaging.verify_signature(app, packaging.BUNDLE_ID, deep=True)
                run.assert_not_called()

    def test_numeric_fields_match_the_release_parser(self):
        largest = "9" * 10
        packaging.validate_version(".".join([largest] * 3), largest)
        for version in ("1.2.3.4", "１", largest + "0", "1." + largest + "0", "1.2." + largest + "0"):
            with self.subTest(version=version), self.assertRaises(packaging.PackagingError):
                packaging.validate_version(version, "1")
        with self.assertRaises(packaging.PackagingError):
            packaging.validate_version("1", largest + "0")

    def test_zip_requires_the_reviewed_info_executable_and_bound_package(self):
        package = "Contents/Resources/TernDrive.pkg"
        executable = "Contents/MacOS/InstallTernDrive"
        files = {
            "Contents/Info.plist": plistlib.dumps({"LSMinimumSystemVersion": "27.0"}),
            executable: b"installer fixture",
            "Contents/_CodeSignature/CodeResources": b"resource inventory fixture",
            "Contents/Resources/AppIcon.icns": b"icon fixture",
            package: b"component fixture",
        }
        inventory = {name: sha256(data).hexdigest() for name, data in files.items()}
        binding = packaging.Binding("1.2.3", "42", inventory[package], "a" * 64, "b" * 64)

        def archive_with(missing=None, duplicate=None, changed=None, symlink=None, extra=None,
                         launcher_mode=0o755, directory_data=b""):
            buffer = BytesIO()
            with zipfile.ZipFile(buffer, "w") as archive:
                archive.writestr(packaging.APP_NAME + "/", directory_data)
                archive.writestr("__MACOSX/._" + packaging.APP_NAME, b"metadata")
                archive.writestr("__MACOSX/" + packaging.APP_NAME + "/Contents/._Info.plist", b"metadata")
                if extra:
                    archive.writestr(extra, b"other")
                for name, data in files.items():
                    if name == missing:
                        continue
                    entry = zipfile.ZipInfo(packaging.APP_NAME + "/" + name)
                    if name == executable:
                        entry.external_attr = (stat.S_IFREG | launcher_mode) << 16
                    if name == symlink:
                        entry.external_attr = (stat.S_IFLNK | 0o777) << 16
                    archive.writestr(entry, b"substitution" if name == changed else data)
                    if name == duplicate:
                        with self.assertWarnsRegex(UserWarning, "Duplicate name"):
                            archive.writestr(entry.filename, data)
            buffer.seek(0)
            return buffer

        packaging.verify_zip(archive_with(), binding, inventory)
        for mode in [0o644, 0o777, 0o4755]:
            with self.subTest(mode=oct(mode)), self.assertRaises(packaging.PackagingError):
                packaging.verify_zip(archive_with(launcher_mode=mode), binding, inventory)
        with self.subTest(directory=True), self.assertRaises(packaging.PackagingError):
            packaging.verify_zip(archive_with(directory_data=b"not a directory"), binding, inventory)
        for extra in [packaging.APP_NAME + "/Contents/Resources/unreviewed", "Other.app/Contents/Info.plist",
                      "other", "__MACOSX/Other.app/._Info.plist", "__MACOSX/._unreviewed",
                      packaging.APP_NAME + "/Contents/../other", "unreviewed/"]:
            with self.subTest(extra=extra), self.assertRaises(packaging.PackagingError):
                packaging.verify_zip(archive_with(extra=extra), binding, inventory)
        for name in files:
            for fault in ("missing", "duplicate", "changed", "symlink"):
                with self.subTest(name=name, fault=fault):
                    archive = archive_with(**{fault: name})
                    with self.assertRaises(packaging.PackagingError):
                        packaging.verify_zip(archive, binding, inventory)
        # Even matching inventory and archive bytes cannot replace the package binding.
        substituted = dict(inventory)
        substituted[package] = sha256(b"substitution").hexdigest()
        with self.assertRaisesRegex(packaging.PackagingError, "bound package"):
            packaging.verify_zip(archive_with(changed=package), binding, substituted)


class PackagingTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="terndrive-packaging-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.command_guard = mock.patch.object(packaging.subprocess, "run",
                                               side_effect=AssertionError("External commands are forbidden in these tests"))
        self.command_guard.start()
        self.addCleanup(self.command_guard.stop)
        self.package = self.write("complete.pkg", b"opaque package fixture, never executable")
        self.icon = self.write("AppIcon.icns", b"icns\x00\x00\x00\x08")
        self.app = self.root / "TernDrive.app"
        info = {"CFBundleIdentifier": "personal.macntfs.app", "CFBundleExecutable": "TernDrive",
                "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "8",
                "LSMinimumSystemVersion": "27.0",
                "MacNTFSHelperRequirement": 'identifier "personal.macntfs.helper" and certificate leaf = H"'
                                           + packaging.CERTIFICATE + '"'}
        self.write(self.app / "Contents/Info.plist", plistlib.dumps(info))
        self.write(self.app / packaging.APP_EXECUTABLE, b"application fixture")
        self.write(self.app / packaging.HELPER_EXECUTABLE, b"helper fixture")
        self.binding = packaging.candidate_binding(self.app, packaging.sha256(self.package))
        self.receipt = {"sha256": self.binding.packageSHA256, "version": self.binding.version,
                        "build": self.binding.build, "destination": packaging.DESTINATION,
                        "certificate_sha1": packaging.CERTIFICATE, "ntfs_manifest_sha256": "a" * 64,
                        "existing_mount_manifest_sha256": "b" * 64,
                        "boot_media_manifest_sha256": "c" * 64}

    def write(self, path, data):
        path = self.root / path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    def make_source(self):
        source = self.root / "source"
        self.write(source / "Package.swift", b"// source fixture")
        self.write(source / packaging.BINDING_SOURCE,
                   b"// Payload remains absent in source.\npublic enum EmbeddedPayload {\n"
                   b"    public static let binding: InstallerPayloadBinding? = nil\n}\n")
        self.write(source / "Sources/InstallTernDrive/main.swift", b"// fixture")
        return source

    def make_expanded(self):
        expanded = self.root / "expanded"
        payload = expanded / "Payload"
        packaged_app = payload / packaging.DESTINATION.lstrip("/")
        for name in packaging.tree_inventory(self.app):
            self.write(packaged_app / name, (self.app / name).read_bytes())
        self.write(expanded / "PackageInfo",
                   b'<pkg-info identifier="personal.macntfs.local-installation" version="8" install-location="/"/>')
        self.write(expanded / "Scripts/preinstall", b"fixture script, never executed")
        self.write(payload / "Applications/TernDrive.app", b"fixture Finder alias")
        ntfs_destination = packaging.PROVIDERS + "/ntfs-3g-2026.9.18-local8"
        entries = []
        for name in sorted(packaging.NTFS_FILES):
            path = self.write(payload / ntfs_destination.lstrip("/") / name, name.encode())
            entries.append({"relativePath": name, "sha256": packaging.sha256(path)})
        ntfs = {"destination": ntfs_destination, "signingIdentitySHA1": packaging.CERTIFICATE,
                "artifacts": entries}
        self.ntfs_manifest = self.write(payload / ntfs_destination.lstrip("/") / "manifest.json",
                                        json.dumps(ntfs).encode())
        destination = packaging.PROVIDERS + "/linux-ro-local1/ext/bin/terndrive-ext-ro"
        worker = self.write(payload / destination.lstrip("/"), b"existing-volume provider fixture")
        existing_artifacts = {"linux/ext/bin/terndrive-ext-ro": {
            "destination": destination, "sha256": packaging.sha256(worker)}}
        unsigned_resources = {
            "tools/boot/licenses/7zip.txt",
            "tools/boot/licenses/wimlib-COPYING",
            "tools/boot/licenses/wimlib-COPYING.GPLv3",
            "tools/boot/licenses/wimlib-COPYING.LGPL",
        }
        for relative, suffix in packaging.BOOT_MEDIA_DESTINATIONS.items():
            boot_destination = packaging.PROVIDERS + "/" + suffix
            boot_file = self.write(payload / boot_destination.lstrip("/"), relative.encode())
            existing_artifacts[relative] = {
                "destination": boot_destination,
                "sha256": packaging.sha256(boot_file),
                "personalSignature": relative not in unsigned_resources,
            }
        existing = {"schema": 1, "certificate": packaging.CERTIFICATE,
                    "artifacts": existing_artifacts}
        self.existing_manifest = self.write(payload / packaging.PROVIDERS.lstrip("/") / "existing-local1-manifest.json",
                                            json.dumps(existing).encode())
        self.receipt["ntfs_manifest_sha256"] = packaging.sha256(self.ntfs_manifest)
        self.receipt["existing_mount_manifest_sha256"] = packaging.sha256(self.existing_manifest)
        self.receipt["boot_media_manifest_sha256"] = packaging.boot_media_manifest_digest(existing)
        return expanded, payload, packaged_app, worker

    def validate_expanded(self, expanded):
        return packaging.validate_expanded_package(expanded, self.app, self.binding, self.receipt)

    def test_explicit_package_hash_and_size_are_required(self):
        packaging.validate_package(self.package, self.binding.packageSHA256)
        with self.assertRaisesRegex(packaging.PackagingError, "differs"):
            packaging.validate_package(self.package, "0" * 64)
        with mock.patch.object(packaging, "MAXIMUM_PACKAGE_BYTES", 1):
            with self.assertRaisesRegex(packaging.PackagingError, "512 MiB"):
                packaging.validate_package(self.package, self.binding.packageSHA256)
        self.package.write_bytes(b"")
        with self.assertRaisesRegex(packaging.PackagingError, "nonempty"):
            packaging.validate_package(self.package, packaging.sha256(self.package))

    def test_binding_refuses_swift_injection_and_noncanonical_hashes(self):
        for changes in ({"version": '0.1.0\"); fatalError()'}, {"build": "8\n9"},
                        {"packageSHA256": "A" * 64}, {"helperSHA256": "ab"}):
            fields = packaging.asdict(self.binding) | changes
            with self.subTest(changes=changes), self.assertRaises(packaging.PackagingError):
                packaging.Binding(**fields)

    def test_receipt_binds_all_candidate_identity_fields(self):
        packaging.validate_receipt(self.receipt, self.binding)
        for key in ("sha256", "version", "build", "destination", "certificate_sha1"):
            with self.subTest(key=key), self.assertRaises(packaging.PackagingError):
                packaging.validate_receipt(self.receipt | {key: "different"}, self.binding)

    def test_receipt_requires_both_provider_manifests(self):
        for key in ("ntfs_manifest_sha256", "existing_mount_manifest_sha256", "boot_media_manifest_sha256"):
            receipt = self.receipt.copy()
            del receipt[key]
            with self.subTest(key=key), self.assertRaises(packaging.PackagingError):
                packaging.validate_receipt(receipt, self.binding)

    def test_receipt_checks_optional_binary_hashes(self):
        packaging.validate_receipt(self.receipt | {"applicationSHA256": self.binding.applicationSHA256,
                                                  "helperSHA256": self.binding.helperSHA256}, self.binding)
        with self.assertRaisesRegex(packaging.PackagingError, "helperSHA256"):
            packaging.validate_receipt(self.receipt | {"helperSHA256": "0" * 64}, self.binding)

    def test_source_binding_changes_only_in_staged_copy(self):
        source = self.make_source()
        before = packaging.tree_inventory(source)
        destination = self.root / "staged"
        packaging.stage_source(source, destination, self.binding)
        self.assertEqual(before, packaging.tree_inventory(source))
        text = (destination / packaging.BINDING_SOURCE).read_text()
        for value in packaging.asdict(self.binding).values():
            self.assertIn('"' + value + '"', text)
        self.assertEqual(set(before), set(packaging.tree_inventory(destination)))

    def test_check_only_keeps_nil_binding(self):
        source = self.make_source()
        destination = self.root / "staged"
        packaging.stage_source(source, destination)
        self.assertEqual((source / packaging.BINDING_SOURCE).read_bytes(),
                         (destination / packaging.BINDING_SOURCE).read_bytes())

    def test_source_refuses_existing_bound_payload(self):
        source = self.make_source()
        (source / packaging.BINDING_SOURCE).write_text(packaging.swift_binding(self.binding))
        with self.assertRaisesRegex(packaging.PackagingError, "nil placeholder"):
            packaging.stage_source(source, self.root / "staged", self.binding)

    def test_source_refuses_symlink(self):
        source = self.make_source()
        (source / "Sources/linked").symlink_to(self.package)
        with self.assertRaisesRegex(packaging.PackagingError, "Symbolic links"):
            packaging.stage_source(source, self.root / "staged", self.binding)

    def test_output_and_dangling_link_are_preserved(self):
        output = self.root / "output"
        packaging.create_output(output)
        preserved = self.write(output / "previous", b"preserve this")
        with self.assertRaisesRegex(packaging.PackagingError, "Preserve prior artifacts"):
            packaging.create_output(output)
        self.assertEqual(preserved.read_bytes(), b"preserve this")
        link = self.root / "dangling"
        link.symlink_to(self.root / "absent")
        with self.assertRaises(packaging.PackagingError):
            packaging.create_output(link)
        self.assertTrue(link.is_symlink())

    def test_valid_complete_expanded_payload(self):
        expanded, _, packaged_app, _ = self.make_expanded()
        self.assertEqual(self.validate_expanded(expanded), packaged_app)

    def test_expanded_application_substitution_is_rejected(self):
        expanded, _, packaged_app, _ = self.make_expanded()
        (packaged_app / packaging.HELPER_EXECUTABLE).write_bytes(b"substituted helper")
        with self.assertRaisesRegex(packaging.PackagingError, "application contents differ"):
            self.validate_expanded(expanded)

    def test_expanded_resource_substitution_is_rejected(self):
        expanded, _, packaged_app, _ = self.make_expanded()
        self.write(packaged_app / "Contents/Resources/unreviewed", b"extra resource")
        with self.assertRaisesRegex(packaging.PackagingError, "application contents differ"):
            self.validate_expanded(expanded)

    def test_expanded_provider_substitution_is_rejected(self):
        expanded, _, _, worker = self.make_expanded()
        worker.write_bytes(b"substituted worker")
        with self.assertRaisesRegex(packaging.PackagingError, "provider bytes differ"):
            self.validate_expanded(expanded)

    def test_expanded_manifest_substitution_is_rejected(self):
        expanded, _, _, _ = self.make_expanded()
        self.existing_manifest.write_bytes(self.existing_manifest.read_bytes() + b" ")
        with self.assertRaisesRegex(packaging.PackagingError, "manifest differs from receipt"):
            self.validate_expanded(expanded)

    def test_boot_media_receipt_binds_all_seven_reviewed_artifacts(self):
        expanded, _, _, _ = self.make_expanded()
        self.receipt["boot_media_manifest_sha256"] = "d" * 64
        with self.assertRaisesRegex(packaging.PackagingError, "Boot-media provider closure"):
            self.validate_expanded(expanded)

    def test_boot_media_closure_cannot_be_omitted_from_rehashed_manifest(self):
        expanded, _, _, _ = self.make_expanded()
        manifest = json.loads(self.existing_manifest.read_bytes())
        del manifest["artifacts"]["tools/boot/bin/wimlib-imagex"]
        self.existing_manifest.write_text(json.dumps(manifest))
        self.receipt["existing_mount_manifest_sha256"] = packaging.sha256(self.existing_manifest)
        with self.assertRaisesRegex(packaging.PackagingError, "Complete boot-media-local1"):
            self.validate_expanded(expanded)

    def test_expanded_package_identity_is_checked(self):
        expanded, _, _, _ = self.make_expanded()
        (expanded / "PackageInfo").write_bytes(b'<pkg-info identifier="other" version="8" install-location="/"/>')
        with self.assertRaisesRegex(packaging.PackagingError, "component package"):
            self.validate_expanded(expanded)

    def test_pkgbuild_omitted_root_install_location_is_accepted(self):
        expanded, _, _, _ = self.make_expanded()
        (expanded / "PackageInfo").write_bytes(
            b'<pkg-info identifier="personal.macntfs.local-installation" version="8"/>')
        self.validate_expanded(expanded)

    def test_nonroot_install_location_is_rejected(self):
        expanded, _, _, _ = self.make_expanded()
        (expanded / "PackageInfo").write_bytes(
            b'<pkg-info identifier="personal.macntfs.local-installation" version="8" install-location="/tmp"/>')
        with self.assertRaisesRegex(packaging.PackagingError, "component package"):
            self.validate_expanded(expanded)

    def test_expanded_unlisted_provider_is_rejected(self):
        expanded, payload, _, _ = self.make_expanded()
        self.write(payload / packaging.PROVIDERS.lstrip("/") / "extra-worker", b"unexpected")
        with self.assertRaisesRegex(packaging.PackagingError, "unlisted files"):
            self.validate_expanded(expanded)

    def test_expanded_unrelated_installation_file_is_rejected(self):
        expanded, payload, _, _ = self.make_expanded()
        self.write(payload / "Library/LaunchDaemons/unrelated.plist", b"unexpected")
        with self.assertRaisesRegex(packaging.PackagingError, "unexpected installation files"):
            self.validate_expanded(expanded)

    def test_expanded_symlink_is_rejected(self):
        expanded, payload, _, _ = self.make_expanded()
        (payload / "linked").symlink_to(self.app)
        with self.assertRaisesRegex(packaging.PackagingError, "Symbolic links"):
            self.validate_expanded(expanded)

    def test_missing_formatter_is_rejected_even_with_rehashed_manifest(self):
        expanded, _, _, _ = self.make_expanded()
        manifest = json.loads(self.ntfs_manifest.read_bytes())
        manifest["artifacts"] = [entry for entry in manifest["artifacts"] if entry["relativePath"] != "sbin/mkntfs"]
        self.ntfs_manifest.write_text(json.dumps(manifest))
        self.receipt["ntfs_manifest_sha256"] = packaging.sha256(self.ntfs_manifest)
        with self.assertRaisesRegex(packaging.PackagingError, "missing a formatter"):
            self.validate_expanded(expanded)

    def test_additional_manifest_bound_icon_is_accepted(self):
        expanded, payload, _, _ = self.make_expanded()
        destination = packaging.PROVIDERS + "/linux-ro-local1/ext/resources/EXT4.icns"
        icon = self.write(payload / destination.lstrip("/"), b"bound icon fixture")
        manifest = json.loads(self.existing_manifest.read_bytes())
        manifest["artifacts"]["linux/ext/resources/EXT4.icns"] = {
            "destination": destination, "sha256": packaging.sha256(icon)}
        self.existing_manifest.write_text(json.dumps(manifest))
        self.receipt["existing_mount_manifest_sha256"] = packaging.sha256(self.existing_manifest)
        self.validate_expanded(expanded)

    def test_provider_destinations_cannot_escape_protected_tree(self):
        for destination in ("/etc/other", packaging.PROVIDERS + "/../other", packaging.PROVIDERS + "//worker",
                            packaging.PROVIDERS + "/./worker", "relative/worker", None):
            with self.subTest(destination=destination), self.assertRaises(packaging.PackagingError):
                packaging.payload_path(self.root, destination)

    def test_duplicate_provider_destination_is_rejected(self):
        expanded, _, _, _ = self.make_expanded()
        manifest = json.loads(self.existing_manifest.read_bytes())
        manifest["artifacts"]["duplicate"] = next(iter(manifest["artifacts"].values()))
        self.existing_manifest.write_text(json.dumps(manifest))
        self.receipt["existing_mount_manifest_sha256"] = packaging.sha256(self.existing_manifest)
        with self.assertRaisesRegex(packaging.PackagingError, "Duplicate provider destination"):
            self.validate_expanded(expanded)

    def test_icon_requires_real_icns_container(self):
        self.assertEqual(packaging.validate_icon(self.icon), packaging.sha256(self.icon))
        self.icon.write_bytes(b"icns\x00\x00\x00\x10")
        with self.assertRaisesRegex(packaging.PackagingError, "valid ICNS"):
            packaging.validate_icon(self.icon)

    def test_assembled_foreground_app_binds_exact_package_and_versions(self):
        output = self.root / "output"
        output.mkdir()
        executable = self.write("InstallTernDrive", b"unsigned executable fixture")
        app = packaging.assemble_app(output, executable, self.package, self.icon, self.binding)
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        self.assertEqual(info["CFBundleIdentifier"], "personal.macntfs.installer")
        self.assertEqual(info["CFBundleShortVersionString"], "0.1.0")
        self.assertEqual(info["CFBundleVersion"], "8")
        self.assertEqual(info["LSMinimumSystemVersion"], "27.0")
        self.assertEqual(info["CFBundleIconFile"], "AppIcon.icns")
        self.assertFalse(info["LSUIElement"])
        self.assertEqual((app / "Contents/Resources/TernDrive.pkg").read_bytes(), self.package.read_bytes())

    def test_zip_package_substitution_is_rejected(self):
        archive = self.root / "installer.zip"
        executable = self.write("InstallTernDrive", b"unsigned executable fixture")
        app = packaging.assemble_app(self.root, executable, self.package, self.icon, self.binding)
        inventory = packaging.tree_inventory(app)

        def archive_installer():
            with zipfile.ZipFile(archive, "w") as output:
                for name in inventory:
                    output.write(app / name, packaging.APP_NAME + "/" + name)

        archive_installer()
        packaging.verify_zip(archive, self.binding, inventory)
        (app / "Contents/Resources/TernDrive.pkg").write_bytes(b"different package")
        archive_installer()
        with self.assertRaisesRegex(packaging.PackagingError, "different package bytes"):
            packaging.verify_zip(archive, self.binding, inventory)

    def test_release_is_never_inferred_from_check_only(self):
        with mock.patch.object(packaging.os, "getuid", return_value=501), \
                mock.patch.object(packaging.os, "geteuid", return_value=501):
            with self.assertRaisesRegex(packaging.PackagingError, "cannot be mixed"):
                packaging.main(["--check-only", "--sign"])
            with self.assertRaisesRegex(packaging.PackagingError, "candidate requires"):
                packaging.main(["--sign"])


if __name__ == "__main__":
    unittest.main()
