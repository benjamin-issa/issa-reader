#!/usr/bin/env bash
#
# The release rule's Apple checks, on Xcode Cloud. ci_scripts/ci_pre_xcodebuild.sh
# runs this when somebody starts the "Checks" workflow by hand, once in each of
# its three actions, so the work is shared between three Macs:
#
#   macOS   every package suite and the app suite, with the release switch on,
#           then every Watch UI test on three sizes
#   iOS     every iPhone UI test once; the workflow's test action, which
#           follows, runs the app suite and the player's controls
#   tvOS    the live checks, on iPhone, iPad and Apple TV, against real servers
#
# The "UI sweep" workflow runs it too, only ever by hand, and gets the layout
# sweep in place of all that (.agents/skills/ui-sweep/SKILL.md): the screens
# again, at five sizes, for a person to read. No release waits for it. Xcode
# Cloud ends an action at two hours, and the five sizes take more than that, so
# two machines share them. Each sends the contact sheets of the widths it drew;
# `make-contact-sheet.py` makes the whole ones from both.
#
# The servers are the maintainer's own, for tests, on one machine with a port
# each. ISSA_LIVE_HOST, its IP address, and ISSA_LIVE_USER and
# ISSA_LIVE_PASSWORD are secrets of the workflow. It goes by its address, with
# a certificate for it: Xcode Cloud's DNS answers for sslip.io and its like
# with a machine of Apple's that hangs up. The same machine keeps the aligned
# books the real-alignment suites read, and takes what a run leaves:
# summaries, logs and screenshots, which Xcode Cloud has no place for.

set -euo pipefail
JOB=release
[ "${CI_WORKFLOW:-}" != "UI sweep" ] || JOB=sweep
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

# Hours of work end at a server that does not answer, so that is seen first. The
# sweep reads the app's own fixture, and needs only the place to send its sheets.
PORTS="443 8443 8444 8445"
[ "$JOB" = release ] || PORTS=443
for port in $PORTS; do
    curl -sS --max-time 20 --retry 3 --retry-all-errors -o /dev/null "$FILES:$port/api/v2/server/public" \
        || { echo "error: the test server does not answer at port $port" >&2; exit 1; }
done

export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
brew install xcodegen
python3 -m pip install --quiet --user pillow

case "$JOB:${CI_PRODUCT_PLATFORM:-}" in
release:macOS)
    for book in pw2 pw3 pw3-loop pw3-beta{61,59,56,49,46,40} pw3-loop-beta{61,59,56,49,46,40}; do
        curl -sSf -K "$LOGIN" -o "/tmp/$book.epub" "$FILES/aligned/$book.epub"
    done
    # Project Gutenberg's, for the page list that IssaEPUBTests reads there.
    curl -sSf -K "$LOGIN" --create-dirs -o Tools/docker/data/storyteller/library/pride-and-prejudice.epub \
        "$FILES/aligned/pride-and-prejudice.epub"
    check scripts/release-tests.sh --without-apple-intelligence
    check scripts/watch-ui-check.sh
    ;;
release:iOS)
    check scripts/layout-sweep.sh --tests-only
    ;;
release:tvOS)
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
    check scripts/live-check.sh "$v2" v2-iphone --device "Live iPhone" --fresh --audio
    check scripts/live-check.sh "$v3" v3-iphone --device "Live iPhone" --fresh --audio
    check scripts/live-check.sh "$old" old-iphone --device "Live iPhone" --fresh
    check scripts/live-check.sh "$v2" v2-ipad --device "Live iPad" --fresh
    check scripts/live-check.sh "$v3" v3-ipad --device "Live iPad" --fresh
    check scripts/live-check.sh "$v2" v2-tv --platform tvos --device "Live TV" --fresh
    check scripts/live-check.sh "$v3" v3-tv --platform tvos --device "Live TV" --fresh
    ;;
# The layout classes alone: a release has run the rest.
sweep:iOS)
    check scripts/layout-sweep.sh --no-flows iphone-17-pro,iphone-17-pro-max
    ;;
sweep:tvOS)
    check scripts/layout-sweep.sh --no-flows iphone-se3,iphone-duo-outer,ipad-a16
    ;;
*) echo "error: no $JOB checks for the platform '${CI_PRODUCT_PLATFORM:-}'" >&2; exit 1 ;;
esac
