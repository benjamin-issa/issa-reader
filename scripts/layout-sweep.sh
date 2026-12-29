#!/usr/bin/env bash
#
# Layout sweep: build once, then run the layout invariants on one simulator
# width at a time, keep the screenshots, and delete the device.
#
# Two jobs share it. The sweep is run now and then, when the maintainer asks
# (.agents/skills/ui-sweep/SKILL.md). `--tests-only` is part of every release
# (.agents/skills/release/rule.md): each of the iPhone's UI tests, once.
#
#   scripts/layout-sweep.sh                     # the quick pass: three widths and the Duo
#   scripts/layout-sweep.sh --all               # every width, plus iPad
#   scripts/layout-sweep.sh --devices 375,440   # named widths
#   scripts/layout-sweep.sh --keep-devices      # leave them, for iterating
#   scripts/layout-sweep.sh --purge             # clean up after a hard kill
#   scripts/layout-sweep.sh --only DuoLayoutTests,LayoutSweepTests iphone-duo-outer
#                                               # some classes, sheets untouched
#   scripts/layout-sweep.sh --flows-everywhere  # the flow tests on every device too
#   scripts/layout-sweep.sh --no-flows 375,820  # and on none: another run has them
#   scripts/layout-sweep.sh --tests-only        # every UI test once, for a release: no sheets
#
# The layout classes (LAYOUT_CLASSES below: the invariants, the screenshots the
# contact sheets are made from, and the Duo's rail) run on every device. The
# rest of the UI suite -- the flow tests: menus, margins, downloads, sign-in,
# local books -- does not depend on the width, and runs once, on the 17 Pro
# (or the first device selected, when that is not among them). Run on all four
# quick-pass devices they took about 75 of a sweep's 100 test-minutes, and in
# 1.7.0's second candidate found no bug while multiplying the flaky failures.
#
# --tests-only runs every class on the 17 Pro, and the Duo's own on a Duo. It
# keeps pictures of failures only, leaves the tracked sheets alone, and fails on
# a skipped test: one that skips has checked nothing. The Duo's inner display is
# left out by name, because no command line can open it (rule.md, item 3).
#
# Either way .build/layout-sweep/summary.txt is the record.
#
# Four of this app's recent bugs were one bug: a subview with a rigid minimum
# width larger than its container, or a margin that drifted from the token.
# Every one was found by eye, on one simulator, after shipping. This is the
# same check, made automatic, at every width a phone comes in.
#
# Devices are created and DELETED one at a time. A booted simulator's data
# container runs to hundreds of megabytes, `simctl` never reclaims one, and the
# three already on this machine hold 9.9 GB against 45 GiB free — so seven
# retained devices would grow that on every run. One at a time means peak usage
# is one device, and the trap means a failure still cleans up.

set -euo pipefail
# Before the `cd`, so usage can find this file from wherever it was run.
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$PWD"

usage() { sed -n '10,19p' "$SELF" | sed 's/^# \{0,1\}//' >&2; exit 2; }

RUNTIME="${ISSA_SWEEP_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-0}"
SCHEME="IssaReader-iOS"
# The same file the build reads, so the sweep launches the app it just built
# rather than a bundle identifier that has drifted from it.
#
# `|| continue` rather than `[ -f "$f" ] &&`, which is what release.sh's
# `signing_value` already does and for a reason worth writing down: the `&&`
# form makes a missing file the loop's exit status, `pipefail` promotes that to
# the pipeline's, and the assignment inherits it — so under `set -e` the sweep
# died on its fourteenth line, silently, on every checkout without an optional
# `Signing.local.xcconfig`. Nothing had gone wrong; the last file simply was
# not there.
BUNDLE_ID=$(
    for f in "$ROOT/Signing.xcconfig" "$ROOT/Signing.local.xcconfig"; do
        [ -f "$f" ] || continue
        sed -n 's/^[[:space:]]*ISSA_BUNDLE_ID[[:space:]]*=[[:space:]]*//p' "$f"
    done | tail -1 | sed 's/[[:space:]]*$//'
)
[ -n "$BUNDLE_ID" ] || { echo "ISSA_BUNDLE_ID is not set in Signing.xcconfig" >&2; exit 1; }
DERIVED="$ROOT/.build/dd-sweep"
WORK="$ROOT/.build/layout-sweep"
OUT="$ROOT/docs/screenshots/sweep"
# Read from the fixture rather than retyped here. The script plants an EPUB at
# a filename derived from this uuid and the app looks for it under the same
# name, so two copies that drift produce a reader screen that silently falls
# back to downloading — from a stub server that answers 404.
FIXTURE_SOURCE="$ROOT/Apps/IssaReader-iOS/Sources/UITestSupport/FixtureLibrary.swift"
FIXTURE_READALONG_UUID=$(
    sed -n 's/.*readalongUUID = "\([0-9a-fA-F-]*\)".*/\1/p' "$FIXTURE_SOURCE" | head -1
)
if [ -z "$FIXTURE_READALONG_UUID" ]; then
    echo "error: no readalongUUID in $FIXTURE_SOURCE" >&2
    exit 1
