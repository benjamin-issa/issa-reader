#!/usr/bin/env bash
#
# Fetches the Ask search model's file for Android and checks it against its
# record, Models/embeddinggemma-2-litertlm/MANIFEST.tsv.
#
#   scripts/android-fetch-ask-model.sh             # fetch and check; prints where the file is
#   scripts/android-fetch-ask-model.sh --stage     # and put it in the Play asset pack's assets
#   ISSA_ASK_MODEL_FILE=/path/to/the.litertlm scripts/android-fetch-ask-model.sh --stage
#
# The file is Google's LiteRT-LM build of EmbeddingGemma, republished
# unchanged as this project's GitHub Release embeddinggemma-2-litertlm-v1,
# which is also where the app downloads it from when Google Play cannot
# supply it (EmbeddingModelDownloader.kt; a JVM test holds the app's pin and
# this script's address to the manifest). It is fetched only if this machine
# does not have it, into .build/ask-models/ or to ISSA_ASK_MODEL_FILE, going
# on from a partial download, over https through the redirect to the file
# host too. Its size and SHA-256 are checked whether it was fetched or was
# already here.
#
# --stage copies it to Android/ask_search_model/src/main/assets/ (gitignored),
# where the bundle's asset pack takes it from, and checks the copy.
# scripts/android-release.sh runs this before it builds, and then checks the
# bundle it built.

set -euo pipefail
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$PWD"

usage() { sed -n '6,8p' "$SELF" | sed 's/^# \{0,1\}//' >&2; exit 2; }

RELEASE_URL="https://github.com/benjamin-issa/issa-reader/releases/download/embeddinggemma-2-litertlm-v1"
MANIFEST="$ROOT/Models/embeddinggemma-2-litertlm/MANIFEST.tsv"
ASSETS="$ROOT/Android/ask_search_model/src/main/assets"

STAGE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --stage) STAGE=1 ;;
    -h|--help) usage ;;
    *) echo "error: unknown argument $1" >&2; usage ;;
  esac
  shift
done

# The manifest's one row, after its header: relativePath, remoteName, sizeBytes, sha256.
[ -f "$MANIFEST" ] || { echo "error: no manifest at $MANIFEST" >&2; exit 1; }
ROWS=$(tail -n +2 "$MANIFEST" | grep -c . || true)
[ "$ROWS" = 1 ] || { echo "error: $MANIFEST names $ROWS files; this script fetches exactly one" >&2; exit 1; }
IFS=$'\t' read -r NAME REMOTE_NAME SIZE SHA256 < <(tail -n +2 "$MANIFEST" | grep .)
[[ "$NAME" =~ ^[A-Za-z0-9._-]+$ && "$REMOTE_NAME" =~ ^[A-Za-z0-9._-]+$ && "$SIZE" =~ ^[0-9]+$ && "$SHA256" =~ ^[0-9a-f]{64}$ ]] \
  || { echo "error: $MANIFEST does not read as name, remote name, size and SHA-256" >&2; exit 1; }

FILE="${ISSA_ASK_MODEL_FILE:-$ROOT/.build/ask-models/$NAME}"

# shasum on the Mac, sha256sum elsewhere.
sha256() { if command -v shasum >/dev/null; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -d' ' -f1; }
# The pinned file, or the reason it is not.
check() {
  local path="$1" size actual
  size=$(wc -c < "$path" | tr -d '[:space:]')
  if [ "$size" != "$SIZE" ]; then
    echo "error: $path is $size bytes, and the pinned file is $SIZE. Delete it and run this again." >&2
    return 1
  fi
  actual="$(sha256 "$path")"
  if [ "$actual" != "$SHA256" ]; then
    echo "error: $path is not the pinned file (SHA-256 $actual). Delete it and run this again." >&2
    return 1
  fi
}

if [ ! -f "$FILE" ]; then
  echo "▸ fetching $NAME ($((SIZE / 1000000)) MB)" >&2
  mkdir -p "$(dirname "$FILE")"
  # https only, through the redirect to the file host too.
  curl --fail --location --proto '=https' --proto-redir '=https' --continue-at - \
       --output "$FILE.part" "$RELEASE_URL/$REMOTE_NAME" >&2
  mv "$FILE.part" "$FILE"
fi
check "$FILE"

if [ "$STAGE" = 1 ]; then
  STAGED="$ASSETS/$NAME"
  # Already there, and alone: nothing but the one file goes into the pack.
  if [ -f "$STAGED" ] && [ "$(find "$ASSETS" -mindepth 1 | wc -l | tr -d '[:space:]')" = 1 ] \
     && [ "$(wc -c < "$STAGED" | tr -d '[:space:]')" = "$SIZE" ] && [ "$(sha256 "$STAGED")" = "$SHA256" ]; then
    echo "▸ $STAGED is already the pinned file" >&2
  else
    mkdir -p "$ASSETS"
    find "$ASSETS" -mindepth 1 -delete
    # A clone where the disk can make one, so staging costs no second 165 MB.
    cp -c "$FILE" "$STAGED" 2>/dev/null || cp "$FILE" "$STAGED"
    check "$STAGED"
    echo "▸ staged $STAGED" >&2
  fi
  echo "$STAGED"
else
  echo "$FILE"
fi
