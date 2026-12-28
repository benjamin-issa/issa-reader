#!/bin/bash
#
# Xcode Cloud runs this before each `xcodebuild` it makes. In the workflow
# named "Checks", the Mac app's build also runs the package suites: `swift
# test` needs a Mac and the source, and a build action has both, where a test
# action's second machine has no source. A suite that fails, fails the build.
#
# The two suites that ask Apple Intelligence are left out by name, because no
# cloud Mac has it. scripts/release-tests.sh runs them, on a Mac that does.

set -euo pipefail

[ "${CI_WORKFLOW:-}" = Checks ] || exit 0
[ "${CI_XCODEBUILD_ACTION:-}" = build ] || exit 0

# A trial, for one run: can this Mac start simulators for a script here?
if [ "${CI_PRODUCT_PLATFORM:-}" = tvOS ]; then
    (
        date; df -h /Volumes/workspace | tail -1; sysctl -n hw.memsize; which node brew xcodegen python3 || true
        for name in ISSA_LIVE_HOST ISSA_LIVE_USER ISSA_LIVE_PASSWORD; do
            [ -n "${!name:-}" ] && echo "$name is set" || echo "$name is not set"
        done
        python3 -c 'import PIL' && echo "Pillow is here"
        xcrun simctl list runtimes
        xcrun simctl list devicetypes | grep -E "SE \(3rd|17 Pro|Duo|Series 12|Ultra 4|iPad Pro 11|TV 4K"
        udid=$(xcrun simctl create trial com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro \
            "$(xcrun simctl list runtimes -j | python3 -c 'import json,sys; print([r["identifier"] for r in json.load(sys.stdin)["runtimes"] if r["platform"]=="iOS"][-1])')")
        date; xcrun simctl bootstatus "$udid" -b | tail -2; date
        xcrun simctl io "$udid" screenshot /tmp/trial.png && ls -l /tmp/trial.png
        xcrun simctl delete "$udid"
        mkdir -p "$CI_DERIVED_DATA_PATH/Build/Products/release-checks" && cp /tmp/trial.png "$CI_DERIVED_DATA_PATH/Build/Products/release-checks/"
    ) 2>&1 || echo "the trial stopped early"
    exit 0
fi
[ "${CI_PRODUCT_PLATFORM:-}" = macOS ] || exit 0

cd "${CI_PRIMARY_REPOSITORY_PATH:?}"
echo "Running the package suites on $(sw_vers -productVersion), $(sysctl -n hw.ncpu) cores"
# The player's suite has the machine to itself, one test at a time: it plays
# real audio against the clock, and beside every other suite on a small cloud
# Mac a file that opens in milliseconds took longer than its test would wait.
# Both runs are made whatever the first one finds.
failed=0
swift test \
    --skip IssaPlaybackTests \
    --skip RegressionQuestionsTests \
    --skip SystemAnswerModelTests || failed=1
swift test --filter IssaPlaybackTests --no-parallel || failed=1
exit $failed
