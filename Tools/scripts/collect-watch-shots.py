#!/usr/bin/env python3
"""Renames a Watch UI run's exported screenshots into one folder for its size.

`xcresulttool export attachments` writes opaque filenames plus a manifest that
carries the name each test gave its picture. The Watch app's own screens are
named `watch__<screen>`, and the player's by their fixture scene
(`player.nowPlaying`); both are kept, under the screen's name alone.

The manifest does not give the name back as it was given. XCTest appends
`_<index>_<UUID>` and then an extension, and it takes whatever follows the
name's last full stop to be the extension already: `player.live.openedPaused`
comes back as `player.live_0_<UUID>.openedPaused`, for a file that is a PNG.
So the name is put back together from the two halves, and what says a file
is a picture is the file the exporter wrote.
"""
import json
import re
import shutil
import sys
from pathlib import Path


def main(source: Path, destination: Path) -> int:
    manifest = source / "manifest.json"
    if not manifest.exists():
        print(f"no manifest in {source}", file=sys.stderr)
        return 1

    destination.mkdir(parents=True, exist_ok=True)
    kept = 0
    for entry in json.loads(manifest.read_text()):
        for attachment in entry.get("attachments", []):
            name = attachment.get("suggestedHumanReadableName") or ""
            exported = attachment.get("exportedFileName") or ""
            if not exported.endswith(".png"):
                continue
            mangled = re.fullmatch(r"(.+)_\d+_[0-9A-Fa-f-]{36}(\.[^.]*)?", name)
            if not mangled:
                continue
            tail = mangled.group(2) or ""
            screen = mangled.group(1) + ("" if tail == ".png" else tail)
            if screen.startswith("watch__"):
                screen = screen[len("watch__"):]
            screen += ".png"
            source_file = source / exported
            if not source_file.exists():
                continue
            shutil.copyfile(source_file, destination / screen)
            kept += 1
    print(f"  {kept} screenshots -> {destination}")
    # A run that photographed nothing has checked no screen by eye.
    return 0 if kept else 1


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print("usage: collect-watch-shots.py <attachments-dir> <out-dir>", file=sys.stderr)
        raise SystemExit(2)
    raise SystemExit(main(Path(sys.argv[1]), Path(sys.argv[2])))
