#!/usr/bin/env bash
#
# Build the Android app's release bundle for Google Play.
#
#   scripts/android-release.sh                 # raise the build number, then build
#   scripts/android-release.sh --build 18      # build this number, no raise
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

usage() { sed -n '5,6p' "$SELF" | sed 's/^# \{0,1\}//' >&2; exit 2; }

BUILD=""
while [ $# -gt 0 ]; do
  case "$1" in
    --build) [ $# -ge 2 ] || usage; BUILD="$2"; shift ;;
    -h|--help) usage ;;
    *) echo "error: unknown argument $1" >&2; usage ;;
  esac
  shift
done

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
