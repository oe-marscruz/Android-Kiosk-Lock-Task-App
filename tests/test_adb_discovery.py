import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import bundle_resources as resources
import provisioning


class AdbDiscoveryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="adb discovery ")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.bundled = self.root / "platform-tools" / resources.adb_filename()
        self.bundled.parent.mkdir()
        self.bundled.write_bytes(b"bundled-adb")
        self.path_adb = self.root / "path-tools" / resources.adb_filename()
        self.path_adb.parent.mkdir()
        self.path_adb.write_bytes(b"path-adb")

    def test_source_prefers_repo_platform_tools(self):
        with patch.object(sys, "frozen", False, create=True), \
                patch.object(resources, "resource_paths", return_value=(str(self.root), str(self.bundled), "")), \
                patch.dict(os.environ, {"KIOSK_ADB": ""}, clear=False), \
                patch.object(resources.shutil, "which", return_value=str(self.path_adb)):
            self.assertEqual(resources.find_adb(), str(self.bundled.resolve()))

    def test_source_falls_back_to_path_when_platform_tools_missing(self):
        self.bundled.unlink()
        with patch.object(sys, "frozen", False, create=True), \
                patch.object(resources, "resource_paths", return_value=(str(self.root), str(self.bundled), "")), \
                patch.dict(os.environ, {"KIOSK_ADB": "", "ANDROID_HOME": "", "ANDROID_SDK_ROOT": "", "KIOSK_ANDROID_SDK": ""}, clear=False), \
                patch.object(resources.shutil, "which", return_value=str(self.path_adb)):
            self.assertEqual(resources.find_adb(), str(self.path_adb.resolve()))

    def test_kiosk_adb_overrides_other_locations(self):
        override = self.root / "custom-adb"
        override.write_bytes(b"custom")
        with patch.object(sys, "frozen", False, create=True), \
                patch.object(resources, "resource_paths", return_value=(str(self.root), str(self.bundled), "")), \
                patch.dict(os.environ, {"KIOSK_ADB": str(override)}, clear=False):
            self.assertEqual(resources.find_adb(), str(override.resolve()))

    def test_frozen_app_keeps_bundled_adb_only(self):
        with patch.object(sys, "frozen", True, create=True), \
                patch.object(resources, "resource_paths", return_value=(str(self.root), str(self.bundled), "bundled.apk")), \
                patch.dict(os.environ, {"KIOSK_ADB": str(self.path_adb)}, clear=False), \
                patch.object(resources.shutil, "which", return_value=str(self.path_adb)):
            self.assertEqual(resources.find_adb(), str(self.bundled))

    def test_cli_default_adb_uses_discovery(self):
        with patch.object(provisioning, "_default_adb", return_value=str(self.path_adb)):
            parser_default = provisioning._default_adb()
        self.assertEqual(parser_default, str(self.path_adb))
        self.assertTrue(callable(provisioning._default_adb))


if __name__ == "__main__":
    unittest.main()
