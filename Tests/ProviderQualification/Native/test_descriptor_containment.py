"""Pure owned-file fixture tests. No attach, device opens, mounts, or formatters."""
import os
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch
import uuid
import zlib

import qualify_descriptor_partitions as harness
import qualify_owned_images as base


class DescriptorContainmentTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="macntfs-descriptor-unit-")
        self.fixture = base.OwnedImage(Path(self.directory.name), harness.SIZE)

    def tearDown(self):
        if self.fixture.fd is not None:
            os.close(self.fixture.fd)
        self.directory.cleanup()

    def test_fixed_two_partition_map_has_valid_both_header_and_table_crcs(self):
        harness.create_gpt(self.fixture, harness.BASIC)
        for lba in [1, harness.SIZE // 512 - 1]:
            header = bytearray(os.pread(self.fixture.fd, 92, lba * 512))
            stored = struct.unpack_from("<I", header, 16)[0]
            struct.pack_into("<I", header, 16, 0)
            self.assertEqual(stored, zlib.crc32(header))
            table_lba = struct.unpack_from("<Q", header, 72)[0]
            table = os.pread(self.fixture.fd, 16384, table_lba * 512)
            self.assertEqual(struct.unpack_from("<I", header, 88)[0], zlib.crc32(table))
            for index, start, size in [(0, harness.TARGET_START, harness.TARGET_SIZE),
                                       (1, harness.SIBLING_START, harness.SIBLING_SIZE)]:
                entry = table[index * 128:(index + 1) * 128]
                self.assertEqual(entry[:16], uuid.UUID(harness.BASIC).bytes_le)
                self.assertEqual(struct.unpack_from("<QQ", entry, 32), (start // 512, (start + size) // 512 - 1))
            self.assertEqual(table[256:], bytes(16384 - 256))

    def test_attached_fixture_cannot_receive_offline_gpt_writes(self):
        self.fixture.whole = "/dev/disk999"
        with self.assertRaises(base.Refusal):
            harness.create_gpt(self.fixture, harness.BASIC)
        self.assertEqual(os.pread(self.fixture.fd, 512, 0), bytes(512))

    def test_unrecognized_partition_type_is_refused(self):
        with self.assertRaises(base.Refusal):
            harness.create_gpt(self.fixture, str(uuid.uuid4()))

    def test_stop_before_commit_creates_no_marker_and_launches_no_formatter(self):
        lease = harness.PartitionLease.__new__(harness.PartitionLease)
        lease.fixture = self.fixture
        with patch.object(lease, "revalidate"), patch.object(os, "posix_spawn") as spawn:
            with patch.object(base, "STOP_REQUESTED", True):
                with self.assertRaisesRegex(base.Refusal, "before format commitment"):
                    lease.format("FAT32")
            spawn.assert_not_called()
        self.assertEqual(list(Path(self.directory.name).glob("*.committed.json")), [])

    def test_preservation_covers_entire_sibling_and_both_maps_excludes_only_target(self):
        before = harness.preservation(self.fixture.fd)
        os.pwrite(self.fixture.fd, b"target", harness.TARGET_START + 32768)
        self.assertEqual(before, harness.preservation(self.fixture.fd))
        os.pwrite(self.fixture.fd, b"changed", harness.SIBLING_START + harness.SIBLING_SIZE - 512)
        changed = harness.preservation(self.fixture.fd)
        self.assertNotEqual(before["entireSibling"], changed["entireSibling"])
        self.assertNotEqual(before["allBytesAfterTarget"], changed["allBytesAfterTarget"])
        os.pwrite(self.fixture.fd, b"changed", harness.SIZE - 512)
        self.assertNotEqual(changed["backupGPT"], harness.preservation(self.fixture.fd)["backupGPT"])


if __name__ == "__main__":
    unittest.main()
