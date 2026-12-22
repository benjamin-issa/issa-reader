#!/usr/bin/env bash
#
# The foldable walk: an open book folded and unfolded on a foldable, item 3
# of the Android release rule in .agents/skills/release/rule.md (1.12.1). The
# Android twin of the walk the iPhone Duo's inner display gets in Device Hub.
#
#   scripts/android-fold-walk.sh <label>                               # no book: the screen showing
#   scripts/android-fold-walk.sh <label> --book <uuid> [--narrated <uuid>]
#   scripts/android-fold-walk.sh <label> --book current               # the book open on screen
#   scripts/android-fold-walk.sh <label> --serial <serial> ...         # a foldable already attached
#   scripts/android-fold-walk.sh <label> --install                     # a fresh debug build first
#   scripts/android-fold-walk.sh --states-self-test                    # the fold-state lookup, on canned lists
#
# On a foldable emulator it starts itself (the AVD issa-fold-walk, a Pixel 9
# Pro Fold on the installed API 36 image, made with --create if it is not
# there yet), headless, and shuts it down at the end unless --keep. Or on any
# attached foldable with --serial: a real one is the better check. Folding a
# phone shut locks it unless it is set to stay unlocked on fold: the script
# sets that on its own emulator, and dismisses the lock screen after each
# fold, which only a phone with no PIN lets it do.
#
# Every fold and unfold is checked to have been handled in place, since the
# activity declares the fold's changes its own (android:configChanges): no
# relaunch, destroy or create of the app's activity in the event log (the
# system keeps one activity record through a relaunch, so the record alone
# cannot tell), the same record still showing, laid out again at the
# display's new width. Then, with --book (the app signed in on the device:
# run scripts/android-live-check.sh against it first, which leaves it so):
#
#   1. the book opened by issareader://book/<uuid> on the inner display, open
#      flat (or, with --book current, the one already open there: a book
#      from the device's own files, which no link names), and turned past
#      its first spread;
#   2. three rounds of fold and unfold: shut, one page holding the same words;
#      open, the spread again (reader.spread) with the same first 40
#      characters at the top of its left page;
#   3. the book pose (half open like a book): still a spread;
#   4. one round with the Aa sheet open: the sheet and the place both kept;
#   5. with --narrated <uuid>, the table pose (turned, half open, a narrated
#      book): the passage above the fold and the player below
#      (reader.tablePose).
#
# Everything lands in .build/android-fold-walk/<label>/: summary.txt with a
# PASS or FAIL per check, a screenshot per step, and each step's screen as
# UI Automator saw it. Exits 1 if any check failed.

set -euo pipefail
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$PWD"

usage() { sed -n '7,12p' "$SELF" | sed 's/^# \{0,1\}//' >&2; exit 2; }

# The device-state service's id for a pose, from its list of states
# (`cmd device_state print-states`, in $STATES): the first state whose whole
# name is one of the words given, case aside, or with --containing the first
# whose name holds one of them. Whole names for open and closed: AOSP's
# foldables list CLOSED, HALF_OPENED and OPENED, and "opened" is inside
# HALF_OPENED, which a search by containing found first, so the walk's "open
# flat" was half open; a list naming UNFOLDED before FOLDED would have made
# "folded" find the open state.
STATES=""
state_id() {
  python3 - "$STATES" "$@" <<'PY'
import re, sys
path, *args = sys.argv[1:]
containing = args[:1] == ["--containing"]
words = [w.lower() for w in (args[1:] if containing else args)]
text = open(path).read()
for match in re.finditer(r"identifier=(\d+)[^\n]*?name='([^']*)'", text):
    name = match.group(2).lower()
    if any(w in name for w in words) if containing else name in words:
        print(match.group(1)); break
PY
}

