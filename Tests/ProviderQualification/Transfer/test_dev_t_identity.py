import json
import os
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

import qualify_owned_ntfs as harness


class DarwinDeviceIdentityTests(unittest.TestCase):
    def test_observed_sign_extended_device_preserves_exact_bits(self):
        identity, flags = harness.owned_block_control_inputs(18446744072604765464, 1499, 16777253)
        self.assertEqual(identity, {"device": -1104786152, "inode": 1499, "rdev": 16777253})
        self.assertEqual(flags, ["-DOWNED_BLOCK_DEV=UINT32_C(3190181144)",
                                 "-DOWNED_BLOCK_INO=UINT64_C(1499)",
                                 "-DOWNED_BLOCK_RDEV=UINT32_C(16777253)"])
        self.assertEqual(json.loads(json.dumps(identity)), identity)

    def test_equivalent_device_representations_emit_identical_inputs(self):
        expected = harness.owned_block_control_inputs(-1104786152, 1499, -1104786152)
        for representation in (-1104786152, 3190181144, 18446744072604765464):
            with self.subTest(representation=representation):
                self.assertEqual(harness.owned_block_control_inputs(representation, 1499, representation), expected)

    def test_valid_device_boundaries_normalize_to_signed_int32(self):
        cases = [(-2147483648, -2147483648), (-1, -1), (0, 0), (1, 1),
                 (2147483647, 2147483647), (2147483648, -2147483648),
                 (4294967295, -1), (18446744071562067968, -2147483648),
                 (18446744073709551615, -1)]
        for representation, expected in cases:
            with self.subTest(representation=representation):
                self.assertEqual(harness.normalize_darwin_dev_t(representation), expected)
                identity, flags = harness.owned_block_control_inputs(representation, 0, representation)
                self.assertEqual(identity["device"], expected)
                self.assertEqual(identity["rdev"], expected)
                bits = expected if expected >= 0 else expected + 4294967296
                self.assertEqual(flags[0], f"-DOWNED_BLOCK_DEV=UINT32_C({bits})")
                self.assertEqual(flags[2], f"-DOWNED_BLOCK_RDEV=UINT32_C({bits})")

    def test_unsupported_device_representations_are_not_masked(self):
        values = (-2147483649, 4294967296, 9223372036854775807,
                  18446744071562067967, 18446744073709551616,
                  True, False, 1.0, "1", None)
        for value in values:
            with self.subTest(value=value):
                with self.assertRaises(ValueError):
                    harness.normalize_darwin_dev_t(value)

    def test_device_and_raw_device_validation_are_independent(self):
        for value in (-2147483649, 4294967296, 18446744071562067967,
                      18446744073709551616, True, 0.0, None):
            for position in ("device", "rdev"):
                with self.subTest(value=value, position=position):
                    with self.assertRaises(ValueError):
                        harness.owned_block_control_inputs(value if position == "device" else 0,
                                                          1499, value if position == "rdev" else 0)

    def test_inode_keeps_the_full_unsigned_64_bit_range(self):
        for inode in (0, 1, 4294967295, 4294967296, 9223372036854775808, 18446744073709551615):
            with self.subTest(inode=inode):
                identity, flags = harness.owned_block_control_inputs(-1, inode, -1)
                self.assertEqual(identity["inode"], inode)
                self.assertEqual(flags[1], f"-DOWNED_BLOCK_INO=UINT64_C({inode})")
                self.assertEqual(json.loads(json.dumps(identity))["inode"], inode)

    def test_unsupported_inode_values_are_refused(self):
        for inode in (-1, 18446744073709551616, True, False, 1.0, "1", None):
            with self.subTest(inode=inode):
                with self.assertRaises(ValueError):
                    harness.owned_block_control_inputs(0, inode, 0)


