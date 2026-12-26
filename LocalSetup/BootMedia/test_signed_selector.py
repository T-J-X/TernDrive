#!/usr/bin/env python3
"""Side-effect-free signed admission tests using only owned temporary bytes."""
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

SPEC = importlib.util.spec_from_file_location('boot_signed_selector_under_test',
                                             Path(__file__).with_name('qualify.py'))
HARNESS = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = HARNESS
SPEC.loader.exec_module(HARNESS)
VERIFY_SIGNATURE = HARNESS._verify_signature
POLICY = HARNESS.SIGNED_ARTIFACTS
PREFIX = 'tools/boot/'


def digest(contents):
    return hashlib.sha256(contents).hexdigest()


class SignedSelectorTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='TernDriveSignedSelector-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.enterContext(mock.patch.object(HARNESS, 'ROOT', self.root))
        self.enterContext(mock.patch.object(HARNESS, 'CACHE', self.root / '.local/BootMedia'))
        self.signature = self.enterContext(mock.patch.object(HARNESS, '_verify_signature'))
        self.artifacts = {}
        reviewed = {}
        for relative, dependencies in POLICY.items():
            path = self.root / HARNESS.SIGNED_PAYLOAD / (PREFIX + relative)
            path.parent.mkdir(parents=True, exist_ok=True)
            contents = ('owned selector fixture ' + relative + '\n').encode()
            path.write_bytes(contents)
            path.chmod(0o644 if dependencies is None else 0o755)
            name = PREFIX + relative
            self.artifacts[name] = {
                'destination': '/Library/Application Support/TernDrive/Providers/boot-media-local1/' + relative,
                'sha256': digest(contents), 'personalSignature': dependencies is not None,
                'kind': 'resource' if dependencies is None else 'executable',
                'codeDirectoryFlags': None if dependencies is None else 0,
                'dependencies': None if dependencies is None else str(path) + ':\n' + ''.join(
                    '\t' + dependency + ' (compatibility version 1.0.0, current version 1.0.0)\n'
                    for dependency in sorted(dependencies)),
            }
            reviewed[name] = {'source': '.local/original/' + relative,
                              'sha256': digest(contents), 'sign': dependencies is not None,
                              'provider': 'boot'}
        self.inputs_path = self.root / HARNESS.REVIEWED_INPUTS
        self.inputs_path.parent.mkdir(parents=True)
        self.inputs_path.write_text(json.dumps({'schema': 1, 'readyForSigning': True,
                                               'blockers': [], 'artifacts': reviewed}))
        self.inputs_path.chmod(0o644)
        inputs_sha256 = digest(self.inputs_path.read_bytes())
        self.enterContext(mock.patch.object(HARNESS, 'REVIEWED_INPUTS_SHA256', inputs_sha256))
        self.manifest = {'schema': 1, 'certificate': HARNESS.PERSONAL_CERTIFICATE,
                         'reviewedInputsSHA256': inputs_sha256, 'installed': False,
                         'artifacts': self.artifacts}
        self.manifest_path = self.root / HARNESS.SIGNED_MANIFEST
        self.write_manifest()
        self.enterContext(mock.patch.object(HARNESS, 'SIGNED_MANIFEST_SHA256',
                                           digest(self.manifest_path.read_bytes())))
        self.worker_path = self.root / HARNESS.SIGNED_PAYLOAD / (PREFIX + next(iter(POLICY)))

    def write_manifest(self, *, repin=False):
        self.manifest_path.parent.mkdir(parents=True, exist_ok=True)
        self.manifest_path.write_text(json.dumps(self.manifest))
        self.manifest_path.chmod(0o644)
        if repin:
            HARNESS.SIGNED_MANIFEST_SHA256 = digest(self.manifest_path.read_bytes())

    def refuse(self):
        with self.assertRaises((ValueError, OSError, subprocess.CalledProcessError)):
            HARNESS.signed_local1_selection()

    def test_fixed_selection_is_read_only_and_bound(self):
        before = {str(path.relative_to(self.root)): path.read_bytes()
                  for path in self.root.rglob('*') if path.is_file()}
        selected = HARNESS.signed_local1_selection()
        selected.revalidate()
        self.assertEqual(selected.binding()['sha256'], HARNESS.SIGNED_MANIFEST_SHA256)
        self.assertEqual(selected.binding()['certificate'], HARNESS.PERSONAL_CERTIFICATE)
        self.assertFalse(selected.binding()['installed'])
        self.assertEqual(self.signature.call_count, sum(dependencies is not None for dependencies in POLICY.values()))
        self.assertEqual(before, {str(path.relative_to(self.root)): path.read_bytes()
                                  for path in self.root.rglob('*') if path.is_file()})

    def test_manifest_tampering_refused_before_codesign(self):
        with self.manifest_path.open('ab') as output:
            output.write(b' ')
        self.refuse()
        self.signature.assert_not_called()

    def test_reviewed_inputs_tampering_refused(self):
        with self.inputs_path.open('ab') as output:
            output.write(b' ')
        self.refuse()
        self.signature.assert_not_called()

    def test_wrong_schema_and_certificate_refused(self):
        for field, value in [('schema', 2), ('schema', True), ('schema', '1'),
                             ('certificate', '0' * 40), ('installed', True),
                             ('reviewedInputsSHA256', '0' * 64)]:
            with self.subTest(field=field, value=value):
                original = self.manifest[field]
                self.manifest[field] = value
                self.write_manifest(repin=True)
                self.refuse()
                self.manifest[field] = original
        self.signature.assert_not_called()

    def test_missing_schema_field_refused(self):
        del self.manifest['installed']
        self.write_manifest(repin=True)
        self.refuse()

    def test_duplicate_manifest_key_refused(self):
        self.manifest_path.write_text(self.manifest_path.read_text().replace(
            '"schema": 1', '"schema": 1, "schema": 1', 1))
        HARNESS.SIGNED_MANIFEST_SHA256 = digest(self.manifest_path.read_bytes())
        self.refuse()

    def test_wrong_signing_policy_refused(self):
        entry = self.artifacts[PREFIX + next(iter(POLICY))]
        for field, value in [('personalSignature', False), ('personalSignature', 1),
                             ('codeDirectoryFlags', 0x10000), ('codeDirectoryFlags', False),
                             ('kind', 'resource'), ('destination', '/tmp/unreviewed')]:
            with self.subTest(field=field, value=value):
                original = entry[field]
                entry[field] = value
                self.write_manifest(repin=True)
                self.refuse()
                entry[field] = original
        self.signature.assert_not_called()

    def test_unreviewed_runtime_dependency_refused(self):
        entry = self.artifacts[PREFIX + next(iter(POLICY))]
        entry['dependencies'] += '\t/tmp/foreign.dylib (compatibility version 1.0.0, current version 1.0.0)\n'
        self.write_manifest(repin=True)
        self.refuse()

    def test_missing_manifest_artifact_refused(self):
        del self.artifacts[PREFIX + next(iter(POLICY))]
        self.write_manifest(repin=True)
        self.refuse()

    def test_tampered_artifact_refused_before_codesign(self):
        self.worker_path.write_bytes(b'tampered owned fixture')
        self.refuse()
        self.signature.assert_not_called()

    def test_missing_artifact_refused(self):
        self.worker_path.unlink()
        self.refuse()

    def test_manifest_symlink_refused(self):
        target = self.root / 'manifest-copy.json'
        self.manifest_path.rename(target)
        self.manifest_path.symlink_to(target)
        self.refuse()
        self.signature.assert_not_called()

    def test_reviewed_inputs_symlink_refused(self):
        target = self.root / 'inputs-copy.json'
        self.inputs_path.rename(target)
        self.inputs_path.symlink_to(target)
        self.refuse()

    def test_artifact_symlink_refused(self):
        target = self.root / 'worker-copy'
        self.worker_path.rename(target)
        self.worker_path.symlink_to(target)
        self.refuse()

    def test_ancestor_symlink_refused(self):
        original = self.worker_path.parent
        target = self.root / 'bin-copy'
        original.rename(target)
        original.symlink_to(target, target_is_directory=True)
        self.refuse()

    def test_unexpected_closure_file_and_directory_refused(self):
        stage = self.root / HARNESS.SIGNED_PAYLOAD / PREFIX
        extra = stage / 'unreviewed'
        extra.write_bytes(b'unreviewed fixture')
        self.refuse()
        extra.unlink()
        extra.mkdir()
        self.refuse()

    def test_unsafe_modes_and_hardlink_refused(self):
        self.worker_path.chmod(0o777)
        self.refuse()
        self.worker_path.chmod(0o755)
        os.link(self.worker_path, self.root / 'extra-hardlink')
        self.refuse()

    def test_identical_byte_replacement_after_selection_refused(self):
        selected = HARNESS.signed_local1_selection()
        replacement = self.root / 'replacement'
        replacement.write_bytes(self.worker_path.read_bytes())
        replacement.chmod(0o755)
        replacement.replace(self.worker_path)
        with self.assertRaises(ValueError):
            selected.revalidate()

    def test_ancestor_replacement_after_selection_refused(self):
        selected = HARNESS.signed_local1_selection()
        original = self.worker_path.parent
        original.rename(self.root / 'old-bin')
        original.mkdir()
        self.worker_path.write_bytes((self.root / 'old-bin' / self.worker_path.name).read_bytes())
        self.worker_path.chmod(0o755)
        with self.assertRaises(ValueError):
            selected.revalidate()

    def test_replacement_during_signature_check_refused(self):
        def replace_worker(*arguments):
            replacement = self.root / 'replacement'
            replacement.write_bytes(self.worker_path.read_bytes())
            replacement.chmod(0o755)
            replacement.replace(self.worker_path)
        self.signature.side_effect = replace_worker
        self.refuse()

    def test_wrong_actual_signature_refused(self):
        self.signature.side_effect = subprocess.CalledProcessError(1, ['/usr/bin/codesign', '--verify'])
        self.refuse()

    def test_real_verifier_constructs_certificate_check_without_inherited_environment(self):
        def codesign(arguments, **options):
            self.assertEqual(arguments[0], '/usr/bin/codesign')
            self.assertEqual(options['env'], HARNESS.SIGNED_ENV)
            self.assertTrue(options['check'])
            if '--verify' in arguments:
                self.assertIn('--all-architectures', arguments)
                self.assertIn('-R=certificate leaf = H"' + HARNESS.PERSONAL_CERTIFICATE + '"', arguments)
                return subprocess.CompletedProcess(arguments, 0, b'', b'')
            return subprocess.CompletedProcess(arguments, 0, b'', b'CodeDirectory flags=0x0(none)\n')
        with mock.patch.object(HARNESS.subprocess, 'run', side_effect=codesign) as executed:
            VERIFY_SIGNATURE(self.worker_path, ('arm64', 'x86_64'))
        self.assertEqual(executed.call_count, 3)

    def test_real_verifier_refuses_actual_nonzero_or_missing_flags(self):
        for output in [b'CodeDirectory flags=0x10000(runtime)\n', b'no flags\n',
                       b'flags=0x0(none) flags=0x0(none)']:
            with self.subTest(output=output):
                def codesign(arguments, **options):
                    return subprocess.CompletedProcess(arguments, 0, b'',
                                                       output if '--display' in arguments else b'')
                with mock.patch.object(HARNESS.subprocess, 'run', side_effect=codesign):
                    with self.assertRaises(ValueError):
                        VERIFY_SIGNATURE(self.worker_path, ('arm64', 'x86_64'))

    def test_root_and_credential_mismatch_refused_before_reads(self):
        for real_uid, effective_uid in [(0, 0), (501, 0)]:
            with self.subTest(real_uid=real_uid, effective_uid=effective_uid):
                with mock.patch.object(HARNESS.os, 'getuid', return_value=real_uid), \
                     mock.patch.object(HARNESS.os, 'geteuid', return_value=effective_uid), \
                     mock.patch.object(HARNESS, '_read_signed_file') as read:
                    self.refuse()
                    read.assert_not_called()

    def test_opt_in_cannot_accept_arbitrary_path_hash_or_arguments(self):
        selected = HARNESS.parse_arguments(['--run-owned-fixtures', '--signed-local1'])
        self.assertTrue(selected.signed_local1)
        historical = HARNESS.parse_arguments(['--run-owned-fixtures', '--tool-stage', '/historical-candidate'])
        self.assertFalse(historical.signed_local1)
        for arguments in [['--signed-local1'], ['--run-owned-fixtures'],
                          ['--run-owned-fixtures', '--signed-local1', '--tool-stage', '/tmp/arbitrary'],
                          ['--run-owned-fixtures', '--signed-local1', '--manifest-sha256', '0' * 64],
                          ['--run-owned-fixtures', '--signed-local1', '--arguments', '--force']]:
            with self.subTest(arguments=arguments), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    HARNESS.parse_arguments(arguments)

    def test_tampered_local_library_refused(self):
        library = self.root / HARNESS.SIGNED_PAYLOAD / PREFIX / 'lib/libwim.15.dylib'
        library.write_bytes(b'foreign library')
        self.refuse()
        self.signature.assert_not_called()

    def test_library_symlink_and_missing_library_refused(self):
        library = self.root / HARNESS.SIGNED_PAYLOAD / PREFIX / 'lib/libwim.15.dylib'
        target = self.root / 'library-copy'
        library.rename(target)
        library.symlink_to(target)
        self.refuse()
        library.unlink()
        self.refuse()

    def test_probe_view_retains_exact_bytes_and_original_stage(self):
        selected = HARNESS.signed_local1_selection()
        case = HARNESS.CACHE / 'qualification-test'
        case.mkdir(parents=True, mode=0o700)
        stage, snapshots = selected.prepare_probe_stage(case)
        record = json.loads((stage / 'build-record.json').read_bytes())
        self.assertEqual(record['signedManifest'], selected.binding())
        self.assertEqual(len(snapshots), len(POLICY) + 1)
        for relative in POLICY:
            self.assertEqual((stage / relative).read_bytes(), (selected.stage / relative).read_bytes())
            self.assertEqual(record['files'][relative]['sha256'], digest((stage / relative).read_bytes()))
        self.assertFalse((selected.stage / 'build-record.json').exists())
        selected.revalidate()

    def test_probe_view_refuses_symlinked_or_nonempty_or_arbitrary_case(self):
        selected = HARNESS.signed_local1_selection()
        case = HARNESS.CACHE / 'qualification-test'
        case.parent.mkdir(parents=True)
        target = self.root / 'case-target'
        target.mkdir()
        case.symlink_to(target, target_is_directory=True)
        with self.assertRaises(OSError):
            selected.prepare_probe_stage(case)
        self.assertFalse(list(target.iterdir()))
        case.unlink()
        case.mkdir()
        (case / 'existing').write_bytes(b'preserve')
        with self.assertRaises(ValueError):
            selected.prepare_probe_stage(case)
        self.assertEqual((case / 'existing').read_bytes(), b'preserve')
        with self.assertRaises(ValueError):
            selected.prepare_probe_stage(self.root)


if __name__ == '__main__':
    unittest.main()

