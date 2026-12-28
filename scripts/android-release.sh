#!/usr/bin/env bash
#
# Build the Android app's release bundle for Google Play.
#
#   scripts/android-release.sh                 # raise the build number, then build
#   scripts/android-release.sh --build 18      # build this number, no raise
#   scripts/android-release.sh --guard-self-test   # prove the bundle's guards fire; build nothing
#   scripts/android-release.sh --check-bundle FILE.aab   # the start-up guard, on a bundle already built
#
# The signed bundle, its R8 mapping and a note of what was built land in
# .build/android-release/. Uploading is scripts/android-play.py's, as a draft
# release the Play Console then sends for review. See docs/RELEASE.md,
# "Android".
#
# The bundle carries Ask's optional search model as an on-demand asset pack,
# ask_search_model. The model's file is not in the repository:
# scripts/android-fetch-ask-model.sh fetches it from this project's GitHub
# Release if this machine does not have it, checks it against
# Models/embeddinggemma-2-litertlm/MANIFEST.tsv and stages it before the
# build, and the bundle that was built is then read back: without that one
# file in the pack, at its pinned size and SHA-256, nothing is produced.
#
# The version name is the Apple apps' MARKETING_VERSION, read from project.yml
# by the build itself, unless Android/version.properties names an Android-only
# release with versionName; the build number is in that same file.

set -euo pipefail
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$PWD"

usage() { sed -n '5,8p' "$SELF" | sed 's/^# \{0,1\}//' >&2; exit 2; }

BUILD=""
GUARD_SELF_TEST_ONLY=""
CHECK_BUNDLE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --build) [ $# -ge 2 ] || usage; BUILD="$2"; shift ;;
    --guard-self-test) GUARD_SELF_TEST_ONLY=1 ;;
    --check-bundle) [ $# -ge 2 ] || usage; CHECK_BUNDLE="$2"; shift ;;
    -h|--help) usage ;;
    *) echo "error: unknown argument $1" >&2; usage ;;
  esac
  shift
done

