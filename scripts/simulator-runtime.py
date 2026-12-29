#!/usr/bin/env python3
"""Which simulator runtime a script should use.

    scripts/simulator-runtime.py com.apple.CoreSimulator.SimRuntime.iOS-27-0

Prints that runtime when this Mac has it. Where it does not, as on Xcode
Cloud, which has only the newest, prints the newest of the same system, and
says so on stderr. Fails when there is none.
"""
import json
import re
import subprocess
import sys

if len(sys.argv) != 2 or "SimRuntime." not in sys.argv[1]:
    sys.exit(__doc__)
wanted = sys.argv[1]
system = wanted.rsplit(".", 1)[1].split("-")[0]
listed = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "-j"]))["runtimes"]
found = {}
for runtime in listed:
    name = runtime["identifier"].rsplit(".", 1)[1]
    if runtime.get("isAvailable") and name.split("-")[0] == system:
        found[runtime["identifier"]] = [int(part) for part in re.findall(r"\d+", name)]
if not found:
    sys.exit(f"error: this Mac has no {system} simulator runtime")
if wanted not in found:
    newest = max(found, key=found.get)
    print(f"note: no {wanted} here, so {newest}", file=sys.stderr)
    wanted = newest
print(wanted)
