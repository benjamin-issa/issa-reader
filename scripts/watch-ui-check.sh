#!/usr/bin/env bash
#
# Watch UI check: build the Watch app and its UI tests once, then run all of
# IssaWatchUITests on one Watch simulator at a time, keep the screenshots,
# make one contact sheet per size of Watch, and delete the simulator.
#
#   scripts/watch-ui-check.sh                   # all three sizes: 42 mm, 46 mm and the 49 mm Ultra
#   scripts/watch-ui-check.sh 42mm,49mm         # named sizes
#   scripts/watch-ui-check.sh --only WatchPlayerTests 46mm
#                                               # some classes; the tracked sheets are left alone
#   scripts/watch-ui-check.sh --keep-devices    # leave the simulators, for iterating
#   scripts/watch-ui-check.sh --purge           # clean up after a hard kill
#
# The Watch app has no server behind it here. Every screen is opened from a
# fixture scene (`-IssaUITestFixture -IssaUITestScene <name>`), over books
# that are a real read-along bundled with Debug builds, so the screens that
# open a book open it in the real player and play it through the real engine.
#
# Three sizes, because the smallest is where a word is cut short and the
# largest is where a layout that only ever grew is found out: 42 mm and 46 mm
# are the two current cases, and the 49 mm Ultra is the widest glass there is.
#
# What it leaves, all under .build/watch-ui-check/:
#   summary.txt          PASS or FAIL for each size, and why
#   <size>/              that size's screenshots, by screen
#   <size>.log           xcodebuild's own account
# and, from a whole run only, the contact sheets a person reads by eye:
#   docs/screenshots/watch/_sheets/watch-<size>.png
#
# The simulators are created and DELETED one at a time, for the reason
# scripts/layout-sweep.sh gives: a booted simulator's data runs to hundreds
# of megabytes and `simctl` never reclaims one.

set -euo pipefail
# Before the `cd`, so usage can find this file from wherever it was run.
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$PWD"

usage() { sed -n '7,12p' "$SELF" | sed 's/^# \{0,1\}//' >&2; exit 2; }

RUNTIME=$(scripts/simulator-runtime.py com.apple.CoreSimulator.SimRuntime.watchOS-27-0)
WATCHOS=${RUNTIME##*watchOS-}; WATCHOS=${WATCHOS//-/.}
SCHEME="IssaReader-Watch"
TARGET="IssaWatchUITests"
DERIVED="$ROOT/.build/dd-watch-check"
WORK="$ROOT/.build/watch-ui-check"
SHEETS="$ROOT/docs/screenshots/watch/_sheets"

# size | device type | what the sheet calls it
ALL_DEVICES=(
  "42mm|com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Series-12-42mm|Apple Watch Series 12, 42 mm"
  "46mm|com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Series-12-46mm|Apple Watch Series 12, 46 mm"
  "49mm|com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Ultra-4-49mm|Apple Watch Ultra 4, 49 mm"
)

KEEP_DEVICES=0
WANTED=""
# Some test classes (or class/method) instead of all of them. The tracked
# contact sheets are then left as they are: sheets from a partial run would
# hold only that run's screens.
ONLY_TESTS=""
EXPECT_ONLY=0
for arg in "$@"; do
  if [ "$EXPECT_ONLY" = 1 ]; then ONLY_TESTS="$arg"; EXPECT_ONLY=0; continue; fi
  case "$arg" in
    --only) EXPECT_ONLY=1 ;;
    --keep-devices) KEEP_DEVICES=1 ;;
    --purge)
      xcrun simctl list devices -j \
        | python3 -c 'import json,sys;d=json.load(sys.stdin)["devices"];[print(x["udid"]) for v in d.values() for x in v if x["name"].startswith("issa-watch-check-")]' \
        | while read -r udid; do echo "  deleting $udid"; xcrun simctl delete "$udid"; done
      exit 0 ;;
    -h|--help) usage ;;
    # An option this does not know is an error, not a no-op.
    -*) echo "error: unknown option $arg" >&2; usage ;;
    *) WANTED="$arg" ;;
  esac
done
[ "$EXPECT_ONLY" = 0 ] || { echo "error: --only needs a test class" >&2; usage; }

ONLY_ARGS=("-only-testing:$TARGET")
if [ -n "$ONLY_TESTS" ]; then
  ONLY_ARGS=()
  # Commas name more than one class.
  IFS=',' read -r -a only_list <<< "$ONLY_TESTS"
  for name in "${only_list[@]}"; do ONLY_ARGS+=("-only-testing:$TARGET/$name"); done