# The lookup tried on two canned lists, AOSP's (the emulator's foldables) and
# one named the other way round, without a device.
states_self_test() {
  local dir status=0 list want got
  dir="$(mktemp -d "${TMPDIR:-/tmp}/issa-fold-states.XXXXXX")"
  cat > "$dir/aosp.txt" <<'EOF'
Supported states: [
  DeviceState{identifier=0, name='CLOSED', app_accessible=true, cancel_when_requester_not_on_top=false},
  DeviceState{identifier=1, name='HALF_OPENED', app_accessible=true, cancel_when_requester_not_on_top=false},
  DeviceState{identifier=2, name='OPENED', app_accessible=true, cancel_when_requester_not_on_top=false},
  DeviceState{identifier=3, name='REAR_DISPLAY', app_accessible=true, cancel_when_requester_not_on_top=true},
  DeviceState{identifier=4, name='CONCURRENT_INNER_DEFAULT', app_accessible=true, cancel_when_requester_not_on_top=true},
]
EOF
  cat > "$dir/folded.txt" <<'EOF'
Supported states: [
  DeviceState{identifier=0, name='UNFOLDED', app_accessible=true},
  DeviceState{identifier=1, name='HALF_FOLDED', app_accessible=true},
  DeviceState{identifier=2, name='FOLDED', app_accessible=true},
]
EOF
  for list in "aosp:0 1 2" "folded:2 1 0"; do
    want="${list#*:}"; list="${list%%:*}"
    STATES="$dir/$list.txt"
    got="$(state_id closed folded) $(state_id --containing half tent) $(state_id opened unfolded open)"
    if [ "$got" = "$want" ]; then
      echo "  PASS $list: closed, half open, open are $got"
    else
      echo "  FAIL $list: closed, half open, open are $got, not $want"; status=1
    fi
  done
  rm -rf "$dir"
  return $status
}

LABEL="" SERIAL="" BOOK="" NARRATED="" INSTALL=0 CREATE=0 KEEP=0 BAD=""
AVD="${ISSA_FOLD_AVD:-issa-fold-walk}"
while [ $# -gt 0 ]; do
  case "$1" in
    --serial) if [ $# -ge 2 ]; then SERIAL="$2"; shift; else BAD="--serial needs a device serial (adb devices)"; fi ;;
    --book) if [ $# -ge 2 ]; then BOOK="$2"; shift; else BAD="--book needs a book's uuid"; fi ;;
    --narrated) if [ $# -ge 2 ]; then NARRATED="$2"; shift; else BAD="--narrated needs a read-along's uuid"; fi ;;
    --avd) if [ $# -ge 2 ]; then AVD="$2"; shift; else BAD="--avd needs a name"; fi ;;
    --install) INSTALL=1 ;;
    --create) CREATE=1 ;;
    --keep) KEEP=1 ;;
    --states-self-test) states_self_test; exit $? ;;
    --*) BAD="unknown option $1" ;;
    *) if [ -z "$LABEL" ]; then LABEL="$1"; else BAD="unexpected argument $1"; fi ;;
  esac
  shift
done
[ -n "$LABEL" ] || usage
case "$LABEL" in
  *[!A-Za-z0-9._-]*|.|..) echo "error: a label is letters, digits, dots, dashes and underscores" >&2; exit 2 ;;
esac
for uuid in "${BOOK#current}" "$NARRATED"; do
  case "$uuid" in
    ""|*[!A-Za-z0-9-]*) [ -z "$uuid" ] || { echo "error: a book is named by its uuid" >&2; exit 2; } ;;
  esac
done

# ── The record ────────────────────────────────────────────────────────────

OUT="$ROOT/.build/android-fold-walk/$LABEL"
rm -rf "$OUT"
mkdir -p "$OUT"
RESULTS=()
FAILED=0
pass() { RESULTS+=("PASS $1"); echo "  PASS $1"; }
fail() { RESULTS+=("FAIL $1"); echo "  FAIL $1"; FAILED=1; }
die() { echo "error: $1" >&2; fail "setup: $1"; exit 1; }

