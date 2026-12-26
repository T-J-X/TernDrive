"""Non-destructive containment tests; these never attach an image or invoke diskutil."""
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import qualify_owned_images as harness


class ContainmentTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="macntfs-native-unit-")
        self.fixture = harness.OwnedImage(Path(self.temp.name), 1024 * 1024)
        self.fixture.whole = "/dev/disk999"
        self.fixture.registry_id = 123

    def tearDown(self):
        if self.fixture.fd is not None:
            os.close(self.fixture.fd)
        self.temp.cleanup()

    def test_replaced_inode_is_refused(self):
        self.fixture.path.rename(self.fixture.path.with_suffix(".original"))
        self.fixture.path.write_bytes(b"replacement")
        with self.assertRaisesRegex(harness.Refusal, "inode"):
            self.fixture.check_file()

    def test_symlink_is_refused(self):
        self.fixture.path.rename(self.fixture.path.with_suffix(".original"))
        self.fixture.path.symlink_to(self.fixture.path.with_suffix(".original"))
        with self.assertRaisesRegex(harness.Refusal, "inode"):
            self.fixture.check_file()

    def test_unowned_image_mapping_is_refused(self):
        with patch.object(harness, "invoke", return_value={"images": [{"image-path": "/unrelated.img"}]}):
            with self.assertRaisesRegex(harness.Refusal, "uniquely"):
                self.fixture.association()

    def test_reused_bsd_name_with_new_registry_id_is_refused(self):
        entry = {"system-entities": [{"dev-entry": self.fixture.whole}]}
        records = {"disk999": {"IORegistryEntryID": 124, "Whole": True, "Size": self.fixture.size}}
        with patch.object(self.fixture, "association", return_value=entry), patch.object(harness, "media_records", return_value=records):
            with self.assertRaisesRegex(harness.Refusal, "generation"):
                self.fixture.revalidate(self.fixture.whole)

    def test_physical_target_is_refused_even_with_matching_locator(self):
        entry = {"system-entities": [{"dev-entry": self.fixture.whole}]}
        records = {"disk999": {"IORegistryEntryID": 123, "Whole": True, "Size": self.fixture.size}}
        info = {"VirtualOrPhysical": "Physical", "BusProtocol": "USB", "TotalSize": self.fixture.size}
        with patch.object(self.fixture, "association", return_value=entry), patch.object(harness, "media_records", return_value=records), patch.object(harness, "disk_info", return_value=info):
            with self.assertRaisesRegex(harness.Refusal, "virtual"):
                self.fixture.revalidate(self.fixture.whole)

    def test_destructive_command_is_refused_even_if_identity_looks_valid(self):
        with patch.object(self.fixture, "revalidate", return_value=None), patch.object(harness, "invoke") as invocation:
            with self.assertRaises(harness.Refusal):
                self.fixture.command("eraseDisk", ["ExFAT", "TEST", "GPT"], self.fixture.whole, destructive=True)
            invocation.assert_not_called()
            self.assertEqual(self.fixture.commits, [])

    def test_mutating_verb_cannot_bypass_refusal_by_omitting_destructive_flag(self):
        with patch.object(self.fixture, "revalidate", return_value=None), patch.object(harness, "invoke") as invocation:
            with self.assertRaises(harness.Refusal):
                self.fixture.command("eraseVolume", ["ExFAT", "TEST"], self.fixture.whole)
            invocation.assert_not_called()

    def test_lost_identity_refuses_cleanup_eject(self):
        with patch.object(self.fixture, "revalidate", side_effect=harness.Refusal("lost")), patch.object(harness, "invoke") as invocation:
            with self.assertRaises(harness.Refusal):
                self.fixture.finish()
            invocation.assert_not_called()
            self.assertTrue(self.fixture.path.exists())


if __name__ == "__main__":
    unittest.main()
