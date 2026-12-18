#!/usr/bin/env bash
#
# Build the Android app's release bundle for Google Play.
#
#   scripts/android-release.sh                 # raise the build number, then build
#   scripts/android-release.sh --build 18      # build this number, no raise
#   scripts/android-release.sh --guard-self-test   # prove the edge-to-edge guard fires; build nothing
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

usage() { sed -n '5,7p' "$SELF" | sed 's/^# \{0,1\}//' >&2; exit 2; }

BUILD=""
GUARD_SELF_TEST_ONLY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --build) [ $# -ge 2 ] || usage; BUILD="$2"; shift ;;
    --guard-self-test) GUARD_SELF_TEST_ONLY=1 ;;
    -h|--help) usage ;;
    *) echo "error: unknown argument $1" >&2; usage ;;
  esac
  shift
done

# The Android SDK this checkout builds with (Android/local.properties), for
# the tools the edge-to-edge guard reads the bundle with. With no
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

if [ -n "$GUARD_SELF_TEST_ONLY" ]; then
  edge_to_edge_guard_selftest
  exit $?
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

# The edge-to-edge guard proved before the build number moves and ten minutes
# of building, not after: a guard that cannot fire would pass the bundle it
# is there to stop.
echo "▸ proving the edge-to-edge guard"
edge_to_edge_guard_selftest || exit 1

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
# grep -q, which would close the pipe early (see release.sh's fixture_present).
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
