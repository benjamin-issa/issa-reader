#!/usr/bin/env bash
#
# Puts the Ask search model's file on an Android phone or emulator, where
# :ask-android's LiteRtEmbeddingModelDeviceTest reads it.
#
#   scripts/android-push-ask-model.sh emulator-5554
#   ISSA_ASK_MODEL_FILE=/path/to/embeddinggemma-2-text-270m.litertlm scripts/android-push-ask-model.sh <serial>
#
# The file is the one the app downloads: Google's LiteRT-LM build of
# EmbeddingGemma, at the commit pinned in EmbeddingModelDownloader.kt (a JVM
# test holds the two to the same commit and SHA-256). It is fetched from
# Hugging Face if this machine does not have it, into .build/ask-models/ or to
# ISSA_ASK_MODEL_FILE, going on from a partial download; its SHA-256 is checked
# whether it was fetched or already here, and again on the device after the
# push. A device that already has the file is left alone.
#
# It goes to /data/local/tmp/issa-ask-models/, the shared scratch directory
# every app can read, not the test's own storage: Gradle uninstalls the test's
# package after each run, and its storage with it.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

REVISION="9be6e8b90982095dc05c2bd162e4b954ee4dbac7"
NAME="embeddinggemma-2-text-270m.litertlm"
SHA256="2d079ee2f6f066b1f368e8d7c819f55214eaef1d0513b312321901f30ab286fb"
URL="https://huggingface.co/litert-community/embeddinggemma-2-text-270m-litert-lm/resolve/$REVISION/$NAME"
REMOTE_DIR="/data/local/tmp/issa-ask-models"

[ $# -eq 1 ] || { echo "usage: scripts/android-push-ask-model.sh <adb serial>" >&2; exit 2; }
SERIAL="$1"
FILE="${ISSA_ASK_MODEL_FILE:-$PWD/.build/ask-models/$NAME}"

# shasum on the Mac, sha256sum elsewhere.
sha256() { if command -v shasum >/dev/null; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -d' ' -f1; }

if [ ! -f "$FILE" ]; then
  echo "▸ fetching $NAME (164 MB)"
  mkdir -p "$(dirname "$FILE")"
  # https only, through the redirect to the file host too.
  curl --fail --location --proto '=https' --proto-redir '=https' --continue-at - --output "$FILE.part" "$URL"
  mv "$FILE.part" "$FILE"
fi
ACTUAL="$(sha256 "$FILE")"
if [ "$ACTUAL" != "$SHA256" ]; then
  echo "error: $FILE is not the pinned file (SHA-256 $ACTUAL). Delete it and run this again." >&2
  exit 1
fi

adb -s "$SERIAL" get-state >/dev/null
remote_sha() { adb -s "$SERIAL" shell "sha256sum '$REMOTE_DIR/$NAME' 2>/dev/null" | cut -d' ' -f1 | tr -d '\r'; }
if [ "$(remote_sha)" = "$SHA256" ]; then
  echo "▸ $SERIAL already has $REMOTE_DIR/$NAME"
  exit 0
fi
echo "▸ pushing to $SERIAL:$REMOTE_DIR/$NAME"
adb -s "$SERIAL" shell "mkdir -p '$REMOTE_DIR'"
adb -s "$SERIAL" push "$FILE" "$REMOTE_DIR/$NAME"
# Readable by the test's own user, which is not the shell's.
adb -s "$SERIAL" shell "chmod 755 '$REMOTE_DIR' && chmod 644 '$REMOTE_DIR/$NAME'"
if [ "$(remote_sha)" != "$SHA256" ]; then
  echo "error: the file on $SERIAL does not match after the push" >&2
  exit 1
fi
echo "▸ pushed and verified"