# The Android SDK this checkout builds with (Android/local.properties), for
# the tools the guards read the bundle with. With no
# local.properties sed fails, and under pipefail that would end the script
# here, silently, before the environment's SDK is looked for.
SDK=$(sed -n 's/^sdk\.dir=//p' "$ROOT/Android/local.properties" 2>/dev/null | tail -1 || true)
[ -n "$SDK" ] || SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
# The newest copy of a build tool, or nothing.
sdk_tool() { ls "$SDK"/build-tools/*/"$1" 2>/dev/null | sort -V | tail -1 || true; }

# Google Play warns about the window calls Android 15 deprecated for drawing
# edge to edge: Window.setStatusBarColor, Window.setNavigationBarColor and the
# short-edges cutout mode. 1.12.0 (19) reached all three through AndroidX's
# enableEdgeToEdge(), whose EdgeToEdgeApi28, Api29 and Api35 classes are the
# ones Play named. The app now sets the window up itself (app/SystemBars.kt),
# and this keeps the helper from coming back quietly: the bundle fails if R8's
# mapping lists any of the helper's classes, or if the app's own classes call
# either bar colour. Other libraries that still call them are listed and not
# failed on: the app cannot change them, and Play names them too.
EDGE_TO_EDGE_HELPER='androidx.activity.EdgeToEdgeApi'
APP_CLASSES='com.benjaminissa.issareader.'
BAR_COLOUR_CALLS='setStatusBarColor,setNavigationBarColor'

# Reads R8's mapping and the dex files (a bundle's, or loose ones), prints
# what it found, and exits 1 if the helper or an app call is there.
edge_to_edge_guard() {
  local mapping="$1"; shift
  local dexdump
  dexdump=$(sdk_tool dexdump)
  [ -n "$dexdump" ] || { echo "error: no dexdump in $SDK/build-tools, so the bundle cannot be read" >&2; return 1; }
  python3 -I - "$dexdump" "$mapping" "$EDGE_TO_EDGE_HELPER" "$APP_CLASSES" "$BAR_COLOUR_CALLS" "$@" <<'PY'
import os, re, subprocess, sys, tempfile, zipfile
dexdump, mapping, helper, app, calls, *inputs = sys.argv[1:]
calls = calls.split(",")
if not os.path.isfile(mapping):
    sys.exit(f"error: no R8 mapping at {mapping}, so the edge-to-edge guard cannot read the bundle")
# R8 renames classes; its mapping names each one ("original -> renamed:").
original, helper_classes = {}, set()
with open(mapping, encoding="utf-8", errors="replace") as lines:
    for line in lines:
        if line.startswith(("#", " ")):
            # A method's line names the helper only when its code was inlined
            # into another class, and then it still ships.
            if helper in line:
                helper_classes.add(re.search(re.escape(helper) + r"[\w$]*", line).group(0))
            continue
        match = re.match(r"(\S+) -> (\S+):$", line.rstrip("\n"))
        if match:
            original[match.group(2)] = match.group(1)
            if match.group(1).startswith(helper):
                helper_classes.add(match.group(1))
call = re.compile(r"Landroid/view/Window;\.(" + "|".join(map(re.escape, calls)) + r"):")
callers = {}
with tempfile.TemporaryDirectory() as scratch:
    dexes = []
    for path in inputs:
        if path.endswith(".dex"):
            dexes.append(path)
            continue
        archive = zipfile.ZipFile(path)
        for name in archive.namelist():
            if name.endswith(".dex"):
                dexes.append(os.path.join(scratch, f"{len(dexes)}.dex"))
                with open(dexes[-1], "wb") as out:
                    out.write(archive.read(name))
    if not dexes:
        sys.exit("error: no dex files to read, so the edge-to-edge guard checked nothing")
    for dex in dexes:
        dump = subprocess.Popen([dexdump, "-d", dex], stdout=subprocess.PIPE, text=True, errors="replace")
        owner = None
        for line in dump.stdout:
            if "Class descriptor" in line:
                found = re.search(r"'L([^;]+);'", line)
                owner = found.group(1).replace("/", ".") if found else None
            elif owner and "Window;." in line:
                found = call.search(line)
                if found:
                    name = original.get(owner, owner)
                    callers.setdefault(name, set()).add(found.group(1))
        if dump.wait() != 0:
            sys.exit(f"error: dexdump could not read {dex}")
own = {name: found for name, found in callers.items() if name.startswith(app)}
for name in sorted(set(callers) - set(own)):
    print(f"  still called by a library, not failed on: {name} ({', '.join(sorted(callers[name]))})", flush=True)
problems = []
if helper_classes:
    problems.append(f"R8's mapping lists AndroidX's edge-to-edge helper, which Google Play warns about: {', '.join(sorted(helper_classes))}")
for name in sorted(own):
    problems.append(f"{name} calls Window.{' and Window.'.join(sorted(own[name]))}, deprecated in Android 15")
if problems:
    for problem in problems:
        print(f"error: {problem}", file=sys.stderr)
    print("       Draw edge to edge through app/SystemBars.kt, not enableEdgeToEdge() or a bar colour.", file=sys.stderr)
    sys.exit(1)
print(f"  edge to edge: no {helper}* class in the mapping, and no bar colour set by the app's own classes ({len(dexes)} dex file(s))")
PY
}

# The guard proved able to fire before it is trusted to stay silent, as
# release.sh proves its own: three small dex files built here, and a mapping
# for each case. Clean, it passes and lists the library's call; with the
# helper in the mapping, or an app class setting a bar colour, it fails.
edge_to_edge_guard_selftest() {
  local work platform d8 javac out status=0
  platform=$(ls "$SDK"/platforms/android-*/android.jar 2>/dev/null | sort -V | tail -1 || true)
  d8=$(sdk_tool d8)
  javac="${JAVA_HOME:+$JAVA_HOME/bin/}javac"
  if [ -z "$platform" ] || [ -z "$d8" ] || ! "$javac" -version >/dev/null 2>&1; then
    echo "error: the edge-to-edge guard's self-test needs a JDK (set JAVA_HOME, as for the build) and the SDK's platform and d8 (looked in $SDK)" >&2
    return 1
  fi
  work="$(mktemp -d "${TMPDIR:-/tmp}/issa-edge-probe.XXXXXX")"
  mkdir -p "$work/src/a" "$work/src/c" "$work/src/f" "$work/classes" "$work/clean" "$work/dirty"
  # Renamed as R8 would rename them, so the mapping has to be read to tell
  # the app's class from the library's.
  printf 'package a; public class b { public static void paint(android.view.Window w) { w.setStatusBarColor(0); w.setNavigationBarColor(0); } }\n' > "$work/src/a/b.java"
  printf 'package c; public class d { public static void paint(android.view.Window w) { w.setNavigationBarColor(0); } }\n' > "$work/src/c/d.java"
  printf 'package f; public class g { public static void paint(android.view.Window w) { w.getDecorView(); } }\n' > "$work/src/f/g.java"
  printf '%s\n' '# compiler: R8' 'com.benjaminissa.issareader.app.Painter -> a.b:' 'androidx.probe.Painter -> c.d:' \
    'com.benjaminissa.issareader.app.Window -> f.g:' > "$work/clean.txt"
  { cat "$work/clean.txt"; echo 'androidx.activity.EdgeToEdgeApi35 -> e:'; } > "$work/helper.txt"
  if ! "$javac" -nowarn -cp "$platform" -d "$work/classes" "$work"/src/*/*.java >"$work/javac.log" 2>&1 \
    || ! PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH" "$d8" --min-api 30 --lib "$platform" --output "$work/clean" \
      "$work/classes/c/d.class" "$work/classes/f/g.class" >"$work/d8.log" 2>&1 \
    || ! PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH" "$d8" --min-api 30 --lib "$platform" --output "$work/dirty" \
      "$work/classes/a/b.class" "$work/classes/c/d.class" "$work/classes/f/g.class" >>"$work/d8.log" 2>&1; then
    echo "error: the edge-to-edge guard's self-test could not build its probes:" >&2
    cat "$work/javac.log" "$work/d8.log" >&2
    rm -rf "$work"
    return 1
  fi
  out=$(edge_to_edge_guard "$work/clean.txt" "$work/clean/classes.dex" 2>&1) \
    && grep -q 'androidx.probe.Painter (setNavigationBarColor)' <<<"$out" || status=1
  out=$(edge_to_edge_guard "$work/helper.txt" "$work/clean/classes.dex" 2>&1) \
    && status=1 || grep -q 'androidx.activity.EdgeToEdgeApi35' <<<"$out" || status=1
  out=$(edge_to_edge_guard "$work/clean.txt" "$work/dirty/classes.dex" 2>&1) \
    && status=1 || grep -q 'com.benjaminissa.issareader.app.Painter calls Window.setNavigationBarColor and Window.setStatusBarColor' <<<"$out" || status=1
  rm -rf "$work"
  if [ "$status" -ne 0 ]; then
    echo "error: the edge-to-edge guard failed its own self-test: it passed a bundle it should fail, or failed a clean one." >&2
    echo "       It cannot be trusted with a shipping bundle. Its last output:" >&2
    echo "$out" >&2
    return 1
  fi
  echo "  edge-to-edge guard self-test passed: it fails on the helper and on an app's bar colour, and lists a library's"
  return 0
}

# Google's libraries find some of their own parts by name: a service in the
# manifest carries a meta-data entry per part, `com.google.firebase.components:`
# or `backend:` and a class name, and the library makes each by reflection
# through its no-argument constructor. R8 cannot see that. Up to 1.12.1 (21) it
# took the constructor out of ML Kit's registrar: the library caught the
# failure, said so only in logcat and started with nothing in it, so Gemini Nano
# threw on every phone and every debug build passed. The rule that keeps it is
# in Android/ask-android/consumer-rules.pro; this reads the names from the
# bundle's own manifest, not from a list here, and fails if any class they name
# has lost its public no-argument constructor. It fails too if either kind of
# entry has gone from the manifest: they belong to different libraries, and the
# one that is left says nothing about the one that is missing.
registrar_guard() {
  local dexdump
  dexdump=$(sdk_tool dexdump)
  [ -n "$dexdump" ] || { echo "error: no dexdump in $SDK/build-tools, so the bundle cannot be read" >&2; return 1; }
  python3 -I - "$dexdump" "$1" <<'PY'
import os, re, subprocess, sys, tempfile, zipfile
dexdump, bundle = sys.argv[1:]
PREFIXES = ("com.google.firebase.components:", "backend:")
MANIFEST = "base/manifest/AndroidManifest.xml"

# A bundle's manifest is a protocol buffer (aapt2's Resources.proto). Only the
# names are wanted, so it is walked rather than decoded: an XmlNode holds its
# element in field 1, an XmlElement its name in 3, attributes in 4 and children
# in 5, an XmlAttribute its name in 2 and value in 3.
def varint(data, at):
    value = shift = 0
    while True:
        byte = data[at]
        at += 1
        value |= (byte & 0x7F) << shift
        shift += 7
        if not byte & 0x80:
            return value, at

def fields(data):
    at = 0
    while at < len(data):
        key, at = varint(data, at)
        kind = key & 7
        if kind == 0:
            value, at = varint(data, at)
        elif kind in (1, 2, 5):
            size, at = varint(data, at) if kind == 2 else (8 if kind == 1 else 4, at)
            value, at = data[at:at + size], at + size
            if len(value) != size:
                raise ValueError("cut short")
        else:
            raise ValueError(f"wire type {kind}")
        yield key >> 3, value

def metadata_names(node):
    for number, element in fields(node):
        if number != 1:
            continue
        parts = list(fields(element))
        if any(n == 3 and value == b"meta-data" for n, value in parts):
            for attribute in (dict(fields(value)) for n, value in parts if n == 4):
                if attribute.get(2) == b"name":
                    yield attribute.get(3, b"").decode("utf-8")
        for n, value in parts:
            if n == 5:
                yield from metadata_names(value)

try:
    archive = zipfile.ZipFile(bundle)
    manifest = archive.read(MANIFEST)
except (OSError, KeyError, zipfile.BadZipFile) as error:
    sys.exit(f"error: {bundle} has no {MANIFEST} to read ({error})")
try:
    names = list(metadata_names(manifest))
except (ValueError, IndexError) as error:
    sys.exit(f"error: the manifest of {bundle} could not be read ({error}), so the start-up guard checked nothing")
# Each prefix by itself: with one library's entry gone, the other's would still
# fill the list, and the guard would pass a bundle whose Gemini Nano cannot start.
missing = [prefix for prefix in PREFIXES if not any(name.startswith(prefix) for name in names)]
for prefix in missing:
    print(f"error: the bundle's manifest names no class under '{prefix}', so the start-up guard checked nothing of the library that reads it", file=sys.stderr)
if missing:
    print("       That library would start without its parts and say nothing. If it has gone from the app, its prefix goes from this guard.", file=sys.stderr)
    sys.exit(1)
wanted = sorted({name[len(prefix):] for name in names for prefix in PREFIXES if name.startswith(prefix)})

# Every wanted class the dex files define, and those that have the constructor.
constructors, defined = set(), set()
with tempfile.TemporaryDirectory() as scratch:
    dexes = [name for name in archive.namelist() if name.endswith(".dex")]
    if not dexes:
        sys.exit("error: the bundle holds no dex files, so the start-up guard checked nothing")
    for index, name in enumerate(dexes):
        dex = os.path.join(scratch, f"{index}.dex")
        with open(dex, "wb") as out:
            out.write(archive.read(name))
        dump = subprocess.Popen([dexdump, dex], stdout=subprocess.PIPE, text=True, errors="replace")
        owner = method = signature = None
        for line in dump.stdout:
            line = line.strip()
            if line.startswith("Class descriptor"):
                found = re.search(r"'L([^;]+);'", line)
                owner = found.group(1).replace("/", ".") if found else None
                owner = owner if owner in wanted else None
                if owner:
                    defined.add(owner)
                method = signature = None
            elif not owner:
                continue
            elif re.match(r"#\d+\s", line):
                method = signature = None
            elif line.startswith("name "):
                method = line.split("'")[1]
            elif line.startswith("type "):
                signature = line.split("'")[1]
            elif line.startswith("access ") and method == "<init>" and signature == "()V" and re.search(r"\bPUBLIC\b", line):
                constructors.add(owner)
        if dump.wait() != 0:
            sys.exit(f"error: dexdump could not read {name}")
broken = [name for name in wanted if name not in constructors]
for name in broken:
    what = "has lost its public no-argument constructor" if name in defined else "is not in the bundle under that name"
    print(f"error: the manifest names {name} for a library to make by reflection, and it {what}", file=sys.stderr)
if broken:
    print("       The library would start without it and say nothing. Keep it in Android/ask-android/consumer-rules.pro.", file=sys.stderr)
    sys.exit(1)
kept = ", ".join(name.rsplit(".", 1)[-1] for name in wanted)
print(f"  start-up by name: all {len(wanted)} class(es) the manifest names keep their constructor ({kept})")
PY
}

# This guard proved able to fire too, on bundles made here: a manifest naming
# three classes, by both prefixes, and the dex file they are read from. With all
# three whole it passes. With the middle one's constructor taking an argument,
# the last one's made private, or the last one gone, it names that class and no
# other, and fails; and it fails on a manifest that names none, or that names
# only one library's, saying which is missing.
registrar_guard_selftest() {
  local work platform d8 javac out="" status=0 kind
  platform=$(ls "$SDK"/platforms/android-*/android.jar 2>/dev/null | sort -V | tail -1 || true)
  d8=$(sdk_tool d8)
  javac="${JAVA_HOME:+$JAVA_HOME/bin/}javac"
  if [ -z "$platform" ] || [ -z "$d8" ] || ! "$javac" -version >/dev/null 2>&1; then
    echo "error: the start-up guard's self-test needs a JDK (set JAVA_HOME, as for the build) and the SDK's platform and d8 (looked in $SDK)" >&2
    return 1
  fi
  work="$(mktemp -d "${TMPDIR:-/tmp}/issa-registrar-probe.XXXXXX")"
  for kind in whole argument private gone; do
    mkdir -p "$work/$kind/src" "$work/$kind/classes" "$work/$kind/dex"
    printf 'package probe; public class First { public First() {} }\n' > "$work/$kind/src/First.java"
    printf 'package probe; public class Middle { public Middle() {} }\n' > "$work/$kind/src/Middle.java"
    printf 'package probe; public class Last { public Last() {} public Last(int i) {} }\n' > "$work/$kind/src/Last.java"
  done
  printf 'package probe; public class Middle { public Middle(int i) {} void name() {} }\n' > "$work/argument/src/Middle.java"
  printf 'package probe; public class Last { private Last() {} public Last(int i) {} }\n' > "$work/private/src/Last.java"
  rm "$work/gone/src/Last.java"
  for kind in whole argument private gone; do
    if ! "$javac" -nowarn -cp "$platform" -d "$work/$kind/classes" "$work/$kind"/src/*.java >"$work/javac.log" 2>&1 \
      || ! PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH" "$d8" --min-api 30 --lib "$platform" --output "$work/$kind/dex" \
        "$work/$kind"/classes/probe/*.class >"$work/d8.log" 2>&1; then
      echo "error: the start-up guard's self-test could not build its probes:" >&2
      cat "$work/javac.log" "$work/d8.log" >&2
      rm -rf "$work"
      return 1
    fi
  done
  python3 -I - "$work" <<'PY'
import sys, zipfile
work = sys.argv[1]
def sized(number, value):
    size, written = len(value), b""
    while size > 0x7F:
        written, size = written + bytes([size & 0x7F | 0x80]), size >> 7
    return bytes([number << 3 | 2]) + written + bytes([size]) + value
def attribute(name, value):
    # A resource id and a compiled value follow the value, as aapt2 writes them.
    return sized(4, sized(2, name) + sized(3, value) + b"\x28\x83\x80\x84\x08" + sized(6, b""))
def element(name, attributes=(), children=()):
    return sized(1, sized(3, name) + b"".join(attribute(*a) for a in attributes) + b"".join(sized(5, c) for c in children))
def manifest(names):
    entries = [element(b"meta-data", [(b"name", name.encode()), (b"value", b"registrar")]) for name in names]
    service = element(b"service", [(b"name", b"probe.Service")], entries)
    return element(b"manifest", [(b"package", b"probe")], [element(b"application", [], [service])])
named = ["com.google.firebase.components:probe.First", "backend:probe.Middle", "com.google.firebase.components:probe.Last"]
manifests = [(k, k, named) for k in ("whole", "argument", "private", "gone")]
# Every class in these is whole: what is wrong is only what the manifest leaves out.
manifests += [("nameless", "whole", ["probe.unrelated"]), ("componentless", "whole", named[1:2]), ("backendless", "whole", [named[0], named[2]])]
for kind, dex, names in manifests:
    with zipfile.ZipFile(f"{work}/{kind}.aab", "w") as bundle:
        bundle.writestr("base/manifest/AndroidManifest.xml", manifest(names))
        bundle.write(f"{work}/{dex}/dex/classes.dex", "base/dex/classes.dex")
PY
  out=$(registrar_guard "$work/whole.aab" 2>&1) && grep -q 'all 3 class(es).*(First, Last, Middle)' <<<"$out" || status=1
  if [ "$status" -eq 0 ]; then
    out=$(registrar_guard "$work/argument.aab" 2>&1) && status=1
    grep -q 'probe\.Middle .*lost its public' <<<"$out" && ! grep -q 'probe\.First\|probe\.Last' <<<"$out" || status=1
  fi
  if [ "$status" -eq 0 ]; then
    out=$(registrar_guard "$work/private.aab" 2>&1) && status=1
    grep -q 'probe\.Last .*lost its public' <<<"$out" && ! grep -q 'probe\.First\|probe\.Middle' <<<"$out" || status=1
  fi
  if [ "$status" -eq 0 ]; then
    out=$(registrar_guard "$work/gone.aab" 2>&1) && status=1
    grep -q 'probe\.Last .*is not in the bundle' <<<"$out" && ! grep -q 'probe\.First\|probe\.Middle' <<<"$out" || status=1
  fi
  if [ "$status" -eq 0 ]; then
    out=$(registrar_guard "$work/nameless.aab" 2>&1) && status=1
    grep -q "under 'com.google.firebase.components:'.*checked nothing" <<<"$out" && grep -q "under 'backend:'.*checked nothing" <<<"$out" || status=1
  fi
  if [ "$status" -eq 0 ]; then
    out=$(registrar_guard "$work/componentless.aab" 2>&1) && status=1
    grep -q "under 'com.google.firebase.components:'.*checked nothing" <<<"$out" && ! grep -q "under 'backend:'" <<<"$out" || status=1
  fi
  if [ "$status" -eq 0 ]; then
    out=$(registrar_guard "$work/backendless.aab" 2>&1) && status=1
    grep -q "under 'backend:'.*checked nothing" <<<"$out" && ! grep -q "under 'com.google.firebase.components:'" <<<"$out" || status=1
  fi
  rm -rf "$work"
  if [ "$status" -ne 0 ]; then
    echo "error: the start-up guard failed its own self-test: it passed a bundle it should fail, or failed a whole one." >&2
    echo "       It cannot be trusted with a shipping bundle. Its last output:" >&2
    echo "$out" >&2
    return 1
  fi
  echo "  start-up guard self-test passed: it fails on a lost constructor, a private one, a missing class, and a manifest that names none or only one library's"
  return 0
}

if [ -n "$GUARD_SELF_TEST_ONLY" ]; then
  edge_to_edge_guard_selftest && registrar_guard_selftest
  exit $?
fi

if [ -n "$CHECK_BUNDLE" ]; then
  registrar_guard "$CHECK_BUNDLE"
  exit $?
fi

# In a Claude cloud session the upload key is four variables and not a file
# (docs/RELEASE.md). They become the files the build reads, in a folder that
# is gone when this script ends, and are then dropped, so nothing the build
# starts inherits them. The password and the alias are tried here, not found
# wrong after ten minutes of building.
if [ -n "${ISSA_UPLOAD_KEYSTORE_B64:-}" ]; then
  KEY_DIR=$(mktemp -d "${TMPDIR:-/tmp}/issa-upload-key.XXXXXX")
  trap 'rm -rf "$KEY_DIR"' EXIT
  python3 -I "$ROOT/scripts/android-upload-key.py" "$KEY_DIR"
  if ! keytool -list -keystore "$KEY_DIR/upload.jks" -storepass:env ISSA_UPLOAD_STORE_PASSWORD \
       -alias "$ISSA_UPLOAD_KEY_ALIAS" >/dev/null 2>&1; then
    echo "error: the upload key in ISSA_UPLOAD_KEYSTORE_B64 does not open with ISSA_UPLOAD_STORE_PASSWORD, or holds no key named by ISSA_UPLOAD_KEY_ALIAS." >&2
    exit 1
  fi
  export ISSA_ANDROID_UPLOAD_KEY="$KEY_DIR/upload-key.properties"
  unset ISSA_UPLOAD_KEYSTORE_B64 ISSA_UPLOAD_STORE_PASSWORD ISSA_UPLOAD_KEY_ALIAS ISSA_UPLOAD_KEY_PASSWORD
fi

# The upload key, from outside the repository (Android/app/build.gradle.kts
# reads the same file). A bundle signed with anything else is refused by Play.
KEY_FILE="${ISSA_ANDROID_UPLOAD_KEY:-$HOME/.android-upload-key.properties}"
if [ ! -f "$KEY_FILE" ]; then
  echo "error: no upload key at $KEY_FILE (or set ISSA_ANDROID_UPLOAD_KEY). See docs/RELEASE.md." >&2
  exit 1
fi
KEY_ALIAS=$(sed -n 's/^[[:space:]]*keyAlias[[:space:]]*=[[:space:]]*//p' "$KEY_FILE" | tail -1)

