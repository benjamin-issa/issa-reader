#!/bin/bash
#
# Xcode Cloud runs this before each `xcodebuild` it makes. In the workflow
# named "Checks", the Mac app's build also runs the package suites: `swift
# test` needs a Mac and the source, and a build action has both, where a test
# action's second machine has no source. A suite that fails, fails the build.
#
# The two suites that ask Apple Intelligence are left out by name, because no
# cloud Mac has it. scripts/release-tests.sh runs them, on a Mac that does.
#
# Started by hand, and not by a push, the same workflow runs the checks a
# release needs instead: see scripts/ci-release-checks.sh. They take hours.

set -euo pipefail

[ "${CI_WORKFLOW:-}" = Checks ] || exit 0

# For now: only the pictures of three new screens, on the Apple TV's machine.
[ "${CI_XCODEBUILD_ACTION:-}:${CI_PRODUCT_PLATFORM:-}" != build:tvOS ] \
    || ISSA_RECHECK=1 exec "${CI_PRIMARY_REPOSITORY_PATH:?}/scripts/ci-release-checks.sh"
exit 0

case "${CI_START_CONDITION:-}:${CI_XCODEBUILD_ACTION:-}" in
    manual*:build | manual*:build-for-testing)
        exec "${CI_PRIMARY_REPOSITORY_PATH:?}/scripts/ci-release-checks.sh" ;;
esac

[ "${CI_XCODEBUILD_ACTION:-}" = build ] || exit 0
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
