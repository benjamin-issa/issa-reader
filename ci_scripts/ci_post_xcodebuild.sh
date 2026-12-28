#!/bin/bash
#
# Xcode Cloud runs this after each `xcodebuild` it makes. After an archive it
# checks what scripts/release.sh checks on a Mac, and fails the build if
# anything is wrong. The folder and file names are Apple's, and so is the
# symbolic link beside this file: that is how a script here reaches one that is
# kept elsewhere in the repository.

set -euo pipefail

[ "${CI_XCODEBUILD_ACTION:-}" = archive ] || exit 0

# This runs after a failed archive too, and there is then nothing to read.
if [ "${CI_XCODEBUILD_EXIT_CODE:-0}" != 0 ]; then
    echo "The archive failed, so its contents were not checked."
    exit 0
fi

case "${CI_PRODUCT_PLATFORM:-}" in
    iOS)   platform=ios ;;
    tvOS)  platform=tvos ;;
    macOS) platform=macos ;;
    *) echo "error: no release checks for the platform '${CI_PRODUCT_PLATFORM:-}'" >&2; exit 1 ;;
esac
[ -n "${CI_ARCHIVE_PATH:-}" ] || { echo "error: Xcode Cloud named no archive to check" >&2; exit 1; }

echo "Checking the $CI_PRODUCT_PLATFORM archive"
"$(dirname "${BASH_SOURCE[0]}")/archive-guards.sh" "$platform" "$CI_ARCHIVE_PATH"