# The string that exists only inside the UI-test fixture (the iPhone's
# release.sh guards the same one). It must never reach a shipping build.
FIXTURE_MARKER='IssaUITestFixture'

# The guards proved before the build number moves and ten minutes of building,
# not after: a guard that cannot fire would pass the bundle it is there to stop.
echo "▸ proving the bundle's guards"
edge_to_edge_guard_selftest || exit 1
registrar_guard_selftest || exit 1

VERSION_FILE="$ROOT/Android/version.properties"
current=$(sed -n 's/^versionCode=//p' "$VERSION_FILE")
[[ "$current" =~ ^[0-9]+$ ]] || { echo "error: no versionCode in $VERSION_FILE" >&2; exit 1; }
if [ -n "$BUILD" ]; then
  [[ "$BUILD" =~ ^[0-9]+$ ]] || { echo "error: --build takes a number" >&2; exit 2; }
  [ "$BUILD" -ge "$current" ] || echo "warning: $BUILD is below the recorded $current; Play refuses a number it has seen" >&2
  next="$BUILD"
else
  next=$((current + 1))
fi
if [ "$next" != "$current" ]; then
  sed -i.bak "s/^versionCode=.*/versionCode=$next/" "$VERSION_FILE" && rm -f "$VERSION_FILE.bak"