@unittest.skipUnless(platform.system() == "Darwin", "Selected Darwin SDK required")
class OwnedControlCompilationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        value = os.environ.get("TERNDRIVE_DEVT_REPAIR_DIRECTORY")
        if not value:
            raise unittest.SkipTest("Set an owned polish-ntfs-devt-repair evidence directory for compile-only checks")
        directory = Path(value)
        metadata = directory.lstat()
        if (not os.getuid() or os.getuid() != os.geteuid() or os.getgid() != os.getegid()
                or directory.resolve(strict=True) != directory or directory.parent != harness.ROOT / ".build"
                or not directory.name.startswith("polish-ntfs-devt-repair-") or not directory.is_dir()
                or metadata.st_uid != os.getuid() or metadata.st_mode & 0o077):
            raise ValueError("Private owned repair evidence directory required")
        cls.directory = Path(tempfile.mkdtemp(prefix="compile-only-", dir=directory))
        cls.source = Path(__file__).with_name("owned_mount_control.c")

    def compile_control(self, name, identity_inputs=None):
        fixture = harness.SCRATCH / ("fixture-no-media-" + self.directory.name)
        image_bytes = 8589934592 if identity_inputs is not None else 268435456
        arguments = ["/usr/bin/xcrun", "clang", "-Wall", "-Wextra", "-Werror", "-c",
                     "-DOWNED_MOUNT=" + json.dumps(str(fixture / "mount")),
                     "-DOWNED_IMAGE=" + json.dumps(str(fixture / "owned.raw")),
                     "-DOWNED_IMAGE_BYTES=" + str(image_bytes)]
        if identity_inputs is not None:
            identity, flags = harness.owned_block_control_inputs(*identity_inputs)
            arguments.extend(flags)
            header = self.directory / (name + ".h")
            header.write_text("\n".join([
                "#include <sys/types.h>", "#include <stdint.h>",
                f'_Static_assert((uint32_t)(dev_t)INT32_C({identity["device"]}) == OWNED_BLOCK_DEV, "exact device bits");',
                f'_Static_assert((uint32_t)(dev_t)INT32_C({identity["rdev"]}) == OWNED_BLOCK_RDEV, "exact raw device bits");',
                f'_Static_assert(UINT64_C({identity["inode"]}) == OWNED_BLOCK_INO, "full inode bits");',
            ]) + "\n")
            arguments.extend(["-include", str(header)])
        output = self.directory / (name + ".o")
        arguments.extend([str(self.source), "-o", str(output)])
        environment = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "TMPDIR": str(self.directory)}
        result = subprocess.run(arguments, capture_output=True, env=environment, timeout=60)
        (self.directory / (name + ".stdout")).write_bytes(result.stdout)
        (self.directory / (name + ".stderr")).write_bytes(result.stderr)
        (self.directory / (name + ".command.json")).write_text(json.dumps({
            "arguments": arguments, "environment": environment, "exitCode": result.returncode,
            "binaryExecuted": False, "mediaOpened": False,
        }, indent=2) + "\n")
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace"))
        self.assertTrue(output.is_file())

    def test_actual_control_compiles_exact_identity_forms_and_boundaries(self):
        cases = [
            ("observed", 18446744072604765464, 1499, 16777253),
            ("signed-observed", -1104786152, 1499, 16777253),
            ("unsigned-observed", 3190181144, 1499, 16777253),
            ("zero", 0, 0, 0),
            ("signed-minimum", -2147483648, 18446744073709551615, -2147483648),
            ("signed-maximum", 2147483647, 9223372036854775808, 2147483647),
            ("unsigned-high-bit", 2147483648, 4294967296, 2147483648),
            ("unsigned-maximum", 4294967295, 18446744073709551615, 4294967295),
            ("extended-minimum", 18446744071562067968, 18446744073709551615, 18446744071562067968),
            ("extended-maximum", 18446744073709551615, 18446744073709551615, 18446744073709551615),
            ("mixed-forms", 18446744072604765464, 18446744073709551615, -2147483648),
        ]
        for name, device, inode, raw_device in cases:
            with self.subTest(name=name):
                self.compile_control(name, (device, inode, raw_device))

    def test_existing_regular_file_control_still_compiles(self):
        self.compile_control("regular-file")


if __name__ == "__main__":
    unittest.main()
