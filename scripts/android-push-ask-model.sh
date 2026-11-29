#!/usr/bin/env bash
#
# Puts the Ask search model's file on an Android phone or emulator, where
# :ask-android's LiteRtEmbeddingModelDeviceTest reads it.
#
#   scripts/android-push-ask-model.sh emulator-5554
#   ISSA_ASK_MODEL_FILE=/path/to/embeddinggemma-2-text-270m.litertlm scripts/android-push-ask-model.sh <serial>
#
# The file is the one the app installs: Google's LiteRT-LM build of
# EmbeddingGemma, as Models/embeddinggemma-2-litertlm/MANIFEST.tsv records it.
# scripts/android-fetch-ask-model.sh fetches it from this project's GitHub
# Release if this machine does not have it (into .build/ask-models/ or to
# ISSA_ASK_MODEL_FILE) and checks its size and SHA-256 either way; the SHA-256
# is checked again on the device after the push. A device that already has
# the file is left alone.
#
# It goes to /data/local/tmp/issa-ask-models/, the shared scratch directory
# every app can read, not the test's own storage: Gradle uninstalls the test's
# package after each run, and its storage with it.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

REMOTE_DIR="/data/local/tmp/issa-ask-models"

[ $# -eq 1 ] || { echo "usage: scripts/android-push-ask-model.sh <adb serial>" >&2; exit 2; }
SERIAL="$1"

# Fetched if need be, and checked against the manifest whichever.
FILE="$(scripts/android-fetch-ask-model.sh)"
NAME="$(basename "$FILE")"
SHA256="$(tail -n +2 Models/embeddinggemma-2-litertlm/MANIFEST.tsv | grep . | cut -f4)"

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