fi
# Android-only releases name their own version; otherwise it's the Apple apps'.
# Once the Apple apps reach it the override has served its purpose, and left in
# place it would hold Android back without a word.
apple=$(sed -n 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"\{0,1\}\([^"[:space:]]*\)"\{0,1\}.*/\1/p' "$ROOT/project.yml" | head -1)
version=$(sed -n 's/^versionName=//p' "$VERSION_FILE")
if [ -n "$version" ] && [ "$(printf '%s\n%s\n' "$version" "$apple" | sort -V | tail -1)" != "$version" -o "$version" = "$apple" ]; then
  echo "error: versionName $version in $VERSION_FILE is not ahead of project.yml's $apple; delete the line" >&2
  exit 1
fi
[ -n "$version" ] || version="$apple"
echo "▸ Issa Reader for Android $version ($next)"

# The search model's file, into the asset pack's folder, checked against its
# manifest. Fetched from the release only where this machine has no copy.
echo "▸ staging the search model's file for the asset pack"
"$ROOT/scripts/android-fetch-ask-model.sh" --stage >/dev/null

cd "$ROOT/Android"
./gradlew :app:bundleRelease --console=plain

AAB="$ROOT/Android/app/build/outputs/bundle/release/app-release.aab"
MAPPING="$ROOT/Android/app/build/outputs/mapping/release/mapping.txt"
[ -f "$AAB" ] || { echo "error: no bundle at $AAB" >&2; exit 1; }

