#!/usr/bin/env python3
"""Tests for scripts/xcode-project.py. Needs no Xcode and no XcodeGen.

    python3 scripts/tests/test_xcode_project.py

What they hold it to:
  - two generations, in folders of different names, come out the same;
  - only the random identifiers and the folder's name change, even when
    something else in the project has the folder's name;
  - the project gets the root Package.resolved, byte for byte;
  - `check` passes on a committed project that is up to date, and fails, naming
    the file, on one that is not.
"""

import contextlib
import importlib.util
import io
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
SPEC = importlib.util.spec_from_file_location("xcode_project", os.path.join(HERE, "..", "xcode-project.py"))
xcode_project = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(xcode_project)


def generated(folder, package, file, group):
    """What XcodeGen writes: the package's entry sorts by its identifier."""
    quoted = f'"{folder}"' if "-" in folder else folder
    entries = sorted([
        f'\t\t{package} /* {folder} */ = {{isa = PBXFileReference; lastKnownFileType = folder; name = {quoted}; path = .; sourceTree = SOURCE_ROOT; }};\n',
        '\t\t5AAAAAAAAAAAAAAAAAAAAAAA /* App.swift */ = {isa = PBXFileReference; path = App.swift; sourceTree = "<group>"; };\n',
    ])
    return f"""// !$*UTF8*$!
{{
\tobjects = {{

/* Begin PBXFileReference section */
{"".join(entries)}\t\t"TEMP_{file}" /* Signing.xcconfig */ = {{isa = PBXFileReference; path = Signing.xcconfig; sourceTree = "<group>"; }};
/* End PBXFileReference section */

/* Begin PBXGroup section */
\t\t6BBBBBBBBBBBBBBBBBBBBBBB /* checkout */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{package} /* {folder} */,
\t\t\t);
\t\t\tpath = checkout;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t"TEMP_{group}" /* {folder} */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t"TEMP_{file}" /* Signing.xcconfig */,
\t\t\t);
\t\t\tpath = {quoted};
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin XCBuildConfiguration section */
\t\t7CCCCCCCCCCCCCCCCCCCCCCC /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = "TEMP_{file}" /* Signing.xcconfig */;
\t\t}};
/* End XCBuildConfiguration section */
\t}};
}}
"""


ONE = generated("issa-reader", "9" * 24, "1B-2C", "3D-4E")
TWO = generated("checkout", "1" * 24, "5F-6A", "7B-8C")


class Tidied(unittest.TestCase):
    def test_same_file_from_any_folder(self):
        one = xcode_project.tidied(ONE, "issa-reader")
        self.assertEqual(one, xcode_project.tidied(TWO, "checkout"))
        self.assertNotIn("TEMP_", one)

    def test_every_reference_follows_its_object(self):
        text = xcode_project.tidied(TWO, "checkout")
        signing = text.split(" /* Signing.xcconfig */ = ")[0].split()[-1]
        self.assertRegex(signing, r"^[0-9A-F]{24}$")
        self.assertIn(f"baseConfigurationReference = {signing} /* Signing.xcconfig */;", text)
        self.assertEqual(text.count(signing), 3)
        self.assertNotIn("1" * 24, text)

    def test_a_group_with_the_folders_name_is_left_alone(self):
        text = xcode_project.tidied(TWO, "checkout")
        self.assertIn("6BBBBBBBBBBBBBBBBBBBBBBB /* checkout */ = {", text)
        self.assertIn("path = checkout;", text)

    def test_twice_is_the_same_as_once(self):
        once = xcode_project.tidied(ONE, "issa-reader")
        self.assertEqual(once, xcode_project.tidied(once, "issa-reader"))

    def test_two_objects_it_cannot_tell_apart_are_refused(self):
        line = '\t\t"TEMP_9Z" /* Signing.xcconfig */ = {isa = PBXFileReference; path = Other/Signing.xcconfig; };\n'
        with self.assertRaises(ValueError):
            xcode_project.tidied(ONE.replace("/* End PBXFileReference", line + "/* End PBXFileReference"), "issa-reader")


class Files(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name) / "checkout"
        (self.root / "IssaReader.xcodeproj").mkdir(parents=True)
        self.project = self.root / "IssaReader.xcodeproj/project.pbxproj"
        self.project.write_text(TWO)
        (self.root / "Package.resolved").write_text('{"pins": ["7.12.1"]}')

    def test_tidy_writes_the_project_and_its_pins(self):
        pins = self.root / "IssaReader.xcodeproj" / xcode_project.PINS
        pins.parent.mkdir(parents=True)
        pins.write_text('{"pins": ["7.11.1"]}')
        xcode_project.tidy(str(self.root))
        self.assertEqual(self.project.read_text(), xcode_project.tidied(ONE, "issa-reader"))
        self.assertEqual(pins.read_bytes(), (self.root / "Package.resolved").read_bytes())

    def check(self, generates):
        """`check`, with a stand-in for XcodeGen that writes `generates`."""
        tools = self.root.parent / "tools"
        tools.mkdir(exist_ok=True)
        (tools / "project").write_text(generates)
        (tools / "xcodegen").write_text(f'#!/bin/sh\ncp "{tools}/project" "{self.project}"\n')
        (tools / "xcodegen").chmod(0o755)
        said = io.StringIO()
        with mock.patch.dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}"), \
                contextlib.redirect_stdout(said), contextlib.redirect_stderr(said):
            return xcode_project.check(str(self.root)), said.getvalue()

    def test_check(self):
        git = ["git", "-C", str(self.root), "-c", "user.name=t", "-c", "user.email=t@example.com",
               "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
        for command in (["init", "-q"], ["add", "."], ["commit", "-qm", "all"]):
            subprocess.run(git + command, check=True)
        status, said = self.check(TWO)
        self.assertEqual((status, said), (0, "IssaReader.xcodeproj is up to date\n"))
        status, said = self.check(TWO.replace("App.swift", "New.swift"))
        self.assertEqual(status, 1)
        self.assertIn("IssaReader.xcodeproj/project.pbxproj", said)
        self.assertIn("New.swift", self.project.read_text())


if __name__ == "__main__":
    unittest.main()
