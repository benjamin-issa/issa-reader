#!/usr/bin/env bash
#
# The search model's Google Play asset pack, tried on a device without Play.
#
#   scripts/android-pack-check.sh <adb serial> [label]
#
# Only an app Play installed is served its asset packs, so no debug build ever
# takes the path most readers will: Play delivering the model's file, and the
# app checking it, installing it and removing the pack. bundletool's local
# testing stands in for Play on the device. This builds the debug bundle with
# the model's file staged (scripts/android-fetch-ask-model.sh --stage),
# installs it that way on the device named, and runs PlayModelPackDeviceTest
# there: the model must arrive from the pack with the download it could fall
# back to pointed at nothing, match its pinned size and SHA-256, load and
# embed, and leave no pack behind. An arm64 emulator will do; it needs about
# 600 MB free.
#
# The app and its test are uninstalled before and after, as the live check
# does: what the device held of the app does not survive this.
#
# .build/android-pack-check/<label>.txt is the record, PASS or FAIL. Exits 1
# on a failure. What this cannot show is Play itself: try Download on
# internal testing, on a phone, before a build is promoted (docs/RELEASE.md).

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$PWD"

[ $# -ge 1 ] && [ $# -le 2 ] || { echo "usage: scripts/android-pack-check.sh <adb serial> [label]" >&2; exit 2; }
SERIAL="$1"
LABEL="${2:-$SERIAL}"

PACKAGE=com.benjaminissa.issareader
TEST_PACKAGE=$PACKAGE.test
RUNNER=androidx.test.runner.AndroidJUnitRunner
TEST_CLASS=$PACKAGE.ask.PlayModelPackDeviceTest
OUT="$ROOT/.build/android-pack-check"
mkdir -p "$OUT"
RECORD="$OUT/$LABEL.txt"
rm -f "$RECORD"

die() { echo "error: $*" >&2; exit 1; }
command -v bundletool >/dev/null || die "bundletool not found (brew install bundletool)"
adb -s "$SERIAL" get-state >/dev/null || die "no device $SERIAL"
# Gradle signs a debug build and its test with this key; the APKs bundletool
# makes have to carry the same one, or the test may not drive the app.
KEYSTORE="$HOME/.android/debug.keystore"
[ -f "$KEYSTORE" ] || die "no debug keystore at $KEYSTORE; build a debug APK once to make it"

echo "▸ staging the search model's file"
scripts/android-fetch-ask-model.sh --stage >/dev/null

echo "▸ building the debug bundle and the device test (log: $OUT/$LABEL-gradle.log)"
(cd Android && ./gradlew :app:bundleDebug :app:assembleDebugAndroidTest --console=plain) > "$OUT/$LABEL-gradle.log" 2>&1 \
  || die "the build failed; see $OUT/$LABEL-gradle.log"
AAB="$ROOT/Android/app/build/outputs/bundle/debug/app-debug.aab"
TEST_APK="$ROOT/Android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk"

echo "▸ installing on $SERIAL as Play would, with the pack to hand"
APKS="$OUT/$LABEL.apks"
rm -f "$APKS"
bundletool build-apks --local-testing --connected-device --device-id="$SERIAL" --bundle="$AAB" --output="$APKS" \
  --ks="$KEYSTORE" --ks-pass=pass:android --ks-key-alias=androiddebugkey --key-pass=pass:android \
  > "$OUT/$LABEL-install.log" 2>&1 || die "bundletool could not build the APKs; see $OUT/$LABEL-install.log"
adb -s "$SERIAL" uninstall "$PACKAGE" >/dev/null 2>&1 || true
adb -s "$SERIAL" uninstall "$TEST_PACKAGE" >/dev/null 2>&1 || true
bundletool install-apks --apks="$APKS" --device-id="$SERIAL" >> "$OUT/$LABEL-install.log" 2>&1 \
  || die "could not install the app; see $OUT/$LABEL-install.log"
adb -s "$SERIAL" install -r -t "$TEST_APK" >> "$OUT/$LABEL-install.log" 2>&1 \
  || die "could not install the test; see $OUT/$LABEL-install.log"

echo "▸ running PlayModelPackDeviceTest (log: $OUT/$LABEL-instrument.log)"
set +e
adb -s "$SERIAL" shell am instrument -w -r -e ISSA_PACK_CHECK 1 -e class "$TEST_CLASS" "$TEST_PACKAGE/$RUNNER" \
  > "$OUT/$LABEL-instrument.log" 2>&1
set -e

# The device as it was found, less the app: the pack's 165 MB with it.
adb -s "$SERIAL" uninstall "$TEST_PACKAGE" >/dev/null 2>&1 || true
adb -s "$SERIAL" uninstall "$PACKAGE" >/dev/null 2>&1 || true
rm -f "$APKS"

# `am instrument` exits 0 whatever the tests did; the verdict is in what it printed.
if grep -q "^OK (1 test)" "$OUT/$LABEL-instrument.log"; then VERDICT="PASS"; else VERDICT="FAIL"; fi
{
  echo "pack check   $VERDICT"
  echo "device       $SERIAL ($(adb -s "$SERIAL" shell getprop ro.product.model 2>/dev/null | tr -d '\r'), Android $(adb -s "$SERIAL" shell getprop ro.build.version.release 2>/dev/null | tr -d '\r'))"
  echo "commit       $(git rev-parse --short HEAD 2>/dev/null || echo unknown)$([ -z "$(git status --porcelain 2>/dev/null)" ] || echo ' (dirty)')"
  echo "when         $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "bundle       debug, installed by bundletool --local-testing"
  echo
  grep -E "^OK \(|^FAILURES|^Tests run|INSTRUMENTATION_STATUS: stack=|^Error|AssertionError|Exception" "$OUT/$LABEL-instrument.log" | head -20
} > "$RECORD"
cat "$RECORD"
[ "$VERDICT" = PASS ]