PACKAGE=com.benjaminissa.issareader
ACTIVITY=$PACKAGE/.app.MainActivity
DEVICE=""
EMULATOR=""

finish() {
  local status=$?
  trap - EXIT
  if [ -n "$EMULATOR" ] && [ "$KEEP" = 0 ]; then
    adb -s "$SERIAL" emu kill >/dev/null 2>&1 || true
    wait "$EMULATOR" 2>/dev/null || true
  fi
  if [ "$status" != 0 ] && [ "$FAILED" = 0 ]; then
    fail "run: stopped early (exit $status); the checks after that point did not run"
  fi
  {
    echo "device   $DEVICE"
    echo "label    $LABEL"
    echo "book     ${BOOK:-none (the screen showing)}"
    echo "narrated ${NARRATED:-none}"
    echo "when     $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo
    for line in ${RESULTS[@]+"${RESULTS[@]}"}; do echo "$line"; done
  } > "$OUT/summary.txt"
  echo
  cat "$OUT/summary.txt"
  if [ "$status" = 0 ]; then exit "$FAILED"; else exit "$status"; fi
}
trap finish EXIT
trap 'exit 130' INT TERM

if [ -n "$BAD" ]; then usage; fi
command -v adb >/dev/null || die "adb not found (Android SDK platform-tools)"
command -v python3 >/dev/null || die "python3 not found"
SDK_ROOT="${ANDROID_HOME:-$HOME/Library/Android/sdk}"

# ── The device ────────────────────────────────────────────────────────────