fi

# The other books the link flow tests open (ReaderLinkToAnotherBookFlowTests'
# middle and last rows), which need the same planted EPUB as the first: the
# fixture only leaves an empty placeholder under their names, and a reader
# opened on one never gets past its spinner.
#
# Planted only for that class, which runs on its own after the main run. An
# EPUB on disk is a download to the app, so planting these for the whole run
# gave the Downloads screen rows the fixture does not expect: the menu tests
# crashed on their precondition, and every contact sheet that shows a saved
# edition (Downloads & Storage, book pages, storage figures) was shot in the
# wrong state.
LINK_CLASS=ReaderLinkToAnotherBookFlowTests
LANDSCAPE_CLASS=LandscapeReaderTests
FLOW_BOOK_UUIDS=(
  33333333-3333-4333-8333-333333333333
  66666666-6666-4666-8666-666666666666
)

# width | slug | device type | extra | runtime (empty: $RUNTIME)
#
# iPhone Duo needs iOS 27.1, which the 27.0 runtime does not list it for. Its
# rows name the runtime rather than the whole sweep moving, so every other
# device's sheet is still the 27.0 one 1.5.2 shipped against.
ALL_DEVICES=(
  "375|iphone-se3|com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation|"
  "375|iphone-13-mini|com.apple.CoreSimulator.SimDeviceType.iPhone-13-mini|"
  "390|iphone-16e|com.apple.CoreSimulator.SimDeviceType.iPhone-16e|"
  "402|iphone-17-pro|com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro|"
  "420|iphone-air|com.apple.CoreSimulator.SimDeviceType.iPhone-Air|"
  "440|iphone-17-pro-max|com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max|"
  "820|ipad-a16|com.apple.CoreSimulator.SimDeviceType.iPad-A16|"
  "402|iphone-17-pro-axxl|com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro|content_size=accessibility-extra-large"
  "466|iphone-duo-outer|com.apple.CoreSimulator.SimDeviceType.iPhone-Duo||com.apple.CoreSimulator.SimRuntime.iOS-27-1"
)
# 375 is where things break, 440 is where they stop breaking -- the 430-in-402
# bug fitted on a Pro Max, which is exactly why it survived review -- and 402 is
# this machine's daily simulator. iPhone Duo's outer display is the one layout
# that runs the reader's tools down the side, so it is in the quick pass too.
QUICK_SLUGS="iphone-se3 iphone-17-pro iphone-17-pro-max iphone-duo-outer"

