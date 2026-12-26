"""Pure negative checks for the owned-image native mount handoff boundary."""

import os
from pathlib import Path
import stat
import subprocess
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import qualify_native_pin_handoff as harness


class PinContainmentTests(unittest.TestCase):
    def pins(self):
        pins = harness.ReadPins.__new__(harness.ReadPins)
        pins.fixture = SimpleNamespace(whole="/dev/disk42", revalidate=lambda _: None)
        pins.target = "/dev/disk42s1"
        pins.registry_id = 43
        pins.whole_fd, pins.target_fd = 4, 5
        pins.identities = {"whole": [1, 2, 3], "target": [1, 4, 5]}
        return pins

    def checked(self, pins, *, registry=43, flags=os.O_RDONLY, target_inode=4):
        record = {"IORegistryEntryID": registry, "Whole": False,
                  "Base": harness.format_fixture.TARGET_START,
                  "Size": harness.format_fixture.TARGET_SIZE}
        info = {"ParentWholeDisk": "disk42", "DeviceBlockSize": 512}

        def named(path, **_):
            return SimpleNamespace(st_mode=stat.S_IFCHR if path == "/dev/rdisk42" else stat.S_IFBLK,
                                   st_dev=1, st_ino=2 if path == "/dev/rdisk42" else target_inode,
                                   st_rdev=3 if path == "/dev/rdisk42" else 5)

        with patch.object(harness.base, "media_records", return_value={"disk42s1": record}), \
             patch.object(harness.base, "disk_info", return_value=info), \
             patch.object(harness.os, "stat", side_effect=named), \
             patch.object(harness, "descriptor_identity", side_effect=lambda fd: [1, 2, 3] if fd == 4 else [1, 4, 5]), \
             patch.object(harness.fcntl, "fcntl", return_value=flags):
            pins.revalidate()

    def test_replacement_registry_is_refused(self):
        with self.assertRaises(harness.base.Refusal):
            self.checked(self.pins(), registry=99)

    def test_replacement_device_node_is_refused(self):
        with self.assertRaises(harness.base.Refusal):
            self.checked(self.pins(), target_inode=999)

    def test_write_capable_mount_pin_is_refused(self):
        with self.assertRaises(harness.base.Refusal):
            self.checked(self.pins(), flags=os.O_RDWR)

    def test_unknown_da_operation_never_reaches_native_boundary(self):
        boundary = harness.OwnedDiskArbitration.__new__(harness.OwnedDiskArbitration)
        with self.assertRaises(harness.base.Refusal):
            boundary.request("eraseDisk")

    def test_closed_stdout_cannot_end_pending_callback_wait(self):
        for error in [BrokenPipeError("closed pipe"), ValueError("closed stream")]:
            with self.subTest(error=type(error).__name__):
                event = {"operation": "mount_rw", "callbackReceived": False}
                pumps = []

                def pump():
                    pumps.append(True)
                    if len(pumps) == 2:
                        event["callbackReceived"] = True

                with patch.object(harness.time, "monotonic", return_value=31), \
                     patch("builtins.print", side_effect=error):
                    harness.wait_for_callback(event, pump, 0)
                self.assertTrue(event["callbackReceived"])
                self.assertEqual(len(pumps), 2)
                self.assertIn("noticeError", event)

    def test_run_loop_error_cannot_end_pending_callback_wait(self):
        event = {"operation": "mount_rw", "callbackReceived": False}
        pumps = []

        def pump():
            pumps.append(True)
            if len(pumps) == 1:
                raise OSError("transient run loop failure")
            event["callbackReceived"] = True

        with patch.object(harness.time, "monotonic", return_value=0), \
             patch.object(harness.time, "sleep"):
            harness.wait_for_callback(event, pump, 0)
        self.assertTrue(event["callbackReceived"])
        self.assertEqual(len(pumps), 2)
        self.assertIn("runLoopError", event)

    def test_no_opt_in_and_arbitrary_target_are_refused_before_fixture_creation(self):
        path = Path(harness.__file__).resolve()
        for arguments in [[], ["--run-owned-images", "/dev/disk42"]]:
            result = subprocess.run([os.sys.executable, str(path), *arguments],
                                    capture_output=True, check=False)
            self.assertEqual(result.returncode, 2)
            self.assertNotIn(b"Qualifying native pin handoff", result.stdout)


if __name__ == "__main__":
    unittest.main()