echo "▸ checking the bundle"
# Signed, and by the upload key's alias.
verify=$(jarsigner -verify -verbose -certs "$AAB" 2>&1 || true)
if ! grep -q "jar verified" <<<"$verify"; then
  echo "error: the bundle is not signed; jarsigner says:" >&2
  tail -5 <<<"$verify" >&2
  exit 1
fi
# No fixture code in any dex file. Read with Python rather than piped through
# grep -q, which would close the pipe early (see archive-guards.sh's fixture_present).
python3 -I - "$AAB" "$FIXTURE_MARKER" <<'PY'
import sys, zipfile
bundle, marker = sys.argv[1], sys.argv[2].encode()
dexes = [n for n in zipfile.ZipFile(bundle).namelist() if n.endswith(".dex")]
if not dexes:
    sys.exit("error: the bundle holds no dex files, so nothing was scanned")
leaks = [n for n in dexes if marker in zipfile.ZipFile(bundle).read(n)]
if leaks:
    sys.exit(f"error: the UI-test fixture is in the release build: {', '.join(leaks)}")
print(f"  no fixture code in {len(dexes)} dex file(s)")
PY

# Edge to edge without the calls Google Play warns about: the guard above,
# on the bundle that ships and its mapping.
edge_to_edge_guard "$MAPPING" "$AAB" || exit 1