MODE=quick
KEEP_DEVICES=0
FLOWS_EVERYWHERE=0
NO_FLOWS=0
# The classes that measure or draw the layout, and so run at every width. A new
# layout class goes here; anything else in the target is a flow test.
LAYOUT_CLASSES=(LayoutInvariantsTests LayoutSweepTests DuoLayoutTests)
FLOW_DEVICE=iphone-17-pro
# --tests-only: where the tests run. The Duo runs its own class and no other.
TESTS_ONLY=0
TEST_SLUGS="iphone-17-pro iphone-duo-outer"
DUO_CLASS=DuoLayoutTests
DUO_BY_HAND=DuoLayoutTests/testInnerDisplayHeldWide
WANTED=""
# One test class (or class/method) instead of the whole UI suite. Its
# screenshots stay in $WORK and the tracked contact sheets are not touched:
# sheets from a partial run would hold only that run's screens.
ONLY_TESTS=""
EXPECT_ONLY=0
for arg in "$@"; do
  if [ "$EXPECT_ONLY" = 1 ]; then ONLY_TESTS="$arg"; EXPECT_ONLY=0; continue; fi
  case "$arg" in
    --only) EXPECT_ONLY=1 ;;
    --all) MODE=all ;;
    --keep-devices) KEEP_DEVICES=1 ;;
    --flows-everywhere) FLOWS_EVERYWHERE=1 ;;
    --no-flows) NO_FLOWS=1 ;;
    --tests-only) TESTS_ONLY=1 ;;
    --devices) MODE=named ;;
    --purge)
      xcrun simctl list devices | grep -o 'issa-sweep-[^ ]*([0-9A-F-]*)' >/dev/null 2>&1 || true
      xcrun simctl list devices -j \
        | python3 -c 'import json,sys;d=json.load(sys.stdin)["devices"];[print(x["udid"]) for v in d.values() for x in v if x["name"].startswith("issa-sweep-")]' \
        | while read -r udid; do echo "  deleting $udid"; xcrun simctl delete "$udid"; done
      exit 0 ;;
    -h|--help) usage ;;
    # An option this does not know is an error, not a no-op: `--keep-device`
    # used to fall through to the defaults and delete every device the run
    # made, the opposite of what was asked, without a word.
    -*) echo "error: unknown option $arg" >&2; usage ;;
    *) WANTED="$arg"; MODE=named ;;
  esac
done
[ "$EXPECT_ONLY" = 0 ] || { echo "error: --only needs a test class" >&2; usage; }
if [ "$TESTS_ONLY" = 1 ]; then
  # It names its own tests and devices, so it goes with nothing that would
  # leave one of them out.
  if [ "$MODE" != quick ] || [ -n "$ONLY_TESTS" ] || [ "$NO_FLOWS$FLOWS_EVERYWHERE" != 00 ]; then
    echo "error: --tests-only is the whole set, on its own devices" >&2; usage
  fi
  MODE=tests
fi
ONLY_ARGS=()
LINK_ONLY_ARGS=()
# Whether --only named the link class (or one of its tests), which then gets
# its own run, as in the whole sweep.
ONLY_LINK=0
if [ -n "$ONLY_TESTS" ]; then
  OUT="$WORK/only"
  # Commas name more than one class.
  IFS=',' read -r -a only_list <<< "$ONLY_TESTS"
  for name in "${only_list[@]}"; do
    if [ "${name%%/*}" = "$LINK_CLASS" ]; then
      ONLY_LINK=1
      LINK_ONLY_ARGS+=("-only-testing:IssaLayoutUITests/$name")
    else
      ONLY_ARGS+=("-only-testing:IssaLayoutUITests/$name")
    fi
  done
else
  # Without the link class, which runs after, on books of its own, and
  # without the landscape class, which has a run of its own on the flow device:
  # it turns the phone on its side and measures the reader, and its pictures
  # (`landscape-*.png`) would become contact sheets of every sweep.
  ONLY_ARGS=("-only-testing:IssaLayoutUITests" "-skip-testing:IssaLayoutUITests/$LINK_CLASS"
             "-skip-testing:IssaLayoutUITests/$LANDSCAPE_CLASS")
  if [ "$TESTS_ONLY" = 1 ]; then
    ONLY_ARGS+=("-skip-testing:IssaLayoutUITests/$DUO_CLASS")
    OUT="$WORK/tests"
  fi
fi

SELECTED=()
for row in "${ALL_DEVICES[@]}"; do
  IFS='|' read -r width slug devtype extra runtime <<< "$row"
  case "$MODE" in
    all) SELECTED+=("$row") ;;
    quick) [[ " $QUICK_SLUGS " == *" $slug "* ]] && SELECTED+=("$row") ;;
    tests) [[ " $TEST_SLUGS " == *" $slug "* ]] && SELECTED+=("$row") ;;
    named) [[ ",$WANTED," == *",$width,"* || ",$WANTED," == *",$slug,"* ]] && SELECTED+=("$row") ;;
  esac
