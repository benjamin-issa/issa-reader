#!/usr/bin/env python3
"""Writes the Android upload key's two files from environment variables.

For a machine with no home directory of its own to keep them in: a Claude
cloud session, where the key is four variables of the environment
(docs/RELEASE.md, "From a Claude cloud session"):

    ISSA_UPLOAD_KEYSTORE_B64      the keystore file, in base64
    ISSA_UPLOAD_STORE_PASSWORD    its password
    ISSA_UPLOAD_KEY_ALIAS         the key's alias in it
    ISSA_UPLOAD_KEY_PASSWORD      the key's own password

    scripts/android-upload-key.py <folder>

`scripts/android-release.sh` calls it with a folder it makes for the build and
deletes afterwards. The folder gets `upload.jks` and `upload-key.properties`,
the file Android/app/build.gradle.kts reads, each readable by this user alone.
No value is ever printed.
"""

import base64
import binascii
import os
import sys

NAMES = ("ISSA_UPLOAD_KEYSTORE_B64", "ISSA_UPLOAD_STORE_PASSWORD",
         "ISSA_UPLOAD_KEY_ALIAS", "ISSA_UPLOAD_KEY_PASSWORD")


def escaped(value):
    """`value` as java.util.Properties reads it back: a password may hold a
    backslash, a leading space or a letter outside Latin-1, and each would be
    read as something else if it were written plainly."""
    out = []
    for index, character in enumerate(value):
        if character == "\\":
            out.append("\\\\")
        elif character == " " and index == 0:
            out.append("\\ ")
        elif " " <= character <= "~":
            out.append(character)
        else:
            units = character.encode("utf-16-be")
            out.extend("\\u%04x" % int.from_bytes(units[at:at + 2], "big") for at in range(0, len(units), 2))
    return "".join(out)


def private_file(path, data):
    """A new file nobody else can read, from the moment it exists."""
    with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as file:
        file.write(data)


def write(folder, environ):
    missing = [name for name in NAMES if not environ.get(name)]
    if missing:
        sys.exit(f"error: the upload key is incomplete: {', '.join(missing)} not set. See docs/RELEASE.md.")
    try:
        # Spaces and line breaks are what `base64` and a paste may add.
        keystore = base64.b64decode("".join(environ["ISSA_UPLOAD_KEYSTORE_B64"].split()), validate=True)
    except binascii.Error:
        sys.exit("error: ISSA_UPLOAD_KEYSTORE_B64 is not base64. See docs/RELEASE.md.")
    store = os.path.join(os.path.abspath(folder), "upload.jks")
    private_file(store, keystore)
    settings = {"storeFile": store, "storePassword": environ["ISSA_UPLOAD_STORE_PASSWORD"],
                "keyAlias": environ["ISSA_UPLOAD_KEY_ALIAS"], "keyPassword": environ["ISSA_UPLOAD_KEY_PASSWORD"]}
    private_file(os.path.join(folder, "upload-key.properties"),
                 "".join(f"{name}={escaped(value)}\n" for name, value in settings.items()).encode("ascii"))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: scripts/android-upload-key.py <folder>")
    write(sys.argv[1], os.environ)
