#!/usr/bin/env python3
"""Tests for scripts/android-upload-key.py. No real key is read.

    python3 scripts/tests/test_android_upload_key.py

What they hold it to:
  - the keystore comes out byte for byte, however its base64 was wrapped;
  - Java reads each password and the alias back exactly, whatever is in them
    (checked with the JDK's own reader, where this machine has one);
  - both files are this user's alone, and neither is ever overwritten;
  - a missing or damaged variable is named, and its value never shown.
"""

import base64
import importlib.util
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = os.path.dirname(os.path.abspath(__file__))
SPEC = importlib.util.spec_from_file_location("android_upload_key", os.path.join(HERE, "..", "android-upload-key.py"))
upload_key = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(upload_key)

READER = """
import java.io.*; import java.util.*;
public class Reader {
    public static void main(String[] args) throws Exception {
        Properties read = new Properties();
        try (InputStream in = new FileInputStream(args[0])) { read.load(in); }
        PrintStream out = new PrintStream(System.out, true, "UTF-8");
        for (String name : new String[] {"storeFile", "storePassword", "keyAlias", "keyPassword"})
            out.println(Base64.getEncoder().encodeToString(read.getProperty(name).getBytes("UTF-8")));
    }
}
"""


def java_works():
    # macOS has a `java` that only says there is none.
    return bool(shutil.which("java")) and subprocess.run(["java", "-version"], capture_output=True).returncode == 0


class UploadKeyTests(unittest.TestCase):
    KEYSTORE = bytes(range(256)) * 9

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def environment(self, **changes):
        return {"ISSA_UPLOAD_KEYSTORE_B64": base64.b64encode(self.KEYSTORE).decode(),
                "ISSA_UPLOAD_STORE_PASSWORD": "store-secret", "ISSA_UPLOAD_KEY_ALIAS": "upload",
                "ISSA_UPLOAD_KEY_PASSWORD": "key-secret", **changes}

    def test_the_keystore_comes_out_byte_for_byte(self):
        wrapped = base64.encodebytes(self.KEYSTORE).decode()
        for index, text in enumerate((wrapped, wrapped.replace("\n", " "), wrapped.replace("\n", ""))):
            folder = self.folder / str(index)
            folder.mkdir()
            upload_key.write(folder, self.environment(ISSA_UPLOAD_KEYSTORE_B64=text))
            self.assertEqual((folder / "upload.jks").read_bytes(), self.KEYSTORE)

    def test_both_files_are_this_users_alone_and_never_overwritten(self):
        upload_key.write(self.folder, self.environment())
        self.assertEqual(sorted(os.listdir(self.folder)), ["upload-key.properties", "upload.jks"])
        for name in os.listdir(self.folder):
            self.assertEqual(stat.S_IMODE((self.folder / name).stat().st_mode), 0o600, name)
        with self.assertRaises(FileExistsError):
            upload_key.write(self.folder, self.environment())

    def test_what_is_missing_or_damaged_is_named_and_no_value_is_shown(self):
        for name in upload_key.NAMES:
            with self.assertRaises(SystemExit) as raised:
                upload_key.write(self.folder, self.environment(**{name: ""}))
            self.assertIn(name, str(raised.exception.code))
            self.assertNotIn("secret", str(raised.exception.code))
        with self.assertRaises(SystemExit) as raised:
            upload_key.write(self.folder, self.environment(ISSA_UPLOAD_KEYSTORE_B64="not*base64"))
        self.assertIn("ISSA_UPLOAD_KEYSTORE_B64", str(raised.exception.code))
        self.assertNotIn("not*base64", str(raised.exception.code))
        self.assertEqual(os.listdir(self.folder), [])

    @unittest.skipUnless(java_works(), "no JDK on this machine")
    def test_java_reads_every_value_back_exactly(self):
        values = {"ISSA_UPLOAD_STORE_PASSWORD": " \\u0041=:#! back\\slash\\ ", "ISSA_UPLOAD_KEY_ALIAS": "=upload key",
                  "ISSA_UPLOAD_KEY_PASSWORD": "\tpäss wörd→😀'\"$`"}
        upload_key.write(self.folder, self.environment(**values))
        reader = self.folder / "Reader.java"
        reader.write_text(READER)
        answer = subprocess.run(["java", str(reader), str(self.folder / "upload-key.properties")],
                                capture_output=True, text=True, check=True).stdout.split()
        read = [base64.b64decode(line).decode() for line in answer]
        self.assertEqual(read, [str(self.folder / "upload.jks"), values["ISSA_UPLOAD_STORE_PASSWORD"],
                                values["ISSA_UPLOAD_KEY_ALIAS"], values["ISSA_UPLOAD_KEY_PASSWORD"]])


if __name__ == "__main__":
    unittest.main(verbosity=2)