if [ -z "$SERIAL" ]; then
  EMULATOR_BIN="$SDK_ROOT/emulator/emulator"
  [ -x "$EMULATOR_BIN" ] || die "no emulator at $EMULATOR_BIN"
  if ! "$EMULATOR_BIN" -list-avds | grep -x "$AVD" > /dev/null; then
    [ "$CREATE" = 1 ] || die "no AVD named $AVD; --create makes it (a Pixel 9 Pro Fold on the API 36 image)"
    AVDMANAGER="$SDK_ROOT/cmdline-tools/latest/bin/avdmanager"
    [ -x "$AVDMANAGER" ] || die "no avdmanager at $AVDMANAGER"
    echo no | "$AVDMANAGER" create avd -n "$AVD" -d pixel_9_pro_fold \
      -k "system-images;android-36;google_apis_playstore;arm64-v8a" > "$OUT/avd.log" 2>&1 \
      || die "could not create $AVD; see $OUT/avd.log"
  fi
  # A port of its own, so an emulator someone else is running is not this one.
  PORT=5584
  SERIAL="emulator-$PORT"
  adb -s "$SERIAL" get-state >/dev/null 2>&1 && die "$SERIAL is already running; shut it down or name it with --serial"
  echo "▸ starting $AVD headless (log: $OUT/emulator.log)"
  "$EMULATOR_BIN" -avd "$AVD" -port "$PORT" -no-window -gpu swiftshader_indirect -no-snapshot -no-audio -no-boot-anim \
    > "$OUT/emulator.log" 2>&1 &
  EMULATOR=$!
  booted=""
  for _ in $(seq 1 180); do
    if [ "$(adb -s "$SERIAL" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; then booted=1; break; fi
    kill -0 "$EMULATOR" 2>/dev/null || die "the emulator stopped while booting; see $OUT/emulator.log"
    sleep 2
  done
  [ -n "$booted" ] || die "$AVD did not finish booting in six minutes"
fi
export ANDROID_SERIAL="$SERIAL"
adb get-state >/dev/null 2>&1 || die "device $SERIAL is not ready (adb devices)"
SDK=$(adb shell getprop ro.build.version.sdk | tr -d '\r')
DEVICE="$SERIAL, $(adb shell getprop ro.product.model | tr -d '\r'), Android $(adb shell getprop ro.build.version.release | tr -d '\r') (API $SDK)"
echo "▸ $DEVICE"
adb shell settings put global window_animation_scale 0 >/dev/null 2>&1 || true
adb shell settings put global transition_animation_scale 0 >/dev/null 2>&1 || true
if [ -n "$EMULATOR" ] || [ "$(adb shell getprop ro.boot.qemu | tr -d '\r')" = 1 ]; then
  # An emulator only, never a phone: awake, no lock screen, and unlocked on a fold.
  adb shell svc power stayon true >/dev/null 2>&1 || true
  adb shell locksettings set-disabled true >/dev/null 2>&1 || true
  adb shell settings put system fold_lock_behavior_setting stay_awake_on_fold_key >/dev/null 2>&1 || true
  # Android's "Viewing full screen" notice shows the first time an app hides
  # the bars on a device, over the page the walk reads. An emulator that has
  # never seen it is told it has.
  adb shell settings put secure immersive_mode_confirmations confirmed >/dev/null 2>&1 || true
fi

# ── Folding it ────────────────────────────────────────────────────────────
#
# Through the device-state service, which a real foldable and the emulator's
# foldables both have: its states are read from the device, by name, so the
# script holds no number of its own. The emulator console's fold and unfold
# are the fallback where the service will not be told.

adb shell cmd device_state print-states > "$OUT/device-states.txt" 2>&1 || true
STATES="$OUT/device-states.txt"
CLOSED=$(state_id closed folded)
HALF=$(state_id --containing half tent)
OPEN=$(state_id opened unfolded open)
[ -n "$CLOSED" ] && [ -n "$OPEN" ] || die "$SERIAL lists no closed and open states (see $OUT/device-states.txt): is it a foldable?"
# Three poses, three states: one standing for two would walk the same pose
# twice under two names.
if [ "$OPEN" = "$CLOSED" ] || [ "$OPEN" = "$HALF" ] || [ "$CLOSED" = "$HALF" ]; then
  die "$SERIAL's closed ($CLOSED), half open (${HALF:-none}) and open ($OPEN) states are not three (see $OUT/device-states.txt)"
fi

pose() {
  local id
  case "$1" in
    closed) id=$CLOSED ;;
    half) id=$HALF ;;
    open) id=$OPEN ;;
  esac
  if [ -n "$id" ] && adb shell cmd device_state state "$id" > /dev/null 2>&1; then
    :
  elif [ "$1" = closed ]; then
    adb emu fold > /dev/null 2>&1 || return 1
  elif [ "$1" = open ]; then
    adb emu unfold > /dev/null 2>&1 || return 1
  else
    return 1
  fi
  # A fold can bring the lock screen up over the app, which keeps its
  # activity underneath: woken and dismissed, where there is no PIN.
  sleep 2
  adb shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
  adb shell wm dismiss-keyguard >/dev/null 2>&1 || true
  # The window settles: the display swaps, the insets arrive, the reader
  # lays its chapter out again.
  sleep 3
}

# Turned on its side, and seen to be. A foldable keeps a rotation lock for
# each way it is held and puts that one back when it is folded, so a turn
# asked for once can be undone by the fold after it: 1.13.0's first walk tried
# the table pose with the screen upright, on both servers.
turn_sideways() {
  local _
  for _ in 1 2 3 4 5; do
    adb shell settings put system accelerometer_rotation 0 > /dev/null 2>&1 || true
    adb shell cmd window user-rotation lock 1 > /dev/null 2>&1 \
      || adb shell settings put system user_rotation 1 > /dev/null 2>&1 || true
    sleep 3
    if [ "$(adb shell dumpsys window displays 2>/dev/null | grep -c "mRotation=ROTATION_90")" != 0 ]; then return 0; fi
  done
  return 1
}

# ── Reading the screen ────────────────────────────────────────────────────

