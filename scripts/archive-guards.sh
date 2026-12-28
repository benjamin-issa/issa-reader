#!/usr/bin/env bash
#
# What must be true of an archived Issa Reader before it can go to the App
# Store. It reads the archive and changes nothing.
#
#   scripts/archive-guards.sh <ios|tvos|macos> <path to the .xcarchive>
#   scripts/archive-guards.sh --self-test      # prove the guards can fire; read no archive
#
# Run by scripts/release.sh on the archives it makes on a Mac, and by
# ci_scripts/ci_post_xcodebuild.sh on Xcode Cloud's. Exits 1, with an ERROR
# line, on the first thing wrong. The guards are:
#
#   - no binary carries the UI tests' fixture, or names a private API;
#   - the iPhone app carries the Apple Watch app and its widgets;
#   - the apps that use Apple-hosted asset packs have what those need.

set -euo pipefail

# The platforms whose app uses Apple-hosted asset packs. tvOS has no Ask.
needs_asset_downloader() {
    case "$1" in ios|macos) return 0 ;; *) return 1 ;; esac
}

# Prints what is wrong with an archive's asset-pack plumbing and fails, or
# prints nothing and succeeds. See the call for why each thing is checked.
asset_downloader_problem() {
    local archive="$1" app="" candidate plist ext extplist key value count=0 point minimum
    for candidate in "$archive"/Products/Applications/*.app; do
        [ -d "$candidate" ] && { app="$candidate"; break; }
    done
    [ -n "$app" ] || { echo "no application in the archive"; return 1; }
    if [ -f "$app/Contents/Info.plist" ]; then plist="$app/Contents/Info.plist"; else plist="$app/Info.plist"; fi
    for key in BAAppGroupID BAHasManagedAssetPacks BAUsesAppleHosting; do
        value=$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null) || value=""
        [ -n "$value" ] && [ "$value" != false ] || { echo "the app's Info.plist lacks $key"; return 1; }
    done
    for ext in "$app"/Extensions/*.appex "$app"/Contents/Extensions/*.appex; do
        [ -d "$ext" ] || continue
        if [ -f "$ext/Contents/Info.plist" ]; then extplist="$ext/Contents/Info.plist"; else extplist="$ext/Info.plist"; fi
        point=$(/usr/libexec/PlistBuddy -c 'Print :EXAppExtensionAttributes:EXExtensionPointIdentifier' "$extplist" 2>/dev/null) || point=""
        [ "$point" = com.apple.background-asset-downloader-extension ] || continue
        count=$((count + 1))
        minimum=$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$extplist" 2>/dev/null \
            || /usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$extplist" 2>/dev/null) || minimum=""
        case "$minimum" in
            26.0|26.0.0) ;;
            *) echo "the asset downloader extension's minimum system is '${minimum:-unset}', not 26.0"; return 1 ;;
        esac
    done
    [ "$count" -eq 1 ] || { echo "found $count asset downloader extensions in the app, expected 1"; return 1; }
    return 0
}

# The string that must never reach a shipping binary. It is the launch
# argument UITestFixture.installIfRequested() checks for, so it exists only
# inside the fixture code.
FIXTURE_MARKER='IssaUITestFixture'

# Whether the marker is in this binary.
#
# The capture into a variable is the whole point, and replaces
# `strings "$binary" | grep -q "$FIXTURE_MARKER"`. That form could never report
# a leak: `grep -q` exits at the first match, `strings` then dies of SIGPIPE,
# and `set -o pipefail` promotes 141 to the pipeline status — so the `if` took
# the false branch precisely when the marker WAS present, and the guard was
# correct only in the case where there was nothing to find. `grep -c` reads to
# the end, so nothing is closed early and there is no signal to mistake.
#
# `-a` scans every section. Swift stores string literals of fifteen UTF-8 bytes
# or fewer in (__TEXT,__text), which plain `strings` skips; the marker survives
# that today only by being eighteen bytes long.
fixture_present() {
    local binary="$1" hits
    hits=$(strings -a "$binary" 2>/dev/null | grep -c "$FIXTURE_MARKER" || true)
    [ "${hits:-0}" -gt 0 ]
}

# The executable inside a bundle, as the bundle itself names it.
#
# Read from `CFBundleExecutable` rather than matched by a glob, because a glob
# on a name is a guard that stops guarding the moment the name changes and says
# nothing about it. That has already happened once: the Mac's product became
# "Issa Reader", the old `Contents/MacOS/IssaReader-*` pattern went from
# matching to matching nothing, and `nullglob` deleted it rather than
# complaining. A bundle always knows what its own binary is called.
#
# Two shapes, because the platforms differ: macOS keeps the plist at
# `Contents/Info.plist` and the binary in `Contents/MacOS/`, while iOS and tvOS
# put both at the top of the bundle. An `.appex` is a bundle too and answers the
# same question the same way, so extensions need no separate case.
bundle_executable() {
    local bundle="$1" plist dir name
    if [ -f "$bundle/Contents/Info.plist" ]; then
        plist="$bundle/Contents/Info.plist"
        dir="$bundle/Contents/MacOS"
    else
        plist="$bundle/Info.plist"
        dir="$bundle"
    fi
    [ -f "$plist" ] || return 1
    name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist" 2>/dev/null) || return 1
    [ -n "$name" ] || return 1
    printf '%s' "$dir/$name"
}

# Prove the guard can fire before trusting it to stay silent.
#
# This is the lesson of the bug above: for a whole release cycle the check
# reported "clean" on every build, and that was indistinguishable from working.
# A guard nobody has seen fail is not evidence.
fixture_guard_selftest() {
    local probe status=0
    probe="$(mktemp "${TMPDIR:-/tmp}/issa-fixture-probe.XXXXXX")"
    printf 'padding %s padding\n' "$FIXTURE_MARKER" > "$probe"
    # Push the marker well back from the end so a truncated read cannot pass by
    # luck, and keep it printable so `strings` emits it.
    head -c 200000 /dev/zero | tr '\0' 'a' >> "$probe"
    fixture_present "$probe" || status=1
    rm -f "$probe"
    if [ "$status" -ne 0 ]; then
        echo "error: the fixture-leak guard failed its own self-test." >&2
        echo "       It cannot find $FIXTURE_MARKER in a file that contains it," >&2
        echo "       so it cannot be trusted to find it in a shipping binary." >&2
        return 1
    fi
    return 0
}

# Private UIKit names a shipping binary must never carry. App Store Review
# Guideline 2.5.1 allows public APIs only. These are the ones a contributed
# page curl reached for in Debug builds (1.12.0): its swizzle of UIKit's own
# curl was removed before it shipped, and this keeps it from coming back
# quietly. Add a name here if another private API is ever found and removed.
PRIVATE_API_MARKERS=(
    '_UIPageCurl'
    '_newCurlFilter'
    '_newAnimationForState:withKeyPath:duration:fromValue:'
)

# The first private name found in this binary, printed; none, and it fails.
# Read whole with `grep -c`, for the reason `fixture_present` gives.
private_api_in() {
    local binary="$1" marker hits
    for marker in "${PRIVATE_API_MARKERS[@]}"; do
        hits=$(strings -a "$binary" 2>/dev/null | grep -cF -- "$marker" || true)
        if [ "${hits:-0}" -gt 0 ]; then
            echo "$marker"
            return 0
        fi
    done
    return 1
}

# The same proof as the fixture guard's: it finds every name in a file that
# holds it, before it is trusted to find none in a shipping binary.
private_api_guard_selftest() {
    local probe marker found
    for marker in "${PRIVATE_API_MARKERS[@]}"; do
        probe="$(mktemp "${TMPDIR:-/tmp}/issa-private-api-probe.XXXXXX")"
        printf 'padding %s padding\n' "$marker" > "$probe"
        head -c 200000 /dev/zero | tr '\0' 'a' >> "$probe"
        found=$(private_api_in "$probe" || true)
        rm -f "$probe"
        if [ "$found" != "$marker" ]; then
            echo "error: the private-API guard failed its own self-test: it cannot find $marker" >&2
            echo "       in a file that contains it, so it cannot be trusted with a shipping binary." >&2
            return 1
        fi
    done
    return 0
}

fail() {
    echo "  ERROR: $1"
    exit 1
}

usage() {
    echo "usage: archive-guards.sh <ios|tvos|macos> <archive> | --self-test" >&2
    exit 2
}

if [ "${1:-}" = --self-test ]; then
    [ $# -eq 1 ] || usage
    fixture_guard_selftest || exit 1
    private_api_guard_selftest || exit 1
    exit 0
fi

[ $# -eq 2 ] || usage
platform="$1"
archive="$2"
case "$platform" in ios|tvos|macos) ;; *) usage ;; esac
[ -d "$archive" ] || fail "there is no archive at $archive"

fixture_guard_selftest || exit 1
private_api_guard_selftest || exit 1

# The layout-sweep fixture is compiled out of Release by
# EXCLUDED_SOURCE_FILE_NAMES, and ISSA_UITEST_FIXTURE on top of that. This is
# the check that neither has quietly drifted: the marker exists only inside the
# guarded code, so finding it in a shipping binary means a stub server and an
# in-memory token store went with it. Fails the release rather than the review.
#
# The globs find *bundles*, and each bundle names its own binary — see
# `bundle_executable`. Nothing here is matched on a product name, so a rename
# cannot quietly empty the scan.
#
# `shopt -s nullglob` still matters, for the enclosing directories: a platform
# with no extensions must contribute no `.appex` rather than a literal pattern,
# and without it the unmatched one would arrive as a bundle that cannot be read.
shopt -s nullglob
scanned=0
# `Extensions/` as well as `PlugIns/`: an ExtensionKit extension, which the
# asset downloader is, is embedded there, and a scan that only knew the older
# folder would pass it by unread.
#
# And `Watch/`: the iPhone app carries the Apple Watch app there, a whole app
# with a fixture of its own and an extension inside it. Neither is an extension
# of the iPhone app, so without these two lines the Watch's binaries would ship
# unread.
for bundle in "$archive"/Products/Applications/*.app \
              "$archive"/Products/Applications/*.app/PlugIns/*.appex \
              "$archive"/Products/Applications/*.app/Contents/PlugIns/*.appex \
              "$archive"/Products/Applications/*.app/Extensions/*.appex \
              "$archive"/Products/Applications/*.app/Contents/Extensions/*.appex \
              "$archive"/Products/Applications/*.app/Watch/*.app \
              "$archive"/Products/Applications/*.app/Watch/*.app/PlugIns/*.appex; do
    # A bundle that will not say what its binary is, or that names one that is
    # not there, fails the release. Skipping it is what the old glob did, and
    # doing nothing quietly is the failure being fixed.
    binary=$(bundle_executable "$bundle") || binary=""
    if [ -z "$binary" ] || [ ! -f "$binary" ]; then
        fail "fixture guard could not read the executable in $bundle"
    fi
    scanned=$((scanned + 1))
    if fixture_present "$binary"; then
        fail "the UI-test fixture leaked into the Release binary $binary"
    fi
    if private_name=$(private_api_in "$binary"); then
        fail "private API $private_name in the Release binary $binary"
    fi
done
shopt -u nullglob

# A guard that inspected nothing is not a guard, and this is the check that says
# so out loud. It is the outer backstop rather than the whole defence: it fires
# when an archive holds no application bundle at all, while a bundle whose
# binary cannot be resolved has already failed above, by name, inside the loop.
# Leaning on this count alone could not have worked — an iOS archive also
# scanned the widget, so a renamed app binary left the count at 1 and the
# release passed having never opened the app itself.
[ "$scanned" -gt 0 ] || fail "fixture guard found no binary to read in $archive"

# The Watch app has no upload of its own: it ships only as a folder inside the
# iPhone app. The loop above reads it by glob, and a glob that matches nothing
# says nothing, so an archive that lost the Watch app (a merge dropping
# `project.watch.yml`'s include, or its embed) would pass every check here and
# upload an iPhone app with no Watch app in it.
if [ "$platform" = ios ]; then
    shopt -s nullglob
    watch_apps=("$archive"/Products/Applications/*.app/Watch/*.app)
    watch_extensions=("$archive"/Products/Applications/*.app/Watch/*.app/PlugIns/*.appex)
    shopt -u nullglob
    if [ "${#watch_apps[@]}" -ne 1 ] || [ "${#watch_extensions[@]}" -lt 1 ]; then
        fail "the iPhone app carries ${#watch_apps[@]} Watch app(s) and ${#watch_extensions[@]} Watch extension(s); expected 1 and at least 1"
    fi
    echo "  Watch app: present, with ${#watch_extensions[@]} extension$([ "${#watch_extensions[@]}" = 1 ] || echo s)"
fi
echo "  fixture and private-API guards: $scanned binar$([ "$scanned" = 1 ] && echo y || echo ies) clean"

# Apple-hosted asset packs deliver Ask's search model on iPhone, iPad and Mac,
# and they need three things in the archive that nothing else would notice
# missing: the downloader extension, the app's three Background Assets keys, and
# an extension that loads on the oldest system the app supports. Without any one
# of them the store route fails on the device and the app quietly falls back to
# its own download, so a release that lost one would look healthy.
if needs_asset_downloader "$platform"; then
    problem=$(asset_downloader_problem "$archive") || fail "asset pack guard: $problem"
    echo "  asset pack guard: extension and keys present"
fi