# The parts Google's libraries make by name can still be made.
registrar_guard "$AAB" || exit 1

# The search model's pack, in the bundle that ships: the one file the
# manifest names, at its size and SHA-256, and nothing else. Read out of the
# bundle itself, not out of the folder it was staged in.
PACK_NOTE=$(python3 -I - "$AAB" "$ROOT/Models/embeddinggemma-2-litertlm/MANIFEST.tsv" ask_search_model <<'PY'
import hashlib, sys, zipfile
bundle, manifest, pack = sys.argv[1:4]
rows = [line.split("\t") for line in open(manifest).read().splitlines()[1:] if line.strip()]
if len(rows) != 1:
    sys.exit(f"error: {manifest} names {len(rows)} files, and the pack holds exactly one")
name, _, size, sha256 = rows[0]
archive = zipfile.ZipFile(bundle)
assets = [entry for entry in archive.infolist() if entry.filename.startswith(f"{pack}/assets/") and not entry.is_dir()]
if not assets:
    sys.exit(f"error: the bundle's asset pack {pack} holds no assets; the search model would reach no one through Play")
names = [entry.filename[len(f"{pack}/assets/"):] for entry in assets]
if names != [name]:
    sys.exit(f"error: the bundle's asset pack {pack} holds {', '.join(names)}; it must hold {name} and nothing else")
entry = assets[0]
if entry.file_size != int(size):
    sys.exit(f"error: {name} in the bundle is {entry.file_size} bytes, and the pinned file is {size}")
digest = hashlib.sha256()
with archive.open(entry) as stream:
    for block in iter(lambda: stream.read(1 << 20), b""):
        digest.update(block)
if digest.hexdigest() != sha256:
    sys.exit(f"error: {name} in the bundle is not the pinned file (SHA-256 {digest.hexdigest()})")
print(f"{pack}: {name}, {entry.file_size} bytes, sha256 {sha256[:16]}")
PY
)
echo "  search model in $PACK_NOTE"

cd "$ROOT"
OUT="$ROOT/.build/android-release"
mkdir -p "$OUT"
name="IssaReader-$version-$next"
cp "$AAB" "$OUT/$name.aab"
[ -f "$MAPPING" ] && cp "$MAPPING" "$OUT/$name-mapping.txt"
{
  echo "version      $version ($next)"
  echo "commit       $(git rev-parse --short HEAD 2>/dev/null || echo unknown)$([ -z "$(git status --porcelain -- . ':!Android/version.properties' 2>/dev/null)" ] || echo ' (dirty)')"
  echo "when         $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "signed by    ${KEY_ALIAS:-unknown alias}"
  echo "asset pack   $PACK_NOTE"
  echo "bundle       $OUT/$name.aab"
} > "$OUT/$name.txt"
cat "$OUT/$name.txt"
echo
echo "Upload it with scripts/android-play.py upload $OUT/$name.aab --track internal --track alpha --notes Android/play/listing/en-US/release-notes.txt,"
echo "and commit Android/version.properties at $next."