# The task's top activity record, by its hash: a recreated activity is a new one.
activity_record() {
  # sed, not head: head stops reading, and under pipefail the pipe it
  # leaves broken ends the script.
  { adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' \
    | grep -E "topResumedActivity|mResumedActivity|ResumedActivity:" | grep -o "ActivityRecord{[0-9a-f]*" | sed -n 1p; } || true
}

# The display that is on: a foldable has two, and screencap wants to be told.
active_display() {
  # Read whole: a reader that stops early leaves a broken pipe, which
  # pipefail would make this script's end.
  { adb shell dumpsys display | python3 -c '
import re, sys
for line in sys.stdin.read().splitlines():
    m = re.search(r"DisplayDeviceInfo\{.*?uniqueId=\"local:(\d+)\".*?, state (ON|OFF)", line)
    if m and m.group(2) == "ON":
        print(m.group(1))
        break'; } || true
}

# The screen as UI Automator sees it, saved as <step>.xml, with a screenshot beside it.
look() {
  local display
  adb shell uiautomator dump /sdcard/fold-walk.xml > /dev/null 2>&1 || true
  adb exec-out cat /sdcard/fold-walk.xml > "$OUT/$1.xml" 2>/dev/null || true
  display=$(active_display)
  adb exec-out screencap -p ${display:+-d "$display"} > "$OUT/$1.png" 2>/dev/null || true
}

# One field of the first node with this resource id (a test tag) in a step's
# screen: bounds, content-desc, or "width" from its bounds; empty if absent.
node() {
  python3 - "$OUT/$1.xml" "$2" "$3" <<'PY'
import re, sys
import xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    sys.exit(0)
for n in root.iter("node"):
    if n.get("resource-id") == sys.argv[2]:
        if sys.argv[3] == "width":
            x1, _, x2, _ = map(int, re.findall(r"-?\d+", n.get("bounds", "")))
            print(x2 - x1)
        else:
            print(n.get(sys.argv[3], ""))
        break
PY
}

# The display's width now, in pixels.
display_width() {
  adb shell wm size 2>/dev/null | tr -d '\r' | awk -F'[ x]' '/Override size/ {w=$3} /Physical size/ && !w {w=$3} END {print w}'
}

# Its height, the same way: its width once the device is turned on its side.
display_height() {
  adb shell wm size 2>/dev/null | tr -d '\r' | awk -F'[ x]' '/Override size/ {h=$4} /Physical size/ && !h {h=$4} END {print h}'
}

# The widest node on screen: what the app's root was laid out at.
root_width() {
  python3 - "$OUT/$1.xml" <<'PY'
import re, sys
import xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    print(0); sys.exit(0)
widest = 0
for n in root.iter("node"):
    if n.get("package") != "com.benjaminissa.issareader":
        continue
    x1, _, x2, _ = map(int, re.findall(r"-?\d+", n.get("bounds", "0,0,0,0")))
    widest = max(widest, x2 - x1)
print(widest)
PY
}

# The app's activity restarts since the event log was last cleared: a
# relaunch for a configuration it does not handle, or a destroy and a create.
# The system keeps the same activity record through a relaunch, so the record
# alone cannot tell.
relaunches() {
  { adb logcat -b events -d 2>/dev/null | grep -E "wm_relaunch|wm_on_create_called|wm_on_destroy_called" \
    | grep -c "$PACKAGE"; } || true
}

# A fold or an unfold, checked to have been the activity's own: nothing
# relaunched, the same record afterwards, and the app laid out at the
# display's new width.
handled_in_place() {
  local step=$1 before=$2 turned=${3:-}
  local after width shown restarted
  after=$(activity_record)
  # `wm size` gives the display as it is held upright. Turned on its side for
  # the table pose, its height is the width the app is laid out at.
  if [ -n "$turned" ]; then width=$(display_height); else width=$(display_width); fi
  shown=$(root_width "$step")
  restarted=$(relaunches)
  adb logcat -b events -c > /dev/null 2>&1 || true
  if [ "${restarted:-0}" = 0 ] && [ -n "$before" ] && [ "$after" = "$before" ]; then
    pass "$step: handled in place, no relaunch ($after)"
  else
    fail "$step: the activity was relaunched or lost (${restarted:-?} lifecycle restarts; before ${before:-none}, after ${after:-none})"
  fi
  if [ -n "$width" ] && [ "$shown" -ge $(( width - 4 )) ] && [ "$shown" -le $(( width + 4 )) ]; then
    pass "$step: drawn again at the new width ($shown px)"
  else
    fail "$step: drawn at $shown px on a display $width px wide"
  fi
}

# ── The app ───────────────────────────────────────────────────────────────

if [ "$INSTALL" = 1 ]; then
  echo "▸ building and installing the app (log: $OUT/gradle.log)"
  (cd "$ROOT/Android" && ./gradlew :app:assembleDebug --console=plain) > "$OUT/gradle.log" 2>&1 \
    || die "the build failed; see $OUT/gradle.log"
  adb uninstall "$PACKAGE" > /dev/null 2>&1 || true
  adb install -r -t "$ROOT/Android/app/build/outputs/apk/debug/app-debug.apk" > "$OUT/install.log" 2>&1 \
    || die "could not install the app; see $OUT/install.log"
  adb shell pm grant "$PACKAGE" android.permission.POST_NOTIFICATIONS > /dev/null 2>&1 || true
fi
adb shell pm path "$PACKAGE" > /dev/null 2>&1 || die "the app is not installed on $SERIAL (--install builds and installs it)"

echo "▸ open flat"
pose open || die "the device would not open (see $OUT/device-states.txt)"
if [ "$BOOK" = current ]; then
  : # The book is open on screen already.
elif [ -n "$BOOK" ]; then
  adb shell am start -W -a android.intent.action.VIEW -d "issareader://book/$BOOK" "$PACKAGE" > "$OUT/start.log" 2>&1 \
    || die "could not open issareader://book/$BOOK; see $OUT/start.log"
else
  adb shell am start -W -n "$ACTIVITY" > "$OUT/start.log" 2>&1 || die "could not start the app; see $OUT/start.log"
fi

# ── No book: the screen showing ───────────────────────────────────────────

if [ -z "$BOOK" ]; then
  sleep 4
  look "start"
  record=$(activity_record)
  [ -n "$record" ] || die "no activity record for the app; see $OUT/start.xml"
  adb logcat -b events -c > /dev/null 2>&1 || true
  for round in 1 2 3; do
    pose closed || { fail "round $round: the device would not fold"; break; }
    look "round$round-shut"
    handled_in_place "round$round-shut" "$record"
    pose open || { fail "round $round: the device would not unfold"; break; }
    look "round$round-open"
    handled_in_place "round$round-open" "$record"
  done
  if [ -n "$HALF" ] && pose half; then
    look "book-pose"
    handled_in_place "book-pose" "$record"
    pose open || true
  fi
  exit 0
fi

# ── The book ──────────────────────────────────────────────────────────────

# Waits up to a minute for a tag to be on screen, looking again each time.
wait_for() {
  local step=$1 tag=$2
  for _ in $(seq 1 20); do
    look "$step"
    [ -z "$(node "$step" "$tag" bounds)" ] || return 0
    sleep 3
  done
  return 1
}

# The reader's guides, if this install has not seen them, are tapped away: the
# first-run one, and the one a narrated book adds the first time one is
# opened. Each hides the page from UI Automator while it shows, so it is known
# by a reader with no page in it. Android's own "Viewing full screen" notice,
# on a device that was never told it had been seen, goes the same way, by its
# button.
past_the_guides() {
  local step="$1" got
  sleep 3
  for _ in 1 2 3; do
    look "$step"
    got=$(python3 - "$OUT/$step.xml" <<'PY'
import re, sys
import xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    sys.exit(0)
for n in root.iter("node"):
    if n.get("text") == "Got it":
        x1, y1, x2, y2 = map(int, re.findall(r"-?\d+", n.get("bounds", "")))
        print((x1 + x2) // 2, (y1 + y2) // 2)
        break
PY
)
    if [ -n "$got" ]; then
      adb shell input tap $got
      sleep 2
    elif grep -q 'resource-id="screen.reader"' "$OUT/$step.xml" 2>/dev/null \
       && ! grep -q 'resource-id="reader.spread"\|resource-id="reader.page"' "$OUT/$step.xml"; then
      adb shell input tap $(( $(display_width) / 2 )) 600
      sleep 2
    else
      return 0
    fi
  done
}
past_the_guides "opening"
wait_for "opened" "reader.spread" || die "the book did not open as a spread on the inner display; see $OUT/opened.png"
record=$(activity_record)
adb logcat -b events -c > /dev/null 2>&1 || true
WIDTH=$(display_width)
DENSITY=$(adb shell wm density | tr -d '\r' | awk '/Override density/ {d=$3} /Physical density/ && !d {d=$3} END {print d}')
# A tap on the right-hand strip turns forward: 20 dp in from the edge, half way down.
HEIGHT=$(adb shell wm size | tr -d '\r' | awk -F'[ x]' '/Override size/ {h=$4} /Physical size/ && !h {h=$4} END {print h}')
turn() { adb shell input tap $(( WIDTH - 20 * DENSITY / 160 )) $(( HEIGHT / 2 )); sleep 1; }
# Past the chapter's first spread, where a lost place can show.
turn
turn
look "placed"
SPREAD=$(node "placed" "reader.spread" content-desc)
# A left page that is a picture says only "Image.", which every picture page
# says: on to a spread that opens with words, so a kept place can be told
# from a lost one. Eight more turns at most; a book of nothing but pictures
# is walked from where it stands.
for _ in 1 2 3 4 5 6 7 8; do
  [[ "$SPREAD" == "Image."* ]] || break
  turn
  look "placed"
  SPREAD=$(node "placed" "reader.spread" content-desc)
done
PLACE=${SPREAD:0:40}
[ -n "$PLACE" ] || die "the spread says nothing to TalkBack; see $OUT/placed.xml"
printf '%s\n' "$PLACE" > "$OUT/place.txt"
pass "placed: two spreads in, at \"${PLACE:0:20}…\""

for round in 1 2 3; do
  pose closed || { fail "round $round: the device would not fold"; break; }
  look "round$round-shut"
  handled_in_place "round$round-shut" "$record"
  shut=$(node "round$round-shut" "reader.page" content-desc)
  if [ -z "$shut" ]; then
    fail "round$round-shut: no single page (reader.page) on the cover display"
  elif [[ "$shut" == *"${PLACE:0:20}"* ]]; then
    pass "round$round-shut: one page, holding the same words"
  elif [ "${#shut}" -lt 20 ] && [[ "$SPREAD" == "$shut"* ]]; then
    # The spread says both its pages in one breath, so twenty characters can
    # run past a short left page into the right one. The folded page is then
    # the whole of that left page.
    pass "round$round-shut: one page, the spread's left page whole (${#shut} characters)"
  else
    fail "round$round-shut: the words that were at the top are not on the page"
  fi
  pose open || { fail "round $round: the device would not unfold"; break; }
  look "round$round-open"
  handled_in_place "round$round-open" "$record"
  open=$(node "round$round-open" "reader.spread" content-desc)
  open=${open:0:40}
  if [ "$open" = "$PLACE" ]; then
    pass "round$round-open: the spread again, at the same 40 characters"
  else
    fail "round$round-open: the spread starts \"$open\", not \"$PLACE\""
  fi
done

if [ -n "$HALF" ] && pose half; then
  look "book-pose"
  handled_in_place "book-pose" "$record"
  bent=$(node "book-pose" "reader.spread" content-desc)
  if [ "${bent:0:40}" = "$PLACE" ]; then
    pass "book-pose: half open like a book, the same spread"
  else
    fail "book-pose: half open like a book, not the same spread"
  fi
  pose open || true
else
  fail "book-pose: $SERIAL would not take a half-open state"
fi

# The Aa sheet open across a fold: the sheet and the place both kept. The
# chrome is brought up first if it is not showing.
look "chrome"
if ! grep -q 'Text options for this book' "$OUT/chrome.xml" 2>/dev/null; then
  adb shell input tap $(( WIDTH / 2 )) $(( HEIGHT / 2 ))
  sleep 1
  look "chrome"
fi
python3 - "$OUT/chrome.xml" > "$OUT/aa-bounds.txt" <<'PY' || true
import re, sys
import xml.etree.ElementTree as ET
for n in ET.parse(sys.argv[1]).getroot().iter("node"):
    if n.get("content-desc") == "Text options for this book":
        x1, y1, x2, y2 = map(int, re.findall(r"-?\d+", n.get("bounds")))
        print((x1 + x2) // 2, (y1 + y2) // 2)
        break
PY
if read -r AX AY < "$OUT/aa-bounds.txt" 2>/dev/null; then
  adb shell input tap "$AX" "$AY"
  sleep 2
  look "aa-open"
  pose closed || true
  look "aa-shut"
  handled_in_place "aa-shut" "$record"
  pose open || true
  look "aa-open-again"
  handled_in_place "aa-open-again" "$record"
  # The sheet is a window of its own, where test tags are not resource ids:
  # known by its Typeface heading.
  if ! grep -q 'text="Typeface"' "$OUT/aa-open.xml"; then
    fail "aa-sheet: the Aa sheet did not open; see $OUT/aa-open.png"
  elif grep -q 'text="Typeface"' "$OUT/aa-shut.xml" && grep -q 'text="Typeface"' "$OUT/aa-open-again.xml"; then
    pass "aa-sheet: still open after a fold and an unfold"
  else
    fail "aa-sheet: gone after a fold or an unfold"
  fi
  adb shell input keyevent KEYCODE_BACK
  sleep 1
  look "aa-closed"
  closed=$(node "aa-closed" "reader.spread" content-desc)
  if [ "${closed:0:40}" = "$PLACE" ]; then
    pass "aa-sheet: the place kept under it"
  else
    fail "aa-sheet: the place moved under it"
  fi
else
  fail "aa-sheet: no Text options button on screen; see $OUT/chrome.png"
fi

# The table pose: a narrated book, the phone turned and half open.
if [ -n "$NARRATED" ]; then
  adb shell am start -W -a android.intent.action.VIEW -d "issareader://book/$NARRATED" "$PACKAGE" > "$OUT/start-narrated.log" 2>&1 || true
  past_the_guides "narrated-opening"
  if wait_for "narrated" "reader.spread"; then
    turn_sideways || true
    if [ -z "$HALF" ] || ! pose half; then
      fail "table-pose: $SERIAL would not take a half-open state"
    elif ! turn_sideways; then
      fail "table-pose: $SERIAL would not stay turned on its side"
    else
      look "table-pose"
      handled_in_place "table-pose" "$record" turned
      if [ -n "$(node "table-pose" "reader.tablePose" bounds)" ]; then
        pass "table-pose: the passage above the fold and the player below"
      else
        fail "table-pose: no reader.tablePose turned and half open"
      fi
    fi
    pose open || true
    adb shell cmd window user-rotation lock 0 > /dev/null 2>&1 || true
    adb shell settings put system user_rotation 0 > /dev/null 2>&1 || true
  else
    fail "table-pose: the narrated book did not open as a spread; see $OUT/narrated.png"
  fi
fi