fi

SELECTED=()
for row in "${ALL_DEVICES[@]}"; do
  IFS='|' read -r size _ _ <<< "$row"
  if [ -z "$WANTED" ] || [[ ",$WANTED," == *",$size,"* ]]; then SELECTED+=("$row"); fi
done
[ ${#SELECTED[@]} -gt 0 ] || { echo "error: no such size: $WANTED (42mm, 46mm, 49mm)" >&2; exit 2; }
# The sheets are a whole run's: every class, at every size.
WHOLE=0
[ -z "$ONLY_TESTS" ] && [ ${#SELECTED[@]} = ${#ALL_DEVICES[@]} ] && WHOLE=1

# The contact sheets need Pillow, and not every python3 on a machine has it.
# Found before anything is built: a run that ends without its sheets has not
# shown anyone the screens.
PYTHON=""
for candidate in python3 python3.14 python3.13 python3.12 /opt/homebrew/bin/python3 /opt/homebrew/bin/python3.14 \
                 /opt/homebrew/bin/python3.13 /opt/homebrew/bin/python3.12 /usr/local/bin/python3; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import PIL' >/dev/null 2>&1; then
    PYTHON="$candidate"
    break
  fi
done
[ -n "$PYTHON" ] || { echo "error: no python3 with Pillow, which the contact sheets need (python3 -m pip install pillow)" >&2; exit 1; }

mkdir -p "$WORK"
rm -rf "$WORK"/*.log "$WORK/summary.txt" "$WORK"/*-attachments "$WORK"/*.xcresult
for row in "${SELECTED[@]}"; do
  IFS='|' read -r size _ _ <<< "$row"
  rm -rf "${WORK:?}/$size"
done

RESULTS=()
FAILED=0
pass() { RESULTS+=("PASS $1"); }
fail() { RESULTS+=("FAIL $1"); FAILED=1; }

CURRENT_UDID=""
finish() {
  local status=$?
  trap - EXIT
  if [ -n "$CURRENT_UDID" ] && [ "$KEEP_DEVICES" = 0 ]; then
    xcrun simctl shutdown "$CURRENT_UDID" >/dev/null 2>&1 || true
    xcrun simctl delete "$CURRENT_UDID" >/dev/null 2>&1 || true
  fi
  if [ "$status" != 0 ] && [ "$FAILED" = 0 ]; then
    fail "run: stopped early (exit $status); the sizes after that point did not run"
  fi
  {
    echo "watch ui check  $TARGET on ${RUNTIME##*.}$([ -z "$ONLY_TESTS" ] || echo "  --only $ONLY_TESTS")"
    # Dirty by `git status`, not `git diff`: an untracked source file is
    # compiled too, and is part of what was tested.
    echo "commit          $(git rev-parse --short HEAD 2>/dev/null || echo unknown)$([ -z "$(git status --porcelain 2>/dev/null)" ] || echo ' (dirty)')"
    echo "when            $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo
    for line in ${RESULTS[@]+"${RESULTS[@]}"}; do echo "$line"; done
  } > "$WORK/summary.txt"
  echo
  cat "$WORK/summary.txt"
  if [ "$status" = 0 ]; then exit "$FAILED"; else exit "$status"; fi
}
trap finish EXIT
trap 'exit 130' INT TERM

command -v xcodegen >/dev/null || { fail "build: xcodegen not found"; exit 1; }
xcodegen generate >/dev/null

echo "▸ building once for all three sizes"
# Signed, deliberately: the rule for simulator builds has no special case.
set +e
xcodebuild build-for-testing \
    -project IssaReader.xcodeproj \
    -scheme "$SCHEME" \
    -configuration Debug \
    -destination 'generic/platform=watchOS Simulator' \
    -derivedDataPath "$DERIVED" \
    > "$WORK/build.log" 2>&1
status=$?
set -e
# By the line, not the exit status alone: a wrapper's exit code has hidden a
# failed build here before.
if [ "$status" != 0 ] || ! grep -q "TEST BUILD SUCCEEDED" "$WORK/build.log"; then
  fail "build: failed — $WORK/build.log"
  grep -m 5 "error:" "$WORK/build.log" >&2 || true
  exit 1
fi
XCTESTRUN=$(ls -t "$DERIVED"/Build/Products/*.xctestrun | head -1)

for row in "${SELECTED[@]}"; do
  IFS='|' read -r size devtype label <<< "$row"
  echo "▸ $size"

  CURRENT_UDID=$(xcrun simctl create "issa-watch-check-$size-$$" "$devtype" "$RUNTIME")
  xcrun simctl bootstatus "$CURRENT_UDID" -b >/dev/null

  RESULT="$WORK/$size.xcresult"
  rm -rf "$RESULT"
  set +e
  # `-collect-test-diagnostics never`: without it Xcode 27 runs `simctl
  # diagnose` once a session ends and waits on it indefinitely, so a run
  # whose tests had all passed would never reach the next size.
  xcodebuild test-without-building \
      -xctestrun "$XCTESTRUN" \
      "${ONLY_ARGS[@]}" \
      -destination "platform=watchOS Simulator,id=$CURRENT_UDID" \
      -resultBundlePath "$RESULT" \
      -parallel-testing-enabled NO \
      -collect-test-diagnostics never \
      > "$WORK/$size.log" 2>&1
  status=$?
  set -e

  # The verdict, from the result bundle and not from xcodebuild's last line:
  # these are XCTest cases, whose "Executed N tests" lines are true, but the
  # log ends with a second such line for a test library with nothing in it,
  # "Executed 0 tests", and reading the wrong one has called a run empty
  # before. The bundle counts every test once.
  counts=$(xcrun xcresulttool get test-results summary --path "$RESULT" --format json 2>/dev/null \
    | "$PYTHON" -c 'import json,sys
s = json.load(sys.stdin)
print(s.get("totalTestCount", 0), s.get("passedTests", 0), s.get("failedTests", 0), s.get("skippedTests", 0))' \
    2>/dev/null || echo "0 0 0 0")
  read -r total passed failed skipped <<< "$counts"
  executed=$(grep -E 'Executed [1-9][0-9]* tests?, with [0-9]+ failures?' "$WORK/$size.log" | tail -1 | sed 's/^[[:space:]]*//' || true)

  # Extracted before the simulator is deleted, and before reacting to the
  # verdict: a failing run is exactly when the pictures are wanted.
  shots=0
  problems=()
  rm -rf "$WORK/$size-attachments"
  if ! xcrun xcresulttool export attachments \
      --path "$RESULT" --output-path "$WORK/$size-attachments" >/dev/null 2>&1; then
    problems+=("the screenshots could not be exported")
  elif ! "$PYTHON" Tools/scripts/collect-watch-shots.py "$WORK/$size-attachments" "$WORK/$size"; then
    problems+=("no screenshots were collected")
  else
    shots=$(find "$WORK/$size" -name '*.png' | wc -l | tr -d ' ')
  fi
  rm -rf "$WORK/$size-attachments"

  # A scheme whose Test action omits the UI-test target builds fine, runs
  # nothing, and exits 0. Checked, not assumed.
  if [ "$total" = 0 ]; then
    problems+=("no tests ran: check the scheme's Test action")
  else
    [ "$failed" = 0 ] || problems+=("$failed of $total tests failed")
    # A test that skips has not looked at its screen.
    [ "$skipped" = 0 ] || problems+=("$skipped of $total tests skipped")
    if [ "$status" != 0 ] && [ "$failed" = 0 ]; then
      problems+=("xcodebuild exit $status after ${executed:-no \"Executed\" line}")
    fi
  fi

  if [ "$WHOLE" = 1 ] && [ "$shots" != 0 ]; then
    # Not `|| true`: the sheets are what a person reads, and a size without
    # one has not been looked at.
    if ! "$PYTHON" Tools/scripts/make-watch-contact-sheet.py \
        "$WORK/$size" "$SHEETS/watch-$size.png" "$label · watchOS $WATCHOS"; then
      problems+=("the contact sheet was not written")
    fi
  fi

  if [ ${#problems[@]} = 0 ]; then
    pass "$size: $total tests, $passed passed, $shots screenshots"
  else
    joined=$(printf '%s; ' "${problems[@]}")
    fail "$size: ${joined%; } (see $WORK/$size.log)"
  fi

  xcrun simctl shutdown "$CURRENT_UDID" >/dev/null 2>&1 || true
  [ "$KEEP_DEVICES" = 0 ] && xcrun simctl delete "$CURRENT_UDID"
  CURRENT_UDID=""
  rm -rf "$RESULT"
done

if [ "$WHOLE" = 1 ]; then
  echo "  contact sheets: $SHEETS"
else
  echo "  a partial run: the contact sheets in $SHEETS are as they were"
fi
exit "$FAILED"
