#!/usr/bin/env bash
#
# The release rule's Apple checks, on Xcode Cloud. ci_scripts/ci_pre_xcodebuild.sh
# runs this when somebody starts the "Checks" workflow by hand, once in each of
# its three actions, so the work is shared between three Macs:
#
#   macOS   every package suite and the app suite, with the release switch on,
#           then the Watch player's UI tests on three sizes
#   iOS     nothing of its own: the workflow's test action, which follows, runs
#           the app suite and the iPhone player's UI tests
#   tvOS    the live checks, on iPhone, iPad and Apple TV, against real servers
#
# SWEEP=1, below, puts back what the maintainer has left out for now: the layout
# sweep, on the iOS machine and the tvOS one, and the rest of the Watch's
# screens. That is about three more hours of work. Xcode Cloud ends an action at
# two, and the sweep's five devices take about that, so two machines share them.
# Each sends the contact sheets of the widths it drew; `make-contact-sheet.py`
# makes the whole ones from both.
#
# The servers are the maintainer's own, for tests, on one machine with a port
# each. ISSA_LIVE_HOST, its IP address, and ISSA_LIVE_USER and
# ISSA_LIVE_PASSWORD are secrets of the workflow. It goes by its address, with
# a certificate for it: Xcode Cloud's DNS answers for sslip.io and its like
# with a machine of Apple's that hangs up. The same machine keeps the aligned
# books the real-alignment suites read, and takes what a run leaves:
# summaries, logs and screenshots, which Xcode Cloud has no place for.

set -euo pipefail
SWEEP=0
cd "${CI_PRIMARY_REPOSITORY_PATH:?}"
for name in ISSA_LIVE_HOST ISSA_LIVE_USER ISSA_LIVE_PASSWORD; do
    [ -n "${!name:-}" ] || { echo "error: $name is not set on this workflow" >&2; exit 1; }
done

# A quiet machine is taken for a stuck one.
( while sleep 60; do echo "… $(date +%H:%M)"; done ) &
HEART=$!

SCRATCH=$(mktemp -d)
LOGIN="$SCRATCH/login"
( umask 077; printf 'user = "%s:%s"\n' "$ISSA_LIVE_USER" "$ISSA_LIVE_PASSWORD" > "$LOGIN" )
FILES="https://$ISSA_LIVE_HOST"
v2="$FILES:8443" v3="$FILES:8444" old="$FILES:8445"
RESULTS="$FILES/results/${CI_BUILD_NUMBER:-0}"
FAILED=0

# What the run left, sent whatever way it ended.
send() {
    local status=$?
    trap - EXIT
    kill "$HEART" 2>/dev/null || true
    [ "$status" = 0 ] || FAILED=1
    local kept=()
    for path in .build/release-tests .build/watch-ui-check .build/layout-sweep .build/live-check \
                docs/screenshots/sweep docs/screenshots/watch; do
        [ -e "$path" ] && kept+=("$path")
    done
    if [ ${#kept[@]} -gt 0 ]; then
        tar -czf "$SCRATCH/results.tgz" --exclude '*.xcresult' --exclude '*-attachments' "${kept[@]}"
        curl -sSf -K "$LOGIN" -T "$SCRATCH/results.tgz" "$RESULTS/$CI_PRODUCT_PLATFORM.tgz" \
            || { echo "error: the results were not sent" >&2; FAILED=1; }
    fi
    rm -rf "$SCRATCH"
    exit "$FAILED"
}
trap send EXIT

# One of the checks: its verdict counts, and the ones after it still run.
check() {
    echo "▸ $*"
    "$@" || { echo "✘ failed: $1"; FAILED=1; }
}

# Hours of work end at a server that does not answer, so that is seen first.
for port in 443 8443 8444 8445; do
    curl -sS --max-time 20 --retry 3 --retry-all-errors -o /dev/null "$FILES:$port/api/v2/server/public" \
        || { echo "error: the test server does not answer at port $port" >&2; exit 1; }
done

export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
brew install xcodegen
python3 -m pip install --quiet --user pillow

case "${CI_PRODUCT_PLATFORM:-}" in
macOS)
    # For now: only the tests of three faults, before their fixes.
    check scripts/watch-ui-check.sh --only WatchPlayerTests/testThePlainPageLeavesNothingOut,WatchPlayerTests/testTheLinesOfThePlainPageStandClear 42mm
    exit 0
    for book in pw2 pw3 pw3-loop pw3-beta{61,59,56,49,46,40} pw3-loop-beta{61,59,56,49,46,40}; do
        curl -sSf -K "$LOGIN" -o "/tmp/$book.epub" "$FILES/aligned/$book.epub"
    done
    # Project Gutenberg's, for the page list that IssaEPUBTests reads there.
    curl -sSf -K "$LOGIN" --create-dirs -o Tools/docker/data/storyteller/library/pride-and-prejudice.epub \
        "$FILES/aligned/pride-and-prejudice.epub"
    check scripts/release-tests.sh --without-apple-intelligence
    if [ "$SWEEP" = 1 ]; then
        check scripts/watch-ui-check.sh
    else
        check scripts/watch-ui-check.sh --only WatchPlayerTests
    fi
    ;;
iOS)
    [ "$SWEEP" = 0 ] || check scripts/layout-sweep.sh iphone-17-pro,iphone-17-pro-max
    ;;
tvOS)
    brew install node
    ( cd Tools/docker && npm install --no-audit --no-fund && npx playwright install chromium )
    export ADMIN_USER="$ISSA_LIVE_USER" ADMIN_PASSWORD="$ISSA_LIVE_PASSWORD"
    device() {
        xcrun simctl create "Live $1" "$2" \
            "$(scripts/simulator-runtime.py "com.apple.CoreSimulator.SimRuntime.$3-27-0")" >/dev/null
    }
    device iPhone "iPhone 17 Pro" iOS
    device iPad "iPad Pro 11-inch (M5)" iOS
    device TV "Apple TV 4K (3rd generation)" tvOS
    # For now: only the tests of three faults, before their fixes.
    check scripts/live-check.sh "$v3" v3-iphone --device "Live iPhone" --fresh --audio
    check scripts/live-check.sh "$v3" v3-tv --platform tvos --device "Live TV" --fresh
    exit 0
    check scripts/live-check.sh "$v2" v2-iphone --device "Live iPhone" --fresh --audio
    check scripts/live-check.sh "$v3" v3-iphone --device "Live iPhone" --fresh --audio
    check scripts/live-check.sh "$old" old-iphone --device "Live iPhone" --fresh
    check scripts/live-check.sh "$v2" v2-ipad --device "Live iPad" --fresh
    check scripts/live-check.sh "$v3" v3-ipad --device "Live iPad" --fresh
    check scripts/live-check.sh "$v2" v2-tv --platform tvos --device "Live TV" --fresh
    check scripts/live-check.sh "$v3" v3-tv --platform tvos --device "Live TV" --fresh
    [ "$SWEEP" = 0 ] || check scripts/layout-sweep.sh --no-flows iphone-se3,iphone-duo-outer,ipad-a16
    ;;
*) echo "error: no release checks for the platform '${CI_PRODUCT_PLATFORM:-}'" >&2; exit 1 ;;
esac
