"""Signed ext admission fixtures; no provider, image or mount is ever executed."""
from contextlib import redirect_stderr
import copy
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import ext_mount_block_qualify as harness


class SignedExtSelectorTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="signed-ext-selector-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.payload = self.root / "protected-existing-local1"
        self.manifest_path = self.payload.with_name(self.payload.name + "-manifest.json")
        self.reviewed_path = self.root / "reviewed-inputs.json"
        self.inputs = {"schema": 1, "readyForSigning": True, "blockers": [], "artifacts": {}}
        self.manifest = {"schema": 1, "certificate": harness.SIGNING_CERTIFICATE, "artifacts": {}}
        for relative, personal_signature in harness.SIGNED_EXT_ARTIFACTS.items():
            path = self.payload / "linux/ext" / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            icon = relative.startswith("resources/")
            path.write_bytes(b"icns\x00\x00\x00\x08" if icon else relative.encode())
            path.chmod(0o644 if icon else 0o755)
            name = "linux/ext/" + relative
            self.inputs["artifacts"][name] = {"sha256": harness.digest(path), "sign": personal_signature}
            self.manifest["artifacts"][name] = {
                "destination": "/Library/Application Support/TernDrive/Providers/linux-ro-local1/ext/" + relative,
                "sha256": harness.digest(path), "personalSignature": personal_signature,
                "kind": "volumeIcon" if icon else "executable", "codeDirectoryFlags": None if icon else 0,
            }
        self.patches = [
            patch.object(harness, "SIGNED_ROOT", self.payload),
            patch.object(harness, "SIGNED_REVIEWED_INPUTS", self.reviewed_path),
            patch.object(harness, "SIGNED_LOCAL1_MANIFEST_SHA256", None),
            patch.object(harness, "SIGNED_REVIEWED_INPUTS_SHA256", None),
        ]
        for replacement in self.patches:
            replacement.start()
            self.addCleanup(replacement.stop)
        self.write_records()
        invocation_patch = patch.object(harness.subprocess, "run", side_effect=self.codesign)
        self.invocations = invocation_patch.start()
        self.addCleanup(invocation_patch.stop)
        for boundary in (patch.object(harness, "command"), patch.object(harness.OwnedBlockFixture, "create"),
                         patch.object(harness.OwnedBlockFixture, "attach"), patch.object(harness.OwnedBlockFixture, "detach")):
            guard = boundary.start()
            guard.side_effect = AssertionError("image, mount and tool boundaries are forbidden in admission tests")
            self.addCleanup(boundary.stop)

    def write_records(self):
        self.reviewed_path.write_text(json.dumps(self.inputs))
        harness.SIGNED_REVIEWED_INPUTS_SHA256 = harness.digest(self.reviewed_path)
        self.manifest["reviewedInputsSHA256"] = harness.SIGNED_REVIEWED_INPUTS_SHA256
        self.manifest_path.write_text(json.dumps(self.manifest))
        harness.SIGNED_LOCAL1_MANIFEST_SHA256 = harness.digest(self.manifest_path)

    def codesign(self, arguments, **options):
        self.assertEqual(arguments[0], "/usr/bin/codesign")
        self.assertTrue(options["check"])
        self.assertEqual(options["timeout"], 30)
        self.assertEqual(options["env"], {"PATH": "/usr/bin:/bin", "LC_ALL": "C"})
        self.assertNotIn("--sign", arguments)
        if arguments[1] == "--verify":
            return subprocess.CompletedProcess(arguments, 0, stdout=b"", stderr=b"")
        self.assertEqual(arguments[1:3], ["--display", "--verbose=4"])
        return subprocess.CompletedProcess(arguments, 0, stdout=b"", stderr=b"flags=0x0(none)\n")

    def test_exact_payload_is_admitted_with_required_signatures(self):
        payload, manifest = harness.signed_local1_provider()
        self.assertEqual(payload, self.payload / "linux/ext")
        self.assertEqual(manifest, self.manifest)
        self.assertEqual(self.invocations.call_count, 4)
        worker = payload / "bin/terndrive-ext-ro"
        library = payload / "lib/libfuse.2.dylib"
        requirement = '-R=certificate leaf = H"' + harness.SIGNING_CERTIFICATE + '"'
        self.assertEqual(self.invocations.call_args_list[0].args[0],
                         ["/usr/bin/codesign", "--verify", "--strict", requirement, str(worker)])
        self.assertEqual(self.invocations.call_args_list[2].args[0],
                         ["/usr/bin/codesign", "--verify", "--strict", str(library)])

    def test_changed_manifest_bytes_are_refused_before_codesign(self):
        self.manifest_path.write_bytes(self.manifest_path.read_bytes() + b" ")
        with self.assertRaisesRegex(RuntimeError, "frozen bytes"):
            harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_changed_reviewed_input_bytes_are_refused_before_codesign(self):
        self.reviewed_path.write_bytes(self.reviewed_path.read_bytes() + b" ")
        with self.assertRaisesRegex(RuntimeError, "frozen bytes"):
            harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_all_changed_artifact_bytes_are_refused(self):
        for relative in harness.SIGNED_EXT_ARTIFACTS:
            with self.subTest(relative=relative):
                path = self.payload / "linux/ext" / relative
                original = path.read_bytes()
                path.write_bytes(original + b"changed")
                try:
                    with self.assertRaisesRegex(RuntimeError, "frozen bytes"):
                        harness.signed_local1_provider()
                finally:
                    path.write_bytes(original)

    def test_wrong_manifest_schema_and_certificate_are_refused(self):
        original = copy.deepcopy(self.manifest)
        for field, value in (("schema", 2), ("schema", True), ("certificate", "other certificate"),
                             ("reviewedInputsSHA256", "0" * 64)):
            with self.subTest(field=field, value=value):
                self.manifest = copy.deepcopy(original)
                self.write_records()
                self.manifest[field] = value
                self.manifest_path.write_text(json.dumps(self.manifest))
                harness.SIGNED_LOCAL1_MANIFEST_SHA256 = harness.digest(self.manifest_path)
                with self.assertRaisesRegex(RuntimeError, "manifest identity"):
                    harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_unready_or_wrong_schema_reviewed_inputs_are_refused(self):
        original = copy.deepcopy(self.inputs)
        for field, value in (("schema", 2), ("schema", True), ("readyForSigning", False), ("blockers", ["pending"])):
            with self.subTest(field=field, value=value):
                self.inputs = copy.deepcopy(original)
                self.inputs[field] = value
                self.write_records()
                with self.assertRaisesRegex(RuntimeError, "not ready"):
                    harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_changed_or_non_boolean_signing_policies_are_refused(self):
        original = copy.deepcopy(self.manifest)
        for name, entry in original["artifacts"].items():
            for value in (not entry["personalSignature"], int(entry["personalSignature"])):
                with self.subTest(name=name, value=value):
                    self.manifest = copy.deepcopy(original)
                    self.manifest["artifacts"][name]["personalSignature"] = value
                    self.write_records()
                    with self.assertRaisesRegex(RuntimeError, "signing policy"):
                        harness.signed_local1_provider()

    def test_reviewed_signing_policy_must_match_fixed_policy(self):
        self.inputs["artifacts"]["linux/ext/bin/terndrive-ext-ro"]["sign"] = False
        self.write_records()
        with self.assertRaisesRegex(RuntimeError, "signing policy"):
            harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_preserved_dependency_must_match_reviewed_bytes(self):
        self.inputs["artifacts"]["linux/ext/lib/libfuse.2.dylib"]["sha256"] = "0" * 64
        self.write_records()
        with self.assertRaisesRegex(RuntimeError, "signing policy"):
            harness.signed_local1_provider()

    def test_wrong_destination_kind_or_signing_flags_are_refused(self):
        original = copy.deepcopy(self.manifest)
        for field, value in (("destination", "/tmp/arbitrary"), ("kind", "volumeIcon"),
                             ("codeDirectoryFlags", 0x10000), ("codeDirectoryFlags", False)):
            with self.subTest(field=field, value=value):
                self.manifest = copy.deepcopy(original)
                self.manifest["artifacts"]["linux/ext/bin/terndrive-ext-ro"][field] = value
                self.write_records()
                with self.assertRaisesRegex(RuntimeError, "signing policy"):
                    harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_missing_or_extra_ext_artifact_is_refused(self):
        original = copy.deepcopy(self.manifest)
        for extra in (False, True):
            with self.subTest(extra=extra):
                self.manifest = copy.deepcopy(original)
                if extra:
                    self.manifest["artifacts"]["linux/ext/bin/arbitrary"] = {}
                else:
                    del self.manifest["artifacts"]["linux/ext/resources/EXT4.icns"]
                self.write_records()
                with self.assertRaisesRegex(RuntimeError, "artifact set"):
                    harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_manifest_and_reviewed_input_symlinks_are_refused(self):
        for path in (self.manifest_path, self.reviewed_path):
            with self.subTest(path=path):
                original = path.with_name(path.name + ".original")
                path.rename(original)
                path.symlink_to(original)
                try:
                    with self.assertRaisesRegex(RuntimeError, "exact regular file"):
                        harness.signed_local1_provider()
                finally:
                    path.unlink()
                    original.rename(path)
        self.invocations.assert_not_called()

    def test_each_payload_symlink_is_refused(self):
        for relative in harness.SIGNED_EXT_ARTIFACTS:
            with self.subTest(relative=relative):
                path = self.payload / "linux/ext" / relative
                original = path.with_name(path.name + ".original")
                path.rename(original)
                path.symlink_to(original)
                try:
                    with self.assertRaisesRegex(RuntimeError, "exact regular file"):
                        harness.signed_local1_provider()
                finally:
                    path.unlink()
                    original.rename(path)

    def test_symlink_payload_root_is_refused(self):
        original = self.payload.with_name(self.payload.name + ".original")
        self.payload.rename(original)
        self.payload.symlink_to(original, target_is_directory=True)
        with self.assertRaisesRegex(RuntimeError, "exact regular file"):
            harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_symlink_payload_ancestor_is_refused(self):
        parent = self.payload / "linux"
        original = parent.with_name("linux.original")
        parent.rename(original)
        parent.symlink_to(original, target_is_directory=True)
        with self.assertRaisesRegex(RuntimeError, "exact regular file"):
            harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_nonregular_payload_is_refused(self):
        worker = self.payload / "linux/ext/bin/terndrive-ext-ro"
        worker.unlink()
        worker.mkdir()
        with self.assertRaisesRegex(RuntimeError, "exact regular file"):
            harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_wrong_payload_mode_is_refused(self):
        worker = self.payload / "linux/ext/bin/terndrive-ext-ro"
        worker.chmod(0o777)
        with self.assertRaisesRegex(RuntimeError, "ownership or mode"):
            harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_signature_verification_failure_is_refused(self):
        self.invocations.side_effect = subprocess.CalledProcessError(1, "/usr/bin/codesign")
        with self.assertRaises(subprocess.CalledProcessError):
            harness.signed_local1_provider()

    def test_wrong_or_unobservable_actual_signing_flags_are_refused(self):
        for details in (b"flags=0x10000(runtime)", b"no signing flags", b"flags=0x0(none) flags=0x0(none)", b"x" * 16_385):
            with self.subTest(details=details[:64]):
                self.invocations.side_effect = lambda arguments, **options: subprocess.CompletedProcess(
                    arguments, 0, stdout=b"", stderr=details)
                with self.assertRaisesRegex(RuntimeError, "code signing flags"):
                    harness.signed_local1_provider()

    def test_manifest_change_during_signature_validation_is_refused(self):
        def changed(arguments, **options):
            if arguments[1] == "--verify":
                self.manifest_path.write_bytes(self.manifest_path.read_bytes() + b" ")
            return self.codesign(arguments, **options)

        self.invocations.side_effect = changed
        with self.assertRaisesRegex(RuntimeError, "frozen bytes"):
            harness.signed_local1_provider()

    def test_payload_change_during_signature_validation_is_refused(self):
        worker = self.payload / "linux/ext/bin/terndrive-ext-ro"

        def changed(arguments, **options):
            if arguments[1] == "--verify" and arguments[-1].endswith("libfuse.2.dylib"):
                worker.write_bytes(worker.read_bytes() + b"changed")
            return self.codesign(arguments, **options)

        self.invocations.side_effect = changed
        with self.assertRaisesRegex(RuntimeError, "frozen bytes"):
            harness.signed_local1_provider()

    def test_root_or_mismatched_credentials_are_refused(self):
        for real_uid, effective_uid in ((0, 0), (501, 502)):
            with self.subTest(real_uid=real_uid, effective_uid=effective_uid), \
                 patch.object(harness.os, "getuid", return_value=real_uid), \
                 patch.object(harness.os, "geteuid", return_value=effective_uid):
                with self.assertRaisesRegex(RuntimeError, "ordinary user"):
                    harness.signed_local1_provider()
        self.invocations.assert_not_called()

    def test_selector_accepts_no_caller_path_or_digest(self):
        for arguments in ((self.payload,), (harness.SIGNED_LOCAL1_MANIFEST_SHA256,)):
            with self.subTest(arguments=arguments), self.assertRaises(TypeError):
                harness.signed_local1_provider(*arguments)
        self.invocations.assert_not_called()

    def test_missing_opt_in_or_arbitrary_cli_selector_is_refused(self):
        for arguments in ([], ["--signed-local1"], ["--run-owned-block-mounts", "--provider", "/dev/disk999"],
                          ["--run-owned-block-mounts", "--manifest-sha256", "0" * 64]):
            with self.subTest(arguments=arguments), patch("sys.argv", ["ext-harness", *arguments]), \
                 redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as refused:
                    harness.main()
                self.assertEqual(refused.exception.code, 2)
        self.invocations.assert_not_called()

    def test_arbitrary_original_build_selector_is_refused_before_fixture_work(self):
        selector = self.root / "current-ext-mount-build.json"
        for build in ("/tmp/arbitrary", "../../arbitrary", "ext-mount-build-arbitrary"):
            with self.subTest(build=build):
                selector.write_text(json.dumps({"buildDirectory": build}))
                with patch.object(harness, "ROOT", self.root), \
                     patch("sys.argv", ["ext-harness", "--run-owned-block-mounts", "--signed-local1"]):
                    with self.assertRaisesRegex(RuntimeError, "build selector"):
                        harness.main()
        self.invocations.assert_not_called()


if __name__ == "__main__":
    unittest.main()
