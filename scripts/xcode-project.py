#!/usr/bin/env python3
"""Keeps the committed IssaReader.xcodeproj the same wherever it is generated.

    scripts/xcode-project.py tidy     # XcodeGen runs this after every generation
    scripts/xcode-project.py check    # is the committed project up to date?

The project is generated from project.yml and committed, so that a clone opens
in Xcode and Xcode Cloud finds it there. Left alone, XcodeGen writes a
different file each time: it gives the objects for Signing.xcconfig random
identifiers, and names the package's folder after whatever this checkout is
called. `tidy` gives both fixed values, and nothing else changes.

It also copies the root Package.resolved into the project. Xcode reads only
the project's own copy and `swift test` only the root one, so two files kept
by hand drift: the apps went on linking GRDB 7.11.1 after the tests had moved
to 7.12.1.

`check` regenerates the project and exits 1 if the result is not what is
committed, leaving the new one in place to commit.
"""

import hashlib
import os
import re
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROJECT = "IssaReader.xcodeproj"
PINS = "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
# What the checkout's folder is called in the project, whatever it is on disk.
FOLDER = "issa-reader"

SECTION = re.compile(r"(/\* Begin (\w+) section \*/\n)(.*?)(/\* End \2 section \*/\n)", re.S)
# One object: `<id> /* <name> */ = {…};`, on one line or closed on its own.
ENTRY = re.compile(r'^\t\t(\S+) /\* (.*?) \*/ = \{(?:.*\};|\n(?:.*\n)*?\t\t\};)\n', re.M)


def tidied(text, folder):
    """The project file with fixed identifiers and folder name."""
    renamed = {}

    def settle(section):
        kept, moved = section.group(3), []
        for entry in ENTRY.finditer(section.group(3)):
            old, name = entry.group(1), entry.group(2)
            package = "path = .; sourceTree = SOURCE_ROOT;" in entry.group(0)
            if not (old.startswith('"TEMP_') or package):
                continue
            fixed = FOLDER if name == folder else name
            new = hashlib.md5(f"{section.group(2)} {fixed}".encode()).hexdigest()[:24].upper()
            if new in [taken for taken, _ in renamed.values()]:
                raise ValueError(f"two {section.group(2)} objects are both called {fixed}")
            renamed[old] = (new, fixed)
            body = entry.group(0)
            if name == folder:
                body = re.sub(r'\b(name|path) = "?%s"?;' % re.escape(folder), rf'\1 = "{FOLDER}";', body)
            moved.append((new, body))
            kept = kept.replace(entry.group(0), "")
        # Objects are in order of identifier, and these have just changed
        # theirs: last, in an order of their own, is the same every time.
        return section.group(1) + kept + "".join(body for _, body in sorted(moved)) + section.group(4)

    text = SECTION.sub(settle, text)
    for old, (new, name) in renamed.items():
        text = re.sub(re.escape(old) + r" /\* .*? \*/", f"{new} /* {name} */", text)
        text = text.replace(old, new)
    if "TEMP_" in text:
        raise ValueError("a random identifier is still in the project")
    return text


def tidy(root):
    path = os.path.join(root, PROJECT, "project.pbxproj")
    with open(path, encoding="utf-8") as file:
        before = file.read()
    after = tidied(before, os.path.basename(root))
    if after != before:
        with open(path, "w", encoding="utf-8") as file:
            file.write(after)
    pins = os.path.join(root, PROJECT, PINS)
    os.makedirs(os.path.dirname(pins), exist_ok=True)
    shutil.copyfile(os.path.join(root, "Package.resolved"), pins)


def check(root):
    if not shutil.which("xcodegen"):
        print("error: xcodegen not found: brew install xcodegen", file=sys.stderr)
        return 1
    subprocess.run(["xcodegen", "generate", "--quiet"], cwd=root, check=True, stdout=subprocess.DEVNULL)
    changed = subprocess.run(["git", "status", "--porcelain", "--", PROJECT], cwd=root, check=True,
                             capture_output=True, text=True).stdout
    if changed:
        print(f"error: the committed {PROJECT} is out of date. It has been regenerated;\n"
              f"       commit it with the change that caused this:\n{changed}", end="", file=sys.stderr)
        return 1
    print(f"{PROJECT} is up to date")
    return 0


def main(arguments):
    if arguments == ["tidy"]:
        tidy(ROOT)
        return 0
    if arguments == ["check"]:
        return check(ROOT)
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
