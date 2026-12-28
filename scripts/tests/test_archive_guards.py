#!/usr/bin/env python3
"""Tests for scripts/archive-guards.sh and Xcode Cloud's call of it.

    python3 scripts/tests/test_archive_guards.py

Needs a Mac (PlistBuddy, strings) and builds nothing: each archive is a folder
of small files, laid out as Xcode lays one out. What they hold it to:
  - an archive as it should be passes, on each platform;
  - each thing the guards look for fails it, by name, wherever in the archive
    it is: the iPhone app, its extensions, the Watch app and the Watch's own;
  - ci_post_xcodebuild.sh checks archives and nothing else, and fails the build
    when the guards do.
"""

import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GUARDS = ROOT / "scripts/archive-guards.sh"
HOOK = ROOT / "ci_scripts/ci_post_xcodebuild.sh"
PACKS = {"BAAppGroupID": "group.example", "BAHasManagedAssetPacks": True, "BAUsesAppleHosting": True}
DOWNLOADER = {"EXAppExtensionAttributes": {
    "EXExtensionPointIdentifier": "com.apple.background-asset-downloader-extension"}}


@unittest.skipUnless(os.path.exists("/usr/libexec/PlistBuddy"), "needs a Mac")
class Archives(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.archive = Path(folder.name) / "Issa Reader 1.xcarchive"
        self.apps = self.archive / "Products/Applications"

    def bundle(self, path, plist=(), mac=False, binary=b"\0\1 nothing to see \0"):
        inside = self.apps / path / "Contents" if mac else self.apps / path
        executable = inside / "MacOS/Program" if mac else inside / "Program"
        executable.parent.mkdir(parents=True, exist_ok=True)
        executable.write_bytes(binary)
        (inside / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Program", **dict(plist)}))
        return executable

    def ios(self):
        self.app = self.bundle("App.app", PACKS)
        self.widgets = self.bundle("App.app/PlugIns/Widgets.appex")
        self.downloader = self.bundle("App.app/Extensions/Downloader.appex", {**DOWNLOADER, "MinimumOSVersion": "26.0"})
        self.watch = self.bundle("App.app/Watch/Watch.app")
        self.watch_widgets = self.bundle("App.app/Watch/Watch.app/PlugIns/WatchWidgets.appex")

    def macos(self):
        self.app = self.bundle("App.app", PACKS, mac=True)
        self.downloader = self.bundle("App.app/Contents/Extensions/Downloader.appex",
                                      {**DOWNLOADER, "LSMinimumSystemVersion": "26.0"}, mac=True)

    def tvos(self):
        self.app = self.bundle("App.app")

    def guards(self, platform):
        run = subprocess.run([GUARDS, platform, self.archive], capture_output=True, text=True)
        return run.returncode, run.stdout + run.stderr

    def refused(self, platform, why):
        status, said = self.guards(platform)
        self.assertEqual(status, 1, said)
        self.assertRegex(said, "ERROR: .*" + why)

    def test_good_archives_pass(self):
        for platform, count in (("ios", "5 binaries"), ("macos", "2 binaries"), ("tvos", "1 binary")):
            with self.subTest(platform):
                shutil.rmtree(self.archive, ignore_errors=True)
                getattr(self, platform)()
                status, said = self.guards(platform)
                self.assertEqual(status, 0, said)
                self.assertIn(f"{count} clean", said)

    def test_the_fixture_is_found_in_every_binary(self):
        for name in ("app", "widgets", "downloader", "watch", "watch_widgets"):
            with self.subTest(name):
                shutil.rmtree(self.archive, ignore_errors=True)
                self.ios()
                getattr(self, name).write_bytes(b"\0" * 9000 + b"IssaUITestFixture\0" + b"\0" * 90000)
                self.refused("ios", "fixture leaked")

    def test_a_private_api_is_found(self):
        self.macos()
        self.app.write_bytes(b"\0\0_newCurlFilter\0\0")
        self.refused("macos", "private API _newCurlFilter")

    def test_a_missing_binary_is_not_passed_over(self):
        self.ios()
        self.widgets.unlink()
        self.refused("ios", "could not read the executable")

    def test_an_archive_with_no_app(self):
        self.apps.mkdir(parents=True)
        self.refused("tvos", "no binary to read")
        shutil.rmtree(self.archive)
        self.refused("tvos", "no archive at")

    def test_an_iphone_app_without_its_watch_app(self):
        self.ios()
        shutil.rmtree(self.apps / "App.app/Watch")
        self.refused("ios", "0 Watch app")

    def test_asset_packs(self):
        self.ios()
        shutil.rmtree(self.apps / "App.app/Extensions")
        self.refused("ios", "found 0 asset downloader")
        self.bundle("App.app/Extensions/Downloader.appex", {**DOWNLOADER, "MinimumOSVersion": "27.0"})
        self.refused("ios", "minimum system is '27.0'")
        self.macos()
        self.bundle("App.app", {**PACKS, "BAUsesAppleHosting": False}, mac=True)
        self.refused("macos", "lacks BAUsesAppleHosting")

    def hook(self, **variables):
        # As Xcode Cloud calls it: from its own folder, with its variables.
        environment = {"PATH": os.environ["PATH"], "CI_XCODEBUILD_ACTION": "archive", "CI_XCODEBUILD_EXIT_CODE": "0",
                       "CI_ARCHIVE_PATH": str(self.archive), **variables}
        run = subprocess.run(["./" + HOOK.name], cwd=HOOK.parent, env=environment, capture_output=True, text=True)
        return run.returncode, run.stdout + run.stderr

    def test_xcode_cloud(self):
        self.ios()
        status, said = self.hook(CI_PRODUCT_PLATFORM="iOS")
        self.assertEqual(status, 0, said)
        self.assertIn("5 binaries clean", said)
        self.app.write_bytes(b"IssaUITestFixture")
        self.assertEqual(self.hook(CI_PRODUCT_PLATFORM="iOS")[0], 1)
        self.assertEqual(self.hook(CI_PRODUCT_PLATFORM="watchOS")[0], 1)
        self.assertEqual(self.hook(CI_PRODUCT_PLATFORM="iOS", CI_ARCHIVE_PATH="")[0], 1)
        # Not an archive, or not one that was made: nothing to check.
        self.assertEqual(self.hook(CI_PRODUCT_PLATFORM="iOS", CI_XCODEBUILD_ACTION="build-for-testing")[0], 0)
        self.assertEqual(self.hook(CI_PRODUCT_PLATFORM="iOS", CI_XCODEBUILD_EXIT_CODE="65")[0], 0)


if __name__ == "__main__":
    unittest.main()
