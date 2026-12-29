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

case "${CI_START_CONDITION:-}:${CI_XCODEBUILD_ACTION:-}" in
    manual*:build | manual*:build-for-testing)
        exec "${CI_PRIMARY_REPOSITORY_PATH:?}/scripts/ci-release-checks.sh" ;;
esac

[ "${CI_XCODEBUILD_ACTION:-}" = build ] || exit 0

# For now: where a cloud Mac's connection to the test server is reset.
if [ "${CI_PRODUCT_PLATFORM:-}" = tvOS ] && [ -n "${ISSA_LIVE_HOST:-}" ]; then
    look() {
        echo "▸ $1"; shift
        curl -sSv --max-time 15 -o /dev/null -w 'code %{http_code}, exit %{exitcode}, connected %{time_connect}s, tls %{time_appconnect}s\n' "$@" 2>&1 \
            | grep -vE '^[{}] |^\* +Trying|^[*<>] *$' | sed "s/$ISSA_LIVE_HOST/<host>/g" | tail -14 || true
    }
    look "this Mac's own address, from AWS" https://checkip.amazonaws.com
    look "the server by name, https" "https://v2.$ISSA_LIVE_HOST.sslip.io/api/v2/server/public"
    look "the server by name, http" "http://v2.$ISSA_LIVE_HOST.sslip.io/api/v2/server/public"
    look "the server by address, http" "http://$ISSA_LIVE_HOST/"
    look "the server by address, https" "https://$ISSA_LIVE_HOST/"
    look "the server under a name it does not have, https" --resolve "example.com:443:$ISSA_LIVE_HOST" https://example.com/
    look "sslip.io itself, https" https://sslip.io/
    look "a page anybody can read, https" https://example.com/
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