done
[ ${#SELECTED[@]} -gt 0 ] || { echo "no devices selected" >&2; exit 1; }

# The device the flow tests run on: the 17 Pro when it is selected, otherwise
# the first device, so that a run naming other widths still runs them once.
FLOW_SLUG=""
for row in "${SELECTED[@]}"; do
  IFS='|' read -r _ slug _ _ _ <<< "$row"
  [ "$slug" = "$FLOW_DEVICE" ] && FLOW_SLUG="$slug"
done
[ -n "$FLOW_SLUG" ] || { IFS='|' read -r _ FLOW_SLUG _ _ _ <<< "${SELECTED[0]}"; }
[ "$NO_FLOWS" = 0 ] || FLOW_SLUG=none
LAYOUT_ARGS=()
for name in "${LAYOUT_CLASSES[@]}"; do LAYOUT_ARGS+=("-only-testing:IssaLayoutUITests/$name"); done

CURRENT_UDID=""
# The link watcher, while the flow tests run (see below).
WATCHER_PID=""
stop_watcher() {
  [ -n "$WATCHER_PID" ] && kill "$WATCHER_PID" >/dev/null 2>&1 || true
  [ -n "$WATCHER_PID" ] && wait "$WATCHER_PID" >/dev/null 2>&1 || true
  WATCHER_PID=""
  # A flag a test raised and nobody delivered would be sent as a link by the
  # next watcher.
  rm -f /tmp/issa-test-link.flag /tmp/issa-test-link.ack /tmp/issa-test-link.ack.tmp
}
# The pictures in a result bundle, put where a release run on another machine
# sends them from: `failures/` in the work directory. With --only-failures,
# only what a failed test left. Never a reason to fail the sweep.
keep_pictures() {
  rm -rf "$WORK/failures/$2"
  mkdir -p "$WORK/failures"
  xcrun xcresulttool export attachments --path "$1" --output-path "$WORK/failures/$2" ${3:+"$3"} \
    >/dev/null 2>&1 || true
}

# "27 tests, 27 passed, 0 skipped", from a result bundle. A test that meets the
# failure it expects has passed, and xcodebuild says so, but the bundle counts
# it apart: nine of LayoutInvariantsTests hand the checker a broken layout.
tally() {
  xcrun xcresulttool get test-results summary --path "$1" --format json 2>/dev/null | python3 -c '
import json, sys
s = json.load(sys.stdin)
passed = s.get("passedTests", 0) + s.get("expectedFailures", 0)
print("%d tests, %d passed, %d skipped" % (s.get("totalTestCount", 0), passed, s.get("skippedTests", 0)))' \
    2>/dev/null || echo "not counted"
}

# One run's verdict, for the summary: its result bundle, what to call it,
# xcodebuild's exit status, and its log.
judge() {
  local counts; counts=$(tally "$1")
  case "$counts" in
    "not counted" | "0 tests"*)
      # A scheme whose Test action omits the UI-test target builds fine, runs
      # nothing, and exits 0. That would be the worst outcome this whole
      # exercise can produce, so it is checked rather than assumed.
      echo "error: zero tests ran: $2 — check the scheme's Test action" >&2
      FAILED=1; RESULTS+=("FAIL $2: NO TESTS RAN — $4"); return ;;
  esac
  if [ "$3" -ne 0 ]; then
    FAILED=1; RESULTS+=("FAIL $2: $counts — $4")
  elif [ "$TESTS_ONLY" = 1 ] && [[ "$counts" != *" 0 skipped" ]]; then
    FAILED=1; RESULTS+=("FAIL $2: $counts, and a skipped test has checked nothing — $4")
  else
    RESULTS+=("PASS $2: $counts")
  fi
}

cleanup() {
  local status=$?
  stop_watcher
  if [ -n "$CURRENT_UDID" ] && [ "$KEEP_DEVICES" = 0 ]; then
    echo "  cleaning up $CURRENT_UDID"
    xcrun simctl shutdown "$CURRENT_UDID" >/dev/null 2>&1 || true
    xcrun simctl delete   "$CURRENT_UDID" >/dev/null 2>&1 || true
  fi
  exit "$status"
}
trap cleanup EXIT INT TERM

# The contact sheets need Pillow, and not every python3 on a machine has it:
# three releases' quick passes ran for two hours and then failed at the
# sheets, because the python3 first on the path had lost it to an upgrade.
# Found before anything is built, as scripts/watch-ui-check.sh does. A run
# under --only or --tests-only makes no sheets and needs none.
PYTHON=""
if [ -z "$ONLY_TESTS" ] && [ "$TESTS_ONLY" = 0 ]; then
  for candidate in python3 python3.14 python3.13 python3.12 /opt/homebrew/bin/python3 /opt/homebrew/bin/python3.14 \
                   /opt/homebrew/bin/python3.13 /opt/homebrew/bin/python3.12 /usr/local/bin/python3; do
    if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import PIL' >/dev/null 2>&1; then
      PYTHON="$candidate"
      break
    fi
  done
  [ -n "$PYTHON" ] || { echo "error: no python3 with Pillow, which the contact sheets need (python3 -m pip install pillow)" >&2; exit 1; }
fi

command -v xcodegen >/dev/null || { echo "xcodegen not found" >&2; exit 1; }
xcodegen generate >/dev/null

# The per-device folders under $OUT too, not just $WORK. collect-sweep-shots
# copies by name and never deletes, so an --all run followed by a quick one
# left five stale device folders in place and make-contact-sheet.py sheeted
# them beside the three fresh ones — a regression that only shows at 402pt
# presented as fixed, with nothing marking the panels as coming from different
# code.
#
# But not `_sheets`. It holds six *tracked* contact sheets, and clearing $OUT
# wholesale deleted them before anything had been regenerated — so a failed or
# Pillow-less run left the repository's own documentation deleted.
# make-contact-sheet.py overwrites them in place on success and leaves them
# alone on failure, which is the behaviour wanted.
rm -rf "$WORK"; mkdir -p "$WORK" "$OUT"
find "$OUT" -mindepth 1 -maxdepth 1 -type d ! -name _sheets -exec rm -rf {} +

echo "▸ building once for all destinations"
# Signed, deliberately: CODE_SIGNING_ALLOWED=NO breaks the simulator keychain
# and every background download. The sweep needs neither, but the rule is not
# worth a special case.
xcodebuild build-for-testing \
    -project IssaReader.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$DERIVED" \
    > "$WORK/build.log" 2>&1 \
  || { echo "build failed — $WORK/build.log" >&2; grep -m 5 "error:" "$WORK/build.log" >&2; exit 1; }

rm -f "$DERIVED"/Build/Products/sweep-*.xctestrun
XCTESTRUN=$(ls -t "$DERIVED"/Build/Products/*.xctestrun | head -1)
PRODUCTS="$DERIVED/Build/Products/Debug-iphonesimulator"
APP="$PRODUCTS/IssaReader-iOS.app"

# The reader needs a book on disk: DownloadManager uses a background session,
# which URLProtocol cannot intercept, so the fixture cannot serve one.
# LayoutSweepTests.testReaderScreen opens it, so a generator that fails is a
# failed sweep, not a plant quietly skipped.
python3 Tools/scripts/make-readalong-fixture.py "$WORK/readalong.epub" > "$WORK/readalong.log" 2>&1 \
  || { echo "error: the reader's book could not be generated — $WORK/readalong.log" >&2; exit 1; }
# And the same book as a plain ebook, for the screens of an ebook whose
# read-along is still on the server (LayoutSweepTests.testReadAlongOffer).
python3 Tools/scripts/make-readalong-fixture.py --plain "$WORK/ebook.epub" >> "$WORK/readalong.log" 2>&1 \
  || { echo "error: the reader's ebook could not be generated — $WORK/readalong.log" >&2; exit 1; }

FAILED=0
RESULTS=()

for row in "${SELECTED[@]}"; do
  IFS='|' read -r width slug devtype extra runtime <<< "$row"
  echo "▸ $slug (${width}pt)"

  CURRENT_UDID=$(xcrun simctl create "issa-sweep-$slug-$$" "$devtype" \
      "$(scripts/simulator-runtime.py "${runtime:-$RUNTIME}")")
  xcrun simctl bootstatus "$CURRENT_UDID" -b >/dev/null

  xcrun simctl ui "$CURRENT_UDID" appearance light >/dev/null 2>&1 || true
  xcrun simctl status_bar "$CURRENT_UDID" override \
      --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
      --cellularMode active --cellularBars 4 \
      --batteryState charged --batteryLevel 100 >/dev/null 2>&1 || true
  case "$extra" in
    content_size=*) xcrun simctl ui "$CURRENT_UDID" content_size "${extra#content_size=}" >/dev/null 2>&1 || true ;;
  esac

  # Install first: there is no data container before one. xcodebuild's own
  # reinstall of the same bundle id below preserves it.
  xcrun simctl install "$CURRENT_UDID" "$APP"
  # Under both the read-along's name and the ebook's: Read opens the
  # read-along only when the server calls it aligned, which the fixture's
  # does not, so the edition the reader asks for is the ebook.
  DATA=$(xcrun simctl get_app_container "$CURRENT_UDID" "$BUNDLE_ID" data)
  mkdir -p "$DATA/Library/Application Support/Books"
  for format in readaloud ebook; do
    cp "$WORK/readalong.epub" \
       "$DATA/Library/Application Support/Books/$FIXTURE_READALONG_UUID-$format.epub"
  done
  # And a copy for the books-from-Files screens (LocalBooksFlowTests,
  # LayoutSweepTests.testLocalBooksScreen), which the app adds at launch under
  # -IssaUITestFixtureLocalImport: the system picker cannot be driven.
  mkdir -p "$DATA/tmp"
  cp "$WORK/readalong.epub" "$DATA/tmp/local-import.epub"
  # And the plain ebook, which the app puts on the device itself under
  # -IssaUITestFixtureReadAlongOffer and takes away again on every other
  # launch: planted among the downloads here, it would be a download of a
  # book the ordinary catalogue does not list.
  cp "$WORK/ebook.epub" "$DATA/tmp/readalong-offer.epub"

  RESULT="$WORK/$slug.xcresult"
  rm -rf "$RESULT"
  # The slug written into a copy of the test run, beside the original because
  # its paths are relative to the file (`__TESTROOT__`). Xcode 27.1 no longer
  # hands a TEST_RUNNER_ setting given with -xctestrun to the runner: every
  # test saw no ISSA_SWEEP_DEVICE, named its screenshots "device" and took the
  # default for every per-device rule.
  RUN_FILE="$(dirname "$XCTESTRUN")/sweep-$slug.xctestrun"
  cp "$XCTESTRUN" "$RUN_FILE"
  plutil -replace IssaLayoutUITests.EnvironmentVariables.ISSA_SWEEP_DEVICE -string "$slug" "$RUN_FILE"
  # Says it is the sweep running, so a flow test that needs the link watcher
  # fails when the watcher is missing instead of skipping.
  plutil -replace IssaLayoutUITests.EnvironmentVariables.ISSA_SWEEP -string 1 "$RUN_FILE"
  # The whole suite on the flow device (or everywhere, when asked, or what
  # --only named); the layout classes alone on the others.
  RUN_ARGS=(${ONLY_ARGS[@]+"${ONLY_ARGS[@]}"})
  SCOPE="layout and flows"
  # The link class runs after the main run, wherever the flows do.
  RUN_LINK=1
  LINK_ARGS=("-only-testing:IssaLayoutUITests/$LINK_CLASS")
  if [ -z "$ONLY_TESTS" ] && [ "$FLOWS_EVERYWHERE" = 0 ] && [ "$slug" != "$FLOW_SLUG" ]; then
    RUN_ARGS=("${LAYOUT_ARGS[@]}")
    SCOPE="layout"
    RUN_LINK=0
  fi
  if [ "$TESTS_ONLY" = 1 ]; then
    SCOPE="every test"
    if [ "$slug" != "$FLOW_SLUG" ]; then
      SCOPE="layout"
      RUN_ARGS=("-only-testing:IssaLayoutUITests/$DUO_CLASS" "-skip-testing:IssaLayoutUITests/$DUO_BY_HAND")
    fi
  fi
  if [ -n "$ONLY_TESTS" ]; then
    SCOPE="--only"
    RUN_LINK=$ONLY_LINK
    LINK_ARGS=(${LINK_ONLY_ARGS[@]+"${LINK_ONLY_ARGS[@]}"})
  fi
  echo "  $SCOPE"
  # The flow tests that send a link to the running app need the host to send
  # it (`xcrun simctl openurl`), which the app cannot do for itself. Started
  # here, for this simulator, only when the main run has flow tests, and
  # stopped after. MenuReaderDeepLinkFlowTests is one, and stays in the main
  # run: it opens the fixture's own read-along and needs nothing planted.
  stop_watcher
  # An --only naming nothing but the link class leaves the main run empty,
  # and a watcher started for it would never be stopped: the link run's own
  # would take its place in WATCHER_PID and this one would go on, stealing
  # the flag file and sending links to a simulator that is gone.
  if [ ${#RUN_ARGS[@]} -gt 0 ]; then
    if [ "$SCOPE" != "layout" ]; then
      scripts/deliver-test-links.sh "$CURRENT_UDID" >/dev/null 2>&1 &
      WATCHER_PID=$!
    fi
    set +e
    # The UI suite alone. IssaSharedTests joined the scheme's Test action on
    # this branch, and with ~60 unit tests in the same xctestrun the "zero tests
    # ran" check below could never fire again — a scheme that dropped the UI
    # target would have run the unit suite on each simulator, copied no
    # screenshots and printed "ok". Restricting the run restores the check's
    # meaning, and stops the unit suite running once per device width. It also
    # keeps out IssaLiveUITests, which is in the same scheme and would only skip.
    #
    # `-collect-test-diagnostics never`: without it Xcode 27 runs `simctl
    # diagnose` once a session ends and waits on it indefinitely, so a sweep
    # whose tests had all finished would never reach the next device.
    xcodebuild test-without-building \
        -xctestrun "$RUN_FILE" \
        "${RUN_ARGS[@]}" \
        -destination "platform=iOS Simulator,id=$CURRENT_UDID" \
        -resultBundlePath "$RESULT" \
        -parallel-testing-enabled NO \
        -collect-test-diagnostics never \
        TEST_RUNNER_ISSA_SWEEP_DEVICE="$slug" \
        > "$WORK/$slug.log" 2>&1
    status=$?
    set -e
    stop_watcher

    # Extract before deleting the device, and before reacting to the status: a
    # failing sweep is exactly when the screenshots are wanted.
    rm -rf "$WORK/$slug-attachments"
    if [ "$TESTS_ONLY" = 1 ]; then
      : # no pictures but a failure's, below
    elif ! xcrun xcresulttool export attachments \
        --path "$RESULT" --output-path "$WORK/$slug-attachments" >/dev/null 2>&1; then
      echo "error: could not export attachments for $slug" >&2
      FAILED=1
      RESULTS+=("FAIL $slug: attachment export failed")
    elif ! python3 Tools/scripts/collect-sweep-shots.py \
        "$WORK/$slug-attachments" "$OUT/$slug"; then
      echo "error: could not collect screenshots for $slug" >&2
      FAILED=1
      RESULTS+=("FAIL $slug: screenshot collection failed")
    fi

    keep_pictures "$RESULT" "$slug" --only-failures

    judge "$RESULT" "$slug (${width}pt, $SCOPE)" "$status" "$WORK/$slug.log"
  fi

  # The landscape class, after the main run and with its own result bundle,
  # on the flow device only. It turns the phone on its side and measures the
  # reader, and its pictures (`landscape-*.png`) would become contact sheets of
  # every sweep, so its attachments are never collected, as the link class's
  # are not. Left out of the main run, it used to run only under --only and so
  # was never part of a release's sweep. Under --only it runs in the main run,
  # when named.
  if [ -z "$ONLY_TESTS" ] && [ "$RUN_LINK" = 1 ]; then
    echo "  $LANDSCAPE_CLASS"
    LANDSCAPE_RESULT="$WORK/$slug-landscape.xcresult"
    rm -rf "$LANDSCAPE_RESULT"
    set +e
    xcodebuild test-without-building \
        -xctestrun "$RUN_FILE" \
        "-only-testing:IssaLayoutUITests/$LANDSCAPE_CLASS" \
        -destination "platform=iOS Simulator,id=$CURRENT_UDID" \
        -resultBundlePath "$LANDSCAPE_RESULT" \
        -parallel-testing-enabled NO \
        -collect-test-diagnostics never \
        TEST_RUNNER_ISSA_SWEEP_DEVICE="$slug" \
        > "$WORK/$slug-landscape.log" 2>&1
    landscape_status=$?
    set -e
    judge "$LANDSCAPE_RESULT" "$slug ($LANDSCAPE_CLASS)" "$landscape_status" "$WORK/$slug-landscape.log"
    # The reader on its side is drawn nowhere else, so all of these are kept.
    keep_pictures "$LANDSCAPE_RESULT" "$slug-landscape"
    rm -rf "$LANDSCAPE_RESULT"
  fi

  # The link class, after the main run and with its own result bundle: the
  # extra books are planted now, when no screen that shows downloads is left to
  # shoot. Its attachments are never collected, so it cannot add to or change a
  # sheet. A failure, or no test running, fails the device as the main run's do.
  if [ "$RUN_LINK" = 1 ]; then
    echo "  $LINK_CLASS"
    # The container is looked up again: the main run's reinstall of the app
    # gave it a new one, and the fixture's own book is planted in it too.
    DATA=$(xcrun simctl get_app_container "$CURRENT_UDID" "$BUNDLE_ID" data)
    mkdir -p "$DATA/Library/Application Support/Books"
    for format in readaloud ebook; do
      for uuid in "$FIXTURE_READALONG_UUID" "${FLOW_BOOK_UUIDS[@]}"; do
        cp "$WORK/readalong.epub" "$DATA/Library/Application Support/Books/$uuid-$format.epub"
      done
    done
    LINK_RESULT="$WORK/$slug-links.xcresult"
    rm -rf "$LINK_RESULT"
    # Never two at once: whichever is running is stopped first.
    stop_watcher
    scripts/deliver-test-links.sh "$CURRENT_UDID" >/dev/null 2>&1 &
    WATCHER_PID=$!
    set +e
    xcodebuild test-without-building \
        -xctestrun "$RUN_FILE" \
        "${LINK_ARGS[@]}" \
        -destination "platform=iOS Simulator,id=$CURRENT_UDID" \
        -resultBundlePath "$LINK_RESULT" \
        -parallel-testing-enabled NO \
        -collect-test-diagnostics never \
        TEST_RUNNER_ISSA_SWEEP_DEVICE="$slug" \
        > "$WORK/$slug-links.log" 2>&1
    link_status=$?
    set -e
    stop_watcher
    judge "$LINK_RESULT" "$slug ($LINK_CLASS)" "$link_status" "$WORK/$slug-links.log"
    keep_pictures "$LINK_RESULT" "$slug-links" --only-failures
    rm -rf "$LINK_RESULT"
  fi

  xcrun simctl shutdown "$CURRENT_UDID" >/dev/null 2>&1 || true
  [ "$KEEP_DEVICES" = 0 ] && xcrun simctl delete "$CURRENT_UDID"
  CURRENT_UDID=""
  rm -rf "$RESULT"
done

# Not `|| true`. Without Pillow the import raises, every device still reported
# "ok", and the script named a sheets directory it had never written — while
# the sheets are documented as the only coverage for inner-padding drift.
if [ -n "$ONLY_TESTS" ] || [ "$TESTS_ONLY" = 1 ]; then
  : # not a sweep; the tracked sheets stay as they are
elif ! "$PYTHON" Tools/scripts/make-contact-sheet.py "$OUT"; then
  echo "error: contact sheets were not written" >&2
  FAILED=1
  RESULTS+=("FAIL contact sheets")
fi

{
  echo "iphone ui tests  IssaLayoutUITests, $([ "$TESTS_ONLY" = 1 ] && echo "every test once (--tests-only)" || echo "sweep: ${*:-the quick pass}")"
  # Dirty by `git status`: an untracked source file is compiled too.
  echo "commit           $(git rev-parse --short HEAD 2>/dev/null || echo unknown)$([ -z "$(git status --porcelain 2>/dev/null)" ] || echo ' (dirty)')"
  echo "when             $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo
  for line in ${RESULTS[@]+"${RESULTS[@]}"}; do echo "$line"; done
} > "$WORK/summary.txt"
echo
cat "$WORK/summary.txt"
if [ "$TESTS_ONLY" = 0 ]; then
  echo "screenshots: $OUT"
  [ -n "$ONLY_TESTS" ] || echo "contact sheets: $OUT/_sheets"
fi
exit "$FAILED"
